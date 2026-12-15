import '../relay/nostr_models.dart';
import 'push_subscription.dart';
import 'push_wake_eligibility.dart';

/// Most of the viewer's group join and leave notices one wake reads. A
/// group whose last notice is older is not known to the wake.
const pushWakeMaxGroupNotices = 200;

/// Most groups one wake reads metadata or members for.
const pushWakeMaxGroups = 100;

/// What a push wake knows about the viewer's groups: a message that
/// mentions one of its mentionable groups (`["g", <group id>]`) notifies the
/// viewer as a `p` tag does, from the time it joined, so the wake can find
/// and show it.
///
/// The relay works out who a group mention notifies and wakes the phone
/// through its ordinary `p` leases; the wake then has to find the message,
/// which carries no `p` tag for the viewer. A relay without group mentions
/// marks no group mentionable, so the wake finds none and nothing changes.
///
/// Read in steps: the viewer's join and leave notices say which groups it is
/// in and since when ([joined]); those groups' metadata says which are
/// mentionable ([mentionable]); and for the group-tagged messages a wake
/// found, the groups' members count who each message reaches.
class PushWakeGroups {
  /// The groups the viewer is in, each with the time it joined (Unix
  /// seconds), from its newest join notice.
  final Map<String, int> joined;

  /// Which of [joined] are mentionable, once their metadata was read.
  final Set<String> mentionable;

  const PushWakeGroups({this.joined = const {}, this.mentionable = const {}});

  static const none = PushWakeGroups();

  /// Whether there are groups to look for mentions of. Before the metadata
  /// is read, any group the viewer is in might be mentionable.
  bool get hasCandidates => joined.isNotEmpty;

  /// Whether [event] names one of the viewer's groups, whatever its time:
  /// what a group query's wire filter matches.
  bool names(NostrEvent event) => event.tags.any(
    (tag) => tag.length >= 2 && tag[0] == 'g' && joined.containsKey(tag[1]),
  );

  /// Whether [event] mentions one of the viewer's mentionable groups at or
  /// after the viewer joined it.
  bool mentions(NostrEvent event) => event.tags.any(
    (tag) =>
        tag.length >= 2 &&
        tag[0] == 'g' &&
        mentionable.contains(tag[1]) &&
        event.createdAt >= joined[tag[1]]!,
  );

  /// These groups with [mentionable] set from the [trusted] metadata in
  /// [events].
  PushWakeGroups withMetadata(
    Iterable<NostrEvent> events,
    bool Function(NostrEvent event) trusted,
  ) {
    final newest = <String, NostrEvent>{};
    for (final event in events) {
      if (event.kind != 39000 || !trusted(event)) continue;
      final id = event.getTagValue('d');
      if (id == null || !joined.containsKey(id)) continue;
      final seen = newest[id];
      if (seen == null || event.createdAt > seen.createdAt) newest[id] = event;
    }
    return PushWakeGroups(
      joined: joined,
      mentionable: {
        for (final MapEntry(key: id, value: event) in newest.entries)
          if (_mentionable(event)) id,
      },
    );
  }
}

/// The read that says which groups the viewer is in: its group join and
/// leave notices.
Map<String, dynamic> pushWakeGroupNoticeFilter(String mine) => {
  'kinds': [
    EventKind.memberAddedNotification,
    EventKind.memberRemovedNotification,
  ],
  '#p': [mine],
  '#t': ['group'],
  'limit': pushWakeMaxGroupNotices,
};

/// The viewer's groups in [events], the answer to
/// [pushWakeGroupNoticeFilter]: each group whose newest [trusted] notice is
/// a join, with that join's time.
PushWakeGroups pushWakeGroupsFromNotices(
  Iterable<NostrEvent> events,
  bool Function(NostrEvent event) trusted,
) {
  final newest = <String, NostrEvent>{};
  for (final event in events) {
    if (event.kind != EventKind.memberAddedNotification &&
        event.kind != EventKind.memberRemovedNotification) {
      continue;
    }
    final id = event.channelId;
    if (id == null || !trusted(event)) continue;
    final seen = newest[id];
    if (seen == null || event.createdAt >= seen.createdAt) newest[id] = event;
  }
  return PushWakeGroups(
    joined: {
      for (final MapEntry(key: id, value: event) in newest.entries)
        if (event.kind == EventKind.memberAddedNotification)
          id: event.createdAt,
    },
  );
}

/// The viewer's groups a wake reads metadata and mentions for: at most
/// [pushWakeMaxGroups], the newest joins first.
List<String> pushWakeGroupIds(PushWakeGroups groups) {
  final entries = groups.joined.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return [for (final entry in entries.take(pushWakeMaxGroups)) entry.key]
    ..sort();
}

/// The read of the metadata of the viewer's groups.
Map<String, dynamic> pushWakeGroupMetadataFilter(PushWakeGroups groups) {
  final ids = pushWakeGroupIds(groups);
  return {
    'kinds': [39000],
    '#d': ids,
    '#t': ['group'],
    'limit': ids.length,
  };
}

bool _mentionable(NostrEvent event) {
  String? type;
  var flag = false;
  var handle = false;
  for (final tag in event.tags) {
    if (tag.isEmpty) continue;
    switch (tag[0]) {
      case 't' when tag.length >= 2 && type == null:
        type = tag[1];
      case 'mentionable' when tag.length == 1:
        flag = true;
      case 'handle' when tag.length >= 2 && tag[1].isNotEmpty:
        handle = true;
      case 'archived' when tag.length >= 2 && tag[1] == 'true':
        return false;
    }
  }
  return type == 'group' && flag && handle;
}

/// Whether [subscription] is a mention lease: it selects messages that tag
/// [mine], outside any particular conversation. Only these find group
/// mentions, so a group mention keeps its mention category.
bool pushWakeIsMentionLease(BuzzPushSubscription subscription, String mine) {
  final filter = subscription.filter;
  return filter.hTags == null &&
      (filter.pTags?.any((key) => key.toLowerCase() == mine) ?? false);
}

/// [subscription]'s query with the viewer's `#p` replaced by its groups'
/// `#g`, to find the group mentions the lease's wake was for.
Map<String, dynamic> pushWakeGroupQuery(
  BuzzPushSubscription subscription,
  PushWakeGroups groups,
) => {
  ...subscription.filter.toJson()..remove('#p'),
  '#g': pushWakeGroupIds(groups),
};

BuzzPushFilter _asMention(BuzzPushFilter filter) => BuzzPushFilter(
  kinds: filter.kinds,
  authors: filter.authors,
  eTags: filter.eTags,
);

/// Whether [event] answers [subscription]'s group query: what paging counts,
/// before the join time and the lease's ignores and limit apply.
bool pushWakeGroupQueryMatches(
  BuzzPushSubscription subscription,
  NostrEvent event,
  PushWakeGroups groups,
) =>
    groups.names(event) &&
    pushFilterMatches(_asMention(subscription.filter), event);

/// Whether the mention lease [subscription] selects [event] as a mention of
/// one of the viewer's mentionable [groups]: the lease's filter and ignore
/// filters apply as they do to a `p` mention. Its `p_tags_max` is checked by
/// [pushWakeWithinReach], as for every message that names a group.
bool pushWakeGroupMatches(
  BuzzPushSubscription subscription,
  NostrEvent event,
  PushWakeGroups groups,
) =>
    groups.mentions(event) &&
    pushFilterMatches(_asMention(subscription.filter), event) &&
    !subscription.ignore.any((ignore) => pushFilterMatches(ignore, event));

/// The groups [events] mention, for reading their members.
Set<String> pushWakeMentionedGroups(Iterable<NostrEvent> events) => {
  for (final event in events)
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'g' && tag[1].isNotEmpty) tag[1],
};

/// The read of the members of [ids] (at most [pushWakeMaxGroups]).
Map<String, dynamic> pushWakeGroupMembersFilter(Iterable<String> ids) {
  final list = (ids.toList()..sort()).take(pushWakeMaxGroups).toList();
  return {
    'kinds': [39002],
    '#d': list,
    '#t': ['group'],
    'limit': list.length,
  };
}

/// Each group's members in [events], from its newest [trusted] roster.
Map<String, Set<String>> pushWakeGroupMembers(
  Iterable<NostrEvent> events,
  bool Function(NostrEvent event) trusted,
) {
  final newest = <String, NostrEvent>{};
  for (final event in events) {
    if (event.kind != 39002) continue;
    final id = event.getTagValue('d');
    if (id == null || !trusted(event)) continue;
    final seen = newest[id];
    if (seen == null || event.createdAt > seen.createdAt) newest[id] = event;
  }
  return {
    for (final MapEntry(key: id, value: roster) in newest.entries)
      id: {
        for (final tag in roster.tags)
          if (tag.length >= 2 && tag[0] == 'p') tag[1].toLowerCase(),
      },
  };
}

/// Whether [event] reaches no more people than [subscription] allows: its
/// `p` tags and every member of each group it names, each once, as the relay
/// counts them against `p_tags_max`. A group whose members aren't in
/// [members] couldn't be read; its message counts as over any limit, as a
/// roster too big to read is past any limit anyway.
bool pushWakeWithinReach(
  BuzzPushSubscription subscription,
  NostrEvent event,
  Map<String, Set<String>> members,
) {
  final maximum = subscription.suppress?.pTagsMax;
  if (maximum == null) return true;
  final groups = [
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'g') tag[1],
  ];
  if (groups.isEmpty) return true;
  final reached = <String>{
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'p') tag[1].toLowerCase(),
  };
  for (final id in groups) {
    final group = members[id];
    if (group == null) return false;
    reached.addAll(group);
  }
  return reached.length <= maximum;
}
