import 'dart:async';
import 'dart:convert';

import 'package:buzz/app.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/features/home/catch_up_page.dart';
import 'package:buzz/features/channels/channels_page.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/deeplink/pending_deep_link_provider.dart';
import 'package:buzz/shared/profile/profile_event_parser.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart'
    show RelayInformation;
import 'package:buzz/shared/verified_profiles/verified_profile_discovery_fetch.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:buzz/shared/shortcuts/keyboard_shortcuts.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;

import '../helpers/fake_relay.dart';
import '../helpers/relay_document.dart';
import 'app_journey.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _dm = '33333333-3333-4333-8333-333333333333';
const _otherChannel = '22222222-2222-4222-8222-222222222222';

Future<(AppJourney, FakeRelay, Community, Community)> _start(
  WidgetTester tester, {
  bool extraChats = false,
  bool sameKey = false,
  Map<String, String>? channels,
  void Function(AppJourney app)? seed,
  List<Override> overrides = const [],
}) async {
  late Community first, second;
  late FakeRelay other;
  Community community(String name, FakeRelay relay) => Community.create(
    name: name,
    relayUrl: 'https://$name.test',
    nsec: relay.keys.nsec,
    pubkey: relay.pubkey,
  );
  final app = await AppJourney.start(
    tester,
    channels:
        channels ??
        {_channel: 'general', if (extraChats) _otherChannel: 'projects'},
    useSavedCommunities: true,
    overrides: overrides,
    beforeLaunch: (app) {
      other = FakeRelay(keys: sameKey ? app.relay.keys : null);
      app.relay.otherHosts['second.test'] = other;
      if (extraChats) {
        final relay = app.relay;
        final members = [
          ['p', relay.pubkey],
          ['p', 'a' * 64],
        ];
        relay.seed([
          relay.sign(
            kind: 39000,
            tags: [
              ['d', _dm],
              ['t', 'dm'],
              ['name', 'Private chat'],
              ['private'],
              ...members,
            ],
          ),
          relay.sign(
            kind: 39002,
            tags: [
              ['d', _dm],
              ...members,
            ],
          ),
        ]);
      }
      seed?.call(app);
      first = community('first', app.relay);
      second = community('second', other);
      FlutterSecureStorage.setMockInitialValues({
        'buzz_communities': jsonEncode([first, second]),
        'buzz_active_community_id': first.id,
      });
    },
  );
  return (app, other, first, second);
}

void expectIsolated(FakeRelay other, Set<String> oldIds) {
  final requests = [...other.reqs, ...other.queries, ...other.published];
  for (final id in oldIds) {
    expect(requests.where((r) => jsonEncode(r).contains(id)), isEmpty);
  }
}

void main() {
  for (final hidden in [true, false]) {
    testWidgets('a chat stays on its own relay when switching with the '
        '${hidden ? 'phone picker' : 'tablet shortcut'}', (tester) async {
      final (app, other, _, second) = await _start(tester, extraChats: !hidden);
      if (!hidden) {
        tester.view.physicalSize = const Size(1024, 768);
        await app.settle();
      }
      app.teammatePosts(_channel, 'Only in the first community');
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Only in the first community']);

      Future<void> shortcut(
        LogicalKeyboardKey key, {
        bool settle = true,
      }) async {
        final mod = commandIsShortcutModifier
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(mod);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(mod);
        if (settle) await app.settle();
      }

      Future<void> pick(String name) async {
        tester
            .widget<CatchUpPage>(find.byType(CatchUpPage))
            .communityActions
            .firstWhere((action) => action.label == 'Switch community')
            .onPressed();
        await app.settle();
        await app.tapText(name);
      }

      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      final oldIds = {_channel};
      if (hidden) {
        await app.openTab('Activity');
        final mention = app.teammatePosts(
          _channel,
          'Can you review this?',
          mentionsMe: true,
        );
        await app.settle();
        app.expectSees(['Can you review this?']);
        oldIds.add(mention.id);
        await pick('second');
      } else {
        // The old list is still interactive while a huddle finishes leaving.
        // Tap again before the new community takes over.
        final gate = Completer<void>();
        final remove = container
            .read(communityTransitionProvider)
            .register(() => gate.future);
        await shortcut(LogicalKeyboardKey.digit2);
        await app.tapText('general');
        gate.complete();
        remove();
      }
      // Include delayed resubscriptions, even when the new relay accepts
      // every request. Check all tags and HTTP history as well as live REQs.
      await app.settle(const Duration(seconds: 9));
      expect(other.reqs, isNotEmpty);
      expectIsolated(other, oldIds);

      if (hidden) {
        await pick('first');
      } else {
        await shortcut(LogicalKeyboardKey.digit1);

        // Activity has a chat, but Messages is empty. Release a tap in
        // Messages after storage changes, before Flutter draws a frame.
        app.teammatePosts(_otherChannel, 'A different conversation');
        final mention = app.teammatePosts(
          _channel,
          'Review the plan',
          mentionsMe: true,
        );
        await app.settle();
        await app.openTab('Activity');
        await app.tapText('All Activity');
        app.expectSees(['Review the plan']);
        await tester.tap(
          find
              .textContaining('Review the plan', findRichText: true)
              .hitTestable()
              .first,
        );
        await app.settle();
        app.expectSees(['Only in the first community']);
        await app.openTab('Messages');
        expect(app.sees('Only in the first community'), isFalse);
        app.expectSees(['projects']);
        final tap = await tester.startGesture(
          tester.getCenter(find.text('projects').first),
        );
        await shortcut(LogicalKeyboardKey.digit2, settle: false);
        await tester.idle();
        expect(container.read(activeCommunityProvider).isLoading, isTrue);
        final before = other.reqs.length;
        final pending = other.holdQuery();
        await tap.up();
        await app.settle(const Duration(milliseconds: 700));
        expect(app.sees('Review the plan'), isFalse);
        pending.complete();
        await app.settle(const Duration(seconds: 9));
        expect(other.reqs.length, greaterThan(before));
        oldIds.addAll([_otherChannel, mention.id, mention.pubkey]);
        expectIsolated(other, oldIds);
        await shortcut(LogicalKeyboardKey.digit1);

        // The same rows must also disappear while Activity is on screen.
        await app.openTab('Activity');
        app.expectSees(['Review the plan']);
        // An outgoing HTTP response arrives after B connects. Its filters
        // must never be retried as WebSocket requests on B.
        final outgoing = app.relay.holdQuery();
        final count = app.relay.queries.length;
        final refresh = container.read(activityProvider.notifier).refresh();
        await tester.idle();
        final heldFilters = app.relay.queries
            .skip(count)
            .expand((batch) => batch);
        expect(
          heldFilters.any((f) => f['#p']?.contains(app.relay.pubkey) == true),
          isTrue,
        );
        expect(heldFilters.any((f) => f['#h']?.contains(_dm) == true), isTrue);
        final delayed = other.holdQuery();
        await shortcut(LogicalKeyboardKey.digit2, settle: false);
        await app.settle(const Duration(milliseconds: 700));
        expect(container.read(activeCommunityProvider).value?.id, second.id);
        expect(app.sees('Review the plan'), isFalse);
        delayed.complete();
        await app.settle();
        outgoing.complete();
        await app.settle();
        await refresh;
        oldIds.addAll([_dm, app.relay.pubkey]);
        expectIsolated(other, oldIds);
        await shortcut(LogicalKeyboardKey.digit1);
        await app.openTab('Messages');

        // A linked conversation closes on the root navigator. Home can
        // already handle keys while that route is still animating out.
        for (final closing in [true, false]) {
          container
              .read(pendingDeepLinkProvider.notifier)
              .open(Uri.parse('buzz://channel/$_channel'));
          await app.settle();
          app.expectSees(['Only in the first community']);
          await shortcut(LogicalKeyboardKey.bracketLeft, settle: false);
          await tester.pump();
          await app.settle(Duration(milliseconds: closing ? 100 : 600));
          await shortcut(LogicalKeyboardKey.digit2);
          expect(container.read(activeCommunityProvider).value?.id, second.id);
          expectIsolated(other, oldIds);
          await shortcut(LogicalKeyboardKey.digit1);
        }
      }
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Only in the first community']);
      await app.quit();
    });
  }

  // The unread catch-up never waits for the viewer's groups, so a slow read
  // of them cannot hold the switch past its budget.
  testWidgets('a switch lands and the picker closes while the new community '
      'is slow to answer the read of the phone’s groups', (tester) async {
    final (app, other, _, second) = await _start(
      tester,
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: nostr.Keys.generate().public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Activity');
    // Every read of the phone's groups on the new relay is held.
    final slowRosters = [
      for (var i = 0; i < 6; i++)
        other.delayQuery(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39002) == true &&
              (filter['#t'] as List?)?.contains('group') == true,
        ),
    ];
    tester
        .widget<CatchUpPage>(find.byType(CatchUpPage))
        .communityActions
        .firstWhere((action) => action.label == 'Switch community')
        .onPressed();
    await app.settle();
    await app.tapText('second');
    // Before the held read could time out (seven seconds), the roster still
    // held.
    await app.settle(const Duration(seconds: 5));
    expect(container.read(activeCommunityProvider).value?.id, second.id);
    expect(find.byType(CommunitySwitcherPage), findsNothing);
    // What the landing waits for, a catch-up of unread history, is done.
    var caughtUp = false;
    unawaited(
      container
          .read(channelsProvider.notifier)
          .waitForUnreadCatchUp()
          .then((_) => caughtUp = true),
    );
    await app.settle(const Duration(seconds: 2));
    expect(caughtUp, isTrue);
    for (final held in slowRosters) {
      held.complete();
    }
    await app.quit();
  });

  // The read of a gained group's mentions goes out in batches of 128
  // channels, four at a time. Switching community while they are out must not
  // send the rest to the new community's relay, which would learn the old
  // one's groups, channels and read marks.
  testWidgets('a switch while the mentions of a gained group are read sends '
      'no later batch to the next community', (tester) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    const eng = '22222222-2222-4222-8222-222222222222';
    final relayKeys = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> roster;
    bool readsGroups(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39002) == true &&
        (filter['#t'] as List?)?.contains('group') == true;
    bool readsGain(Map<String, dynamic> filter) =>
        filter['#g'] != null &&
        filter['#h'] != null &&
        filter['consistency'] == 'strong';
    final (app, other, _, _) = await _start(
      tester,
      channels: {
        for (var i = 1; i <= 513; i++)
          channelId(i): 'c${i.toString().padLeft(3, '0')}',
      },
      overrides: [
        // Muted channels are read from the writer for a gained group.
        channelMutesProvider.overrideWith(
          () => _Muted({for (var i = 1; i <= 513; i++) channelId(i)}),
        ),
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      seed: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 1000,
            tags: [
              ['d', eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            createdAt: at,
            tags: [
              ['d', eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
            ],
          ),
        ]);
        roster = app.relay.delayQuery(readsGroups);
        // The next community holds the same channels and the same group, so
        // only leaving the first one's read can keep it from the second relay.
        final next = app.relay.otherHosts['second.test']!;
        next.seed([
          next.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 1000,
            tags: [
              ['d', eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          next.sign(
            kind: 39002,
            author: relayKeys,
            createdAt: at,
            tags: [
              ['d', eng],
              ['t', 'group'],
              ['p', next.pubkey],
            ],
          ),
          for (var i = 1; i <= 513; i++) ...[
            next.sign(
              kind: 39000,
              tags: [
                ['d', channelId(i)],
                ['name', 'c${i.toString().padLeft(3, '0')}'],
                ['t', 'stream'],
                ['public'],
              ],
            ),
            next.sign(
              kind: 39002,
              tags: [
                ['d', channelId(i)],
                ['p', next.pubkey],
              ],
            ),
          ],
        ]);
      },
    );
    await app.openTab('Activity');
    // The first wave of four batches is held (a request waits eight seconds
    // for its answer); the fifth is yet to be sent.
    final held = [for (var i = 0; i < 4; i++) app.relay.delayQuery(readsGain)];
    roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(app.relay.queries.where((q) => q.any(readsGain)), hasLength(4));
    tester
        .widget<CatchUpPage>(find.byType(CatchUpPage))
        .communityActions
        .firstWhere((action) => action.label == 'Switch community')
        .onPressed();
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.text('second').first);
    await app.settle(const Duration(seconds: 2));
    // Switched, with the first four still out.
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(activeCommunityProvider).value?.name,
      'second',
    );
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 15));
    // The second community reads its own gain, in five requests of up to 128
    // channels: nothing of the first community's read joins them (it holds the
    // same channels and the same group, so only leaving its read keeps it
    // from this relay).
    expect(other.queries.where((q) => q.any(readsGain)), hasLength(5));
    await app.quit();
  });

  // A group notice that the old community's roster read had not yet seen
  // makes its reads strong (from the writer). That belongs to the old
  // community: the new one's first read goes to a replica as any other.
  testWidgets('a group notice pending in one community does not make the '
      'next community’s group read a strong one', (tester) async {
    final (app, other, _, _) = await _start(
      tester,
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: nostr.Keys.generate().public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
    );
    bool readsGroups(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39002) == true &&
        (filter['#t'] as List?)?.contains('group') == true;
    await app.openTab('Activity');
    // A notice, whose strong read never answers before the switch.
    final stuck = [
      for (var i = 0; i < 4; i++)
        app.relay.delayQuery(
          (filter) => readsGroups(filter) && filter['consistency'] == 'strong',
        ),
    ];
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        author: nostr.Keys.generate(),
        tags: [
          ['p', app.relay.pubkey],
          ['h', 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 2));
    tester
        .widget<CatchUpPage>(find.byType(CatchUpPage))
        .communityActions
        .firstWhere((action) => action.label == 'Switch community')
        .onPressed();
    await app.settle();
    await app.tapText('second');
    await app.settle(const Duration(seconds: 9));
    final groupReads = [
      for (final query in other.queries)
        for (final filter in query)
          if (readsGroups(filter)) filter,
    ];
    expect(groupReads, isNotEmpty);
    expect(groupReads.where((f) => f['consistency'] == 'strong'), isEmpty);
    for (final held in stuck) {
      held.complete();
    }
    await app.quit();
  });

  for (final midWait in [false, true]) {
    testWidgets('a switch finishes when the app is backgrounded '
        '${midWait ? 'during' : 'before'} the handoff frame', (tester) async {
      final (app, other, _, second) = await _start(tester);
      tester.view.physicalSize = const Size(1024, 768);
      await app.settle();
      final message = app.teammatePosts(_channel, 'Before locking');
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Before locking']);
      final oldIds = {_channel, message.id};
      if (midWait) {
        await app.openTab('Activity');
        final mention = app.teammatePosts(
          _channel,
          'Check this',
          mentionsMe: true,
        );
        await app.settle();
        app.expectSees(['Check this']);
        oldIds.add(mention.id);
      }
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      void background() {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }

      final switched = container
          .read(communityListProvider.notifier)
          .switchCommunity(second.id);
      if (midWait) {
        // Storage has switched and Home is waiting for its frame.
        await tester.binding.delayed(const Duration(milliseconds: 50));
        expect(container.read(activeCommunityProvider).isLoading, isTrue);
      }
      background();
      // No display frames arrive in the background.
      await tester.binding.delayed(const Duration(seconds: 2));
      await switched;
      final active = container.read(activeCommunityProvider);
      expect(active.isLoading, isFalse);
      expect(active.value?.id, second.id);

      expect(other.reqs, isNotEmpty);
      expectIsolated(other, oldIds);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await app.settle();
      expect(other.reqs, isNotEmpty);
      expectIsolated(other, oldIds);
      await app.quit();
    });
  }

  testWidgets('a switch between communities with the same key sends nothing '
      'more to the one left behind', (tester) async {
    final (app, _, first, second) = await _start(tester, sameKey: true);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    expect(container.read(activeCommunityProvider).value?.id, first.id);

    final firstRelay = app.relay;
    final requests = firstRelay.reqs.length;
    final queries = firstRelay.queries.length;
    await container
        .read(communityListProvider.notifier)
        .switchCommunity(second.id);
    await tester.idle();
    await app.settle();
    expect(container.read(activeCommunityProvider).value?.id, second.id);

    expect(firstRelay.reqs.skip(requests), isEmpty);
    expect(firstRelay.queries.skip(queries), isEmpty);
    await app.quit();
  });

  testWidgets('a community without group mentions gets no group reads, '
      'before its own document says so or after', (tester) async {
    final relayKeys = nostr.Keys.generate();
    // The first community routes group mentions; the second's document is
    // held back, then says it doesn't.
    final secondDocument = Completer<void>();
    const groupId = '55555555-5555-4555-8555-555555555555';
    final (app, other, _, second) = await _start(
      tester,
      overrides: [
        profileEventBatchParserProvider.overrideWithValue(
          (events) async => events.map(parseProfileEvent).toList(),
        ),
        verifiedProfileDiscoveryFetchProvider.overrideWith((ref) {
          final url = ref.watch(
            relayConfigProvider.select((config) => config.baseUrl),
          );
          return () async {
            if (url.contains('second')) {
              await secondDocument.future;
              return {
                'supported_extensions': ['buzz-live-mentions'],
              };
            }
            return {
              'self': relayKeys.public,
              'supported_extensions': ['buzz-mentionable-groups'],
            };
          };
        }),
      ],
    );
    bool groupRead(Map<dynamic, dynamic> filter) =>
        ((filter['#t'] as List?)?.contains('group') ?? false) ||
        ((filter['#g'] as List?) != null) ||
        ((filter['kinds'] as List?)?.contains(39000) == true &&
            filter['authors'] != null);
    Iterable<Map<dynamic, dynamic>> groupReads(FakeRelay relay) => [
      for (final query in relay.queries) ...query,
      for (final req in relay.reqs) ...req.skip(2).whereType<Map>(),
    ].where(groupRead);
    // Where the phone is in a group, on the first relay.
    final firstRelay = app.relay;
    firstRelay.seed([
      firstRelay.sign(
        kind: 39000,
        author: relayKeys,
        tags: [
          ['d', groupId],
          ['name', 'eng'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['handle', 'eng'],
          ['mentionable'],
        ],
      ),
      firstRelay.sign(
        kind: 39002,
        author: relayKeys,
        tags: [
          ['d', groupId],
          ['t', 'group'],
          ['p', firstRelay.pubkey],
        ],
      ),
    ]);
    app.teammatePosts(_channel, 'Only in the first community');
    await app.settle(const Duration(seconds: 14));
    await app.openTab('Messages');
    await app.tapText('general');
    // A group read costs the first community's relay, and no one else's.
    await app.settle(const Duration(seconds: 14));
    expect(groupReads(firstRelay), isNotEmpty);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Activity');
    tester
        .widget<CatchUpPage>(find.byType(CatchUpPage))
        .communityActions
        .firstWhere((action) => action.label == 'Switch community')
        .onPressed();
    await app.settle();
    await app.tapText('second');
    expect(container.read(activeCommunityProvider).value?.id, second.id);

    // Its own document has not arrived: nothing is asked about groups, on
    // the strength of the first community's answer.
    await app.settle(const Duration(seconds: 14));
    expect(other.reqs, isNotEmpty);
    expect(groupReads(other), isEmpty);
    // And once it arrives without the extension, still nothing.
    secondDocument.complete();
    await app.settle(const Duration(seconds: 14));
    expect(groupReads(other), isEmpty);
    await app.quit();
  });

  // A read of the groups of the community left behind is still out when the
  // phone switches. It ends in the new one, and must not leave that one's
  // count of running reads wrong: a registration of the follow of a group's
  // edits there, with an edit the read missed, still reads the group again.
  testWidgets('a group read of the community left behind, ending after a '
      'switch, does not stop an edit follow in the new one from reading', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final teammate = nostr.Keys.generate();
    const eng = '55555555-5555-4555-8555-555555555555';
    const design = '66666666-6666-4666-8666-666666666666';
    NostrEvent metadata(
      FakeRelay relay,
      String id,
      String name,
      int at, {
      bool on = false,
    }) => relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: at,
      tags: [
        ['d', id],
        ['name', name],
        ['t', 'group'],
        if (on) ['t', 'mentionable'],
        ['handle', name],
        if (on) ['mentionable'],
      ],
    );
    NostrEvent roster(FakeRelay relay, String id) => relay.sign(
      kind: 39002,
      author: relayKeys,
      tags: [
        ['d', id],
        ['t', 'group'],
        ['p', relay.pubkey],
        ['p', teammate.public],
      ],
    );
    bool readsRosters(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39002) == true &&
        (filter['#t'] as List?)?.contains('group') == true;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> oldRoster;
    final (app, other, _, second) = await _start(
      tester,
      overrides: [
        verifiedProfileDiscoveryFetchProvider.overrideWith(
          (ref) =>
              () async => {
                'self': relayKeys.public,
                'supported_extensions': ['buzz-mentionable-groups'],
              },
        ),
      ],
      seed: (app) {
        app.relay.seed([
          metadata(app.relay, eng, 'eng', now - 1000, on: true),
          roster(app.relay, eng),
        ]);
        oldRoster = app.relay.delayQuery(readsRosters);
      },
    );
    // The new community has a group that is off, and its edit follow is slow
    // to be admitted.
    other.seed([
      metadata(other, design, 'design', now - 1000),
      roster(other, design),
    ]);
    final admit = other.holdReq(
      (filter) =>
          (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
          true,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.settle(const Duration(milliseconds: 500));
    await container
        .read(communityListProvider.notifier)
        .switchCommunity(second.id);
    await app.settle(const Duration(seconds: 3));
    expect(container.read(activeCommunityProvider).value?.id, second.id);
    expect(container.read(channelGroupsProvider)[design]?.group, isNull);
    // The old community's read ends.
    oldRoster.complete();
    await app.settle(const Duration(seconds: 2));
    // An admin turns the group on in the new one, and the follow is admitted.
    other.seed([metadata(other, design, 'design', now + 20, on: true)]);
    admit.complete();
    await app.settle(const Duration(seconds: 10));
    expect(
      container.read(channelGroupsProvider)[design]?.group?.handle,
      'design',
    );
    await app.quit();
  });
}

/// A reader who has muted [muted] channels.
class _Muted extends ChannelMutesNotifier {
  _Muted(this.muted);
  final Set<String> muted;

  @override
  ChannelMutesState build() => ChannelMutesState(
    isReady: true,
    store: ChannelMuteStore(
      channels: {
        for (final id in muted)
          id: const ChannelMuteEntry(muted: true, updatedAt: 1),
      },
    ),
  );
}
