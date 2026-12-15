import XCTest

@testable import BuzzPushKit

final class PushWakeGroupsTests: XCTestCase {
  private let mine = String(repeating: "a", count: 64)
  private let friend = String(repeating: "b", count: 64)
  private let relay = String(repeating: "c", count: 64)

  private func event(
    kind: Int, createdAt: Int = 1_000, pubkey: String? = nil, tags: [[String]]
  ) -> VerifiedNostrEvent {
    VerifiedNostrEvent(
      id: String(format: "%064x", tags.description.hashValue & 0xffff), pubkey: pubkey ?? relay,
      createdAt: createdAt, kind: kind, tags: tags, content: "",
      sig: String(repeating: "e", count: 128))
  }

  private func group(
    _ id: String, mentionable: Bool = true, labelOnly: Bool = false, member: Bool = true,
    others: [String] = [], joinedAt: Int? = nil
  ) -> [VerifiedNostrEvent] {
    var metadata: [[String]] = [["d", id], ["t", "group"]]
    if mentionable || labelOnly { metadata.append(["t", "mentionable"]) }
    metadata.append(["handle", id])
    if mentionable { metadata.append(["mentionable"]) }
    var roster: [[String]] = [["d", id], ["t", "group"]]
    if member { roster.append(["p", mine]) }
    roster += others.map { ["p", $0] }
    var events = [event(kind: 39000, tags: metadata), event(kind: 39002, tags: roster)]
    if let joinedAt {
      events.append(
        event(kind: 44100, createdAt: joinedAt, tags: [["p", mine], ["h", id], ["t", "group"]]))
    }
    return events
  }

  private let lease = PushResolutionPolicy(
    filter: PushLeaseFilter(kinds: [9], pTags: [String(repeating: "a", count: 64)]),
    suppress: PushLeaseSuppression(pTagsMax: 20))

  private func mention(_ id: String, at createdAt: Int = 2_000) -> VerifiedNostrEvent {
    event(kind: 9, createdAt: createdAt, pubkey: friend, tags: [["h", "room"], ["g", id]])
  }

  func testOnlyTheViewersMentionableGroupsCount() {
    let crowd = (0..<20).map { String(format: "%064x", $0 + 100) }
    let groups = PushWakeGroups(
      events: group("eng", joinedAt: 1_500)
        + group("design", mentionable: false)
        + group("legacy", mentionable: false, labelOnly: true)
        + group("ops", member: false)
        + group("crowd", others: crowd),
      mine: mine)

    XCTAssertEqual(groups.ids, ["eng", "crowd"])
    XCTAssertTrue(groups.matches(event: mention("eng"), policy: lease))
    // Before the viewer joined, a group it isn't in or that isn't mentionable,
    // and a group whose members pass the lease's limit.
    XCTAssertFalse(groups.matches(event: mention("eng", at: 1_000), policy: lease))
    XCTAssertFalse(groups.matches(event: mention("design"), policy: lease))
    XCTAssertFalse(groups.matches(event: mention("legacy"), policy: lease))
    XCTAssertFalse(groups.matches(event: mention("ops"), policy: lease))
    XCTAssertFalse(groups.matches(event: mention("crowd"), policy: lease))
  }

  func testGroupQueryReplacesTheViewerWithItsGroups() {
    let groups = PushWakeGroups(events: group("eng"), mine: mine)
    XCTAssertTrue(PushWakeGroups.isMentionLease(lease, mine: mine))
    let query = groups.query(for: lease, limit: 10)
    XCTAssertNil(query["#p"])
    XCTAssertEqual(query["#g"] as? [String], ["eng"])
    XCTAssertEqual(query["kinds"] as? [Int], [9])
  }

  func testWithoutMentionableGroupsNothingChanges() {
    let groups = PushWakeGroups(events: group("design", mentionable: false), mine: mine)
    XCTAssertTrue(groups.isEmpty)
    XCTAssertFalse(groups.matches(event: mention("design"), policy: lease))
  }
}
