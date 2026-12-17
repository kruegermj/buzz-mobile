import 'dart:async';
import 'dart:convert';

import 'package:buzz/shared/auth/auth_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../../helpers/fake_relay.dart';

const _community = 'abcdabcd-eeee-abcd-abcd-abcdefabcdef';

/// The session owns the relay's key: NIP-11 `self`, read once per session
/// context and shared with the read-state snapshot's discovery.
void main() {
  final viewer = nostr.Keys('1'.padLeft(64, '0'));
  final first = 'e' * 64;
  final rotated = 'f' * 64;
  final other = nostr.Keys('2'.padLeft(64, '0'));

  group('relaySigner', () {
    test('is NIP-11 self, never the contact pubkey, and is published for '
        'readers that wait on it', () async {
      final h = _Harness(viewer.nsec, self: first);
      expect(h.key, isNull);
      expect(await h.session.relaySigner(), first);
      expect(h.key, first);
    });

    for (final (label, info) in <(String, Map<String, Object?>)>[
      ('a document without self', {'pubkey': 'a' * 64}),
      ('a self that is not a key', {'self': 'not-a-key'}),
      ('an upper-case self', {'self': 'E' * 64}),
    ]) {
      test('$label is unavailable, and the next read asks the relay again', () {
        final h = _Harness(viewer.nsec, document: () => info);
        return Future(() async {
          await expectLater(
            h.session.relaySigner(),
            throwsA(isA<RelaySignerUnavailable>()),
          );
          expect(h.key, isNull);
          await expectLater(
            h.session.relaySigner(),
            throwsA(isA<RelaySignerUnavailable>()),
          );
          expect(h.gets, 2);
        });
      });
    }

    test('one NIP-11 request serves every read and the snapshot', () async {
      final h = _Harness(viewer.nsec, self: first);
      final keys = await Future.wait([
        h.session.relaySigner(),
        h.session.relaySigner(),
        h.session.fetchReadStateSnapshot().then((_) => first),
      ]);
      expect(keys, [first, first, first]);
      expect(await h.session.relaySigner(), first);
      expect(h.gets, 1);
      expect(h.posts, 1);
    });

    test(
      'the snapshot alone shares its document with a later key read',
      () async {
        final h = _Harness(viewer.nsec, self: first);
        await h.session.fetchReadStateSnapshot();
        expect(await h.session.relaySigner(), first);
        expect(h.gets, 1);
      },
    );

    test(
      'a failed fetch is dropped, so the next snapshot asks again',
      () async {
        final h = _Harness(viewer.nsec, self: first, failures: 1);
        await expectLater(h.session.fetchReadStateSnapshot(), throwsException);
        await h.session.fetchReadStateSnapshot();
        expect(h.gets, 2);
      },
    );

    // A community switch and a rebuild for the same relay (the account
    // changing, sign-in settling) both begin a new context.
    for (final (label, origin, nsec) in [
      ('a community switch', 'https://other.example', viewer.nsec),
      ('a rebuild for the same relay', 'https://relay.example', other.nsec),
    ]) {
      test('$label starts fresh and picks up a rotated key', () async {
        var self = first;
        final h = _Harness(viewer.nsec, document: () => {'self': self});
        expect(await h.session.relaySigner(), first);
        self = rotated;
        // Without a new context, the document read is reused.
        expect(await h.session.relaySigner(), first);
        expect(h.gets, 1);

        h.config.change(nsec, origin);
        h.container.read(relaySessionProvider);
        await Future<void>.delayed(Duration.zero);
        expect(h.key, isNull, reason: 'a new context knows nothing');
        expect(await h.session.relaySigner(), rotated);
        expect(h.key, rotated);
        expect(h.gets, 2);
      });
    }

    test(
      'a read that outlives its context is superseded, not answered',
      () async {
        final reply = Completer<http.Response>();
        final h = _Harness(viewer.nsec, reply: () => reply.future);
        final read = expectLater(
          h.session.relaySigner(),
          throwsA(isA<RelaySignerSuperseded>()),
        );
        await Future<void>.delayed(Duration.zero);
        h.config.change(viewer.secret, 'https://other.example');
        h.container.read(relaySessionProvider);
        reply.complete(http.Response(jsonEncode({'self': first}), 200));
        await read;
        expect(h.key, isNull);
      },
    );

    test(
      'a read gives up at its own deadline without ending the shared fetch',
      () async {
        final reply = Completer<http.Response>();
        final h = _Harness(viewer.nsec, reply: () => reply.future);
        // The snapshot's request, with the session's default time to answer.
        final snapshot = h.session.fetchReadStateSnapshot();
        await Future<void>.delayed(Duration.zero);
        await expectLater(
          h.session.relaySigner(timeout: const Duration(milliseconds: 20)),
          throwsA(isA<RelaySignerUnavailable>()),
        );
        reply.complete(
          http.Response(
            jsonEncode({
              'self': first,
              'read_state_snapshot': {'version': 1, 'community_id': _community},
            }),
            200,
          ),
        );
        await snapshot;
        expect(await h.session.relaySigner(), first);
        expect(h.gets, 1);
      },
    );

    test(
      'a document read begun before a reconnect neither publishes nor returns '
      'its key',
      () async {
        final relay = FakeRelay();
        final container = ProviderContainer(overrides: relay.overrides);
        addTearDown(container.dispose);
        final connected = Completer<void>();
        container.listen(relaySessionProvider, (_, state) {
          if (state.status == SessionStatus.connected &&
              !connected.isCompleted) {
            connected.complete();
          }
        }, fireImmediately: true);
        await connected.future;
        final session = container.read(relaySessionProvider.notifier);

        // The first read's reply is held, still naming the old key.
        final old = relay.relayKeys.public;
        final release = Completer<void>();
        relay.infoHold = release.future;
        final stale = session.relaySigner();
        await Future<void>.delayed(Duration.zero);
        expect(relay.infoRequests, 1);

        // The relay rotates its key and the socket reconnects.
        relay.infoSelf = rotated;
        await session.reconnect();
        release.complete();

        await expectLater(stale, throwsA(isA<RelaySignerSuperseded>()));
        expect(container.read(relaySignerKeyProvider), isNot(old));
        expect(await session.relaySigner(), rotated);
        expect(container.read(relaySignerKeyProvider), rotated);
      },
    );

    test('a reconnect asks the relay for its document again', () async {
      final relay = FakeRelay();
      final container = ProviderContainer(overrides: relay.overrides);
      addTearDown(container.dispose);
      final connected = Completer<void>();
      container.listen(relaySessionProvider, (_, state) {
        if (state.status == SessionStatus.connected && !connected.isCompleted) {
          connected.complete();
        }
      }, fireImmediately: true);
      await connected.future;
      final session = container.read(relaySessionProvider.notifier);
      expect(await session.relaySigner(), relay.relayKeys.public);
      expect(await session.relaySigner(), relay.relayKeys.public);
      expect(relay.infoRequests, 1);

      await session.reconnect();
      // The old key is forgotten until the fresh document gives one.
      expect(container.read(relaySignerKeyProvider), isNull);
      expect(await session.relaySigner(), relay.relayKeys.public);
      expect(relay.infoRequests, 2);
      expect(container.read(relaySignerKeyProvider), relay.relayKeys.public);
    });
  });

  group('the published key', () {
    test('notifies only when it changes', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final seen = <String?>[];
      container.listen(relaySignerKeyProvider, (_, key) => seen.add(key));
      final holder = container.read(relaySignerKeyProvider.notifier);
      holder
        ..set(null)
        ..set(first)
        ..set(first)
        ..set(rotated)
        ..set(null)
        ..set(null);
      expect(seen, [first, rotated, null]);
    });

    test('is cleared when the session is disposed', () async {
      final h = _Harness(viewer.nsec, self: first);
      await h.session.relaySigner();
      expect(h.key, first);
      h.session.debugDispose();
      await Future<void>.delayed(Duration.zero);
      expect(h.key, isNull);
    });
  });

  group('a failed document read', () {
    test(
      'is retried with one bounded backoff per context, until it works',
      () async {
        final timers = <_FakeTimer>[];
        final h = _Harness(
          viewer.secret,
          self: first,
          failures: 3,
          timers: timers,
        );
        await expectLater(
          h.session.relaySigner(),
          throwsA(isA<RelaySignerUnavailable>()),
        );
        expect(timers.map((t) => t.delay), [const Duration(seconds: 2)]);
        // More readers failing in the same context start no backoff of theirs.
        await expectLater(
          h.session.relaySigner(),
          throwsA(isA<RelaySignerUnavailable>()),
        );
        expect(timers, hasLength(1));
        expect(h.key, isNull);

        // The 3 failures so far were the two reads and the first retry.
        await timers[0].fire();
        expect(timers.map((t) => t.delay), [
          const Duration(seconds: 2),
          const Duration(seconds: 6),
        ]);
        expect(h.key, isNull);
        await timers[1].fire();
        expect(h.key, first);
        expect(timers, hasLength(2), reason: 'learned: nothing left to retry');
        expect(h.gets, 4);
      },
    );

    test('gives up after its few attempts', () async {
      final timers = <_FakeTimer>[];
      final h = _Harness(
        viewer.secret,
        self: first,
        failures: 100,
        timers: timers,
      );
      await expectLater(
        h.session.relaySigner(),
        throwsA(isA<RelaySignerUnavailable>()),
      );
      for (var i = 0; i < 10 && timers.length > i; i++) {
        await timers[i].fire();
      }
      expect(timers.map((t) => t.delay), [
        const Duration(seconds: 2),
        const Duration(seconds: 6),
        const Duration(seconds: 15),
      ]);
      expect(h.key, isNull);
      expect(h.gets, 4);
    });

    test('stops when the context changes', () async {
      final timers = <_FakeTimer>[];
      final h = _Harness(
        viewer.secret,
        self: first,
        failures: 100,
        timers: timers,
      );
      await expectLater(
        h.session.relaySigner(),
        throwsA(isA<RelaySignerUnavailable>()),
      );
      h.config.change(viewer.secret, 'https://other.example');
      h.container.read(relaySessionProvider);
      final gets = h.gets;
      await timers.single.fire();
      expect(h.gets, gets, reason: 'the old context asks nothing more');
      expect(timers, hasLength(1));
    });

    test('stops when the session is disposed', () async {
      final timers = <_FakeTimer>[];
      final h = _Harness(
        viewer.secret,
        self: first,
        failures: 100,
        timers: timers,
      );
      await expectLater(
        h.session.relaySigner(),
        throwsA(isA<RelaySignerUnavailable>()),
      );
      h.session.debugDispose();
      expect(timers.single.cancelled, isTrue);
    });
  });
}

class _Harness {
  _Harness(
    String nsec, {
    String? self,
    Map<String, Object?> Function()? document,
    Future<http.Response> Function()? reply,
    int failures = 0,
    List<_FakeTimer>? timers,
  }) : config = _Config(nsec) {
    var remainingFailures = failures;
    session = RelaySessionNotifier(
      retryTimerFactory: (delay, callback) {
        final timer = _FakeTimer(delay, callback);
        timers?.add(timer);
        return timer;
      },
      httpClient: MockClient((request) async {
        if (request.method == 'POST') {
          posts++;
          return http.Response(
            jsonEncode({
              'read_state_snapshot': 1,
              'complete': true,
              'community_id': _community,
              'pubkey': nostr.Keys(nsec).public,
              'snapshot_id': 'a' * 64,
              'events': <Object?>[],
            }),
            200,
          );
        }
        gets++;
        if (reply != null) return reply();
        if (remainingFailures > 0) {
          remainingFailures--;
          return http.Response('unavailable', 503);
        }
        return http.Response(
          jsonEncode(
            document?.call() ??
                {
                  'self': self,
                  'pubkey': 'a' * 64,
                  'read_state_snapshot': {
                    'version': 1,
                    'community_id': _community,
                  },
                },
          ),
          200,
        );
      }),
    );
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_PendingAuth.new),
        relayConfigProvider.overrideWith(() => config),
        relaySessionProvider.overrideWith(() => session),
      ],
    );
    addTearDown(container.dispose);
    container.read(relaySessionProvider);
  }

  final _Config config;
  late final RelaySessionNotifier session;
  late final ProviderContainer container;
  int gets = 0;
  int posts = 0;

  /// The key the session has published for readers that wait on it.
  String? get key => container.read(relaySignerKeyProvider);
}

class _Config extends RelayConfigNotifier {
  _Config(this.nsec);
  final String nsec;

  @override
  RelayConfig build() =>
      RelayConfig(baseUrl: 'https://relay.example', nsec: nsec);

  void change(String nsec, String origin) =>
      state = RelayConfig(baseUrl: origin, nsec: nsec);
}

class _PendingAuth extends AuthNotifier {
  @override
  Future<AuthState> build() => Completer<AuthState>().future;
}

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this._callback);

  final Duration delay;
  final void Function() _callback;
  bool cancelled = false;

  /// Runs the timer's callback and lets the work it starts finish.
  Future<void> fire() async {
    if (cancelled) return;
    _callback();
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled;

  @override
  int get tick => 0;
}
