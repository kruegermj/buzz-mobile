import 'dart:async';
import 'dart:convert';

import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/community/community_storage.dart';
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/quick_send_host.dart';
import 'package:buzz/shared/me/default_agent.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

class _Channels extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() async => [];

  void cacheDm(String owner, String peer) {
    state = AsyncData([
      Channel(
        id: _Relay.dmId,
        name: 'DM',
        channelType: 'dm',
        visibility: 'private',
        description: '',
        createdBy: owner,
        createdAt: DateTime.utc(2026),
        memberCount: 2,
        participantPubkeys: [owner, peer],
        isMember: true,
      ),
    ]);
  }
}

class _Lifecycle extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;

  void background() => state = AppLifecycleState.paused;
}

class _Storage extends CommunityStorage {
  _Storage(this.communities);
  final List<Community> communities;
  late String active = communities.first.id;
  Completer<void>? reading;

  @override
  Future<List<Community>> loadAll() async => communities;

  @override
  Future<String?> loadActiveId() async {
    await reading?.future;
    return active;
  }

  @override
  Future<void> saveActiveId(String id) async {
    active = id;
    reading = Completer<void>();
  }
}

/// A relay that is not connected until the test says so, accepts every
/// publish and serves back the DM its open command finds or creates.
class _Relay extends RelaySessionNotifier {
  _Relay(this.owner);
  final nostr.Keys owner;

  /// The relay's own key, which signs the group state it serves.
  final relayKeys = nostr.Keys.generate();
  final published = <NostrEvent>[];

  /// Rejects the next message the way an over-quota relay does.
  VoidCallback? rateLimitNextMessage;
  VoidCallback? onResume;

  /// Loses the next message's answer, so it may or may not have landed.
  VoidCallback? timeOutNextMessage;

  /// Drops the socket just before the next message goes out.
  var dropBeforeNextMessage = false;
  final _stored = <NostrEvent>[];
  static const dmId = 'bestie-dm';

  @override
  SessionState build() =>
      const SessionState(status: SessionStatus.disconnected);

  void connect() => state = const SessionState(status: SessionStatus.connected);

  /// Background pauses started; the real session closes the socket after one.
  @override
  var pauses = 0;

  @override
  void onAppPaused() => pauses++;

  @override
  void onAppResumed() {
    connect();
    onResume?.call();
  }

  NostrEvent _sign(int kind, List<List<String>> tags) => NostrEvent.fromJson(
    nostr.Event.from(
      kind: kind,
      content: '',
      secretKey: (kind == 39000 || kind == 39002 ? relayKeys : owner).secret,
      tags: tags,
    ).toMap(),
  );

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async => const [];

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final ds = filter.tags['#d'];
    return _stored.reversed
        .where(
          (e) =>
              filter.kinds.contains(e.kind) &&
              (ds == null || ds.contains(e.getTagValue('d'))),
        )
        .take(filter.limit)
        .toList();
  }

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async => () {};

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async {
    if (event.kind == 9 && rateLimitNextMessage != null) {
      rateLimitNextMessage!();
      rateLimitNextMessage = null;
      throw Exception('rate-limited: quota exceeded; retry in 0s');
    }
    if (event.kind == 9 && dropBeforeNextMessage) {
      dropBeforeNextMessage = false;
      throw StateError('Relay session is not connected');
    }
    if (event.kind == 9 && timeOutNextMessage != null) {
      timeOutNextMessage!();
      timeOutNextMessage = null;
      throw TimeoutException('no OK');
    }
    published.add(event);
    if (event.kind != 41010) return event;
    // Opening is find-or-create: the relay answers with the one DM.
    if (!_stored.any((e) => e.getTagValue('d') == dmId)) {
      final peer = event.getTagValue('p')!;
      _stored.add(
        _sign(39000, [
          ['d', dmId],
          ['name', 'DM'],
          ['t', 'dm'],
          ['private'],
          ['hidden'],
          ['p', owner.public],
          ['p', peer],
        ]),
      );
      // The relay's create_dm makes every participant a member, an agent
      // included, so the role never names the Bestie as one.
      _stored.add(
        _sign(39002, [
          ['d', dmId],
          ['p', owner.public, '', 'member'],
          ['p', peer, '', 'member'],
        ]),
      );
    }
    return NostrEvent(
      id: event.id,
      pubkey: event.pubkey,
      createdAt: event.createdAt,
      kind: event.kind,
      tags: event.tags,
      content: 'response:${jsonEncode({'channel_id': dmId, 'created': true})}',
      sig: event.sig,
    );
  }
}

void main() {
  testWidgets('Siri quick send posts in the Bestie DM', (tester) async {
    const channel = MethodChannel('buzz/quick_send');
    final platformCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      platformCalls.add(call.method);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final owner = nostr.Keys.generate(), bestie = nostr.Keys.generate();
    final relay = _Relay(owner);
    String? chosenBestie;
    final storage = _Storage([
      for (final name in ['relay', 'other'])
        Community.create(
          name: name,
          relayUrl: 'https://$name.test',
          nsec: owner.nsec,
          pubkey: owner.public,
        ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          savedPrefsProvider.overrideWithValue(prefs),
          communityStorageProvider.overrideWithValue(storage),
          relaySessionProvider.overrideWith(() => relay),
          relaySignerProvider.overrideWith(
            (ref) async => relay.relayKeys.public,
          ),
          defaultAgentProvider.overrideWith(
            (ref) => Stream.value(chosenBestie),
          ),
          channelsProvider.overrideWith(_Channels.new),
          appLifecycleProvider.overrideWith(_Lifecycle.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const QuickSendHost(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(platformCalls, ['ready'], reason: 'Siri can send once Home is up');

    // Siri calls the host the way QuickSend.swift does and gets its reply.
    Future<(Object?, PlatformException?)> siri(
      String method, [
      Object? arguments,
    ]) async {
      Object? result;
      PlatformException? failure;
      var replied = false;
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        (reply) {
          try {
            result = channel.codec.decodeEnvelope(reply!);
          } on PlatformException catch (e) {
            failure = e;
          }
          replied = true;
        },
      );
      for (var i = 0; i < 100 && !replied; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(replied, isTrue, reason: '$method never answered');
      return (result, failure);
    }

    final container = ProviderScope.containerOf(
      tester.element(find.byType(QuickSendHost)),
    );
    await container.read(activeCommunityProvider.future);
    container.read(relaySessionProvider);
    relay.connect();
    await tester.pump();

    final (_, noBestie) = await siri('bestie');
    expect(noBestie?.code, 'failed');
    expect(noBestie?.message, 'Choose a Bestie in Buzz first.');

    chosenBestie = bestie.public;
    container.invalidate(defaultAgentProvider);
    await tester.pump();
    final (named, _) = await siri('bestie');
    final scope = (named! as Map)['scope'];
    expect(named, {'pubkey': bestie.public, 'scope': scope});

    // A Bestie looked up before a community switch can't send here.
    final (_, switched) = await siri('send', {
      'text': 'Remind me to call Sam',
      'bestie': bestie.public,
      'scope': 'https://other.test $scope',
    });
    expect(switched?.message, contains('switched communities'));

    final (_, blank) = await siri('send', {
      'text': '  \n ',
      'bestie': bestie.public,
      'scope': scope,
    });
    expect(blank?.code, 'failed');
    expect(blank?.message, 'Say a message.');
    expect(relay.published, isEmpty);

    // Buzz sat in the background long enough for its socket to close.
    (container.read(appLifecycleProvider.notifier) as _Lifecycle).background();
    relay.state = const SessionState(status: SessionStatus.disconnected);
    final pausesBefore = relay.pauses;
    // Its catch-up used the write quota, so the first try is turned away.
    relay.rateLimitNextMessage = () {};
    await tester.pumpAndSettle();
    final (_, failure) = await siri('send', {
      'text': '  Remind me to call Sam  ',
      'bestie': bestie.public,
      'scope': scope,
    });
    expect(failure, isNull);
    expect(
      relay.pauses,
      pausesBefore + 1,
      reason: 'The send hands the session back to its background pause',
    );

    final open = relay.published.singleWhere((e) => e.kind == 41010);
    expect(open.pubkey, owner.public);
    expect(open.tags, [
      ['p', bestie.public],
    ]);
    final first = relay.published.singleWhere((e) => e.kind == 9);
    expect(first.content, 'Remind me to call Sam');
    expect(first.pubkey, owner.public);
    expect(first.getTagValue('h'), _Relay.dmId);
    expect(first.tags, contains(equals(['p', bestie.public])));

    // A sent message leaves the DM's draft as it was.
    final drafts = container.read(composeDraftsProvider.notifier);
    drafts.save(
      key: _Relay.dmId,
      channelId: _Relay.dmId,
      text: 'Half a @Sam',
      mentions: [ComposeDraftMention(start: 7, end: 11, pubkey: 'a' * 64)],
    );

    // An ordinary metadata refresh should still send to the same DM.
    storage.reading = Completer<void>();
    container.invalidate(activeCommunityProvider);
    Timer(const Duration(milliseconds: 150), () => storage.reading!.complete());
    final (_, again) = await siri('send', {
      'text': 'And buy milk',
      'bestie': bestie.public,
      'scope': scope,
    });
    expect(again, isNull);
    storage.reading = null;
    final messages = relay.published.where((e) => e.kind == 9).toList();
    expect(messages.map((e) => e.content), [
      'Remind me to call Sam',
      'And buy milk',
    ]);
    expect(messages.map((e) => e.getTagValue('h')).toSet(), {_Relay.dmId});
    expect(drafts.textFor(_Relay.dmId), 'Half a @Sam');

    // When Buzz can't tell whether a send landed, the text stays in the DM's
    // draft, after the person's own, and Siri says to check before resending.
    void stallReload() {
      storage.reading = Completer<void>();
      container.invalidate(activeCommunityProvider);
      expectSync(container.read(activeCommunityProvider).isLoading, isTrue);
    }

    relay.timeOutNextMessage = stallReload;
    final (_, unsure) = await siri('send', {
      'text': 'Call back',
      'bestie': bestie.public,
      'scope': scope,
    });
    expect(
      unsure?.message,
      "Buzz isn't sure that sent. Check your Bestie DM before trying again.",
    );
    storage.reading!.complete();
    storage.reading = null;
    await tester.pumpAndSettle();
    final kept = drafts.draftFor(_Relay.dmId)!;
    expect(kept.text, 'Half a @Sam\n\nCall back');
    expect(kept.mentions, [
      ComposeDraftMention(start: 7, end: 11, pubkey: 'a' * 64),
    ]);

    // A socket that drops just before the message goes out keeps it too.
    relay.dropBeforeNextMessage = true;
    final (_, dropped) = await siri('send', {
      'text': 'Then Sam',
      'bestie': bestie.public,
      'scope': scope,
    });
    expect(dropped?.message, contains('Check your Bestie DM'));
    expect(drafts.textFor(_Relay.dmId), 'Half a @Sam\n\nCall back\n\nThen Sam');

    // An admitted send can lose confirmation during reconnect or after
    // a quota rejection. Neither can publish while the reload stalls.
    (container.read(channelsProvider.notifier) as _Channels).cacheDm(
      owner.public,
      bestie.public,
    );
    for (final retry in [false, true]) {
      if (retry) {
        relay.rateLimitNextMessage = stallReload;
      } else {
        relay.onResume = stallReload;
      }
      final text = retry ? 'After quota' : 'After reconnect';
      final previous = drafts.textFor(_Relay.dmId);
      final sent = relay.published.length;
      final (_, held) = await siri('send', {
        'text': text,
        'bestie': bestie.public,
        'scope': scope,
      });
      expect(relay.published, hasLength(sent));
      expect(drafts.textFor(_Relay.dmId), '$previous\n\n$text');
      expect(held?.message, contains('draft'));
      relay.onResume = null;
      storage.reading!.complete();
      storage.reading = null;
      await tester.pumpAndSettle();
    }

    // B was saved but reading it back stalls, then fails.
    // The old Bestie, DM and relay scope are still available to Siri.
    final next = storage.communities.last.id;
    await container.read(communityListProvider.notifier).switchCommunity(next);
    await tester.pump();
    expect(storage.active, next);
    final before = relay.published.length;
    for (final failed in [false, true]) {
      if (failed) {
        storage.reading!.completeError(StateError('Read failed'));
        await tester.pumpAndSettle();
      }
      final selection = container.read(activeCommunityProvider);
      expect(selection.isLoading, !failed);
      expect(selection.hasError, failed);
      expect(selection.value?.id, storage.communities.first.id);
      final (_, lookup) = await siri('bestie');
      final (_, refused) = await siri('send', {
        'text': 'For the new community',
        'bestie': bestie.public,
        'scope': scope,
      });
      expect(relay.published, hasLength(before));
      expect(refused?.message, contains('switched communities'));
      expect(lookup?.message, contains('switched communities'));
    }

    // Leaving Home, for example on sign-out, takes the handler with it.
    await tester.pumpWidget(const SizedBox());
    expect(platformCalls, ['ready', 'unready']);
    // Let the sent messages' local animations finish.
    await tester.pump(const Duration(seconds: 10));
  });
}
