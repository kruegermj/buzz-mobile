// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// The page size, and the most pages, of the read of an entered group's
/// mentions.
const _enteredMentionsPage = 50;
const _enteredMentionPages = 6;

/// Synced thread follow choices in unread admission and re-evaluation.
extension _ChannelThreadFollows on ChannelsNotifier {
  Set<String> _followedRootIds() =>
      ref.read(threadFollowsProvider).followedRootIds;

  Set<String> _unfollowedRootIds() =>
      ref.read(threadFollowsProvider).unfollowedRootIds;

  /// The unfollowed threads that quiet replies in [channelId]. A DM's replies
  /// are read like messages, so an unfollow quiets them only while the DM is
  /// muted, as on desktop.
  Set<String> _unfollowedRootIdsIn(
    bool isDm,
    bool muted,
    Set<String> unfollowed,
  ) => isDm && !muted ? const {} : unfollowed;

  void _publishParticipation(String viewer) => ref
      .read(threadParticipationProvider)
      .publish(viewer, _participatedRootIds);

  /// Adds [event]'s thread to the in-memory interest sets; true when new.
  /// Callers persist with [_writeThreadInterestStores], once per batch: each
  /// write re-encodes both whole sets on the main thread.
  bool _addSelfThreadInterest(NostrEvent event) {
    final ref = event.threadReference;
    final target = ref.rootId != null ? _participatedRootIds : _authoredRootIds;
    return target.add(ref.rootId ?? event.id);
  }

  /// Records the user's own thread interest and the thread's channel.
  void _noteThreadEvent(NostrEvent event, String channelId, String? myPk) {
    if (myPk != null &&
        event.pubkey.toLowerCase() == myPk.toLowerCase() &&
        _addSelfThreadInterest(event)) {
      _writeThreadInterestStores(myPk);
    }
    _noteThreadChannel(event, channelId);
  }

  void _noteThreadChannel(NostrEvent event, String channelId) {
    if (event.threadReference.rootId case final rootId?) {
      ref
          .read(threadFollowsProvider.notifier)
          .noteThreadChannel(rootId, channelId);
    }
  }

  /// Re-evaluates retained unread state when follow choices change. It
  /// starts once the channel list has loaded, so it never builds read state
  /// ahead of the community it belongs to.
  void _listenThreadFollows() {
    ref.listen(threadFollowsProvider, _onThreadFollowsChanged);
    ref.listen(channelMutesProvider.select(_mutedChannelKey), (previous, next) {
      if (previous == null) return;
      final before = previous.split(',').toSet();
      final after = next.split(',').toSet();
      final changed = before.difference(after).union(after.difference(before))
        ..remove('');
      if (changed.isEmpty) return;
      // Evidence is kept and judged where it is read, so a mute or unmute
      // only marks those channels' unread state as changed.
      changed.forEach(_observedUnreadRevisions.touch);
      state = state.whenData((channels) => List<Channel>.of(channels));
    });
    // Joining or leaving a mentionable group changes which kept messages
    // mention the viewer: each is judged again, both ways, from the event
    // kept. Listening also keeps the groups read while the channel list
    // lives.
    ref.listen(myMentionableGroupsProvider, (previous, next) {
      if (previous == null || identical(previous, next)) return;
      _rejudgeGroupMentions();
      // Admission reads the groups too (see [_admittedObserved]).
      state = state.whenData((channels) => List<Channel>.of(channels));
      // Catch-up skipped what a new group now admits (a reply outside the
      // viewer's threads, a muted channel's mention), as for a widened
      // follow, but only in the channels that hold such a mention.
      final entered = {
        for (final MapEntry(:key, :value) in next.entries)
          if (!previous.containsKey(key)) key: value,
      };
      if (entered.isNotEmpty) unawaited(_catchUpEnteredGroups(entered));
    });
  }

  /// Reads the mentions of the groups the viewer just entered, from when it
  /// joined them (the same read Activity makes), and has only the channels
  /// holding one catch up again, as for a widened follow. Nothing else is
  /// touched, and nothing runs when the groups did not change, as on a
  /// reconnect. A failed read, or one too long to read through, has every
  /// channel catch up again.
  Future<void> _catchUpEnteredGroups(GroupMentionScope entered) async {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null) return;
    final since = entered.values.contains(null)
        ? null
        : entered.values.whereType<int>().reduce(min);
    Set<String>? channelIds;
    try {
      final events = await _readEnteredGroupMentions(
        NostrFilter(
          kinds: groupMentionKinds,
          tags: {'#g': entered.keys.toList()..sort()},
          since: since,
          limit: _enteredMentionsPage,
        ),
      );
      if (events != null) {
        final groups = ref.read(myMentionableGroupsProvider);
        channelIds = {
          for (final event in events)
            if (tagsAddress(
              event.tags,
              myPk,
              groups: groups,
              createdAt: event.createdAt,
            ))
              ?event.channelId,
        };
      }
    } catch (error) {
      debugPrint('[ChannelsNotifier] group mention catch-up failed: $error');
    }
    if (!ref.mounted) return;
    if (channelIds == null) {
      _unreadCaughtUpByChannel.clear();
    } else if (channelIds.isEmpty) {
      return;
    } else {
      channelIds.forEach(_unreadCaughtUpByChannel.remove);
    }
    unawaited(_refreshInBackground(queueIfBusy: true));
  }

  /// Every event [filter] matches, a page at a time and newest first, or null
  /// when there are more than a few pages of them.
  Future<List<NostrEvent>?> _readEnteredGroupMentions(
    NostrFilter filter,
  ) async {
    final session = ref.read(relaySessionProvider.notifier);
    final events = <NostrEvent>[];
    var page = filter;
    for (var pages = 0; pages < _enteredMentionPages; pages++) {
      final fetched = await session.fetchHistory(page);
      events.addAll(fetched);
      if (fetched.length < _enteredMentionsPage) return events;
      // The oldest row, and among those with its time the highest id: the
      // cursor for the page after it.
      final last = fetched.reduce(
        (a, b) => a.createdAt != b.createdAt
            ? (a.createdAt < b.createdAt ? a : b)
            : (a.id.compareTo(b.id) >= 0 ? a : b),
      );
      page = NostrFilter(
        kinds: filter.kinds,
        tags: filter.tags,
        since: filter.since,
        limit: filter.limit,
        until: last.createdAt,
        extensions: {'before_id': last.id},
      );
    }
    return null;
  }

  /// Judges again every kept unread message that names a group, with the
  /// viewer's current groups, and keeps it as what that makes it: a mention
  /// of the viewer, or ordinary unread. Nothing is removed: whether a kept
  /// message counts at all is judged where it is read, so leaving a group
  /// takes its mentions out of a muted channel, and joining it again brings
  /// them back from the message kept.
  void _rejudgeGroupMentions() {
    final myPk = ref.read(myPubkeyProvider);
    final channels = state.value;
    if (myPk == null || channels == null) return;
    final byId = {for (final channel in channels) channel.id: channel};
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries.toList()) {
      final channel = byId[channelId];
      if (channel == null) continue;
      var holdsGroupEvent = false;
      for (final observed in events.values.toList()) {
        final event = observed.recapEvent ?? observed.activityEvent;
        if (event == null || readGroupMentionTags(event.tags).isEmpty) continue;
        holdsGroupEvent = true;
        _recordUnreadEvent(channel, event, myPk, rejudge: true);
      }
      // Recording stamps a channel only when the kept entry changes, and a
      // DM's never does (it is always high priority), yet what counts of it
      // can still change; readers keyed on the revision, like Updates' cached
      // window, would keep the old answer.
      if (holdsGroupEvent) _observedUnreadRevisions.touch(channelId);
    }
  }

  Set<String> _mutedChannelIds() =>
      mutedChannelIdsOf(ref.read(channelMutesProvider));

  /// The viewer's mentionable groups, whose `g` mentions address it.
  GroupMentionScope _mentionGroups() {
    final installed = ref.read(myMentionableGroupsProvider);
    final cached = _groups.cachedGroupIds;
    return _groups.scope(installed, cached);
  }

  static String _mutedChannelKey(ChannelMutesState mutes) =>
      (mutedChannelIdsOf(mutes).toList()..sort()).join(',');

  bool _admits(
    NostrEvent event,
    String channelId,
    String myPk,
    Set<String> muted,
    Set<String> followed,
    Set<String> unfollowed, {
    required bool isDm,
  }) => shouldNotifyForEvent(
    event,
    myPk,
    groups: _mentionGroups(),
    participatedRootIds: _participatedRootIds,
    followedRootIds: followed,
    authoredRootIds: _authoredRootIds,
    mutedRootIds: _unfollowedRootIdsIn(
      isDm,
      muted.contains(channelId),
      unfollowed,
    ),
    mutedChannelIds: muted,
    channelId: channelId,
  );

  /// The rules every reader of retained evidence judges it by.
  _UnreadAdmissionRules _admissionRules() {
    final follows = ref.read(threadFollowsProvider);
    final myPk = ref.read(myPubkeyProvider);
    final muted = mutedChannelIdsOf(ref.read(channelMutesProvider));
    return (
      myPk: myPk,
      muted: muted,
      followed: follows.followedRootIds,
      unfollowed: follows.unfollowedRootIds,
      version: _admissionVersion.of(
        myPk,
        muted,
        follows.followedRootIds,
        follows.unfollowedRootIds,
        _mentionGroups(),
      ),
    );
  }

  /// [observedUnreadEventsByChannel], filtered per channel only when read,
  /// behind the highlights memo.
  ObservedUnreadSnapshot _observedSnapshot() {
    final rules = _admissionRules();
    // Which chats are DMs, worked out once per snapshot and only when a
    // channel needs judging.
    Set<String>? dms;
    bool isDm(String channelId) => (dms ??= {
      for (final channel in [
        ...?state.value,
        ...ref.read(_openedAheadProvider).values,
      ])
        if (channel.isDm) channel.id,
    }).contains(channelId);
    return ObservedUnreadSnapshot(
      _observedUnreadEventsByChannel,
      _observedUnreadRevisions.of,
      admit: (channelId, events) =>
          rules.myPk == null ||
              (rules.unfollowed.isEmpty &&
                  !_groups.observedNamesGroup &&
                  !rules.muted.contains(channelId))
          ? events
          : _admittedObserved(channelId, events, rules, isDm: isDm(channelId)),
    );
  }

  /// The retained evidence in [channelId] that the current mutes and thread
  /// follows admit (see [shouldNotifyForEvent]). A mute or unfollow drops
  /// nothing, so undoing it brings the unread state back; the row, Unreads,
  /// the badge and Activity all read through here instead. Markers that
  /// carry no event were admitted when they arrived and stay. An unmuted DM
  /// is never filtered, as on main and desktop. Each channel's outcome is
  /// reused until its events or the rules change.
  Map<String, ObservedUnreadEvent> _admittedObserved(
    String channelId,
    Map<String, ObservedUnreadEvent> events,
    _UnreadAdmissionRules rules, {
    required bool isDm,
  }) {
    final myPk = rules.myPk;
    final muted = rules.muted.contains(channelId);
    if (myPk == null ||
        (!muted &&
            (isDm ||
                (rules.unfollowed.isEmpty && !_groups.observedNamesGroup)))) {
      return events;
    }
    final key = (
      revision: _observedUnreadRevisions.of(channelId),
      rules: rules.version,
      participated: _participatedRootIds.length,
      authored: _authoredRootIds.length,
      isDm: isDm,
    );
    // Dropped with the channel's evidence (see ObservedUnreadRevisions).
    final cache = _observedUnreadRevisions.derived;
    final cached = cache[channelId];
    if (cached is _AdmittedEntry &&
        cached.key == key &&
        identical(cached.participatedSet, _participatedRootIds) &&
        identical(cached.authoredSet, _authoredRootIds)) {
      return cached.admitted;
    }
    final admitted = _judgeObserved(channelId, events, rules, myPk, isDm);
    cache[channelId] = _AdmittedEntry(
      key,
      _participatedRootIds,
      _authoredRootIds,
      admitted,
    );
    return admitted;
  }

  Map<String, ObservedUnreadEvent> _judgeObserved(
    String channelId,
    Map<String, ObservedUnreadEvent> events,
    _UnreadAdmissionRules rules,
    String myPk,
    bool isDm,
  ) {
    final muted = rules.muted.contains(channelId);
    bool keeps(ObservedUnreadEvent observed) {
      final event = observed.activityEvent ?? observed.recapEvent;
      return event == null ||
          (!muted &&
              !rules.unfollowed.contains(event.threadReference.rootId) &&
              readGroupMentionTags(event.tags).isEmpty) ||
          _admits(
            event,
            channelId,
            myPk,
            rules.muted,
            rules.followed,
            rules.unfollowed,
            isDm: isDm,
          );
    }

    // Copies only when something is left out.
    if (events.values.every(keeps)) return events;
    return {
      for (final MapEntry(key: id, value: observed) in events.entries)
        if (keeps(observed)) id: observed,
    };
  }

  /// Re-evaluates retained unread evidence after merged follow choices
  /// change, from this device or another. An unfollowed thread's replies stop
  /// counting where they are read (in a DM only while it is muted); mentions
  /// and broadcasts still count, and following again brings them back. A
  /// thread newly followed, or back to automatic, can count replies that were
  /// never retained, so those threads' channels catch up again over their
  /// whole window.
  /// No read frontier moves either way.
  void _onThreadFollowsChanged(
    ThreadFollowsState? previous,
    ThreadFollowsState next,
  ) {
    final unfollowed = next.unfollowedRootIds.difference(
      previous?.unfollowedRootIds ?? const {},
    );
    final widened = {
      ...next.followedRootIds.difference(previous?.followedRootIds ?? const {}),
      ...(previous?.unfollowedRootIds ?? const <String>{}).difference(
        next.unfollowedRootIds,
      ),
    };
    // A follow dropped back to automatic narrows a muted DM like an unfollow.
    final unfollowedOrDropped = {
      ...unfollowed,
      ...(previous?.followedRootIds ?? const <String>{}).difference(
        next.followedRootIds,
      ),
    };
    if (unfollowedOrDropped.isEmpty && widened.isEmpty) return;
    // Only channels holding a reply in a changed thread read differently.
    final changedRoots = {...unfollowedOrDropped, ...widened};
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries) {
      if (events.values.any((observed) {
        final event = observed.activityEvent ?? observed.recapEvent;
        return event != null &&
            changedRoots.contains(event.threadReference.rootId);
      })) {
        _observedUnreadRevisions.touch(channelId);
      }
    }
    if (widened.isNotEmpty) {
      // Only the widened threads' channels catch up again; a root whose
      // channel is unknown could be in any of them.
      final widenedChannels = {
        for (final rootId in widened)
          next.channelByRoot[rootId] ?? previous?.channelByRoot[rootId],
      };
      if (widenedChannels.contains(null)) {
        _unreadCaughtUpByChannel.clear();
      } else {
        widenedChannels.forEach(_unreadCaughtUpByChannel.remove);
      }
      unawaited(_refreshInBackground(queueIfBusy: true));
    }
    state = state.whenData((channels) => List<Channel>.of(channels));
  }
}

/// The groups a mention is judged by: the viewer's installed groups, and until
/// the groups are read, the ones saved with the channel list. Messages judge by
/// these; so do Activity's inbox and the read actions, which would otherwise
/// leave out what Messages flags until the roster lands. The same set until
/// either changes.
final effectiveMentionGroupsProvider = Provider<GroupMentionScope>((ref) {
  ref.watch(myMentionableGroupsProvider);
  final notifier = ref.watch(channelsProvider.notifier);
  // The saved groups go when the groups are read, and the list is published
  // again then, even when the installed ones do not change. Only that change
  // matters here, not every publish.
  ref.watch(channelsProvider.select((_) => notifier._groups.cachedGroupIds));
  return notifier.effectiveMentionGroups;
});

/// Unread admission for surfaces that read events outside the channel list.
extension UnreadAdmission on ChannelsNotifier {
  /// [effectiveMentionGroupsProvider]'s value as of now.
  GroupMentionScope get effectiveMentionGroups => _mentionGroups();

  /// The judged evidence cached for [channelId], to show when it is reused.
  @visibleForTesting
  Object? admittedCacheEntry(String channelId) =>
      _observedUnreadRevisions.derived[channelId];

  /// Whether [event] in [channelId] counts as unread under the current mutes
  /// and thread follows, as it would if the channel list received it now.
  /// Pass [isDm] for a conversation the channel list doesn't hold, such as
  /// a hidden DM.
  /// Pass [muted] when judging many events at once, so the muted set is
  /// worked out once. Reads the rules directly: no cache, so no version.
  bool admitsUnread(
    NostrEvent event,
    String channelId, {
    bool? isDm,
    Set<String>? muted,
  }) {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null) return true;
    final follows = ref.read(threadFollowsProvider);
    return _admits(
      event,
      channelId,
      myPk,
      muted ?? mutedChannelIdsOf(ref.read(channelMutesProvider)),
      follows.followedRootIds,
      follows.unfollowedRootIds,
      isDm: isDm ?? channelById(channelId)?.isDm ?? false,
    );
  }
}

typedef _UnreadAdmissionRules = ({
  String? myPk,
  Set<String> muted,
  Set<String> followed,
  Set<String> unfollowed,
  int version,
});

/// Numbers the admission rules by value: the number changes only when the
/// reader, the muted chats, the followed or unfollowed threads or the
/// viewer's groups (with their join times, which are part of what a group
/// mention addresses) change, not whenever their providers rebuild (a read mark
/// rebuilds thread follows).
class _AdmissionVersion {
  int _version = 0;
  (String?, Set<String>, Set<String>, Set<String>, GroupMentionScope)? _last;

  int of(
    String? myPk,
    Set<String> muted,
    Set<String> followed,
    Set<String> unfollowed,
    GroupMentionScope groups,
  ) {
    final last = _last;
    if (last == null ||
        last.$1 != myPk ||
        !setEquals(last.$2, muted) ||
        !setEquals(last.$3, followed) ||
        !setEquals(last.$4, unfollowed) ||
        !mapEquals(last.$5, groups)) {
      _version++;
    }
    // Kept even when equal, so the next read with these same sets stops at
    // setEquals' identity check instead of walking them again.
    _last = (myPk, muted, followed, unfollowed, groups);
    return _version;
  }
}

/// A class, not a record, so reading it back from the untyped cache is a
/// plain type check.
final class _AdmittedEntry {
  _AdmittedEntry(
    this.key,
    this.participatedSet,
    this.authoredSet,
    this.admitted,
  );

  final ({int revision, int rules, int participated, int authored, bool isDm})
  key;
  final Set<String> participatedSet;
  final Set<String> authoredSet;
  final Map<String, ObservedUnreadEvent> admitted;
}
