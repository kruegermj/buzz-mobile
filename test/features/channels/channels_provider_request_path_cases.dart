part of 'channels_provider_test.dart';

void _requestPathCases() {
  test('DM hydration overlaps history and shares admitted profiles', () async {
    final session = _RequestPathSession();
    final profilesGate = session.profilesGate = Completer<void>();
    final latestGate = session.latestGate = Completer<void>();
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    final load = container.read(channelsProvider.future);

    await _settle();
    expect(session.profileRequests, 1);
    expect(session.latestRequests, 1);
    expect(container.read(channelsProvider).hasValue, isFalse);
    final cacheReady = Completer<void>();
    final cacheSubscription = container.listen(userCacheProvider, (_, next) {
      if (next.containsKey('alice') && !cacheReady.isCompleted) {
        cacheReady.complete();
      }
    });
    addTearDown(cacheSubscription.close);
    profilesGate.complete();
    await cacheReady.future;
    expect(container.read(channelsProvider).hasValue, isFalse);
    latestGate.complete();

    final channel = (await load).single;
    expect(channel.displayLabel(currentPubkey: 'me'), 'Alice');
    expect(channel.memberCount, 2);
    expect(channel.lastMessageAt?.millisecondsSinceEpoch, 50000);
    expect(
      container.read(userCacheProvider)['alice']?.avatarUrl,
      'https://example.com/alice.png',
    );
    expect(
      await container.read(userCacheProvider.notifier).preload(['alice']),
      isTrue,
    );
    expect(session.profileRequests, 1);

    // Full refreshes discover relay-side profile changes without another
    // surface injecting a live cache event. Blank names retain the fallback.
    session.profiles = [
      _requestProfile(
        'alice',
        name: ' ',
        handle: ' alice@example.com ',
        createdAt: 2,
      ),
    ];
    // Ordinary reconnects stay metadata-only and reuse the admitted profile.
    session.setStatus(SessionStatus.disconnected);
    await _settle();
    session.setStatus(SessionStatus.connected);
    await _settle();
    expect(session.profileRequests, 1);
    expect(
      container
          .read(channelsProvider)
          .requireValue
          .single
          .displayLabel(currentPubkey: 'me'),
      'Alice',
    );
    await container.read(channelsProvider.notifier).refresh();
    expect(
      container
          .read(channelsProvider)
          .requireValue
          .single
          .displayLabel(currentPubkey: 'me'),
      'alice@example.com',
    );
    expect(session.profileRequests, 2);
    expect(
      container.read(userCacheProvider)['alice']?.nip05Handle?.trim(),
      'alice@example.com',
    );
    session.profiles = [
      _requestProfile('alice', name: ' ', handle: ' ', createdAt: 3),
    ];
    await container.read(channelsProvider.notifier).refresh();
    expect(
      container
          .read(channelsProvider)
          .requireValue
          .single
          .displayLabel(currentPubkey: 'me'),
      'Unknown identity',
    );
    expect(session.profileRequests, 3);
  });

  test(
    'late DM profiles cannot enter the destination cache or channel list',
    () async {
      final session = _RequestPathSession();
      final profilesGate = session.profilesGate = Completer<void>();
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      final oldLoad = container.read(channelsProvider.future);
      await _settle();
      expect(session.profileRequests, 1);

      session.profiles = [_requestProfile('alice', name: 'Destination Alice')];
      container
          .read(relayConfigProvider.notifier)
          .update(baseUrl: 'https://destination.example');
      final destination = await container.read(channelsProvider.future);
      expect(
        destination.single.displayLabel(currentPubkey: 'me'),
        'Destination Alice',
      );
      profilesGate.complete();
      await oldLoad;
      await _settle();
      expect(
        container.read(userCacheProvider)['alice']?.displayName,
        'Destination Alice',
      );
      expect(
        container
            .read(channelsProvider)
            .requireValue
            .single
            .displayLabel(currentPubkey: 'me'),
        'Destination Alice',
      );
    },
  );

  test(
    'DM profile failures propagate while concurrent history is pending',
    () async {
      final failure = StateError('profile request failed');
      final session = _RequestPathSession()..profileFailure = failure;
      final latestGate = session.latestGate = Completer<void>();
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      await expectLater(
        container.read(channelsProvider.future),
        throwsA(same(failure)),
      );
      expect(session.latestRequests, 1);
      latestGate.complete();
      await _settle();
      expect(container.read(channelsProvider).error, same(failure));
    },
  );

  // The rosters are parsed a slice at a time while the list's other reads
  // are in flight, and the list is still published once, whole.
  test('latest discovered roster owns Huddle filtering, member counts and '
      'the roster cache, parsed in one go or in slices', () async {
    final configuredSlice = debugRosterSlice;
    final configuredPause = debugRosterPause;
    addTearDown(() {
      debugRosterSlice = configuredSlice;
      debugRosterPause = configuredPause;
    });
    const dm = _channelD;
    NostrEvent roster(
      String channel,
      List<List<String>> tags, {
      int createdAt = 2,
      String? id,
    }) => _relaySigned(
      NostrEvent(
        id: id ?? 'roster-$channel',
        pubkey: _relayKey,
        createdAt: createdAt,
        kind: 39002,
        tags: [
          ['d', channel],
          ...tags,
        ],
        content: '',
        sig: 'sig',
      ),
    );
    _FakeRelaySession newSession() => _FakeRelaySession(
      memberships: [
        // A key in two cases is one member. Tags that name no member, or
        // are not member tags, count for nothing.
        roster(_channelA, const [
          ['p', 'me', '', 'owner'],
          ['p', 'alice'],
          ['x', 'not-a-member'],
          ['p', 'ALICE', 'wss://relay.example'],
          ['p'],
          ['p', 'helper', '', 'bot'],
        ], id: 'new-a'),
        _membership(
          _channelB,
          'me',
          ownerPubkey: 'me',
          createdAt: 2,
          eventId: 'new-b',
        ),
        _membership(_channelA, 'me', eventId: 'old-a'),
        _membership(_channelB, 'me', ownerPubkey: 'imposter', eventId: 'old-b'),
        roster(dm, const [
          ['p', 'me'],
          ['p', 'bob'],
        ], createdAt: 3),
      ],
      metadata: [
        _meta(id: _channelA, name: 'General'),
        _meta(id: _channelB, name: 'Huddle', visibility: 'private'),
        _meta(id: dm, name: 'DM', channelType: 'dm', visibility: 'private'),
      ],
      huddleStarts: [
        _huddleStart(pubkey: 'me', parent: _channelA, backing: _channelB),
      ],
    );
    // What a list read leaves: the published lists, and each roster.
    Future<({List<String> published, Map<String, List<String>> rosters})>
    outcome(_FakeRelaySession session, {bool Function()? during}) async {
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      final published = <String>[];
      container.listen(channelsProvider, (_, next) {
        if (next.asData?.value case final channels?) {
          published.add(
            jsonEncode([for (final channel in channels) channel.toJson()]),
          );
        }
      });
      // Nothing of a read shows while its rosters are being parsed.
      bool nothingShown() =>
          published.isEmpty &&
          container
              .read(channelsProvider.notifier)
              .cachedMembersForChannel(_channelA)
              .isEmpty;
      if (during != null) {
        debugRosterPause = () async {
          expect(nothingShown(), isTrue);
          expect(during(), isTrue);
          await Future<void>.delayed(Duration.zero);
          expect(nothingShown(), isTrue);
        };
      }
      await container.read(channelsProvider.future);
      await _settle();
      final notifier = container.read(channelsProvider.notifier);
      return (
        published: published,
        rosters: {
          for (final channel in [_channelA, _channelB, dm])
            channel: [
              for (final member in notifier.cachedMembersForChannel(channel))
                '${member.pubkey} ${member.role} '
                    '${member.joinedAt.millisecondsSinceEpoch} '
                    '${member.joinedAt.isUtc}',
            ],
        },
      );
    }

    final whole = await outcome(newSession());
    expect(whole.published, hasLength(1));
    final channels = (jsonDecode(whole.published.single) as List)
        .cast<Map<String, dynamic>>();
    expect(
      [for (final channel in channels) channel['id']],
      [_channelA, dm],
      reason: 'the Huddle room its newest roster owns is not listed',
    );
    expect([for (final channel in channels) channel['member_count']], [3, 2]);
    expect(whole.rosters, {
      _channelA: [
        'me owner 2000 true',
        'alice member 2000 true',
        'ALICE member 2000 true',
        'helper bot 2000 true',
      ],
      _channelB: ['me owner 2000 true'],
      dm: ['me member 3000 true', 'bob member 3000 true'],
    });

    // The three rosters kept hold twelve tags. A slice of one tag pauses
    // before every tag but the first.
    for (final slice in [1, 4]) {
      debugRosterSlice = slice;
      var pauses = 0;
      final sliced = await outcome(
        newSession(),
        during: () {
          pauses++;
          return true;
        },
      );
      debugRosterPause = configuredPause;
      expect(pauses, slice == 1 ? 11 : 2, reason: 'slice of $slice');
      expect(sliced.published, whole.published, reason: 'slice of $slice');
      expect(sliced.rosters, whole.rosters, reason: 'slice of $slice');
    }

    // A read retired while its rosters are being parsed installs nothing
    // and parses no further.
    debugRosterSlice = configuredSlice;
    final session = newSession();
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    await container.read(channelsProvider.future);
    final notifier = container.read(channelsProvider.notifier);
    debugRosterSlice = 1;
    final held = Completer<void>();
    final release = Completer<void>();
    var pauses = 0;
    debugRosterPause = () {
      pauses++;
      // The older read's first pause is held. The newer read's pass.
      if (held.isCompleted) return Future<void>.delayed(Duration.zero);
      held.complete();
      return release.future;
    };
    final older = notifier.refresh();
    await held.future;
    session.memberships = [
      roster(_channelC, const [
        ['p', 'me'],
        ['p', 'carol'],
      ]),
    ];
    session.metadata = [_meta(id: _channelC, name: 'Later')];
    await notifier.refresh();
    expect(pauses, 3, reason: 'the newer read pauses before two of its tags');
    release.complete();
    await older;
    await _settle();
    expect(pauses, 3, reason: 'a retired read went on parsing its rosters');
    expect(container.read(channelsProvider).requireValue.map((c) => c.id), [
      _channelC,
    ], reason: 'a retired read installed its own channel list');
    expect(notifier.cachedMembersForChannel(_channelA), isEmpty);
    expect(notifier.cachedMembersForChannel(_channelC).map((m) => m.pubkey), [
      'me',
      'carol',
    ]);
  });

  // The rosters are parsed only while the reads that follow the membership
  // list are in flight: those reads go out first, and once one fails the
  // parse stops at its next pause.
  test('a failed read sends its reads before parsing and then stops '
      'parsing its rosters', () async {
    final configuredSlice = debugRosterSlice;
    final configuredPause = debugRosterPause;
    addTearDown(() {
      debugRosterSlice = configuredSlice;
      debugRosterPause = configuredPause;
    });
    final session = _FakeRelaySession(
      memberships: [
        _membership(_channelA, 'me', additionalPubkey: 'alice'),
        _membership(_channelB, 'me', additionalPubkey: 'bob'),
      ],
      metadata: [
        _meta(id: _channelA, name: 'General'),
        _meta(id: _channelB, name: 'Random'),
      ],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    final notifier = container.read(channelsProvider.notifier);
    await container.read(channelsProvider.future);

    debugRosterSlice = 1;
    final held = Completer<void>();
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    var pauses = 0;
    late final List<bool> sentAtFirstPause;
    debugRosterPause = () {
      pauses++;
      if (held.isCompleted) return Future<void>.delayed(Duration.zero);
      sentAtFirstPause = [
        session._claimedMemberMetadata != null,
        session._claimedHiddenDm != null,
        session._claimedHuddleStarts != null,
      ];
      held.complete();
      return release.future;
    };
    session
      ..pauseNextMemberMetadataQuery()
      ..pauseNextHiddenDmQuery()
      ..pauseNextHuddleStartQuery()
      ..failClaimedMemberMetadataQuery = true;
    final failed = expectLater(
      notifier.fetchFresh(),
      throwsA(isA<Exception>()),
    );
    await held.future;
    expect(sentAtFirstPause, [true, true, true]);
    session
      ..resumePausedMemberMetadataQuery()
      ..resumePausedHiddenDmQuery()
      ..resumePausedHuddleStartQuery();
    await failed;
    release.complete();
    await _settle();
    expect(pauses, 1, reason: 'a failed read went on parsing its rosters');
  });

  // A post that arrives after the latest-message reply, while the refresh
  // has not yet installed its list, keeps its time and its place in Recent.
  test('a live post during a refresh keeps its time in Recent', () async {
    final configuredSlice = debugRosterSlice;
    addTearDown(() => debugRosterSlice = configuredSlice);
    final ids = [_channelA, _channelB, _channelC];
    final session = _LiveAfterLatestSession(
      memberships: [for (final id in ids) _membership(id, 'me')],
      // Named last, so without its post the channel sorts last.
      metadata: [
        for (final id in ids)
          _meta(id: id, name: id == _channelA ? 'Zulu' : 'Alpha $id'),
      ],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    final notifier = container.read(channelsProvider.notifier);
    await container.read(channelsProvider.future);
    await notifier.waitForUnreadCatchUp();

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final post = _signedPost(
      now,
      key: _aliceKey,
      tags: const [
        ['p', 'me'],
      ],
    );
    session.memberships = [
      for (final id in ids)
        _relaySigned(
          NostrEvent(
            id: 'roster-$id',
            pubkey: _relayKey,
            createdAt: now,
            kind: 39002,
            tags: [
              ['d', id],
              ['p', 'me'],
              ['p', 'alice'],
              ['p', 'bob'],
            ],
            content: '',
            sig: 'sig',
          ),
        ),
    ];
    debugRosterSlice = 1;
    List<String> recent() => [
      for (final channel in sortChannelsForList(
        container.read(channelsProvider).requireValue,
        ChannelSortMode.recent,
      ))
        channel.id,
    ];
    final delivered = Completer<void>();
    session.afterLatest = () {
      session.emit(post);
      expect(recent().first, _channelA);
      delivered.complete();
    };
    await notifier.refresh();
    await delivered.future;
    await _settle();
    final channel = container
        .read(channelsProvider)
        .requireValue
        .firstWhere((channel) => channel.id == _channelA);
    expect(channel.lastMessageAt?.millisecondsSinceEpoch, now * 1000);
    expect(recent().first, _channelA);
  });

  // A member list dated beyond any valid Unix time can't be trusted, so it is
  // dropped before anything reads its date: no unreadable date reaches the
  // roster parser, and the list read neither throws nor keeps the channel.
  test('a member list dated out of range is dropped as untrusted', () async {
    final session = _FakeRelaySession(
      memberships: [_membership(_channelA, 'me')],
      metadata: [_meta(id: _channelA, name: 'General')],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    final notifier = container.read(channelsProvider.notifier);
    await container.read(channelsProvider.future);
    session.memberships = [
      _membership(_channelA, 'me', createdAt: 8640000000001),
    ];
    expect(await notifier.fetchFresh(), isEmpty);
  });
}

NostrEvent _requestProfile(
  String pubkey, {
  required String name,
  String? handle,
  int createdAt = 1,
}) => NostrEvent(
  id: 'profile-$pubkey-$createdAt',
  pubkey: pubkey,
  createdAt: createdAt,
  kind: 0,
  tags: const [],
  content: jsonEncode({
    'display_name': name,
    'nip05': handle,
    'picture': 'https://example.com/$pubkey.png',
  }),
  sig: 'sig',
);

class _RequestPathSession extends _FakeRelaySession {
  _RequestPathSession()
    : super(
        memberships: [_membership(_channelA, 'me', additionalPubkey: 'alice')],
        metadata: [
          _meta(
            id: _channelA,
            name: 'DM',
            channelType: 'dm',
            participants: ['me', 'alice'],
          ),
        ],
        recentMessages: const [
          NostrEvent(
            id: 'dm-latest',
            pubkey: 'alice',
            createdAt: 50,
            kind: 9,
            tags: [
              ['h', _channelA],
            ],
            content: 'Hello',
            sig: 'sig',
          ),
        ],
      );

  List<NostrEvent> profiles = [_requestProfile('alice', name: 'Alice')];
  Completer<void>? profilesGate;
  Completer<void>? latestGate;
  Object? profileFailure;
  int profileRequests = 0;
  int latestRequests = 0;

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!filter.kinds.contains(0)) {
      return super.fetchHistory(filter, timeout: timeout);
    }
    profileRequests++;
    final snapshot = List<NostrEvent>.of(profiles);
    final gate = profilesGate;
    profilesGate = null;
    await gate?.future;
    if (profileFailure case final failure?) throw failure;
    return snapshot;
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filters.isNotEmpty &&
        filters.every(
          (filter) => filter.kinds.contains(9) && filter.since == null,
        )) {
      latestRequests++;
      final gate = latestGate;
      latestGate = null;
      await gate?.future;
    }
    return super.queryRelay(filters, timeout: timeout);
  }
}

/// Delivers a live post one event-loop turn after the relay answers the
/// latest-message read, with history that does not hold it yet.
class _LiveAfterLatestSession extends _FakeRelaySession {
  _LiveAfterLatestSession({
    required super.memberships,
    required super.metadata,
  });

  void Function()? afterLatest;

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final response = await super.queryRelay(filters, timeout: timeout);
    final deliver = afterLatest;
    if (deliver != null &&
        filters.any(
          (filter) =>
              filter.since == null &&
              filter.kinds.contains(EventKind.streamMessageV2) &&
              filter.tags.containsKey('#h'),
        )) {
      afterLatest = null;
      Timer.run(deliver);
    }
    return response;
  }
}
