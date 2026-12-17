import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Content resolved from unread Buzz events for a mutable push notification.
public struct BuzzPushResolution: Decodable, Equatable, Sendable {
  /// Local sign-in that authorized this result; checked again before delivery.
  public let notificationScope: BuzzNotificationCacheScope?
  public let title: String
  public let body: String
  public let subtitle: String?
  public let threadIdentifier: String?
  public let navigationTarget: BuzzPushNavigationTarget?
  public let senderPubkey: String?
  public let senderAvatarPNG: Data?
  public let conversationIdentifier: String?
  public let conversationDisplayName: String?
  /// Exact verified recipient count for Communication Notifications specialization.
  public let conversationRecipientCount: Int?
  /// Present only when the notification shows a channel or DM message the user can reply to.
  public let replyContext: BuzzNotificationReplyContext?

  public init(
    title: String,
    body: String,
    subtitle: String?,
    threadIdentifier: String?,
    navigationTarget: BuzzPushNavigationTarget? = nil,
    senderPubkey: String? = nil,
    senderAvatarPNG: Data? = nil,
    conversationIdentifier: String? = nil,
    conversationDisplayName: String? = nil,
    conversationRecipientCount: Int? = nil,
    replyContext: BuzzNotificationReplyContext? = nil,
    notificationScope: BuzzNotificationCacheScope? = nil
  ) {
    self.notificationScope = notificationScope
    self.title = title
    self.body = body
    self.subtitle = subtitle
    self.threadIdentifier = threadIdentifier
    self.navigationTarget = navigationTarget
    self.senderPubkey = senderPubkey
    self.senderAvatarPNG = senderAvatarPNG
    self.conversationIdentifier = conversationIdentifier
    self.conversationDisplayName = conversationDisplayName
    self.conversationRecipientCount = conversationRecipientCount
    self.replyContext = replyContext
  }
}

/// Resolves the content used to mutate a generic Buzz push notification.
public protocol BuzzPushNotificationResolving {
  func resolve(completion: @escaping (BuzzPushResolution?) -> Void)
  /// Cancels any retry in flight and prevents new ones. Call when the notification is delivered.
  func cancel()
  /// Whether the organization session behind the resolved message, if any, still holds.
  func isStillAuthorized() -> Bool
}

/// Reads configured Buzz communities and resolves their newest message not yet shown.
public final class BuzzPushNotificationResolver: BuzzPushNotificationResolving {
  // Each independent refresh has a hard transfer limit, allowing bounded
  // content plus JSON escaping, tags, and envelopes.
  // Each record still passes the cache's separate content and signature checks.
  static let maximumPresentationResponseBytes = 2 * 1_024 * 1_024
  // Each `/query` read (the wake's first read and its group reads) has the same
  // limit. The extension has about 24 MB, and each community has one read in
  // flight, so its buffer and decoded events stay a few MB. 2 MB holds the first
  // read's ten messages per lease and 500 group notices with room to spare, and
  // about 29,000 roster entries across the reach read's groups. A read past it
  // fails like any other failed read.
  static let maximumQueryResponseBytes = 2 * 1_024 * 1_024

  private let session: URLSession
  private let makeRetrySession: () -> URLSession
  // Recursive because a retry that fails synchronously completes while the lock is held,
  // and that completion may finish the notification and call cancel().
  private let retryLock = NSRecursiveLock()
  private var isCancelled = false
  private var retrySessions: [URLSession] = []
  private let loadCommunitiesData: () -> Data?
  private let loadPrivateKey: (String) -> String?
  private let assertionLock = NSLock()
  private var resolvedAssertion: BuzzRelayAssertion?
  private let now: () -> Date
  private let notificationCache: BuzzNotificationCache?
  private let avatarLoader: BuzzNotificationAvatarLoader?
  private let assertionIssuer: BuzzRelayAssertionIssuer?

  /// Creates a resolver around the notification extension's App Group and Keychain I/O.
  public init(
    session: URLSession,
    loadCommunitiesData: @escaping () -> Data?,
    loadPrivateKey: @escaping (String) -> String?,
    notificationCache: BuzzNotificationCache? = nil,
    avatarLoader: BuzzNotificationAvatarLoader? = nil,
    assertionIssuer: BuzzRelayAssertionIssuer? = nil,
    now: @escaping () -> Date = Date.init,
    makeRetrySession: (() -> URLSession)? = nil
  ) {
    self.makeRetrySession = makeRetrySession ?? { URLSession(configuration: session.configuration) }
    self.notificationCache = notificationCache
    self.avatarLoader = avatarLoader
    self.assertionIssuer = assertionIssuer
    self.session = session
    self.loadCommunitiesData = loadCommunitiesData
    self.loadPrivateKey = loadPrivateKey
    self.now = now
  }

  public func resolve(completion: @escaping (BuzzPushResolution?) -> Void) {
    let communities = loadCommunities().filter {
      $0.pubkey?.isEmpty == false
        && accountPrivateKey(for: $0) != nil
        && !$0.policies.isEmpty
    }
    guard !communities.isEmpty else {
      completion(nil)
      return
    }
    // Without the app's push enable time, the first push for a scope starts its
    // group mention reads.
    notificationCache?.recordFloors(
      communities.compactMap(BuzzNotificationCacheScope.init(community:)))
    let group = DispatchGroup()
    let lock = NSLock()
    var candidates: [(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)] = []
    var read: [(PushLeaseCommunity, BuzzRelayAssertion?)] = []
    for community in communities {
      group.enter()
      query(community) { messages, assertion, answered in
        lock.lock()
        candidates += messages.map { ($0, community, assertion) }
        if answered { read.append((community, assertion)) }
        lock.unlock()
        group.leave()
      }
    }
    group.notify(queue: .global(qos: .userInitiated)) {
      // Once the notification was delivered or expired (cancel), its generic
      // text has gone out, so nothing is claimed: a claim now would hide the
      // message from every later push.
      guard !self.cancelled else {
        completion(nil)
        return
      }
      // What the ordinary filters found comes first, so group mentions never
      // delay or cost it.
      if let newest = self.firstUnpresented(Self.newestFirst(candidates), communities: communities)
      {
        self.present(newest, completion: completion)
        return
      }
      // Nothing of theirs shows, so look for group mentions on the relays that
      // answered and offer them.
      self.groupMentions(read) { found in
        guard !self.cancelled,
          let newest = self.firstUnpresented(
            Self.newestFirst(found), communities: communities, groupMentions: true)
        else {
          completion(nil)
          return
        }
        self.present(newest, completion: completion)
      }
    }
  }

  /// Whether `cancel()` ran: the notification was delivered or expired.
  private var cancelled: Bool {
    retryLock.lock()
    defer { retryLock.unlock() }
    return isCancelled
  }

  /// Whether a later request or claim for `community` may still go ahead: not
  /// cancelled, the same account key, and its assertion still current. A sign-out,
  /// a cancel or an expiry ends the community's reads, unlike a failed read.
  private func stillValid(
    _ community: PushLeaseCommunity, privateKey: String, assertion: BuzzRelayAssertion?
  ) -> Bool {
    !cancelled && matchingPrivateKey(for: community) == privateKey && isCurrent(assertion)
  }

  private static func newestFirst(
    _ candidates: [(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)]
  ) -> [(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)] {
    candidates.sorted {
      $0.0.createdAt == $1.0.createdAt ? $0.0.id < $1.0.id : $0.0.createdAt > $1.0.createdAt
    }
  }

  private func present(
    _ newest: (VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?),
    completion: @escaping (BuzzPushResolution?) -> Void
  ) {
    assertionLock.lock()
    resolvedAssertion = newest.2
    assertionLock.unlock()
    resolvePresentation(event: newest.0, community: newest.1, completion: completion)
  }

  /// The push doesn't say which event it is for, so take the newest message not yet
  /// shown, in any community. Without extension storage, fall back to the newest message.
  /// The claim is made before presentation: if presenting then fails or expires, that
  /// push shows the generic text and the message isn't offered again, which is better
  /// than repeating a message in later notifications.
  ///
  /// A candidate is claimed only while the wake still holds: not cancelled, the same
  /// account, and its assertion still current, checked as the claim is written.
  /// `groupMentions` candidates were bounded by where group reads start instead of
  /// the other messages' reorder window.
  private func firstUnpresented(
    _ newestFirst: [(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)],
    communities: [PushLeaseCommunity],
    groupMentions: Bool = false
  ) -> (VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)? {
    func holds(_ candidate: (VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)) -> Bool {
      !cancelled && matchingPrivateKey(for: candidate.1) != nil && isCurrent(candidate.2)
    }
    guard let notificationCache else { return newestFirst.first(where: holds) }
    let candidates = newestFirst.compactMap { event, community, assertion in
      BuzzNotificationCacheScope(community: community).map {
        (candidate: (event, community, assertion), scope: $0)
      }
    }
    do {
      // Every community's history bounds the others, even one whose query failed, so a
      // community with nothing shown yet can't surface its old messages.
      return try notificationCache.claimFirstUnpresented(
        candidates.map { (event: $0.candidate.0, scope: $0.scope) },
        scopes: communities.compactMap(BuzzNotificationCacheScope.init(community:)),
        groupMentions: groupMentions,
        commit: { index, write in
          // Under the lock cancel() takes, so a cancel lands wholly before this
          // check, and nothing is written, or after the write.
          self.retryLock.lock()
          defer { self.retryLock.unlock() }
          guard holds(candidates[index].candidate) else { return false }
          try write()
          return true
        }
      ).map { candidates[$0].candidate }
    } catch {
      // Unusable storage must not hide new messages; it can only fail to dedupe them.
      NSLog("Notification dedupe unavailable: %@", String(describing: error))
      return candidates.first { holds($0.candidate) }?.candidate
    }
  }

  private func matchingPrivateKey(for community: PushLeaseCommunity) -> String? {
    guard let scope = BuzzNotificationCacheScope(community: community),
      loadCommunities().contains(where: { BuzzNotificationCacheScope(community: $0) == scope })
    else { return nil }
    return accountPrivateKey(for: community)
  }

  // Initial requests share the snapshot loaded by resolve. Asynchronous results
  // use matchingPrivateKey to check that the account and session are still current.
  private func accountPrivateKey(for community: PushLeaseCommunity) -> String? {
    guard let scope = BuzzNotificationCacheScope(community: community),
      let key = loadPrivateKey(community.id), scope.matchesAccountKey(key)
    else { return nil }
    return key
  }

  /// Reads `community`'s ordinary filters (each lease's, ten events each) and
  /// answers with the messages they select, the assertion used, and whether
  /// the relay answered.
  private func query(
    _ community: PushLeaseCommunity,
    completion: @escaping ([VerifiedNostrEvent], BuzzRelayAssertion?, Bool) -> Void
  ) {
    guard let privateKey = accountPrivateKey(for: community),
      community.pubkey?.isEmpty == false,
      !community.policies.isEmpty,
      let relayURL = community.relayURL,
      let url = URL(string: "/query", relativeTo: relayURL),
      let body = try? JSONSerialization.data(
        withJSONObject: community.policies.map { $0.filter.queryFilter(since: nil, limit: 10) }
      )
    else {
      completion([], nil, false)
      return
    }
    func select(_ events: [VerifiedNostrEvent]) -> [VerifiedNostrEvent] {
      Self.messages(
        events: events.filter { event in
          event.hasValidIDAndSignature()
            && community.policies.contains { PushLeaseMatcher.matches(event: event, policy: $0) }
        },
        community: community)
    }
    withFederatedIdentity(relayURL: relayURL, privateKey: privateKey) {
      (assertion, finish: @escaping (Result<Data, Error>, Bool) -> Void) in
      self.send(
        url: url, body: body, privateKey: privateKey, federatedIdentity: assertion?.header,
        session: self.session,
        canRetry: {
          self.matchingPrivateKey(for: community) == privateKey && self.isCurrent(assertion)
        }
      ) { result in
        guard case .failure(BuzzNotificationDownload.Failure.challenged) = result else {
          finish(result, false)
          return
        }
        finish(result, true)
      }
    } completion: { result, assertion in
      // Large older messages can fill the size limit before the newest one, so
      // an oversized read is read again in small pages.
      if case .failure(BuzzNotificationDownload.Failure.tooLarge) = result {
        self.smallPages(
          community, url: url, privateKey: privateKey, assertion: assertion, select: select
        ) { events in
          completion(select(events ?? []), assertion, events != nil)
        }
        return
      }
      guard let events = self.decode(result, community: community, assertion: assertion)
      else {
        completion([], assertion, false)
        return
      }
      completion(select(events), assertion, true)
    }
  }

  /// Events each lease asks for per page once its first read was over the size
  /// limit, and the most pages read then.
  static let smallPageSize = 3
  static let maximumSmallPages = 4

  /// `community`'s ordinary filters read again after an oversized first read, a
  /// few events each and newest first, a page at a time. The next page is read
  /// only while no message found can show (all already shown, say), at most
  /// `maximumSmallPages`, each lease past the last event it returned. Pages
  /// follow the relay's composite cursor, `until` with `before_id`: the relay
  /// orders newest first and equal times by ascending id, so the next page is
  /// older, or at that second past that id, and even a one-event page moves on.
  /// A page still over the limit is asked again with fewer events. Nil when the
  /// first page can't be read.
  private func smallPages(
    _ community: PushLeaseCommunity, url: URL, privateKey: String,
    assertion: BuzzRelayAssertion?, select: @escaping ([VerifiedNostrEvent]) -> [VerifiedNostrEvent],
    completion: @escaping ([VerifiedNostrEvent]?) -> Void
  ) {
    let scope = BuzzNotificationCacheScope(community: community)
    var found: [String: VerifiedNostrEvent] = [:]
    // Where each lease's next page starts, after the last event it returned; a
    // lease that came back short is done.
    var cursor: [Int: (until: Int, beforeID: String)?] = Dictionary(
      uniqueKeysWithValues: community.policies.indices.map { ($0, nil) })
    var limit = Self.smallPageSize
    var pages = 0
    func canShow(_ event: VerifiedNostrEvent) -> Bool {
      guard let notificationCache, let scope else { return true }
      return !notificationCache.isPresented(event, scope: scope)
    }
    func next() {
      let filters: [[String: Any]] = cursor.keys.sorted().map { index in
        var filter = community.policies[index].filter.queryFilter(since: nil, limit: limit)
        if let position = cursor[index] ?? nil {
          filter["until"] = position.until
          filter["before_id"] = position.beforeID
        }
        return filter
      }
      guard pages < Self.maximumSmallPages, !filters.isEmpty,
        stillValid(community, privateKey: privateKey, assertion: assertion),
        let body = try? JSONSerialization.data(withJSONObject: filters)
      else {
        completion(pages == 0 ? nil : Array(found.values))
        return
      }
      send(
        url: url, body: body, privateKey: privateKey, federatedIdentity: assertion?.header,
        session: session, canRetry: nil
      ) { result in
        if case .failure(BuzzNotificationDownload.Failure.tooLarge) = result, limit > 1 {
          limit = 1
          next()
          return
        }
        guard let page = self.decode(result, community: community, assertion: assertion) else {
          completion(pages == 0 ? nil : Array(found.values))
          return
        }
        pages += 1
        for event in page { found[event.id] = event }
        if select(page).contains(where: canShow) {
          completion(Array(found.values))
          return
        }
        for index in cursor.keys.sorted() {
          let position = cursor[index] ?? nil
          // The lease's own page, in the relay's order.
          let own = page.filter { event in
            community.policies[index].filter.matches(event)
              && position.map {
                event.createdAt < $0.until
                  || (event.createdAt == $0.until && event.id > $0.beforeID)
              } != false
          }.sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
          }
          guard own.count >= limit else {
            cursor.removeValue(forKey: index)
            continue
          }
          cursor[index] = (until: own[limit - 1].createdAt, beforeID: own[limit - 1].id)
        }
        next()
      }
    }
    next()
  }

  /// Longest the group mention reads may take, from the first. Each read is
  /// also short and not retried.
  static let groupReadSeconds: TimeInterval = 8
  static let groupRequestSeconds: TimeInterval = 4
  /// How long the relay keeps a wake deliverable after its message was sent
  /// (`EVENT_USEFUL_SECS` in its push runtime). No wake is for an older message.
  static let deliveryWindowSeconds = 3600

  /// The group mentions (see PushWakeGroups) of each community in `read`
  /// whose relay offers them and publishes its key, read in their own
  /// requests, all at once, under one deadline. A community whose reads fail
  /// or run out of time has none.
  private func groupMentions(
    _ read: [(PushLeaseCommunity, BuzzRelayAssertion?)],
    completion: @escaping ([(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)]) -> Void
  ) {
    let deadline = DispatchTime.now() + Self.groupReadSeconds
    let group = DispatchGroup()
    let lock = NSLock()
    var found: [(VerifiedNostrEvent, PushLeaseCommunity, BuzzRelayAssertion?)] = []
    for (community, assertion) in read {
      group.enter()
      groupMentions(community, assertion: assertion, deadline: deadline) { events in
        lock.lock()
        found += events.map { ($0, community, assertion) }
        lock.unlock()
        group.leave()
      }
    }
    group.notify(queue: .global(qos: .userInitiated)) { completion(found) }
  }

  private func groupMentions(
    _ community: PushLeaseCommunity, assertion: BuzzRelayAssertion?, deadline: DispatchTime,
    completion: @escaping ([VerifiedNostrEvent]) -> Void
  ) {
    guard community.relayMentionableGroups == true,
      let key = community.relayMetadataPubkey,
      let mine = community.pubkey?.lowercased(), !mine.isEmpty,
      let privateKey = matchingPrivateKey(for: community),
      let relayURL = community.relayURL,
      let url = URL(string: "/query", relativeTo: relayURL)
    else {
      completion([])
      return
    }
    let leases = community.policies.filter { PushWakeGroups.isMentionLease($0, mine: mine) }
    guard !leases.isEmpty else {
      completion([])
      return
    }
    // Group state counts only when the relay signed it.
    let authority = PushWakeGroupAuthority(key: key)
    let scope = BuzzNotificationCacheScope(community: community)
    func read(_ filters: [[String: Any]], then: @escaping ([VerifiedNostrEvent]?) -> Void) {
      let left = Double(deadline.uptimeNanoseconds) / 1e9
        - Double(DispatchTime.now().uptimeNanoseconds) / 1e9
      // Never signed with a key or assertion that is no longer current.
      guard left > 0.1, self.stillValid(community, privateKey: privateKey, assertion: assertion),
        let body = try? JSONSerialization.data(withJSONObject: filters)
      else {
        then(nil)
        return
      }
      send(
        url: url, body: body, privateKey: privateKey, federatedIdentity: assertion?.header,
        session: session, timeout: min(Self.groupRequestSeconds, left), canRetry: nil
      ) { result in
        then(self.decode(result, community: community, assertion: assertion))
      }
    }
    // The viewer's groups, from its join and leave notices.
    read([PushWakeGroups.noticeFilter(mine: mine)]) { notices in
      let joined = notices.map { PushWakeGroups(notices: $0, authority: authority) } ?? .none
      guard joined.hasCandidates else {
        completion([])
        return
      }
      // Which are mentionable, and each mention lease's messages naming them.
      read([joined.metadataFilter] + leases.map { joined.query(for: $0, limit: 50) }) { more in
        guard let more else {
          completion([])
          return
        }
        let groups = joined.withMetadata(more, authority: authority)
        // Group mentions keep their own start: no earlier than the relay keeps a wake
        // deliverable, the floor, or the newest group mention shown less the reorder
        // window. Other messages shown since don't move it.
        // The floor is when the app turned push on, if it said; a time ahead of
        // the clock counts for nothing.
        let now = Int(self.now().timeIntervalSince1970)
        let oldest = max(
          now - Self.deliveryWindowSeconds,
          scope.flatMap {
            self.notificationCache?.groupStart(scope: $0, enabledAt: community.pushEnabledAt)
          } ?? community.pushEnabledAt.flatMap { $0 <= now ? $0 : nil } ?? .min)
        let candidates = Self.messages(
          events: more.filter { event in
            event.createdAt >= oldest
              && leases.contains { groups.matches(event: event, policy: $0) }
          }, community: community
        ).filter { event in
          // A message already shown needs no rosters read again.
          event.hasValidIDAndSignature()
            && !(scope.map { self.notificationCache?.isPresented(event, scope: $0) } == true)
        }
        guard !candidates.isEmpty else {
          completion([])
          return
        }
        // Who each reaches, from the named groups' newest metadata and rosters.
        read(PushWakeGroups.reachFilters(PushWakeGroups.mentionedGroups(candidates))) { records in
          guard let records else {
            completion([])
            return
          }
          let reach = PushWakeGroups.reach(records, authority: authority)
          completion(
            candidates.filter { event in
              leases.contains { lease in
                groups.matches(event: event, policy: lease)
                  && groups.verdict(event, policy: lease, reach: reach, mine: mine) == .notify
              }
            })
        }
      }
    }
  }

  /// The response as events, when the account and its assertion are still current
  /// and the relay answered with success within the size limit.
  private func decode(
    _ result: Result<Data, Error>, community: PushLeaseCommunity,
    assertion: BuzzRelayAssertion?
  ) -> [VerifiedNostrEvent]? {
    guard matchingPrivateKey(for: community) != nil, isCurrent(assertion),
      case .success(let data) = result
    else { return nil }
    return try? JSONDecoder().decode([VerifiedNostrEvent].self, from: data)
  }

  /// Runs `attempt` with the relay's NIP-FI assertion, if any. A hosted relay is tried without
  /// one first; only if it challenges does the extension ask Builderlab, then retry once.
  private func withFederatedIdentity<Output>(
    relayURL: URL, privateKey: String,
    attempt: @escaping (BuzzRelayAssertion?, @escaping (Output, Bool) -> Void) -> Void,
    completion: @escaping (Output, BuzzRelayAssertion?) -> Void
  ) {
    federatedIdentity(relayURL: relayURL, privateKey: privateKey) { assertion in
      attempt(assertion) { output, challenged in
        guard challenged, assertion == nil, let assertionIssuer = self.assertionIssuer else {
          completion(output, assertion)
          return
        }
        assertionIssuer.header(relayURL: relayURL, privateKeyHex: privateKey, challenged: true) {
          answer in
          guard let answer else {
            completion(output, nil)
            return
          }
          attempt(answer) { output, _ in completion(output, answer) }
        }
      }
    }
  }

  /// The NIP-FI assertion an organization relay requires, or nil for any other relay.
  private func federatedIdentity(
    relayURL: URL, privateKey: String, completion: @escaping (BuzzRelayAssertion?) -> Void
  ) {
    guard let assertionIssuer else {
      completion(nil)
      return
    }
    assertionIssuer.header(relayURL: relayURL, privateKeyHex: privateKey, completion: completion)
  }

  /// Whether the organization session behind the resolved message, if any, is still the shared
  /// one. The extension checks this again before delivering, as it does the account scope.
  public func isStillAuthorized() -> Bool {
    assertionLock.lock()
    let assertion = resolvedAssertion
    assertionLock.unlock()
    return isCurrent(assertion)
  }

  /// Responses fetched with an assertion are accepted only while its organization session lasts.
  private func isCurrent(_ assertion: BuzzRelayAssertion?) -> Bool {
    guard let assertion else { return true }
    return assertionIssuer?.isCurrent(assertion) ?? false
  }

  public func cancel() {
    retryLock.lock()
    isCancelled = true
    let sessions = retrySessions
    retrySessions = []
    retryLock.unlock()
    sessions.forEach { $0.invalidateAndCancel() }
  }

  /// Sends one signed `/query`, reading at most `maximumQueryResponseBytes`; a larger,
  /// non-2xx or challenged response fails. A timeout or dropped connection is retried once
  /// on a new session, because the failed attempt may have used a pooled connection that
  /// went stale when the network path changed. Each attempt is signed afresh so the relay's
  /// NIP-98 replay guard accepts it. `canRetry` rechecks the account first; nil means no retry.
  private func send(
    url: URL, body: Data, privateKey: String, federatedIdentity: String?, session: URLSession,
    timeout: TimeInterval = 8,
    canRetry: (() -> Bool)?,
    completion: @escaping (Result<Data, Error>) -> Void
  ) {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = body
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    guard
      let auth = try? NostrHTTPAuth.authorizationHeader(
        url: url, method: "POST", body: body, privateKeyHex: privateKey
      )
    else {
      completion(.failure(URLError(.userAuthenticationRequired)))
      return
    }
    request.setValue(auth, forHTTPHeaderField: "Authorization")
    if let federatedIdentity {
      request.setValue(federatedIdentity, forHTTPHeaderField: "Nostr-Federated-Identity")
    }
    // The transfer refuses redirects for a signed request, which would otherwise forward
    // its proof and federated identity header to the target.
    BuzzNotificationDownload.start(
      request: request, session: session, maximumBytes: Self.maximumQueryResponseBytes
    ) { result in
      guard case .failure(let error as URLError) = result,
        [.timedOut, .networkConnectionLost].contains(error.code), canRetry?() == true
      else {
        completion(result)
        return
      }
      // Creating the retry under the lock means cancel() either stops it or sees its session.
      self.retryLock.lock()
      guard !self.isCancelled else {
        self.retryLock.unlock()
        completion(result)
        return
      }
      defer { self.retryLock.unlock() }
      let retrySession = self.makeRetrySession()
      self.retrySessions.append(retrySession)
      self.send(
        url: url, body: body, privateKey: privateKey, federatedIdentity: federatedIdentity,
        session: retrySession, canRetry: nil
      ) { result in
        retrySession.finishTasksAndInvalidate()
        completion(result)
      }
    }
  }

  private func resolvePresentation(
    event: VerifiedNostrEvent,
    community: PushLeaseCommunity,
    completion: @escaping (BuzzPushResolution?) -> Void
  ) {
    guard matchingPrivateKey(for: community) != nil else {
      completion(nil)
      return
    }
    if let notificationCache {
      guard let scope = BuzzNotificationCacheScope(community: community) else {
        completion(nil)
        return
      }
      let operation = BuzzNotificationEnrichmentOperation(
        event: event, community: community, scope: scope, cache: notificationCache,
        avatarLoader: avatarLoader, now: now,
        isCurrent: { [self] in
          matchingPrivateKey(for: community) != nil && isStillAuthorized()
        },
        refresh: { [self] profile, channel, done in
          refreshPresentation(event: event, community: community,
            refreshProfile: profile, refreshChannel: channel, completion: done)
        }, completion: completion)
      operation.start()
      return
    }
    // Without extension storage, keep the verified message but omit enrichment.
    completion(Self.makeResolution(event: event, community: community, profile: nil, channel: nil))
  }

  private func refreshPresentation(
    event: VerifiedNostrEvent, community: PushLeaseCommunity,
    refreshProfile: Bool, refreshChannel: Bool,
    completion: @escaping (BuzzNotificationEnrichmentOperation.RefreshResult) -> Void
  ) {
    // A full channel roster can be much larger than a profile. Keep these
    // transfers independent so its size or latency cannot hide the sender.
    if refreshProfile {
      queryPresentation(
        filters: [["kinds": [0], "authors": [event.pubkey.lowercased()], "limit": 1]],
        community: community
      ) { events in
        completion(.profile(Self.newest(events.filter {
          $0.kind == 0 && $0.pubkey.lowercased() == event.pubkey.lowercased()
        })))
      }
    }
    if refreshChannel {
      guard let channelID = Self.tagValue("h", in: event),
        let authority = community.relayMetadataPubkey?.lowercased()
      else {
        completion(.channel(nil, nil))
        return
      }
      let group = DispatchGroup()
      let lock = NSLock()
      var records: [Int: VerifiedNostrEvent] = [:]
      for kind in [39000, 39002] {
        group.enter()
        queryPresentation(filters: [[
          "kinds": [kind], "authors": [authority], "#d": [channelID], "limit": 1,
        ]], community: community) { events in
          let record = Self.newest(events.filter {
            $0.kind == kind && $0.pubkey.lowercased() == authority
              && Self.tagValue("d", in: $0) == channelID
          })
          lock.lock()
          records[kind] = record
          lock.unlock()
          group.leave()
        }
      }
      group.notify(queue: .global(qos: .utility)) {
        completion(.channel(records[39000], records[39002]))
      }
    }
  }

  private func queryPresentation(
    filters: [[String: Any]], community: PushLeaseCommunity,
    completion: @escaping ([VerifiedNostrEvent]) -> Void
  ) {
    guard let privateKey = matchingPrivateKey(for: community),
      let relayURL = community.relayURL,
      let url = URL(string: "/query", relativeTo: relayURL),
      let body = try? JSONSerialization.data(withJSONObject: filters)
    else {
      completion([])
      return
    }
    withFederatedIdentity(relayURL: relayURL, privateKey: privateKey) {
      (assertion, finish: @escaping (Result<Data, Error>?, Bool) -> Void) in
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      guard let auth = try? NostrHTTPAuth.authorizationHeader(
        url: url, method: "POST", body: body, privateKeyHex: privateKey)
      else {
        finish(nil, false)
        return
      }
      request.setValue(auth, forHTTPHeaderField: "Authorization")
      if let assertion {
        request.setValue(assertion.header, forHTTPHeaderField: "Nostr-Federated-Identity")
      }
      BuzzNotificationDownload.start(
        request: request, configuration: self.session.configuration,
        maximumBytes: Self.maximumPresentationResponseBytes
      ) { result in
        guard case .failure(BuzzNotificationDownload.Failure.challenged) = result else {
          finish(result, false)
          return
        }
        finish(result, true)
      }
    } completion: { result, assertion in
      guard self.matchingPrivateKey(for: community) != nil, self.isCurrent(assertion),
        case .success(let data)? = result,
        let events = try? JSONDecoder().decode([VerifiedNostrEvent].self, from: data)
      else {
        completion([])
        return
      }
      completion(events.filter { $0.hasValidIDAndSignature() })
    }
  }

  static func decodeResolution(
    events: [VerifiedNostrEvent], community: PushLeaseCommunity
  ) -> (BuzzPushResolution, VerifiedNostrEvent)? {
    let event = newestMessage(events: events, community: community)
    guard let event else { return nil }
    guard
      let resolution = makeResolution(
        event: event,
        community: community,
        profile: nil,
        channel: nil
      )
    else { return nil }
    return (resolution, event)
  }

  private static func newestMessage(
    events: [VerifiedNostrEvent],
    community: PushLeaseCommunity
  ) -> VerifiedNostrEvent? {
    messages(events: events, community: community).first
  }

  /// Messages from others that a notification can show, newest first.
  private static func messages(
    events: [VerifiedNostrEvent],
    community: PushLeaseCommunity
  ) -> [VerifiedNostrEvent] {
    guard let mine = community.pubkey?.lowercased() else { return [] }
    return events.filter {
      $0.pubkey.lowercased() != mine && [9, 40002, 45001, 45003].contains($0.kind)
    }.sorted {
      $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
    }
  }

  static func makeResolution(
    event: VerifiedNostrEvent,
    community: PushLeaseCommunity,
    profile: BuzzPushCachedProfile?,
    channel: BuzzPushCachedChannel?
  ) -> BuzzPushResolution? {
    let body = previewBody(event.content)
    guard !body.isEmpty else { return nil }
    let channelID = tagValue("h", in: event)
    let conversationIdentifier = channelID.map {
      BuzzPushPresentationIdentity.conversation(communityID: community.id, channelID: $0)
    }
    let conversation = channel.flatMap {
      communicationConversation(event: event, community: community, channel: $0)
    }
    return BuzzPushResolution(
      title: profile?.displayName ?? "",
      body: body,
      subtitle: channel.flatMap {
        channelDisplayName(channel: $0, currentUser: community.pubkey?.lowercased())
      },
      threadIdentifier: channelID.map {
        BuzzPushPresentationIdentity.notificationThread(communityID: community.id, channelID: $0)
      } ?? community.id,
      navigationTarget: channelID.map {
        BuzzPushNavigationTarget(
          eventID: event.id,
          communityID: community.id,
          channelID: $0,
          threadRootID: BuzzPushNavigationTarget.threadRootID(in: event.tags)
        )
      },
      senderPubkey: event.pubkey.lowercased(),
      senderAvatarPNG: profile?.avatarPNG,
      conversationIdentifier: conversationIdentifier,
      conversationDisplayName: conversation?.displayName,
      conversationRecipientCount: conversation?.recipientCount,
      replyContext: channelID == nil
        ? nil
        : community.pubkey.flatMap {
          BuzzNotificationReplyContext.make(
            for: event, recipientPubkey: $0, inSolo: channel?.isSolo)
        },
      notificationScope: BuzzNotificationCacheScope(community: community)
    )
  }

  static func ephemeralChannel(
    metadataEvent: VerifiedNostrEvent?,
    membershipEvent: VerifiedNostrEvent?,
    cached: BuzzPushCachedChannel?,
    communityID: String,
    relayOrigin: String,
    relayMetadataPubkey: String,
    cachedAt: Int
  ) -> BuzzPushCachedChannel? {
    guard metadataEvent != nil || cached != nil else { return nil }
    let channelID = metadataEvent.flatMap { tagValue("d", in: $0) } ?? cached?.channelID
    guard let channelID, !channelID.isEmpty,
      let eventID = metadataEvent?.id ?? cached?.eventID,
      let eventCreatedAt = metadataEvent?.createdAt ?? cached?.eventCreatedAt,
      let metadataCachedAt = metadataEvent == nil ? cached?.cachedAt : cachedAt
    else { return nil }
    let membership = membershipEvent.flatMap {
      BuzzPushPresentationCacheStore.normalizedChannelMembership(
        $0,
        communityID: communityID,
        channelID: channelID
      )
    }
    let acceptedMembershipEvent = membership == nil ? nil : membershipEvent
    return BuzzPushCachedChannel(
      communityID: communityID,
      relayOrigin: relayOrigin,
      channelID: channelID,
      relayMetadataPubkey: relayMetadataPubkey,
      displayName: metadataEvent.map {
        BuzzPushPresentationCacheStore.normalizedDisplayName(tagValue("name", in: $0))
      } ?? cached?.displayName,
      channelType: metadataEvent.map {
        BuzzPushPresentationCacheStore.normalizedChannelType(tagValue("t", in: $0))
      } ?? cached?.channelType,
      isSolo: metadataEvent.map {
        BuzzPushPresentationCacheStore.isSoloChannel($0)
      } ?? cached?.isSolo,
      creatorPubkey: metadataEvent.map {
        BuzzPushPresentationCacheStore.normalizedCreator($0)
      } ?? cached?.creatorPubkey,
      memberCount: membership?.count ?? cached?.memberCount,
      memberDigests: membership?.digests ?? cached?.memberDigests,
      membershipEventID: acceptedMembershipEvent?.id ?? cached?.membershipEventID,
      membershipEventCreatedAt: acceptedMembershipEvent?.createdAt
        ?? cached?.membershipEventCreatedAt,
      membershipCachedAt: acceptedMembershipEvent == nil
        ? cached?.membershipCachedAt : cachedAt,
      eventID: eventID,
      eventCreatedAt: eventCreatedAt,
      cachedAt: metadataCachedAt
    )
  }

  private static func communicationConversation(
    event: VerifiedNostrEvent,
    community: PushLeaseCommunity,
    channel: BuzzPushCachedChannel
  ) -> (displayName: String?, recipientCount: Int)? {
    guard let currentUser = community.pubkey?.lowercased(),
      let memberCount = channel.memberCount,
      let memberDigests = channel.memberDigests,
      memberDigests.count == memberCount
    else { return nil }
    let currentUserDigest = BuzzPushPresentationIdentity.channelMember(
      communityID: community.id,
      channelID: channel.channelID,
      pubkey: currentUser
    )
    guard memberDigests.contains(currentUserDigest) else { return nil }
    let senderDigest = BuzzPushPresentationIdentity.channelMember(
      communityID: community.id,
      channelID: channel.channelID,
      pubkey: event.pubkey
    )
    let senderIsMember = memberDigests.contains(senderDigest)
    let recipientCount = memberCount - (senderIsMember ? 1 : 0)
    guard recipientCount > 0 else { return nil }

    if channel.channelType == "dm" {
      guard memberCount == 2, senderIsMember else { return nil }
      return (nil, recipientCount)
    }
    guard let displayName = channelDisplayName(channel: channel, currentUser: currentUser)
    else { return nil }
    return (displayName, recipientCount)
  }

  /// The conversation name shown with a channel message: `#name` for team
  /// channels and forums, the bare name for your own Solo chats, and `nil`
  /// for DMs and unrecognized channel types.
  private static func channelDisplayName(
    channel: BuzzPushCachedChannel,
    currentUser: String?
  ) -> String? {
    guard let channelType = channel.channelType,
      ["stream", "forum"].contains(channelType),
      let displayName = channel.displayName
    else { return nil }
    // Your own Solo chats are personal conversations, not channels, so they
    // get no `#`. Like the app (`Channel.isPersonalChat`), someone else's
    // Solo chat you belong to stays an ordinary channel.
    if channel.isSolo == true, channel.creatorPubkey == currentUser {
      return displayName
    }
    return displayName.hasPrefix("#") ? displayName : "#\(displayName)"
  }

  private static func newest(_ events: [VerifiedNostrEvent]) -> VerifiedNostrEvent? {
    events.sorted {
      $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
    }.first
  }

  static func tagValue(_ name: String, in event: VerifiedNostrEvent) -> String? {
    event.tags.first { $0.count >= 2 && $0[0] == name }?[1]
  }

  /// Longest body iOS shows, in UTF-16 code units, even when a notification
  /// is expanded. It cuts longer bodies without an ellipsis, so we stop one
  /// unit short and add our own. See docs/adr/0002-notification-message-text.md.
  static let previewBodyLimit = 256

  /// Most of a message's content, in UTF-16 code units, that the body is
  /// built from. The regexes below can take quadratic time on unclosed
  /// markup, and content can be up to 256 KB, so a long message is cut
  /// first. This only changes the result when stripped markup and
  /// whitespace in the prefix exceed about 3.8K units.
  static let previewInputLimit = 4096

  /// A fenced span on one line, a fenced code block, or an inline code span.
  /// A block's opening line (a fence of three or more backticks, then an
  /// optional language) is dropped, and the block closes only at a fence at
  /// least as long that ends its line, so backticks inside the code (a "```"
  /// string literal) don't end it. A fence with no closing fence runs to the
  /// end of the text, as in CommonMark, which also covers a block cut by
  /// `previewInputLimit`. Group 2 is the block's fence; the others hold code.
  private static let previewCode = try! NSRegularExpression(
    pattern: #"```([^\n]*?)(?:```|\z)|(`{3,})[^\n]*\n([\s\S]*?)(?:\n?\2`*[ \t]*(?=\n|\z)|\z)|`([^`\n]*)`"#)

  /// Stands in for a code span while the prose rules run over the whole
  /// text, so a link label or a bold run can contain code. Private-use
  /// characters, removed from the content first, so they can't collide.
  private static let previewCodeOpen = "\u{E000}"
  private static let previewCodeClose = "\u{E001}"
  private static let previewCodePlaceholder = try! NSRegularExpression(
    pattern: "\u{E000}([0-9]+)\u{E001}")

  /// Plain-text notification body for a Markdown message. Code and URLs
  /// stay as written, line breaks are kept, and the Markdown syntax for code,
  /// links, images, bold and strikethrough is removed and runs of spaces are
  /// collapsed outside code.
  static func previewBody(_ content: String) -> String {
    var input = content
    let cut = input.utf16.count > previewInputLimit
    if cut {
      var units = 0
      input = String(input.prefix { character in
        units += character.utf16.count
        return units <= previewInputLimit
      })
    }
    input = input
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: previewCodeOpen, with: "")
      .replacingOccurrences(of: previewCodeClose, with: "")
    // Work in UTF-16 ranges: a match may start or end inside a grapheme
    // cluster (a combining mark after a backtick), where String indices
    // don't exist.
    let text = input as NSString
    var codes: [String] = []
    var prose = ""
    var position = 0
    for match in previewCode.matches(in: input, range: NSRange(location: 0, length: text.length)) {
      prose += text.substring(with: NSRange(location: position, length: match.range.location - position))
      let body = [1, 3, 4].map(match.range(at:)).first { $0.location != NSNotFound }!
      prose += previewCodeOpen + String(codes.count) + previewCodeClose
      codes.append(text.substring(with: body))
      position = NSMaxRange(match.range)
    }
    prose += text.substring(from: position)
    let stripped = previewProse(prose) as NSString
    var result = ""
    position = 0
    for match in previewCodePlaceholder.matches(
      in: stripped as String, range: NSRange(location: 0, length: stripped.length))
    {
      result += stripped.substring(with: NSRange(location: position, length: match.range.location - position))
      result += codes[Int(stripped.substring(with: match.range(at: 1)))!]
      position = NSMaxRange(match.range)
    }
    result += stripped.substring(from: position)
    result = result.replacingOccurrences(
      of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
    result = result.replacingOccurrences(
      of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard cut || result.utf16.count > previewBodyLimit else { return result }
    var kept = ""
    var units = 0
    for character in result {
      units += character.utf16.count
      guard units < previewBodyLimit else { break }
      kept.append(character)
    }
    return kept.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
  }

  private static func previewProse(_ prose: String) -> String {
    prose
      .replacingOccurrences(
        of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
      .replacingOccurrences(
        of: #"(\*\*|~~)(\S(?:.*?\S)??)\1"#, with: "$2", options: .regularExpression)
      .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
  }

  /// Compact sender label for unnamed senders: the first 8 and last 4
  /// characters of the sender's full npub, matching the compact npub shape
  /// used across Buzz. A key that cannot be encoded as an npub falls back to
  /// the neutral "Someone" identity so malformed payloads leak no key
  /// material while the notification keeps a useful title.
  static func shortPubkey(_ pubkey: String) -> String {
    guard let npub = Bech32.canonicalNpub(from: pubkey) else { return "Someone" }
    return npub.count > 12
      ? String(npub.prefix(8)) + "…" + String(npub.suffix(4)) : npub
  }

  private func loadCommunities() -> [PushLeaseCommunity] {
    guard let data = loadCommunitiesData(),
      let decoded = try? JSONDecoder().decode(PushLeaseSnapshot.self, from: data)
    else { return [] }
    return decoded.communities
  }
}

extension PushLeaseCommunity {
  var relayURL: URL? {
    guard var components = URLComponents(string: relayUrl),
      components.host?.isEmpty == false,
      components.user == nil,
      components.password == nil,
      components.query == nil,
      components.fragment == nil,
      components.path.isEmpty || components.path == "/"
    else { return nil }
    components.scheme =
      switch components.scheme?.lowercased() {
      case "wss": "https"
      case "ws": "http"
      case "https": "https"
      case "http": "http"
      default: nil
      }
    components.path = ""
    return components.url
  }
}
