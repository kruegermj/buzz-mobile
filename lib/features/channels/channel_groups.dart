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

  /// Group notices may have been missed (a connection dropped, or the notice
  /// subscription reopened), so the viewer may have left and rejoined a
  /// group in the gap: the next read reads join times again, even for the
  /// same set of groups.
  bool timesStale = false;

  /// A join-time read failed, so those groups count from the start of the
  /// history (an unknown join time) until a read succeeds.
  bool joinTimesPending = false;

  /// Whether the last read had a relay that routes group mentions, or null
  /// before the first.
  bool? enabledSeen;

  /// The live metadata-edit subscriptions, by the group ids each names.
  final edits = <String, void Function()>{};

  /// The groups the edit subscriptions are for as of the newest sync, and
  /// the number of that sync: an older sync stops opening chunks the moment
  /// a newer one has replaced the groups.
  Set<String> wanted = const {};
  Set<String> wantedKeys = const {};
  int editsGeneration = 0;

  /// Reopens an edit subscription the relay closed for capacity.
  final editsRetry = _Backoff();
}

/// What the viewer's membership notices say: when it joined each group it is
/// in, and the groups whose latest notice is a leave.
typedef _GroupNotices = ({Map<String, int> joinedAt, Map<String, int> leftAt});

/// The viewer's groups as one refresh read them. [complete] is false when
/// some part of the read failed, so the list reads again later.
class _GroupsRead {
  final Map<String, MyGroup> groups;
  final bool complete;

  const _GroupsRead(this.groups, {required this.complete});
}

/// What the composer asks of the channel list when a send's group tags were
/// refused.
extension ChannelGroupsRefresh on ChannelsNotifier {
  /// Schedules a list read, which reads the viewer's groups' metadata again,
  /// coalesced with the other reads waiting.
  void readGroupsAgain() => _noteListChanged();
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
    final stale = _groups.timesStale;
    _groups.noticed = false;
    _groups.timesStale = false;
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
            // After a gap the notices may have been missed, and a replica
            // can still list a group the viewer has left.
            strong: strong || stale,
          ),
        ),
        kind: 39002,
      );
      final rosterAt = <String, int>{
        for (final roster in rosters)
          ?roster.getTagValue('d'): roster.createdAt,
      };
      final ids = rosterAt.keys.toSet();
      // The edits of these groups are followed, every batch of them, before
      // their metadata is read, so one made after that read is not missed. A
      // batch that fails to open is retried, and its reopening reads the
      // list again.
      if (_lifecycleRef.read(relaySessionProvider).status ==
              SessionStatus.connected &&
          fence.isCurrent) {
        await _fenced(fence, _syncGroupEdits(ids));
      }
      final previous = _lifecycleRef.read(channelGroupsProvider);
      // Join times are read when the group set changes, and when notices
      // may have been missed: the rosters carry none.
      // With no groups there is nothing to date, and nothing to read.
      final needTimes =
          ids.isNotEmpty &&
          (strong ||
              stale ||
              _groups.joinTimesPending ||
              !setEquals(ids, previous.keys.toSet()));
      final metas = _readGroupMetadata(session, ids, relaySelf);
      final times = needTimes
          ? _readGroupJoinTimes(session, myPk)
          : Future<_GroupNotices?>.value(null);
      final metadata = await _fenced(fence, metas);
      final noticed = await _fenced(fence, times);
      final joined = noticed?.joinedAt;
      read = true;
      _groups.joinTimesPending = needTimes && joined == null;
      return _GroupsRead({
        for (final id in ids)
          // A roster older than the viewer's latest leave (a replica that
          // hasn't caught up) doesn't count; one written since does, even if
          // no join notice came with it.
          if ((noticed?.leftAt[id] ?? -1) <= rosterAt[id]!)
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
      if (!read) {
        _groups.noticed = _groups.noticed || strong;
        _groups.timesStale = _groups.timesStale || stale;
      }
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
  /// the time mentions count from. Read from the writer pool. Null when the
  /// read fails.
  Future<_GroupNotices?> _readGroupJoinTimes(
    RelaySessionNotifier session,
    String myPk,
  ) async {
    try {
      // From the writer pool: a replica that has the leave but not the
      // rejoin would give no join time, and the old one would not be
      // replaced.
      final notices = [
        for (final page in await Future.wait([
          for (final kind in const [
            EventKind.memberAddedNotification,
            EventKind.memberRemovedNotification,
          ])
            _fetchPaginatedChannelEvents(
              session,
              kind: kind,
              tags: {
                '#p': [myPk],
                '#t': const ['group'],
              },
              operation: 'Group join times',
              strong: true,
            ),
        ]))
          ...page,
      ];
      final joinedAt = <String, int>{};
      final leftAt = <String, int>{};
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
          leftAt[id] = notice.createdAt;
        } else if (notice.kind == EventKind.memberAddedNotification) {
          joinedAt.putIfAbsent(id, () => notice.createdAt);
          leftAt.remove(id);
        }
      }
      return (joinedAt: joinedAt, leftAt: leftAt);
    } catch (error) {
      debugPrint('[ChannelsNotifier] group join times failed: $error');
      return null;
    }
  }

  /// Waits for a refresh's group read and installs it, if the refresh is
  /// still the newest then: a read superseded meanwhile, or one for another
  /// community or identity, writes nothing. A failed or partial read reads the
  /// list again.
  void _installGroupsWhenRead(
    _ChannelRefreshFence fence,
    (String?, Future<_GroupsRead?>) groupRead, {
    required bool subscribeLive,
  }) {
    final (author, request) = groupRead;
    unawaited(() async {
      final read = await request;
      if (!fence.isCurrent) return;
      _installGroups(fence, read, author, subscribeLive: subscribeLive);
      if (author == null) return;
      if (read == null || !read.complete) {
        _channelListChanges++;
        _listReadRetry.schedule(_readListIfChanged);
      }
    }());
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
  /// own groups, replays nothing, and follows the set as it changes. One the
  /// relay closes for capacity is retried with backoff, as the notice
  /// subscriptions are; one it refuses for another reason would be refused
  /// again, so the next list read (each launch, resume, reconnect and change)
  /// is what tries it afresh.
  Future<void> _syncGroupEdits(
    Set<String> ids, {
    bool reopening = false,
  }) async {
    var opened = false;
    final generation = ++_groups.editsGeneration;
    _groups.wanted = ids;
    final desired = {
      for (final chunk in chunkChannelIdsForLiveSubscriptions(ids))
        _liveChunkKey(chunk): chunk,
    };
    _groups.wantedKeys = desired.keys.toSet();
    for (final key in _groups.edits.keys.toList()) {
      if (!desired.containsKey(key)) _groups.edits.remove(key)?.call();
    }
    final session = _lifecycleRef.read(relaySessionProvider.notifier);
    for (final MapEntry(key: key, value: chunk) in desired.entries) {
      // A newer sync has replaced the groups: what is left of this one's
      // chunks is its to open, not this one's.
      if (generation != _groups.editsGeneration) return;
      if (_groups.edits.containsKey(key)) continue;
      void Function() stop = () {};
      void stopped() => stop();
      _groups.edits[key] = stopped;
      var interrupted = false;
      var closed = false;
      // Whether the subscription is registered: its first EOSE came, or the
      // wait for it ended. [subscribeWithStatus] gives up after half a
      // second, and a relay slow to admit the follow may read the group
      // metadata before it does, so an edit landing in that gap is in
      // neither the read nor the stream.
      var registered = false;
      var returned = false;
      try {
        stop = await session.subscribeWithStatus(
          NostrFilter(
            kinds: const [EventKind.nip29EditMetadata],
            tags: {'#h': chunk},
            limit: 0,
          ),
          (_) => _noteListChanged(),
          onClosed: (message) {
            closed = true;
            if (identical(_groups.edits[key], stopped)) {
              _groups.edits.remove(key);
              if (_isRelayCapacityClose(message)) _retryGroupEdits();
            }
          },
          // Edits sent while it was down are not replayed.
          onStatusChanged: (status) {
            if (status == RelaySubscriptionStatus.retrying) {
              interrupted = true;
            } else if (interrupted) {
              interrupted = false;
              _noteListChanged();
            } else if (!registered) {
              // Registered after the wait ended: read the list once more,
              // coalesced with the other chunks' and the list's own.
              registered = true;
              if (returned) _noteListChanged();
            }
          },
        );
        returned = true;
        opened = true;
        final current = identical(_groups.edits[key], stopped);
        if (!_lifecycleRef.mounted ||
            !current ||
            !_groups.wantedKeys.contains(key)) {
          stop();
          if (current) _groups.edits.remove(key);
        }
      } catch (error) {
        if (identical(_groups.edits[key], stopped)) {
          _groups.edits.remove(key);
          if (!closed) _retryGroupEdits();
        }
        debugPrint('[ChannelsNotifier] group edits failed: $error');
      }
      if (!_lifecycleRef.mounted) return;
    }
    if (generation == _groups.editsGeneration) _groups.editsRetry.opened();
    // Edits sent while it was down are not replayed: a reopening reads the
    // list, as the notice subscriptions' does.
    if (reopening && opened) _noteListChanged();
  }

  void _retryGroupEdits() {
    _groups.editsRetry.schedule(() {
      if (!_lifecycleRef.mounted ||
          _lifecycleRef.read(relaySessionProvider).status !=
              SessionStatus.connected) {
        return;
      }
      unawaited(_syncGroupEdits(_groups.wanted, reopening: true));
    });
  }

  void _clearGroupEdits() {
    _groups.editsGeneration++;
    _groups.wanted = const {};
    _groups.wantedKeys = const {};
    _groups.editsRetry.cancel();
    for (final stop in _groups.edits.values.toList()) {
      stop();
    }
    _groups.edits.clear();
  }
}
