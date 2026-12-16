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

  /// The groups the viewer gained whose mentions are not read yet, by the
  /// channel they are not read in; the read that runs them one after another,
  /// and its own backoff for one that fails, apart from the roster read's.
  /// [mentionDue] is a retry that came due in the background or offline.
  final mentionPending = <String, Set<String>>{};
  final mentionRetry = _Backoff();
  Future<void> mentionRead = Future.value();
  bool mentionDue = false;

  /// When, by the app's clock in Unix seconds, the group notices were last
  /// live: their subscription's last EOSE. A new connection asks for notices
  /// from then on. (Not advanced by a notice, which may be one of a replay
  /// not finished.)
  int? noticesLiveAt;

  /// Counts the times everything was forgotten, so a read begun before one
  /// can tell, and drop what it found instead of keeping it for the next
  /// community.
  int scopes = 0;

  /// The installed and saved groups together, the same set until either
  /// changes: it is asked for with every post judged.
  Set<String>? _unionOf, _unionWith, _union;
  Set<String> union(Set<String> installed, Set<String> cached) {
    if (!identical(_unionOf, installed) || !identical(_unionWith, cached)) {
      _unionOf = installed;
      _unionWith = cached;
      _union = {...installed, ...cached};
    }
    return _union!;
  }

  /// The mentionable groups the saved channel list says the viewer was in,
  /// judged with until the first complete read of them replaces them, and
  /// whether the groups are known at all (from that snapshot or a read), so
  /// that a snapshot saved before they are is saved as not knowing them.
  Set<String> cachedGroupIds = const {};
  bool groupsKnown = false;

  /// Whether the groups have been read, completely, in this session (or since
  /// the community or identity changed). The first such read is blind to what
  /// it gains over the saved list: a catch-up that ran before it, with only
  /// the saved groups, dropped a post that only a group made a mention
  /// wherever it was (the viewer may have joined a group while offline).
  bool installedOnce = false;

  /// Forgets everything, for another community or identity: nothing counted
  /// or queued for one carries into the next.
  void reset() {
    scopes++;
    cachedGroupIds = const {};
    _unionOf = _unionWith = _union = null;
    groupsKnown = false;
    installedOnce = false;
    mentionPending.clear();
    mentionRetry.cancel();
    mentionRead = Future.value();
    mentionDue = false;
    noticesLiveAt = null;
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

  /// The viewer's groups gained [gained]: the posts that name them are read
  /// from history (see [_readGroupMentions]), in the muted channels only: an
  /// unmuted channel counts what it holds as unread anyway, and the evidence
  /// kept there is judged again with the groups, both ways. Except when the
  /// groups were not known until now ([blind]): the catch-up then judged every
  /// channel without them, and dropped a post only a group made a mention (a
  /// reply in a thread never followed, say) wherever it was, so every channel
  /// is read. Nothing is read for no gain.
  void _groupsGained(Set<String> gained, {bool blind = false}) {
    final channels = state.value;
    if (gained.isEmpty || channels == null) return;
    final muted = _mutedChannelIds();
    for (final channel in channels) {
      if (channel.isMember &&
          !channel.isArchived &&
          (blind || muted.contains(channel.id))) {
        _groups.mentionPending.putIfAbsent(channel.id, () => {}).addAll(gained);
      }
    }
    unawaited(_runGroupMentionRead());
  }

  /// A failed read of group mentions comes due again, like [_retryGroupRead].
  void _retryGroupMentions() {
    if (!_lifecycleRef.mounted) return;
    if (!_mentionGateOpen()) {
      _groups.mentionDue = true;
      return;
    }
    _groups.mentionDue = false;
    unawaited(_runGroupMentionRead());
  }

  /// Whether the group mentions may be read now: in the foreground and
  /// connected. A read that finds it closed waits ([_GroupReads.mentionDue])
  /// for the foreground or a reconnect.
  bool _mentionGateOpen() =>
      _lifecycleRef.read(appForegroundProvider) &&
      _lifecycleRef.read(relaySessionProvider).status ==
          SessionStatus.connected;

  /// Reads the pending gained groups' mentions in the channels joined now,
  /// after the read before it. What it reads is taken out of the pending set
  /// first, so a gain that arrives meanwhile stays pending for the next read;
  /// only the channels that failed are put back, and retried on the backoff of
  /// their own.
  Future<void> _runGroupMentionRead() =>
      _groups.mentionRead = _groups.mentionRead.then((_) async {
        final channels = state.value;
        if (!_lifecycleRef.mounted || _groups.mentionPending.isEmpty) return;
        if (!_mentionGateOpen()) {
          _groups.mentionDue = true;
          return;
        }
        final scope = _groups.scopes;
        // A group the viewer has left since is not read for.
        final current = _mentionGroups();
        _groups.mentionPending.removeWhere((_, ids) {
          ids.retainAll(current);
          return ids.isEmpty;
        });
        if (_groups.mentionPending.isEmpty) return;
        final joined = {
          for (final channel in channels ?? const <Channel>[])
            if (channel.isMember && !channel.isArchived) channel.id: channel,
        };
        final taken = {
          for (final entry in _groups.mentionPending.entries)
            if (joined.containsKey(entry.key)) entry.key: entry.value,
        };
        _groups.mentionPending.clear();
        // Channels asked about the same groups go in one read.
        final byGroups =
            <String, ({Set<String> ids, List<Channel> channels})>{};
        for (final entry in taken.entries) {
          final key = (entry.value.toList()..sort()).join(',');
          (byGroups[key] ??= (
            ids: entry.value,
            channels: [],
          )).channels.add(joined[entry.key]!);
        }
        final failed = <String, Set<String>>{};
        var requestFailed = false;
        for (final group in byGroups.values) {
          var left = {for (final c in group.channels) c.id};
          try {
            final result = await _readGroupMentions(
              group.ids,
              group.channels,
              scope,
            );
            left = result.left;
            requestFailed |= result.requestFailed;
          } catch (error) {
            debugPrint('[ChannelsNotifier] group mentions failed: $error');
            requestFailed = true;
          }
          for (final id in left) {
            failed[id] = group.ids;
          }
        }
        // What failed in a community left meanwhile is not the next one's.
        if (!_lifecycleRef.mounted || scope != _groups.scopes) return;
        for (final entry in failed.entries) {
          _groups.mentionPending
              .putIfAbsent(entry.key, () => {})
              .addAll(entry.value);
        }
        // A retry is for requests that failed: what was parked for the
        // foreground waits for it, with no timer.
        if (requestFailed) {
          _groups.mentionRetry.schedule(_retryGroupMentions);
        } else if (_groups.mentionPending.isEmpty) {
          _groups.mentionRetry.cancel();
        }
      });

  /// Reads, from history, the posts that name any of [groupIds] in
  /// [channels], and judges each as the unread catch-up judges a post, so
  /// threads, mutes and read marks decide what counts. A post was judged
  /// with the groups known when it arrived: one that only a group made a
  /// mention was dropped, in a muted channel or an unfollowed thread, and no
  /// later group can bring it back but this read. Each channel is asked for
  /// exactly the window the catch-up judges (everything after its read mark,
  /// newest [_unreadCatchUpLimit]), by the `g` tag, so ordinary traffic cannot
  /// crowd a quiet channel out; the filters go out batched, up to the relay's
  /// cap of channels to a request. The read goes to the writer pool
  /// (`consistency: strong`): the post that gained the group may be a live one
  /// a replica has not heard of, and only the HTTP query honors that, so there
  /// is no websocket fallback, which would read a replica. What each request
  /// answers is applied (a refresh of the same community does not retire the
  /// read; leaving it does); before each wave the app is checked to be in front
  /// and connected, and groups the viewer has left are dropped. Returns the
  /// channels still to read (`left`): those of the requests that failed or
  /// never went, or all of them when the community was left; and whether a
  /// request failed (as against a read parked for the foreground).
  Future<({Set<String> left, bool requestFailed})> _readGroupMentions(
    Set<String> groupIds,
    List<Channel> channels,
    int scope,
  ) async {
    final all = {for (final channel in channels) channel.id};
    final myPk = _lifecycleRef.read(myPubkeyProvider);
    if (myPk == null || channels.isEmpty || groupIds.isEmpty) {
      return (left: <String>{}, requestFailed: false);
    }
    final byId = {for (final channel in channels) channel.id: channel};
    final now = currentUnixSeconds();
    final readAt = {
      for (final channel in channels)
        channel.id: _lifecycleRef
            .read(readStateProvider)
            .effectiveTimestamp(channel.id, now: now),
    };
    final gained = groupIds.toList()..sort();
    // One request is a run of channels, for a run of groups.
    final jobs = [
      for (var g = 0; g < gained.length; g += kMaxExplicitChannelValues)
        for (var c = 0; c < channels.length; c += kMaxExplicitChannelValues)
          (
            groups: gained.sublist(
              g,
              min(g + kMaxExplicitChannelValues, gained.length),
            ),
            channels: channels.sublist(
              c,
              min(c + kMaxExplicitChannelValues, channels.length),
            ),
          ),
    ];
    final session = _lifecycleRef.read(relaySessionProvider.notifier);
    final failed = <String>{};
    var requestFailed = false;
    final events = <NostrEvent>[];
    for (
      var start = 0;
      start < jobs.length;
      start += _historyRequestConcurrency
    ) {
      final wave = jobs.sublist(
        start,
        min(start + _historyRequestConcurrency, jobs.length),
      );
      // A community switch rebuilds the session under this read: a request
      // sent now would carry this scope's groups, channels and read marks to
      // the next one's relay. Retired, none is sent. (A refresh of the same
      // community does not retire it: what was answered stands.)
      if (scope != _groups.scopes || !_lifecycleRef.mounted) {
        return (left: all, requestFailed: false);
      }
      // The app went to the background or the connection was lost: what is
      // left waits, as a retry does.
      if (!_mentionGateOpen()) {
        _groups.mentionDue = true;
        failed.addAll([
          for (final job in jobs.sublist(start))
            for (final channel in job.channels) channel.id,
        ]);
        break;
      }
      // A group the viewer has left since is not read for, nor is a channel
      // it has left.
      final current = _mentionGroups();
      final joinedNow = _joinedChannelIds();
      await Future.wait([
        for (final job in wave)
          () async {
            final ids = [
              for (final id in job.groups)
                if (current.contains(id)) id,
            ];
            final inJob = [
              for (final channel in job.channels)
                if (joinedNow.contains(channel.id)) channel,
            ];
            if (ids.isEmpty || inJob.isEmpty) return;
            final request = [
              for (final channel in inJob)
                NostrFilter(
                  kinds: EventKind.channelMessageEventKinds,
                  tags: {
                    '#g': ids,
                    '#h': [channel.id],
                  },
                  since: (readAt[channel.id] ?? -1) + 1,
                  limit: _unreadCatchUpLimit,
                  extensions: const {'consistency': 'strong'},
                ),
            ];
            try {
              events.addAll(await session.queryRelay(request));
            } catch (error) {
              debugPrint('[ChannelsNotifier] group mentions failed: $error');
              requestFailed = true;
              failed.addAll([for (final channel in inJob) channel.id]);
            }
          }(),
      ]);
    }
    if (scope != _groups.scopes || !_lifecycleRef.mounted) {
      return (left: all, requestFailed: false);
    }
    final joinedNow = _joinedChannelIds();
    final mutedChannelIds = _mutedChannelIds();
    final follows = _lifecycleRef.read(threadFollowsProvider);
    final recordedAt = <String, int>{};
    for (final event in events) {
      final channel = byId[event.channelId];
      // A channel left while the read was out is not recorded into.
      if (channel == null || !joinedNow.contains(channel.id)) continue;
      if (_judgeHistoryEvent(
        event,
        channel,
        myPk,
        readAt[channel.id],
        mutedChannelIds,
        follows,
      )) {
        recordedAt[channel.id] = max(
          recordedAt[channel.id] ?? 0,
          event.createdAt,
        );
      }
    }
    if (recordedAt.isNotEmpty) _publishUnreadCatchUp(recordedAt);
    return (left: failed, requestFailed: requestFailed);
  }

  /// The channels the viewer is in now, not archived.
  Set<String> _joinedChannelIds() => {
    for (final channel in state.value ?? const <Channel>[])
      if (channel.isMember && !channel.isArchived) channel.id,
  };

  /// Judges one post read from history as the unread catch-up does, and
  /// records it as unread when it counts. Returns whether it was recorded.
  bool _judgeHistoryEvent(
    NostrEvent event,
    Channel channel,
    String myPk,
    int? readAt,
    Set<String> mutedChannelIds,
    ThreadFollowsState follows,
  ) {
    if (!EventKind.channelMessageEventKinds.contains(event.kind) ||
        event.pubkey.toLowerCase() == myPk.toLowerCase() ||
        (readAt != null && event.createdAt <= readAt) ||
        _unscopedUnreadDeletedIds.contains(event.id) ||
        _unreadDeletedIdsByChannel[channel.id]?.contains(event.id) == true ||
        isQuietAgentMessage(event.tags)) {
      return false;
    }
    if (!shouldNotifyForEvent(
      event,
      myPk,
      groups: _mentionGroups(),
      participatedRootIds: _participatedRootIds,
      followedRootIds: follows.followedRootIds,
      authoredRootIds: _authoredRootIds,
      mutedRootIds: _unfollowedRootIdsIn(
        channel.isDm,
        mutedChannelIds.contains(channel.id),
        follows.unfollowedRootIds,
      ),
      mutedChannelIds: mutedChannelIds,
      channelId: channel.id,
    )) {
      return false;
    }
    return _recordUnreadEvent(channel, event, myPk).recorded;
  }

  /// The app's clock in Unix seconds, for when the group notices were live.
  int _noticeClockSeconds() =>
      _lifecycleRef
          .read(channelDirectoryClockProvider)()
          .millisecondsSinceEpoch ~/
      1000;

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
    if (_groups.mentionDue) _retryGroupMentions();
  }

  /// Reads the groups again when the relay starts (or stops) routing group
  /// mentions after a list read has already run without (or with) them. The
  /// channel list is not read again: only the groups, whose arrival also
  /// recovers what the unread catch-up could not judge (see
  /// [_readGroupMentions]).
  void _listenGroupsEnabled() {
    _lifecycleRef.listen(
      // Null while the relay's document is unread.
      mentionableGroupsRelayProvider.select(
        (info) => info.isLoading ? null : info.value?.self != null,
      ),
      (previous, enabled) {
        if (enabled == null || _groups.enabledSeen == null) return;
        // The document, read at last, confirms groups are off: what was saved
        // of them goes (see [_installGroupsWhenRead]).
        if (previous == null && !enabled) {
          _groups.enabledSeen = false;
          _groupNotices.clear();
          _readGroupsSoon();
          return;
        }
        if (enabled == _groups.enabledSeen) return;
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
    // A retry of the mentions that came due offline runs now that the
    // connection is back and this refresh has its fence.
    if (_groups.mentionDue) _retryGroupMentions();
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
            ensureCurrent: fence.ensureCurrent,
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
        _readGroupMetadata(session, ids, relaySelf, strong: strong),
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
  /// metadata. Null when the read fails. A [strong] read goes to the writer,
  /// over HTTP (a WebSocket REQ reads replicas), as the roster read it follows
  /// did: a group just created or turned on may not be on a replica yet, and
  /// would install as off.
  Future<Map<String, MentionableGroup>?> _readGroupMetadata(
    RelaySessionNotifier session,
    Set<String> ids,
    String relaySelf, {
    bool strong = false,
  }) async {
    if (ids.isEmpty) return const {};
    final sorted = ids.toList()..sort();
    try {
      final events = await Future.wait([
        for (
          var start = 0;
          start < sorted.length;
          start += kMaxExplicitChannelValues
        )
          () {
            final filter = NostrFilter(
              kinds: const [39000],
              authors: [relaySelf],
              tags: {
                '#d': sorted.sublist(
                  start,
                  min(start + kMaxExplicitChannelValues, sorted.length),
                ),
              },
              limit: min(kMaxExplicitChannelValues, sorted.length - start),
              extensions: strong ? const {'consistency': 'strong'} : const {},
            );
            return strong
                ? session.queryRelay([filter])
                : session.fetchHistory(filter);
          }(),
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
      // No document yet is not a relay without groups: what was saved of them
      // stands until it says so.
      if (author == null &&
          _lifecycleRef.read(mentionableGroupsRelayProvider).isLoading) {
        return;
      }
      if (author != null && read == null) {
        _groups.retry.schedule(_retryGroupRead);
        return;
      }
      // What was judged with until now: the installed groups, and the saved
      // list's.
      final before = _mentionGroups();
      final providerBefore = _lifecycleRef.read(myMentionableGroupsProvider);
      final blind = !_groups.installedOnce;
      final unknown = !_groups.groupsKnown;
      _lifecycleRef
          .read(channelGroupsProvider.notifier)
          .install(fence.scope, read?.groups ?? const {});
      if (author != null && !read!.complete) {
        _groups.retry.schedule(_retryGroupRead);
        return;
      }
      // Only a complete read has seen the notices it began with: after one
      // that failed, the retry still reads from the writer.
      if (read != null) {
        _groups.noticesRead = max(_groups.noticesRead, read.notices);
      }
      _groups.retry.cancel();
      _groups.retryDue = false;
      // The groups are read: the saved list's are done with, and those beyond
      // what was judged with are gained. A group set that changed is saved.
      final hadSaved = _groups.cachedGroupIds.isNotEmpty;
      _groups.cachedGroupIds = const {};
      _groups.groupsKnown = true;
      _groups.installedOnce = true;
      final installed = _mentionGroups();
      // The installed groups may be none, as they were: the listener then
      // hears of no change, and nothing tells the kept evidence that the saved
      // groups it was judged with are gone, so it is judged again, and shown
      // so, here. (When they changed, the listener does it.)
      if (hadSaved &&
          !setEquals(before, installed) &&
          setEquals(
            providerBefore,
            _lifecycleRef.read(myMentionableGroupsProvider),
          )) {
        _rejudgeGroupMentions();
        state = state.whenData((channels) => List<Channel>.of(channels));
      }
      _groupsGained(installed.difference(before), blind: blind);
      final channels = state.value;
      // Saved when the groups became known too, though they are none: the
      // next launch then knows that, and is not blind.
      if (channels != null && (unknown || !setEquals(before, installed))) {
        _saveSnapshot?.call(channels, _hiddenDmIds);
      }
    } catch (error) {
      debugPrint('[ChannelsNotifier] group install failed: $error');
    }
  }
}
