import '../relay/nostr_models.dart';
import 'push_subscription.dart';
import 'push_wake_eligibility.dart';

/// Most of the viewer's groups, and of mentionable groups, one wake reads.
const pushWakeMaxGroups = 100;

/// The viewer's mentionable groups as a push wake knows them: a message
/// that mentions one (`["g", <group id>]`) notifies the viewer as a `p` tag
/// does, from the time it joined, so the wake can find and show it.
///
/// The relay works out who a group mention notifies and wakes the phone
/// through its ordinary `p` leases; the wake then has to find the message,
/// which carries no `p` tag for the viewer. Empty until the relay lists
/// mentionable groups, so on a relay without group mentions nothing changes.
class PushWakeGroups {
  /// Join time per group id, in Unix seconds, or null when unknown.
  final Map<String, int?> joinedAt;

  /// Each group's members, for counting who a message reaches.
  final Map<String, Set<String>> members;

  const PushWakeGroups({this.joinedAt = const {}, this.members = const {}});

  static const none = PushWakeGroups();

  bool get isEmpty => joinedAt.isEmpty;

  /// Whether [event] mentions one of these groups at or after the viewer
  /// joined it.
  bool mentions(NostrEvent event) {
    for (final tag in event.tags) {
      if (tag.length < 2 || tag[0] != 'g' || !joinedAt.containsKey(tag[1])) {
        continue;
      }
      final joined = joinedAt[tag[1]];
      if (joined == null || event.createdAt >= joined) return true;
    }
    return false;
  }

  /// Everyone [event] reaches: its `p` tags and the known members of every
  /// group it mentions, each once. The relay counts the same union against
  /// a lease's `p_tags_max`.
  int reach(NostrEvent event) => {
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'p') tag[1].toLowerCase(),
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'g') ...?members[tag[1]],
  }.length;
}

/// The reads that find the viewer's mentionable groups, in one request: the
/// group rosters that list [mine], its group join notices, and the
/// community's mentionable groups (labelled `["t", "mentionable"]`).
List<Map<String, dynamic>> pushWakeGroupFilters(String mine) => [
  {
    'kinds': [39002],
    '#p': [mine],
    '#t': ['group'],
    'limit': pushWakeMaxGroups,
  },
  {
    'kinds': [EventKind.memberAddedNotification],
    '#p': [mine],
    '#t': ['group'],
    'limit': pushWakeMaxGroups,
  },
  {
    'kinds': [39000],
    '#t': ['mentionable'],
    'limit': pushWakeMaxGroups,
  },
];

/// The viewer's mentionable groups in [events], the answer to
/// [pushWakeGroupFilters]. A group counts when its newest metadata has
/// `group` as its first `t`, the bare `["mentionable"]` flag and a handle,
/// is not archived, and was signed by [relayKey] when that is known; and
/// when its roster lists [mine].
PushWakeGroups pushWakeGroupsFrom(
  Iterable<NostrEvent> events,
  String mine, {
  String? relayKey,
}) {
  final newest = <(int, String), NostrEvent>{};
  for (final event in events) {
    if (relayKey != null &&
        event.kind != EventKind.memberAddedNotification &&
        event.pubkey.toLowerCase() != relayKey) {
      continue;
    }
    final id = event.kind == EventKind.memberAddedNotification
        ? event.channelId
        : event.getTagValue('d');
    if (id == null) continue;
    final key = (event.kind, id);
    final seen = newest[key];
    if (seen == null || event.createdAt > seen.createdAt) newest[key] = event;
  }
  final joinedAt = <String, int?>{};
  final members = <String, Set<String>>{};
  for (final MapEntry(key: (kind, id), value: event) in newest.entries) {
    if (kind != 39000 || !_mentionable(event)) continue;
    final roster = newest[(39002, id)];
    if (roster == null) continue;
    final people = {
      for (final tag in roster.tags)
        if (tag.length >= 2 && tag[0] == 'p') tag[1].toLowerCase(),
    };
    if (!people.contains(mine)) continue;
    members[id] = people;
    joinedAt[id] = newest[(EventKind.memberAddedNotification, id)]?.createdAt;
  }
  return PushWakeGroups(joinedAt: joinedAt, members: members);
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
/// [mine], outside any particular conversation. A group mention reaches the
/// viewer through these.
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
  '#g': groups.joinedAt.keys.toList()..sort(),
};

/// Whether [subscription] selects [event] as a mention of one of the
/// viewer's [groups]: the lease's filter, ignore filters and suppression
/// apply as they do to a `p` mention, with the group's members counted in
/// the message's reach.
bool pushWakeGroupMatches(
  BuzzPushSubscription subscription,
  NostrEvent event,
  PushWakeGroups groups,
) {
  if (groups.isEmpty || !groups.mentions(event)) return false;
  final filter = subscription.filter;
  final asMention = BuzzPushFilter(
    kinds: filter.kinds,
    authors: filter.authors,
    eTags: filter.eTags,
  );
  if (!pushFilterMatches(asMention, event)) return false;
  if (subscription.ignore.any((ignore) => pushFilterMatches(ignore, event))) {
    return false;
  }
  final maximum = subscription.suppress?.pTagsMax;
  return maximum == null || groups.reach(event) <= maximum;
}
