import 'dart:async';

import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/unread_badge/unread_badge_provider.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/shared/auth/auth.dart';
import 'package:buzz/shared/background_refresh/background_refresh.dart';
import 'package:buzz/shared/background_refresh/background_refresh_provider.dart';
import 'package:buzz/shared/channels/channel_list_snapshot.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _added = '22222222-2222-4222-8222-222222222222';

/// What iOS does when it launches a terminated Buzz in the background for a
/// pending refresh: the process starts with no scene, finds the channel list
/// an earlier process saved, and starts what the app starts with no frame.
/// The refresh arrives from native as the app starts.
class _Launch {
  _Launch(this.relay, this.prefs, {required this.saved});

  /// A launch whose relay has a channel, and which has a saved list when
  /// [saved].
  static Future<_Launch> of(
    SharedPreferences prefs, {
    bool saved = true,
  }) async {
    final relay = FakeRelay(
      lifecycleState: () => WidgetsBinding.instance.lifecycleState,
      // The test's fake time, so a grace period that elapses is noticed on
      // an open.
      now: () => clock.now(),
    );
    relay.seed([
      relay.sign(
        kind: 39002,
        tags: [
          ['d', _channel],
          ['p', relay.pubkey],
        ],
      ),
      relay.sign(
        kind: 39000,
        tags: [
          ['d', _channel],
          ['name', 'general'],
          ['t', 'stream'],
          ['public'],
        ],
      ),
    ]);
    if (saved) {
      final storage = ChannelListSnapshotStorage(prefs);
      await storage.write(
        storage.capture(relay.pubkey, 'https://relay.test'),
        ChannelListSnapshot(
          channels: [
            Channel(
              id: _channel,
              name: 'general',
              channelType: 'stream',
              visibility: 'open',
              description: '',
              createdBy: relay.pubkey,
              createdAt: DateTime.utc(2026),
              memberCount: 1,
              isMember: true,
            ).toJson(),
          ],
          hiddenDmIds: {},
        ),
      );
    }
    return _Launch(relay, prefs, saved: saved);
  }

  final FakeRelay relay;
  final SharedPreferences prefs;
  final bool saved;
  late final ProviderContainer container;
  late final BackgroundRefresh background;
  BackgroundRefreshOutcome? outcome;

  /// Starts the process in the background. [badge] is the icon badge, which
  /// reads the channel list. [auth] replaces sign-in.
  void start(
    FakeAsync async,
    TestWidgetsFlutterBinding binding, {
    bool badge = true,
    AuthNotifier Function()? auth,
  }) {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    container = ProviderContainer(
      // As the app's root scope retries.
      retry: relayProviderRetry,
      overrides: [
        ...relay.overridesWith(auth: auth),
        savedPrefsProvider.overrideWithValue(prefs),
        ageSignalProvider.overrideWith(_AgeSignal.new),
        activeCommunityProvider.overrideWith((ref) async => null),
      ],
    );
    addTearDown(container.dispose);
    background = container.read(backgroundRefreshRunProvider);
    // Signed in, the app starts the session, presence and the badge.
    container.listen(relaySessionProvider, (_, _) {});
    container.listen(presenceProvider, (_, _) {});
    if (badge) container.listen(unreadBadgeProvider, (_, _) {});
  }

  /// Native hands over the task, [elapsed] into its time.
  void run(FakeAsync async, {Duration elapsed = Duration.zero}) {
    outcome = null;
    unawaited(
      background.run(elapsed: elapsed).then((value) => outcome = value),
    );
    async.elapse(const Duration(milliseconds: 50));
  }

  /// Someone adds the reader to a channel, and the relay says so live.
  void addChannel() {
    relay.seed([
      relay.sign(
        kind: 39002,
        tags: [
          ['d', _added],
          ['p', relay.pubkey],
        ],
      ),
      relay.sign(
        kind: 39000,
        tags: [
          ['d', _added],
          ['name', 'added'],
          ['t', 'stream'],
          ['public'],
        ],
      ),
    ]);
    relay.deliver(
      relay.sign(
        kind: EventKind.memberAddedNotification,
        tags: [
          ['p', relay.pubkey],
          ['h', _added],
        ],
      ),
    );
  }

  /// The user opens the app.
  void open(TestWidgetsFlutterBinding binding) {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  SessionStatus get status => container.read(relaySessionProvider).status;

  bool isMembershipRead(Map<String, dynamic> f) =>
      f.containsKey('#p') && f['kinds'].contains(39002) && f['until'] == null;

  int get membershipReads =>
      relay.queries.expand((filters) => filters).where(isMembershipRead).length;

  /// Reads of the latest messages of the one channel.
  int get latestReads => relay.queries
      .expand((filters) => filters)
      .where(
        (f) =>
            (f['#h'] as List?)?.contains(_channel) == true &&
            f['limit'] == 20 &&
            f['since'] == null &&
            f['until'] == null,
      )
      .length;

  /// What the launch does for the channel list: connects and reads.
  ({int sockets, int membership, int latest}) get listWork => (
    sockets: relay.sockets.length,
    membership: membershipReads,
    latest: latestReads,
  );

  /// The relay's traffic so far, which a refresh must not add to.
  ({int sockets, int queries, int reqs, String published}) get traffic => (
    sockets: relay.sockets.length,
    queries: relay.queries.length,
    reqs: relay.reqs.length,
    published: relay.published.map((event) => event.kind).join(','),
  );

  bool get publishedPresence =>
      relay.published.any((event) => event.kind == EventKind.presenceUpdate);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  test('a background refresh on a cold launch joins the launch\'s own connect '
      'and list read, whatever built the list first, and costs what the launch '
      'does without it', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final control = await _Launch.of(prefs);
    final launches = [for (var i = 0; i < 5; i++) await _Launch.of(prefs)];
    final unsaved = await _Launch.of(prefs, saved: false);
    final unsavedControl = await _Launch.of(prefs, saved: false);
    fakeAsync((async) {
      // The launch with no refresh: one socket and one list read, which the
      // grace period then closes.
      control.start(async, binding);
      async.elapse(const Duration(seconds: 7));
      final launch = control.traffic;
      expect(launch.sockets, 1);
      expect(control.membershipReads, 1);
      final listWork = control.listWork;
      expect(control.status, isNot(SessionStatus.connected));

      // The refresh arrives while the launch's own list read is out, and the
      // read outlasts the grace period. The hold keeps the socket for it.
      final late = launches[0];
      late.start(async, binding);
      final read = late.relay.holdQuery(match: late.isMembershipRead);
      async.elapse(const Duration(milliseconds: 100));
      late.run(async);
      async.elapse(const Duration(seconds: 6));
      expect(late.outcome, isNull);
      expect(late.status, SessionStatus.connected);
      read.complete();
      async.elapse(const Duration(milliseconds: 100));
      expect(late.outcome, BackgroundRefreshOutcome.completed);
      expect(late.traffic, launch);
      expect(late.publishedPresence, isFalse);
      // Its hold ends with the run, and the grace period closes the socket.
      async.elapse(const Duration(seconds: 6));
      expect(late.status, isNot(SessionStatus.connected));

      // The refresh arrives before sign-in settles, and waits for it. The
      // launch connects once it settles.
      final signIn = Completer<void>();
      final early = launches[1];
      early.start(async, binding, auth: () => _GatedAuth(signIn.future));
      early.run(async);
      async.elapse(const Duration(seconds: 3));
      expect(early.outcome, isNull);
      signIn.complete();
      async.elapse(const Duration(milliseconds: 300));
      expect(early.outcome, BackgroundRefreshOutcome.completed);
      expect(early.listWork, listWork);
      expect(early.publishedPresence, isFalse);

      // Nothing else built the list, so the refresh builds it. The launch
      // still reads it once.
      final bare = launches[2];
      bare.start(async, binding, badge: false);
      bare.run(async);
      async.elapse(const Duration(milliseconds: 300));
      expect(bare.outcome, BackgroundRefreshOutcome.completed);
      expect(bare.listWork, listWork);

      // A notification reply holds the session and builds the list first.
      final reply = launches[3];
      reply.start(async, binding, badge: false);
      reply.container
          .read(relaySessionProvider.notifier)
          .holdForBackgroundWork(const Duration(seconds: 20));
      reply.container.listen(channelsProvider, (_, _) {});
      async.elapse(const Duration(milliseconds: 100));
      reply.run(async);
      async.elapse(const Duration(milliseconds: 300));
      expect(reply.outcome, BackgroundRefreshOutcome.completed);
      expect(reply.listWork, listWork);

      // The refresh arrives before the session has connected at all, and the
      // connect the launch queues is the only one.
      final first = launches[4];
      first.start(async, binding);
      first.run(async, elapsed: Duration.zero);
      async.elapse(const Duration(milliseconds: 300));
      expect(first.outcome, BackgroundRefreshOutcome.completed);
      expect(first.listWork, listWork);

      // With no saved list the refresh skips and takes no hold, and the launch
      // does what it does without one: it loads the list, and the grace
      // period closes the socket.
      unsavedControl.start(async, binding);
      async.elapse(const Duration(seconds: 7));
      final unsavedLaunch = unsavedControl.traffic;
      expect(unsavedLaunch.sockets, 1);
      unsaved.start(async, binding);
      unsaved.run(async);
      expect(unsaved.outcome, BackgroundRefreshOutcome.signedOut);
      async.elapse(const Duration(seconds: 7));
      expect(unsaved.traffic, unsavedLaunch);
      expect(unsaved.status, isNot(SessionStatus.connected));
    });
  });

  test('a background refresh on a cold launch gives up on sign-in state that '
      'will not load, well before its deadline', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launch = await _Launch.of(prefs);
    fakeAsync((async) {
      // A locked keychain: reading the sign-in state never returns.
      launch.start(async, binding, auth: _LockedAuth.new);
      launch.run(async);
      expect(launch.outcome, isNull);
      async.elapse(const Duration(seconds: 6));
      expect(launch.outcome, BackgroundRefreshOutcome.signedOut);
      expect(launch.relay.sockets, isEmpty);
      expect(launch.relay.queries, isEmpty);
    });
  });

  test('a background refresh on a cold launch ends with its socket closed '
      'at once when iOS ends the task or time runs out, and an open in the '
      'middle of one is an ordinary open', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launches = [for (var i = 0; i < 6; i++) await _Launch.of(prefs)];
    fakeAsync((async) {
      // The traffic of an open during the handshake, or during the first
      // list read, with or without a refresh in progress.
      Object? opened(
        _Launch launch, {
        required bool handshake,
        required bool refreshing,
      }) {
        final auth = handshake ? launch.relay.holdAuth() : null;
        final read = handshake
            ? null
            : launch.relay.holdQuery(match: launch.isMembershipRead);
        launch.start(async, binding);
        async.elapse(const Duration(milliseconds: 100));
        if (refreshing) launch.run(async);
        async.elapse(const Duration(seconds: 1));
        if (handshake) expect(launch.status, SessionStatus.connecting);
        launch.open(binding);
        async.elapse(const Duration(milliseconds: 100));
        auth?.complete();
        read?.complete();
        async.elapse(const Duration(seconds: 1));
        if (refreshing) expect(launch.outcome, BackgroundRefreshOutcome.opened);
        expect(launch.status, SessionStatus.connected);
        return launch.traffic;
      }

      final results = <String, Object?>{};
      for (final (name, handshake, refreshing) in [
        ('handshake', true, false),
        ('handshake refreshing', true, true),
        ('read', false, false),
        ('read refreshing', false, true),
      ]) {
        final launch = launches.removeLast();
        results[name] = opened(
          launch,
          handshake: handshake,
          refreshing: refreshing,
        );
      }
      expect(results['handshake refreshing'], results['handshake']);
      expect(results['read refreshing'], results['read']);

      // iOS ends the task with the read still out. Suspension may follow, so
      // the socket closes then and not after the grace period.
      final expired = launches.removeLast();
      expired.start(async, binding);
      expired.relay.holdQuery(match: expired.isMembershipRead);
      async.elapse(const Duration(milliseconds: 100));
      expired.run(async);
      expect(expired.status, SessionStatus.connected);
      expired.background.expire();
      async.flushMicrotasks();
      expect(expired.outcome, BackgroundRefreshOutcome.expired);
      expect(expired.status, isNot(SessionStatus.connected));

      // The same at the deadline, after most of the task's time went to
      // waiting for Dart.
      final deadline = launches.removeLast();
      deadline.start(async, binding);
      deadline.relay.holdQuery(match: deadline.isMembershipRead);
      async.elapse(const Duration(milliseconds: 100));
      deadline.run(async, elapsed: const Duration(seconds: 24));
      expect(deadline.status, SessionStatus.connected);
      async.elapse(const Duration(seconds: 1));
      expect(deadline.outcome, BackgroundRefreshOutcome.deadline);
      expect(deadline.status, isNot(SessionStatus.connected));
    });
  });

  test('a background refresh on a cold launch that is cut off leaves the '
      'launch\'s own list read as it is, and an open after the grace period '
      'reads the list once over a new socket', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launches = [for (var i = 0; i < 2; i++) await _Launch.of(prefs)];
    fakeAsync((async) {
      // The read is the launch's own, which the refresh only joined, so
      // cutting the refresh off does not stop it. Its late answer, in while
      // Buzz is in the background, and a later open make the one read that
      // an open makes, over a new socket.
      final cut = launches.removeLast();
      cut.start(async, binding);
      final read = cut.relay.holdQuery(match: cut.isMembershipRead);
      async.elapse(const Duration(milliseconds: 100));
      cut.run(async, elapsed: const Duration(seconds: 24));
      expect(cut.status, SessionStatus.connected);
      async.elapse(const Duration(seconds: 1));
      expect(cut.outcome, BackgroundRefreshOutcome.deadline);
      expect(cut.status, isNot(SessionStatus.connected));
      read.complete();
      async.elapse(const Duration(seconds: 1));
      cut.open(binding);
      async.elapse(const Duration(seconds: 1));
      expect(cut.status, SessionStatus.connected);
      expect(cut.relay.sockets, hasLength(2));
      expect(cut.membershipReads, 2);

      // Buzz opening after the grace period, while the refresh still holds
      // the launch's socket, drops it and reads once over a new one, as after
      // any long absence.
      final opened = launches.removeLast();
      opened.start(async, binding);
      final held = opened.relay.holdQuery(match: opened.isMembershipRead);
      async.elapse(const Duration(milliseconds: 100));
      opened.run(async);
      async.elapse(const Duration(seconds: 6));
      expect(opened.outcome, isNull);
      expect(opened.relay.sockets, hasLength(1));
      opened.open(binding);
      async.elapse(const Duration(seconds: 1));
      expect(opened.outcome, BackgroundRefreshOutcome.opened);
      expect(opened.relay.sockets, hasLength(2));
      expect(opened.status, SessionStatus.connected);
      expect(opened.membershipReads, 2);
      held.complete();
      async.elapse(const Duration(seconds: 7));
      expect(opened.membershipReads, 2);
    });
  });

  test('a background refresh on a cold launch that is cut off stops the '
      'revalidation its hold kept going, unless another hold still keeps the '
      'socket, and the next open reads the list', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launches = [for (var i = 0; i < 3; i++) await _Launch.of(prefs)];
    fakeAsync((async) {
      Object? quickError;
      // Sign-in takes longer than the grace period, so the launch's list read
      // only starts once the refresh holds the session.
      ({int queries, int reqs}) cutOff(
        _Launch launch, {
        bool replyHold = false,
        bool quickSend = false,
      }) {
        final auth = launch.relay.holdAuth();
        launch.start(async, binding);
        async.elapse(const Duration(milliseconds: 100));
        launch.run(async);
        if (replyHold) {
          launch.container
              .read(relaySessionProvider.notifier)
              .holdForBackgroundWork(const Duration(seconds: 20));
        }
        async.elapse(const Duration(seconds: 6));
        final read = launch.relay.holdQuery(match: launch.isMembershipRead);
        auth.complete();
        async.elapse(const Duration(milliseconds: 100));
        expect(launch.status, SessionStatus.connected);
        expect(launch.membershipReads, 1);
        if (quickSend) {
          // Something else reads the list meanwhile, as opening a DM does.
          unawaited(
            launch.container
                .read(channelsProvider.notifier)
                .fetchFresh()
                .then<void>((_) {}, onError: (Object e) => quickError = e),
          );
          async.elapse(const Duration(milliseconds: 100));
        }
        launch.background.expire();
        async.elapse(const Duration(milliseconds: 100));
        expect(launch.outcome, BackgroundRefreshOutcome.expired);
        final before = (
          queries: launch.relay.queries.length,
          reqs: launch.relay.reqs.length,
        );
        read.complete();
        async.elapse(const Duration(seconds: 1));
        return (
          queries: launch.relay.queries.length - before.queries,
          reqs: launch.relay.reqs.length - before.reqs,
        );
      }

      // The read's answer arrives after the cut-off and starts nothing more.
      final cut = launches.removeLast();
      expect(cutOff(cut), (queries: 0, reqs: 0));
      expect(cut.status, isNot(SessionStatus.connected));
      cut.open(binding);
      async.elapse(const Duration(seconds: 1));
      expect(cut.status, SessionStatus.connected);
      expect(cut.relay.sockets, hasLength(2));
      expect(cut.membershipReads, 2);

      // A reply's hold still keeps the socket, so the read goes on.
      final kept = launches.removeLast();
      final more = cutOff(kept, replyHold: true);
      expect(more.queries + more.reqs, greaterThan(0));
      expect(kept.status, SessionStatus.connected);

      // A read something else started is not the run's, so the cut-off does
      // not retire it.
      final other = launches.removeLast();
      cutOff(other, quickSend: true);
      expect(quickError, isNot(isA<StaleChannelRefresh>()));
    });
  });

  test('a background refresh on a socket a notification reply keeps open '
      'reads again when the list changed since its last read', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launch = await _Launch.of(prefs);
    fakeAsync((async) {
      launch.start(async, binding, badge: false);
      final release = launch.container
          .read(relaySessionProvider.notifier)
          .holdForBackgroundWork(const Duration(seconds: 20));
      launch.container.listen(channelsProvider, (_, _) {});
      async.elapse(const Duration(seconds: 1));
      expect(launch.membershipReads, 1);
      expect(launch.status, SessionStatus.connected);

      // The list changes after the launch's read, while the reply's hold keeps
      // the socket. The change is read when the run arrives, not left unread.
      launch.addChannel();
      async.elapse(const Duration(seconds: 1));
      launch.run(async);
      async.elapse(const Duration(milliseconds: 300));
      expect(launch.outcome, BackgroundRefreshOutcome.completed);
      expect(launch.membershipReads, 2);
      expect(
        launch.container
            .read(channelsProvider)
            .requireValue
            .map((channel) => channel.name),
        unorderedEquals(['general', 'added']),
      );
      release();
    });
  });

  test('a background refresh on a cold launch with no saved list, arriving '
      'once the launch has loaded one, does not read it again', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final launch = await _Launch.of(prefs, saved: false);
    fakeAsync((async) {
      launch.start(async, binding);
      async.elapse(const Duration(seconds: 1));
      expect(launch.membershipReads, 1);
      expect(launch.container.read(channelsProvider.notifier).hasList, isTrue);
      launch.run(async);
      async.elapse(const Duration(milliseconds: 300));
      expect(launch.outcome, BackgroundRefreshOutcome.completed);
      expect(launch.membershipReads, 1);
      expect(launch.relay.sockets, hasLength(1));
    });
  });

  test(
    'a background refresh on a cold launch whose connect the relay refused '
    'for good opens no second socket, and the next open still connects',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final launch = await _Launch.of(prefs);
      fakeAsync((async) {
        final auth = launch.relay.holdAuth();
        launch.start(async, binding);
        async.elapse(const Duration(milliseconds: 100));
        expect(launch.status, SessionStatus.connecting);
        launch.relay.drop(const RelayAuthRejectedException('auth rejected'));
        async.elapse(const Duration(milliseconds: 100));
        expect(launch.status, SessionStatus.disconnected);

        launch.run(async);
        async.elapse(const Duration(seconds: 6));
        expect(launch.outcome, BackgroundRefreshOutcome.unreachable);
        expect(launch.relay.sockets, hasLength(1));

        auth.complete();
        launch.open(binding);
        async.elapse(const Duration(seconds: 1));
        expect(launch.relay.sockets, hasLength(2));
        expect(launch.status, SessionStatus.connected);
      });
    },
  );
}

class _AgeSignal extends AgeSignalNotifier {
  @override
  AgeSignalState build() => AgeSignalState.allowed;

  @override
  Future<void> request() async {}
}

/// Sign-in state the keychain will not give while the device is locked.
class _LockedAuth extends _GatedAuth {
  _LockedAuth() : super(Completer<void>().future);
}

/// Sign-in that settles when [_gate] completes.
class _GatedAuth extends AuthNotifier {
  _GatedAuth(this._gate);

  final Future<void> _gate;

  @override
  Future<AuthState> build() async {
    await _gate;
    return const AuthState(status: AuthStatus.authenticated);
  }
}
