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

  /// What the viewer's groups are known to be. [_GroupKnowledge.blind] is
  /// unknown groups that the unread catch-up judged without.
  _GroupKnowledge knowledge = _GroupKnowledge.known;

  /// Backs off a failed or incomplete group read, which is then read again
  /// by itself: it never schedules a channel list read.
  final retry = _Backoff();

  /// Whether the last read had a relay that routes group mentions, or null
  /// before the first.
  bool? enabledSeen;

  /// The newest refresh's fence, which later group reads run under.
  _ChannelRefreshFence? fence;

  /// Completes once the newest refresh's group read has installed its groups,
  /// or failed. Judging who a message mentions needs both of the viewer's
  /// identities, its pubkey and its groups, so the unread catch-up waits for
  /// this before it reads.
  Future<void> settled = Future.value();

  /// Completes once the last group read, of any kind, has: later reads wait
  /// for it, so two never answer out of order.
  Future<void> latest = Future.value();

  /// The read a refused send started, which the next send waits for.
  Future<void>? refusalRead;
}

enum _GroupKnowledge { known, unknown, blind }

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

/// What the composer asks of the channel list when a send's group tags were
/// refused.
extension ChannelGroupsRefresh on ChannelsNotifier {
  /// Reads the metadata of those of [ids] the viewer is in at once, after
  /// the relay refused a send naming them. The refusal does not say which
  /// group is off, so each is read again; the next send waits for this
  /// ([waitForRefusalRead]), so it never sends a refused tag again.
  void readGroupsAgain(Set<String> ids) {
    final fence = _groups.fence;
    final read = _afterGroupReads(
      () => _rereadGroupMetadata(fence, ids),
    ).then((_) => _untilReadUnderCurrentFence(fence));
    _groups.refusalRead = read;
    unawaited(
      read.whenComplete(() {
        if (identical(_groups.refusalRead, read)) _groups.refusalRead = null;
      }),
    );
  }

  /// Completes once the groups have been read again after a refusal: by the
  /// read it started, or, when a channel refresh replaced that one and so
  /// dropped its answer, by the refresh's own group read (and so on, if that
  /// is replaced too). At once when none is running.
  Future<void> waitForRefusalRead() => _groups.refusalRead ?? Future.value();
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

  /// Waits out the group reads of the refreshes that came after [fence]: a
  /// read under a fence that is no longer the newest installs nothing, so its
  /// answer is the newest refresh's read of every group.
  Future<void> _untilReadUnderCurrentFence(_ChannelRefreshFence? fence) async {
    var waited = fence;
    while (waited != null && !waited.isCurrent && _lifecycleRef.mounted) {
      final newest = _groups.fence;
      if (identical(newest, waited)) return;
      waited = newest;
      await _groups.latest;
    }
  }

  /// Reads the metadata of those of [ids] the viewer is in, and installs
  /// what it finds in place of what the list has. A failed read changes
  /// nothing.
  Future<void> _rereadGroupMetadata(
    _ChannelRefreshFence? fence,
    Set<String> ids,
  ) async {
    final author = _lifecycleRef
        .read(mentionableGroupsRelayProvider)
        .value
        ?.self;
    final own = ids.where(
      _lifecycleRef.read(channelGroupsProvider).containsKey,
    );
    if (fence == null || author == null || !fence.isCurrent || own.isEmpty) {
      return;
    }
    final metadata = await _readGroupMetadata(
      _lifecycleRef.read(relaySessionProvider.notifier),
      own.toSet(),
      author,
    );
    if (metadata == null || !fence.isCurrent) return;
    final notifier = _lifecycleRef.read(channelGroupsProvider.notifier);
    notifier.install(fence.scope, {
      for (final entry in _lifecycleRef.read(channelGroupsProvider).entries)
        entry.key: ids.contains(entry.key)
            ? MyGroup(group: metadata[entry.key])
            : entry.value,
    });
  }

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
  /// channel list is not read again: only the groups, and the unread catch-up
  /// that judged without them.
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
        // What a catch-up that ran before this judged without the groups is
        // read again, from each channel's read time, once they are known.
        if (enabled) _groups.knowledge = _GroupKnowledge.blind;
        _readGroupsSoon();
      },
    );
  }

  /// Starts a refresh's group read, beside its channel reads: opens the
  /// group notices and reads the groups, only from a relay that routes group
  /// mentions. The groups install as soon as they are read, never holding the
  /// channel list back; [_GroupReads.settled] says when.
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
    if (author == null) {
      _groupNotices.clear();
      _groups.latest = _groups.settled = _installGroupsWhenRead(
        fence,
        null,
        Future.value(),
      );
      return;
    }
    unawaited(_subscribeGroupNotices(myPk));
    _groups.latest = _groups.settled = _installGroupsWhenRead(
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
    // Whether the notices were opened yet decides if this read must be
    // checked again when they are.
    _groupNotices.readTaken = !_groupNotices.ready;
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
  /// backoff, the groups alone. Completes once settled, and never throws.
  Future<void> _installGroupsWhenRead(
    _ChannelRefreshFence fence,
    String? author,
    Future<_GroupsRead?> request,
  ) async {
    try {
      final read = await request;
      if (!fence.isCurrent) return;
      if (author != null && read == null) {
        _groups.retry.schedule(_readGroupsSoon);
        _groupsUnknown();
        return;
      }
      _lifecycleRef
          .read(channelGroupsProvider.notifier)
          .install(fence.scope, read?.groups ?? const {});
      if (read != null) {
        _groups.noticesRead = max(_groups.noticesRead, read.notices);
      }
      if (author != null && !read!.complete) {
        _groups.retry.schedule(_readGroupsSoon);
        _groupsUnknown();
        return;
      }
      _groups.retry.cancel();
      // The unread catch-up judged without these groups: judge it again.
      final blind = _groups.knowledge == _GroupKnowledge.blind;
      _groups.knowledge = _GroupKnowledge.known;
      if (blind) {
        _unreadCaughtUpByChannel.clear();
        _catchUpAgain(fence);
      }
    } catch (error) {
      debugPrint('[ChannelsNotifier] group install failed: $error');
    }
  }

  void _groupsUnknown() {
    if (_groups.knowledge == _GroupKnowledge.known) {
      _groups.knowledge = _GroupKnowledge.unknown;
    }
  }
}
