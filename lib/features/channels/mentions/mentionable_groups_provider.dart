import 'dart:async';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/mentions/mention_tags.dart';

export '../../../shared/mentions/mention_tags.dart'
    show GroupMentionScope, readGroupMentionTags;
import '../../../shared/relay/relay.dart';
import '../../../shared/relay/relay_author_provider.dart';

/// The NIP-11 extension a relay advertises when it routes `g` mentions.
const mentionableGroupsExtension = 'buzz-mentionable-groups';

/// The most groups one read lists. A community with more lists the newest.
const maxMentionableGroups = 1000;

/// A group anyone in the community can mention: a `group` channel whose
/// kind:39000 carries the bare `["mentionable"]` flag and a `handle`.
@immutable
class MentionableGroup {
  final String id;

  /// What a mention writes after the `@`.
  final String handle;

  /// The group's name, shown beside the handle.
  final String name;

  const MentionableGroup({
    required this.id,
    required this.handle,
    required this.name,
  });

  @override
  bool operator ==(Object other) =>
      other is MentionableGroup &&
      other.id == id &&
      other.handle == handle &&
      other.name == name;

  @override
  int get hashCode => Object.hash(id, handle, name);
}

final _handle = RegExp(r'^[a-z0-9-]{1,64}$');

/// [event] as a mentionable group, or null when it is not one: not a
/// relay-signed group, archived, without the flag or with no valid handle.
@visibleForTesting
MentionableGroup? mentionableGroupFromEvent(NostrEvent event) {
  String? id;
  String? handle;
  String? name;
  String? type;
  var mentionable = false;
  for (final tag in event.tags) {
    if (tag.isEmpty) continue;
    switch (tag[0]) {
      case 'd' when tag.length >= 2:
        id = tag[1];
      // The channel type is the first `t`; a later `["t", "mentionable"]`
      // is the relay's label for the query, which older channels may carry
      // as an ordinary label.
      case 't' when tag.length >= 2 && type == null:
        type = tag[1];
      case 'mentionable':
        mentionable = true;
      case 'handle' when tag.length >= 2:
        handle = tag[1];
      case 'name' when tag.length >= 2:
        name = tag[1];
      case 'archived' when tag.length >= 2 && tag[1] == 'true':
        return null;
    }
  }
  if (type != 'group' || !mentionable || id == null || id.isEmpty) return null;
  if (handle == null || !_handle.hasMatch(handle)) return null;
  return MentionableGroup(id: id, handle: handle, name: name ?? handle);
}

/// [groups] by id, leaving out every group whose handle another group also
/// has: a handle that names two groups is ambiguous, so neither is offered
/// in the picker nor drawn as a chip, and no `g` tag is sent for it.
Map<String, MentionableGroup> mentionableGroupsById(
  Iterable<MentionableGroup> groups,
) {
  final byHandle = <String, int>{};
  for (final group in groups) {
    byHandle.update(group.handle, (n) => n + 1, ifAbsent: () => 1);
  }
  return {
    for (final group in groups)
      if (byHandle[group.handle] == 1) group.id: group,
  };
}

/// The relay's NIP-11 document when it routes group mentions, else null.
/// Read again on each connection, so a read that failed or timed out holds
/// only until the next one; while disconnected, the last answer stands.
final mentionableGroupsRelayProvider = FutureProvider<RelayInformation?>((
  ref,
) async {
  final memo = ref.watch(mentionableGroupsRelayMemoProvider);
  final connected = ref.watch(
    relaySessionProvider.select(
      (state) => state.status == SessionStatus.connected,
    ),
  );
  // Never read while offline since launch: still loading, not "no groups",
  // until the connection reads it.
  if (!connected) {
    return memo.read ? memo.value : Completer<RelayInformation?>().future;
  }
  final url = ref.watch(relayConfigProvider.select((config) => config.baseUrl));
  RelayInformation? info;
  try {
    info = await fetchRelayInformation(
      ref.watch(relayInformationClientProvider),
      url,
    );
  } catch (error) {
    debugPrint('[MentionableGroups] relay information failed: $error');
    return memo.value;
  }
  final routes = info?.extensions.contains(mentionableGroupsExtension) == true;
  memo.read = true;
  return memo.value = routes ? info : null;
});

/// The relay document last read for group mentions in this community.
class MentionableGroupsRelayMemo {
  RelayInformation? value;

  /// Whether the document has been read in this community since launch.
  var read = false;
}

final mentionableGroupsRelayMemoProvider = Provider<MentionableGroupsRelayMemo>(
  (ref) {
    ref.watch(relayConfigProvider);
    return MentionableGroupsRelayMemo();
  },
);

/// The NIP-11 extension a relay advertises when a live subscription can
/// follow mentions from channels the viewer isn't in (NIP-LM).
const liveMentionsExtension = 'buzz-live-mentions';

/// The `#t` value that opts a REQ in to live mentions (NIP-LM).
const liveMentionsMarker = 'buzz:mentions';

/// How the relay follows group mentions live (NIP-LM with `#g`): how many
/// group ids each subscription may name, and how many such subscriptions a
/// connection may hold. A `#g` subscription lists the group-mention kinds,
/// not the descriptor's `kinds`, which are for `#p`. Null when it doesn't: it must
/// advertise both `buzz-live-mentions` and `buzz-mentionable-groups`, with a
/// `max_g_values`.
typedef LiveGroupMentions = ({int maxGroups, int maxSubscriptions});

final liveGroupMentionsProvider = Provider<LiveGroupMentions?>((ref) {
  final info = ref.watch(mentionableGroupsRelayProvider).value;
  final maxGroups = info?.liveMentionsMaxGroups;
  if (info == null ||
      maxGroups == null ||
      !info.extensions.contains(liveMentionsExtension)) {
    return null;
  }
  return (
    maxGroups: maxGroups,
    maxSubscriptions: info.liveMentionsMaxSubscriptions ?? 1,
  );
});

/// Whether the relay routes group mentions. Until its NIP-11 document says
/// so, and when it can't be read, mobile offers no groups and sends no `g`.
final mentionableGroupsEnabledProvider = Provider<bool>(
  (ref) => ref.watch(mentionableGroupsRelayProvider).value != null,
);

/// The groups read last in this community, kept while the session
/// reconnects so chips and the picker don't flicker away.
class _GroupsMemo {
  Map<String, MentionableGroup>? groups;
}

final _groupsMemoProvider = Provider<_GroupsMemo>((ref) {
  ref.watch(relayConfigProvider);
  return _GroupsMemo();
});

/// The community's mentionable groups by id: read on each connection and
/// kept current from each listed group's live metadata, so a group turned
/// off or given a new handle shows at once.
class MentionableGroupsNotifier
    extends AsyncNotifier<Map<String, MentionableGroup>> {
  /// The newest metadata per group id, the input [mentionableGroupsById]
  /// needs to tell a shared handle.
  final _newest = <String, NostrEvent>{};

  @override
  Future<Map<String, MentionableGroup>> build() async {
    if (!ref.watch(mentionableGroupsEnabledProvider)) return const {};
    final memo = ref.watch(_groupsMemoProvider);
    final connected = ref.watch(
      relaySessionProvider.select(
        (state) => state.status == SessionStatus.connected,
      ),
    );
    if (!connected) return memo.groups ?? const {};
    final author = (await ref.watch(
      mentionableGroupsRelayProvider.future,
    ))?.self;
    if (author == null) return memo.groups ?? const {};
    var disposed = false;
    final unsubscribers = <void Function()>[];
    ref.onDispose(() {
      disposed = true;
      for (final stop in unsubscribers) {
        stop();
      }
    });
    final session = ref.read(relaySessionProvider.notifier);
    final startedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5;
    // The relay labels a mentionable group's metadata `["t", "mentionable"]`,
    // so one read lists them all, named-only groups included.
    final events = await session.fetchHistory(
      NostrFilter(
        kinds: const [39000],
        authors: [author],
        tags: const {
          '#t': ['mentionable'],
        },
        limit: maxMentionableGroups,
      ),
    );
    if (disposed) return memo.groups ?? const {};
    _newest.clear();
    for (final event in events) {
      _note(event, author);
    }
    final groups = _groups();
    final previous = memo.groups;
    final result = previous != null && mapEquals(previous, groups)
        ? previous
        : groups;
    memo.groups = result;

    var publishing = false;
    void changed() {
      if (disposed || publishing) return;
      // A replay or flush of several changes publishes once.
      publishing = true;
      scheduleMicrotask(() {
        publishing = false;
        if (!disposed) _publish(memo, _groups());
      });
    }

    // Live: groups by id, which the relay routes like any named channel, so
    // turning one on or off or renaming it shows at once. Replayed from
    // [since], so a change made meanwhile is not missed; without it, the
    // REQ replays the groups' stored metadata first. Returns how to stop
    // it, or null when it was refused or the build is gone. [dropped] runs
    // when the relay ends it later. A refusal costs only live updates.
    Future<void Function()?> open(
      List<String> batch,
      int? since, {
      required void Function() dropped,
    }) async {
      try {
        final stop = await session.subscribe(
          NostrFilter(
            kinds: const [39000],
            authors: [author],
            tags: {'#d': batch},
            since: since,
            limit: batch.length,
          ),
          (event) {
            if (!disposed && _note(event, author)) changed();
          },
          onClosed: (_) {
            if (!disposed) dropped();
          },
        );
        if (!disposed) return stop;
        stop();
      } catch (error) {
        debugPrint('[MentionableGroups] live metadata refused: $error');
      }
      return null;
    }

    List<List<String>> batches(List<String> ids) => [
      for (
        var start = 0;
        start < ids.length;
        start += kMaxExplicitChannelValues
      )
        ids.sublist(start, min(start + kMaxExplicitChannelValues, ids.length)),
    ];

    // The listed groups, and the viewer's own whether listed or not: the
    // relay routes a group's metadata live only to a REQ naming its id, so
    // this is how one the viewer is in turning mentionable while connected
    // enters scope at once, as a person's mention would. Opened after this
    // build's value lands, so a replayed change is never overwritten by it,
    // and without holding the list back. Another group turned on later
    // shows after the next connection.
    final followed = {..._newest.keys, ...ref.read(myGroupsProvider).keys};
    // Groups the viewer joins later: each join's own subscription, which
    // replays their stored metadata (so one made mentionable as it was
    // created counts too) and closes once the viewer has left every group
    // it names, so these track current membership. Nothing else is read
    // again.
    final joinedFollows = <({List<String> ids, void Function() stop})>[];
    bool inAny(List<String> ids, GroupMentionScope mine) =>
        ids.any(mine.containsKey);
    void forget(({List<String> ids, void Function() stop}) follow) {
      joinedFollows.remove(follow);
      unsubscribers.remove(follow.stop);
      followed.removeAll(follow.ids);
    }

    Future<void> followJoined(List<String> ids) async {
      for (final batch in batches(ids)) {
        ({List<String> ids, void Function() stop})? follow;
        // Ended by the relay: a later change in the viewer's groups tries
        // again.
        final stop = await open(
          batch,
          null,
          dropped: () {
            final current = follow;
            current == null ? followed.removeAll(batch) : forget(current);
          },
        );
        if (disposed) return;
        if (stop == null) {
          // Refused: a later change in the viewer's groups tries again.
          followed.removeAll(batch);
        } else if (!inAny(batch, ref.read(myGroupsProvider))) {
          // Left while it opened.
          stop();
          followed.removeAll(batch);
        } else {
          joinedFollows.add(follow = (ids: batch, stop: stop));
          unsubscribers.add(stop);
        }
      }
    }

    ref.listen(myGroupsProvider, (_, mine) {
      for (final follow in [...joinedFollows]) {
        if (inAny(follow.ids, mine)) continue;
        forget(follow);
        follow.stop();
      }
      final joined = [
        for (final id in mine.keys)
          if (followed.add(id)) id,
      ];
      if (joined.isNotEmpty) unawaited(followJoined(joined));
    });
    unawaited(
      Future(() async {
        for (final batch in batches(followed.toList())) {
          // Refused or ended by the relay: the viewer's groups among them
          // are tried again on a later change in their groups.
          void Function()? stop;
          stop = await open(
            batch,
            startedAt,
            dropped: () {
              followed.removeAll(batch);
              // Already ended: no CLOSE for it on dispose.
              unsubscribers.remove(stop);
            },
          );
          if (disposed) return;
          if (stop == null) {
            followed.removeAll(batch);
          } else {
            unsubscribers.add(stop);
          }
        }
      }),
    );
    return result;
  }

  /// Keeps [event] when it is a relay-signed group's newest metadata.
  /// Returns whether it was.
  bool _note(NostrEvent event, String author) {
    if (event.kind != 39000 || event.pubkey != author) return false;
    final id = event.getTagValue('d');
    if (id == null) return false;
    final seen = _newest[id];
    if (seen != null && event.createdAt <= seen.createdAt) return false;
    _newest[id] = event;
    return true;
  }

  Map<String, MentionableGroup> _groups() => mentionableGroupsById([
    for (final event in _newest.values) ?mentionableGroupFromEvent(event),
  ]);

  void _publish(_GroupsMemo memo, Map<String, MentionableGroup> next) {
    final current = state.value;
    if (current != null && mapEquals(current, next)) return;
    memo.groups = next;
    state = AsyncData(next);
  }
}

final mentionableGroupsProvider =
    AsyncNotifierProvider<
      MentionableGroupsNotifier,
      Map<String, MentionableGroup>
    >(MentionableGroupsNotifier.new);

/// The groups the viewer is in, by id, each with the time it joined (from
/// its kind:44100 notice), or null when no notice says. Kept live from the
/// group membership notices (kind:44100/44101 with `#t: ["group"]`), and
/// reread on each connection from the group rosters that list the viewer.
class MyGroupsNotifier extends Notifier<GroupMentionScope> {
  String? _owner;

  @override
  GroupMentionScope build() {
    if (!ref.watch(mentionableGroupsEnabledProvider)) return const {};
    final myPk = ref.watch(myPubkeyProvider)?.toLowerCase();
    final connected = ref.watch(
      relaySessionProvider.select(
        (state) => state.status == SessionStatus.connected,
      ),
    );
    if (myPk == null) return const {};
    // Groups read for another identity never stand in for this one's.
    final previous = _owner == myPk
        ? stateOrNull ?? const {}
        : const <String, int?>{};
    _owner = myPk;
    if (!connected) return previous;
    var disposed = false;
    void Function()? unsubscribe;
    ref.onDispose(() {
      disposed = true;
      unsubscribe?.call();
    });
    unawaited(_load(myPk, () => disposed, (stop) => unsubscribe = stop));
    return previous;
  }

  Future<void> _load(
    String myPk,
    bool Function() disposed,
    void Function(void Function()) onSubscribed,
  ) async {
    final session = ref.read(relaySessionProvider.notifier);
    // Notices that arrive while the rosters are read are applied on top.
    final live = <NostrEvent>[];
    var loaded = false;
    try {
      final stop = await session.subscribe(
        NostrFilter(
          kinds: const [
            EventKind.memberAddedNotification,
            EventKind.memberRemovedNotification,
          ],
          tags: {
            '#p': [myPk],
            '#t': const ['group'],
          },
          limit: 0,
        ),
        (event) {
          if (disposed()) return;
          if (!loaded) {
            live.add(event);
            return;
          }
          // Notices in one relay flush publish once, after the last.
          final flushing = live.isNotEmpty;
          live.add(event);
          if (flushing) return;
          scheduleMicrotask(() {
            if (disposed()) return;
            final notices = List.of(live);
            live.clear();
            _publish(_apply(state, notices));
          });
        },
      );
      if (disposed()) {
        stop();
        return;
      }
      onSubscribed(stop);
      final (rosters, notices) = await (
        session.fetchHistory(
          NostrFilter(
            kinds: const [39002],
            tags: {
              '#p': [myPk],
              '#t': const ['group'],
            },
            limit: maxMentionableGroups,
          ),
        ),
        session.fetchHistory(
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
        ),
      ).wait;
      if (disposed()) return;
      // The earliest join since the last leave: the relay also sends a join
      // notice when an admin re-adds someone already in the group, which
      // must not move the time mentions count from.
      final joinedAt = <String, int>{};
      for (final notice in [...notices]..sort(_noticeOrder)) {
        final id = notice.channelId;
        if (id == null) continue;
        if (notice.kind == EventKind.memberRemovedNotification) {
          joinedAt.remove(id);
        } else if (notice.kind == EventKind.memberAddedNotification) {
          joinedAt.putIfAbsent(id, () => notice.createdAt);
        }
      }
      final base = <String, int?>{};
      for (final roster in rosters) {
        final id = roster.getTagValue('d');
        if (id == null || roster.kind != 39002) continue;
        if (_listsMember(roster, myPk)) base[id] = joinedAt[id];
      }
      loaded = true;
      final arrived = List.of(live);
      live.clear();
      _publish(_apply(base, arrived));
    } catch (error) {
      // Group mentions stay as they were; the next connection reads again.
      debugPrint('[MyGroups] read failed: $error');
    }
  }

  /// Oldest first; at the same second a leave before a join.
  static int _noticeOrder(NostrEvent a, NostrEvent b) {
    final time = a.createdAt.compareTo(b.createdAt);
    return time != 0 ? time : b.kind.compareTo(a.kind);
  }

  static bool _listsMember(NostrEvent roster, String myPk) => roster.tags.any(
    (tag) => tag.length >= 2 && tag[0] == 'p' && tag[1].toLowerCase() == myPk,
  );

  static GroupMentionScope _apply(
    GroupMentionScope base,
    List<NostrEvent> notices,
  ) {
    final next = Map<String, int?>.of(base);
    for (final notice in [...notices]..sort(_noticeOrder)) {
      final id = notice.channelId;
      if (id == null) continue;
      if (notice.kind == EventKind.memberAddedNotification) {
        // A re-add while already in the group keeps the join time.
        if (!next.containsKey(id)) next[id] = notice.createdAt;
      } else if (notice.kind == EventKind.memberRemovedNotification) {
        next.remove(id);
      }
    }
    return next;
  }

  void _publish(GroupMentionScope next) {
    if (!mapEquals(state, next)) state = next;
  }
}

final myGroupsProvider = NotifierProvider<MyGroupsNotifier, GroupMentionScope>(
  MyGroupsNotifier.new,
);

class _ScopeMemo {
  GroupMentionScope value = const {};
}

/// The viewer's mentionable groups: the groups it is in whose `g` mentions
/// address it, each with its join time. The same map until either changes.
final myMentionableGroupsProvider = Provider<GroupMentionScope>((ref) {
  final memo = ref.watch(_scopeMemoProvider);
  final groups = ref.watch(mentionableGroupsProvider).value ?? const {};
  final mine = ref.watch(myGroupsProvider);
  final next = <String, int?>{
    for (final entry in mine.entries)
      if (groups.containsKey(entry.key)) entry.key: entry.value,
  };
  if (!mapEquals(memo.value, next)) memo.value = next;
  return memo.value;
});

final _scopeMemoProvider = Provider<_ScopeMemo>((ref) {
  ref.watch(relayConfigProvider);
  return _ScopeMemo();
});
