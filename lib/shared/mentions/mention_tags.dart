/// Mention tags on channel messages (portable mention rules, section 8).
///
/// A `["p", key]` tag addresses and notifies a recipient. A two-field
/// `["mention", key]` tag names a reference for display only. A three-field
/// `mention` tag is display metadata for an addressed agent, not a reference.
library;

/// The most keys in one list.
const maxMentionTagKeys = 32;

/// The most distinct `g` tags one message may carry, as the relay allows.
const maxMentionedGroups = 32;

final _key = RegExp(r'^[0-9a-f]{64}$');

/// Whether [key] is a lowercase 64-hex public key.
bool isMentionKey(String key) => _key.hasMatch(key);

/// Whether [tags] address [pubkey] through a `p` tag. A workflow message's
/// owner attribution, `["p", <owner>, "", "owner"]` beside
/// `["buzz:workflow", "true"]`, names who owns the message rather than whom it
/// addresses, so it does not count. The relay adds a plain `p` tag when a
/// workflow does mention its owner. This matches the relay's
/// `is_workflow_owner_attribution`.
///
/// A `["g", <group id>]` tag addresses the viewer too when the group is in
/// [groups], the viewer's mentionable groups, and the message was written
/// at or after the viewer joined it ([createdAt] against the group's join
/// time; a group with no known join time, or a message with no time, counts).
/// Like `p`, a group mention reaches its members from when they joined.
///
/// Unread catch-up asks this of every message it reads, most of which carry
/// no `p` tag, so it is one pass that does nothing for the other tags.
bool tagsAddress(
  Iterable<List<String>> tags,
  String pubkey, {
  GroupMentionScope groups = const {},
  int? createdAt,
}) {
  String? normalized;
  var workflow = false;
  var ownerAttribution = false;
  for (final tag in tags) {
    if (tag.length < 2) continue;
    final name = tag[0];
    if (name == 'g') {
      if (groups.isEmpty || !groups.containsKey(tag[1])) continue;
      final joinedAt = groups[tag[1]];
      if (joinedAt == null || createdAt == null || createdAt >= joinedAt) {
        return true;
      }
    } else if (name == 'p') {
      if (tag[1].toLowerCase() != (normalized ??= pubkey.toLowerCase())) {
        continue;
      }
      // Any other `p` tag for the key addresses it, workflow or not.
      if (tag.length < 4 || tag[3] != 'owner') return true;
      ownerAttribution = true;
    } else if (name == 'buzz:workflow' && tag.length == 2 && tag[1] == 'true') {
      workflow = true;
    }
  }
  return ownerAttribution && !workflow;
}

const _groupKeyPrefix = 'group:';

/// The key a picked group is bound under in the composer, where every other
/// pick is bound under a public key. It is never a valid public key, so no
/// person path can mistake it for one.
String groupMentionKey(String groupId) => '$_groupKeyPrefix$groupId';

/// The group id [key] names, or null for a person's or agent's key.
String? groupIdOfMentionKey(String key) => key.startsWith(_groupKeyPrefix)
    ? key.substring(_groupKeyPrefix.length)
    : null;

/// The viewer's mentionable groups, by group id, each with the time in Unix
/// seconds the viewer joined it, or null when that time is unknown.
typedef GroupMentionScope = Map<String, int?>;

/// The group ids a message's `["g", <id>]` tags name, in first-seen order.
List<String> readGroupMentionTags(Iterable<List<String>> tags) {
  final ids = <String>[];
  for (final tag in tags) {
    if (tag.length >= 2 && tag[0] == 'g' && tag[1].isNotEmpty) {
      if (!ids.contains(tag[1])) ids.add(tag[1]);
    }
  }
  return ids;
}

/// Why a writer refused a message's mention tags.
enum MentionTagError { notMember, invalid, tooMany, tooManyGroups }

class MentionTagException implements Exception {
  final MentionTagError error;
  const MentionTagException(this.error);

  @override
  String toString() => switch (error) {
    MentionTagError.notMember =>
      'A mentioned person is not in this conversation',
    MentionTagError.invalid => 'A mention has an invalid key',
    MentionTagError.tooMany => 'A message can mention at most 32 people',
    MentionTagError.tooManyGroups => 'A message can mention at most 32 groups',
  };
}

/// The ordered `p`, `g` and `mention` tags for one message. [members] must
/// hold the channel members, including the sender. [groups] are the ids of
/// the mentioned groups, one `g` tag each; the people they reach are counted
/// where their rosters are known, by [checkMentionReach]. Throws
/// [MentionTagException] instead of dropping or converting a bad key.
List<List<String>> writeMentionTags({
  required Iterable<String> recipients,
  required Iterable<String> references,
  required Set<String> members,
  Iterable<String> groups = const [],
}) {
  List<String> unique(Iterable<String> keys) {
    final list = <String>[];
    for (final key in keys) {
      if (!isMentionKey(key)) {
        throw const MentionTagException(MentionTagError.invalid);
      }
      if (!list.contains(key)) list.add(key);
    }
    if (list.length > maxMentionTagKeys) {
      throw const MentionTagException(MentionTagError.tooMany);
    }
    return list;
  }

  final p = unique(recipients);
  final mention = unique(references);
  if (p.any((key) => !members.contains(key))) {
    throw const MentionTagException(MentionTagError.notMember);
  }
  checkMentionedGroups(groups);
  return [
    for (final key in p) ['p', key],
    for (final id in {...groups}) ['g', id],
    for (final key in mention) ['mention', key],
  ];
}

/// Throws [MentionTagException] when [groups] name more than
/// [maxMentionedGroups] distinct groups, which the relay refuses. Checked
/// before any roster is read.
void checkMentionedGroups(Iterable<String> groups) {
  if ({...groups}.length > maxMentionedGroups) {
    throw const MentionTagException(MentionTagError.tooManyGroups);
  }
}

/// Throws [MentionTagException] when [recipients] and the members of the
/// mentioned groups, [groupMembers], are more than [maxMentionTagKeys]
/// people together. Each person counts once. As the relay expands a group
/// for push, the [sender] is left out of it: the sender counts only when
/// [recipients] name them explicitly.
void checkMentionReach(
  Iterable<String> recipients,
  Iterable<Set<String>> groupMembers, {
  required String? sender,
}) {
  final self = sender?.toLowerCase();
  final reached = {
    for (final key in recipients) key.toLowerCase(),
    for (final group in groupMembers)
      for (final member in group)
        if (member.toLowerCase() != self) member.toLowerCase(),
  };
  if (reached.length > maxMentionTagKeys) {
    throw const MentionTagException(MentionTagError.tooMany);
  }
}

/// The keys a message addresses ([mentions]) and names without notifying
/// ([references]), in first-seen order. Invalid keys are ignored. A key in
/// both lists is addressed.
({List<String> mentions, List<String> references}) readMentionTags(
  Iterable<List<String>> tags,
) {
  final mentions = <String>[];
  final references = <String>[];
  for (final tag in tags) {
    if (tag.length < 2 || !isMentionKey(tag[1])) continue;
    if (tag[0] == 'p') {
      if (!mentions.contains(tag[1])) mentions.add(tag[1]);
    } else if (tag[0] == 'mention' && tag.length == 2) {
      if (!references.contains(tag[1])) references.add(tag[1]);
    }
  }
  return (mentions: mentions, references: references);
}

/// Every key a message names, for resolving profile names.
Set<String> mentionedPubkeysFromTags(Iterable<List<String>> tags) {
  final read = readMentionTags(tags);
  return {...read.mentions, ...read.references};
}

/// A Home card's heading for a mention by [author]: "mentioned you" when the
/// message addresses the viewer itself ([direct], a `p` tag), even if it
/// names a group too, else "mentioned a group you're in".
String mentionTitle(String author, {required bool direct}) =>
    direct ? '$author mentioned you' : "$author mentioned a group you're in";
