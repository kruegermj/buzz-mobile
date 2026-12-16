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

  /// The mentionable groups the saved channel list says the viewer was in,
  /// judged with until the first complete read of them replaces them, and
  /// whether the groups are known at all (from that snapshot or a read), so
  /// that a snapshot saved before they are is saved as not knowing them.
  Set<String> cachedGroupIds = const {};
  bool groupsKnown = false;

  /// Forgets everything, for another community or identity: nothing counted
  /// or queued for one carries into the next.
  void reset() {
    cachedGroupIds = const {};
    _savedOf = _saved = _unionOf = _unionWith = _union = null;
    groupsKnown = false;
    editsDue = false;
    noticesLiveAt = null;
    notices = 0;
    noticesRead = 0;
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
        strong: strong,
      );
      final times = needTimes
          ? _readGroupJoinTimes(session, myPk, fence)
          : Future<_GroupNotices?>.value(null);
      final metadata = await _fenced(fence, metas);
      final noticed = await _fenced(fence, times);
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
      final providerBefore = _lifecycleRef.read(myMentionableGroupsProvider);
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
          (_) => _readGroupsSoon(),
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
              _readGroupsSoon();
            } else if (!registered) {
              // Registered after the wait ended: read the groups once more,
              // coalesced with the other chunks'.
              registered = true;
              if (returned) _readGroupsSoon();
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
    if (reopening && opened) _readGroupsSoon();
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
