import Foundation

/// What a push wake knows about the viewer's groups: a message that mentions
/// one of its mentionable groups (`["g", <group id>]`) notifies the viewer as
/// a `p` tag does, from the time it joined, so the wake can find and show it.
/// A port of `push_wake_groups.dart`: change the two together.
///
/// The relay works out who a group mention notifies and wakes the phone
/// through its ordinary `p` leases; the wake then has to find the message,
/// which carries no `p` tag for the viewer. The relay marks a group
/// mentionable only while it routes group mentions, so on a relay without
/// them the wake finds none and nothing changes.
///
/// Read in steps: the viewer's join and leave notices say which groups it is
/// in and since when (`joined`); those groups' metadata says which are
/// mentionable (`mentionable`); and for the group-tagged messages a wake
/// found, the groups' members count who each message reaches.
public struct PushWakeGroups: Equatable, Sendable {
  /// Most of the viewer's group join and leave notices one wake reads.
  public static let maxNotices = 200
  /// Most groups one wake reads metadata, mentions or members for.
  public static let maxGroups = 100

  /// The groups the viewer is in, each with the time it joined.
  public let joined: [String: Int]
  /// Which of `joined` are mentionable, once their metadata was read.
  public let mentionable: Set<String>

  public static let none = PushWakeGroups(joined: [:], mentionable: [])

  public init(joined: [String: Int], mentionable: Set<String>) {
    self.joined = joined
    self.mentionable = mentionable
  }

  /// Whether there are groups to look for mentions of.
  public var hasCandidates: Bool { !joined.isEmpty }

  /// The read that says which groups `mine` is in: its group join and leave
  /// notices.
  public static func noticeFilter(mine: String) -> [String: Any] {
    ["kinds": [44100, 44101], "#p": [mine], "#t": ["group"], "limit": maxNotices]
  }

  /// The viewer's groups in `events`, the answer to `noticeFilter`: each group
  /// whose newest `trusted` notice is a join, with that join's time.
  public init(notices events: [VerifiedNostrEvent], trusted: (VerifiedNostrEvent) -> Bool) {
    var newest: [String: VerifiedNostrEvent] = [:]
    for event in events where event.kind == 44100 || event.kind == 44101 {
      guard let id = Self.tag("h", in: event), trusted(event) else { continue }
      if let seen = newest[id], seen.createdAt > event.createdAt { continue }
      newest[id] = event
    }
    var joined: [String: Int] = [:]
    for (id, event) in newest where event.kind == 44100 { joined[id] = event.createdAt }
    self.init(joined: joined, mentionable: [])
  }

  /// The groups a wake reads metadata and mentions for: at most `maxGroups`,
  /// the newest joins first.
  public var ids: [String] {
    joined.sorted { $0.value > $1.value }.prefix(Self.maxGroups).map(\.key).sorted()
  }

  /// The read of the metadata of the viewer's groups.
  public var metadataFilter: [String: Any] {
    ["kinds": [39000], "#d": ids, "#t": ["group"], "limit": ids.count]
  }

  /// These groups with `mentionable` set from the `trusted` metadata in
  /// `events`.
  public func withMetadata(
    _ events: [VerifiedNostrEvent], trusted: (VerifiedNostrEvent) -> Bool
  ) -> PushWakeGroups {
    var newest: [String: VerifiedNostrEvent] = [:]
    for event in events where event.kind == 39000 {
      guard let id = Self.tag("d", in: event), joined[id] != nil, trusted(event) else {
        continue
      }
      if let seen = newest[id], seen.createdAt >= event.createdAt { continue }
      newest[id] = event
    }
    return PushWakeGroups(
      joined: joined,
      mentionable: Set(newest.filter { Self.isMentionable($0.value) }.keys))
  }

  private static func tag(_ name: String, in event: VerifiedNostrEvent) -> String? {
    event.tags.first { $0.count >= 2 && $0[0] == name }?[1]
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

  /// Whether `event` mentions one of the viewer's mentionable groups at or
  /// after the viewer joined it.
  func mentions(_ event: VerifiedNostrEvent) -> Bool {
    event.tags.contains { tag in
      guard tag.count >= 2, tag[0] == "g", mentionable.contains(tag[1]),
        let joinedAt = joined[tag[1]]
      else { return false }
      return event.createdAt >= joinedAt
    }
  }

  /// Whether `policy` is a mention lease: it selects messages that tag `mine`,
  /// outside any particular conversation. Only these find group mentions, so a
  /// group mention keeps its mention category.
  public static func isMentionLease(_ policy: PushResolutionPolicy, mine: String) -> Bool {
    policy.filter.hTags == nil
      && (policy.filter.pTags?.contains { $0.lowercased() == mine } ?? false)
  }

  /// `policy`'s query with the viewer's `#p` replaced by its groups' `#g`.
  public func query(for policy: PushResolutionPolicy, limit: Int) -> [String: Any] {
    var filter = policy.filter.queryFilter(since: nil, limit: limit)
    filter.removeValue(forKey: "#p")
    filter["#g"] = ids
    return filter
  }

  /// Whether the mention lease `policy` selects `event` as a mention of one of
  /// the viewer's mentionable groups: the lease's filter and ignore filters
  /// apply as they do to a `p` mention. Its `p_tags_max` is checked by
  /// `withinReach`, as for every message that names a group.
  public func matches(event: VerifiedNostrEvent, policy: PushResolutionPolicy) -> Bool {
    guard mentions(event) else { return false }
    let filter = policy.filter
    let asMention = PushLeaseFilter(
      kinds: filter.kinds, authors: filter.authors, eTags: filter.eTags)
    guard asMention.matches(event) else { return false }
    return !policy.ignore.contains { $0.matches(event) }
  }

  /// The groups `events` mention, for reading their members.
  public static func mentionedGroups(_ events: [VerifiedNostrEvent]) -> Set<String> {
    Set(events.flatMap { event in
      event.tags.filter { $0.count >= 2 && $0[0] == "g" && !$0[1].isEmpty }.map { $0[1] }
    })
  }

  /// The read of the members of `ids` (at most `maxGroups`).
  public static func membersFilter(_ ids: Set<String>) -> [String: Any] {
    let list = Array(ids.sorted().prefix(maxGroups))
    return ["kinds": [39002], "#d": list, "#t": ["group"], "limit": list.count]
  }

  /// Each group's members in `events`, from its newest `trusted` roster.
  public static func members(
    _ events: [VerifiedNostrEvent], trusted: (VerifiedNostrEvent) -> Bool
  ) -> [String: Set<String>] {
    var newest: [String: VerifiedNostrEvent] = [:]
    for event in events where event.kind == 39002 {
      guard let id = tag("d", in: event), trusted(event) else { continue }
      if let seen = newest[id], seen.createdAt >= event.createdAt { continue }
      newest[id] = event
    }
    return newest.mapValues { roster in
      Set(roster.tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() })
    }
  }

  /// Whether `event` reaches no more people than `policy` allows: its `p` tags
  /// and every member of each group it names, each once, as the relay counts
  /// them against `p_tags_max`. A group whose members aren't in `members`
  /// couldn't be read; its message counts as over any limit.
  public static func withinReach(
    _ event: VerifiedNostrEvent, policy: PushResolutionPolicy, members: [String: Set<String>]
  ) -> Bool {
    guard let maximum = policy.suppress?.pTagsMax else { return true }
    let groups = event.tags.filter { $0.count >= 2 && $0[0] == "g" }.map { $0[1] }
    guard !groups.isEmpty else { return true }
    var reached = Set(
      event.tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() })
    for id in groups {
      guard let group = members[id] else { return false }
      reached.formUnion(group)
    }
    return reached.count <= maximum
  }
}
