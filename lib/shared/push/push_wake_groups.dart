import '../relay/nostr_models.dart';
import 'push_subscription.dart';
import 'push_wake_eligibility.dart';

/// Most of the viewer's group join and leave notices one wake reads. A
/// group whose last notice is older is not known to the wake.
const pushWakeMaxGroupNotices = 500;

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

  /// These groups with [mentionable] set from the metadata in [events].
  PushWakeGroups withMetadata(
    Iterable<NostrEvent> events,
    PushWakeGroupAuthority authority,
  ) => PushWakeGroups(
    joined: joined,
    mentionable: pushWakeMentionableGroups(
      events,
      authority,
    ).intersection(joined.keys.toSet()),
  );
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

/// Who group state must come from: the relay's [key], and a valid
/// signature, checked only on the records that decide something.
class PushWakeGroupAuthority {
  final String key;
  final bool Function(NostrEvent event) verify;

  const PushWakeGroupAuthority(this.key, this.verify);

  bool signs(NostrEvent event) => event.pubkey.toLowerCase() == key;
}

/// The viewer's groups in [events], the answer to
/// [pushWakeGroupNoticeFilter]: each group it is in, with the time it joined
/// since it last left. A join notice for someone already in the group (a
/// re-add) doesn't move that time.
PushWakeGroups pushWakeGroupsFromNotices(
  Iterable<NostrEvent> events,
  PushWakeGroupAuthority authority,
) {
  final notices = [
    for (final event in events)
      if ((event.kind == EventKind.memberAddedNotification ||
              event.kind == EventKind.memberRemovedNotification) &&
          event.channelId != null &&
          authority.signs(event))
        event,
  ]..sort(_noticeOrder);
  final joinedBy = <String, NostrEvent>{};
  for (final notice in notices) {
    final id = notice.channelId!;
    if (notice.kind == EventKind.memberRemovedNotification) {
      // A leave changes membership, so it is verified too.
      if (joinedBy.containsKey(id) && authority.verify(notice)) {
        joinedBy.remove(id);
      }
    } else if (!joinedBy.containsKey(id)) {
      joinedBy[id] = notice;
    }
  }
  return PushWakeGroups(
    joined: {
      for (final MapEntry(key: id, value: notice) in joinedBy.entries)
        if (authority.verify(notice)) id: notice.createdAt,
    },
  );
}

/// Oldest first; at the same second a leave before a join, so the order is
/// the same on every run and on both platforms.
int _noticeOrder(NostrEvent a, NostrEvent b) {
  final time = a.createdAt.compareTo(b.createdAt);
  return time != 0 ? time : b.kind.compareTo(a.kind);
}

/// Each group in [events] (kind 39000) whose newest metadata the relay
/// signed, and whether it is mentionable now.
Map<String, bool> _groupMetadata(
  Iterable<NostrEvent> events,
  PushWakeGroupAuthority authority,
) {
  final newest = _newestBy(
    events.where((event) => event.kind == 39000 && authority.signs(event)),
  );
  return {
    for (final MapEntry(key: id, value: event) in newest.entries)
      if (authority.verify(event)) id: _mentionable(event),
  };
}

/// The groups in [events] (kind 39000) that are mentionable now, from each
/// group's newest metadata.
Set<String> pushWakeMentionableGroups(
  Iterable<NostrEvent> events,
  PushWakeGroupAuthority authority,
) => {
  for (final MapEntry(key: id, value: on) in _groupMetadata(
    events,
    authority,
  ).entries)
    if (on) id,
};

Map<String, NostrEvent> _newestBy(Iterable<NostrEvent> events) {
  final newest = <String, NostrEvent>{};
  for (final event in events) {
    final id = event.getTagValue('d');
    if (id == null) continue;
    final seen = newest[id];
    if (seen == null || event.createdAt > seen.createdAt) newest[id] = event;
  }
  return newest;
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

/// The read of the metadata and members of [ids] (at most
/// [pushWakeMaxGroups]): which of them count, and who is in them.
List<Map<String, dynamic>> pushWakeGroupReachFilters(Iterable<String> ids) {
  final list = (ids.toList()..sort()).take(pushWakeMaxGroups).toList();
  return [
    for (final kind in [39000, 39002])
      {
        'kinds': [kind],
        '#d': list,
        '#t': ['group'],
        'limit': list.length,
      },
  ];
}

/// Who the groups a message names reach, the answer to
/// [pushWakeGroupReachFilters]: which groups' metadata was read
/// ([described]), which of those are mentionable now, and the members of
/// those whose roster was read.
typedef PushWakeGroupReach = ({
  Set<String> described,
  Set<String> mentionable,
  Map<String, Set<String>> members,
});

PushWakeGroupReach pushWakeGroupReach(
  Iterable<NostrEvent> events,
  PushWakeGroupAuthority authority,
) {
  final metadata = _groupMetadata(events, authority);
  final mentionable = {
    for (final MapEntry(key: id, value: on) in metadata.entries)
      if (on) id,
  };
  final rosters = _newestBy(
    events.where(
      (event) =>
          event.kind == 39002 &&
          authority.signs(event) &&
          mentionable.contains(event.getTagValue('d')),
    ),
  );
  return (
    described: metadata.keys.toSet(),
    mentionable: mentionable,
    members: {
      for (final MapEntry(key: id, value: roster) in rosters.entries)
        if (authority.verify(roster))
          id: {
            for (final tag in roster.tags)
              if (tag.length >= 2 && tag[0] == 'p') tag[1].toLowerCase(),
          },
    },
  );
}

/// What a group-only match comes to once its groups' reach is read.
enum PushWakeGroupVerdict {
  /// It shows.
  notify,

  /// It is known not to notify: past the lease's limit, say.
  quiet,

  /// What would decide it couldn't be read, so the wake can't say.
  unknown,
}

/// What the mention lease [subscription]'s group-only match of [event] comes
/// to, given [reach], the named groups' newest metadata and rosters.
///
/// It notifies [mine] only through a named group it is in by [groups] from
/// before the message, that is still mentionable, and whose newest roster
/// still lists it: a member who left since, or a group whose mentions were
/// turned off, isn't notified.
///
/// As the relay counts against the lease's `p_tags_max` (block/buzz
/// `push_runtime.rs`, `Recipients`): the event's `p` tags without a workflow
/// owner attribution ([pushWakePTagCount]), plus each member of a mentionable
/// group it names who is neither its author nor already tagged. A group whose
/// metadata says it isn't mentionable now reaches nobody.
///
/// People known to be reached already past the limit make it
/// [PushWakeGroupVerdict.quiet], as does no named group that could notify
/// [mine]. Otherwise a named group whose reach wasn't read (no metadata, or no
/// roster for a mentionable one) makes it [PushWakeGroupVerdict.unknown].
PushWakeGroupVerdict pushWakeGroupVerdict(
  BuzzPushSubscription subscription,
  NostrEvent event,
  PushWakeGroups groups,
  PushWakeGroupReach reach, {
  required String mine,
}) {
  final named = {
    for (final tag in event.tags)
      if (tag.length >= 2 && tag[0] == 'g') tag[1],
  };
  final author = event.pubkey.toLowerCase();
  final tagged = pushWakeMentionedReaders(event);
  // Group members the `p` tags don't already name; never the author, whom
  // writing to a group doesn't mention.
  final members = <String>{};
  var unread = false;
  // Whether a group notifies [mine], or might once its reach is read.
  var lists = false;
  var mightList = false;
  for (final id in named) {
    final joinedAt = groups.joined[id];
    final member = joinedAt != null && event.createdAt >= joinedAt;
    if (!reach.described.contains(id)) {
      unread = true;
      mightList |= member;
    } else if (reach.mentionable.contains(id)) {
      final roster = reach.members[id];
      if (roster == null) {
        unread = true;
        mightList |= member;
      } else {
        lists |= member && roster.contains(mine);
        members.addAll(
          roster.where((key) => key != author && !tagged.contains(key)),
        );
      }
    }
  }
  final maximum = subscription.suppress?.pTagsMax;
  if (maximum != null && pushWakePTagCount(event) + members.length > maximum) {
    return PushWakeGroupVerdict.quiet;
  }
  if (!lists) {
    return mightList
        ? PushWakeGroupVerdict.unknown
        : PushWakeGroupVerdict.quiet;
  }
  return unread ? PushWakeGroupVerdict.unknown : PushWakeGroupVerdict.notify;
}
