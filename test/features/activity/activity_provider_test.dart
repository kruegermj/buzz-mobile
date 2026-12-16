import 'package:buzz/app.dart';
import 'package:buzz/features/activity/activity_page.dart';
import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/shared/auth/auth.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:async';

import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/features/channels/thread_follows/thread_follows_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Records subscriptions and DM history queries for Activity projection tests.
class _RecordingSessionNotifier extends RelaySessionNotifier {
  final List<List<String>> dmQueries = [];
  final List<int> queryFilterCounts = [];
  final List<NostrEvent> _history = [];
  final List<({NostrFilter filter, void Function(NostrEvent) onEvent})>
  _subscriptions = [];
  Completer<void>? mentionFetchGate;

  /// Holds the next HTTP query's answer, which describes the relay as of when
  /// it was asked, until it completes.
  Completer<void>? heldQuery;

  /// Fails the group-mention (`#g`) filter's read, by either transport,
  /// while the rest of a refresh reads as usual.
  bool failGroupRead = false;

  /// Fails the reads of pages past the first (those with an `until`), by
  /// either transport.
  bool failPages = false;

  /// How many `#g` filters were read on their own, which a refresh does not
  /// do: it asks for them with the rest, in one batch.
  int groupFetchCount = 0;
  bool failNextMentionFetch = false;
  bool failNextQueryRelay = false;
  // Both history transports fail while set, as when the relay is unreachable.
  bool failHistory = false;

  /// Fails only DM (`#h`) reads, so a refresh loads everything else.
  bool failDmHistory = false;
  int mentionFetchCount = 0;
  int activeMentionFetches = 0;
  int maxActiveMentionFetches = 0;
  Completer<void>? hiddenSubscribeGate;
  bool failNextHiddenSubscribe = false;
  int hiddenUnsubscribeCount = 0;
  // Per-batch gates keyed by hidden-subscribe call order (0-based), so a test
  // can park an individual batch's REQ while letting earlier ones settle.
  final Map<int, Completer<void>> hiddenSubscribeGatesByCall = {};
  int hiddenSubscribeCallCount = 0;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  void setStatus(SessionState next) => state = next;

  /// The relay no longer has [event].
  void forget(NostrEvent event) => _history.remove(event);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (failHistory) throw StateError('relay unavailable');
    if (failPages && filter.until != null) throw StateError('page failed');
    final h = filter.tags['#h'];
    if (filter.tags.containsKey('#g')) {
      groupFetchCount += 1;
      if (failGroupRead) throw StateError('group read failed');
    }
    if (h != null && failDmHistory) throw StateError('DM read failed');
    if (h != null) dmQueries.add(h);
    final isMentionFetch =
        filter.tags.containsKey('#p') && filter.kinds.contains(40002);
    if (isMentionFetch) {
      mentionFetchCount += 1;
      activeMentionFetches += 1;
      if (activeMentionFetches > maxActiveMentionFetches) {
        maxActiveMentionFetches = activeMentionFetches;
      }
      try {
        final gate = mentionFetchGate;
        if (gate != null) await gate.future;
        if (failNextMentionFetch) {
          failNextMentionFetch = false;
          throw StateError('transient mention history failure');
        }
      } finally {
        activeMentionFetches -= 1;
      }
    }
    return _window(filter);
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    queryFilterCounts.add(filters.length);
    if (failHistory) throw StateError('relay unavailable');
    if (failPages && filters.any((f) => f.until != null)) {
      throw StateError('page failed');
    }
    if (failDmHistory && filters.any((f) => f.tags.containsKey('#h'))) {
      throw StateError('DM read failed');
    }
    if (failGroupRead && filters.any((f) => f.tags.containsKey('#g'))) {
      throw StateError('group read failed');
    }
    if (failNextQueryRelay) {
      failNextQueryRelay = false;
      throw StateError('transient HTTP query failure');
    }
    for (final filter in filters) {
      final h = filter.tags['#h'];
      if (h != null) dmQueries.add(h);
    }
    final isMentionFetch = filters.any(
      (filter) => filter.tags.containsKey('#p') && filter.kinds.contains(40002),
    );
    if (isMentionFetch) {
      mentionFetchCount += 1;
      activeMentionFetches += 1;
      if (activeMentionFetches > maxActiveMentionFetches) {
        maxActiveMentionFetches = activeMentionFetches;
      }
      try {
        final gate = mentionFetchGate;
        if (gate != null) await gate.future;
        if (failNextMentionFetch) {
          failNextMentionFetch = false;
          throw StateError('transient mention history failure');
        }
      } finally {
        activeMentionFetches -= 1;
      }
    }
    // Like the production bridge: each filter's results, concatenated.
    final answer = [for (final filter in filters) ..._window(filter)];
    final held = heldQuery;
    heldQuery = null;
    if (held != null) await held.future;
    return answer;
  }

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async {
    // A hidden-DM resurface subscription carries the full channel-message kind
    // set plus an `#h` tag; the visible-DM sub uses only kind 9. Batching and
    // teardown assertions look only at the hidden-DM subscriptions.
    final isHidden =
        filter.tags.containsKey('#h') &&
        filter.kinds.length == EventKind.channelMessageEventKinds.length;
    if (isHidden) {
      final callIndex = hiddenSubscribeCallCount++;
      final perCallGate = hiddenSubscribeGatesByCall[callIndex];
      if (perCallGate != null) await perCallGate.future;
      final gate = hiddenSubscribeGate;
      if (gate != null) await gate.future;
      if (failNextHiddenSubscribe) {
        failNextHiddenSubscribe = false;
        throw StateError('relay rejected hidden-DM subscription');
      }
    }
    final subscription = (filter: filter, onEvent: onEvent);
    _subscriptions.add(subscription);
    return () {
      if (isHidden) hiddenUnsubscribeCount += 1;
      _subscriptions.remove(subscription);
    };
  }

  /// The `#h` value lists of every registered hidden-DM subscription, in order.
  List<List<String>> get hiddenDmSubscriptionBatches => [
    for (final subscription in _subscriptions)
      if (subscription.filter.tags.containsKey('#h') &&
          subscription.filter.kinds.length ==
              EventKind.channelMessageEventKinds.length)
        subscription.filter.tags['#h']!,
  ];

  /// The `#h` value lists of every registered visible-DM subscription (kind 9
  /// only), in order.
  List<List<String>> get visibleDmSubscriptionBatches => [
    for (final subscription in _subscriptions)
      if (subscription.filter.tags.containsKey('#h') &&
          subscription.filter.kinds.length == 1 &&
          subscription.filter.kinds.single == 9)
        subscription.filter.tags['#h']!,
  ];

  void emit(NostrEvent event) {
    _history.add(event);
    for (final subscription in List.of(_subscriptions)) {
      if (_matches(subscription.filter, event)) {
        subscription.onEvent(event);
      }
    }
  }

  void seed(NostrEvent event) => _history.add(event);

  /// The relay stops returning [id], as after an approval is acted on.
  void unseed(String id) => _history.removeWhere((event) => event.id == id);

  /// The newest [NostrFilter.limit] matches, as a relay returns them.
  List<NostrEvent> _window(NostrFilter filter) =>
      (_history.where((event) => _matches(filter, event)).toList()
            ..sort((a, b) {
              final time = b.createdAt.compareTo(a.createdAt);
              return time != 0 ? time : a.id.compareTo(b.id);
            }))
          .take(filter.limit)
          .toList();

  bool _matches(NostrFilter filter, NostrEvent event) {
    if (!filter.kinds.contains(event.kind)) return false;
    final until = filter.until;
    if (until != null && event.createdAt > until) return false;
    final beforeId = filter.extensions['before_id'] as String?;
    if (beforeId != null &&
        event.createdAt == until &&
        event.id.compareTo(beforeId) <= 0) {
      return false;
    }
    for (final entry in filter.tags.entries) {
      final tagName = entry.key.startsWith('#')
          ? entry.key.substring(1)
          : entry.key;
      final matchesTag = event.tags.any(
        (tag) =>
            tag.length > 1 && tag[0] == tagName && entry.value.contains(tag[1]),
      );
      if (!matchesTag) return false;
    }
    return true;
  }
}

/// Channels provider that starts loading and resolves on demand, modelling a
/// cold start where the channel list arrives after Activity's first fetch.
class _LateChannelsNotifier extends ChannelsNotifier {
  final Completer<List<Channel>> _completer = Completer<List<Channel>>();

  @override
  Future<List<Channel>> build() => _completer.future;

  void resolve(List<Channel> channels) => _completer.complete(channels);
}

class _FixedRelayConfigNotifier extends RelayConfigNotifier {
  @override
  RelayConfig build() =>
      const RelayConfig(baseUrl: 'https://relay.example', nsec: null);
}

const _hexMe =
    '1111111111111111111111111111111111111111111111111111111111111111';
const _hexAlice =
    '2222222222222222222222222222222222222222222222222222222222222222';

Channel _dmChannel(String id) => Channel(
  id: id,
  name: 'dm',
  channelType: 'dm',
  visibility: 'private',
  description: '',
  createdBy: 'x',
  createdAt: DateTime(2025),
  memberCount: 2,
  isMember: true,
);

NostrEvent _mentionEvent(String id, int createdAt) => NostrEvent(
  id: id,
  pubkey: 'other_pk',
  createdAt: createdAt,
  kind: 40002,
  tags: const [
    ['p', 'me_pk'],
    ['h', 'channel-1'],
  ],
  content: 'Hello from the live relay',
  sig: '',
);

Future<void> _waitFor(bool Function() predicate) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Condition was not reached before timeout');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('refetches and includes DMs when channels resolve after first '
      'fetch (cold start)', () async {
    final session = _RecordingSessionNotifier();
    final channels = _LateChannelsNotifier();
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(() => channels),
      ],
    );
    addTearDown(container.dispose);

    // Cold start: channels still loading, so the first fetch has no DM ids.
    await container.read(activityProvider.future);
    expect(session.dmQueries, isEmpty);
    expect(session.queryFilterCounts, [3]);

    // Channel list resolves with a DM → Activity must rebuild and query it.
    channels.resolve([_dmChannel('dm1')]);
    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);

    expect(session.dmQueries, hasLength(1));
    expect(session.dmQueries.single, ['dm1']);
    expect(session.queryFilterCounts, [3, 4]);
  });

  test('does not query DMs when the resolved channel list has none', () async {
    final session = _RecordingSessionNotifier();
    final channels = _LateChannelsNotifier();
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(() => channels),
      ],
    );
    addTearDown(container.dispose);

    await container.read(activityProvider.future);
    channels.resolve(const []);
    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);

    expect(session.dmQueries, isEmpty);
  });

  test(
    'reads the feed once per reconnect, not once per socket state',
    () async {
      final session = _RecordingSessionNotifier()
        ..seed(_mentionEvent('mention', 1_700_000_001));
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(const <Channel>[]),
          ),
        ],
      );
      addTearDown(container.dispose);
      final sub = container.listen(activityProvider, (_, _) {});
      addTearDown(sub.close);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await Future<void>.delayed(Duration.zero);
      await container.read(activityProvider.future);
      final settled = session.mentionFetchCount;

      // Like a resume after the background grace period.
      for (final next in const [
        SessionState(status: SessionStatus.disconnected),
        SessionState(status: SessionStatus.reconnecting),
        SessionState(status: SessionStatus.reconnecting, reconnectAttempt: 1),
        SessionState(status: SessionStatus.connected),
      ]) {
        session.setStatus(next);
        await Future<void>.delayed(Duration.zero);
      }
      final feed = await container.read(activityProvider.future);

      expect(session.mentionFetchCount, settled + 1);
      expect(feed.mentions.map((item) => item.id), ['mention']);
    },
  );

  test('falls back to websocket history when the HTTP batch fails', () async {
    final session = _RecordingSessionNotifier()
      ..seed(_mentionEvent('fallback-mention', 1_700_000_001))
      ..failNextQueryRelay = true;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    final feed = await container.read(activityProvider.future);

    expect(session.queryFilterCounts, [3]);
    expect(session.mentionFetchCount, 1);
    expect(feed.mentions.map((item) => item.id), ['fallback-mention']);
  });

  test('a feed whose history reads fail is marked incomplete', () async {
    final session = _RecordingSessionNotifier()
      ..seed(_mentionEvent('mention', 1_700_000_001));
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(activityProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(channelsProvider.future);
    final loaded = await container.read(activityProvider.future);
    expect(loaded.complete, isTrue);
    expect(loaded.mentions.map((item) => item.id), ['mention']);

    session.failHistory = true;
    container.invalidate(activityProvider);
    final failed = await container.read(activityProvider.future);

    // Nothing could be read, so what the feed showed stays, as incomplete.
    expect(failed.complete, isFalse);
    expect(failed.mentions.map((item) => item.id), ['mention']);
  });

  test('a feed rebuilt for another account does not keep what the last '
      'account showed', () async {
    // A message in a DM is activity for whoever the viewer is.
    final session = _RecordingSessionNotifier()
      ..seed(
        NostrEvent(
          id: 'dm-message',
          pubkey: 'other_pk',
          createdAt: 1_700_000_001,
          kind: 9,
          tags: const [
            ['h', 'dm-1'],
          ],
          content: 'hello',
          sig: '',
        ),
      );
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWith((ref) => ref.watch(_pubkeyProvider)),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier([_dmChannel('dm-1')]),
        ),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(activityProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(channelsProvider.future);
    final loaded = await container.read(activityProvider.future);
    expect(loaded.activity.map((item) => item.id), ['dm-message']);

    session.failHistory = true;
    container.read(_pubkeyProvider.notifier).set('third_pk');
    final failed = await container.read(activityProvider.future);
    expect(failed.complete, isFalse);
    expect(failed.isEmpty, isTrue);
  });

  test('a workflow owner attribution is not a mention of the owner', () async {
    NostrEvent workflowMessage(String id, List<List<String>> mentions) =>
        NostrEvent(
          id: id,
          pubkey: 'relay_pk',
          createdAt: 1_700_000_001,
          kind: 9,
          tags: [
            ['p', 'me_pk', '', 'owner'],
            ['h', 'channel-1'],
            ['buzz:workflow', 'true'],
            ['buzz:workflow-owner', 'me_pk'],
            ...mentions,
          ],
          content: 'workflow output',
          sig: '',
        );
    final session = _RecordingSessionNotifier()
      ..seed(
        workflowMessage('mentions-agent', [
          ['p', 'agent_pk'],
        ]),
      )
      ..seed(
        workflowMessage('mentions-owner', [
          ['p', 'me_pk'],
        ]),
      );
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    final feed = await container.read(activityProvider.future);

    expect(feed.mentions.map((item) => item.id), ['mentions-owner']);
  });

  test('quiet agent messages never become Activity items', () async {
    NostrEvent mention(String id, {bool quiet = false, int at = 0}) =>
        NostrEvent(
          id: id,
          pubkey: 'agent_pk',
          createdAt: 1_700_000_001 + at,
          kind: 9,
          tags: [
            ['p', 'me_pk'],
            ['h', 'channel-1'],
            if (quiet) ['audience', 'agents'],
          ],
          content: 'progress',
          sig: '',
        );
    // A full mention window of quiet messages hides the older real one.
    // The real mention shares the boundary second with quiet ones that sort
    // before it, so a one-second-back cursor would skip it.
    final session = _RecordingSessionNotifier()..seed(mention('z-mention'));
    for (var i = 0; i < 50; i++) {
      session.seed(
        mention(
          'quiet-${i.toString().padLeft(2, '0')}',
          quiet: true,
          at: i < 5 ? 0 : i,
        ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    final feed = await container.read(activityProvider.future);

    expect(feed.all.map((item) => item.id), ['z-mention']);
    expect(container.read(inboxItemsProvider).map((item) => item.id), [
      'z-mention',
    ]);
  });

  test('paging past quiet mentions refills only up to the limit', () async {
    NostrEvent mention(String id, int at, {bool quiet = false}) => NostrEvent(
      id: id,
      pubkey: 'agent_pk',
      createdAt: 1_700_000_000 + at,
      kind: 9,
      tags: [
        ['p', 'me_pk'],
        ['h', 'channel-1'],
        if (quiet) ['audience', 'agents'],
      ],
      content: 'hi',
      sig: '',
    );
    // The newest window holds one quiet mention and 49 real ones; a full
    // window of older real mentions sits behind it.
    final session = _RecordingSessionNotifier()
      ..seed(mention('quiet', 1000, quiet: true));
    for (var i = 0; i < 49; i++) {
      session.seed(mention('new-$i', 900 + i));
    }
    for (var i = 0; i < 50; i++) {
      session.seed(mention('old-$i', 100 + i));
    }
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    final feed = await container.read(activityProvider.future);

    expect(feed.mentions, hasLength(50));
    expect(feed.mentions.map((item) => item.id), contains('old-49'));
    expect(feed.mentions.map((item) => item.id), isNot(contains('old-48')));
  });

  test(
    'an addressed DM mention counts once toward the mention window',
    () async {
      NostrEvent mention(String id, int at, {bool quiet = false}) => NostrEvent(
        id: id,
        pubkey: 'agent_pk',
        createdAt: 1_700_000_000 + at,
        kind: 9,
        tags: [
          ['p', 'me_pk'],
          ['h', 'dm-1'],
          if (quiet) ['audience', 'agents'],
        ],
        content: 'hi',
        sig: '',
      );
      // The DM filter returns the newest DM mentions a second time.
      final session = _RecordingSessionNotifier()
        ..seed(mention('quiet', 1000, quiet: true))
        ..seed(mention('older', 1));
      for (var i = 0; i < 49; i++) {
        session.seed(mention('new-$i', 900 + i));
      }
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier([_dmChannel('dm-1')]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      final feed = await container.read(activityProvider.future);

      expect(feed.mentions, hasLength(50));
      expect(feed.mentions.map((item) => item.id), contains('older'));
    },
  );

  group('paging past quiet messages per source', () {
    NostrEvent message(
      String id,
      int at, {
      required String channel,
      bool mention = true,
      bool quiet = false,
    }) => NostrEvent(
      id: id,
      pubkey: 'agent_pk',
      createdAt: 1_700_000_000 + at,
      kind: 9,
      tags: [
        if (mention) ['p', 'me_pk'],
        ['h', channel],
        if (quiet) ['audience', 'agents'],
      ],
      content: 'hi',
      sig: '',
    );
    Future<HomeFeedResponse> load(_RecordingSessionNotifier session) async {
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier([_dmChannel('dm-1')]),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      return container.read(activityProvider.future);
    }

    test('a DM window full of quiet messages is refilled', () async {
      final session = _RecordingSessionNotifier()
        ..seed(message('dm-older', 1, channel: 'dm-1', mention: false));
      for (var i = 0; i < 30; i++) {
        session.seed(
          message('dm-quiet-$i', 100 + i, channel: 'dm-1', quiet: true),
        );
      }
      final feed = await load(session);
      expect(feed.activity.map((item) => item.id), ['dm-older']);
    });

    test('overlapping matches past a window stay on later pages', () async {
      // 50 quiet channel mentions fill the mention window. 30 older quiet DM
      // mentions match it too, through the DM filter, and fill its next page
      // with 20 more quiet channel mentions, so the real one is a page later.
      final session = _RecordingSessionNotifier()
        ..seed(message('real', 1, channel: 'channel-1'));
      for (var i = 0; i < 20; i++) {
        session.seed(
          message('older-quiet-$i', 20 + i, channel: 'channel-1', quiet: true),
        );
      }
      for (var i = 0; i < 50; i++) {
        session.seed(
          message('quiet-$i', 500 + i, channel: 'channel-1', quiet: true),
        );
      }
      for (var i = 0; i < 30; i++) {
        session.seed(
          message('dm-quiet-$i', 100 + i, channel: 'dm-1', quiet: true),
        );
      }
      final feed = await load(session);
      expect(feed.mentions.map((item) => item.id), ['real']);
    });

    test('a group window full of mentions from before a join is refilled, '
        'and only the ones that count fill it', () async {
      // The viewer joined group A first and group B later. Fifty newer
      // mentions of B predate the viewer's join of B, so none addresses it;
      // the one mention of A that does is older than all of them, a page
      // further on. Counting them against the window would hide it.
      const groupA = '22222222-2222-4222-8222-222222222222';
      const groupB = '33333333-3333-4333-8333-333333333333';
      const joinedA = 1_700_000_050;
      const joinedB = 1_700_000_900;
      NostrEvent mention(String id, int at, String group) => NostrEvent(
        id: id,
        pubkey: 'agent_pk',
        createdAt: 1_700_000_000 + at,
        kind: 9,
        tags: [
          ['h', 'channel-1'],
          ['g', group],
        ],
        content: 'hi',
        sig: '',
      );
      final session = _RecordingSessionNotifier()
        ..seed(mention('older-for-a', 100, groupA));
      for (var i = 0; i < 50; i++) {
        session.seed(mention('early-b-$i', 200 + i, groupB));
      }
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(const <Channel>[]),
          ),
          myMentionableGroupsProvider.overrideWithValue({
            groupA: joinedA,
            groupB: joinedB,
          }),
        ],
      );
      addTearDown(container.dispose);
      await container.read(channelsProvider.future);
      final feed = await container.read(activityProvider.future);
      expect(feed.mentions.map((item) => item.id), ['older-for-a']);
    });

    group('group mentions read with the rest of the feed', () {
      const groupA = '22222222-2222-4222-8222-222222222222';
      NostrEvent mention(String id, int at) => NostrEvent(
        id: id,
        pubkey: 'agent_pk',
        createdAt: at,
        kind: 9,
        tags: const [
          ['h', 'channel-1'],
          ['g', groupA],
        ],
        content: 'hi',
        sig: '',
      );

      Future<(ProviderContainer, _RecordingSessionNotifier, _Scope)> start(
        Iterable<NostrEvent> history,
        int joinedAt,
      ) async {
        final session = _RecordingSessionNotifier();
        history.forEach(session.seed);
        final container = ProviderContainer(
          overrides: [
            relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
            myPubkeyProvider.overrideWithValue('me_pk'),
            relaySessionProvider.overrideWith(() => session),
            channelsProvider.overrideWith(
              () => _FixedChannelsNotifier(const <Channel>[]),
            ),
            myMentionableGroupsProvider.overrideWith(
              (ref) => ref.watch(_scopeProvider),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(_scopeProvider.notifier).join(groupA, joinedAt);
        await container.read(channelsProvider.future);
        return (container, session, container.read(_scopeProvider.notifier));
      }

      List<String> shown(ProviderContainer container) => [
        for (final item
            in container.read(activityProvider).value?.mentions ?? const [])
          item.id,
      ];

      test('are one more filter of the same batch', () async {
        final (container, session, _) = await start([
          mention('group-mention', 1_700_000_100),
        ], 1_700_000_000);
        final feed = await container.read(activityProvider.future);
        expect(feed.mentions.map((item) => item.id), ['group-mention']);
        expect(feed.complete, isTrue);
        // Three addressed filters and the groups': one batch, no read of its
        // own.
        expect(session.queryFilterCounts, [4]);
        expect(session.groupFetchCount, 0);
      });

      test('a failed read keeps what the filter showed and reads as '
          'incomplete, and a read that succeeds can drop it', () async {
        final direct = NostrEvent(
          id: 'direct',
          pubkey: 'agent_pk',
          createdAt: 1_700_000_200,
          kind: 9,
          tags: const [
            ['h', 'channel-1'],
            ['p', 'me_pk'],
          ],
          content: 'hello',
          sig: '',
        );
        final groupMention = mention('group-mention', 1_700_000_100);
        final (container, session, _) = await start([
          groupMention,
          direct,
        ], 1_700_000_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), ['direct', 'group-mention']);

        // The groups' filter fails; the others read as usual. What it showed
        // stays, and the feed says it is not complete.
        session.failGroupRead = true;
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), ['direct', 'group-mention']);
        expect(container.read(activityProvider).value!.complete, isFalse);

        // Read again, and the mention is gone from the relay: it goes.
        session.failGroupRead = false;
        session.forget(groupMention);
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), ['direct']);
        expect(container.read(activityProvider).value!.complete, isTrue);
      });

      test('a failed read keeps no mention from before a later join, and the '
          'same classification applies as to a fresh read', () async {
        final (container, session, scope) = await start([
          mention('group-mention', 1_700_000_100),
        ], 1_700_000_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), ['group-mention']);

        // The viewer leaves and rejoins: the mention is from before its join.
        // The read of the groups fails, and what it showed is judged again.
        session.failGroupRead = true;
        scope.join(groupA, 1_700_000_500);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), isEmpty);
        expect(container.read(activityProvider).value!.complete, isFalse);
      });

      test('a connection that comes back on the same account keeps what a '
          'failed read could not read again', () async {
        final (container, session, _) = await start([
          mention('group-mention', 1_700_000_100),
        ], 1_700_000_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), ['group-mention']);

        session.failGroupRead = true;
        session.setStatus(
          const SessionState(status: SessionStatus.disconnected),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        session.setStatus(const SessionState(status: SessionStatus.connected));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(shown(container), ['group-mention']);
        expect(container.read(activityProvider).value!.complete, isFalse);
      });

      test('a failed read of the groups fills its window with the mentions '
          'that count, not those from before a join', () async {
        const groupB = '33333333-3333-4333-8333-333333333333';
        NostrEvent post(String id, int at, String group) => NostrEvent(
          id: id,
          pubkey: 'agent_pk',
          createdAt: at,
          kind: 9,
          tags: [
            ['h', 'channel-1'],
            ['g', group],
          ],
          content: 'hi',
          sig: '',
        );
        // Fifty mentions of group B, all from before its join, are the newest;
        // ten of group A, which counts, are older.
        final (container, session, scope) = await start([
          for (var i = 0; i < 10; i++) post('a$i', 1_700_000_100 + i, groupA),
          for (var i = 0; i < 50; i++) post('b$i', 1_700_010_000 + i, groupB),
        ], 1_700_000_000);
        scope.join(groupB, 1_700_900_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), hasLength(10));

        session.failGroupRead = true;
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), hasLength(10));
        expect(container.read(activityProvider).value!.complete, isFalse);
      });

      test('a failed read of every source keeps fifty mentions that two '
          'filters both matched, not twenty-five', () async {
        NostrEvent both(int i) => NostrEvent(
          id: 'both$i',
          pubkey: 'agent_pk',
          createdAt: 1_700_000_100 + i,
          kind: 9,
          tags: const [
            ['h', 'channel-1'],
            ['p', 'me_pk'],
            ['g', groupA],
          ],
          content: 'hi',
          sig: '',
        );
        final (container, session, _) = await start([
          for (var i = 0; i < 50; i++) both(i),
        ], 1_700_000_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), hasLength(50));

        session.failHistory = true;
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), hasLength(50));
        expect(container.read(activityProvider).value!.complete, isFalse);
      });

      test('a failed read of the groups keeps fifty mentions under the '
          'newest twenty-five from before a join', () async {
        const groupB = '33333333-3333-4333-8333-333333333333';
        NostrEvent post(String id, int at, String group) => NostrEvent(
          id: id,
          pubkey: 'agent_pk',
          createdAt: at,
          kind: 9,
          tags: [
            ['h', 'channel-1'],
            ['g', group],
          ],
          content: 'hi',
          sig: '',
        );
        final (container, session, scope) = await start([
          for (var i = 0; i < 50; i++) post('a$i', 1_700_000_100 + i, groupA),
          for (var i = 0; i < 25; i++) post('b$i', 1_700_010_000 + i, groupB),
        ], 1_700_000_000);
        scope.join(groupB, 1_700_900_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), hasLength(50));

        session.failGroupRead = true;
        await container.read(activityProvider.notifier).refresh();
        expect(shown(container), hasLength(50));
      });

      test('a source whose older page fails to read stays within its limit '
          'refresh after refresh', () async {
        const groupB = '33333333-3333-4333-8333-333333333333';
        NostrEvent post(String id, int at, String group) => NostrEvent(
          id: id,
          pubkey: 'agent_pk',
          createdAt: at,
          kind: 9,
          tags: [
            ['h', 'channel-1'],
            ['g', group],
          ],
          content: 'hi',
          sig: '',
        );
        // Eighty mentions of group A, which the viewer joined first. Group B
        // was joined much later: its twenty-five newest mentions are all from
        // before the join, so they fill the first page and count for nothing.
        final (container, session, scope) = await start([
          for (var i = 0; i < 80; i++) post('a$i', 1_700_000_100 + i, groupA),
          for (var i = 0; i < 25; i++) post('b$i', 1_700_010_000 + i, groupB),
        ], 1_700_000_000);
        scope.join(groupB, 1_700_900_000);
        container.listen(activityProvider, (_, _) {});
        await container.read(activityProvider.future);
        expect(shown(container), hasLength(50));

        session.failPages = true;
        for (var round = 1; round <= 3; round++) {
          for (var i = 0; i < 25; i++) {
            session.seed(
              post('n$round-$i', 1_700_005_000 + round * 100 + i, groupA),
            );
          }
          await container.read(activityProvider.notifier).refresh();
          // The newest twenty-five are the round's; the rest are the newest
          // that the page that failed would have held, up to the limit.
          expect(shown(container), hasLength(50), reason: 'round $round');
          expect(container.read(activityProvider).value!.complete, isFalse);
        }
      });

      test('only the ones from after the viewer joined count', () async {
        final (container, _, _) = await start([
          mention('before-join', 1_700_000_110),
          mention('after-join', 1_700_000_150),
        ], 1_700_000_120);
        await container.read(activityProvider.future);
        expect(shown(container), ['after-join']);
      });
    });

    test('a DM-only event never moves the mention cursor', () async {
      // The mention window: one quiet and 49 real channel mentions. An
      // older addressed DM comes back only through the DM filter, and a
      // real channel mention sits between it and the window.
      final session = _RecordingSessionNotifier()
        ..seed(message('quiet', 1000, channel: 'channel-1', quiet: true))
        ..seed(message('gap', 500, channel: 'channel-1'))
        ..seed(message('dm-old', 100, channel: 'dm-1'));
      for (var i = 0; i < 49; i++) {
        session.seed(message('new-$i', 900 + i, channel: 'channel-1'));
      }
      final feed = await load(session);
      expect(feed.mentions.map((item) => item.id), contains('gap'));
    });
  });

  test(
    'refreshes the inbox projection when addressed activity arrives',
    () async {
      final session = _RecordingSessionNotifier();
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(const <Channel>[]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await _waitFor(
        () => session._subscriptions.any(
          (subscription) =>
              subscription.filter.tags['#p']?.contains('me_pk') == true,
        ),
      );
      expect(container.read(inboxItemsProvider), isEmpty);

      session.emit(
        const NostrEvent(
          id: 'live-mention',
          pubkey: 'other_pk',
          createdAt: 1_700_000_000,
          kind: 40002,
          tags: [
            ['p', 'me_pk'],
            ['h', 'channel-1'],
          ],
          content: 'Hello from the live relay',
          sig: '',
        ),
      );
      await _waitFor(
        () => container
            .read(inboxItemsProvider)
            .any((item) => item.id == 'live-mention'),
      );

      expect(container.read(inboxItemsProvider).single.id, 'live-mention');
    },
  );

  testWidgets(
    'authenticated shell resurfaces hidden DMs without opening Inbox',
    (tester) async {
      const self =
          '1111111111111111111111111111111111111111111111111111111111111111';
      const alice =
          '2222222222222222222222222222222222222222222222222222222222222222';
      const bob =
          '3333333333333333333333333333333333333333333333333333333333333333';
      final session = _RecordingSessionNotifier();
      final reopened = <List<String>>[];
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          savedPrefsProvider.overrideWithValue(prefs),
          authProvider.overrideWith(_ShellAuth.new),
          ageSignalProvider.overrideWith(_ShellAge.new),
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue(self),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(
              const <Channel>[],
              hiddenDmIds: const {'hidden-dm'},
            ),
          ),
          channelMembersProvider('hidden-dm').overrideWith(
            (ref) async => [
              ChannelMember(
                pubkey: self,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: alice,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: bob,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
            ],
          ),
          dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
            reopened.add(pubkeys);
            return 'hidden-dm';
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const App()),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump();
      }
      expect(find.byType(ActivityPage), findsNothing);
      expect(session.hiddenDmSubscriptionBatches, [
        ['hidden-dm'],
      ]);

      session.emit(
        const NostrEvent(
          id: 'hidden-dm-message',
          pubkey: alice,
          createdAt: 1_700_000_000,
          kind: EventKind.streamMessageV2,
          tags: [
            ['p', self],
            ['h', 'hidden-dm'],
          ],
          content: 'Hello again',
          sig: '',
        ),
      );

      for (var i = 0; i < 20 && reopened.isEmpty; i++) {
        await tester.pump();
      }
      expect(reopened, [
        [alice, bob],
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    },
  );

  test(
    'queues a hidden DM message until channel discovery completes',
    () async {
      const self =
          '1111111111111111111111111111111111111111111111111111111111111111';
      const alice =
          '2222222222222222222222222222222222222222222222222222222222222222';
      final session = _RecordingSessionNotifier();
      late _DeferredChannelsNotifier channels;
      final reopened = <List<String>>[];
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue(self),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => channels = _DeferredChannelsNotifier(
              hiddenDmIds: const {'hidden-dm'},
            ),
          ),
          channelMembersProvider('hidden-dm').overrideWith(
            (ref) async => [
              ChannelMember(
                pubkey: self,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: alice,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
            ],
          ),
          dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
            reopened.add(pubkeys);
            return 'hidden-dm';
          }),
        ],
      );
      addTearDown(container.dispose);

      container.read(channelsProvider);
      await container.read(activityProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      session.emit(
        const NostrEvent(
          id: 'hidden-dm-during-discovery',
          pubkey: alice,
          createdAt: 1_700_000_000,
          kind: EventKind.streamMessageV2,
          tags: [
            ['p', self],
            ['h', 'hidden-dm'],
          ],
          content: 'Hello during startup',
          sig: '',
        ),
      );
      expect(reopened, isEmpty);

      channels.complete(const <Channel>[]);
      await container.read(channelsProvider.future);
      await _waitFor(() => reopened.isNotEmpty);
      expect(reopened, [
        [alice],
      ]);
    },
  );

  test('a concurrent follower survives a failed in-flight reopen', () async {
    const self =
        '1111111111111111111111111111111111111111111111111111111111111111';
    const alice =
        '2222222222222222222222222222222222222222222222222222222222222222';
    final session = _RecordingSessionNotifier();
    final reopenAttempts = <List<String>>[];
    final firstReopenGate = Completer<void>();
    var reopenCalls = 0;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue(self),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(
            const <Channel>[],
            hiddenDmIds: const {'hidden-dm'},
          ),
        ),
        channelMembersProvider('hidden-dm').overrideWith(
          (ref) async => [
            ChannelMember(
              pubkey: self,
              role: 'member',
              joinedAt: DateTime(2026),
            ),
            ChannelMember(
              pubkey: alice,
              role: 'member',
              joinedAt: DateTime(2026),
            ),
          ],
        ),
        dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
          reopenCalls += 1;
          reopenAttempts.add(pubkeys);
          if (reopenCalls == 1) {
            // Hold the first attempt open so the follower coalesces into it,
            // then fail it — the follower must not be silently dropped.
            await firstReopenGate.future;
            throw StateError('transient reopen failure');
          }
          return 'hidden-dm';
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 10));

    NostrEvent hiddenDmEvent(String id) => NostrEvent(
      id: id,
      pubkey: alice,
      createdAt: 1_700_000_000,
      kind: EventKind.streamMessageV2,
      tags: const [
        ['p', self],
        ['h', 'hidden-dm'],
      ],
      content: 'Hello again',
      sig: '',
    );

    session.emit(hiddenDmEvent('message-a'));
    await _waitFor(() => reopenCalls == 1);
    // Follower arrives while attempt A is in flight → coalesced for retry.
    session.emit(hiddenDmEvent('message-b'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    firstReopenGate.complete();

    await _waitFor(() => reopenCalls >= 2);
    expect(reopenAttempts, [
      [alice],
      [alice],
    ]);
  });

  test(
    'a follower on a rebuilt subscription reopens after the old attempt retires',
    () async {
      const self =
          '1111111111111111111111111111111111111111111111111111111111111111';
      const alice =
          '2222222222222222222222222222222222222222222222222222222222222222';
      final session = _RecordingSessionNotifier();
      final reopenAttempts = <String>[];
      final gateA = Completer<void>();
      final gateB = Completer<void>();
      var reopenCalls = 0;
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue(self),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(
              const <Channel>[],
              hiddenDmIds: const {'hidden-dm'},
            ),
          ),
          channelMembersProvider('hidden-dm').overrideWith(
            (ref) async => [
              ChannelMember(
                pubkey: self,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: alice,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
            ],
          ),
          dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
            final call = ++reopenCalls;
            reopenAttempts.add(pubkeys.single);
            // Suspend attempt A (call 1, old generation) and attempt B (call 2,
            // new generation) so both are in flight simultaneously: A must
            // retire while B's entry still occupies the pending map. B's first
            // attempt then fails so its retry loop drains the coalesced
            // follower C as call 3.
            if (call == 1) await gateA.future;
            if (call == 2) {
              await gateB.future;
              throw StateError('transient reopen failure');
            }
            return 'hidden-dm';
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      NostrEvent hiddenDmEvent(String id) => NostrEvent(
        id: id,
        pubkey: alice,
        createdAt: 1_700_000_000,
        kind: EventKind.streamMessageV2,
        tags: const [
          ['p', self],
          ['h', 'hidden-dm'],
        ],
        content: 'Hello again',
        sig: '',
      );

      // Attempt A starts on generation N and suspends inside the reopen.
      session.emit(hiddenDmEvent('message-a'));
      await _waitFor(() => reopenCalls == 1);

      // Activity rebuilds (generation N+1). Follower B lands on the replacement
      // subscription: A's entry belongs to the old generation, so B does not
      // coalesce — it installs its own entry and starts a second attempt, which
      // suspends. A and B are now both in flight.
      container.invalidate(activityProvider);
      await container.read(activityProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      session.emit(hiddenDmEvent('message-b'));
      await _waitFor(() => reopenCalls == 2);

      // A retires while B is still pending. Its instance-checked cleanup must
      // leave B's entry in the map; unconditional removal would evict B's live
      // entry here.
      gateA.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Follower C arrives on the current generation. Because B's entry is still
      // present, C coalesces into it (no new attempt). With unconditional
      // cleanup, A would have evicted B's entry and C would wrongly start a
      // third overlapping attempt.
      session.emit(hiddenDmEvent('message-c'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reopenCalls, 2);

      // Releasing B fails its first attempt; the coalesced follower C drives one
      // retry, which succeeds as the third reopen.
      gateB.complete();
      await _waitFor(() => reopenCalls == 3);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reopenAttempts, [alice, alice, alice]);
    },
  );

  test('a suspended membership read cannot mutate a rebuilt scope', () async {
    const self =
        '1111111111111111111111111111111111111111111111111111111111111111';
    const alice =
        '2222222222222222222222222222222222222222222222222222222222222222';
    final session = _RecordingSessionNotifier();
    final membersRequested = Completer<void>();
    final membersGate = Completer<List<ChannelMember>>();
    var reopenCount = 0;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue(self),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(
            const <Channel>[],
            hiddenDmIds: const {'hidden-dm'},
          ),
        ),
        channelMembersProvider('hidden-dm').overrideWith((ref) {
          if (!membersRequested.isCompleted) membersRequested.complete();
          return membersGate.future;
        }),
        dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
          reopenCount += 1;
          return 'hidden-dm';
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    session.emit(
      const NostrEvent(
        id: 'hidden-dm-stale-message',
        pubkey: alice,
        createdAt: 1_700_000_000,
        kind: EventKind.streamMessageV2,
        tags: [
          ['p', self],
          ['h', 'hidden-dm'],
        ],
        content: 'Hello again',
        sig: '',
      ),
    );
    await membersRequested.future;
    container.invalidate(activityProvider);
    await container.read(activityProvider.future);
    membersGate.complete([
      ChannelMember(pubkey: self, role: 'member', joinedAt: DateTime(2026)),
      ChannelMember(pubkey: alice, role: 'member', joinedAt: DateTime(2026)),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reopenCount, 0);
  });

  test(
    'serializes live refreshes and catches up events queued mid-fetch',
    () async {
      final session = _RecordingSessionNotifier();
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(const <Channel>[]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      session.mentionFetchGate = Completer<void>();
      session.emit(_mentionEvent('live-one', 1_700_000_001));
      await _waitFor(() => session.activeMentionFetches == 1);

      session.emit(_mentionEvent('live-two', 1_700_000_002));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(session.maxActiveMentionFetches, 1);

      session.mentionFetchGate!.complete();
      await _waitFor(() => session.mentionFetchCount >= 3);
      await _waitFor(() => container.read(inboxItemsProvider).length == 2);

      expect(session.maxActiveMentionFetches, 1);
      expect(
        container.read(inboxItemsProvider).map((item) => item.id),
        containsAll(['live-one', 'live-two']),
      );
    },
  );

  test('serializes manual and live inbox refreshes', () async {
    final session = _RecordingSessionNotifier();
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 10));

    session.mentionFetchGate = Completer<void>();
    final manualRefresh = container.read(activityProvider.notifier).refresh();
    await _waitFor(() => session.activeMentionFetches == 1);

    session.emit(_mentionEvent('live-during-manual', 1_700_000_003));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(session.maxActiveMentionFetches, 1);

    session.mentionFetchGate!.complete();
    await manualRefresh;
    await _waitFor(() => session.mentionFetchCount >= 3);
    await _waitFor(
      () =>
          container.read(inboxItemsProvider).single.id == 'live-during-manual',
    );

    expect(session.maxActiveMentionFetches, 1);
  });

  test('recovers a live refresh through websocket history fallback', () async {
    final session = _RecordingSessionNotifier()
      ..seed(_mentionEvent('existing', 1_700_000_001));
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(container.read(inboxItemsProvider).single.id, 'existing');

    session.failNextMentionFetch = true;
    session.emit(_mentionEvent('newer', 1_700_000_002));
    await _waitFor(() => session.mentionFetchCount >= 2);
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(
      container.read(inboxItemsProvider).map((item) => item.id),
      containsAll(['existing', 'newer']),
    );
  });

  test('a muted DM stays in the DM history read and live feeds', () async {
    final session = _RecordingSessionNotifier();
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(
            [_dmChannel('dm-open'), _dmChannel('dm-muted')],
            hiddenDmIds: const {'hidden-open', 'hidden-muted'},
          ),
        ),
        channelMutesProvider.overrideWith(
          () => _MutedDms(const {'dm-muted', 'hidden-muted'}),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

    // Muting is judged where Activity is read, so the feed keeps holding a
    // muted DM's messages and unmuting needs no new read.
    expect(session.dmQueries, [
      ['dm-open', 'dm-muted'],
    ]);
    expect(session.visibleDmSubscriptionBatches, [
      ['dm-open', 'dm-muted'],
    ]);
    // A muted hidden DM stays subscribed, so a mention can still resurface it
    // on a relay that sends no visibility snapshot for a new message.
    expect(session.hiddenDmSubscriptionBatches, [
      ['hidden-open', 'hidden-muted'],
    ]);
  });

  test(
    'a muted hidden DM resurfaces only for a message that tags you',
    () async {
      final session = _RecordingSessionNotifier();
      final reopened = <List<String>>[];
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue(_hexMe),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier(
              const <Channel>[],
              hiddenDmIds: const {'hidden-muted'},
            ),
          ),
          channelMutesProvider.overrideWith(
            () => _MutedDms(const {'hidden-muted'}),
          ),
          channelMembersProvider('hidden-muted').overrideWith(
            (ref) async => [
              ChannelMember(
                pubkey: _hexMe,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: _hexAlice,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
            ],
          ),
          dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
            reopened.add(pubkeys);
            return 'hidden-muted';
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

      NostrEvent message(String id, {bool tagged = false}) => NostrEvent(
        id: id,
        pubkey: _hexAlice,
        createdAt: 1_700_000_000,
        kind: EventKind.streamMessageV2,
        tags: [
          if (tagged) ['p', _hexMe],
          ['h', 'hidden-muted'],
        ],
        content: 'hi',
        sig: '',
      );

      session.emit(message('plain'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reopened, isEmpty);

      session.emit(message('mention', tagged: true));
      await _waitFor(() => reopened.isNotEmpty);
      expect(reopened.single, [_hexAlice]);
    },
  );

  test('an unmuted hidden DM resurfaces for a reply in a thread you '
      'unfollowed, as on main', () async {
    final root = 'f' * 64;
    final session = _RecordingSessionNotifier();
    final reopened = <List<String>>[];
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue(_hexMe),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(
            const <Channel>[],
            hiddenDmIds: const {'hidden-open'},
          ),
        ),
        channelMutesProvider.overrideWith(() => _MutedDms(const {})),
        threadFollowsProvider.overrideWith(() => _UnfollowedRoots({root})),
        channelMembersProvider('hidden-open').overrideWith(
          (ref) async => [
            ChannelMember(
              pubkey: _hexMe,
              role: 'member',
              joinedAt: DateTime(2026),
            ),
            ChannelMember(
              pubkey: _hexAlice,
              role: 'member',
              joinedAt: DateTime(2026),
            ),
          ],
        ),
        dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
          reopened.add(pubkeys);
          return 'hidden-open';
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

    session.emit(
      NostrEvent(
        id: 'unfollowed-reply',
        pubkey: _hexAlice,
        createdAt: 1_700_000_000,
        kind: EventKind.streamMessageV2,
        tags: [
          ['h', 'hidden-open'],
          ['e', root, '', 'root'],
          ['e', root, '', 'reply'],
        ],
        content: 'hi',
        sig: '',
      ),
    );
    await _waitFor(() => reopened.isNotEmpty);
    expect(reopened.single, [_hexAlice]);
  });

  test('a mute quiets Activity without reading it again, and unmuting brings '
      'it back', () async {
    final session = _RecordingSessionNotifier();
    final mutes = _MutedDms(const {});
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier([_dmChannel('dm-1')]),
        ),
        channelMutesProvider.overrideWith(() => mutes),
      ],
    );
    addTearDown(container.dispose);
    session
      ..seed(_mentionEvent('kept', 1_700_000_000))
      ..seed(
        NostrEvent(
          id: 'dm-plain',
          pubkey: 'other_pk',
          createdAt: 1_700_000_001,
          kind: 9,
          tags: const [
            ['h', 'dm-1'],
          ],
          content: 'plain DM',
          sig: '',
        ),
      );

    await container.read(channelsProvider.future);
    container.listen(activityProvider, (_, _) {});
    container.listen(inboxItemsProvider, (_, _) {});
    await container.read(activityProvider.future);
    Set<String> inbox() =>
        container.read(inboxItemsProvider).map((item) => item.id).toSet();
    expect(inbox(), {'kept', 'dm-plain'});
    final reads = session.mentionFetchCount;
    final dmReads = session.dmQueries.length;

    mutes.set(const {'dm-1'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(inbox(), {'kept'});

    mutes.set(const {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(inbox(), {'kept', 'dm-plain'});
    expect(session.mentionFetchCount, reads);
    expect(session.dmQueries, hasLength(dmReads));

    // A read that fails in part publishes what it returned, and keeps what
    // the sources it could not read showed, marked incomplete. An approval
    // you acted on (the relay no longer returns it, from a source that read)
    // does not come back, and nothing accumulates.
    session.seed(
      NostrEvent(
        id: 'approval',
        pubkey: 'other_pk',
        createdAt: 1_700_000_002,
        kind: 46010,
        tags: const [
          ['p', 'me_pk'],
        ],
        content: 'approve?',
        sig: '',
      ),
    );
    await container.read(activityProvider.notifier).refresh();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(inbox(), {'approval', 'kept', 'dm-plain'});

    session
      ..unseed('approval')
      ..failDmHistory = true;
    for (var i = 0; i < 3; i++) {
      await container.read(activityProvider.notifier).refresh();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // The DM source failed: what it showed stays. The approval, from a
      // source that read, is gone.
      expect(inbox(), {'kept', 'dm-plain'});
      final feed = container.read(activityProvider).requireValue;
      expect(feed.complete, isFalse);
      expect(feed.needsAction, isEmpty);
      expect(feed.mentions, hasLength(1));
    }

    // The next full read is complete again.
    session.failDmHistory = false;
    await container.read(activityProvider.notifier).refresh();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(inbox(), {'kept', 'dm-plain'});
    expect(container.read(activityProvider).value?.complete, isTrue);
  });

  test(
    'following a thread in a muted DM lets its reply into Activity',
    () async {
      final root = 'f' * 64;
      final session = _RecordingSessionNotifier();
      final follows = _SettableFollows();
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue('me_pk'),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () => _FixedChannelsNotifier([_dmChannel('dm-1')]),
          ),
          channelMutesProvider.overrideWith(() => _MutedDms(const {'dm-1'})),
          threadFollowsProvider.overrideWith(() => follows),
        ],
      );
      addTearDown(container.dispose);
      session.seed(
        NostrEvent(
          id: 'thread-reply',
          pubkey: 'other_pk',
          createdAt: 1_700_000_001,
          kind: 9,
          tags: [
            ['h', 'dm-1'],
            ['e', root, '', 'root'],
            ['e', root, '', 'reply'],
          ],
          content: 'reply',
          sig: '',
        ),
      );

      await container.read(channelsProvider.future);
      container.listen(activityProvider, (_, _) {});
      container.listen(inboxItemsProvider, (_, _) {});
      await container.read(activityProvider.future);
      Set<String> inbox() =>
          container.read(inboxItemsProvider).map((item) => item.id).toSet();
      expect(inbox(), isEmpty);

      // The real channel list republishes on a follow change (see
      // channels_provider_follow_cases); this fixed list does it by hand.
      follows.follow(root);
      (container.read(channelsProvider.notifier) as _FixedChannelsNotifier)
          .republish();
      await Future<void>.delayed(Duration.zero);
      expect(inbox(), {'thread-reply'});
    },
  );

  group('hidden-DM subscription batching', () {
    const self =
        '1111111111111111111111111111111111111111111111111111111111111111';

    Set<String> hiddenIds(int count) => {
      for (var i = 0; i < count; i++) 'dm-${i.toString().padLeft(4, '0')}',
    };

    ProviderContainer containerFor(
      _RecordingSessionNotifier session,
      Set<String> hidden,
    ) => ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue(self),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[], hiddenDmIds: hidden),
        ),
      ],
    );

    test(
      '128 hidden DMs register a single subscription within the cap',
      () async {
        final session = _RecordingSessionNotifier();
        final container = containerFor(session, hiddenIds(128));
        addTearDown(container.dispose);

        await container.read(channelsProvider.future);
        await container.read(activityProvider.future);
        await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

        final batches = session.hiddenDmSubscriptionBatches;
        expect(batches, hasLength(1));
        expect(batches.single, hasLength(128));
      },
    );

    test(
      '129 hidden DMs split into two subscriptions, both within the cap',
      () async {
        final session = _RecordingSessionNotifier();
        final container = containerFor(session, hiddenIds(129));
        addTearDown(container.dispose);

        await container.read(channelsProvider.future);
        await container.read(activityProvider.future);
        await _waitFor(() => session.hiddenDmSubscriptionBatches.length == 2);

        final batches = session.hiddenDmSubscriptionBatches;
        expect(batches.map((batch) => batch.length), [128, 1]);
        final all = batches.expand((batch) => batch).toSet();
        expect(all, hasLength(129));
        for (final batch in batches) {
          expect(batch.length, lessThanOrEqualTo(128));
        }
      },
    );

    test('activity on the final batch resurfaces its DM', () async {
      const alice =
          '2222222222222222222222222222222222222222222222222222222222222222';
      final hidden = hiddenIds(129);
      final target = 'dm-0128';
      final session = _RecordingSessionNotifier();
      final reopened = <List<String>>[];
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
          myPubkeyProvider.overrideWithValue(self),
          relaySessionProvider.overrideWith(() => session),
          channelsProvider.overrideWith(
            () =>
                _FixedChannelsNotifier(const <Channel>[], hiddenDmIds: hidden),
          ),
          channelMembersProvider(target).overrideWith(
            (ref) async => [
              ChannelMember(
                pubkey: self,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
              ChannelMember(
                pubkey: alice,
                role: 'member',
                joinedAt: DateTime(2026),
              ),
            ],
          ),
          dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
            reopened.add(pubkeys);
            return target;
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      await _waitFor(() => session.hiddenDmSubscriptionBatches.length == 2);

      // The target lives only in the second batch; delivering it exercises
      // that batch's live subscription.
      session.emit(
        NostrEvent(
          id: 'final-batch-message',
          pubkey: alice,
          createdAt: 1_700_000_000,
          kind: EventKind.streamMessageV2,
          tags: [
            ['p', self],
            ['h', target],
          ],
          content: 'Hello again',
          sig: '',
        ),
      );

      await _waitFor(() => reopened.isNotEmpty);
      expect(reopened.single, [alice]);
    });

    test('a batch subscription failure does not abort later batches', () async {
      final session = _RecordingSessionNotifier()
        ..failNextHiddenSubscribe = true;
      final container = containerFor(session, hiddenIds(129));
      addTearDown(container.dispose);

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      // The first batch throws; the loop continues and registers the second.
      await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

      final batches = session.hiddenDmSubscriptionBatches;
      expect(batches, hasLength(1));
      expect(batches.single, hasLength(1));
    });

    test('teardown during batch-1 setup self-disposes batch 1 and never starts '
        'batch 2', () async {
      final session = _RecordingSessionNotifier()
        ..hiddenSubscribeGatesByCall[0] = Completer<void>();
      final container = containerFor(session, hiddenIds(129));

      await container.read(channelsProvider.future);
      await container.read(activityProvider.future);
      // Batch 1's REQ is parked in flight; batch 2 has not been requested.
      await _waitFor(() => session.hiddenSubscribeCallCount == 1);

      // Supersede this generation mid-setup, then let batch 1's REQ resolve.
      container.dispose();
      session.hiddenSubscribeGatesByCall[0]!.complete();

      // Batch 1 resolves stale and self-disposes; batch 2 is never requested.
      await _waitFor(() => session.hiddenUnsubscribeCount == 1);
      expect(session.hiddenUnsubscribeCount, 1);
      expect(session.hiddenSubscribeCallCount, 1);
      expect(session.hiddenDmSubscriptionBatches, isEmpty);
    });

    test(
      'teardown after batch 1 settles while batch 2 is pending tears down both',
      () async {
        final session = _RecordingSessionNotifier()
          ..hiddenSubscribeGatesByCall[1] = Completer<void>();
        final container = containerFor(session, hiddenIds(129));

        await container.read(channelsProvider.future);
        await container.read(activityProvider.future);
        // Batch 1 has settled and registered; batch 2's REQ is parked in flight.
        await _waitFor(() => session.hiddenSubscribeCallCount == 2);
        expect(session.hiddenDmSubscriptionBatches, hasLength(1));

        // Supersede this generation with batch 2 pending, then let it resolve.
        container.dispose();
        session.hiddenSubscribeGatesByCall[1]!.complete();

        // Batch 2 resolves stale and disposes itself plus the settled batch 1.
        await _waitFor(() => session.hiddenUnsubscribeCount == 2);
        expect(session.hiddenUnsubscribeCount, 2);
        expect(session.hiddenDmSubscriptionBatches, isEmpty);
      },
    );

    test(
      '129 visible DMs batch under the cap and hidden activity still resurfaces',
      () async {
        // An over-cap visible-DM set previously rejected as one REQ, aborting
        // the whole live setup — so the hidden batches never registered and
        // resurfacing silently died. Batching the visible set keeps every REQ
        // within the cap and leaves the hidden subscription intact.
        const alice =
            '2222222222222222222222222222222222222222222222222222222222222222';
        final visibleChannels = [
          for (var i = 0; i < 129; i++)
            _dmChannel('visible-${i.toString().padLeft(4, '0')}'),
        ];
        const hiddenTarget = 'hidden-dm';
        final session = _RecordingSessionNotifier();
        final reopened = <List<String>>[];
        final container = ProviderContainer(
          overrides: [
            relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
            myPubkeyProvider.overrideWithValue(self),
            relaySessionProvider.overrideWith(() => session),
            channelsProvider.overrideWith(
              () => _FixedChannelsNotifier(
                visibleChannels,
                hiddenDmIds: const {hiddenTarget},
              ),
            ),
            channelMembersProvider(hiddenTarget).overrideWith(
              (ref) async => [
                ChannelMember(
                  pubkey: self,
                  role: 'member',
                  joinedAt: DateTime(2026),
                ),
                ChannelMember(
                  pubkey: alice,
                  role: 'member',
                  joinedAt: DateTime(2026),
                ),
              ],
            ),
            dmResurfaceActionProvider.overrideWithValue((pubkeys) async {
              reopened.add(pubkeys);
              return hiddenTarget;
            }),
          ],
        );
        addTearDown(container.dispose);

        await container.read(channelsProvider.future);
        await container.read(activityProvider.future);
        await _waitFor(() => session.hiddenDmSubscriptionBatches.isNotEmpty);

        // Every visible-DM REQ stays within the cap, split 128 + 1.
        final visibleBatches = session.visibleDmSubscriptionBatches;
        expect(visibleBatches.map((batch) => batch.length), [128, 1]);
        expect(visibleBatches.expand((batch) => batch).toSet(), hasLength(129));
        // The hidden subscription registered despite the over-cap visible set.
        expect(session.hiddenDmSubscriptionBatches, hasLength(1));

        // Hidden activity still resurfaces its DM.
        session.emit(
          NostrEvent(
            id: 'hidden-message',
            pubkey: alice,
            createdAt: 1_700_000_000,
            kind: EventKind.streamMessageV2,
            tags: [
              ['p', self],
              ['h', hiddenTarget],
            ],
            content: 'Hello again',
            sig: '',
          ),
        );

        await _waitFor(() => reopened.isNotEmpty);
        expect(reopened.single, [alice]);
      },
    );
  });
}

class _FixedChannelsNotifier extends ChannelsNotifier {
  final List<Channel> channels;
  final Set<String> _hiddenDmIds;

  _FixedChannelsNotifier(this.channels, {Set<String> hiddenDmIds = const {}})
    : _hiddenDmIds = hiddenDmIds;

  @override
  bool get hasLoaded => true;

  @override
  Set<String> get hiddenDmIds => _hiddenDmIds;

  @override
  Future<List<Channel>> build() async => channels;

  /// Publishes the same list again, as a follow change does.
  void republish() => state = state.whenData(List<Channel>.of);
}

class _DeferredChannelsNotifier extends ChannelsNotifier {
  _DeferredChannelsNotifier({required Set<String> hiddenDmIds})
    : _hiddenDmIds = hiddenDmIds;

  final Set<String> _hiddenDmIds;
  final _gate = Completer<List<Channel>>();
  bool _hasLoaded = false;

  @override
  bool get hasLoaded => _hasLoaded;

  @override
  Set<String> get hiddenDmIds => _hiddenDmIds;

  @override
  Future<List<Channel>> build() => _gate.future;

  void complete(List<Channel> channels) {
    _hasLoaded = true;
    _gate.complete(channels);
  }
}

class _ShellAuth extends AuthNotifier {
  @override
  Future<AuthState> build() async =>
      const AuthState(status: AuthStatus.authenticated);
}

class _ShellAge extends AgeSignalNotifier {
  @override
  AgeSignalState build() => AgeSignalState.allowed;
  @override
  Future<void> request() async {}
}

class _MutedDms extends ChannelMutesNotifier {
  _MutedDms(this.muted);
  final Set<String> muted;

  @override
  ChannelMutesState build() => _state(muted);

  void set(Set<String> next) => state = _state(next);

  static ChannelMutesState _state(Set<String> muted) => ChannelMutesState(
    isReady: true,
    store: ChannelMuteStore(
      channels: {
        for (final id in muted) id: ChannelMuteEntry(muted: true, updatedAt: 1),
      },
    ),
  );
}

class _SettableFollows extends ThreadFollowsNotifier {
  @override
  ThreadFollowsState build() => const ThreadFollowsState(incomplete: false);

  void follow(String root) =>
      state = ThreadFollowsState(followedRootIds: {root}, incomplete: false);
}

class _UnfollowedRoots extends ThreadFollowsNotifier {
  _UnfollowedRoots(this.rootIds);
  final Set<String> rootIds;

  @override
  ThreadFollowsState build() =>
      ThreadFollowsState(unfollowedRootIds: rootIds, incomplete: false);
}

/// The viewer's mentionable groups, each with the time it joined it.
class _Scope extends Notifier<Map<String, int?>> {
  @override
  Map<String, int?> build() => const {};

  void join(String group, int at) => state = {...state, group: at};
}

final _scopeProvider = NotifierProvider<_Scope, Map<String, int?>>(_Scope.new);

class _Pubkey extends Notifier<String?> {
  @override
  String? build() => 'me_pk';

  void set(String? pubkey) => state = pubkey;
}

final _pubkeyProvider = NotifierProvider<_Pubkey, String?>(_Pubkey.new);
