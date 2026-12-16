import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;
import 'package:buzz/features/channels/agent_activity/working_bots_provider.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/relay/relay.dart';

void main() {
  test('refreshes channel bot roles from live membership updates', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'bot'),
      _membershipEvent(role: 'member'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelBotPubkeysProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(keepAlive.close);

    expect(await container.read(channelBotPubkeysProvider(_channelId).future), {
      _agentPubkey,
    });
    await relaySession.subscribed;
    expect(relaySession.liveFilters.single.kinds, const [39002]);
    expect(relaySession.liveFilters.single.tags['#d'], [_channelId]);
    expect(relaySession.liveFilters.single.tags['#h'], isNull);

    relaySession.emit(_membershipEvent(role: 'member'));
    await _pumpEventQueue();

    expect(
      await container.read(channelBotPubkeysProvider(_channelId).future),
      isEmpty,
    );
  });

  test('reads bot roles from the member list without a second fetch', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'bot'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final members = container.listen(
      channelMembersProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(members.close);
    final bots = container.listen(
      channelBotPubkeysProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(bots.close);

    expect(await container.read(channelBotPubkeysProvider(_channelId).future), {
      _agentPubkey,
    });
    expect(
      (await container.read(
        channelMembersProvider(_channelId).future,
      )).single.role,
      'bot',
    );
    expect(relaySession.fetchCount, 1);
  });

  test('refreshes channel members from live membership updates', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'bot'),
      _membershipEvent(role: 'member'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelMembersProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(keepAlive.close);

    expect(
      (await container.read(
        channelMembersProvider(_channelId).future,
      )).single.role,
      'bot',
    );
    await relaySession.subscribed;

    relaySession.emit(_membershipEvent(role: 'member'));
    await _pumpEventQueue();

    expect(
      (await container.read(
        channelMembersProvider(_channelId).future,
      )).single.role,
      'member',
    );
  });

  test('surfaces bot-role subscription setup failure', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'member'),
    ], subscribeError: StateError('subscription unavailable'));
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelMembershipUpdateProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(keepAlive.close);

    await _pumpEventQueue();

    final state = container.read(channelMembershipUpdateProvider(_channelId));
    expect(state.isReady, isFalse);
    expect(state.error, isA<StateError>());
  });

  test('retries bot-role subscription setup after the relay key recovers', () {
    fakeAsync((async) {
      final relaySession = _MembershipRelaySessionNotifier([
        _membershipEvent(role: 'member'),
      ]);
      var signerReads = 0;
      final container = ProviderContainer(
        overrides: [
          relaySessionProvider.overrideWith(() => relaySession),
          relaySignerProvider.overrideWith((ref) async {
            // NIP-11 answers 503 once, then recovers.
            if (signerReads++ == 0) throw const RelaySignerUnavailable();
            return _relayKey;
          }),
        ],
      );
      addTearDown(container.dispose);
      final keepAlive = container.listen(
        channelMembershipUpdateProvider(_channelId),
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(keepAlive.close);

      async.flushMicrotasks();
      var state = container.read(channelMembershipUpdateProvider(_channelId));
      expect(state.isReady, isFalse);
      expect(state.error, isA<RelaySignerUnavailable>());

      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      state = container.read(channelMembershipUpdateProvider(_channelId));
      expect(signerReads, 2);
      expect(state.isReady, isTrue);
      expect(state.error, isNull);
    });
  });

  test('surfaces terminal bot-role subscription closure', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'member'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelMembershipUpdateProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(keepAlive.close);

    await relaySession.subscribed;
    await _pumpEventQueue();
    expect(
      container.read(channelMembershipUpdateProvider(_channelId)).isReady,
      isTrue,
    );

    relaySession.closeSubscription('unsupported filter');
    await _pumpEventQueue();

    final state = container.read(channelMembershipUpdateProvider(_channelId));
    expect(state.isReady, isFalse);
    expect(state.error, isA<Exception>());
  });

  test('fails closed while bot-role subscription retries', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'member'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelMembershipUpdateProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(keepAlive.close);

    await relaySession.subscribed;
    await _pumpEventQueue();
    expect(
      container.read(channelMembershipUpdateProvider(_channelId)).isReady,
      isTrue,
    );

    relaySession.setSubscriptionStatus(RelaySubscriptionStatus.retrying);
    await _pumpEventQueue();
    expect(
      container.read(channelMembershipUpdateProvider(_channelId)).isReady,
      isFalse,
    );

    relaySession.setSubscriptionStatus(RelaySubscriptionStatus.ready);
    await _pumpEventQueue();
    final recovered = container.read(
      channelMembershipUpdateProvider(_channelId),
    );
    expect(recovered.isReady, isTrue);
    expect(recovered.error, isNull);
  });

  test('disposes the live role subscription without consumers', () async {
    final relaySession = _MembershipRelaySessionNotifier([
      _membershipEvent(role: 'bot'),
    ]);
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => relaySession),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(
      channelBotPubkeysProvider(_channelId),
      (_, _) {},
      fireImmediately: true,
    );

    await container.read(channelBotPubkeysProvider(_channelId).future);
    await relaySession.subscribed;
    keepAlive.close();
    await container.pump();

    expect(relaySession.unsubscribeCount, 1);
  });

  test(
    'does not retain a live role subscription through working bots',
    () async {
      final relaySession = _MembershipRelaySessionNotifier([
        _membershipEvent(role: 'bot'),
      ]);
      final container = ProviderContainer(
        overrides: [
          relaySessionProvider.overrideWith(() => relaySession),
          relaySignerProvider.overrideWith((ref) async => _relayKey),
        ],
      );
      addTearDown(container.dispose);
      final keepAlive = container.listen(
        workingBotPubkeysProvider(_channelId),
        (_, _) {},
        fireImmediately: true,
      );

      await relaySession.subscribed;
      keepAlive.close();
      await container.pump();

      expect(relaySession.unsubscribeCount, 1);
    },
  );

  test('keeps the agent directory while the session reconnects', () async {
    final session = _DirectorySession();
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => session),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(agentDirectoryProvider, (_, _) {});
    addTearDown(sub.close);
    final agent = 'a' * 64;

    expect(
      [
        for (final entry in await container.read(agentDirectoryProvider.future))
          entry.pubkey,
      ],
      [agent],
    );
    session.drop();
    expect(
      [
        for (final entry in await container.read(agentDirectoryProvider.future))
          entry.pubkey,
      ],
      [agent],
    );
    expect(session.fetches, 1);

    // A read that outlives its connection never replaces a newer one.
    final stale = session.holdNext();
    session.goOnline();
    final pending = container.read(agentDirectoryProvider.future);
    session.drop();
    await pending;
    session.agentKey = 'b' * 64;
    session.goOnline();
    await container.read(agentDirectoryProvider.future);
    stale.complete();
    await Future<void>.delayed(Duration.zero);
    session.drop();
    expect(
      [
        for (final entry in await container.read(agentDirectoryProvider.future))
          entry.pubkey,
      ],
      ['b' * 64],
    );
  });

  test('a reconnect that rereads the same names does not notify', () async {
    final session = _DirectorySession();
    final container = ProviderContainer(
      overrides: [
        relaySessionProvider.overrideWith(() => session),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
      ],
    );
    addTearDown(container.dispose);
    var notifications = 0;
    final sub = container.listen(
      agentDirectoryDisplayNamesProvider,
      (_, _) => notifications++,
    );
    addTearDown(sub.close);
    await container.read(agentDirectoryProvider.future);
    expect(container.read(agentDirectoryDisplayNamesProvider), {
      'a' * 64: 'Helper',
    });
    notifications = 0;

    // Every visible message watches these names.
    session.drop();
    await container.read(agentDirectoryProvider.future);
    await _pumpEventQueue();
    session.goOnline();
    await container.read(agentDirectoryProvider.future);
    await _pumpEventQueue();
    container.read(agentDirectoryDisplayNamesProvider);
    expect(session.fetches, 2);
    expect(notifications, 0);

    session.agentKey = 'b' * 64;
    session.drop();
    session.goOnline();
    await container.read(agentDirectoryProvider.future);
    await _pumpEventQueue();
    expect(container.read(agentDirectoryDisplayNamesProvider), {
      'b' * 64: 'Helper',
    });
    expect(notifications, 1);
    expect(
      () => container.read(agentDirectoryDisplayNamesProvider)['c'] = 'x',
      throwsUnsupportedError,
    );
  });

  test(
    'names, pictures and agent keys hold while a reconnect rereads',
    () async {
      final session = _DirectorySession();
      final container = ProviderContainer(
        overrides: [
          relaySessionProvider.overrideWith(() => session),
          relaySignerProvider.overrideWith((ref) async => _relayKey),
        ],
      );
      addTearDown(container.dispose);
      final agent = 'a' * 64;
      final seen = <String, List<Object?>>{};
      void track<T>(String name, ProviderListenable<T> provider) {
        final sub = container.listen(
          provider,
          (_, next) => seen.putIfAbsent(name, () => []).add(next),
        );
        addTearDown(sub.close);
      }

      track('name', agentDirectoryDisplayNamesProvider.select((m) => m[agent]));
      track('picture', agentDirectoryPicturesProvider.select((m) => m[agent]));
      track(
        'agent',
        knownAgentPubkeysProvider.select((s) => s.contains(agent)),
      );
      await container.read(agentDirectoryProvider.future);
      await _pumpEventQueue();
      expect(
        container.read(agentDirectoryDisplayNamesProvider)[agent],
        'Helper',
      );
      expect(container.read(knownAgentPubkeysProvider), contains(agent));
      seen.clear();

      // Hold the reread, so the directory is still loading when they rebuild.
      session.drop();
      await _pumpEventQueue();
      final held = session.holdNext();
      session.goOnline();
      await _pumpEventQueue();
      expect(container.read(agentDirectoryProvider).isLoading, isTrue);
      expect(seen, isEmpty);
      held.complete();
      await container.read(agentDirectoryProvider.future);
      await _pumpEventQueue();
      expect(seen, isEmpty);
      // Two directory reads, and the owner reads the agent keys wait on.
      expect(session.fetches, 4);
    },
  );

  test('blank profile labels defer to the directory label', () {
    const pubkey = 'deadbeef0123456789';

    expect(
      mentionNamesWithDirectoryLabels(
        mentionPubkeys: const [pubkey],
        profileMentionNames: const {pubkey: '  '},
        directoryDisplayNames: const {pubkey: 'Directory bot'},
        agentMentionPubkeys: const {pubkey},
      ),
      const {pubkey: 'Directory bot'},
    );
  });
}

const _channelId = '11111111-1111-4111-8111-111111111111';

/// The relay's own key, which signs member lists.
const _relayKey = 'relay';
const _agentPubkey =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

NostrEvent _membershipEvent({required String role}) => NostrEvent(
  id: 'membership-$role',
  pubkey: _relayKey,
  createdAt: 1,
  kind: 39002,
  tags: [
    ['d', _channelId],
    ['h', _channelId],
    ['p', _agentPubkey, 'wss://relay.example', role],
  ],
  content: '',
  sig: 'sig',
);

Future<void> _pumpEventQueue() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _MembershipRelaySessionNotifier extends RelaySessionNotifier {
  final List<NostrEvent> _memberships;
  final Object? subscribeError;
  final List<NostrFilter> liveFilters = [];
  final List<_LiveSubscription> _subscriptions = [];
  final Completer<void> _subscribed = Completer<void>();
  var unsubscribeCount = 0;
  var fetchCount = 0;
  var _membershipIndex = 0;

  _MembershipRelaySessionNotifier(this._memberships, {this.subscribeError});

  Future<void> get subscribed => _subscribed.future;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    fetchCount++;
    return [_memberships[_membershipIndex++]];
  }

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    if (subscribeError case final error?) throw error;
    liveFilters.add(filter);
    final subscription = _LiveSubscription(
      filter,
      onEvent,
      onClosed,
      onStatusChanged,
    );
    _subscriptions.add(subscription);
    onStatusChanged(RelaySubscriptionStatus.ready);
    if (!_subscribed.isCompleted) _subscribed.complete();
    return () {
      unsubscribeCount++;
      _subscriptions.remove(subscription);
    };
  }

  void emit(NostrEvent event) {
    for (final subscription in List.of(_subscriptions)) {
      if (_matches(subscription.filter, event)) {
        subscription.onEvent(event);
      }
    }
  }

  void closeSubscription(String message) {
    for (final subscription in List.of(_subscriptions)) {
      subscription.onClosed?.call(message);
    }
  }

  void setSubscriptionStatus(RelaySubscriptionStatus status) {
    for (final subscription in List.of(_subscriptions)) {
      subscription.onStatusChanged?.call(status);
    }
  }
}

class _LiveSubscription {
  final NostrFilter filter;
  final void Function(NostrEvent) onEvent;
  final void Function(String message)? onClosed;
  final void Function(RelaySubscriptionStatus status)? onStatusChanged;

  const _LiveSubscription(
    this.filter,
    this.onEvent,
    this.onClosed,
    this.onStatusChanged,
  );
}

bool _matches(NostrFilter filter, NostrEvent event) {
  if (!filter.kinds.contains(event.kind)) return false;
  return filter.tags.entries.every((entry) {
    final tagName = entry.key.substring(1);
    return event.tags.any(
      (tag) =>
          tag.isNotEmpty &&
          tag.first == tagName &&
          tag.skip(1).any(entry.value.contains),
    );
  });
}

/// A session whose directory read finds one agent, and which can drop.
class _DirectorySession extends RelaySessionNotifier {
  var fetches = 0;
  var agentKey = 'a' * 64;
  Completer<void>? _held;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  void drop() => state = const SessionState(status: SessionStatus.disconnected);
  void goOnline() =>
      state = const SessionState(status: SessionStatus.connected);

  /// Holds the next directory read until the returned completer completes.
  Completer<void> holdNext() => _held = Completer<void>();

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (state.status != SessionStatus.connected) throw StateError('offline');
    fetches++;
    final key = agentKey;
    if (_held case final held?) {
      _held = null;
      await held.future;
    }
    return [
      NostrEvent(
        id: 'agent-profile',
        pubkey: key,
        createdAt: 1700000000,
        kind: 10100,
        tags: const [],
        content: '{"display_name":"Helper","respond_to":"anyone"}',
        sig: 'sig',
      ),
    ];
  }
}
