import XCTest

@testable import BuzzPushKit

final class PushWakeGroupsTests: XCTestCase {
  private let mine = String(repeating: "a", count: 64)
  private let friend = String(repeating: "b", count: 64)
  private let relay = String(repeating: "c", count: 64)
  // Placeholder signatures: the resolver test covers real verification.
  private var authority: PushWakeGroupAuthority {
    PushWakeGroupAuthority(key: relay, verify: { _ in true })
  }

  private func event(
    kind: Int, createdAt: Int = 1_000, pubkey: String? = nil, tags: [[String]]
  ) -> VerifiedNostrEvent {
    VerifiedNostrEvent(
      id: String(repeating: "d", count: 64), pubkey: pubkey ?? relay,
      createdAt: createdAt, kind: kind, tags: tags, content: "",
      sig: String(repeating: "e", count: 128))
  }

  private func notice(_ id: String, joined: Bool = true, at createdAt: Int) -> VerifiedNostrEvent
  {
    event(
      kind: joined ? 44100 : 44101, createdAt: createdAt,
      tags: [["p", mine], ["h", id], ["t", "group"]])
  }

  private func metadata(_ id: String, mentionable: Bool = true, labelOnly: Bool = false)
    -> VerifiedNostrEvent
  {
    var tags: [[String]] = [["d", id], ["t", "group"]]
    if mentionable || labelOnly { tags.append(["t", "mentionable"]) }
    tags.append(["handle", id])
    if mentionable { tags.append(["mentionable"]) }
    return event(kind: 39000, tags: tags)
  }

  private func roster(_ id: String, _ people: [String]) -> VerifiedNostrEvent {
    event(kind: 39002, tags: [["d", id], ["t", "group"]] + people.map { ["p", $0] })
  }

  private let lease = PushResolutionPolicy(
    filter: PushLeaseFilter(kinds: [9], pTags: [String(repeating: "a", count: 64)]),
    suppress: PushLeaseSuppression(pTagsMax: 20))

  private func mention(_ ids: [String], at createdAt: Int = 2_000) -> VerifiedNostrEvent {
    event(
      kind: 9, createdAt: createdAt, pubkey: friend,
      tags: [["h", "room"]] + ids.map { ["g", $0] })
  }

  func testOnlyTheViewersMentionableGroupsCountFromWhenItJoined() {
    let joined = PushWakeGroups(
      notices: [
        notice("eng", at: 1_500), notice("design", at: 1_500), notice("legacy", at: 1_500),
        notice("left", at: 1_200), notice("left", joined: false, at: 1_300),
        // A re-add while in the group doesn't move the join time.
        notice("eng", at: 1_900),
      ],
      authority: authority)
    XCTAssertEqual(Set(joined.ids), ["eng", "design", "legacy"])

    let groups = joined.withMetadata(
      [
        metadata("eng"), metadata("design", mentionable: false),
        metadata("legacy", mentionable: false, labelOnly: true), metadata("ops"),
      ],
      authority: authority)
    XCTAssertEqual(groups.mentionable, ["eng"])
    XCTAssertEqual(groups.joined["eng"], 1_500)
    XCTAssertTrue(groups.matches(event: mention(["eng"]), policy: lease))
    XCTAssertFalse(groups.matches(event: mention(["eng"], at: 1_000), policy: lease))
    for id in ["design", "legacy", "ops", "left"] {
      XCTAssertFalse(groups.matches(event: mention([id]), policy: lease), id)
    }
  }

  func testStateNotSignedByTheRelayIsIgnored() {
    let joined = PushWakeGroups(
      notices: [notice("eng", at: 1_500)], authority: PushWakeGroupAuthority(key: friend, verify: { _ in true }))
    XCTAssertFalse(joined.hasCandidates)
  }

  func testReachCountsTheMembersOfMentionableNamedGroups() {
    let crowd = (0..<20).map { String(format: "%064x", $0 + 100) }
    let reach = PushWakeGroups.Reach(
      mentionable: ["eng", "others"], members: ["eng": [mine], "others": Set(crowd)])
    func verdict(_ ids: [String], _ reach: PushWakeGroups.Reach) -> PushWakeGroups.Verdict {
      PushWakeGroups.verdict(mention(ids), policy: lease, reach: reach)
    }
    XCTAssertEqual(verdict(["eng"], reach), .notify)
    // With the viewer, 21 people.
    XCTAssertEqual(verdict(["eng", "others"], reach), .quiet)
    // A group whose metadata says it isn't mentionable reaches nobody; one
    // whose metadata wasn't read is unknown.
    let described = PushWakeGroups.Reach(
      described: ["eng", "others", "retired"], mentionable: ["eng", "others"],
      members: ["eng": [mine], "others": Set(crowd)])
    XCTAssertEqual(verdict(["eng", "retired"], described), .notify)
    XCTAssertEqual(verdict(["eng", "missing"], described), .unknown)
    // Known people already past the limit make it quiet, even with a group
    // unread.
    let partial = PushWakeGroups.Reach(
      described: ["others", "eng"], mentionable: ["others", "eng"],
      members: ["others": Set(crowd + [mine])])
    XCTAssertEqual(verdict(["others", "eng"], partial), .quiet)
    // A roster that wasn't read is unknown.
    XCTAssertEqual(verdict(["eng"], PushWakeGroups.Reach(mentionable: ["eng"], members: [:])), .unknown)
  }

  func testGroupQueryReplacesTheViewerWithItsGroups() {
    let groups = PushWakeGroups(notices: [notice("eng", at: 1_500)], authority: authority)
    XCTAssertTrue(PushWakeGroups.isMentionLease(lease, mine: mine))
    let channelLease = PushResolutionPolicy(
      filter: PushLeaseFilter(kinds: [9], hTags: ["dm"]))
    XCTAssertFalse(PushWakeGroups.isMentionLease(channelLease, mine: mine))
    let query = groups.query(for: lease, limit: 50)
    XCTAssertNil(query["#p"])
    XCTAssertEqual(query["#g"] as? [String], ["eng"])
  }
}
