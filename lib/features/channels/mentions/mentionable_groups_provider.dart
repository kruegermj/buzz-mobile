import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../../../shared/mentions/mention_tags.dart';

export '../../../shared/mentions/mention_tags.dart'
    show GroupMentionScope, readGroupMentionTags, tagsAddress;
import '../../../shared/relay/relay.dart';
import '../../../shared/relay/relay_author_provider.dart';
import '../../../shared/relay/relay_document.dart';
import '../../../shared/verified_profiles/verified_profile_directory.dart';

/// The NIP-11 extension a relay advertises when it routes `g` mentions.
const mentionableGroupsExtension = 'buzz-mentionable-groups';

/// User-visible channel content that can mention a group: the kinds the
/// relay validates group mentions on.
const groupMentionKinds = [9, 40002, 45001, 45003];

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

/// The relay's NIP-11 document when it routes group mentions, else null. The
/// document is the one profile discovery reads on each connection (see
/// [relayDocumentProvider]), so this makes no request of its own. Loading,
/// with no value, until this community's relay has answered: a community that
/// was never asked, or a document that could not be read, offers no groups,
/// and one community's answer never stands for another's.
final mentionableGroupsRelayProvider = Provider<AsyncValue<RelayInformation?>>((
  ref,
) {
  // Watched so discovery stays up to read the document on each connection.
  ref.watch(verifiedProfilesProvider.notifier).requestRelayDocument();
  final info = ref.watch(relayDocumentProvider);
  if (info == null) return const AsyncLoading();
  return AsyncData(
    info.extensions.contains(mentionableGroupsExtension) ? info : null,
  );
});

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

/// The mentionable groups read last in this community, kept while the
/// session reconnects so chips and the picker don't flicker away.
class _GroupsMemo {
  Map<String, MentionableGroup>? groups;
}

final _groupsMemoProvider = Provider<_GroupsMemo>((ref) {
  ref.watch(relayConfigProvider);
  return _GroupsMemo();
});

/// Every mentionable group in the community, for the picker: read once on
/// each connection, with no live follows. The groups the viewer is in are
/// kept current by the channel list (see [mentionableGroupsProvider]).
class CommunityGroupsNotifier
    extends AsyncNotifier<Map<String, MentionableGroup>> {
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
    final author = ref.watch(mentionableGroupsRelayProvider).value?.self;
    if (author == null) return memo.groups ?? const {};
    var disposed = false;
    ref.onDispose(() => disposed = true);
    // The relay labels a mentionable group's metadata `["t", "mentionable"]`,
    // so one read lists them all, named-only groups included.
    final events = await ref
        .read(relaySessionProvider.notifier)
        .fetchHistory(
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
    final groups = mentionableGroupsFromEvents(events, author);
    final previous = memo.groups;
    return memo.groups = previous != null && mapEquals(previous, groups)
        ? previous
        : groups;
  }

  /// Reads the metadata of [ids] afresh and replaces what the cache holds for
  /// them: a group the relay no longer marks mentionable (or no longer has)
  /// goes. One read, for a few ids. A failed read changes nothing and says
  /// so: false when the cache could not be checked.
  Future<bool> refreshGroups(Set<String> ids) async {
    if (ids.isEmpty) return true;
    final author = ref.read(mentionableGroupsRelayProvider).value?.self;
    if (author == null) return false;
    final List<NostrEvent> events;
    try {
      events = await ref
          .read(relaySessionProvider.notifier)
          .fetchHistory(
            NostrFilter(
              kinds: const [39000],
              authors: [author],
              // With the relay's marker, an empty answer means exactly "no
              // longer mentionable", whatever the token's scope.
              tags: {
                '#d': ids.toList()..sort(),
                '#t': const ['mentionable'],
              },
              limit: ids.length,
            ),
          );
    } catch (error) {
      debugPrint('[CommunityGroups] group refresh failed: $error');
      return false;
    }
    if (!ref.mounted) return false;
    final found = mentionableGroupsFromEvents(events, author);
    forget(ids.where((id) => !found.containsKey(id)));
    if (found.isNotEmpty) {
      _install({...?(state.value ?? _memo.groups), ...found});
    }
    return true;
  }

  /// Drops [ids] from the cache, for groups the relay turned off or refused.
  void forget(Iterable<String> ids) {
    final held = state.value ?? _memo.groups;
    if (held == null || !held.keys.any(ids.contains)) return;
    _install({
      for (final entry in held.entries)
        if (!ids.contains(entry.key)) entry.key: entry.value,
    });
  }

  _GroupsMemo get _memo => ref.read(_groupsMemoProvider);

  void _install(Map<String, MentionableGroup> groups) {
    final held = state.value ?? _memo.groups;
    if (held != null && mapEquals(held, groups)) return;
    _memo.groups = groups;
    state = AsyncData(groups);
  }
}

/// Reads a provider, as a widget's `ref.read` or a container's `read`.
typedef ReadProvider = T Function<T>(ProviderListenable<T> provider);

/// Before a send relies on the picked [groupIds], reads the metadata of those
/// the viewer is not in again: the picker's list is read once per
/// connection, and the relay refuses a `g` tag for a group turned off since.
/// The viewer's own groups are kept current by the channel list. False when
/// the read could not be made (offline, or it failed): the cache stands
/// unchecked.
Future<bool> refreshOutsideGroups(
  ReadProvider read,
  Iterable<String> groupIds,
) async {
  try {
    final mine = read(channelGroupsProvider);
    final outside = {
      for (final id in groupIds)
        if (!mine.containsKey(id)) id,
    };
    if (outside.isEmpty) return true;
    // Offline the read would only wait out its timeout.
    if (read(relaySessionProvider).status != SessionStatus.connected) {
      return false;
    }
    return await read(_communityGroupsProvider.notifier).refreshGroups(outside);
  } catch (error) {
    debugPrint('[CommunityGroups] group refresh failed: $error');
    return false;
  }
}

/// The groups among [groupIds], the viewer's own and others, the relay still
/// marks mentionable, read from its writer pool so neither a stale cache nor
/// a lagging replica says otherwise. Null when the read could not be made
/// (offline, no relay key, a failure): the caller fails closed. A group that
/// is no longer mentionable is forgotten by the picker's list too.
Future<Set<String>?> readMentionableNow(
  ReadProvider read,
  Iterable<String> groupIds,
) async {
  final ids = groupIds.toSet();
  if (ids.isEmpty) return const {};
  try {
    final session = read(relaySessionProvider.notifier);
    final author = read(mentionableGroupsRelayProvider).value?.self;
    if (author == null ||
        read(relaySessionProvider).status != SessionStatus.connected) {
      return null;
    }
    final events = await session.queryRelay([
      NostrFilter(
        kinds: const [39000],
        authors: [author],
        tags: {
          '#d': ids.toList()..sort(),
          '#t': const ['mentionable'],
        },
        limit: ids.length,
        extensions: const {'consistency': 'strong'},
      ),
    ]);
    final live = mentionableGroupsFromEvents(events, author).keys.toSet();
    read(_communityGroupsProvider.notifier).forget(ids.difference(live));
    return live;
  } catch (error) {
    debugPrint('[CommunityGroups] group check failed: $error');
    return null;
  }
}

/// What the relay says when a `g` tag names a group that is not mentionable.
const groupTagRefusal = 'invalid: g tag must name a mentionable group';

/// After the relay refused a send's `g` tag, forgets its groups the viewer
/// is not in, so a retry sends them as text.
void forgetRefusedGroups(
  ReadProvider read,
  Object error,
  Iterable<String> groupIds,
) {
  if (!error.toString().contains(groupTagRefusal)) return;
  try {
    final mine = read(channelGroupsProvider);
    read(_communityGroupsProvider.notifier).forget([
      for (final id in groupIds)
        if (!mine.containsKey(id)) id,
    ]);
  } catch (error) {
    debugPrint('[CommunityGroups] forget failed: $error');
  }
}

final _communityGroupsProvider =
    AsyncNotifierProvider<
      CommunityGroupsNotifier,
      Map<String, MentionableGroup>
    >(CommunityGroupsNotifier.new);

/// The mentionable groups in [events] by id, each group's newest relay-signed
/// metadata ([author]) and no other.
Map<String, MentionableGroup> mentionableGroupsFromEvents(
  Iterable<NostrEvent> events,
  String author,
) {
  final newest = <String, NostrEvent>{};
  for (final event in events) {
    final id = event.getTagValue('d');
    if (event.kind != 39000 || event.pubkey != author || id == null) continue;
    final seen = newest[id];
    if (seen == null || event.createdAt > seen.createdAt) newest[id] = event;
  }
  return {
    for (final group in [
      for (final event in newest.values) ?mentionableGroupFromEvent(event),
    ])
      group.id: group,
  };
}

/// One group the viewer is in: its metadata when it is mentionable (null
/// when it is not, or the metadata is unknown) and the time in Unix seconds
/// the viewer joined it (null when no kind:44100 notice says).
@immutable
class MyGroup {
  final MentionableGroup? group;
  final int? joinedAt;

  const MyGroup({this.group, this.joinedAt});

  @override
  bool operator ==(Object other) =>
      other is MyGroup && other.group == group && other.joinedAt == joinedAt;

  @override
  int get hashCode => Object.hash(group, joinedAt);
}

/// The groups the viewer is in, by id. Written only by the channel list's
/// refresh, under the same fence as the channels it reads beside, so a stale
/// read never replaces a fresh one. Group ids never enter the channel list.
class ChannelGroupsNotifier extends Notifier<Map<String, MyGroup>> {
  String? _scope;

  @override
  Map<String, MyGroup> build() {
    // Groups read for another community or identity never stand in for
    // this one's.
    _scope = channelGroupsScope(
      ref.watch(relayConfigProvider.select((config) => config.baseUrl)),
      ref.watch(myPubkeyProvider),
    );
    return const {};
  }

  /// Installs [groups] read for [scope], unless the scope has changed since.
  void install(String scope, Map<String, MyGroup> groups) {
    if (scope != _scope || mapEquals(state, groups)) return;
    state = groups;
  }
}

/// The scope [ChannelGroupsNotifier.install] takes: relay and identity.
String channelGroupsScope(String relayBaseUrl, String? pubkey) =>
    '$relayBaseUrl:${pubkey?.toLowerCase() ?? ''}';

final channelGroupsProvider =
    NotifierProvider<ChannelGroupsNotifier, Map<String, MyGroup>>(
      ChannelGroupsNotifier.new,
    );

/// The mentionable groups for the picker, chips and sends: the community's
/// ([CommunityGroupsNotifier]) with the viewer's own groups as the channel
/// list last read them, so one of them turned on or off, or renamed, shows
/// as soon as the list reads it.
final mentionableGroupsProvider =
    Provider<AsyncValue<Map<String, MentionableGroup>>>((ref) {
      final mine = ref.watch(channelGroupsProvider);
      return ref
          .watch(_communityGroupsProvider)
          .whenData(
            (all) => mentionableGroupsById([
              for (final group in all.values)
                if (!mine.containsKey(group.id)) group,
              for (final entry in mine.values) ?entry.group,
            ]),
          );
    });

class _ScopeMemo {
  GroupMentionScope value = const {};
}

/// The viewer's mentionable groups: the groups it is in whose `g` mentions
/// address it, each with its join time. The same map until either changes.
final myMentionableGroupsProvider = Provider<GroupMentionScope>((ref) {
  final memo = ref.watch(_scopeMemoProvider);
  final next = <String, int?>{
    for (final MapEntry(:key, :value)
        in ref.watch(channelGroupsProvider).entries)
      if (value.group != null) key: value.joinedAt,
  };
  if (!mapEquals(memo.value, next)) memo.value = next;
  return memo.value;
});

final _scopeMemoProvider = Provider<_ScopeMemo>((ref) {
  ref.watch(relayConfigProvider);
  return _ScopeMemo();
});
