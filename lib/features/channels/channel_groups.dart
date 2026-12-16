part of 'channels_provider.dart';

// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The channel list is the one authority on membership, groups included: it
/// reads the groups the viewer is in beside its channels, in the same
/// refresh and under the same fence, so a stale group read never replaces a
/// fresh one. Group ids live only in [channelGroupsProvider]; they never
/// enter the channel list, its live `#h` chunks, or its unread, latest
/// message and huddle reads.
class _GroupReads {
  /// How many group join or leave notices came in, and how many of them a
  /// roster read that installed had seen. While the first is ahead, every
  /// roster read goes to the writer pool, because a replica can still list
  /// the old roster: a read that fails, or is superseded before it installs,
  /// leaves it so for the next one, from any trigger. Reads after a
  /// reconnect or a reopened subscription are no notice: they read a replica.
  int notices = 0;
  int noticesRead = 0;

  /// The fence a read is queued under, which has not started, so another
  /// trigger under it needs none.
  _ChannelRefreshFence? queued;

  /// Whether a kept unread message names a group, so what counts as unread
  /// depends on the viewer's groups (see [_admittedObserved]).
  bool observedNamesGroup = false;

  /// Backs off a failed or incomplete group read, which is then read again
  /// by itself: it never schedules a channel list read.
  final retry = _Backoff();

  /// A retry came due while the app was in the background or offline, so it
  /// waits for the foreground and a connection instead of failing again.
  bool retryDue = false;

  /// Whether the last read had a relay that routes group mentions, or null
  /// before the first.
  bool? enabledSeen;

  /// The newest refresh's fence, which later group reads run under.
  _ChannelRefreshFence? fence;

  /// Completes once the last group read, of any kind, has: later reads wait
  /// for it, so two never answer out of order.
  Future<void> latest = Future.value();

  /// Forgets everything, for another community or identity: nothing counted
  /// or queued for one carries into the next.
  void reset() {
    notices = 0;
    noticesRead = 0;
    queued = null;
    observedNamesGroup = false;
    retry.cancel();
    retryDue = false;
    enabledSeen = null;
    fence = null;
    latest = Future.value();
  }
}

/// The viewer's groups as one read saw them. [complete] is false when some
/// part of the read failed, so the groups are read again later. [notices] is
/// how many group notices had come in when the read began.
class _GroupsRead {
  final Map<String, MyGroup> groups;
  final bool complete;
  final int notices;

  const _GroupsRead(
    this.groups, {
    required this.complete,
    required this.notices,
  });
}

extension _ChannelGroupReads on ChannelsNotifier {
  /// Runs [read] once the group reads before it have finished, so two reads
  /// never answer out of order. [read] never throws out of here.
  Future<void> _afterGroupReads(Future<void> Function() read) =>
      _groups.latest = _groups.latest.then((_) async {
        if (!_lifecycleRef.mounted) return;
        try {
          await read();
        } catch (error) {
          if (error is! StaleChannelRefresh) {
            debugPrint('[ChannelsNotifier] group re-read failed: $error');
          }
        }
      });

  /// Reads the viewer's groups again (rosters, then metadata) and installs
  /// them, after the group reads before it, under the newest refresh's fence
  /// as it is now: a refresh that starts before this runs reads them itself,
  /// so this then reads nothing. A read already queued under the same fence
  /// covers this one. It never reads the channel list. [strong] counts a
  /// notice, which sends roster reads to the writer pool until one installs.
  void _readGroupsSoon({bool strong = false}) {
    if (strong) _groups.notices++;
    final fence = _groups.fence;
    if (fence == null || identical(_groups.queued, fence)) return;
    _groups.queued = fence;
    _afterGroupReads(() async {
      if (identical(_groups.queued, fence)) _groups.queued = null;
      final myPk = _lifecycleRef.read(myPubkeyProvider);
      if (myPk == null || !fence.isCurrent) return;
      final author = _lifecycleRef
          .read(mentionableGroupsRelayProvider)
          .value
          ?.self;
      await _installGroupsWhenRead(
        fence,
        author,
        author == null
            ? Future.value()
            : _readGroups(
                fence,
                _lifecycleRef.read(relaySessionProvider.notifier),
                myPk,
                author,
              ),
      );
    });
  }

  /// A failed group read comes due again. In the background or offline it
  /// would only fail again and back off further, so it waits instead, as the
  /// channel list's retry does, and [_resumeGroupRetry] runs it on return.
  void _retryGroupRead() {
    if (!_lifecycleRef.mounted) return;
    if (!_lifecycleRef.read(appForegroundProvider) ||
        _lifecycleRef.read(relaySessionProvider).status !=
            SessionStatus.connected) {
      _groups.retryDue = true;
      return;
    }
    _groups.retryDue = false;
    _readGroupsSoon();
  }

  /// The app is in the foreground again: a group read that came due while it
  /// was not runs now. (A reconnect reads the groups with its own refresh.)
  void _resumeGroupRetry() {
    if (_groups.retryDue) _retryGroupRead();
  }

  /// Runs the unread catch-up again, after the one before it, over the
  /// channels as listed now.
  void _catchUpAgain(_ChannelRefreshFence fence) {
    final channels = state.value;
    if (channels == null || !fence.isCurrent) return;
    final version = _subscriptionVersion;
    _unreadCatchUp = _unreadCatchUp.then(
      (_) => _catchUpUnreadEvents(channels, fence, version),
    );
    _notifyUnreadReadinessChanged();
    unawaited(_unreadCatchUp);
  }

  /// Reads the groups again when the relay starts (or stops) routing group
  /// mentions after a list read has already run without (or with) them. The
  /// channel list is not read again: only the groups, whose arrival also
  /// recovers what the unread catch-up could not judge (see
  /// [_recoverGroupMentions]).
  void _listenGroupsEnabled() {
    _lifecycleRef.listen(
      mentionableGroupsRelayProvider.select((info) => info.value?.self != null),
      (_, enabled) {
        if (_groups.enabledSeen == null || enabled == _groups.enabledSeen) {
          return;
        }
        _groups.enabledSeen = enabled;
        final myPk = _lifecycleRef.read(myPubkeyProvider);
        if (enabled && myPk != null) {
          unawaited(_subscribeGroupNotices(myPk));
        } else {
          _groupNotices.clear();
        }
        _readGroupsSoon();
      },
    );
  }

  /// Starts a refresh's group read, beside its channel reads: opens the
  /// group notices and reads the groups, only from a relay that routes group
  /// mentions. The groups install as soon as they are read, never holding the
  /// channel list back.
  void _beginGroupRead(
    _ChannelRefreshFence fence,
    RelaySessionNotifier session,
    String myPk,
  ) {
    final author = _lifecycleRef
        .read(mentionableGroupsRelayProvider)
        .value
        ?.self;
    _groups.enabledSeen = author != null;
    _groups.fence = fence;
    _groups.retryDue = false;
    if (author == null) {
      _groupNotices.clear();
      _groups.latest = _installGroupsWhenRead(fence, null, Future.value());
      return;
    }
    unawaited(_subscribeGroupNotices(myPk));
    _groups.latest = _installGroupsWhenRead(
      fence,
      author,
      _readGroups(fence, session, myPk, author),
    );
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
    final noticed = _groups.notices;
    final strong = noticed > _groups.noticesRead;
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
      // A group the relay's answer lacks is off. When there is no answer,
      // nothing is known: a group keeps what it had, and one never read
      // stays unknown rather than off.
      return _GroupsRead(
        {
          for (final id in ids)
            id: metadata == null
                ? previous[id] ?? const MyGroup(unknown: true)
                : MyGroup(group: metadata[id]),
        },
        complete: metadata != null,
        notices: noticed,
      );
    } catch (error) {
      if (error is! StaleChannelRefresh) {
        debugPrint('[ChannelsNotifier] group read failed: $error');
      }
      return null;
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

  /// Waits for a group read and installs it, if its refresh is still the
  /// newest then: a read superseded meanwhile, or one for another community
  /// or identity, writes nothing. A failed or partial read is read again with
  /// backoff, the groups alone. Never throws.
  Future<void> _installGroupsWhenRead(
    _ChannelRefreshFence fence,
    String? author,
    Future<_GroupsRead?> request,
  ) async {
    try {
      final read = await request;
      if (!fence.isCurrent) return;
      if (author != null && read == null) {
        _groups.retry.schedule(_retryGroupRead);
        return;
      }
      _lifecycleRef
          .read(channelGroupsProvider.notifier)
          .install(fence.scope, read?.groups ?? const {});
      if (read != null) {
        _groups.noticesRead = max(_groups.noticesRead, read.notices);
      }
      if (author != null && !read!.complete) {
        _groups.retry.schedule(_retryGroupRead);
        return;
      }
      _groups.retry.cancel();
      _groups.retryDue = false;
    } catch (error) {
      debugPrint('[ChannelsNotifier] group install failed: $error');
    }
  }
}
