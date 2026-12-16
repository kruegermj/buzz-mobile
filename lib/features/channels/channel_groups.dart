part of 'channels_provider.dart';

/// The channel list is the one authority on membership, groups included: it
/// reads the groups the viewer is in beside its channels, in the same
/// refresh and under the same fence, so a stale group read never replaces a
/// fresh one. Group ids live only in [channelGroupsProvider]; they never
/// enter the channel list, its live `#h` chunks, or its unread, latest
/// message and huddle reads.
class _GroupReads {
  /// A group join or leave notice came in since the rosters were last read:
  /// the next read goes to the writer pool, and reads join times again.
  bool noticed = false;

  /// A join-time read failed, so those groups count from the start of the
  /// history (an unknown join time) until a read succeeds.
  bool joinTimesPending = false;

  /// Whether the last read had a relay that routes group mentions, or null
  /// before the first.
  bool? enabledSeen;

  /// The live metadata-edit subscriptions, by the group ids each names.
  final edits = <String, void Function()>{};
}

/// The viewer's groups as one refresh read them. [complete] is false when
/// some part of the read failed, so the list reads again later.
class _GroupsRead {
  final Map<String, MyGroup> groups;
  final bool complete;

  const _GroupsRead(this.groups, {required this.complete});
}

extension _ChannelGroupReads on ChannelsNotifier {
  /// Reads again when the relay starts (or stops) routing group mentions
  /// after a list read has already run without (or with) groups.
  void _listenGroupsEnabled() {
    _lifecycleRef.listen(
      mentionableGroupsRelayProvider.select((info) => info.value?.self != null),
      (_, enabled) {
        if (_groups.enabledSeen == null || enabled == _groups.enabledSeen) {
          return;
        }
        if (!enabled) {
          _groupNotices.clear();
          _clearGroupEdits();
        }
        _noteListChanged();
      },
    );
  }

  /// Starts a refresh's group read, beside its channel reads: opens the
  /// group notices and reads the groups, only from a relay that routes group
  /// mentions. Returns that relay's signing key, null when it routes none,
  /// and the read.
  (String?, Future<_GroupsRead?>) _beginGroupRead(
    _ChannelRefreshFence fence,
    RelaySessionNotifier session,
    String myPk,
  ) {
    final author = _lifecycleRef
        .read(mentionableGroupsRelayProvider)
        .value
        ?.self;
    _groups.enabledSeen = author != null;
    if (author == null) {
      _groupNotices.clear();
      _clearGroupEdits();
      return (null, Future.value());
    }
    unawaited(_subscribeGroupNotices(myPk));
    return (author, _readGroups(fence, session, myPk, author));
  }

  /// The viewer's groups: rosters naming it, their metadata, and when it
  /// joined each. Null when the roster read fails, which leaves the groups
  /// as they were. Never throws: the caller checks its fence before the
  /// result is written.
  Future<_GroupsRead?> _readGroups(
    _ChannelRefreshFence fence,
    RelaySessionNotifier session,
    String myPk,
    String relaySelf,
  ) async {
    final strong = _groups.noticed;
    _groups.noticed = false;
    var read = false;
    try {
      // A group roster read opts in with `#t: ["group"]`: groups are
      // named-only, so an untagged read never lists them.
      final rosters = _latestChannelEvents(
        await _fenced(
          fence,
          _fetchPaginatedChannelEvents(
            session,
            kind: 39002,
            tags: {
              '#p': [myPk],
              '#t': const ['group'],
            },
            operation: 'Group memberships',
            strong: strong,
          ),
        ),
        kind: 39002,
      );
      final ids = {for (final roster in rosters) ?roster.getTagValue('d')};
      final previous = _lifecycleRef.read(channelGroupsProvider);
      // Join times are read once per change of the group set: the rosters
      // carry none.
      final needTimes =
          strong ||
          _groups.joinTimesPending ||
          !setEquals(ids, previous.keys.toSet());
      final metas = _readGroupMetadata(session, ids, relaySelf);
      final times = needTimes
          ? _readGroupJoinTimes(session, myPk)
          : Future<Map<String, int>?>.value(null);
      final metadata = await _fenced(fence, metas);
      final joined = await _fenced(fence, times);
      read = true;
      _groups.joinTimesPending = needTimes && joined == null;
      return _GroupsRead({
        for (final id in ids)
          id: MyGroup(
            group: metadata == null ? previous[id]?.group : metadata[id],
            joinedAt: !needTimes || joined == null
                ? previous[id]?.joinedAt
                : joined[id],
          ),
      }, complete: metadata != null && !_groups.joinTimesPending);
    } catch (error) {
      if (error is! StaleChannelRefresh) {
        debugPrint('[ChannelsNotifier] group read failed: $error');
      }
      return null;
    } finally {
      if (!read) _groups.noticed = _groups.noticed || strong;
    }
  }

  /// The mentionable groups among [ids], by id, from the relay's own
  /// metadata. Null when the read fails.
  Future<Map<String, MentionableGroup>?> _readGroupMetadata(
    RelaySessionNotifier session,
    Set<String> ids,
    String relaySelf,
  ) async {
    if (ids.isEmpty) return const {};
    final sorted = ids.toList()..sort();
    try {
      final events = await Future.wait([
        for (
          var start = 0;
          start < sorted.length;
          start += kMaxExplicitChannelValues
        )
          session.fetchHistory(
            NostrFilter(
              kinds: const [39000],
              authors: [relaySelf],
              tags: {
                '#d': sorted.sublist(
                  start,
                  min(start + kMaxExplicitChannelValues, sorted.length),
                ),
              },
              limit: min(kMaxExplicitChannelValues, sorted.length - start),
            ),
          ),
      ]);
      return mentionableGroupsFromEvents(events.expand((e) => e), relaySelf);
    } catch (error) {
      debugPrint('[ChannelsNotifier] group metadata failed: $error');
      return null;
    }
  }

  /// When the viewer joined each group, from its membership notices: the
  /// earliest join since the last leave. The relay also sends a join notice
  /// when an admin re-adds someone already in the group, which must not move
  /// the time mentions count from. Null when the read fails.
  Future<Map<String, int>?> _readGroupJoinTimes(
    RelaySessionNotifier session,
    String myPk,
  ) async {
    try {
      final notices = await session.fetchHistory(
        NostrFilter(
          kinds: const [
            EventKind.memberAddedNotification,
            EventKind.memberRemovedNotification,
          ],
          tags: {
            '#p': [myPk],
            '#t': const ['group'],
          },
          limit: maxMentionableGroups,
        ),
      );
      final joinedAt = <String, int>{};
      // Oldest first; at the same second a leave before a join.
      notices.sort((a, b) {
        final time = a.createdAt.compareTo(b.createdAt);
        return time != 0 ? time : b.kind.compareTo(a.kind);
      });
      for (final notice in notices) {
        final id = notice.channelId;
        if (id == null) continue;
        if (notice.kind == EventKind.memberRemovedNotification) {
          joinedAt.remove(id);
        } else if (notice.kind == EventKind.memberAddedNotification) {
          joinedAt.putIfAbsent(id, () => notice.createdAt);
        }
      }
      return joinedAt;
    } catch (error) {
      debugPrint('[ChannelsNotifier] group join times failed: $error');
      return null;
    }
  }

  /// Installs a refresh's groups, and follows their metadata edits. Called
  /// only after the refresh's last fence check, with no await in between, so
  /// what lands is the newest read's. [read] is null when the read failed
  /// (nothing changes) and [author] null when the relay routes no group
  /// mentions (no groups).
  void _installGroups(
    _ChannelRefreshFence fence,
    _GroupsRead? read,
    String? author, {
    required bool subscribeLive,
  }) {
    if (author != null && read == null) return;
    _lifecycleRef
        .read(channelGroupsProvider.notifier)
        .install(fence.scope, read?.groups ?? const {});
    if (subscribeLive && read != null) {
      unawaited(_syncGroupEdits(read.groups.keys.toSet()));
    }
  }

  /// Keeps one metadata-edit subscription per chunk of [ids]: an admin edit
  /// (kind:9002) on a group the viewer is in, which makes the relay send its
  /// metadata again, schedules a list read. Cheap: it names only the viewer's
  /// own groups, replays nothing, and follows the set as it changes. A closed
  /// one is opened again by the next list read.
  Future<void> _syncGroupEdits(Set<String> ids) async {
    final desired = {
      for (final chunk in chunkChannelIdsForLiveSubscriptions(ids))
        _liveChunkKey(chunk): chunk,
    };
    for (final key in _groups.edits.keys.toList()) {
      if (!desired.containsKey(key)) _groups.edits.remove(key)?.call();
    }
    final session = _lifecycleRef.read(relaySessionProvider.notifier);
    for (final MapEntry(key: key, value: chunk) in desired.entries) {
      if (_groups.edits.containsKey(key)) continue;
      void Function() stop = () {};
      void stopped() => stop();
      _groups.edits[key] = stopped;
      var interrupted = false;
      try {
        stop = await session.subscribeWithStatus(
          NostrFilter(
            kinds: const [EventKind.nip29EditMetadata],
            tags: {'#h': chunk},
            limit: 0,
          ),
          (_) => _noteListChanged(),
          onClosed: (_) {
            if (identical(_groups.edits[key], stopped)) {
              _groups.edits.remove(key);
            }
          },
          // Edits sent while it was down are not replayed.
          onStatusChanged: (status) {
            if (status == RelaySubscriptionStatus.retrying) {
              interrupted = true;
            } else if (interrupted) {
              interrupted = false;
              _noteListChanged();
            }
          },
        );
        if (!_lifecycleRef.mounted || !identical(_groups.edits[key], stopped)) {
          stop();
        }
      } catch (error) {
        if (identical(_groups.edits[key], stopped)) _groups.edits.remove(key);
        debugPrint('[ChannelsNotifier] group edits failed: $error');
      }
      if (!_lifecycleRef.mounted) return;
    }
  }

  void _clearGroupEdits() {
    for (final stop in _groups.edits.values.toList()) {
      stop();
    }
    _groups.edits.clear();
  }
}
