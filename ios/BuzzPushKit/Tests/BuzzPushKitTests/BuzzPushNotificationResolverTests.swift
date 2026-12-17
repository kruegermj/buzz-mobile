import CryptoKit
import Foundation
import XCTest

@testable import BuzzPushKit

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class BuzzPushNotificationResolverTests: XCTestCase {
  static let privateKey = String(repeating: "0", count: 63) + "1"
  static let ownPubkey =
    "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
  static let now = Int(Date().timeIntervalSince1970)
  static let profilePrivateKey = String(repeating: "0", count: 63) + "2"
  static let relayPrivateKey = String(repeating: "0", count: 63) + "3"
  static let gatewayBody = "Reconnect to your relay now"
  static let channelID = "123e4567-e89b-42d3-a456-426614174000"
  static let unnamedSenderHex =
    "aa4fc8665f5696e33db7e1a572e3b0f5b3d615837b0f362dcb1c8068b098c7b4"
  static let unnamedSenderNpub =
    "npub14f8usejl26twx0dhuxjh9cas7keav9vr0v8nvtwtrjqx3vycc76qqh9nsy"

  override func setUp() {
    super.setUp()
    URLProtocolStub.reset()
  }

  override func tearDown() {
    URLProtocolStub.reset()
    super.tearDown()
  }

  func testResolveReturnsNilWhenCommunitiesDataIsMissing() {
    let result = resolve(makeResolver(communitiesData: nil))

    XCTAssertNil(result)
    XCTAssertTrue(URLProtocolStub.requests.isEmpty)
  }

  func testResolveReturnsNilWhenCommunitiesDataIsUndecodable() {
    let result = resolve(makeResolver(communitiesData: Data("not json".utf8)))

    XCTAssertNil(result)
    XCTAssertTrue(URLProtocolStub.requests.isEmpty)
  }

  func testResolveReturnsNilOnKeychainMiss() throws {
    let result = resolve(
      makeResolver(
        communitiesData: try snapshotData([community()]),
        privateKeys: [:]
      ))

    XCTAssertNil(result)
    XCTAssertTrue(URLProtocolStub.requests.isEmpty)
  }

  func testInitialAccountFanoutReadsSnapshotOnce() throws {
    let communities = (0..<64).map { community(id: "community-\($0)") }
    let snapshot = try snapshotData(communities)
    let lock = NSLock()
    var reads = 0
    let started = expectation(description: "All community requests started")
    started.expectedFulfillmentCount = communities.count
    let finished = expectation(description: "Cancelled requests complete resolution")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    let session = URLSession(configuration: configuration)
    URLProtocolStub.handler = { request in
      started.fulfill()
      return Self.response(request, status: 200, data: Data("[]".utf8))
    }
    URLProtocolStub.finishLoading = { _ in false }
    let resolver = BuzzPushNotificationResolver(session: session,
      loadCommunitiesData: {
        lock.lock()
        reads += 1
        lock.unlock()
        return snapshot
      }, loadPrivateKey: { _ in Self.privateKey })
    resolver.resolve { result in
      XCTAssertNil(result)
      finished.fulfill()
    }
    wait(for: [started], timeout: 3)
    lock.lock()
    let initialReads = reads
    lock.unlock()
    XCTAssertEqual(initialReads, 1)
    session.invalidateAndCancel()
    wait(for: [finished], timeout: 3)
  }

  func testSnapshotAccountMustMatchKeychainBeforeAnyRequest() throws {
    let configured = community(pubkey: try Self.pubkey(for: Self.profilePrivateKey))
    URLProtocolStub.handler = { request in
      XCTFail("Mismatched account key must not issue a request")
      return Self.response(request, status: 200, data: Data("[]".utf8))
    }
    XCTAssertNil(resolve(makeResolver(communitiesData: try snapshotData([configured]))))
    XCTAssertTrue(URLProtocolStub.requests.isEmpty)
  }

  func testKeyReplacementWhileRequestIsInFlightRejectsItsResult() throws {
    let data = try snapshotData([community()])
    let lock = NSLock()
    var key = Self.privateKey
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    let message = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 9, tags: [["h", Self.channelID]], content: "Old account result")
    URLProtocolStub.handler = { request in
      lock.lock()
      key = Self.profilePrivateKey
      lock.unlock()
      return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
    }
    let resolver = BuzzPushNotificationResolver(
      session: URLSession(configuration: configuration), loadCommunitiesData: { data },
      loadPrivateKey: { _ in
        lock.lock()
        defer { lock.unlock() }
        return key
      })
    XCTAssertNil(resolve(resolver))
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testGroupOnlyMentionResolvesThroughTheMentionLease() throws {
    try assertGroupOnlyMention(.readable)
  }

  /// A group read that fails, including one past the size limit, one the
  /// relay refuses (it accepts only the ordinary query) and a busy roster read,
  /// leaves the direct mention the ordinary read found exactly as it was and
  /// withholds the group-only one.
  func testGroupOnlyMentionWithAFailedGroupReadIsWithheld() throws {
    for failure in [
      GroupRead.unreadableRoster, .oversizedRoster, .oversizedGroupMessages, .refused, .busyRoster,
    ] {
      URLProtocolStub.reset()
      try assertGroupOnlyMention(failure)
    }
  }

  private enum GroupRead {
    case readable, unreadableRoster, oversizedRoster, oversizedGroupMessages, refused, busyRoster
  }

  private func assertGroupOnlyMention(_ groupRead: GroupRead) throws {
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let groupID = "223e4567-e89b-42d3-a456-426614174001"
    func relayEvent(_ kind: Int, _ tags: [[String]]) throws -> VerifiedNostrEvent {
      try Self.signedEvent(
        privateKey: Self.relayPrivateKey, createdAt: Self.now - 600, kind: kind, tags: tags)
    }
    let joined = try relayEvent(
      44100, [["p", Self.ownPubkey], ["h", groupID], ["t", "group"]])
    let metadata = try relayEvent(
      39000,
      [["d", groupID], ["t", "group"], ["t", "mentionable"], ["handle", "eng"], ["mentionable"]])
    let roster = try relayEvent(39002, [["d", groupID], ["t", "group"], ["p", Self.ownPubkey]])
    let mention = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now, kind: 9,
      tags: [["h", Self.channelID], ["g", groupID]], content: "@eng ship it")
    let direct = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now - 60, kind: 9,
      tags: [["h", Self.channelID], ["p", Self.ownPubkey]], content: "direct ping")
    // Group state signed by someone else counts for nothing.
    let forged = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now - 600, kind: 44100,
      tags: [["p", Self.ownPubkey], ["h", "323e4567-e89b-42d3-a456-426614174002"], ["t", "group"]])
    let lock = NSLock()
    var bodies: [String] = []
    URLProtocolStub.handler = { request in
      let body = String(decoding: Self.body(of: request), as: UTF8.self)
      lock.lock()
      bodies.append(body)
      lock.unlock()
      let events: [VerifiedNostrEvent]
      var oversized = false
      if Self.asksAboutGroups(body) {
        if groupRead == .refused { return Self.response(request, status: 400, data: Data()) }
        if body.contains("39002") {
          if groupRead == .busyRoster { return Self.response(request, status: 503, data: Data()) }
          // The reach read asks for the named groups' metadata and rosters.
          events = groupRead == .unreadableRoster ? [metadata] : [metadata, roster]
          oversized = groupRead == .oversizedRoster
        } else if body.contains("#g") {
          events = [metadata, mention]
          oversized = groupRead == .oversizedGroupMessages
        } else {
          events = [joined, forged]
        }
      } else if body.contains("#p") {
        // The ordinary read.
        events = [direct]
      } else {
        events = []
      }
      // Valid JSON, but past the limit, so it would decode if read in full.
      var data =
        oversized
        ? Data(repeating: 0x20, count: BuzzPushNotificationResolver.maximumQueryResponseBytes)
        : Data()
      data.append(try JSONEncoder().encode(events))
      return Self.response(request, status: 200, data: data)
    }
    let community = PushLeaseCommunity(
      id: "community-id", name: "Community", relayUrl: "https://relay.example",
      relayMetadataPubkey: relayPubkey, relayMentionableGroups: true, pubkey: Self.ownPubkey,
      policies: [
        PushResolutionPolicy(
          filter: PushLeaseFilter(kinds: [9, 40002, 45001, 45003], pTags: [Self.ownPubkey]),
          suppress: PushLeaseSuppression(pTagsMax: 20))
      ],
      notificationSessionID: "test-session")
    let snapshot = try snapshotData([community])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community))
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    // A fresh cache instance per push models a fresh extension process.
    func push() -> String? {
      resolve(makeResolver(communitiesData: snapshot,
        cacheOverride: BuzzNotificationCache(directory: root, now: { now }, isCurrent: { $0 == scope }),
        now: now))?.body
    }
    func groupReads() -> [String] {
      lock.lock()
      defer { lock.unlock() }
      return bodies.filter(Self.asksAboutGroups)
    }

    // What the ordinary read found shows first, and no group state is read
    // for it, whatever the group reads would do.
    XCTAssertEqual(push(), "direct ping", "\(groupRead)")
    XCTAssertEqual(groupReads(), [], "\(groupRead)")

    // The next push finds nothing new there, so it looks for group mentions.
    let second = push()
    guard groupRead == .readable else {
      // A group-only mention whose reach can't be counted doesn't show.
      XCTAssertNil(second, "\(groupRead)")
      return
    }
    XCTAssertEqual(second, "@eng ship it")
    XCTAssertTrue(groupReads().contains { $0.contains("#g") && $0.contains(groupID) })
    XCTAssertFalse(groupReads().contains { $0.contains("323e4567") && $0.contains("#g") })

    // A later push finds it shown, and reads no rosters for it.
    let rosterReads = groupReads().filter { $0.contains("39002") }.count
    XCTAssertNil(push())
    XCTAssertEqual(groupReads().filter { $0.contains("39002") }.count, rosterReads)
  }

  /// Whether a request body asks about groups rather than messages to the user.
  static func asksAboutGroups(_ body: String) -> Bool {
    body.contains("44100") || body.contains("#g") || body.contains("\"#t\"")
  }

  /// A cancel (the notification delivered or expired) or a sign-out while the
  /// wake reads ends it, unlike a failed read: no later request is signed with
  /// the old key and nothing is claimed, so a later push still shows the
  /// message.
  func testInvalidationStopsLaterReadsAndClaims() throws {
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let groupID = "223e4567-e89b-42d3-a456-426614174001"
    func relayEvent(_ kind: Int, _ tags: [[String]]) throws -> VerifiedNostrEvent {
      try Self.signedEvent(
        privateKey: Self.relayPrivateKey, createdAt: Self.now - 600, kind: kind, tags: tags)
    }
    let groupState = [
      try relayEvent(44100, [["p", Self.ownPubkey], ["h", groupID], ["t", "group"]]),
      try relayEvent(
        39000,
        [["d", groupID], ["t", "group"], ["t", "mentionable"], ["handle", "eng"], ["mentionable"]]),
      try relayEvent(39002, [["d", groupID], ["t", "group"], ["p", Self.ownPubkey]]),
    ]
    let mention = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now, kind: 9,
      tags: [["h", Self.channelID], ["g", groupID]], content: "@eng ship it")
    let direct = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now - 60, kind: 9,
      tags: [["h", Self.channelID], ["p", Self.ownPubkey]], content: "direct ping")
    let community = PushLeaseCommunity(
      id: "community-id", name: "Community", relayUrl: "https://relay.example",
      relayMetadataPubkey: relayPubkey, relayMentionableGroups: true, pubkey: Self.ownPubkey,
      policies: [
        PushResolutionPolicy(
          filter: PushLeaseFilter(kinds: [9], pTags: [Self.ownPubkey]),
          suppress: PushLeaseSuppression(pTagsMax: 20))
      ],
      notificationSessionID: "test-session")
    let snapshot = try snapshotData([community])
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community))
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))

    enum Invalidation { case cancel, signOut }
    for (invalidation, during) in [
      (Invalidation.cancel, "ordinary"), (.cancel, "#g"), (.signOut, "#g"),
    ] {
      URLProtocolStub.reset()
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      addTeardownBlock { try? FileManager.default.removeItem(at: root) }
      let lock = NSLock()
      var key = Self.privateKey
      var bodies: [String] = []
      var resolver: BuzzPushNotificationResolver?
      var armed = true
      let shown = during == "ordinary" ? [direct] : [direct, mention]
      URLProtocolStub.handler = { request in
        let body = String(decoding: Self.body(of: request), as: UTF8.self)
        lock.lock()
        bodies.append(body)
        let trigger = armed && (during == "ordinary" ? body.contains("#p") : body.contains("#g"))
        if trigger {
          armed = false
          if invalidation == .signOut { key = Self.profilePrivateKey }
        }
        let current = resolver
        lock.unlock()
        if trigger, invalidation == .cancel { current?.cancel() }
        let events: [VerifiedNostrEvent] =
          body.contains("44100") ? [groupState[0]]
          : body.contains("#g") ? [groupState[1], mention]
          : body.contains("39002") ? groupState
          : body.contains("#p") ? (during == "ordinary" ? [direct] : []) : []
        return Self.response(request, status: 200, data: try JSONEncoder().encode(events))
      }
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [URLProtocolStub.self]
      func push() -> String? {
        let made = BuzzPushNotificationResolver(
          session: URLSession(configuration: configuration), loadCommunitiesData: { snapshot },
          loadPrivateKey: { _ in
            lock.lock()
            defer { lock.unlock() }
            return key
          },
          notificationCache: BuzzNotificationCache(
            directory: root, now: { now }, isCurrent: { $0 == scope }),
          now: { now })
        lock.lock()
        resolver = made
        lock.unlock()
        return resolve(made)?.body
      }

      XCTAssertNil(push(), "\(invalidation) during \(during)")
      lock.lock()
      XCTAssertFalse(
        bodies.contains { $0.contains("39002") }, "\(invalidation) during \(during)")
      key = Self.privateKey
      lock.unlock()
      // Nothing was claimed, so the next push shows it.
      XCTAssertEqual(push(), shown.last?.content, "\(invalidation) during \(during)")
    }
  }

  /// Group mentions keep their own start, from one set of shown entries:
  /// - one waiting behind an ordinary message shown first, older than that
  ///   message's reorder window, still shows on the next push, once;
  /// - one older than a wake can be, or than the scope's first push, never does;
  /// - a direct mention that also names the group shows once, however far
  ///   ordinary messages move on, since its entry lasts as long as a group read
  ///   can reach it.
  func testGroupMentionsKeepTheirOwnStartFromOneShownRecord() throws {
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let groupID = "223e4567-e89b-42d3-a456-426614174001"
    func relayEvent(_ kind: Int, _ tags: [[String]]) throws -> VerifiedNostrEvent {
      try Self.signedEvent(
        privateKey: Self.relayPrivateKey, createdAt: Self.now - 3 * 3600, kind: kind, tags: tags)
    }
    let groupState = [
      try relayEvent(44100, [["p", Self.ownPubkey], ["h", groupID], ["t", "group"]]),
      try relayEvent(
        39000,
        [["d", groupID], ["t", "group"], ["t", "mentionable"], ["handle", "eng"], ["mentionable"]]),
      try relayEvent(39002, [["d", groupID], ["t", "group"], ["p", Self.ownPubkey]]),
    ]
    func message(_ content: String, secondsAgo: Int, tags: [[String]]) throws -> VerifiedNostrEvent {
      try Self.signedEvent(
        privateKey: Self.profilePrivateKey, createdAt: Self.now - secondsAgo, kind: 9,
        tags: [["h", Self.channelID]] + tags, content: content)
    }
    let lock = NSLock()
    var groupMentions: [VerifiedNostrEvent] = []
    var directs: [VerifiedNostrEvent] = []
    URLProtocolStub.handler = { request in
      let body = String(decoding: Self.body(of: request), as: UTF8.self)
      lock.lock()
      defer { lock.unlock() }
      let events: [VerifiedNostrEvent] =
        body.contains("44100") ? [groupState[0]]
        : body.contains("#g") ? [groupState[1]] + groupMentions
        : body.contains("39002") ? groupState
        : body.contains("#p") ? directs : []
      return Self.response(request, status: 200, data: try JSONEncoder().encode(events))
    }
    func community(enabledAt: Int? = nil) -> PushLeaseCommunity {
      PushLeaseCommunity(
        id: "community-id", name: "Community", relayUrl: "https://relay.example",
        relayMetadataPubkey: relayPubkey, relayMentionableGroups: true,
        pushEnabledAt: enabledAt, pubkey: Self.ownPubkey,
        policies: [
          PushResolutionPolicy(
            filter: PushLeaseFilter(kinds: [9], pTags: [Self.ownPubkey]),
            suppress: PushLeaseSuppression(pTagsMax: 20))
        ],
        notificationSessionID: "test-session")
    }
    var snapshot = try snapshotData([community()])
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    func scenario(
      _ name: String, mentions: [VerifiedNostrEvent], direct: [VerifiedNostrEvent] = []
    ) {
      lock.lock()
      groupMentions = mentions
      directs = direct
      lock.unlock()
      _ = name
    }
    func pusher() -> (Int) -> String? {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      addTeardownBlock { try? FileManager.default.removeItem(at: root) }
      return { secondsFromNow in
        let now = Date(timeIntervalSince1970: TimeInterval(Self.now + secondsFromNow))
        return self.resolve(self.makeResolver(communitiesData: snapshot,
          cacheOverride: BuzzNotificationCache(
            directory: root, now: { now }, isCurrent: { $0 == scope }),
          now: now))?.body
      }
    }
    let ancient = try message("@eng ancient", secondsAgo: 2 * 3600, tags: [["g", groupID]])
    let waiting = try message("@eng waiting", secondsAgo: 20 * 60, tags: [["g", groupID]])
    let direct = try message("direct ping", secondsAgo: 60, tags: [["p", Self.ownPubkey]])

    // Waiting behind a DM: the phone has been in use, and was then unreachable.
    var push = pusher()
    scenario("in use", mentions: [ancient])
    XCTAssertNil(push(-40 * 60), "older than a wake can be")
    scenario("waiting", mentions: [waiting, ancient], direct: [direct])
    XCTAssertEqual(push(0), "direct ping")
    XCTAssertEqual(push(0), "@eng waiting")
    XCTAssertNil(push(0))

    // When push was turned on, as the app says, starts group reads: a waiting
    // mention after it shows even on the scope's first pushes, and one from
    // before it, as one sent while push was off, never does.
    snapshot = try snapshotData([community(enabledAt: Self.now - 30 * 60)])
    push = pusher()
    let beforeOn = try message("@eng before on", secondsAgo: 40 * 60, tags: [["g", groupID]])
    scenario("enabled", mentions: [waiting, beforeOn], direct: [direct])
    XCTAssertEqual(push(0), "direct ping")
    XCTAssertEqual(push(0), "@eng waiting", "after push was turned on")
    XCTAssertNil(push(0), "before push was turned on")

    // A time the app gave from a clock running fast counts for nothing, and so
    // does a floor the extension wrote then: its first push since corrects it.
    snapshot = try snapshotData([community(enabledAt: Self.now + 2 * 3600)])
    push = pusher()
    let recent = try message("@eng recent", secondsAgo: 10 * 60, tags: [["g", groupID]])
    scenario("fast clock", mentions: [])
    XCTAssertNil(push(2 * 3600))
    scenario("corrected", mentions: [recent])
    XCTAssertEqual(push(0), "@eng recent")

    // From an app that doesn't say, the scope's first push starts group reads:
    // a mention from before it never shows.
    snapshot = try snapshotData([community()])
    push = pusher()
    let whileOff = try message("@eng while off", secondsAgo: 40 * 60, tags: [["g", groupID]])
    scenario("turned on", mentions: [whileOff], direct: [direct])
    XCTAssertEqual(push(0), "direct ping")
    XCTAssertNil(push(0), "sent before the first push")

    // A direct mention that also names the group, shown 20 minutes before a DM
    // moves ordinary messages on, isn't shown again through the group.
    push = pusher()
    let both = try message(
      "@me @eng look", secondsAgo: 21 * 60, tags: [["p", Self.ownPubkey], ["g", groupID]])
    scenario("both, early", mentions: [both], direct: [both])
    XCTAssertEqual(push(-20 * 60), "@me @eng look")
    scenario("then a DM", mentions: [both], direct: [direct, both])
    XCTAssertEqual(push(0), "direct ping")
    XCTAssertNil(push(60), "shown already")
  }

  /// A wake cancelled during the claim, at any of the cache's scope checks up
  /// to the one just before its write, records nothing, so a later push still
  /// shows the message. The claim checks the scope as it reads what was shown
  /// (before and after) and as it writes (before and after the update, just
  /// before the file is written).
  func testCancelDuringTheClaimRecordsNothing() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey, createdAt: Self.now - 60, kind: 9,
      tags: [["h", Self.channelID]], content: "hello")
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
    }
    let snapshot = try snapshotData([community()])
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    for check in 1...4 {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      addTeardownBlock { try? FileManager.default.removeItem(at: root) }
      let lock = NSLock()
      var target: BuzzPushNotificationResolver?
      var checks = 0
      var fired = false
      // The cache asks whether the scope is current as the claim reads and
      // writes it: the wake is cancelled at the `check`th, as an expiry can.
      let cache = BuzzNotificationCache(
        directory: root, now: { now },
        isCurrent: { candidate in
          lock.lock()
          var resolver: BuzzPushNotificationResolver?
          if let current = target {
            checks += 1
            if checks == check {
              resolver = current
              target = nil
              fired = true
            }
          }
          lock.unlock()
          resolver?.cancel()
          return candidate == scope
        })
      let first = makeResolver(communitiesData: snapshot, cacheOverride: cache, now: now)
      lock.lock()
      target = first
      lock.unlock()
      let result = resolve(first)
      lock.lock()
      let didFire = fired
      target = nil
      lock.unlock()
      XCTAssertTrue(didFire, "check \(check)")
      XCTAssertNil(result, "cancelled at check \(check)")
      XCTAssertEqual(
        resolve(makeResolver(communitiesData: snapshot, cacheOverride: cache, now: now))?.body,
        "hello", "cancelled at check \(check)")
    }
  }

  /// Without the relay's key, or on a relay that doesn't advertise group
  /// mentions, the wake sends exactly main's one request.
  func testWithoutGroupMentionsTheWakeReadsAsBefore() throws {
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    for (key, offered) in [(nil, true), (relayPubkey, nil), (relayPubkey, false)] as [(String?, Bool?)] {
      URLProtocolStub.reset()
      let lock = NSLock()
      var bodies: [Data] = []
      URLProtocolStub.handler = { request in
        lock.lock()
        bodies.append(Self.body(of: request))
        lock.unlock()
        return Self.response(request, status: 200, data: Data("[]".utf8))
      }
      let community = PushLeaseCommunity(
        id: "community-id", name: "Community", relayUrl: "https://relay.example",
        relayMetadataPubkey: key, relayMentionableGroups: offered, pubkey: Self.ownPubkey,
        policies: [
          PushResolutionPolicy(
            filter: PushLeaseFilter(kinds: [9], pTags: [Self.ownPubkey]),
            suppress: PushLeaseSuppression(pTagsMax: 20))
        ],
        notificationSessionID: "test-session")
      XCTAssertNil(resolve(makeResolver(communitiesData: try snapshotData([community]))))
      lock.lock()
      defer { lock.unlock() }
      let expected = try JSONSerialization.data(
        withJSONObject: community.policies.map { $0.filter.queryFilter(since: nil, limit: 10) })
      XCTAssertEqual(bodies.count, 1, "\(String(describing: key)) \(String(describing: offered))")
      XCTAssertEqual(
        try bodies.map { try JSONSerialization.jsonObject(with: $0) as? NSArray },
        [try JSONSerialization.jsonObject(with: expected) as? NSArray])
    }
  }

  func testResolveReturnsNilForNon2xxRelayResponse() throws {
    URLProtocolStub.handler = { request in
      Self.response(request, status: 503, data: Data())
    }
    let result = resolve(makeResolver(communitiesData: try snapshotData([community()])))

    XCTAssertNil(result)
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testResolveRetriesStaleConnectionOnceWithFreshProof() throws {
    let event = try JSONDecoder().decode(
      VerifiedNostrEvent.self,
      from: Data(Self.fixtureEvent.utf8)
    )
    for code in [URLError.Code.timedOut, .networkConnectionLost] {
      URLProtocolStub.reset()
      var failed = false
      URLProtocolStub.handler = { request in
        if !failed {
          failed = true
          throw URLError(code)
        }
        return Self.response(request, status: 200, data: try JSONEncoder().encode([event]))
      }

      var retrySessions = 0
      let result = try XCTUnwrap(
        resolve(
          makeResolver(
            communitiesData: try snapshotData([community()]),
            makeRetrySession: {
              retrySessions += 1
              let configuration = URLSessionConfiguration.ephemeral
              configuration.protocolClasses = [URLProtocolStub.self]
              configuration.httpAdditionalHeaders = ["X-Test-Session": "retry"]
              return URLSession(configuration: configuration)
            })), "\(code)")

      XCTAssertEqual(result.body, "Hello Buzz")
      XCTAssertEqual(retrySessions, 1)
      let queries = URLProtocolStub.requests.prefix(2)
      XCTAssertEqual(queries.map { $0.url?.path }, ["/query", "/query"])
      XCTAssertEqual(
        queries.map { $0.value(forHTTPHeaderField: "X-Test-Session") }, [nil, "retry"],
        "The retry must not reuse the session whose connection failed.")
      XCTAssertNotEqual(
        queries.first?.value(forHTTPHeaderField: "Authorization"),
        queries.last?.value(forHTTPHeaderField: "Authorization"),
        "The relay rejects a replayed NIP-98 proof.")
    }
  }

  func testResolveRetriesStaleConnectionOnlyOnce() throws {
    URLProtocolStub.handler = { _ in throw URLError(.timedOut) }

    XCTAssertNil(resolve(makeResolver(communitiesData: try snapshotData([community()]))))
    XCTAssertEqual(URLProtocolStub.requests.count, 2)
  }

  func testResolveDoesNotRetryAfterAccountKeyChanges() throws {
    let data = try snapshotData([community()])
    let lock = NSLock()
    var key = Self.privateKey
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    URLProtocolStub.handler = { _ in
      lock.lock()
      key = Self.profilePrivateKey
      lock.unlock()
      throw URLError(.timedOut)
    }
    let resolver = BuzzPushNotificationResolver(
      session: URLSession(configuration: configuration), loadCommunitiesData: { data },
      loadPrivateKey: { _ in
        lock.lock()
        defer { lock.unlock() }
        return key
      })

    XCTAssertNil(resolve(resolver))
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testCancelStopsAPendingRetry() throws {
    let resolver = makeResolver(communitiesData: try snapshotData([community()]))
    URLProtocolStub.handler = { _ in
      resolver.cancel()
      throw URLError(.timedOut)
    }

    XCTAssertNil(resolve(resolver))
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testResolveDoesNotRetryOtherTransportFailures() throws {
    URLProtocolStub.handler = { _ in throw URLError(.notConnectedToInternet) }

    XCTAssertNil(resolve(makeResolver(communitiesData: try snapshotData([community()]))))
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testResolveReturnsNilForUndecodableRelayResponse() throws {
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200, data: Data("not events".utf8))
    }
    let result = resolve(makeResolver(communitiesData: try snapshotData([community()])))

    XCTAssertNil(result)
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testDecodeResolutionFiltersOwnPubkeyEvent() {
    let result = BuzzPushNotificationResolver.decodeResolution(
      events: [event(pubkey: Self.ownPubkey, content: "This should be filtered")],
      community: community()
    )

    XCTAssertNil(result)
  }

  func testDecodeResolutionReturnsNilWhenSanitizedPreviewIsEmpty() {
    let event = event(content: "  \n\t  ")

    let result = BuzzPushNotificationResolver.decodeResolution(
      events: [event],
      community: community()
    )

    XCTAssertNil(result)
  }

  /// The shared cases every mobile platform's notification body must match.
  func testPreviewBodyMatchesSharedNotificationBodyCases() throws {
    struct Fixture: Decodable {
      struct Case: Decodable {
        let name: String
        let input: String
        let expected: String
      }
      let maxLength: Int
      let cases: [Case]
    }
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .appendingPathComponent("../../../../test-fixtures/notification-body.json")
      .standardizedFileURL
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))

    XCTAssertEqual(BuzzPushNotificationResolver.previewBodyLimit, fixture.maxLength)
    XCTAssertFalse(fixture.cases.isEmpty)
    for testCase in fixture.cases {
      XCTAssertEqual(
        BuzzPushNotificationResolver.previewBody(testCase.input), testCase.expected, testCase.name)
    }
  }

  func testPreviewBodyBoundsLongUnclosedMarkup() {
    // Unclosed bold markers make the bold regex scan to the end of the line
    // for each opener; without the input cut this takes minutes.
    let body = BuzzPushNotificationResolver.previewBody(
      String(repeating: " **a", count: 64 * 1024))
    XCTAssertLessThanOrEqual(body.utf16.count, BuzzPushNotificationResolver.previewBodyLimit)
    XCTAssertTrue(body.hasSuffix("…"))
  }

  func testPreviewBodyMarksCutInputEvenWhenShort() {
    let content = "Hi" + String(repeating: " ", count: 5000) + "there"
    XCTAssertEqual(BuzzPushNotificationResolver.previewBody(content), "Hi…")
  }

  func testDecodeResolutionUsesLowestIDWhenCreatedAtTies() {
    let result = BuzzPushNotificationResolver.decodeResolution(
      events: [
        event(id: "a", content: "lower ID", createdAt: Self.now),
        event(id: "b", content: "higher ID", createdAt: Self.now),
      ],
      community: community()
    )

    XCTAssertEqual(result?.1.id, "a")
    XCTAssertEqual(result?.0.body, "lower ID")
  }

  func testMissingSenderNameOmitsLabelWithoutExposingKey() {
    // Keep identity in the routing payload, but do not use it as a display name.
    let senders: [(pubkey: String, title: String)] = [
      (Self.unnamedSenderHex, ""),
      (Self.unnamedSenderNpub, ""),
      ("author-pubkey", ""),
      (String(repeating: "+a", count: 32), ""),
    ]
    for sender in senders {
      let result = BuzzPushNotificationResolver.decodeResolution(
        events: [event(pubkey: sender.pubkey, content: "Preview")],
        community: community()
      )

      XCTAssertEqual(result?.0.title, sender.title, "pubkey: \(sender.pubkey)")
      XCTAssertEqual(result?.0.body, "Preview", "pubkey: \(sender.pubkey)")
      XCTAssertNil(result?.0.subtitle, "pubkey: \(sender.pubkey)")
      XCTAssertEqual(result?.0.senderPubkey, sender.pubkey, "pubkey: \(sender.pubkey)")
      XCTAssertEqual(result?.0.threadIdentifier, "community-id", "pubkey: \(sender.pubkey)")
    }
  }

  func testReplyNavigationUsesDirectParentAndKeepsExactEvent() throws {
    let parent = String(repeating: "a", count: 64)
    let reply = event(id: "reply-id", content: "Reply preview", tags: [
      ["h", Self.channelID],
      ["e", "outer-root", "", "root"],
      ["e", parent, "", "reply"],
      ["e", "bad", "", "reply"],
      ["e", "", "", "reply"],
    ])
    let resolution = try XCTUnwrap(BuzzPushNotificationResolver.decodeResolution(
      events: [reply], community: community()
    )?.0)
    let target = try XCTUnwrap(resolution.navigationTarget)
    XCTAssertEqual(target.eventID, "reply-id")
    XCTAssertEqual(target.userInfoValue["thread_root_id"], parent)
  }

  func testNavigationKeepsTopLevelAndBroadcastMessagesInChannel() throws {
    for tags in [
      [["h", Self.channelID]],
      [["h", Self.channelID], ["e", "mention", "", "mention"]],
      [["h", Self.channelID], ["e", "root", "", "root"]],
      [["h", Self.channelID], ["e", "parent", "", "reply"], ["broadcast", "1"]],
    ] {
      let resolution = try XCTUnwrap(BuzzPushNotificationResolver.decodeResolution(
        events: [event(content: "Preview", tags: tags)], community: community()
      )?.0)
      XCTAssertNil(resolution.navigationTarget?.threadRootID)
    }
  }

  func testResolveSucceedsAndMutatesGatewayContent() throws {
    let event = try JSONDecoder().decode(
      VerifiedNostrEvent.self,
      from: Data(Self.fixtureEvent.utf8)
    )
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200, data: try JSONEncoder().encode([event]))
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([community()])
        )))

    XCTAssertNotEqual(result.title, Self.gatewayBody)
    XCTAssertNotEqual(result.body, Self.gatewayBody)
    XCTAssertEqual(result.title, "")
    XCTAssertEqual(result.body, "Hello Buzz")
    XCTAssertNil(result.subtitle)
    // Grouping keeps the key delivered notifications already use.
    XCTAssertEqual(
      result.threadIdentifier,
      "buzz.conversation."
        + VerifiedNostrEvent.hex(
          SHA256.hash(
            data: try JSONEncoder().encode(["conversation", "community-id", Self.channelID]))
        )
    )
    XCTAssertEqual(result.senderPubkey, event.pubkey)
    XCTAssertEqual(
      result.navigationTarget,
      BuzzPushNavigationTarget(
        eventID: event.id,
        communityID: "community-id",
        channelID: Self.channelID
      )
    )
  }

  /// Older messages that fill the size limit before the newest ones don't
  /// cost them: the read is asked again in small pages, and paged on while
  /// none of a page's messages can show, so each push still shows the newest
  /// message not yet shown, with its preview and reply target. Pages follow
  /// the relay's `(until, before_id)` cursor, so even one-event pages move on
  /// through messages in the same second.
  func testOversizedFirstReadStillShowsTheNewestUnshownMessage() throws {
    // Over the limit above three events, and then above one.
    for (overLimitAbove, sameSecond) in [(Self.smallPage, false), (1, false), (1, true)] {
      URLProtocolStub.reset()
      try assertOversizedFirstRead(overLimitAbove: overLimitAbove, sameSecond: sameSecond)
    }
  }

  private func assertOversizedFirstRead(overLimitAbove: Int, sameSecond: Bool) throws {
    let messages = try (0..<6).map { age in
      try Self.signedEvent(
        privateKey: Self.profilePrivateKey, createdAt: Self.now - (sameSecond ? 0 : age * 10),
        kind: 9, tags: [["h", Self.channelID]], content: "message \(age)")
    }.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
    let lock = NSLock()
    var limits: [Int] = []
    var paged = false
    URLProtocolStub.handler = { request in
      let filters =
        (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [[String: Any]] ?? []
      guard let filter = filters.first(where: { $0["#h"] != nil }) else {
        return Self.response(request, status: 200, data: Data("[]".utf8))
      }
      let limit = filter["limit"] as? Int ?? 0
      let until = filter["until"] as? Int
      let beforeID = filter["before_id"] as? String
      lock.lock()
      limits.append(limit)
      paged = paged || until != nil
      lock.unlock()
      var data = Data()
      if limit > overLimitAbove {
        // Valid JSON, but past the limit, as large older messages make it.
        data = Data(repeating: 0x20, count: BuzzPushNotificationResolver.maximumQueryResponseBytes)
      }
      // As the relay pages: newest first, equal times by ascending id, after
      // the cursor.
      let page = messages.filter { event in
        guard let until else { return true }
        return event.createdAt < until
          || (event.createdAt == until && beforeID.map { event.id > $0 } ?? true)
      }.prefix(limit)
      data.append(try JSONEncoder().encode(Array(page)))
      return Self.response(request, status: 200, data: data)
    }
    let snapshot = try snapshotData([community()])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    func push() -> BuzzPushResolution? {
      resolve(makeResolver(communitiesData: snapshot,
        cacheOverride: BuzzNotificationCache(directory: root, now: { now }, isCurrent: { $0 == scope }),
        now: now))
    }

    let shown = overLimitAbove == 1 ? 4 : 5
    for (index, message) in messages.prefix(shown).enumerated() {
      let result = try XCTUnwrap(push(), "push \(index), over the limit above \(overLimitAbove)")
      XCTAssertEqual(result.body, message.content)
      XCTAssertEqual(
        result.navigationTarget,
        BuzzPushNavigationTarget(
          eventID: message.id, communityID: "community-id", channelID: Self.channelID))
      XCTAssertNotNil(result.replyContext)
    }
    lock.lock()
    defer { lock.unlock() }
    // Each push's first read, then small pages only.
    XCTAssertEqual(limits.filter { $0 > Self.smallPage }, Array(repeating: 10, count: shown))
    XCTAssertTrue(paged)
  }

  static let smallPage = 3

  /// A push carries no event reference. Each push must show a message not shown before,
  /// including after the extension process restarts, instead of the newest match again.
  func testEachPushShowsANewMessageAndNeverRepeatsOne() throws {
    let snapshot = try snapshotData([community()])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    // A fresh cache instance per push models a fresh extension process.
    func push() -> String? {
      resolve(makeResolver(communitiesData: snapshot,
        cacheOverride: BuzzNotificationCache(directory: root, now: { now }, isCurrent: { $0 == scope }),
        now: now))?.body
    }
    var relayEvents: [VerifiedNostrEvent] = []
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200, data: try JSONEncoder().encode(relayEvents))
    }
    func message(_ content: String, secondsAgo: Int) throws -> VerifiedNostrEvent {
      try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: Self.now - secondsAgo,
        kind: 9, tags: [["h", Self.channelID]], content: content)
    }
    let window = BuzzNotificationCache.presentationReorderWindow

    let history = try message("Last week", secondsAgo: 7 * 24 * 3600)
    let first = try message("First", secondsAgo: 3600)
    relayEvents = [history, first]
    XCTAssertEqual(push(), "First", "with nothing shown yet, the newest message")
    XCTAssertNil(push(), "a push for a non-message event must not repeat it")

    // Two messages whose pushes resolve out of order: the later push wins the first
    // resolution, so the earlier push must still find its own message.
    let early = try message("Early", secondsAgo: 60)
    let late = try message("Late", secondsAgo: 59)
    relayEvents = [late, early, first, history]
    XCTAssertEqual(push(), "Late")
    XCTAssertEqual(push(), "Early")
    XCTAssertNil(push())

    // Older history is never surfaced by a later push.
    let stale = try message("Stale", secondsAgo: 59 + window + 1)
    relayEvents = [late, early, stale, first, history]
    XCTAssertNil(push(), "a message older than the reorder window is history")

    // A future-dated message is shown once and doesn't hide messages that follow it.
    let future = try message("Future", secondsAgo: -3600)
    relayEvents = [future, late]
    XCTAssertEqual(push(), "Future")
    let next = try message("Next", secondsAgo: 0)
    relayEvents = [future, next, late]
    XCTAssertEqual(push(), "Next")
    XCTAssertNil(push())
  }

  func testShownMessagesStayShownAcrossCommunitiesFailuresAndBursts() throws {
    let a = community(id: "community-a", relayUrl: "https://a.example")
    let b = community(id: "community-b", relayUrl: "https://b.example")
    let snapshot = try snapshotData([a, b])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scopes = [a, b].compactMap { BuzzNotificationCacheScope(community: $0) }
    var clock = Self.now
    func push() -> String? {
      let now = Date(timeIntervalSince1970: TimeInterval(clock))
      return resolve(makeResolver(communitiesData: snapshot,
        privateKeys: ["community-a": Self.privateKey, "community-b": Self.privateKey],
        cacheOverride: BuzzNotificationCache(
          directory: root, now: { now }, isCurrent: { scopes.contains($0) }),
        now: now))?.body
    }
    var relayEvents: [String: [VerifiedNostrEvent]] = [:]
    var failingHosts: Set<String> = []
    URLProtocolStub.handler = { request in
      let host = request.url?.host ?? ""
      return Self.response(request, status: failingHosts.contains(host) ? 500 : 200,
        data: try JSONEncoder().encode(relayEvents[host] ?? []))
    }
    func message(_ content: String, createdAt: Int) throws -> VerifiedNostrEvent {
      try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: createdAt,
        kind: 9, tags: [["h", Self.channelID]], content: content)
    }

    // B has shown nothing yet, but A's shown message still marks B's last week as
    // history, even when A's query fails.
    let mention = try message("A mention", createdAt: clock - 60)
    relayEvents["a.example"] = [mention]
    relayEvents["b.example"] = [try message("B last week", createdAt: clock - 7 * 24 * 3600)]
    XCTAssertEqual(push(), "A mention")
    XCTAssertNil(push(), "an old message in another community is not new")
    failingHosts = ["a.example"]
    XCTAssertNil(push(), "a failed query doesn't drop its community's history")
    failingHosts = []

    // A burst of newer messages doesn't evict one the relay still returns.
    var newest = mention
    for index in 0..<100 {
      clock += 1
      newest = try message("Burst \(index)", createdAt: clock)
      relayEvents["a.example"] = [newest, mention]
      XCTAssertEqual(push(), "Burst \(index)")
    }
    XCTAssertNil(push(), "a shown message is not shown again after a burst")

    // A store that can't be written still remembers what it already shows.
    let directory = root.appendingPathComponent(scopes[0].directoryName, isDirectory: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    addTeardownBlock {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    }
    XCTAssertNil(push(), "a read-only store does not repeat a shown message")
    relayEvents["a.example"] = [try message("Unrecorded", createdAt: clock), newest, mention]
    XCTAssertEqual(push(), "Unrecorded", "an unwritable store never hides a new message")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

    // A future-dated message stays remembered while the relay keeps returning it first,
    // even after later messages push its capped time out of the window.
    let future = try message("Future", createdAt: clock + 3600)
    relayEvents["a.example"] = [future]
    XCTAssertEqual(push(), "Future")
    for index in 0..<40 {
      clock += 30
      relayEvents["a.example"] = [future, try message("Later \(index)", createdAt: clock)]
      XCTAssertEqual(push(), "Later \(index)")
    }
    XCTAssertNil(push(), "a future-dated message is not shown again")
  }

  func testExtremeTimestampsDoNotCrashTheClaim() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    let cache = BuzzNotificationCache(
      directory: root, now: { Date(timeIntervalSince1970: TimeInterval(Self.now)) },
      isCurrent: { $0 == scope })
    func claim(_ event: VerifiedNostrEvent) throws -> Bool {
      try cache.claimFirstUnpresented([(event: event, scope: scope)], scopes: [scope]) == 0
    }
    func message(_ content: String, createdAt: Int) throws -> VerifiedNostrEvent {
      try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: createdAt,
        kind: 9, tags: [["h", Self.channelID]], content: content)
    }
    let ancient = try message("Ancient", createdAt: Int.min)
    XCTAssertTrue(try claim(ancient))
    XCTAssertFalse(try claim(ancient))
    XCTAssertTrue(try claim(try message("Current", createdAt: Self.now)))
    XCTAssertFalse(try claim(try message("Also ancient", createdAt: Int.min + 1)),
      "a message far older than one already shown is history")
    XCTAssertTrue(try claim(try message("Far future", createdAt: Int.max)))
  }

  func testFutureDatedEntriesDoNotEvictAClaimedMessage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community()))
    let cache = BuzzNotificationCache(
      directory: root, now: { Date(timeIntervalSince1970: TimeInterval(Self.now)) },
      isCurrent: { $0 == scope })
    func claim(_ event: VerifiedNostrEvent) throws -> Bool {
      try cache.claimFirstUnpresented([(event: event, scope: scope)], scopes: [scope]) == 0
    }
    for index in 0..<(BuzzNotificationCache.maximumPresentedMessages + 1) {
      let ahead = try Self.signedEvent(privateKey: Self.profilePrivateKey,
        createdAt: Self.now + 600 + index, kind: 9, tags: [["h", Self.channelID]],
        content: "Ahead \(index)")
      XCTAssertTrue(try claim(ahead))
    }
    let current = try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: Self.now,
      kind: 9, tags: [["h", Self.channelID]], content: "Current")
    XCTAssertTrue(try claim(current))
    XCTAssertFalse(try claim(current), "a claimed message survives retention")
  }

  func testFreshVerifiedCacheResolvesSenderAvatarAndChannelWithoutRefresh() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Hello from Alice"
    )
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let avatar = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let snapshot = BuzzPushPresentationCacheSnapshot(
      profiles: [
        BuzzPushCachedProfile(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          pubkey: message.pubkey,
          displayName: "Alice",
          pictureHash: "picture-hash",
          avatarPNG: avatar,
          eventID: "profile-event",
          eventCreatedAt: Self.now,
          cachedAt: Self.now
        )
      ],
      channels: [
        BuzzPushCachedChannel(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          channelID: Self.channelID,
          relayMetadataPubkey: relayPubkey,
          displayName: "General",
          channelType: "stream",
          memberCount: 2,
          memberDigests: Self.memberDigests([Self.ownPubkey, message.pubkey]),
          membershipEventID: "membership-event",
          membershipEventCreatedAt: Self.now,
          membershipCachedAt: Self.now,
          eventID: "channel-event",
          eventCreatedAt: Self.now,
          cachedAt: Self.now
        )
      ]
    )
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([community(relayMetadataPubkey: relayPubkey)]),
          presentationCacheData: try JSONEncoder().encode(snapshot),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Alice")
    XCTAssertEqual(result.senderAvatarPNG, avatar)
    XCTAssertEqual(result.conversationDisplayName, "#General")
    XCTAssertEqual(result.conversationRecipientCount, 1)
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func testStaleVerifiedCacheIsUsedWhileBoundedRefreshesFail() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Stale cache still presents"
    )
    let relayPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let staleAt = Self.now - Int(BuzzPushPresentationCacheStore.freshnessLifetime) - 1
    let snapshot = BuzzPushPresentationCacheSnapshot(
      profiles: [
        BuzzPushCachedProfile(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          pubkey: message.pubkey,
          displayName: "Stale Alice",
          pictureHash: nil,
          avatarPNG: nil,
          eventID: "profile-event",
          eventCreatedAt: staleAt,
          cachedAt: staleAt
        )
      ],
      channels: [
        BuzzPushCachedChannel(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          channelID: Self.channelID,
          relayMetadataPubkey: relayPubkey,
          displayName: "Stale General",
          channelType: "stream",
          memberCount: 2,
          memberDigests: Self.memberDigests([Self.ownPubkey, message.pubkey]),
          membershipEventID: "membership-event",
          membershipEventCreatedAt: staleAt,
          membershipCachedAt: staleAt,
          eventID: "channel-event",
          eventCreatedAt: staleAt,
          cachedAt: staleAt
        )
      ]
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      XCTAssertEqual(request.timeoutInterval, 60)
      return Self.response(request, status: 503, data: Data())
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([community(relayMetadataPubkey: relayPubkey)]),
          presentationCacheData: try JSONEncoder().encode(snapshot),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Stale Alice")
    XCTAssertEqual(result.conversationDisplayName, "#Stale General")
    XCTAssertEqual(result.conversationRecipientCount, 1)
    XCTAssertEqual(URLProtocolStub.requests.count, 4)
  }

  func testOlderVerifiedRefreshCannotReplaceNewerStaleCache() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Keep newer cached metadata"
    )
    let olderProfile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now - 20,
      kind: 0,
      content: #"{"display_name":"Older Alice"}"#
    )
    let olderChannel = try Self.signedEvent(
      privateKey: Self.relayPrivateKey,
      createdAt: Self.now - 20,
      kind: 39_000,
      tags: [["d", Self.channelID], ["name", "Older General"]]
    )
    let staleAt = Self.now - Int(BuzzPushPresentationCacheStore.freshnessLifetime) - 1
    let snapshot = BuzzPushPresentationCacheSnapshot(
      profiles: [
        BuzzPushCachedProfile(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          pubkey: message.pubkey,
          displayName: "Newer Cached Alice",
          pictureHash: nil,
          avatarPNG: nil,
          eventID: String(repeating: "f", count: 64),
          eventCreatedAt: Self.now - 10,
          cachedAt: staleAt
        )
      ],
      channels: [
        BuzzPushCachedChannel(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          channelID: Self.channelID,
          relayMetadataPubkey: olderChannel.pubkey,
          displayName: "Newer Cached General",
          channelType: "stream",
          memberCount: 2,
          memberDigests: Self.memberDigests([Self.ownPubkey, message.pubkey]),
          membershipEventID: "cached-membership",
          membershipEventCreatedAt: Self.now - 10,
          membershipCachedAt: staleAt,
          eventID: String(repeating: "f", count: 64),
          eventCreatedAt: Self.now - 10,
          cachedAt: staleAt
        )
      ]
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      return Self.response(
        request,
        status: 200,
        data: try JSONEncoder().encode([olderProfile, olderChannel])
      )
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([
            community(relayMetadataPubkey: olderChannel.pubkey)
          ]),
          presentationCacheData: try JSONEncoder().encode(snapshot),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Newer Cached Alice")
    XCTAssertEqual(result.conversationDisplayName, "#Newer Cached General")
  }

  func testChannelOnlyRefreshIgnoresUnrequestedProfileEvent() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Ignore unrelated enrichment"
    )
    let unexpectedProfile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now + 1,
      kind: 0,
      content: #"{"display_name":"Unexpected Alice"}"#
    )
    let relayMetadataPubkey = try Self.pubkey(for: Self.relayPrivateKey)
    let staleAt = Self.now - Int(BuzzPushPresentationCacheStore.freshnessLifetime) - 1
    let snapshot = BuzzPushPresentationCacheSnapshot(
      profiles: [
        BuzzPushCachedProfile(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          pubkey: message.pubkey,
          displayName: "Cached Alice",
          pictureHash: nil,
          avatarPNG: nil,
          eventID: "cached-profile",
          eventCreatedAt: Self.now,
          cachedAt: Self.now
        )
      ],
      channels: [
        BuzzPushCachedChannel(
          communityID: "community-id",
          relayOrigin: "https://relay.example",
          channelID: Self.channelID,
          relayMetadataPubkey: relayMetadataPubkey,
          displayName: "Stale General",
          channelType: "stream",
          memberCount: 2,
          memberDigests: Self.memberDigests([Self.ownPubkey, message.pubkey]),
          membershipEventID: "cached-membership",
          membershipEventCreatedAt: Self.now,
          membershipCachedAt: Self.now,
          eventID: "cached-channel",
          eventCreatedAt: Self.now,
          cachedAt: staleAt
        )
      ]
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      return Self.response(
        request,
        status: 200,
        data: try JSONEncoder().encode([unexpectedProfile])
      )
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([
            community(relayMetadataPubkey: relayMetadataPubkey)
          ]),
          presentationCacheData: try JSONEncoder().encode(snapshot),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Cached Alice")
    XCTAssertEqual(result.conversationDisplayName, "#Stale General")
  }

  func testLegacyAccountSnapshotEnrichesBeforeFirstAppLaunchAfterUpgrade() throws {
    let message = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 9, tags: [["h", Self.channelID]], content: "Hello before app launch")
    let profile = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 0, content: #"{"name":"Alice"}"#)
    var legacy = community()
    legacy.notificationSessionID = nil
    URLProtocolStub.handler = { request in
      Self.response(request, status: 200,
        data: try JSONEncoder().encode(URLProtocolStub.requests.count == 1 ? [message] : [profile]))
    }
    let result = try XCTUnwrap(resolve(makeResolver(communitiesData: try snapshotData([legacy]))))
    XCTAssertEqual(result.title, "Alice")
    XCTAssertEqual(result.body, "Hello before app launch")
    XCTAssertNotNil(result.notificationScope)
    var newSignIn = legacy
    newSignIn.notificationSessionID = UUID().uuidString
    XCTAssertNotEqual(result.notificationScope, BuzzNotificationCacheScope(community: newSignIn))
  }

  func testMissingCacheRefreshesVerifiedProfileAndChannelIndependently() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Fresh metadata"
    )
    let profile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 0,
      content: #"{"display_name":"Fresh Alice"}"#
    )
    let channel = try Self.signedEvent(
      privateKey: Self.relayPrivateKey,
      createdAt: Self.now,
      kind: 39_000,
      tags: [["d", Self.channelID], ["name", "Fresh General"], ["t", "stream"]]
    )
    let membership = try Self.signedEvent(
      privateKey: Self.relayPrivateKey,
      createdAt: Self.now,
      kind: 39_002,
      tags: [
        ["d", Self.channelID],
        ["p", Self.ownPubkey],
        ["p", message.pubkey],
      ]
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      return Self.response(
        request,
        status: 200,
        data: try JSONEncoder().encode([profile, channel, membership])
      )
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([
            community(relayMetadataPubkey: channel.pubkey)
          ]),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Fresh Alice")
    XCTAssertEqual(result.conversationDisplayName, "#Fresh General")
    XCTAssertEqual(result.conversationRecipientCount, 1)
    XCTAssertNil(result.senderAvatarPNG)
    XCTAssertEqual(URLProtocolStub.requests.count, 4)
  }

  func testOnlyOwnSoloChatConversationNameDropsChannelHash() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Agent reply"
    )
    // Like the app's Channel.isPersonalChat: only the viewer's own Solo chat
    // is personal; someone else's Solo chat stays an ordinary channel.
    for (creator, expected) in [
      (Self.ownPubkey, "Trip planning"), (message.pubkey, "#Trip planning"),
    ] {
      URLProtocolStub.requests = []
      let channel = try Self.signedEvent(
        privateKey: Self.relayPrivateKey,
        createdAt: Self.now,
        kind: 39_000,
        tags: [
          ["d", Self.channelID], ["name", "Trip planning"], ["t", "stream"],
          ["t", "buzz.solo"], ["P", creator], ["private"],
        ]
      )
      let membership = try Self.signedEvent(
        privateKey: Self.relayPrivateKey,
        createdAt: Self.now,
        kind: 39_002,
        tags: [["d", Self.channelID], ["p", Self.ownPubkey], ["p", message.pubkey]]
      )
      URLProtocolStub.handler = { request in
        if URLProtocolStub.requests.count == 1 {
          return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
        }
        return Self.response(
          request, status: 200, data: try JSONEncoder().encode([channel, membership]))
      }

      let result = try XCTUnwrap(
        resolve(
          makeResolver(
            communitiesData: try snapshotData([
              community(relayMetadataPubkey: channel.pubkey)
            ]),
            now: Date(timeIntervalSince1970: TimeInterval(Self.now))
          )
        )
      )

      XCTAssertEqual(result.conversationDisplayName, expected)
    }
  }

  func testMalformedAndUnverifiedRefreshFallsBackWithoutBlockingMessage() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Fallback content"
    )
    let validProfile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 0,
      content: #"{"display_name":"Tampered"}"#
    )
    let tamperedProfile = VerifiedNostrEvent(
      id: validProfile.id,
      pubkey: validProfile.pubkey,
      createdAt: validProfile.createdAt,
      kind: validProfile.kind,
      tags: validProfile.tags,
      content: #"{"display_name":"Mallory"}"#,
      sig: validProfile.sig
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      return Self.response(
        request,
        status: 200,
        data: try JSONEncoder().encode([tamperedProfile])
      )
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([
            community(relayMetadataPubkey: try Self.pubkey(for: Self.relayPrivateKey))
          ]),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "")
    XCTAssertNil(result.conversationDisplayName)
    XCTAssertNil(result.subtitle)
    XCTAssertEqual(result.body, "Fallback content")
  }

  func testOversizedPresentationRefreshFallsBackWithoutBlockingMessage() throws {
    let cancelled = expectation(description: "Oversized streaming responses are cancelled")
    cancelled.expectedFulfillmentCount = 3
    URLProtocolStub.finishLoading = { _ in URLProtocolStub.requests.count == 1 }
    URLProtocolStub.onStopLoading = { _ in
      if URLProtocolStub.requests.count > 1 { cancelled.fulfill() }
    }
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Bounded fallback"
    )
    let profile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 0,
      content: #"{"display_name":"Must Not Be Used"}"#
    )
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      var oversized = Data(
        repeating: 0x20,
        count: BuzzPushNotificationResolver.maximumPresentationResponseBytes
      )
      oversized.append(try JSONEncoder().encode([profile]))
      return Self.response(request, status: 200, data: oversized)
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([
            community(relayMetadataPubkey: try Self.pubkey(for: Self.relayPrivateKey))
          ]),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "")
    XCTAssertNil(result.conversationDisplayName)
    XCTAssertEqual(result.body, "Bounded fallback")
    XCTAssertEqual(URLProtocolStub.requests.count, 4)
    wait(for: [cancelled], timeout: 1)
  }

  /// An enforcing organization relay refuses `/query` without a NIP-FI assertion. The extension
  /// mints one from the shared organization session, reuses it across requests and
  /// notifications, and never sends the session or an assertion to any other relay.
  func testOrganizationRelayQueriesCarryMintedAssertion() throws {
    let message = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 9, tags: [["h", Self.channelID]], content: "Enforced hello")
    let profile = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 0, content: #"{"display_name":"Fizz"}"#)
    let organization = BuzzOrganizationSession(
      origin: "https://identity.org.example", credential: "session-credential",
      relayHosts: ["relay.org.example"])
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    var sharedSession: BuzzOrganizationSession? = organization
    let issuer = BuzzRelayAssertionIssuer(
      session: URLSession(configuration: configuration), loadSession: { sharedSession },
      now: { Date(timeIntervalSince1970: TimeInterval(Self.now)) })
    // A compact JWS with an `iat`, as the issuer sends.
    let issued = "e30.eyJpYXQiOjAsImp0aSI6Im9yZyJ9.c2ln"
    var issuerBodies: [[String: Any]] = []
    var signOutDuringQuery = false
    var signOutDuringProfile = false
    var redirectedHeaders: [String?] = []
    URLProtocolStub.handler = { request in
      let body = Self.body(of: request)
      if request.url?.host == "identity.org.example" {
        XCTAssertEqual(request.url?.path, "/api/goose/v1/buzz/identity/assertions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-BB-Session-Credential"), "session-credential")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://identity.org.example")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Nostr ") == true)
        issuerBodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any]))
        return Self.response(request, status: 200, data: try JSONSerialization.data(withJSONObject: [
          "assertion": issued, "nostr_pubkey": Self.ownPubkey, "expires_at": Self.now + 300,
        ]))
      }
      XCTAssertNil(request.value(forHTTPHeaderField: "X-BB-Session-Credential"))
      if request.url?.host == "elsewhere.example" {
        redirectedHeaders.append(request.value(forHTTPHeaderField: "Nostr-Federated-Identity"))
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      let enforced = request.url?.host == "relay.org.example"
      let assertion = request.value(forHTTPHeaderField: "Nostr-Federated-Identity")
      if enforced, assertion != "Bearer \(issued)" {
        return Self.response(request, status: 401, data: Data())
      }
      if !enforced { XCTAssertNil(assertion) }
      if enforced, signOutDuringQuery { sharedSession = nil }
      let filters = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
      let kinds = filters.flatMap { $0["kinds"] as? [Int] ?? [] }
      if enforced, signOutDuringProfile, kinds.contains(0) { sharedSession = nil }
      return Self.response(request, status: 200,
        data: try JSONEncoder().encode(kinds.contains(0) ? [profile] : kinds.contains(9) ? [message] : []))
    }

    for relayUrl in ["wss://relay.org.example", "wss://relay.org.example", "https://relay.example"] {
      let configured = community(relayUrl: relayUrl)
      let result = try XCTUnwrap(resolve(makeResolver(
        communitiesData: try snapshotData([configured]),
        now: Date(timeIntervalSince1970: TimeInterval(Self.now)), assertionIssuer: issuer)))
      XCTAssertEqual(result.body, "Enforced hello", relayUrl)
      XCTAssertEqual(result.title, "Fizz", relayUrl)
    }
    // One issuance served the message and profile queries of both organization notifications.
    XCTAssertEqual(issuerBodies.count, 1)
    XCTAssertEqual(issuerBodies.first?["relay_url"] as? String, "wss://relay.org.example")
    XCTAssertEqual(issuerBodies.first?["nostr_pubkey"] as? String, Self.ownPubkey)

    // A redirecting relay is refused, so its target never sees the assertion.
    URLProtocolStub.redirect = { request in
      request.url?.host == "relay.org.example" ? URL(string: "https://elsewhere.example/query") : nil
    }
    XCTAssertNil(resolve(makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://relay.org.example")]),
      now: Date(timeIntervalSince1970: TimeInterval(Self.now)), assertionIssuer: issuer)))
    XCTAssertEqual(redirectedHeaders, [])
    URLProtocolStub.redirect = nil

    // Signing out while the relay query is in flight drops what that assertion fetched.
    signOutDuringQuery = true
    XCTAssertNil(resolve(makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://relay.org.example")]),
      now: Date(timeIntervalSince1970: TimeInterval(Self.now)), assertionIssuer: issuer)))
    signOutDuringQuery = false

    // Signing out after the message arrived revokes delivery, which rechecks the session.
    sharedSession = organization
    let enriching = makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://relay.org.example")]),
      now: Date(timeIntervalSince1970: TimeInterval(Self.now)), assertionIssuer: issuer)
    _ = resolve(enriching)
    XCTAssertTrue(enriching.isStillAuthorized())
    signOutDuringProfile = true
    let revoked = makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://relay.org.example")]),
      now: Date(timeIntervalSince1970: TimeInterval(Self.now)), assertionIssuer: issuer)
    _ = resolve(revoked)
    XCTAssertFalse(revoked.isStillAuthorized())
    signOutDuringProfile = false

    // Signing out removes the shared session: the relay refuses, and the notification falls back.
    sharedSession = nil
    let signedOut = BuzzRelayAssertionIssuer(
      session: URLSession(configuration: configuration), loadSession: { sharedSession })
    XCTAssertNil(resolve(makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://relay.org.example")]),
      assertionIssuer: signedOut)))
    XCTAssertEqual(issuerBodies.count, 1)
  }

  /// Hosted communities enforce NIP-FI one by one. The extension mints from the shared hosted
  /// session for hosted relays only, and a community the hosted issuer refuses (one that doesn't
  /// enforce) is queried without an assertion and not asked about again for a while.
  func testHostedRelayQueriesMintFromHostedSession() throws {
    let message = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 9, tags: [["h", Self.channelID]], content: "Hosted hello")
    let organization = BuzzOrganizationSession(
      origin: "https://identity.org.example", credential: "org-credential",
      relayHosts: ["relay.org.example"])
    let hosted = BuzzOrganizationSession(
      origin: "https://app.example", credential: "hosted-credential", relayHosts: [],
      relayDomains: ["communities.example"], communityDomain: "communities.example")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    var sharedHosted: BuzzOrganizationSession? = hosted
    var clock = Date(timeIntervalSince1970: TimeInterval(Self.now))
    let issuer = BuzzRelayAssertionIssuer(
      session: URLSession(configuration: configuration), loadSession: { organization },
      loadHostedSession: { sharedHosted }, now: { clock })
    // A compact JWS with an `iat`, as the issuer sends.
    let issued = "e30.eyJpYXQiOjAsImp0aSI6Imhvc3RlZCJ9.c2ln"
    let enforcing: Set<String> = ["team.communities.example", "pending.communities.example"]
    var issuedRelays: [String] = []
    var builderlabCalls = 0
    var boundPubkey: String?
    var relayAssertions: [String: [String?]] = [:]
    URLProtocolStub.handler = { request in
      let body = Self.body(of: request)
      if request.url?.host == "app.example" {
        builderlabCalls += 1
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-BB-Session-Credential"), "hosted-credential")
        if request.url?.path == "/api/goose/v1/buzz/nostr-identities/current" {
          let identity: Any = boundPubkey.map { ["pubkey_hex": $0] } ?? NSNull()
          return Self.response(request, status: 200,
            data: try JSONSerialization.data(withJSONObject: ["identity": identity]))
        }
        XCTAssertEqual(request.url?.path, "/api/goose/v1/buzz/identity/assertions")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        issuedRelays.append(try XCTUnwrap(fields["relay_url"] as? String))
        return Self.response(request, status: 200, data: try JSONSerialization.data(withJSONObject: [
          "assertion": issued, "nostr_pubkey": Self.ownPubkey, "expires_at": Self.now + 300,
        ]))
      }
      XCTAssertNotEqual(request.url?.host, "identity.org.example")
      XCTAssertNil(request.value(forHTTPHeaderField: "X-BB-Session-Credential"))
      let host = try XCTUnwrap(request.url?.host)
      let assertion = request.value(forHTTPHeaderField: "Nostr-Federated-Identity")
      relayAssertions[host, default: []].append(assertion)
      if enforcing.contains(host), assertion != "Bearer \(issued)" {
        // The relay's NIP-FI challenge for missing evidence.
        let response = HTTPURLResponse(
          url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
          headerFields: ["WWW-Authenticate": "Nostr"])!
        return (response, Data())
      }
      let filters = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
      let kinds = filters.flatMap { $0["kinds"] as? [Int] ?? [] }
      return Self.response(request, status: 200,
        data: try JSONEncoder().encode(kinds.contains(9) ? [message] : []))
    }
    func notify(_ relayUrl: String, delivers: Bool = true) throws -> BuzzPushNotificationResolver {
      let resolver = makeResolver(
        communitiesData: try snapshotData([community(relayUrl: relayUrl)]),
        now: clock, assertionIssuer: issuer)
      let body = resolve(resolver)?.body
      if delivers { XCTAssertEqual(body, "Hosted hello", relayUrl) } else { XCTAssertNotEqual(body, "Hosted hello", relayUrl) }
      return resolver
    }

    // A community that doesn't enforce NIP-FI never costs a Builderlab call.
    _ = try notify("wss://open.communities.example")
    _ = try notify("wss://open.communities.example")
    XCTAssertEqual(builderlabCalls, 0)
    XCTAssertTrue(relayAssertions["open.communities.example"]?.allSatisfy { $0 == nil } == true)

    // Issuance can bind the account's first identity, which only the app chooses: while the
    // account is unbound, or bound to another key, the extension never asks the issuer, and
    // its refusal stands until it lapses.
    _ = try notify("wss://pending.communities.example", delivers: false)
    _ = try notify("wss://pending.communities.example", delivers: false)
    XCTAssertEqual(builderlabCalls, 1)
    boundPubkey = String(repeating: "f", count: 64)
    clock += BuzzRelayAssertionIssuer.refusalLifetime + 1
    _ = try notify("wss://pending.communities.example", delivers: false)
    XCTAssertEqual(builderlabCalls, 2)
    XCTAssertTrue(issuedRelays.isEmpty)
    boundPubkey = Self.ownPubkey
    clock = Date(timeIntervalSince1970: TimeInterval(Self.now))

    // An enforcing community challenges, then gets the hosted assertion on the retry.
    let enforced = try notify("wss://team.communities.example")
    XCTAssertTrue(enforced.isStillAuthorized())
    XCTAssertEqual(issuedRelays, ["wss://team.communities.example"])
    XCTAssertEqual(relayAssertions["team.communities.example"]?.first, .some(nil))
    // Once challenged, the relay gets the reused assertion up front.
    let before = relayAssertions["team.communities.example"]?.count ?? 0
    _ = try notify("wss://team.communities.example")
    XCTAssertEqual(issuedRelays.count, 1)
    XCTAssertTrue(
      relayAssertions["team.communities.example"]?.dropFirst(before).allSatisfy {
        $0 == "Bearer \(issued)"
      } == true)

    // Hosts outside the hosted community domain never reach the hosted issuer.
    let calls = builderlabCalls
    for relayUrl in ["wss://communities.example", "wss://team.other.example", "wss://communities.example.evil"] {
      _ = try notify(relayUrl)
    }
    XCTAssertEqual(builderlabCalls, calls)

    // Signing out of the hosted account revokes delivery of what its assertion fetched.
    sharedHosted = nil
    XCTAssertFalse(enforced.isStillAuthorized())

    // An account origin that redirects never gets the session forwarded: the redirect is
    // refused, so the relay stub above never sees the credential.
    let redirecting = BuzzRelayAssertionIssuer(
      session: URLSession(configuration: configuration), loadSession: { nil },
      loadHostedSession: { hosted }, now: { clock })
    URLProtocolStub.redirect = { request in
      request.url?.host == "app.example" ? URL(string: "https://elsewhere.example/steal") : nil
    }
    defer { URLProtocolStub.redirect = nil }
    XCTAssertNotEqual(resolve(makeResolver(
      communitiesData: try snapshotData([community(relayUrl: "wss://team.communities.example")]),
      now: clock, assertionIssuer: redirecting))?.body, "Hosted hello")
    XCTAssertNil(relayAssertions["elsewhere.example"])
  }

  /// A refused or malformed issuance never produces a header.
  func testOrganizationAssertionIssuanceFailuresSendNoHeader() throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    let organization = BuzzOrganizationSession(
      origin: "https://identity.org.example", credential: "session-credential",
      relayHosts: ["relay.org.example"])
    let cases: [(String, Int, [String: Any])] = [
      ("refused", 401, [:]),
      ("other key", 200, ["assertion": "a.b.c", "nostr_pubkey": String(repeating: "f", count: 64),
        "expires_at": Self.now + 300]),
      // Readable, with an `iat`, but no lifetime left.
      ("expired", 200, ["assertion": "e30.\(Data(#"{"iat":\#(Self.now - 301)}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).c2ln",
        "nostr_pubkey": Self.ownPubkey, "expires_at": Self.now - 1]),
      ("header injection", 200, ["assertion": "a.b\r\nX: y", "nostr_pubkey": Self.ownPubkey,
        "expires_at": Self.now + 300]),
    ]
    for (name, status, body) in cases {
      URLProtocolStub.handler = { request in
        Self.response(request, status: status, data: try JSONSerialization.data(withJSONObject: body))
      }
      let issuer = BuzzRelayAssertionIssuer(
        session: URLSession(configuration: configuration), loadSession: { organization })
      let done = expectation(description: name)
      issuer.header(
        relayURL: URL(string: "https://relay.org.example")!, privateKeyHex: Self.privateKey
      ) { header in
        XCTAssertNil(header, name)
        done.fulfill()
      }
      wait(for: [done], timeout: 2)
    }
    // Signing out while issuance is in flight discards the minted assertion.
    var current: BuzzOrganizationSession? = organization
    URLProtocolStub.handler = { request in
      current = nil
      return Self.response(request, status: 200, data: try JSONSerialization.data(withJSONObject: [
        "assertion": "a.b.c", "nostr_pubkey": Self.ownPubkey, "expires_at": Self.now + 300,
      ]))
    }
    let racing = BuzzRelayAssertionIssuer(
      session: URLSession(configuration: configuration), loadSession: { current })
    let raced = expectation(description: "sign-out during issuance")
    racing.header(
      relayURL: URL(string: "https://relay.org.example")!, privateKeyHex: Self.privateKey
    ) { header in
      XCTAssertNil(header)
      raced.fulfill()
    }
    wait(for: [raced], timeout: 2)

    // Hosts are exact: a subdomain or another port is not the organization relay.
    for relay in ["https://evil.relay.org.example", "https://relay.org.example:8443"] {
      URLProtocolStub.reset()
      let issuer = BuzzRelayAssertionIssuer(
        session: URLSession(configuration: configuration), loadSession: { organization })
      let done = expectation(description: relay)
      issuer.header(relayURL: URL(string: relay)!, privateKeyHex: Self.privateKey) { header in
        XCTAssertNil(header, relay)
        done.fulfill()
      }
      wait(for: [done], timeout: 2)
      XCTAssertTrue(URLProtocolStub.requests.isEmpty, relay)
    }
  }

  static func body(of request: URLRequest) -> Data {
    var body = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(contentsOf: buffer.prefix(count))
      }
    }
    return body
  }

  func testLargeRosterCannotDiscardSenderProfileOrChannelMetadata() throws {
    let message = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 9, tags: [["h", Self.channelID]], content: "Large channel")
    let profile = try Self.signedEvent(privateKey: Self.profilePrivateKey,
      createdAt: Self.now, kind: 0, content: #"{"display_name":"Fizz"}"#)
    let members = try Self.signedEvent(privateKey: Self.relayPrivateKey,
      createdAt: Self.now, kind: 39002,
      tags: [["d", Self.channelID]] + (0..<30000).map { ["p", String(format: "%064x", $0)] })
    let channel = try Self.signedEvent(privateKey: Self.relayPrivateKey,
      createdAt: Self.now, kind: 39000,
      tags: [["d", Self.channelID], ["name", "Large Channel"], ["t", "stream"]])
    let roster = try JSONEncoder().encode([profile, channel, members])
    XCTAssertGreaterThan(roster.count, BuzzPushNotificationResolver.maximumPresentationResponseBytes)
    URLProtocolStub.handler = { request in
      if URLProtocolStub.requests.count == 1 {
        return Self.response(request, status: 200, data: try JSONEncoder().encode([message]))
      }
      var body = request.httpBody ?? Data()
      if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
          let count = stream.read(&buffer, maxLength: buffer.count)
          if count <= 0 { break }
          body.append(contentsOf: buffer.prefix(count))
        }
      }
      let filters = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
      let kinds = filters.flatMap { $0["kinds"] as? [Int] ?? [] }
      return Self.response(request, status: 200,
        data: kinds.contains(39002) ? roster : try JSONEncoder().encode(kinds.contains(0) ? [profile] : [channel]))
    }
    let configured = community(relayMetadataPubkey: members.pubkey)
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: configured))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = BuzzNotificationCache(directory: root, isCurrent: { $0 == scope })
    let result = try XCTUnwrap(resolve(makeResolver(
      communitiesData: try snapshotData([configured]), cacheOverride: cache,
      now: Date(timeIntervalSince1970: TimeInterval(Self.now)))))
    XCTAssertEqual(result.title, "Fizz")
    XCTAssertEqual(result.body, "Large channel")
    XCTAssertEqual(try cache.metadata(scope: scope, kind: 39000,
      author: channel.pubkey, identifier: Self.channelID)?.event, channel)
    // Group specialization still requires a verified complete recipient count.
    XCTAssertNil(result.conversationRecipientCount)
  }

  func testBoundedInlineAvatarProfileRefreshStillResolvesDisplayName() throws {
    let message = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 9,
      tags: [["h", Self.channelID]],
      content: "Inline avatar profile"
    )
    let picture = "data:image/png;base64," + String(repeating: "A", count: 262_050)
    let profileContent = try XCTUnwrap(
      String(
        data: JSONSerialization.data(withJSONObject: [
          "display_name": "Fizz",
          "picture": picture,
        ]),
        encoding: .utf8
      )
    )
    let profile = try Self.signedEvent(
      privateKey: Self.profilePrivateKey,
      createdAt: Self.now,
      kind: 0,
      content: profileContent
    )
    let channel = try Self.signedEvent(
      privateKey: Self.relayPrivateKey, createdAt: Self.now, kind: 39000,
      tags: [["d", Self.channelID], ["name", "Large Channel"], ["t", "stream"]],
      content: String(repeating: "\"", count: 256 * 1024)
    )
    let membership = try Self.signedEvent(
      privateKey: Self.relayPrivateKey, createdAt: Self.now, kind: 39002,
      tags: [["d", Self.channelID], ["p", Self.ownPubkey]],
      content: String(repeating: "\"", count: 256 * 1024)
    )
    let presentationData = try JSONEncoder().encode([profile, channel, membership])
    XCTAssertLessThanOrEqual(profileContent.utf8.count, 256 * 1024)
    XCTAssertGreaterThan(presentationData.count, 256 * 1024)
    XCTAssertLessThan(
      presentationData.count,
      BuzzPushNotificationResolver.maximumPresentationResponseBytes
    )
    URLProtocolStub.handler = { request in
      Self.response(
        request,
        status: 200,
        data: URLProtocolStub.requests.count == 1
          ? try JSONEncoder().encode([message]) : presentationData
      )
    }

    let result = try XCTUnwrap(
      resolve(
        makeResolver(
          communitiesData: try snapshotData([community(relayMetadataPubkey: channel.pubkey)]),
          now: Date(timeIntervalSince1970: TimeInterval(Self.now))
        )
      )
    )

    XCTAssertEqual(result.title, "Fizz")
    XCTAssertEqual(result.conversationDisplayName, "#Large Channel")
    XCTAssertEqual(result.conversationRecipientCount, 1)
    XCTAssertNil(result.senderAvatarPNG)
    XCTAssertEqual(result.body, "Inline avatar profile")
    XCTAssertEqual(URLProtocolStub.requests.count, 4)
  }

  func testResolveCanonicalizesWebSocketRelayOriginForQuery() throws {
    URLProtocolStub.handler = { request in
      XCTAssertEqual(request.url?.absoluteString, "https://relay.example/query")
      return Self.response(request, status: 200, data: Data("[]".utf8))
    }

    let result = resolve(
      makeResolver(
        communitiesData: try snapshotData([community(relayUrl: "wss://relay.example")])
      ))

    XCTAssertNil(result)
    XCTAssertEqual(URLProtocolStub.requests.count, 1)
  }

  func makeResolver(
    communitiesData: Data?,
    privateKeys: [String: String] = ["community-id": privateKey],
    presentationCacheData: Data? = nil,
    cacheOverride: BuzzNotificationCache? = nil,
    now: Date = Date(),
    assertionIssuer: BuzzRelayAssertionIssuer? = nil,
    makeRetrySession: (() -> URLSession)? = nil
  ) -> BuzzPushNotificationResolver {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [URLProtocolStub.self]
    return BuzzPushNotificationResolver(
      session: URLSession(configuration: configuration),
      loadCommunitiesData: { communitiesData },
      loadPrivateKey: { privateKeys[$0] },
      notificationCache: cacheOverride ?? makeNotificationCache(communitiesData: communitiesData, fixture: presentationCacheData, now: now),
      assertionIssuer: assertionIssuer,
      now: { now },
      makeRetrySession: makeRetrySession
    )
  }

  private func makeNotificationCache(communitiesData: Data?, fixture: Data?, now: Date) -> BuzzNotificationCache {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let communities = communitiesData.flatMap { try? JSONDecoder().decode(PushLeaseSnapshot.self, from: $0) }?.communities ?? []
    let scopes = communities.compactMap(BuzzNotificationCacheScope.init)
    let cache = BuzzNotificationCache(directory: root, now: { now }, isCurrent: { scopes.contains($0) })
    let snapshot = BuzzPushPresentationCacheSnapshot.decode(fixture)
    do {
      for profile in snapshot.profiles {
        let scope = try XCTUnwrap(scopes.first { $0.communityID == profile.communityID })
        var content = ["display_name": profile.displayName ?? ""]
        if profile.avatarPNG != nil { content["picture"] = "https://images.example/avatar.png" }
        let event = try Self.signedEvent(privateKey: Self.profilePrivateKey,
          createdAt: profile.eventCreatedAt, kind: 0,
          content: String(decoding: JSONEncoder().encode(content), as: UTF8.self))
        let writer = BuzzNotificationCache(directory: root,
          now: { Date(timeIntervalSince1970: Double(profile.cachedAt)) }, isCurrent: { scopes.contains($0) })
        try writer.save(event: event, scope: scope)
        if let image = profile.avatarPNG {
          let requestID = try XCTUnwrap(writer.beginAvatarRequest(
            profileID: event.id, pubkey: event.pubkey, scope: scope))
          try writer.saveAvatar(image, source: "https://images.example/avatar.png",
            profileID: event.id, requestID: requestID, pubkey: event.pubkey, scope: scope)
        }
      }
      for channel in snapshot.channels {
        let scope = try XCTUnwrap(scopes.first { $0.communityID == channel.communityID })
        let event = try Self.signedEvent(privateKey: Self.relayPrivateKey,
          createdAt: channel.eventCreatedAt, kind: 39000,
          tags: [["d", channel.channelID], ["name", channel.displayName ?? ""], ["t", channel.channelType ?? "stream"]])
        let writer = BuzzNotificationCache(directory: root,
          now: { Date(timeIntervalSince1970: Double(channel.cachedAt)) }, isCurrent: { scopes.contains($0) })
        try writer.save(event: event, scope: scope)
        guard let digests = channel.memberDigests else { continue }
        let candidates = [Self.ownPubkey, try Self.pubkey(for: Self.profilePrivateKey), try Self.pubkey(for: Self.relayPrivateKey)]
        let members = candidates.filter { candidate in
          Self.memberDigests([candidate]).contains { digests.contains($0) }
        }
        let membership = try Self.signedEvent(privateKey: Self.relayPrivateKey,
          createdAt: channel.membershipEventCreatedAt ?? channel.eventCreatedAt, kind: 39002,
          tags: [["d", channel.channelID]] + members.map { ["p", $0] })
        let membershipWriter = BuzzNotificationCache(directory: root,
          now: { Date(timeIntervalSince1970: Double(channel.membershipCachedAt ?? channel.cachedAt)) }, isCurrent: { scopes.contains($0) })
        try membershipWriter.save(event: membership, scope: scope)
      }
    } catch { XCTFail("Cannot seed verified cache: \(error)") }
    return cache
  }

  func resolve(_ resolver: BuzzPushNotificationResolver) -> BuzzPushResolution? {
    let completed = expectation(description: "resolver completed")
    var result: BuzzPushResolution?
    resolver.resolve {
      result = $0
      completed.fulfill()
    }
    wait(for: [completed], timeout: 2)
    return result
  }

  func community(
    id: String = "community-id",
    name: String = "Community",
    relayUrl: String = "https://relay.example",
    relayMetadataPubkey: String? = nil,
    pubkey: String? = ownPubkey
  ) -> PushLeaseCommunity {
    PushLeaseCommunity(
      id: id,
      name: name,
      relayUrl: relayUrl,
      relayMetadataPubkey: relayMetadataPubkey,
      pubkey: pubkey,
      policies: [
          PushResolutionPolicy(
            filter: PushLeaseFilter(
              kinds: [9, 40002, 45001, 45003],
              hTags: [Self.channelID]
            )
          )
        ],
      notificationSessionID: "test-session"
    )
  }

  func snapshotData(_ communities: [PushLeaseCommunity]) throws -> Data {
    try JSONEncoder().encode(PushLeaseSnapshot(communities: communities))
  }

  private func event(
    id: String = "event-id",
    pubkey: String = "author-pubkey",
    content: String,
    createdAt: Int = now,
    kind: Int = 9,
    tags: [[String]] = []
  ) -> VerifiedNostrEvent {
    VerifiedNostrEvent(
      id: id,
      pubkey: pubkey,
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: content,
      sig: "signature"
    )
  }

  private static let fixtureEvent = #"""
    {"kind":9,"created_at":1785551670,"tags":[["h","123e4567-e89b-42d3-a456-426614174000"]],"content":"  Hello   [Buzz](https://buzz.block.xyz)  ","pubkey":"c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5","id":"233ccf24ec7c94808f9ef08b0c986b6df1bc3843ff72a9f8d016e2a77c77429b","sig":"d39dcd413839b872ed75a979b2c1542247fde636709966905c9e424e227a43897dc67b71ec84178a3faad0634f9bcdf0b48a56ebac84a2ac6e58124b8b6476e6"}
    """#

  static func response(
    _ request: URLRequest,
    status: Int,
    data: Data
  ) -> (HTTPURLResponse, Data) {
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: status,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"]
    )!
    return (response, data)
  }

  static func pubkey(for privateKey: String) throws -> String {
    let bytes = try XCTUnwrap(VerifiedNostrEvent.hexBytes(privateKey))
    let key = bytes
    return VerifiedNostrEvent.hex(try NostrSchnorr.publicKey(secret: key))
  }

  static func memberDigests(_ pubkeys: [String]) -> [String] {
    pubkeys.map {
      BuzzPushPresentationIdentity.channelMember(
        communityID: "community-id",
        channelID: channelID,
        pubkey: $0
      )
    }.sorted()
  }

  static func signedEvent(
    privateKey: String,
    createdAt: Int,
    kind: Int,
    tags: [[String]] = [],
    content: String = ""
  ) throws -> VerifiedNostrEvent {
    let privateKeyBytes = try XCTUnwrap(VerifiedNostrEvent.hexBytes(privateKey))
    let key = privateKeyBytes
    let pubkey = VerifiedNostrEvent.hex(try NostrSchnorr.publicKey(secret: key))
    let serialization = try VerifiedNostrEvent.canonicalSerialization(
      pubkey: pubkey,
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: content
    )
    let digest = Array(SHA256.hash(data: serialization))
    let message = digest
    let randomness = [UInt8](repeating: UInt8(truncatingIfNeeded: createdAt), count: 32)
    let signature = try NostrSchnorr.sign(message: message, secret: key, auxiliaryRandomness: randomness)
    return VerifiedNostrEvent(
      id: VerifiedNostrEvent.hex(digest),
      pubkey: pubkey,
      createdAt: createdAt,
      kind: kind,
      tags: tags,
      content: content,
      sig: VerifiedNostrEvent.hex(signature)
    )
  }

  final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var finishLoading: ((URLRequest) -> Bool)?
    static var onStopLoading: ((URLRequest) -> Void)?
    static var redirect: ((URLRequest) -> URL?)?
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      Self.lock.lock()
      Self.requests.append(request)
      let handler = Self.handler
      let redirect = Self.redirect
      Self.lock.unlock()
      if let url = request.url, let target = redirect?(request) {
        var next = request
        next.url = target
        let response = HTTPURLResponse(
          url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
        return
      }
      do {
        let (response, data) = try handler?(request) ?? { throw URLError(.unsupportedURL) }()
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        if Self.finishLoading?(request) ?? true {
          client?.urlProtocolDidFinishLoading(self)
        }
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    override func stopLoading() { Self.onStopLoading?(request) }

    static func reset() {
      lock.lock()
      handler = nil
      finishLoading = nil
      onStopLoading = nil
      redirect = nil
      requests = []
      lock.unlock()
    }
  }
}
