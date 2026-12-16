part of 'channels_provider.dart';

/// The channel list is the one authority on membership, groups included: it
/// reads the groups the viewer is in beside its channels, in the same
/// refresh and under the same fence, so a stale group read never replaces a
/// fresh one. Group ids live only in [channelGroupsProvider]; they never
/// enter the channel list, its live `#h` chunks, or its unread, latest
/// message and huddle reads.
class _GroupReads {
  /// A group join or leave notice came in (or may have been missed, while
  /// disconnected) since the rosters were last read: the next read goes to
  /// the writer pool.
  bool noticed = false;

  /// Whether the last read had a relay that routes group mentions, or null
  /// before the first.
  bool? enabledSeen;

  /// Unread messages that name a group and that the unread catch-up did not
  /// admit, by channel and message id. Which groups the viewer is in can
  /// arrive after that read, and then admits them (see
  /// [_ChannelThreadFollows._rejudgeGroupMentions]).
  final skipped = <String, Map<String, NostrEvent>>{};
}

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
  /// Keeps [event], which the unread catch-up did not admit, to judge again
  /// once the viewer's groups are known, if it names a group.
  void _retainGroupSkip(String channelId, NostrEvent event) {
    if (readGroupMentionTags(event.tags).isEmpty) return;
    final skipped = _groups.skipped.putIfAbsent(channelId, () => {});
    if (skipped.length < _unreadCatchUpLimit) skipped[event.id] = event;
  }

  /// Reads again when the relay starts (or stops) routing group mentions
  /// after a list read has already run without (or with) groups.
  void _listenGroupsEnabled() {
    _lifecycleRef.listen(
      mentionableGroupsRelayProvider.select((info) => info.value?.self != null),
      (_, enabled) {
        if (_groups.enabledSeen == null || enabled == _groups.enabledSeen) {
          return;
        }
        if (!enabled) _groupNotices.clear();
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
      return (null, Future.value());
    }
    unawaited(_subscribeGroupNotices(myPk));
    return (author, _readGroups(fence, session, myPk, author));
  }

  /// The viewer's groups: rosters naming it, and their metadata. Null when
  /// the roster read fails, which leaves the groups as they were. Never
  /// throws: the caller checks its fence before the result is written.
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
            // After a notice a replica can still list a group the viewer
            // has left.
            strong: strong,
          ),
        ),
        kind: 39002,
      );
      final ids = {for (final roster in rosters) ?roster.getTagValue('d')};
      final previous = _lifecycleRef.read(channelGroupsProvider);
      final metadata = await _fenced(
        fence,
        _readGroupMetadata(session, ids, relaySelf),
      );
      read = true;
      return _GroupsRead({
        for (final id in ids)
          id: MyGroup(
            group: metadata == null ? previous[id]?.group : metadata[id],
          ),
      }, complete: metadata != null);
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

  /// Waits for a refresh's group read and installs it, if the refresh is
  /// still the newest then: a read superseded meanwhile, or one for another
  /// community or identity, writes nothing. A failed or partial read reads the
  /// list again.
  void _installGroupsWhenRead(
    _ChannelRefreshFence fence,
    (String?, Future<_GroupsRead?>) groupRead,
  ) {
    final (author, request) = groupRead;
    unawaited(() async {
      final read = await request;
      if (!fence.isCurrent) return;
      if (author != null && read == null) {
        _channelListChanges++;
        _listReadRetry.schedule(_readListIfChanged);
        return;
      }
      _lifecycleRef
          .read(channelGroupsProvider.notifier)
          .install(fence.scope, read?.groups ?? const {});
      if (author != null && !read!.complete) {
        _channelListChanges++;
        _listReadRetry.schedule(_readListIfChanged);
      }
    }());
  }
}
