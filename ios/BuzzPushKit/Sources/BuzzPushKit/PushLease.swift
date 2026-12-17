import Foundation

public struct PushLeaseSnapshot: Codable, Equatable, Sendable {
  public let communities: [PushLeaseCommunity]

  public init(communities: [PushLeaseCommunity]) {
    self.communities = communities
  }
}

public struct PushLeaseCommunity: Codable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let relayUrl: String
  /// Relay NIP-11 `self` key used to verify NIP-29 channel metadata.
  public let relayMetadataPubkey: String?
  /// Whether the relay reads and pushes group mentions (NIP-11
  /// `buzz-mentionable-groups`). A wake looks for group mentions only then;
  /// nil, as in a snapshot that predates it, is no.
  public let relayMentionableGroups: Bool?
  /// When the app last turned push on for the community (Unix seconds), the
  /// floor group mention reads never reach back before. Nil from an app that
  /// predates it: the extension then uses its own first push.
  public let pushEnabledAt: Int?
  public let pubkey: String?
  /// Identity of this local sign-in, renewed after account removal.
  public var notificationSessionID: String?
  public let policies: [PushResolutionPolicy]

  public init(
    id: String,
    name: String,
    relayUrl: String,
    relayMetadataPubkey: String? = nil,
    relayMentionableGroups: Bool? = nil,
    pushEnabledAt: Int? = nil,
    pubkey: String?,
    policies: [PushResolutionPolicy],
    notificationSessionID: String? = nil
  ) {
    self.id = id
    self.name = name
    self.relayUrl = relayUrl
    self.relayMetadataPubkey = relayMetadataPubkey
    self.relayMentionableGroups = relayMentionableGroups
    self.pushEnabledAt = pushEnabledAt
    self.pubkey = pubkey
    self.policies = policies
    self.notificationSessionID = notificationSessionID
  }
}

public struct PushResolutionPolicy: Codable, Equatable, Sendable {
  public let filter: PushLeaseFilter
  public let ignore: [PushLeaseFilter]
  public let suppress: PushLeaseSuppression?

  public init(
    filter: PushLeaseFilter,
    ignore: [PushLeaseFilter] = [],
    suppress: PushLeaseSuppression? = nil
  ) {
    self.filter = filter
    self.ignore = ignore
    self.suppress = suppress
  }
}

public struct PushLeaseSuppression: Codable, Equatable, Sendable {
  public let pTagsMax: Int

  enum CodingKeys: String, CodingKey {
    case pTagsMax = "p_tags_max"
  }

  public init(pTagsMax: Int) {
    self.pTagsMax = pTagsMax
  }
}

public struct PushLeaseFilter: Codable, Equatable, Sendable {
  public let kinds: [Int]
  public let authors: [String]?
  public let pTags: [String]?
  public let hTags: [String]?
  public let eTags: [String]?

  enum CodingKeys: String, CodingKey {
    case kinds
    case authors
    case pTags = "#p"
    case hTags = "#h"
    case eTags = "#e"
  }

  public init(
    kinds: [Int],
    authors: [String]? = nil,
    pTags: [String]? = nil,
    hTags: [String]? = nil,
    eTags: [String]? = nil
  ) {
    self.kinds = kinds
    self.authors = authors
    self.pTags = pTags
    self.hTags = hTags
    self.eTags = eTags
  }

  public func queryFilter(since: Int?, limit: Int) -> [String: Any] {
    var filter: [String: Any] = ["kinds": kinds, "limit": limit]
    if let authors { filter["authors"] = authors }
    if let pTags { filter["#p"] = pTags }
    if let hTags { filter["#h"] = hTags }
    if let eTags { filter["#e"] = eTags }
    if let since { filter["since"] = since }
    return filter
  }

  public func matches(_ event: VerifiedNostrEvent) -> Bool {
    guard kinds.contains(event.kind) else { return false }
    if let authors, !authors.contains(event.pubkey.lowercased()) { return false }
    if let pTags, !event.hasAnyTag(named: "p", values: pTags) { return false }
    if let hTags, !event.hasAnyTag(named: "h", values: hTags) { return false }
    if let eTags, !event.hasAnyTag(named: "e", values: eTags) { return false }
    return true
  }
}

public enum PushLeaseMatcher {
  public static func matches(
    event: VerifiedNostrEvent,
    policy: PushResolutionPolicy
  ) -> Bool {
    guard policy.filter.matches(event) else { return false }
    if policy.ignore.contains(where: { $0.matches(event) }) { return false }
    if let maximum = policy.suppress?.pTagsMax,
      event.tagCount(named: "p") > maximum
    {
      return false
    }
    return true
  }
}

extension VerifiedNostrEvent {
  /// A relay-signed workflow message names its owner in
  /// `["p", owner, "", "owner"]` for attribution, not as a mention. Like the
  /// relay, `p` matching and counting skip that tag on workflow messages.
  private var isWorkflow: Bool {
    tags.contains { $0.count >= 2 && $0[0] == "buzz:workflow" && $0[1] == "true" }
  }

  private func countsAsTag(_ tag: [String], named name: String, workflow: Bool) -> Bool {
    guard tag.count >= 2 && tag[0] == name else { return false }
    return !(workflow && name == "p" && tag.count >= 4 && tag[3] == "owner")
  }

  public func tagCount(named name: String) -> Int {
    let workflow = isWorkflow
    return tags.reduce(into: 0) { count, tag in
      if countsAsTag(tag, named: name, workflow: workflow) { count += 1 }
    }
  }

  /// The people the `p` tags mention (lowercase), without a workflow
  /// message's owner attribution, as the relay reads them.
  public var mentionedReaders: Set<String> {
    let workflow = isWorkflow
    return Set(tags.filter { countsAsTag($0, named: "p", workflow: workflow) }.map { $0[1].lowercased() })
  }

  public func hasAnyTag(named name: String, values: [String]) -> Bool {
    let expected = Set(values.map { $0.lowercased() })
    let workflow = isWorkflow
    return tags.contains { tag in
      countsAsTag(tag, named: name, workflow: workflow) && expected.contains(tag[1].lowercased())
    }
  }
}
