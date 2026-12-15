import 'dart:async';
import 'dart:convert';

import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_unread.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/shared/background_refresh/background_refresh.dart';
import 'package:buzz/shared/background_refresh/background_refresh_provider.dart';
import 'package:buzz/shared/channels/channel_list_snapshot.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _added = '22222222-2222-4222-8222-222222222222';
const _third = '33333333-3333-4333-8333-333333333333';
const _fourth = '55555555-5555-4555-8555-555555555555';
const _dm = '44444444-4444-4444-8444-444444444444';
const _fifth = '66666666-6666-4666-8666-666666666666';
const _sixth = '77777777-7777-4777-8777-777777777777';
const _seventh = '88888888-8888-4888-8888-888888888888';
const _eighth = '99999999-9999-4999-8999-999999999999';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  // Tests here drive the binding's lifecycle, which the app's lifecycle
  // provider starts from, so none may leave it in the background.
  tearDown(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  test('while open, the channel list is read again soon after a live event '
      'says it changed, and only then', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    fakeAsync((async) {
      final relay = FakeRelay();
      var version = 0;
      NostrEvent roster(String channel, {bool withMe = true}) => relay.sign(
        kind: 39002,
        createdAt: 1700000000 + ++version,
        tags: [
          ['d', channel],
          if (withMe) ['p', relay.pubkey],
        ],
      );
      NostrEvent meta(String channel, String name, {bool archived = false}) =>
          relay.sign(
            kind: 39000,
            createdAt: 1700000000 + ++version,
            tags: [
              ['d', channel],
              ['name', name],
              ['t', 'stream'],
              ['public'],
              if (archived) ['archived'],
            ],
          );
      NostrEvent notice(int kind, String channel) => relay.sign(
        kind: kind,
        tags: [
          ['p', relay.pubkey],
          ['h', channel],
        ],
      );
      NostrEvent system(String type) => relay.sign(
        kind: EventKind.systemMessage,
        content: jsonEncode({'type': type}),
        tags: [
          ['h', _channel],
        ],
      );
      relay.seed([roster(_channel), meta(_channel, 'general')]);
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      final channels = container.listen(channelsProvider, (_, _) {});
      int membershipReads() => relay.queries
          .expand((filters) => filters)
          .where(
            (f) =>
                f.containsKey('#p') &&
                f['kinds'].contains(39002) &&
                f['until'] == null,
          )
          .length;
      List<String> names() => [
        for (final channel in channels.read().requireValue) channel.name,
      ];
      void minutes(int n) => async.elapse(Duration(minutes: n));
      void seconds(int n) => async.elapse(Duration(seconds: n));

      async.elapse(const Duration(milliseconds: 50));
      expect(names(), ['general']);
      expect(membershipReads(), 1);

      // Nothing changed: nothing is read.
      minutes(5);
      expect(membershipReads(), 1);

      // Someone adds the reader to a channel. The list is read once the
      // notices go quiet for two seconds.
      relay.seed([roster(_added), meta(_added, 'added')]);
      relay.deliver(notice(EventKind.memberAddedNotification, _added));
      seconds(1);
      expect(membershipReads(), 1);
      seconds(2);
      expect(membershipReads(), 2);
      expect(names(), unorderedEquals(['general', 'added']));
      minutes(3);
      expect(membershipReads(), 2);

      // A listed channel is renamed.
      relay.seed([meta(_channel, 'renamed')]);
      relay.deliver(
        relay.sign(
          kind: EventKind.nip29EditMetadata,
          tags: [
            ['h', _channel],
            ['name', 'renamed'],
          ],
        ),
      );
      seconds(3);
      expect(membershipReads(), 3);
      expect(names(), unorderedEquals(['renamed', 'added']));

      // A member joining doesn't change the list; archiving it does.
      relay.deliver(system('member_joined'));
      minutes(2);
      expect(membershipReads(), 3);
      relay.deliver(system('channel_archived'));
      seconds(3);
      expect(membershipReads(), 4);
      // So does the relay archiving an idle ephemeral channel. Coming just
      // after a read, it is read once ten seconds have passed since that one.
      relay.deliver(system('channel_auto_archived'));
      seconds(3);
      expect(membershipReads(), 4);
      seconds(7);
      expect(membershipReads(), 5);
      minutes(1);

      // A steady stream of changes is read ten seconds after the first, and
      // then no more often than every ten seconds.
      for (var i = 0; i < 12; i++) {
        relay.deliver(system('topic_changed'));
        seconds(1);
      }
      expect(membershipReads(), 6);
      seconds(7);
      expect(membershipReads(), 6);
      seconds(2);
      expect(membershipReads(), 7);
      minutes(1);

      // A read that fails is retried with backoff, but still no sooner than
      // ten seconds after it.
      expect(names(), unorderedEquals(['renamed', 'added']));
      relay.failQuery(
        (f) => f.containsKey('#p') && (f['kinds'] as List).contains(39002),
      );
      // Like the relay, keep only the latest metadata for the channel.
      relay.stored.removeWhere(
        (e) => e.kind == 39000 && e.getTagValue('d') == _channel,
      );
      relay.seed([meta(_channel, 'retried')]);
      relay.deliver(system('topic_changed'));
      seconds(3);
      expect(names(), unorderedEquals(['renamed', 'added']));
      seconds(7);
      expect(names(), unorderedEquals(['renamed', 'added']));
      seconds(3);
      expect(names(), unorderedEquals(['retried', 'added']));
      final readsAfterRetry = membershipReads();
      minutes(10);
      expect(membershipReads(), readsAfterRetry);

      // A burst of changes costs one read.
      // The relay replaces the channel's roster with one without the reader.
      relay.stored.removeWhere(
        (e) => e.kind == 39002 && e.getTagValue('d') == _added,
      );
      relay.seed([roster(_added, withMe: false)]);
      relay.deliver(notice(EventKind.memberRemovedNotification, _added));
      relay.deliver(system('topic_changed'));
      seconds(3);
      expect(membershipReads(), readsAfterRetry + 1);
      expect(names(), ['retried']);
      minutes(3);
      expect(membershipReads(), readsAfterRetry + 1);

      // Another device hides a DM. The read that follows doesn't get the
      // hidden DMs, so it keeps the DM shown and is retried.
      relay.seed([
        roster(_dm),
        relay.sign(
          kind: 39000,
          createdAt: 1700000000 + ++version,
          tags: [
            ['d', _dm],
            ['name', 'dm'],
            ['t', 'dm'],
            ['private'],
            ['p', relay.pubkey],
          ],
        ),
      ]);
      relay.deliver(notice(EventKind.memberAddedNotification, _dm));
      seconds(3);
      expect(names(), unorderedEquals(['retried', 'dm']));
      minutes(1);
      relay.refuseReq(
        (f) =>
            (f['kinds'] as List).length == 1 &&
            (f['kinds'] as List).single == EventKind.dmVisibility,
        'error: unavailable',
      );
      relay.deliver(
        relay.sign(
          kind: EventKind.dmVisibility,
          tags: [
            ['p', relay.pubkey],
            ['h', _dm],
          ],
        ),
      );
      seconds(3);
      expect(names(), unorderedEquals(['retried', 'dm']));
      seconds(10);
      expect(names(), ['retried']);
      final readsAfterHide = membershipReads();
      minutes(10);
      expect(membershipReads(), readsAfterHide);

      // The list is rebuilt in place, as creating a Solo channel does, and
      // the read that follows fails. It is retried.
      relay.seed([roster(_third), meta(_third, 'third')]);
      relay.failQuery(
        (f) => f.containsKey('#p') && (f['kinds'] as List).contains(39002),
      );
      container.invalidate(channelsProvider);
      seconds(1);
      expect(names(), ['retried']);
      seconds(10);
      expect(names(), unorderedEquals(['retried', 'third']));
      final readsAfterRebuild = membershipReads();
      minutes(10);
      expect(membershipReads(), readsAfterRebuild);

      // A slow read is still running when the next change comes due. The
      // change waits for the read to finish and then for the 10s gap, not
      // just for the read. Each of the read's queries takes seven seconds.
      var slowQuery = relay.holdQuery();
      relay.deliver(system('topic_changed'));
      seconds(3);
      final slowRead = membershipReads();
      seconds(4);
      relay.deliver(system('topic_changed'));
      seconds(2);
      slowQuery.complete();
      slowQuery = relay.holdQuery();
      seconds(4);
      slowQuery.complete();
      seconds(1);
      expect(membershipReads(), slowRead);
      seconds(9);
      expect(membershipReads(), slowRead + 1);
      minutes(10);
      expect(membershipReads(), slowRead + 1);

      // A reconnect read fails, and its retry comes due while a slow read
      // after another reconnect is running. That read covers every change,
      // so the backoff starts over: the next failure is retried after the
      // first backoff step again, not a doubled one.
      bool isMembership(Map<String, dynamic> f) =>
          f.containsKey('#p') && (f['kinds'] as List).contains(39002);
      relay
        ..failQuery(isMembership)
        ..drop();
      seconds(1);
      final slowReconnect = relay.holdQuery();
      relay.drop();
      seconds(7);
      slowReconnect.complete();
      minutes(10);
      final readsAfterCovered = membershipReads();
      relay
        ..failQuery(isMembership)
        ..drop();
      while (membershipReads() == readsAfterCovered) {
        async.elapse(const Duration(milliseconds: 100));
      }
      // The first step is 3.75-6.25s with jitter; a doubled one is 7.5s or
      // more.
      async.elapse(const Duration(milliseconds: 6800));
      expect(membershipReads(), readsAfterCovered + 2);
      minutes(10);
      expect(membershipReads(), readsAfterCovered + 2);

      // On a cold load with no saved list, as after a fresh sign-in, the
      // read doesn't get the hidden DMs. It keeps the DM shown and is
      // retried.
      final fresh = FakeRelay();
      fresh
        ..seed([
          fresh.sign(
            kind: 39002,
            tags: [
              ['d', _dm],
              ['p', fresh.pubkey],
            ],
          ),
          fresh.sign(
            kind: 39000,
            tags: [
              ['d', _dm],
              ['name', 'dm'],
              ['t', 'dm'],
              ['private'],
              ['p', fresh.pubkey],
            ],
          ),
          fresh.sign(
            kind: EventKind.dmVisibility,
            tags: [
              ['p', fresh.pubkey],
              ['h', _dm],
            ],
          ),
        ])
        ..refuseReq(
          (f) =>
              (f['kinds'] as List).length == 1 &&
              (f['kinds'] as List).single == EventKind.dmVisibility,
          'error: unavailable',
        );
      final cold = ProviderContainer(
        overrides: [
          ...fresh.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(cold.dispose);
      final coldChannels = cold.listen(channelsProvider, (_, _) {});
      List<String> coldNames() => [
        for (final channel in coldChannels.read().requireValue) channel.name,
      ];
      int coldReads() => fresh.queries
          .expand((filters) => filters)
          .where((f) => f.containsKey('#p') && f['kinds'].contains(39002))
          .length;
      seconds(1);
      expect(coldNames(), ['dm']);
      seconds(10);
      expect(coldNames(), isEmpty);
      final coldReadsAfterRetry = coldReads();
      minutes(10);
      expect(coldReads(), coldReadsAfterRetry);
    });
  });

  for (final refused in ['notices', 'live chunk']) {
    test('refused $refused are retried with backoff, then the list catches '
        'up once', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      fakeAsync((async) {
        final relay = FakeRelay();
        var version = 0;
        NostrEvent roster(String channel, {bool withMe = true}) => relay.sign(
          kind: 39002,
          createdAt: 1700000000 + ++version,
          tags: [
            ['d', channel],
            if (withMe) ['p', relay.pubkey],
          ],
        );
        NostrEvent meta(String channel, String name) => relay.sign(
          kind: 39000,
          createdAt: 1700000000 + ++version,
          tags: [
            ['d', channel],
            ['name', name],
            ['t', 'stream'],
            ['public'],
          ],
        );
        // Like the relay, keep only the latest addressable event.
        void replace(NostrEvent event) {
          relay.stored.removeWhere(
            (e) =>
                e.kind == event.kind &&
                e.getTagValue('d') == event.getTagValue('d'),
          );
          relay.seed([event]);
        }

        void notice(int kind, String channel) => relay.deliver(
          relay.sign(
            kind: kind,
            tags: [
              ['p', relay.pubkey],
              ['h', channel],
            ],
          ),
        );
        void rename(String name) {
          replace(meta(_channel, name));
          relay.deliver(
            relay.sign(
              kind: EventKind.nip29EditMetadata,
              tags: [
                ['h', _channel],
                ['name', name],
              ],
            ),
          );
        }

        bool isNotices(Map<String, dynamic> f) =>
            (f['kinds'] as List).contains(EventKind.memberAddedNotification);
        bool isChannelChunk(Map<String, dynamic> f) =>
            f['limit'] == 0 &&
            f['#h'] is List &&
            (f['#h'] as List).length == 1 &&
            (f['#h'] as List).single == _channel;
        final refusedReq = refused == 'notices' ? isNotices : isChannelChunk;
        int reqs(bool Function(Map<String, dynamic>) match) => relay.reqs
            .where((m) => m.skip(2).cast<Map<String, dynamic>>().any(match))
            .length;
        // The relay is over its subscription limit at launch and refuses
        // the subscription twice.
        const full = 'error: too many subscriptions';
        relay
          ..refuseReq(refusedReq, full)
          ..refuseReq(refusedReq, full)
          ..seed([roster(_channel), meta(_channel, 'general')]);
        final container = ProviderContainer(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
          ],
        );
        addTearDown(container.dispose);
        final channels = container.listen(channelsProvider, (_, _) {});
        int membershipReads() => relay.queries
            .expand((filters) => filters)
            .where(
              (f) =>
                  f.containsKey('#p') &&
                  f['kinds'].contains(39002) &&
                  f['until'] == null,
            )
            .length;
        List<String> names() => [
          for (final channel in channels.read().requireValue) channel.name,
        ];

        async.elapse(const Duration(milliseconds: 50));
        expect(names(), ['general']);
        expect(membershipReads(), 1);

        // While it is down, the list changes. The event has nowhere to go.
        if (refused == 'notices') {
          replace(roster(_added));
          relay.seed([meta(_added, 'added')]);
          notice(EventKind.memberAddedNotification, _added);
        } else {
          rename('renamed');
        }
        final caughtUp = refused == 'notices'
            ? ['general', 'added']
            : ['renamed'];

        // It is retried with backoff (5s, then 10s, each +/-25%) and admitted
        // by 19s. What it missed is not replayed, so once it has stayed up
        // for 2s the list is read again to catch up.
        async.elapse(const Duration(seconds: 3));
        expect(reqs(refusedReq), 1);
        async.elapse(const Duration(seconds: 7));
        expect(reqs(refusedReq), 2);
        expect(membershipReads(), 1);
        async.elapse(const Duration(seconds: 11));
        expect(reqs(refusedReq), 3);
        expect(membershipReads(), 2);
        expect(names(), unorderedEquals(caughtUp));
        async.elapse(const Duration(minutes: 5));
        expect(membershipReads(), 2);
        expect(reqs(refusedReq), 3);

        // Having stayed up, it starts its backoff over: when the relay
        // drops it, it is reopened within about 5s and catches up again.
        relay.closeLive(refusedReq, full);
        async.elapse(const Duration(seconds: 7));
        expect(reqs(refusedReq), 4);
        async.elapse(const Duration(seconds: 2));
        expect(membershipReads(), 3);
        async.elapse(const Duration(minutes: 1));

        // It is live.
        if (refused == 'notices') {
          replace(roster(_added, withMe: false));
          notice(EventKind.memberRemovedNotification, _added);
        } else {
          rename('live');
        }
        async.elapse(const Duration(seconds: 3));
        expect(membershipReads(), 4);
        expect(names(), refused == 'notices' ? ['general'] : ['live']);
        async.elapse(const Duration(minutes: 1));

        // The relay closes it for a reason that may clear, and the relay
        // session reopens it itself a second later. What changed meanwhile
        // is not replayed, so the list catches up once.
        relay.closeLive(refusedReq, 'error: relay busy');
        if (refused == 'notices') {
          replace(roster(_added));
          notice(EventKind.memberAddedNotification, _added);
        } else {
          rename('reopened');
        }
        async.elapse(const Duration(seconds: 2));
        expect(reqs(refusedReq), 5);
        expect(membershipReads(), 4);
        async.elapse(const Duration(seconds: 2));
        expect(membershipReads(), 5);
        expect(
          names(),
          unorderedEquals(
            refused == 'notices' ? ['general', 'added'] : ['reopened'],
          ),
        );
        async.elapse(const Duration(minutes: 5));
        expect(membershipReads(), 5);

        // One reopened and then closed again before its read is due counts
        // only once it stays up: here, after two more refusals (1s, 2s, 4s).
        relay.closeLive(refusedReq, 'error: relay busy');
        async.elapse(const Duration(milliseconds: 1500));
        expect(reqs(refusedReq), 6);
        relay
          ..closeLive(refusedReq, 'error: relay busy')
          ..refuseReq(refusedReq, 'error: relay busy')
          ..refuseReq(refusedReq, 'error: relay busy');
        async.elapse(const Duration(milliseconds: 6500));
        expect(reqs(refusedReq), 8);
        expect(membershipReads(), 5);
        async.elapse(const Duration(seconds: 5));
        expect(reqs(refusedReq), 9);
        expect(membershipReads(), 6);
        async.elapse(const Duration(minutes: 5));
        expect(membershipReads(), 6);

        // Dropped as over the limit, it is retried after about 5s, but the
        // relay now refuses it for good. That can't clear on this
        // connection, so it is left alone.
        relay
          ..closeLive(refusedReq, full)
          ..refuseReq(refusedReq, 'restricted: not allowed');
        async.elapse(const Duration(seconds: 7));
        expect(reqs(refusedReq), 10);
        async.elapse(const Duration(minutes: 10));
        expect(reqs(refusedReq), 10);
        expect(membershipReads(), 6);

        // A new connection tries it again, and reads the list.
        void lifecycle(AppLifecycleState state) =>
            binding.handleAppLifecycleStateChanged(state);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        async.elapse(const Duration(minutes: 1));
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        async.elapse(const Duration(seconds: 1));
        expect(reqs(refusedReq), 11);
        expect(membershipReads(), 7);
      });
    });
  }

  test(
    'the channel list reconciles once per resume and stays quiet while away',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      fakeAsync((async) {
        var now = DateTime(2026, 10, 20, 12);
        final relay = FakeRelay(now: () => now);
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
        final container = ProviderContainer(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
          ],
        );
        addTearDown(container.dispose);
        final channels = container.listen(channelsProvider, (_, _) {});
        // A membership read is paginated; count each read's first page.
        int membershipReads() => relay.queries
            .expand((filters) => filters)
            .where(
              (f) =>
                  f.containsKey('#p') &&
                  f['kinds'].contains(39002) &&
                  f['until'] == null,
            )
            .length;
        void lifecycle(AppLifecycleState state) =>
            binding.handleAppLifecycleStateChanged(state);
        void settle() => async.elapse(const Duration(milliseconds: 50));

        settle();
        expect(channels.read().requireValue.single.name, 'general');
        expect(membershipReads(), 1);

        // Control Center, Notification Center or a system alert passes
        // through inactive without leaving the foreground: not a resume.
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(membershipReads(), 1);

        // Backgrounded while the session is still connected through its
        // grace period: nothing is read until the app returns.
        async.elapse(const Duration(seconds: 58));
        expect(membershipReads(), 1);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        async.elapse(const Duration(minutes: 3));
        expect(
          container.read(relaySessionProvider).status,
          isNot(SessionStatus.connected),
        );
        expect(membershipReads(), 1);

        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(
          container.read(relaySessionProvider).status,
          SessionStatus.connected,
        );
        expect(membershipReads(), 2);

        // The OS suspends the app, so the session's pause timer never fires
        // and it still believes it is connected when the app resumes. It
        // reconnects; the list reconciles once, after AUTH, not before too.
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        now = now.add(const Duration(minutes: 10));
        final auth = relay.holdAuth();
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(membershipReads(), 2);
        auth.complete();
        settle();
        expect(
          container.read(relaySessionProvider).status,
          SessionStatus.connected,
        );
        expect(membershipReads(), 3);
        expect(relay.reqsBeforeAuth, isEmpty);
        expect(channels.read().requireValue.single.name, 'general');

        // A read after a reconnect or a resume that fails is retried, so
        // what changed while away still shows up.
        List<String> names() => [
          for (final channel in channels.read().requireValue) channel.name,
        ];
        void addChannel(String id, String name) => relay.seed([
          relay.sign(
            kind: 39002,
            tags: [
              ['d', id],
              ['p', relay.pubkey],
            ],
          ),
          relay.sign(
            kind: 39000,
            tags: [
              ['d', id],
              ['name', name],
              ['t', 'stream'],
              ['public'],
            ],
          ),
        ]);
        void failNextMembershipRead() => relay.failQuery(
          (f) => f.containsKey('#p') && (f['kinds'] as List).contains(39002),
        );

        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        async.elapse(const Duration(minutes: 3));
        addChannel(_added, 'added');
        failNextMembershipRead();
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(membershipReads(), 4);
        expect(names(), ['general']);
        async.elapse(const Duration(seconds: 7));
        expect(membershipReads(), 5);
        expect(names(), unorderedEquals(['general', 'added']));
        async.elapse(const Duration(minutes: 1));

        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        // Back within the session's 5s grace, so it stays connected.
        async.elapse(const Duration(seconds: 1));
        addChannel(_third, 'third');
        failNextMembershipRead();
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(
          container.read(relaySessionProvider).status,
          SessionStatus.connected,
        );
        expect(membershipReads(), 6);
        expect(names(), unorderedEquals(['general', 'added']));
        async.elapse(const Duration(seconds: 7));
        expect(membershipReads(), 7);
        expect(names(), unorderedEquals(['general', 'added', 'third']));
        async.elapse(const Duration(minutes: 10));
        expect(membershipReads(), 7);

        // The retry comes due while Control Center is open. That is still the
        // foreground and no resume follows it, so the retry is not left to one.
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.paused);
        async.elapse(const Duration(seconds: 1));
        addChannel(_fourth, 'fourth');
        failNextMembershipRead();
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(membershipReads(), 8);
        lifecycle(AppLifecycleState.inactive);
        async.elapse(const Duration(seconds: 7));
        lifecycle(AppLifecycleState.resumed);
        settle();
        expect(membershipReads(), 9);
        expect(
          names(),
          unorderedEquals(['general', 'added', 'third', 'fourth']),
        );
        async.elapse(const Duration(minutes: 10));
        expect(membershipReads(), 9);

        // The connection drops and a message lands in a quiet channel. The
        // unread catch-up after the reconnect fails, and is retried until the
        // channel shows as unread.
        Set<String> unread() => computeUnreadChannelIds(
          channels: container.read(channelsProvider).value!,
          readState: container.read(readStateProvider),
          channelsNotifier: container.read(channelsProvider.notifier),
        );
        bool isCatchUp(Map<String, dynamic> f) =>
            f['since'] != null &&
            (f['kinds'] as List).contains(EventKind.streamMessage);
        int catchUps() =>
            relay.queries.where((filters) => filters.any(isCatchUp)).length;
        expect(unread(), isEmpty);
        final incomplete = container.listen(
          unreadHistoryIncompleteProvider,
          (_, _) {},
        );
        final catchUpsBefore = catchUps();
        relay.failQuery(isCatchUp, body: '{"error":"query timed out"}');
        relay.drop();
        relay.seed([
          relay.sign(
            kind: EventKind.streamMessage,
            content: 'while down',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            tags: [
              ['h', _added],
            ],
          ),
        ]);
        async.elapse(const Duration(seconds: 2));
        expect(catchUps(), catchUpsBefore + 1);
        expect(incomplete.read(), isTrue);
        expect(unread(), isEmpty);
        async.elapse(const Duration(seconds: 15));
        expect(catchUps(), catchUpsBefore + 2);
        expect(incomplete.read(), isFalse);
        incomplete.close();
        expect(unread(), {_added});
        async.elapse(const Duration(minutes: 10));
        expect(catchUps(), catchUpsBefore + 2);

        // Again, but the batch is only partly unavailable: it falls back to
        // per-channel reads, and only one channel's read fails. That channel
        // is caught up on the retry.
        relay
          ..failQuery(isCatchUp)
          ..refuseReq(
            (f) =>
                isCatchUp(f) &&
                f['limit'] != 0 &&
                (f['#h'] as List? ?? const []).contains(_channel),
            'error: unavailable',
          )
          ..drop()
          ..seed([
            relay.sign(
              kind: EventKind.streamMessage,
              content: 'while down again',
              createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
              tags: [
                ['h', _channel],
              ],
            ),
          ]);
        async.elapse(const Duration(seconds: 2));
        expect(catchUps(), catchUpsBefore + 3);
        expect(unread(), {_added});
        async.elapse(const Duration(seconds: 15));
        expect(catchUps(), catchUpsBefore + 4);
        expect(unread(), {_added, _channel});
        async.elapse(const Duration(minutes: 10));
        expect(catchUps(), catchUpsBefore + 4);
      });
    },
  );

  test(
    'a background refresh reads the list once on its own connection, and '
    'opening the app during one reads it once more, as any open does',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      fakeAsync((async) {
        var now = DateTime(2026, 10, 20, 12);
        final relay = FakeRelay(now: () => now);
        void addChannel(String id, String name) => relay.seed([
          relay.sign(
            kind: 39002,
            tags: [
              ['d', id],
              ['p', relay.pubkey],
            ],
          ),
          relay.sign(
            kind: 39000,
            tags: [
              ['d', id],
              ['name', name],
              ['t', 'stream'],
              ['public'],
            ],
          ),
        ]);
        addChannel(_channel, 'general');
        final container = ProviderContainer(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
            ageSignalProvider.overrideWith(_AgeSignal.new),
            // The stored community list lives in the keychain.
            activeCommunityProvider.overrideWith((ref) async => null),
          ],
        );
        addTearDown(container.dispose);
        final channels = container.listen(channelsProvider, (_, _) {});
        final background = container.read(backgroundRefreshRunProvider);
        // The signed-in app keeps presence live.
        container.listen(presenceProvider, (_, _) {});
        List<String> presence() => [
          for (final event in relay.published)
            if (event.kind == EventKind.presenceUpdate) event.content,
        ];
        int membershipReads() => relay.queries
            .expand((filters) => filters)
            .where(
              (f) =>
                  f.containsKey('#p') &&
                  f['kinds'].contains(39002) &&
                  f['until'] == null,
            )
            .length;
        // Requests for a membership page after the first.
        int membershipPages() => relay.queries
            .expand((filters) => filters)
            .where(
              (f) =>
                  f.containsKey('#p') &&
                  f['kinds'].contains(39002) &&
                  f['until'] != null,
            )
            .length;
        bool isMembershipRead(Map<String, dynamic> f) =>
            f.containsKey('#p') &&
            f['kinds'].contains(39002) &&
            f['until'] == null;
        // Websocket requests for channel metadata.
        int metadataReqs() => relay.reqs
            .where(
              (m) => m
                  .skip(2)
                  .any(
                    (f) =>
                        ((f as Map<String, dynamic>)['kinds'] as List?)
                            ?.contains(39000) ==
                        true,
                  ),
            )
            .length;
        // Requests for the latest messages of [id], among others.
        int latestQueries(String id) => relay.queries
            .expand((filters) => filters)
            .where(
              (f) =>
                  (f['#h'] as List?)?.contains(id) == true &&
                  f['limit'] == 20 &&
                  f['since'] == null &&
                  f['until'] == null,
            )
            .length;
        List<String> names() => [
          for (final channel in channels.read().requireValue) channel.name,
        ];
        SessionStatus status() => container.read(relaySessionProvider).status;
        void lifecycle(AppLifecycleState state) =>
            binding.handleAppLifecycleStateChanged(state);
        void leave() {
          lifecycle(AppLifecycleState.inactive);
          lifecycle(AppLifecycleState.hidden);
          lifecycle(AppLifecycleState.paused);
        }

        void open() {
          lifecycle(AppLifecycleState.hidden);
          lifecycle(AppLifecycleState.inactive);
          lifecycle(AppLifecycleState.resumed);
        }

        void settle() => async.elapse(const Duration(milliseconds: 50));
        BackgroundRefreshOutcome? outcome;
        // The connect waits in 100 ms steps for the session to be ready.
        void runRefresh() {
          outcome = null;
          unawaited(background.run().then((value) => outcome = value));
          settle();
        }

        void connectWait() => async.elapse(const Duration(milliseconds: 200));

        settle();
        expect(names(), ['general']);
        expect(membershipReads(), 1);

        // Away long enough for the session to disconnect. The refresh's own
        // connect reads the list once, and reports success only after that.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        expect(status(), isNot(SessionStatus.connected));
        expect(presence().last, 'away');
        final presenceBefore = presence().length;
        addChannel(_added, 'added');
        runRefresh();
        connectWait();
        expect(outcome, BackgroundRefreshOutcome.completed);
        expect(membershipReads(), 2);
        expect(names(), unorderedEquals(['general', 'added']));
        // The user is still away, so the refresh's connect publishes no
        // presence.
        expect(presence(), hasLength(presenceBefore));
        // The hold ends with the run, and the usual grace disconnect follows.
        async.elapse(const Duration(seconds: 6));
        expect(status(), isNot(SessionStatus.connected));
        open();
        settle();
        expect(membershipReads(), 3);

        // Back within the grace period, the socket is still open. The refresh
        // reads anyway: what that connection settled may be out of date. It
        // reads as a reconnect does, so the latest messages of channels
        // already listed are not read again.
        leave();
        async.elapse(const Duration(seconds: 1));
        addChannel(_third, 'third');
        final generalLatestBefore = latestQueries(_channel);
        runRefresh();
        expect(status(), SessionStatus.connected);
        expect(outcome, BackgroundRefreshOutcome.completed);
        expect(membershipReads(), 4);
        expect(names(), unorderedEquals(['general', 'added', 'third']));
        expect(latestQueries(_channel), generalLatestBefore);
        async.elapse(const Duration(seconds: 6));
        open();
        settle();

        // A refresh over that socket whose read fails ends then: nothing
        // retries a read in the background. It disconnects at once, so an
        // open 2 s after the leave reconnects and reads the list rather than
        // keep that socket.
        leave();
        async.elapse(const Duration(seconds: 1));
        relay.failQuery(isMembershipRead);
        runRefresh();
        expect(outcome, BackgroundRefreshOutcome.incomplete);
        expect(status(), isNot(SessionStatus.connected));
        async.elapse(const Duration(milliseconds: 950));
        final socketsBeforeIncompleteOpen = relay.sockets.length;
        final readsBeforeIncompleteOpen = membershipReads();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(relay.sockets, hasLength(socketsBeforeIncompleteOpen + 1));
        expect(membershipReads(), readsBeforeIncompleteOpen + 1);

        // A refresh after a disconnect waits for the read the new connection
        // starts, and ends once that read is in.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        final reconnectRead = relay.holdQuery(match: isMembershipRead);
        runRefresh();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(outcome, isNull);
        reconnectRead.complete();
        settle();
        expect(outcome, BackgroundRefreshOutcome.completed);

        // The socket drops while the refresh's read waits on its membership
        // query. The next connection reads at once rather than queue behind
        // that read.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        final firstAnswer = relay.holdQuery(
          match: (f) => f.containsKey('#p') && f['kinds'].contains(39002),
        );
        runRefresh();
        connectWait();
        final readsBeforeDrop = membershipReads();
        final reconnectAuth = relay.holdAuth();
        relay.drop();
        open();
        settle();
        expect(status(), isNot(SessionStatus.connected));
        expect(membershipReads(), readsBeforeDrop);
        reconnectAuth.complete();
        settle();
        expect(status(), SessionStatus.connected);
        expect(membershipReads(), readsBeforeDrop + 1);
        firstAnswer.complete();
        settle();

        // iOS can end a refresh with its read still out. The run disconnects
        // at once, so an open 2 s after the leave reconnects, and the list is
        // read at once rather than after the old read's requests time out.
        leave();
        async.elapse(const Duration(seconds: 1));
        final slowMetadata = relay.holdReq();
        runRefresh();
        background.expire();
        settle();
        expect(outcome, BackgroundRefreshOutcome.expired);
        expect(status(), isNot(SessionStatus.connected));
        async.elapse(const Duration(milliseconds: 900));
        final socketsBeforeExpiredOpen = relay.sockets.length;
        final readsBeforeReplacedOpen = membershipReads();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(relay.sockets, hasLength(socketsBeforeExpiredOpen + 1));
        expect(membershipReads(), readsBeforeReplacedOpen + 1);
        slowMetadata.complete();
        settle();

        // The same holds when the read was waiting on its membership query,
        // which goes over HTTP and ends with no socket.
        leave();
        async.elapse(const Duration(seconds: 1));
        final slowMemberships = relay.holdQuery();
        runRefresh();
        background.expire();
        settle();
        expect(outcome, BackgroundRefreshOutcome.expired);
        now = now.add(const Duration(minutes: 3));
        final readsBeforeHttpOpen = membershipReads();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(membershipReads(), readsBeforeHttpOpen + 1);
        final pagesBeforeAnswer = membershipPages();
        slowMemberships.complete();
        settle();
        expect(
          membershipPages(),
          pagesBeforeAnswer + 1,
          reason:
              'Only the new read asks for the next page; the retired one '
              'stops',
        );
        expect(names(), unorderedEquals(['general', 'added', 'third']));

        // A reconnect retires a read waiting on its latest-message batch.
        // When that batch then fails, the retired read sends no websocket
        // fallback for it.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        addChannel(_fifth, 'fifth');
        bool latestFor(Map<String, dynamic> f) =>
            (f['#h'] as List?)?.contains(_fifth) == true &&
            f['limit'] == 20 &&
            f['since'] == null &&
            f['until'] == null;
        var batchHeld = false;
        final heldBatch = relay.holdQuery(
          match: (f) {
            if (batchHeld || !latestFor(f)) return false;
            return batchHeld = true;
          },
        );
        runRefresh();
        connectWait();
        expect(batchHeld, isTrue);
        relay.drop();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(names(), contains('fifth'));
        int latestReqs() => relay.reqs
            .where(
              (m) => m.skip(2).any((f) => latestFor(f as Map<String, dynamic>)),
            )
            .length;
        final latestReqsBefore = latestReqs();
        relay.failQuery(latestFor);
        heldBatch.complete();
        settle();
        expect(
          latestReqs(),
          latestReqsBefore,
          reason: 'The retired read sent a fallback after its batch failed',
        );

        // Opening Buzz while the refresh's reconnect read waits on its
        // membership query ends the run. The open drops the refresh's
        // connection and reads the list once over a new one, as after any
        // long absence. A slow batch on that read is not retired by another.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        addChannel(_sixth, 'sixth');
        var grantReadHeld = false;
        final grantRead = relay.holdQuery(
          match: (f) {
            if (grantReadHeld || !isMembershipRead(f)) return false;
            return grantReadHeld = true;
          },
        );
        runRefresh();
        connectWait();
        expect(grantReadHeld, isTrue);
        final socketsBeforeOpen = relay.sockets.length;
        final readsBeforeSlowOpen = membershipReads();
        var openBatchHeld = false;
        final openBatch = relay.holdQuery(
          match: (f) {
            final latest =
                f.containsKey('#h') &&
                f['limit'] == 20 &&
                f['since'] == null &&
                f['until'] == null;
            if (openBatchHeld || !latest) return false;
            return openBatchHeld = true;
          },
        );
        open();
        connectWait();
        expect(outcome, BackgroundRefreshOutcome.opened);
        expect(relay.sockets, hasLength(socketsBeforeOpen + 1));
        expect(openBatchHeld, isTrue);
        expect(membershipReads(), readsBeforeSlowOpen + 1);
        grantRead.complete();
        settle();
        async.elapse(const Duration(seconds: 7));
        openBatch.complete();
        connectWait();
        expect(
          membershipReads(),
          readsBeforeSlowOpen + 1,
          reason: 'A third read retired the open\'s',
        );
        expect(names(), contains('sixth'));

        // Quick Send reopens the socket in the background and, opening the
        // DM, starts a full read of the list. A refresh on that socket joins
        // that read rather than start one that would retire it, and settles
        // on its result.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        final session = container.read(relaySessionProvider.notifier);
        session.onAppResumed();
        connectWait();
        expect(status(), SessionStatus.connected);
        addChannel(_seventh, 'seventh');
        final readsBeforeQuickSend = membershipReads();
        var quickSendReadHeld = false;
        final quickSendRead = relay.holdQuery(
          match: (f) {
            if (quickSendReadHeld || !isMembershipRead(f)) return false;
            return quickSendReadHeld = true;
          },
        );
        unawaited(container.read(channelsProvider.notifier).refresh());
        settle();
        expect(quickSendReadHeld, isTrue);
        session.onAppPaused();
        runRefresh();
        connectWait();
        expect(outcome, isNull);
        expect(membershipReads(), readsBeforeQuickSend + 1);
        quickSendRead.complete();
        connectWait();
        expect(outcome, BackgroundRefreshOutcome.completed);
        expect(
          membershipReads(),
          readsBeforeQuickSend + 1,
          reason: 'The refresh started a second full read',
        );
        // Quick Send's read was not retired: it installed the list.
        expect(names(), contains('seventh'));

        // When the joined read fails, the refresh fails with it.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        session.onAppResumed();
        connectWait();
        expect(status(), SessionStatus.connected);
        var failingReadHeld = false;
        final failingRead = relay.holdQuery(
          match: (f) {
            if (failingReadHeld || !isMembershipRead(f)) return false;
            return failingReadHeld = true;
          },
        );
        relay.failQuery(isMembershipRead);
        unawaited(container.read(channelsProvider.notifier).refresh());
        settle();
        expect(failingReadHeld, isTrue);
        session.onAppPaused();
        runRefresh();
        connectWait();
        expect(outcome, isNull);
        failingRead.complete();
        connectWait();
        expect(outcome, BackgroundRefreshOutcome.incomplete);

        // A run cut off at its deadline with its read still out disconnects
        // at once rather than after the grace period, so an open after it
        // reconnects and reads the list rather than keep that socket.
        open();
        connectWait();
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        var deadlineReadHeld = false;
        final deadlineRead = relay.holdQuery(
          match: (f) {
            if (deadlineReadHeld || !isMembershipRead(f)) return false;
            return deadlineReadHeld = true;
          },
        );
        // iOS ran the task for most of its time before this run.
        outcome = null;
        unawaited(
          background
              .run(elapsed: const Duration(seconds: 24))
              .then((value) => outcome = value),
        );
        connectWait();
        expect(deadlineReadHeld, isTrue);
        expect(status(), SessionStatus.connected);
        async.elapse(const Duration(seconds: 1));
        expect(outcome, BackgroundRefreshOutcome.deadline);
        expect(status(), isNot(SessionStatus.connected));
        // The cut-off read stops with the run. Its membership answer, in
        // while Buzz is still in the background, asks for no further page and
        // leaves no metadata request queued for the next connection.
        final pagesBeforeLateAnswer = membershipPages();
        deadlineRead.complete();
        settle();
        expect(membershipPages(), pagesBeforeLateAnswer);
        final socketsBeforeDeadlineOpen = relay.sockets.length;
        final readsBeforeDeadlineOpen = membershipReads();
        final metadataReqsBeforeOpen = metadataReqs();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(relay.sockets, hasLength(socketsBeforeDeadlineOpen + 1));
        expect(membershipReads(), readsBeforeDeadlineOpen + 1);
        expect(metadataReqs(), metadataReqsBeforeOpen + 1);

        // A run that expires during its unread catch-up stops that catch-up
        // too. Its HTTP batch, failing while Buzz is suspended, falls back to
        // no websocket requests, so the open's new socket carries only the
        // open's own requests.
        bool isCatchUpBatch(Map<String, dynamic> f) => f['limit'] == 1000;
        int catchUpReqs() => relay.reqs
            .where(
              (m) => m
                  .skip(2)
                  .any((f) => isCatchUpBatch(f as Map<String, dynamic>)),
            )
            .length;
        open();
        connectWait();
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        var expiredCatchUpHeld = false;
        final expiredCatchUp = relay.holdQuery(
          match: (f) {
            if (expiredCatchUpHeld || !isCatchUpBatch(f)) return false;
            return expiredCatchUpHeld = true;
          },
        );
        runRefresh();
        connectWait();
        expect(expiredCatchUpHeld, isTrue);
        expect(outcome, isNull);
        background.expire();
        settle();
        expect(outcome, BackgroundRefreshOutcome.expired);
        expect(status(), isNot(SessionStatus.connected));
        relay.failQuery(isCatchUpBatch);
        expiredCatchUp.complete();
        settle();
        final catchUpReqsBeforeOpen = catchUpReqs();
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        expect(catchUpReqs(), catchUpReqsBeforeOpen);

        // A run cut off while it waits on a catch-up it didn't start, here
        // that of a read the app started on a socket a reply holds, leaves
        // that catch-up running for whoever waits on it.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        final releaseReply = session.holdForBackgroundWork(
          const Duration(seconds: 30),
        );
        unawaited(
          session.connectForBackgroundWork(timeout: const Duration(seconds: 5)),
        );
        connectWait();
        expect(status(), SessionStatus.connected);
        var callerReadHeld = false;
        final callerRead = relay.holdQuery(
          match: (f) {
            if (callerReadHeld || !isMembershipRead(f)) return false;
            return callerReadHeld = true;
          },
        );
        final notifier = container.read(channelsProvider.notifier);
        unawaited(notifier.refresh());
        settle();
        expect(callerReadHeld, isTrue);
        outcome = null;
        unawaited(
          background
              .run(elapsed: const Duration(seconds: 24))
              .then((value) => outcome = value),
        );
        settle();
        var callerCatchUpHeld = false;
        final callerCatchUp = relay.holdQuery(
          match: (f) {
            if (callerCatchUpHeld || !isCatchUpBatch(f)) return false;
            return callerCatchUpHeld = true;
          },
        );
        callerRead.complete();
        settle();
        expect(callerCatchUpHeld, isTrue);
        var callerSettled = false;
        unawaited(
          notifier.waitForUnreadCatchUp().then((_) => callerSettled = true),
        );
        async.elapse(const Duration(seconds: 1));
        expect(outcome, BackgroundRefreshOutcome.deadline);
        expect(status(), SessionStatus.connected);
        callerCatchUp.complete();
        settle();
        expect(callerSettled, isTrue);
        releaseReply();

        // A background run's own reads leave the list read's backoff to the
        // app's reads. After runs whose reads failed or were cut off, an open
        // whose first reads fail retries as soon as after any first failure:
        // the backoff starts at 5 s, with up to 25% jitter.
        Duration awaitMembershipRead(int count) {
          final giveUp = async.elapsed + const Duration(minutes: 5);
          while (membershipReads() < count && async.elapsed < giveUp) {
            async.elapse(const Duration(milliseconds: 50));
          }
          return async.elapsed;
        }

        Duration retryAfterOpen() {
          relay.failQuery(isMembershipRead);
          relay.failQuery(isMembershipRead);
          final reads = membershipReads();
          open();
          final first = awaitMembershipRead(reads + 1);
          final second = awaitMembershipRead(reads + 2);
          // The third read succeeds, and the backoff starts over.
          awaitMembershipRead(reads + 3);
          connectWait();
          expect(membershipReads(), reads + 3);
          return second - first;
        }

        void failedRuns(void Function() before) {
          for (var i = 0; i < 2; i++) {
            before();
            relay.failQuery(isMembershipRead);
            runRefresh();
            connectWait();
            expect(outcome, BackgroundRefreshOutcome.incomplete);
          }
          before();
          var cutOffReadHeld = false;
          final cutOffRead = relay.holdQuery(
            match: (f) {
              if (cutOffReadHeld || !isMembershipRead(f)) return false;
              return cutOffReadHeld = true;
            },
          );
          outcome = null;
          unawaited(
            background
                .run(elapsed: const Duration(seconds: 24))
                .then((value) => outcome = value),
          );
          connectWait();
          expect(cutOffReadHeld, isTrue);
          async.elapse(const Duration(seconds: 1));
          expect(outcome, BackgroundRefreshOutcome.deadline);
          cutOffRead.complete();
          settle();
        }

        const firstRetry = Duration(milliseconds: 6250 + 50);
        open();
        connectWait();
        async.elapse(const Duration(seconds: 15));
        leave();
        failedRuns(() {
          async.elapse(const Duration(minutes: 3));
          now = now.add(const Duration(minutes: 3));
          expect(status(), isNot(SessionStatus.connected));
        });
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        expect(retryAfterOpen(), lessThanOrEqualTo(firstRetry));

        // The same holds for runs on a socket a reply keeps open.
        leave();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        final releaseReplies = session.holdForBackgroundWork(
          const Duration(minutes: 1),
        );
        unawaited(
          session.connectForBackgroundWork(timeout: const Duration(seconds: 5)),
        );
        connectWait();
        var changes = 0;
        failedRuns(() {
          async.elapse(const Duration(seconds: 7));
          expect(status(), SessionStatus.connected);
          // A change comes in over the kept socket, so the list is no longer
          // current and each run reads it again.
          relay.deliver(
            relay.sign(
              kind: EventKind.memberAddedNotification,
              createdAt: 1800000000 + ++changes,
              tags: [
                ['p', relay.pubkey],
                ['h', _eighth],
              ],
            ),
          );
          async.elapse(const Duration(milliseconds: 100));
        });
        releaseReplies();
        async.elapse(const Duration(minutes: 3));
        now = now.add(const Duration(minutes: 3));
        expect(status(), isNot(SessionStatus.connected));
        expect(retryAfterOpen(), lessThanOrEqualTo(firstRetry));

        // A reply 20 minutes after the leave connects, and a refresh starts on
        // its socket within the grace that follows. Opening Buzz then keeps
        // that socket, as any open within the grace does, and reads the list
        // once: the refresh's read, which the open retires, sets off no retry
        // that would retire the open's slow read in turn.
        leave();
        async.elapse(const Duration(minutes: 20));
        now = now.add(const Duration(minutes: 20));
        final releaseLateReply = session.holdForBackgroundWork(
          const Duration(seconds: 30),
        );
        unawaited(
          session.connectForBackgroundWork(timeout: const Duration(seconds: 5)),
        );
        connectWait();
        expect(status(), SessionStatus.connected);
        releaseLateReply();
        addChannel(_eighth, 'eighth');
        var graceRunReadHeld = false;
        final graceRunRead = relay.holdQuery(
          match: (f) {
            if (graceRunReadHeld || !isMembershipRead(f)) return false;
            return graceRunReadHeld = true;
          },
        );
        runRefresh();
        expect(graceRunReadHeld, isTrue);
        final socketsBeforeGraceOpen = relay.sockets.length;
        final readsBeforeGraceOpen = membershipReads();
        var graceOpenBatchHeld = false;
        final graceOpenBatch = relay.holdQuery(
          match: (f) {
            final latest =
                f.containsKey('#h') &&
                f['limit'] == 20 &&
                f['since'] == null &&
                f['until'] == null;
            if (graceOpenBatchHeld || !latest) return false;
            return graceOpenBatchHeld = true;
          },
        );
        open();
        settle();
        expect(outcome, BackgroundRefreshOutcome.opened);
        expect(relay.sockets, hasLength(socketsBeforeGraceOpen));
        expect(graceOpenBatchHeld, isTrue);
        expect(membershipReads(), readsBeforeGraceOpen + 1);
        graceRunRead.complete();
        settle();
        async.elapse(const Duration(seconds: 7));
        graceOpenBatch.complete();
        connectWait();
        expect(
          membershipReads(),
          readsBeforeGraceOpen + 1,
          reason: 'A retry the refresh set off retired the open\'s read',
        );
        expect(names(), contains('eighth'));

        // Buzz is left while its socket reconnects. A reconnect that lands
        // within the grace period publishes away, even when the device clock
        // jumps forward in between: the grace period is measured on the
        // session's monotonic clock.
        for (final (reconnectAfter, clockStep) in const [
          (Duration(seconds: 1), Duration.zero),
          (Duration(seconds: 3), Duration.zero),
          (Duration(milliseconds: 900), Duration(seconds: 6)),
        ]) {
          open();
          connectWait();
          expect(status(), SessionStatus.connected);
          final reconnectingAuth = relay.holdAuth();
          relay.drop();
          settle();
          expect(status(), isNot(SessionStatus.connected));
          final presenceBeforeLeave = presence().length;
          leave();
          async.elapse(reconnectAfter);
          now = now.add(reconnectAfter + clockStep);
          reconnectingAuth.complete();
          settle();
          expect(status(), SessionStatus.connected);
          expect(presence().skip(presenceBeforeLeave), ['away']);
          async.elapse(const Duration(seconds: 6));
        }

        // Left while the socket stays down, no presence goes out then, and a
        // refresh 20 minutes later publishes none either, even after the
        // device clock was set back an hour.
        open();
        connectWait();
        expect(status(), SessionStatus.connected);
        final offlineLeaveAuth = relay.holdAuth();
        relay.drop();
        settle();
        expect(status(), isNot(SessionStatus.connected));
        final presenceBeforeOfflineLeave = presence().length;
        leave();
        settle();
        now = now.subtract(const Duration(hours: 1));
        async.elapse(const Duration(minutes: 20));
        now = now.add(const Duration(minutes: 20));
        offlineLeaveAuth.complete();
        runRefresh();
        connectWait();
        expect(outcome, BackgroundRefreshOutcome.completed);
        expect(presence(), hasLength(presenceBeforeOfflineLeave));

        // An age-restricted device never connects, so there is nothing to
        // refresh, and the run ends at once rather than at its deadline.
        (container.read(ageSignalProvider.notifier) as _AgeSignal).restrict();
        leave();
        settle();
        runRefresh();
        expect(outcome, BackgroundRefreshOutcome.signedOut);
      });
    },
  );

  test('a background refresh with no list loaded skips at once, and the '
      'first open loads the list', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    fakeAsync((async) {
      final relay = FakeRelay();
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
      void lifecycle(AppLifecycleState state) =>
          binding.handleAppLifecycleStateChanged(state);
      // Signed in, then sent to the background before any list loaded.
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          ageSignalProvider.overrideWith(_AgeSignal.new),
          activeCommunityProvider.overrideWith((ref) async => null),
        ],
      );
      addTearDown(container.dispose);
      final background = container.read(backgroundRefreshRunProvider);
      BackgroundRefreshOutcome? outcome;
      unawaited(background.run().then((value) => outcome = value));
      async.elapse(const Duration(milliseconds: 50));
      expect(outcome, BackgroundRefreshOutcome.signedOut);
      // The skip has no side effects: no socket and no list read.
      async.elapse(const Duration(seconds: 2));
      expect(relay.sockets, isEmpty);
      expect(relay.queries, isEmpty);

      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      final channels = container.listen(channelsProvider, (_, _) {});
      async.elapse(const Duration(milliseconds: 300));
      expect(channels.read().value?.map((c) => c.name), ['general']);
    });
  });

  test('a background refresh cut off while it revalidates a restored list '
      'stops that read with the run', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relay = FakeRelay();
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
    // Buzz loaded the list in an earlier process.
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
    fakeAsync((async) {
      void lifecycle(AppLifecycleState state) =>
          binding.handleAppLifecycleStateChanged(state);
      bool isMembershipRead(Map<String, dynamic> f) =>
          f.containsKey('#p') &&
          f['kinds'].contains(39002) &&
          f['until'] == null;
      Iterable<Map<String, dynamic>> queried() =>
          relay.queries.expand((filters) => filters);
      int membershipReads() => queried().where(isMembershipRead).length;
      int membershipPages() => queried()
          .where(
            (f) =>
                f.containsKey('#p') &&
                f['kinds'].contains(39002) &&
                f['until'] != null,
          )
          .length;
      int metadataReqs() => relay.reqs
          .where(
            (m) => m
                .skip(2)
                .any(
                  (f) =>
                      ((f as Map<String, dynamic>)['kinds'] as List?)?.contains(
                        39000,
                      ) ==
                      true,
                ),
          )
          .length;
      // The first revalidation of the restored list fails, so it still needs
      // one.
      relay.failQuery(isMembershipRead);
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          ageSignalProvider.overrideWith(_AgeSignal.new),
          activeCommunityProvider.overrideWith((ref) async => null),
        ],
      );
      addTearDown(container.dispose);
      container.listen(channelsProvider, (_, _) {});
      final background = container.read(backgroundRefreshRunProvider);
      async.elapse(const Duration(milliseconds: 50));
      expect(membershipReads(), 1);
      expect(container.read(channelsProvider.notifier).hasList, isTrue);

      // Left before the retry. The refresh's own connect revalidates the list
      // with a full read, and its deadline comes with that read still out.
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      async.elapse(const Duration(minutes: 3));
      var revalidationHeld = false;
      final revalidation = relay.holdQuery(
        match: (f) {
          if (revalidationHeld || !isMembershipRead(f)) return false;
          return revalidationHeld = true;
        },
      );
      BackgroundRefreshOutcome? outcome;
      unawaited(
        background
            .run(elapsed: const Duration(seconds: 24))
            .then((value) => outcome = value),
      );
      async.elapse(const Duration(milliseconds: 250));
      expect(revalidationHeld, isTrue);
      async.elapse(const Duration(seconds: 1));
      expect(outcome, BackgroundRefreshOutcome.deadline);
      expect(
        container.read(relaySessionProvider).status,
        isNot(SessionStatus.connected),
      );

      // The cut-off read stops with the run: its answer, in while Buzz is
      // still in the background, asks for no further page and leaves no
      // metadata request for the next connection.
      final pagesBefore = membershipPages();
      revalidation.complete();
      async.elapse(const Duration(milliseconds: 50));
      expect(membershipPages(), pagesBefore);
      final socketsBefore = relay.sockets.length;
      final readsBefore = membershipReads();
      final metadataBefore = metadataReqs();
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      async.elapse(const Duration(milliseconds: 250));
      expect(relay.sockets, hasLength(socketsBefore + 1));
      expect(membershipReads(), readsBefore + 1);
      expect(metadataReqs(), metadataBefore + 1);
    });
  });
}

class _AgeSignal extends AgeSignalNotifier {
  @override
  AgeSignalState build() => AgeSignalState.allowed;

  void restrict() => state = AgeSignalState.restricted;

  @override
  Future<void> request() async {}
}
