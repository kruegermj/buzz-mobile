part of 'channels_provider_test.dart';

void _unreadReadinessCases() {
  test(
    'recap watermark requires a complete window for the current channel generation',
    () async {
      final session = _FakeRelaySession(
        enforceHistoryLimits: true,
        memberships: [_membership(_channelA, 'me')],
        metadata: [_meta(id: _channelA, name: 'Alpha')],
        recentMessages: [
          for (var i = 0; i < 1001; i++)
            NostrEvent(
              id: 'post-$i',
              pubkey: 'alice',
              createdAt: 100 + i,
              kind: 9,
              tags: const [
                ['h', _channelA],
              ],
              content: 'post',
              sig: '',
            ),
        ],
      );
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      final notifier = container.read(channelsProvider.notifier);
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);
      session.memberships = [
        ...session.memberships,
        _membership(_channelB, 'me'),
      ];
      session.metadata = [
        ...session.metadata,
        _meta(id: _channelB, name: 'Bravo'),
      ];
      session.pauseNextUnreadCatchUpQuery();
      await notifier.refresh();
      await session.nextUnreadCatchUpQueryStarted;
      expect(notifier.hasCompleteUnreadWindow(_channelB), isFalse);
      session.resumePausedUnreadCatchUpQuery();
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelB), isTrue);
      await notifier.refresh();
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelB), isTrue);
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);
    },
  );
  test(
    'recap watermark needs the mute state and read time its window used',
    () async {
      final session = _FakeRelaySession(
        memberships: [_membership(_channelA, 'me')],
        metadata: [_meta(id: _channelA, name: 'Alpha')],
      );
      final mutes = _TestMutes(initiallyMuted: {_channelA});
      final container = _buildContainer(
        session: session,
        mutes: mutes,
        overrides: [readStateProvider.overrideWith(_ReadyReadState.new)],
      );
      addTearDown(container.dispose);
      final notifier = container.read(channelsProvider.notifier);
      final readState =
          container.read(readStateProvider.notifier) as _ReadyReadState;
      readState.read({_channelA: 500});
      await container.read(channelsProvider.future);
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isTrue);

      // Unmuting exposes older backlog the muted window never asked for.
      mutes.unmute();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);
      await notifier.refresh();
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isTrue);

      // So does a read time that moved back: the window starts after it.
      readState.read({_channelA: 100});
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);
      readState.read({_channelA: 900});
      expect(notifier.hasCompleteUnreadWindow(_channelA), isTrue);

      // A post skipped while muted is missing from the window after unmute.
      mutes.mute(_channelA);
      session.emit(_signedPost(950));
      await _settle();
      mutes.unmute();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);

      // So is one skipped while a catch-up is out, whatever that fetch saw.
      mutes.mute(_channelA);
      await notifier.refresh();
      await notifier.waitForUnreadCatchUp();
      mutes.unmute();
      session.pauseNextUnreadCatchUpQuery();
      final refreshing = notifier.refresh();
      await session.nextUnreadCatchUpQueryStarted;
      mutes.mute(_channelA);
      session.emit(_signedPost(960));
      await _settle();
      mutes.unmute();
      session.resumePausedUnreadCatchUpQuery();
      await refreshing;
      await notifier.waitForUnreadCatchUp();
      expect(notifier.hasCompleteUnreadWindow(_channelA), isFalse);
    },
  );
  test(
    'background work waits for the reconnect read and its unread catch-up',
    () async {
      final session = _FakeRelaySession(
        memberships: [_membership(_channelA, 'me')],
        metadata: [_meta(id: _channelA, name: 'Alpha')],
      );
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      final notifier = container.read(channelsProvider.notifier);
      await notifier.waitForUnreadCatchUp();

      // Unread history settled on the previous connection says nothing about
      // posts sent while the socket was down, even when the list is unchanged.
      session.setStatus(SessionStatus.reconnecting);
      session.pauseNextUnreadCatchUpQuery();
      final catchingUp = session.nextUnreadCatchUpQueryStarted;
      final memberships = session.membershipRequestCount;
      session.setStatus(SessionStatus.connected);
      expect(
        await notifier.settleListForBackgroundWork(stopped: () => false),
        isTrue,
      );
      expect(session.membershipRequestCount, greaterThan(memberships));
      await catchingUp;
      var ready = false;
      final landing = notifier.waitForUnreadCatchUp().then((_) => ready = true);
      await _settle();
      expect(ready, isFalse, reason: 'Settled before the reconnect catch-up');
      session.resumePausedUnreadCatchUpQuery();
      await landing;
    },
  );
  test('background work reads again over a socket that stayed open', () async {
    final session = _FakeRelaySession(
      memberships: [_membership(_channelA, 'me')],
      metadata: [_meta(id: _channelA, name: 'Alpha')],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    await container.read(channelsProvider.future);
    final notifier = container.read(channelsProvider.notifier);
    await notifier.waitForUnreadCatchUp();

    // The app left with the socket open, so what the connection settled
    // while it was in the foreground may be out of date.
    session.onAppPaused();
    addTearDown(session.onAppResumed);
    final memberships = session.membershipRequestCount;
    session.pauseNextUnreadCatchUpQuery();
    final catchingUp = session.nextUnreadCatchUpQueryStarted;
    expect(
      await notifier.settleListForBackgroundWork(stopped: () => false),
      isTrue,
    );
    expect(session.membershipRequestCount, greaterThan(memberships));
    await catchingUp;
    var ready = false;
    final landing = notifier.waitForUnreadCatchUp().then((_) => ready = true);
    await _settle();
    expect(ready, isFalse, reason: 'Settled on the earlier read');
    session.resumePausedUnreadCatchUpQuery();
    await landing;

    // A read that fails reports it, so the refresh is not called complete.
    session.onAppPaused();
    session.membershipFailures = 1;
    expect(
      await notifier.settleListForBackgroundWork(stopped: () => false),
      isFalse,
    );
  });
  test('a retired read sends no further latest-message wave', () async {
    final session = _FakeRelaySession(
      memberships: [_membership(_channelA, 'me')],
      metadata: [_meta(id: _channelA, name: 'Alpha')],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    await container.read(channelsProvider.future);
    final notifier = container.read(channelsProvider.notifier);
    await notifier.waitForUnreadCatchUp();
    int latestBatches() => session.queryBatches
        .where(
          (batch) =>
              batch.isNotEmpty &&
              batch.every((f) => f.since == null && f.limit == 20),
        )
        .length;

    // Enough new channels that their latest messages take two waves of
    // requests.
    final ids = [
      for (var i = 0; i < 4 * kMaxExplicitChannelValues + 1; i++) 'wave-$i',
    ];
    session
      ..memberships = [
        ...session.memberships,
        for (final id in ids) _membership(id, 'me'),
      ]
      ..metadata = [
        ...session.metadata,
        for (final id in ids) _meta(id: id, name: id),
      ];
    final firstWave = session.latestBatchGate = Completer<void>();
    final retired = notifier.refresh();
    await _waitUntil(() => session.latestBatchGate == null);
    await notifier.refresh();
    final batches = latestBatches();
    firstWave.complete();
    await retired;
    await _settle();
    expect(latestBatches(), batches);
  });
  test('a retired read sends no further DM profile batch', () async {
    // Enough DM participants that their profiles take two batches.
    final participants = [
      for (var i = 0; i < 1001; i++) i.toRadixString(16).padLeft(64, '0'),
    ];
    final session = _FakeRelaySession(
      memberships: [_membership(_channelD, 'me')],
      metadata: [
        _meta(
          id: _channelD,
          name: 'DM',
          channelType: 'dm',
          participants: participants,
        ),
      ],
    );
    final container = _buildContainer(session: session);
    addTearDown(container.dispose);
    await container.read(channelsProvider.future);
    final notifier = container.read(channelsProvider.notifier);
    await notifier.waitForUnreadCatchUp();
    int profileBatches() =>
        session.historyFilters.where((f) => f.kinds.contains(0)).length;
    expect(profileBatches(), 2);

    final firstBatch = session.profileBatchGate = Completer<void>();
    final retired = notifier.refresh();
    await _waitUntil(() => session.profileBatchGate == null);
    await notifier.refresh();
    final batches = profileBatches();
    firstBatch.complete();
    await retired;
    await _settle();
    expect(profileBatches(), batches);
  });
  test(
    'retired unread completion cannot overwrite destination settlement',
    () async {
      final session = _FakeRelaySession(
        memberships: [_membership(_channelA, 'me')],
        metadata: [_meta(id: _channelA, name: 'Alpha')],
      )..pauseNextUnreadCatchUpQuery();
      final container = _buildContainer(session: session);
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      await session.nextUnreadCatchUpQueryStarted;
      final notifier = container.read(channelsProvider.notifier);

      session.memberships = [_membership(_channelB, 'me')];
      session.metadata = [_meta(id: _channelB, name: 'Bravo')];
      container
          .read(relayConfigProvider.notifier)
          .update(baseUrl: 'https://bravo.example');
      await container.read(channelsProvider.future);
      await notifier.waitForUnreadCatchUp();

      // Alpha finishes after Bravo has already settled. Its finally path must
      // not replace Bravo's generation, even when Alpha's request failed.
      session.failClaimedUnreadCatchUpQuery = true;
      session.resumePausedUnreadCatchUpQuery();
      await _settle();
      var settled = false;
      unawaited(notifier.waitForUnreadCatchUp().then((_) => settled = true));
      await _settle();
      expect(
        settled,
        isTrue,
        reason: 'Retired history overwrote destination settlement',
      );
      expect(
        container.read(channelsProvider).requireValue.single.id,
        _channelB,
      );
    },
  );

  for (final failure in ['deadline', 'exception', 'read-state unavailable']) {
    test('destination unread $failure permits degraded landing', () async {
      final session = _UnreadFailureSession(failure);
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appLifecycleProvider.overrideWith(() => _FakeAppLifecycleNotifier()),
          relaySessionProvider.overrideWith(() => session),
          myPubkeyProvider.overrideWith(
            (ref) => ref.watch(_testPubkeyProvider),
          ),
          if (failure == 'read-state unavailable')
            readStateProvider.overrideWith(
              _UnavailableDestinationReadState.new,
            ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      final notifier = container.read(channelsProvider.notifier);
      await notifier.waitForUnreadCatchUp();

      session.memberships = [_membership(_channelB, 'me')];
      session.metadata = [_meta(id: _channelB, name: 'Bravo')];
      session.failDestination = true;
      container
          .read(relayConfigProvider.notifier)
          .update(baseUrl: 'https://bravo.example');
      expect(
        (await container.read(channelsProvider.future)).single.id,
        _channelB,
      );
      var landed = false;
      unawaited(notifier.waitForUnreadCatchUp().then((_) => landed = true));

      if (failure != 'read-state unavailable') {
        await session.started.future;
        await _settle();
        expect(landed, isFalse);
        session.emit(
          const NostrEvent(
            id: 'retained-mention',
            pubkey: 'alice',
            createdAt: 50,
            kind: 9,
            tags: [
              ['h', _channelB],
              ['p', 'me'],
            ],
            content: 'Hi',
            sig: 'sig',
          ),
        );
        expect(
          notifier.observedUnreadEventsByChannel[_channelB],
          contains('retained-mention'),
        );
        session.release.complete();
      }
      // No 20-second presentation timeout or unrelated reconciliation needed.
      await _settle();
      expect(
        landed,
        isTrue,
        reason: 'Terminal history must settle this destination',
      );
      expect(
        container.read(channelsProvider).requireValue.single.id,
        _channelB,
      );
      if (failure != 'read-state unavailable') {
        expect(
          notifier.observedUnreadEventsByChannel[_channelB],
          contains('retained-mention'),
        );
      }
    });
  }
}

class _UnreadFailureSession extends _FakeRelaySession {
  _UnreadFailureSession(this.failure)
    : super(
        memberships: [_membership(_channelA, 'me')],
        metadata: [_meta(id: _channelA, name: 'Alpha')],
      );

  final String failure;
  bool failDestination = false;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (failDestination &&
        filters.isNotEmpty &&
        filters.every((filter) => filter.since != null)) {
      started.complete();
      await release.future;
      if (failure == 'deadline') {
        throw RelayException(503, '{"error":"query timed out"}');
      }
      throw StateError('Unread history unavailable');
    }
    return super.queryRelay(filters, timeout: timeout);
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (failDestination &&
        filter.since != null &&
        filter.kinds.contains(EventKind.streamMessageV2)) {
      throw StateError('Unread fallback unavailable');
    }
    return super.fetchHistory(filter, timeout: timeout);
  }
}

class _UnavailableDestinationReadState extends ReadStateNotifier {
  @override
  ReadStateState build() {
    if (ref.watch(relayConfigProvider).baseUrl == 'https://bravo.example') {
      throw StateError('Destination read state unavailable');
    }
    return const ReadStateState.inert();
  }
}
