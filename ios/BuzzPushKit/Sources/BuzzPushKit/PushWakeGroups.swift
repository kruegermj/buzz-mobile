import Foundation

/// The viewer's mentionable groups as a push wake knows them: a message that
/// mentions one (`["g", <group id>]`) notifies the viewer as a `p` tag does,
/// from the time it joined, so the wake can find and show it. A port of
/// `push_wake_groups.dart`: change the two together.
///
/// The relay works out who a group mention notifies and wakes the phone
/// through its ordinary `p` leases; the wake then has to find the message,
/// which carries no `p` tag for the viewer. Empty until the relay lists
/// mentionable groups, so on a relay without group mentions nothing changes.
public struct PushWakeGroups: Equatable, Sendable {
  /// Most of the viewer's groups, and of mentionable groups, one wake reads.
  public static let maxGroups = 100

  /// The viewer's mentionable group ids.
  public let ids: Set<String>
  /// Join time per group id, in Unix seconds, where a notice says.
  public let joinedAt: [String: Int]
  /// Each group's members, for counting who a message reaches.
  public let members: [String: Set<String>]

  public static let none = PushWakeGroups(ids: [], joinedAt: [:], members: [:])

  public init(ids: Set<String>, joinedAt: [String: Int], members: [String: Set<String>]) {
    self.ids = ids
    self.joinedAt = joinedAt
    self.members = members
  }

  public var isEmpty: Bool { ids.isEmpty }

  /// The reads that find the viewer's mentionable groups: the group rosters
  /// that list `mine`, its group join notices, and the community's mentionable
  /// groups (labelled `["t", "mentionable"]`).
  public static func filters(mine: String) -> [[String: Any]] {
    [
      ["kinds": [39002], "#p": [mine], "#t": ["group"], "limit": maxGroups],
      ["kinds": [44100], "#p": [mine], "#t": ["group"], "limit": maxGroups],
      ["kinds": [39000], "#t": ["mentionable"], "limit": maxGroups],
    ]
  }

  /// The viewer's mentionable groups in `events`, the answer to `filters`. A
  /// group counts when its newest metadata has `group` as its first `t`, the
  /// bare `["mentionable"]` flag and a handle, is not archived, and its roster
  /// lists `mine`.
  public init(events: [VerifiedNostrEvent], mine: String) {
    struct Key: Hashable {
      let kind: Int
      let id: String
    }
    var newest: [Key: VerifiedNostrEvent] = [:]
    for event in events {
      let tag = event.kind == 44100 ? "h" : "d"
      guard let id = event.tags.first(where: { $0.count >= 2 && $0[0] == tag })?[1] else {
        continue
      }
      let key = Key(kind: event.kind, id: id)
      if let seen = newest[key], seen.createdAt >= event.createdAt { continue }
      newest[key] = event
    }
    var ids: Set<String> = []
    var joinedAt: [String: Int] = [:]
    var members: [String: Set<String>] = [:]
    for (key, event) in newest where key.kind == 39000 && Self.isMentionable(event) {
      guard let roster = newest[Key(kind: 39002, id: key.id)] else { continue }
      let people = Set(
        roster.tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() })
      guard people.contains(mine) else { continue }
      ids.insert(key.id)
      members[key.id] = people
      if let notice = newest[Key(kind: 44100, id: key.id)] {
        joinedAt[key.id] = notice.createdAt
      }
    }
    self.init(ids: ids, joinedAt: joinedAt, members: members)
  }

  private static func isMentionable(_ event: VerifiedNostrEvent) -> Bool {
    var type: String?
    var flag = false
    var handle = false
    for tag in event.tags where !tag.isEmpty {
      switch tag[0] {
      case "t" where tag.count >= 2 && type == nil: type = tag[1]
      case "mentionable" where tag.count == 1: flag = true
      case "handle" where tag.count >= 2 && !tag[1].isEmpty: handle = true
      case "archived" where tag.count >= 2 && tag[1] == "true": return false
      default: break
      }
    }
    return type == "group" && flag && handle
  }

  /// Whether `event` mentions one of these groups at or after the viewer
  /// joined it.
  func mentions(_ event: VerifiedNostrEvent) -> Bool {
    event.tags.contains { tag in
      guard tag.count >= 2, tag[0] == "g", ids.contains(tag[1]) else { return false }
      guard let joined = joinedAt[tag[1]] else { return true }
      return event.createdAt >= joined
    }
  }

  /// Everyone `event` reaches: its `p` tags and the known members of every
  /// group it mentions, each once. The relay counts the same union against
  /// a lease's `p_tags_max`.
  func reach(_ event: VerifiedNostrEvent) -> Int {
    var people: Set<String> = []
    for tag in event.tags where tag.count >= 2 {
      if tag[0] == "p" { people.insert(tag[1].lowercased()) }
      if tag[0] == "g", let group = members[tag[1]] { people.formUnion(group) }
    }
    return people.count
  }

  /// Whether `policy` is a mention lease: it selects messages that tag
  /// `mine`, outside any particular conversation.
  public static func isMentionLease(_ policy: PushResolutionPolicy, mine: String) -> Bool {
    policy.filter.hTags == nil
      && (policy.filter.pTags?.contains { $0.lowercased() == mine } ?? false)
  }

  /// `policy`'s query with the viewer's `#p` replaced by its groups' `#g`.
  public func query(for policy: PushResolutionPolicy, limit: Int) -> [String: Any] {
    var filter = policy.filter.queryFilter(since: nil, limit: limit)
    filter.removeValue(forKey: "#p")
    filter["#g"] = ids.sorted()
    return filter
  }

  /// Whether `policy` selects `event` as a mention of one of these groups:
  /// the lease's filter, ignore filters and suppression apply as they do to
  /// a `p` mention, with the group's members counted in the message's reach.
  public func matches(event: VerifiedNostrEvent, policy: PushResolutionPolicy) -> Bool {
    guard !isEmpty, mentions(event) else { return false }
    let filter = policy.filter
    let asMention = PushLeaseFilter(
      kinds: filter.kinds, authors: filter.authors, eTags: filter.eTags)
    guard asMention.matches(event) else { return false }
    if policy.ignore.contains(where: { $0.matches(event) }) { return false }
    if let maximum = policy.suppress?.pTagsMax, reach(event) > maximum { return false }
    return true
  }
}
