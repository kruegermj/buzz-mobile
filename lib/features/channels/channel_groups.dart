part of 'channels_provider.dart';

// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The most posts naming a group that the catch-up keeps for a channel, to
/// judge again when the groups install.
const _keptGroupPostsPerChannel = 50;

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

  /// The same for edits of a group's metadata, which no notice goes with
  /// (an admin turning mentions on for a member already in): while the first
  /// is ahead, every metadata read goes to the writer pool, a replica may
  /// still show the group as off.
  int editsHeard = 0;
  int editsHeardRead = 0;

  /// The fence a read is queued under, which has not started, so another
  /// trigger under it needs none.
  _ChannelRefreshFence? queued;

  /// Whether a kept unread message names a group, so what counts as unread
  /// depends on the viewer's groups (see [_admittedObserved]).
  bool observedNamesGroup = false;

  /// Backs off a failed or incomplete group read, which is then read again
  /// by itself: it never schedules a channel list read.
  final retry = Backoff();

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

  /// A join-time read failed, so those groups count from the start of the
  /// history (an unknown join time) until a read succeeds.
  bool joinTimesPending = false;

  /// The live metadata-edit subscriptions, by the group ids each names.
  final edits = <String, void Function()>{};

  /// The groups the edit subscriptions are for as of the newest sync, and
  /// the number of that sync: an older sync stops opening chunks the moment
  /// a newer one has replaced the groups.
  Set<String> wanted = const {};
  Set<String> wantedKeys = const {};
  int editsGeneration = 0;

  /// Reopens an edit subscription the relay closed for capacity.
  final editsRetry = Backoff();

  /// An edit follow's retry came due in the background or offline.
  bool editsDue = false;

  /// When, by the app's clock in Unix seconds, the group notices were last
  /// live: their subscription's last EOSE. A new connection asks for notices
  /// from then on. (Not advanced by a notice, which may be one of a replay
  /// not finished.)
  int? noticesLiveAt;

  /// The scope the installed groups and the saved ids make together, the same
  /// map until either changes: it is asked for with every post judged. The
  /// saved ids carry no join time (null: they count every post until read).
  Set<String>? _savedOf;
  Map<String, int?>? _saved;
  Map<String, int?>? _unionOf, _union;
  Set<String>? _unionWith;
  Map<String, int?> scope(Map<String, int?> installed, Set<String> cached) {
    if (cached.isEmpty) return installed;
    if (!identical(_savedOf, cached)) {
      _savedOf = cached;
      _saved = {for (final id in cached) id: null};
    }
    if (installed.isEmpty) return _saved!;
    if (!identical(_unionOf, installed) || !identical(_unionWith, cached)) {
      _unionOf = installed;
      _unionWith = cached;
      _union = {..._saved!, ...installed};
    }
    return _union!;
  }

  /// Counts the times everything was forgotten, so a read begun before one
  /// can tell, and drop what it found instead of keeping it for the next
  /// community.
  int scopes = 0;

  /// The groups the viewer gained, held until this refresh's channel list has
  /// landed ([listFence] is the newest fence), and the channels they are not
  /// yet read in, with the read that runs them one after another, its own
  /// backoff for one that fails, and [mentionDue], a retry that came due in
  /// the background or offline.
  final gainHeld = <String>{};
  _ChannelRefreshFence? listFence;
  final mentionPending = <String, Set<String>>{};
  final mentionRetry = Backoff();
  Future<void> mentionRead = Future.value();
  bool mentionDue = false;

  /// The posts that name a group which the unread catch-up fetched and could
  /// not admit without it, by channel: the groups installing later judge them
  /// again, with no request.
  final kept = <String, Map<String, NostrEvent>>{};

  /// The channels whose kept posts overflowed: a post was dropped, so the
  /// kept ones no longer stand for what the catch-up fetched, and the channel
  /// is read from the writer for any gained group.
  final keptOverflowed = <String>{};

  /// The groups judged with as of the last complete read of the groups, while
  /// a partial one is installed after it: a gain is measured from there, so a
  /// read that failed in part does not consume it.
  Set<String>? gainBase;

  /// The mentionable groups the saved channel list says the viewer was in,
  /// judged with until the first complete read of them replaces them, and
  /// whether the groups are known at all (from that snapshot or a read), so
  /// that a snapshot saved before they are is saved as not knowing them.
  Set<String> cachedGroupIds = const {};
  bool groupsKnown = false;

  /// Forgets everything, for another community or identity: nothing counted
  /// or queued for one carries into the next.
  void reset() {
    scopes++;
    gainHeld.clear();
    listFence = null;
    mentionPending.clear();
    mentionRetry.cancel();
    mentionRead = Future.value();
    mentionDue = false;
    kept.clear();
    keptOverflowed.clear();
    gainBase = null;
    cachedGroupIds = const {};
    _savedOf = _saved = _unionOf = _unionWith = _union = null;
    groupsKnown = false;
    editsDue = false;
    noticesLiveAt = null;
    notices = 0;
    noticesRead = 0;
    editsHeard = 0;
    editsHeardRead = 0;
    joinTimesPending = false;
    editsRetry.cancel();
    queued = null;
    observedNamesGroup = false;
    retry.cancel();
    retryDue = false;
    enabledSeen = null;
    fence = null;
    latest = Future.value();
  }
}

/// What the viewer's membership notices say: when it joined each group it is
/// in, and the groups whose latest notice is a leave.
typedef _GroupNotices = ({Map<String, int> joinedAt, Map<String, int> leftAt});

/// The viewer's groups as one read saw them. [complete] is false when some
/// part of the read failed, so the groups are read again later. [notices] is
/// how many group notices, and [edits] how many metadata edits, had come in
/// when the read began.
class _GroupsRead {
  final Map<String, MyGroup> groups;
  final bool complete;
  final int notices;
  final int edits;

  const _GroupsRead(
    this.groups, {
    required this.complete,
    required this.notices,
    required this.edits,
  });
}

/// What Activity asks of the channel list when the relay closed a live group
/// subscription of the viewer's.
extension ChannelGroupsRead on ChannelsNotifier {
  /// Reads the viewer's groups again, group only, from the writer: the relay
  /// closes a `#g` REQ when the viewer is no longer in every group it names,
  /// which a replica may not have caught up with.
  void rereadGroups() => _readGroupsSoon(strong: true);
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
  /// notice, which sends roster reads to the writer pool until one installs;
  /// [edited] counts an edit of a group's metadata, which does the same for
  /// the metadata reads.
  void _readGroupsSoon({bool strong = false, bool edited = false}) {
    if (strong) _groups.notices++;
    if (edited) _groups.editsHeard++;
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

  /// The viewer's groups gained [gained]: what only a group made a mention is
  /// recovered, and only once this refresh's channel list has landed (the
  /// list restored from the snapshot may name channels the viewer has left
  /// and miss ones it joined). Gained ids wait for it ([_groupsListLanded]).
  void _groupsGained(Set<String> gained) {
    if (gained.isEmpty) return;
    _groups.gainHeld.addAll(gained);
    _runGainWhenReady();
  }

  /// This refresh's channel list has landed and its unread catch-up has
  /// finished (or failed): the channels the viewer is in are known, and what
  /// the catch-up fetched is in hand.
  void _groupsListLanded(_ChannelRefreshFence fence) {
    if (!identical(_groups.fence, fence)) return;
    _groups.listFence = fence;
    _runGainWhenReady();
  }

  /// Recovers the posts the gained groups make mentions, once the list is
  /// fresh. A post the unread catch-up fetched and could not admit, for want
  /// of the group, was kept: it is judged again here, with no request. Only
  /// the channels the catch-up could not cover go to the writer: those whose
  /// window failed, hit its limit or was skipped (a live post in a muted
  /// channel), and the muted ones, whose posts it does not count.
  void _runGainWhenReady() {
    final fence = _groups.fence;
    if (_groups.gainHeld.isEmpty ||
        fence == null ||
        !identical(_groups.listFence, fence)) {
      return;
    }
    final gained = {..._groups.gainHeld};
    _groups.gainHeld.clear();
    final channels = _joinedChannels();
    _rejudgeKeptPosts(gained, channels);
    final muted = _mutedChannelIds();
    for (final channel in channels) {
      // Covered only by the catch-up that released this read: a window an older
      // one left stands for a fetch this refresh did not make.
      final covered =
          identical(_completeWindows[channel.id]?.owner, _groups.listFence) &&
          !_groups.keptOverflowed.contains(channel.id);
      if (muted.contains(channel.id) || !covered) {
        _groups.mentionPending.putIfAbsent(channel.id, () => {}).addAll(gained);
      }
    }
    if (_groups.mentionPending.isNotEmpty) unawaited(_runGroupMentionRead());
  }

  /// Keeps a post that names a group and that the unread catch-up could not
  /// admit, the newest [_keptGroupPostsPerChannel] of a channel.
  void _keepGroupPost(String channelId, NostrEvent event) {
    final kept = _groups.kept.putIfAbsent(channelId, () => {});
    kept[event.id] = event;
    if (kept.length > _keptGroupPostsPerChannel) {
      final oldest = kept.values.reduce(
        (a, b) => a.createdAt <= b.createdAt ? a : b,
      );
      kept.remove(oldest.id);
      _groups.keptOverflowed.add(channelId);
    }
  }

  /// Judges again the kept posts that name a gained group, in the channels
  /// the viewer is in, and drops what was judged.
  void _rejudgeKeptPosts(Set<String> gained, List<Channel> channels) {
    final myPk = _lifecycleRef.read(myPubkeyProvider);
    if (myPk == null || _groups.kept.isEmpty) return;
    final byId = {for (final channel in channels) channel.id: channel};
    _groups.kept.removeWhere((id, _) => !byId.containsKey(id));
    final reads = _lifecycleRef.read(readStateProvider);
    final now = currentUnixSeconds();
    final muted = _mutedChannelIds();
    final follows = _lifecycleRef.read(threadFollowsProvider);
    final recordedAt = <String, int>{};
    for (final MapEntry(key: channelId, value: posts) in _groups.kept.entries) {
      final channel = byId[channelId]!;
      final readAt = reads.effectiveTimestamp(channelId, now: now);
      for (final event in posts.values.toList()) {
        if (!readGroupMentionTags(event.tags).any(gained.contains)) continue;
        posts.remove(event.id);
        if (_judgeHistoryEvent(event, channel, myPk, readAt, muted, follows)) {
          recordedAt[channelId] = max(
            recordedAt[channelId] ?? 0,
            event.createdAt,
          );
        }
      }
    }
    _groups.kept.removeWhere((_, posts) => posts.isEmpty);
    if (recordedAt.isNotEmpty) _publishUnreadCatchUp(recordedAt);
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
        final current = _mentionGroups().keys.toSet();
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
      final current = _mentionGroups().keys.toSet();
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
  List<Channel> _joinedChannels() => [
    for (final channel in state.value ?? const <Channel>[])
      if (channel.isMember && !channel.isArchived) channel,
  ];

  Set<String> _joinedChannelIds() => {
    for (final channel in _joinedChannels()) channel.id,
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
    if (_groups.editsDue) _reopenGroupEdits();
  }

  /// Reads the groups again when the relay starts (or stops) routing group
  /// mentions after a list read has already run without (or with) them. The
  /// channel list is not read again: only the groups.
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
          _clearGroupEdits();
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
      _clearGroupEdits();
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

  /// The viewer's groups: rosters naming it, their metadata, and when it
  /// joined each. Null when the roster read fails, which leaves the groups as
  /// they were. Never throws: the caller checks its fence before the result
  /// is written.
  Future<_GroupsRead?> _readGroups(
    _ChannelRefreshFence fence,
    RelaySessionNotifier session,
    String myPk,
    String relaySelf,
  ) async {
    final noticeCount = _groups.notices;
    final strong = noticeCount > _groups.noticesRead;
    final editCount = _groups.editsHeard;
    final strongMetadata = strong || editCount > _groups.editsHeardRead;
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
            // has left. Otherwise it is read from a replica: the join times,
            // from the writer, say what the roster cannot.
            strong: strong,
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
      // groups again.
      if (_lifecycleRef.read(relaySessionProvider).status ==
              SessionStatus.connected &&
          fence.isCurrent) {
        await _fenced(fence, _syncGroupEdits(ids, fence: fence));
      }
      final previous = _lifecycleRef.read(channelGroupsProvider);
      // Join times are read when the group set changes and after a notice
      // (a leave and rejoin while the connection was down comes back as the
      // notices the subscription replays): the rosters carry none. With no
      // groups there is nothing to date, and nothing to read.
      final needTimes =
          ids.isNotEmpty &&
          (strong ||
              _groups.joinTimesPending ||
              !setEquals(ids, previous.keys.toSet()));
      final metas = _readGroupMetadata(
        session,
        ids,
        relaySelf,
        fence,
        strong: strongMetadata,
      );
      final times = needTimes
          ? _readGroupJoinTimes(session, myPk, fence)
          : Future<_GroupNotices?>.value(null);
      // Both reads are awaited together: one that fails or is retired first
      // must not leave the other's error without a listener.
      final (metadata, noticed) = await _fenced(fence, (metas, times).wait);
      final joined = noticed?.joinedAt;
      _groups.joinTimesPending = needTimes && joined == null;
      // A group the relay's answer lacks is off. When there is no answer,
      // nothing is known: a group keeps what it had, and one never read
      // stays unknown rather than off.
      return _GroupsRead(
        {
          for (final id in ids)
            // A roster older than the viewer's latest leave (a replica that
            // hasn't caught up) doesn't count; one written since does, even
            // if no join notice came with it.
            if ((noticed?.leftAt[id] ?? -1) <= rosterAt[id]!)
              id: _groupOf(
                previous[id],
                metadata: metadata,
                id: id,
                joinedAt: !needTimes || joined == null
                    ? previous[id]?.joinedAt
                    : joined[id],
              ),
        },
        complete: metadata != null && !_groups.joinTimesPending,
        notices: noticeCount,
        edits: editCount,
      );
    } catch (error) {
      if (error is! StaleChannelRefresh) {
        debugPrint('[ChannelsNotifier] group read failed: $error');
      }
      return null;
    }
  }

  /// [id] as a read of the groups found it: with its [metadata], or, when
  /// there is none, as it was ([previous]) or unknown.
  static MyGroup _groupOf(
    MyGroup? previous, {
    required Map<String, MentionableGroup>? metadata,
    required String id,
    required int? joinedAt,
  }) => metadata == null
      ? MyGroup(
          group: previous?.group,
          unknown: previous?.unknown ?? true,
          joinedAt: joinedAt,
        )
      : MyGroup(group: metadata[id], joinedAt: joinedAt);

  /// The mentionable groups among [ids], by id, from the relay's own
  /// metadata. Null when the read fails. A [strong] read goes to the writer,
  /// over HTTP (a WebSocket REQ reads replicas), as the roster read it follows
  /// did: a group just created or turned on may not be on a replica yet, and
  /// would install as off.
  Future<Map<String, MentionableGroup>?> _readGroupMetadata(
    RelaySessionNotifier session,
    Set<String> ids,
    String relaySelf,
    _ChannelRefreshFence fence, {
    bool strong = false,
  }) async {
    if (ids.isEmpty) return const {};
    // This runs after the follow of the groups' edits opened, which can
    // outlast a community switch: no request is sent for a retired read.
    if (!fence.isCurrent) return null;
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

  /// When the viewer joined each group, from its membership notices: the
  /// earliest join since the last leave. The relay also sends a join notice
  /// when an admin re-adds someone already in the group, which must not move
  /// the time mentions count from. Read from the writer pool. Null when the
  /// read fails.
  Future<_GroupNotices?> _readGroupJoinTimes(
    RelaySessionNotifier session,
    String myPk,
    _ChannelRefreshFence fence,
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
              // Checked before each page, so a retired read sends no more.
              ensureCurrent: fence.ensureCurrent,
              strong: true,
            ),
        ]))
          ...page,
      ];
      // Only what the fold needs goes to the worker: not whole events.
      final folded = await debugRunGroupNoticeFold([
        for (final notice in notices)
          if (notice.channelId != null)
            (notice.createdAt, notice.kind, notice.channelId!),
      ]);
      // A read retired while the worker ran installs nothing.
      fence.ensureCurrent();
      return folded;
    } catch (error) {
      if (error is StaleChannelRefresh) rethrow;
      debugPrint('[ChannelsNotifier] group join times failed: $error');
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
      final before = _mentionGroups().keys.toSet();
      // A gain is measured from the last complete read: a partial install
      // publishes groups, and the retry that completes it must still gain them.
      final judgedWith = _groups.gainBase ?? before;
      final providerBefore = _lifecycleRef.read(myMentionableGroupsProvider);
      final unknown = !_groups.groupsKnown;
      _lifecycleRef
          .read(channelGroupsProvider.notifier)
          .install(fence.scope, read?.groups ?? const {});
      if (author != null && !read!.complete) {
        _groups.gainBase ??= before;
        _groups.retry.schedule(_retryGroupRead);
        return;
      }
      _groups.gainBase = null;
      // Only a complete read has seen the notices it began with: after one
      // that failed, the retry still reads from the writer.
      if (read != null) {
        _groups.noticesRead = max(_groups.noticesRead, read.notices);
        _groups.editsHeardRead = max(_groups.editsHeardRead, read.edits);
      }
      _groups.retry.cancel();
      _groups.retryDue = false;
      // The groups are read: the saved list's are done with. A group set that
      // changed is saved.
      final hadSaved = _groups.cachedGroupIds.isNotEmpty;
      _groups.cachedGroupIds = const {};
      _groups.groupsKnown = true;
      final installed = _mentionGroups().keys.toSet();
      // The installed groups may be none, as they were: the listener then
      // hears of no change, and nothing tells the kept evidence that the saved
      // groups it was judged with are gone, so it is judged again, and shown
      // so, here. (When they changed, the listener does it.)
      if (hadSaved &&
          !setEquals(before, installed) &&
          mapEquals(
            providerBefore,
            _lifecycleRef.read(myMentionableGroupsProvider),
          )) {
        _rejudgeGroupMentions();
        state = state.whenData((channels) => List<Channel>.of(channels));
      }
      _groupsGained(installed.difference(judgedWith));
      final channels = state.value;
      // Saved when the groups became known too, though they are none: the
      // next launch then knows that.
      if (channels != null && (unknown || !setEquals(before, installed))) {
        _saveSnapshot?.call(channels, _hiddenDmIds);
      }
    } catch (error) {
      debugPrint('[ChannelsNotifier] group install failed: $error');
    }
  }

  /// Keeps one metadata-edit subscription per chunk of [ids]: an admin edit
  /// (kind:9002) on a group the viewer is in, which makes the relay send its
  /// metadata again, reads the groups again. Cheap: it names only the viewer's
  /// own groups, replays nothing, and follows the set as it changes. One the
  /// relay closes for capacity is retried with backoff, as the notice
  /// subscriptions are; one it refuses for another reason would be refused
  /// again, so the next group read (each launch, resume, reconnect and change)
  /// is what tries it afresh.
  Future<void> _syncGroupEdits(
    Set<String> ids, {
    bool reopening = false,
    _ChannelRefreshFence? fence,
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
      // A read that a community switch retired opens no more follows (the
      // teardown has cleared the ones it had).
      if (fence != null && !fence.isCurrent) return;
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
          (_) => _readGroupsSoon(edited: true),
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
              _readGroupsSoon(edited: true);
            } else if (!registered) {
              // Registered after the wait ended: read the groups once more,
              // coalesced with the other chunks'.
              registered = true;
              if (returned) _readGroupsSoon(edited: true);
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
    // groups, as the notice subscriptions' does.
    if (reopening && opened) _readGroupsSoon(edited: true);
  }

  /// Reopens the edit follows the relay closed for capacity, on a backoff of
  /// their own. Come due in the background or offline it waits, as the group
  /// reads' retries do ([_resumeGroupRetry]).
  void _retryGroupEdits() {
    _groups.editsRetry.schedule(_reopenGroupEdits);
  }

  void _reopenGroupEdits() {
    if (!_lifecycleRef.mounted) return;
    if (!_lifecycleRef.read(appForegroundProvider) ||
        _lifecycleRef.read(relaySessionProvider).status !=
            SessionStatus.connected) {
      _groups.editsDue = true;
      return;
    }
    _groups.editsDue = false;
    unawaited(
      _syncGroupEdits(_groups.wanted, reopening: true, fence: _groups.fence),
    );
  }

  void _clearGroupEdits() {
    _groups.editsGeneration++;
    _groups.editsDue = false;
    _groups.wanted = const {};
    _groups.wantedKeys = const {};
    _groups.editsRetry.cancel();
    for (final stop in _groups.edits.values.toList()) {
      stop();
    }
    _groups.edits.clear();
  }
}
