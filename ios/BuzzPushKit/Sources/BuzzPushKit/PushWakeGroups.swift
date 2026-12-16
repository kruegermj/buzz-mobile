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
/// Who group state must come from: the relay's key, and a valid signature,
/// checked only on the records that decide something.
public struct PushWakeGroupAuthority: Sendable {
  public let key: String
  private let verifies: @Sendable (VerifiedNostrEvent) -> Bool

  public init(
    key: String,
    verify: @escaping @Sendable (VerifiedNostrEvent) -> Bool = { $0.hasValidIDAndSignature() }
  ) {
    self.key = key.lowercased()
    self.verifies = verify
  }

  func signs(_ event: VerifiedNostrEvent) -> Bool { event.pubkey.lowercased() == key }
  func verify(_ event: VerifiedNostrEvent) -> Bool { verifies(event) }
}

public struct PushWakeGroups: Equatable, Sendable {
  /// Most of the viewer's group join and leave notices one wake reads.
  public static let maxNotices = 500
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
  /// it is in, with the time it joined since it last left. A join notice for
  /// someone already in the group (a re-add) doesn't move that time. Only
  /// notices `authority` signed count; the deciding ones are verified.
  public init(notices events: [VerifiedNostrEvent], authority: PushWakeGroupAuthority) {
    let notices = events.filter { event in
      (event.kind == 44100 || event.kind == 44101) && Self.tag("h", in: event) != nil
        && authority.signs(event)
    }.sorted {
      // Oldest first; at the same second a leave before a join, as on Android.
      $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.kind > $1.kind
    }
    var joinedBy: [String: VerifiedNostrEvent] = [:]
    for notice in notices {
      guard let id = Self.tag("h", in: notice) else { continue }
      if notice.kind == 44101 {
        // A leave changes membership, so it is verified too.
        if joinedBy[id] != nil, authority.verify(notice) { joinedBy.removeValue(forKey: id) }
      } else if joinedBy[id] == nil {
        joinedBy[id] = notice
      }
    }
    var joined: [String: Int] = [:]
    for (id, notice) in joinedBy where authority.verify(notice) { joined[id] = notice.createdAt }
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

  /// These groups with `mentionable` set from the metadata in `events`.
  public func withMetadata(
    _ events: [VerifiedNostrEvent], authority: PushWakeGroupAuthority
  ) -> PushWakeGroups {
    PushWakeGroups(
      joined: joined,
      mentionable: Self.mentionableGroups(events, authority: authority)
        .intersection(joined.keys))
  }

  /// The groups in `events` (kind 39000) that are mentionable now, from each
  /// group's newest metadata.
  public static func mentionableGroups(
    _ events: [VerifiedNostrEvent], authority: PushWakeGroupAuthority
  ) -> Set<String> {
    Set(metadata(events, authority: authority).filter { $0.value }.keys)
  }

  /// Each group in `events` (kind 39000) whose newest metadata the relay
  /// signed, and whether it is mentionable now.
  private static func metadata(
    _ events: [VerifiedNostrEvent], authority: PushWakeGroupAuthority
  ) -> [String: Bool] {
    newestByID(events.filter { $0.kind == 39000 && authority.signs($0) })
      .filter { authority.verify($0.value) }
      .mapValues { isMentionable($0) }
  }

  private static func newestByID(_ events: [VerifiedNostrEvent]) -> [String: VerifiedNostrEvent] {
    var newest: [String: VerifiedNostrEvent] = [:]
    for event in events {
      guard let id = tag("d", in: event) else { continue }
      if let seen = newest[id], seen.createdAt >= event.createdAt { continue }
      newest[id] = event
    }
    return newest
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

  /// The read of the metadata and members of `ids` (at most `maxGroups`):
  /// which of them count, and who is in them.
  public static func reachFilters(_ ids: Set<String>) -> [[String: Any]] {
    let list = Array(ids.sorted().prefix(maxGroups))
    return [39000, 39002].map { ["kinds": [$0], "#d": list, "#t": ["group"], "limit": list.count] }
  }

  /// Who the groups a message names reach, the answer to `reachFilters`:
  /// which are mentionable now, and the members of those whose roster was read.
  public struct Reach: Equatable, Sendable {
    /// Groups whose metadata was read.
    public let described: Set<String>
    public let mentionable: Set<String>
    public let members: [String: Set<String>]

    public init(
      described: Set<String>? = nil, mentionable: Set<String>, members: [String: Set<String>]
    ) {
      self.described = described ?? mentionable
      self.mentionable = mentionable
      self.members = members
    }
  }

  public static func reach(
    _ events: [VerifiedNostrEvent], authority: PushWakeGroupAuthority
  ) -> Reach {
    let described = metadata(events, authority: authority)
    let mentionable = Set(described.filter { $0.value }.keys)
    let rosters = newestByID(
      events.filter { event in
        event.kind == 39002 && authority.signs(event)
          && tag("d", in: event).map(mentionable.contains) == true
      })
    return Reach(
      described: Set(described.keys),
      mentionable: mentionable,
      members: rosters.filter { authority.verify($0.value) }.mapValues { roster in
        Set(roster.tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() })
      })
  }

  /// What a group-only match comes to once its groups' reach is read.
  public enum Verdict: Equatable, Sendable {
    /// It shows.
    case notify
    /// It is known not to notify: past the lease's limit, say.
    case quiet
    /// What would decide it couldn't be read.
    case unknown
  }

  /// What the mention lease `policy`'s group-only match of `event` comes to,
  /// given `reach`, the named groups' newest metadata and rosters. A port of
  /// `pushWakeGroupVerdict`: change the two together.
  ///
  /// It notifies `mine` only through a named group it is in by `groups` from
  /// before the message, that is still mentionable, and whose newest roster
  /// still lists it. As the relay counts against `p_tags_max` (block/buzz
  /// `push_runtime.rs`, `Recipients`): the event's `p` tags without a workflow
  /// owner attribution, plus each member of a mentionable group it names who is
  /// neither its author nor already tagged; a group that isn't mentionable now
  /// reaches nobody. People known to be reached past the limit, or no named
  /// group that could notify `mine`, make it `quiet`; otherwise a named group
  /// whose reach wasn't read makes it `unknown`.
  public func verdict(
    _ event: VerifiedNostrEvent, policy: PushResolutionPolicy, reach: Reach, mine: String
  ) -> Verdict {
    let named = Set(event.tags.filter { $0.count >= 2 && $0[0] == "g" }.map { $0[1] })
    let author = event.pubkey.lowercased()
    let tagged = event.mentionedReaders
    // Group members the `p` tags don't already name; never the author, whom
    // writing to a group doesn't mention.
    var members = Set<String>()
    var unread = false
    // Whether a group notifies `mine`, or might once its reach is read.
    var lists = false
    var mightList = false
    for id in named {
      let member = joined[id].map { event.createdAt >= $0 } ?? false
      if !reach.described.contains(id) {
        unread = true
        mightList = mightList || member
      } else if reach.mentionable.contains(id) {
        if let roster = reach.members[id] {
          lists = lists || (member && roster.contains(mine))
          members.formUnion(roster.filter { $0 != author && !tagged.contains($0) })
        } else {
          unread = true
          mightList = mightList || member
        }
      }
    }
    if let maximum = policy.suppress?.pTagsMax, event.tagCount(named: "p") + members.count > maximum {
      return .quiet
    }
    if !lists { return mightList ? .unknown : .quiet }
    return unread ? .unknown : .notify
  }
}
