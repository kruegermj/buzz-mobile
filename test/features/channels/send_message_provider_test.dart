import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:buzz/features/channels/queued_event_journal.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:uuid/uuid.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/send_message_provider.dart';
import 'package:buzz/features/channels/composer_send_origin.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/relay/relay.dart';

void main() {
  test(
    'retry publishes the journaled signature after a lost acknowledgement',
    () async {
      final nsec = nostr.Keys.generate().nsec;
      NostrEvent? saved;
      Future<void> attempt(_PendingPublishRelaySession session) {
        final sender = SendMessage(
          signedEventRelay: SignedEventRelay(session: session, nsec: nsec),
          fetchMembers: (_) async => const [],
          readUserCache: () => const {},
          addLocalMessage: (_, _) {},
          completeLocalMessage: (_, _) {},
          removeLocalMessage: (_, _) {},
        );
        return QueuedEventJournal(saved, (event) async {
          expect(saved, isNull);
          saved = event;
        }).run(() => sender(channelId: _channelId, content: 'retry me'));
      }

      final first = _PendingPublishRelaySession();
      final failed = attempt(first);
      await first.published;
      expect(saved?.toJson(), first.event.toJson());
      first.reject();
      await expectLater(failed, throwsException);
      final second = _PendingPublishRelaySession();
      final retried = attempt(second);
      await second.published;
      expect(second.event.toJson(), first.event.toJson());
      second.accept();
      await retried;
      final expired = _PendingPublishRelaySession();
      final uncertain = attempt(expired);
      await expired.published;
      expired.reject('invalid: event timestamp too far from server time');
      await expectLater(uncertain, throwsA(isA<QueuedDeliveryUnconfirmed>()));
      expect(expired.event.id, saved!.id);
    },
  );

  test(
    'adds the signed message locally before relay acknowledgement',
    () async {
      final session = _PendingPublishRelaySession();
      final localMessages = <NostrEvent>[];
      final removedIds = <String>[];
      final completedIds = <String>[];
      final animatedIds = <String>[];
      final send = SendMessage(
        signedEventRelay: SignedEventRelay(
          session: session,
          nsec: nostr.Keys.generate().nsec,
        ),
        fetchMembers: (_) async => const [],
        readUserCache: () => const {},
        addLocalMessage: (_, event) => localMessages.add(event),
        markLocalMessageForAnimation: (_, eventId) => animatedIds.add(eventId),
        completeLocalMessage: (_, eventId) => completedIds.add(eventId),
        removeLocalMessage: (_, eventId) => removedIds.add(eventId),
      );

      final result = send(channelId: _channelId, content: 'hello');
      await session.published;

      expect(localMessages, hasLength(1));
      expect(localMessages.single.id, session.event.id);
      expect(localMessages.single.content, 'hello');
      expect(localMessages.single.channelId, _channelId);
      expect(animatedIds, [localMessages.single.id]);
      expect(removedIds, isEmpty);

      session.accept();
      await result;
      expect(completedIds, [localMessages.single.id]);
      expect(removedIds, isEmpty);
    },
  );

  test('rolls back the signed local message when publish fails', () async {
    final session = _PendingPublishRelaySession();
    final localMessages = <NostrEvent>[];
    final completedIds = <String>[];
    final removedIds = <String>[];
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(
        session: session,
        nsec: nostr.Keys.generate().nsec,
      ),
      fetchMembers: (_) async => const [],
      readUserCache: () => const {},
      addLocalMessage: (_, event) => localMessages.add(event),
      completeLocalMessage: (_, eventId) => completedIds.add(eventId),
      removeLocalMessage: (_, eventId) => removedIds.add(eventId),
    );

    final result = send(channelId: _channelId, content: 'hello');
    await session.published;
    session.reject();

    await expectLater(result, throwsException);
    expect(completedIds, isEmpty);
    expect(removedIds, [localMessages.single.id]);
  });

  for (final outcome in [
    'disconnected',
    'lost ack',
    'timeout',
    'disk failure',
  ]) {
    test(
      'connection fallback retains the correct text and event: $outcome',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'send-fallback',
        );
        addTearDown(() => directory.delete(recursive: true));
        final outbox = TextOutboxStore(directory: () async => directory);
        addTearDown(outbox.close);
        final session = _PendingPublishRelaySession();
        final keys = nostr.Keys.generate();
        final scope = (communityId: 'community', pubkey: keys.public);
        final local = <NostrEvent>[];
        final removed = <String>[];
        final send = SendMessage(
          signedEventRelay: SignedEventRelay(session: session, nsec: keys.nsec),
          fetchMembers: (_) async => const [],
          readUserCache: () => const {},
          addLocalMessage: (_, event) => local.add(event),
          completeLocalMessage: (_, _) =>
              fail('Publish has no acknowledgement'),
          removeLocalMessage: (_, id) => removed.add(id),
        );
        final result = ComposerSendOrigin.uponLocalInsertion(
          () {},
          () => send(channelId: _channelId, content: 'send this'),
          connectionFallback: (event) async {
            expect(removed, isEmpty);
            if (outcome == 'disk failure') {
              throw StateError('Outbox unavailable');
            }
            await outbox.enqueue(scope, 'local-row', (
              channelId: _channelId,
              parentId: null,
              rootId: null,
              text: 'send this',
              content: 'send this',
              recipients: const [],
              tags: const [],
              implicitSoloAgent: null,
              dmPartners: null,
              mentions: null,
              personal: false,
            ), possiblySent: event);
          },
        );
        await session.published;
        expect(local.single.toJson(), session.event.toJson());
        session.reject(switch (outcome) {
          'disconnected' => RelayNotConnectedError(),
          'timeout' => RelayAckTimeoutError('no ack'),
          _ => RelayAckLostError(),
        });
        if (outcome == 'disk failure') {
          await expectLater(result, throwsStateError);
          expect(removed, [session.event.id]);
          expect(await outbox.list(scope), isEmpty);
        } else {
          await result;
          final row = (await outbox.list(scope)).single;
          expect(row.draft.text, 'send this');
          expect(
            row.signedEvent?.toJson(),
            outcome == 'disconnected' ? isNull : session.event.toJson(),
          );
          // The saved send shows as its Pending row, not as a bubble.
          expect(removed, [session.event.id]);
        }
      },
    );
  }

  test('a journaled send after a lost acknowledgement stays in its own '
      'journal', () async {
    final session = _PendingPublishRelaySession();
    final keys = nostr.Keys.generate();
    NostrEvent? journaled;
    final fallbacks = <NostrEvent?>[];
    final removed = <String>[];
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(session: session, nsec: keys.nsec),
      fetchMembers: (_) async => const [],
      readUserCache: () => const {},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, id) => removed.add(id),
    );
    final result = ComposerSendOrigin.uponLocalInsertion(
      () {},
      () => QueuedEventJournal(
        null,
        (event) async => journaled = event,
      ).run(() => send(channelId: _channelId, content: 'solo follow-up')),
      connectionFallback: (event) async => fallbacks.add(event),
    );
    await session.published;
    session.reject(RelayAckLostError());

    await expectLater(result, throwsA(isA<RelayAckLostError>()));
    expect(fallbacks, isEmpty);
    expect(journaled?.toJson(), session.event.toJson());
    expect(removed, [session.event.id]);
  });

  test('signed event carries a client-id and its millisecond offset', () async {
    final session = _PendingPublishRelaySession();
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(
        session: session,
        nsec: nostr.Keys.generate().nsec,
      ),
      fetchMembers: (_) async => const [],
      readUserCache: () => const {},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );

    final result = withClock(
      Clock.fixed(DateTime.fromMillisecondsSinceEpoch(1700000000123)),
      () => send(channelId: _channelId, content: 'hello'),
    );
    await session.published;

    final tags = session.event.tags;
    final clientIds = tags.where((tag) => tag.first == 'client-id').toList();
    expect(clientIds, hasLength(1));
    expect(clientIds.single, hasLength(2));
    expect(Uuid.isValidUUID(fromString: clientIds.single[1]), isTrue);
    expect(tags.where((tag) => tag.first == 'ms'), [
      ['ms', '123'],
    ]);
    expect(session.event.createdAt, 1700000000);

    session.accept();
    await result;
  });

  test('a cold notification reply in a 1:1 DM reads no agent directory, '
      'which main never reads there', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final human = 'b' * 64;
    var directoryBuilds = 0;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(() => _Config(signingKey)),
        relaySessionProvider.overrideWith(() => session),
        channelMembersProvider.overrideWith(
          (ref, _) async => [_member(sender), _member(human)],
        ),
        userCacheProvider.overrideWith(
          () => _Cache({human: UserProfile(pubkey: human)}),
        ),
        // Building it starts a kind 10100 read and a kind 0 batch.
        knownAgentPubkeysProvider.overrideWith((ref) {
          directoryBuilds++;
          return const {};
        }),
      ],
    );
    addTearDown(container.dispose);

    final result = container.read(sendMessageProvider)(
      channelId: _channelId,
      content: 'replying from the notification',
      channel: _dmChannel([sender, human]),
      mentionPubkeys: const [],
    );
    await session.published;

    expect(session.event.tags.where((tag) => tag.first == 'p'), isEmpty);
    expect(directoryBuilds, 0);

    session.accept();
    await result;
  });

  test('a cold notification reply decodes no profile snapshot and repeats '
      'no member read when that read fails', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final human = 'b' * 64;
    final other = 'c' * 64;
    var memberReads = 0;
    var cacheBuilds = 0;
    var directoryBuilds = 0;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(() => _Config(signingKey)),
        relaySessionProvider.overrideWith(() => session),
        // Each build is one kind 39002 request.
        channelMembersProvider.overrideWith((ref, _) async {
          memberReads++;
          throw StateError('membership unavailable');
        }),
        // Building it decodes the saved profile snapshot.
        userCacheProvider.overrideWith(() {
          cacheBuilds++;
          return _Cache(const {});
        }),
        knownAgentPubkeysProvider.overrideWith((ref) {
          directoryBuilds++;
          return const {};
        }),
      ],
    );
    addTearDown(container.dispose);

    final result = container.read(sendMessageProvider)(
      channelId: _channelId,
      content: 'replying from the notification',
      channel: _dmChannel([sender, human, other]),
      mentionPubkeys: const [],
    );
    await session.published;

    expect(session.event.tags.where((tag) => tag.first == 'p'), isEmpty);
    expect(memberReads, 1);
    expect(cacheBuilds, 0);
    expect(directoryBuilds, 0);

    session.accept();
    await result;
  });

  test('final signed event addresses the current DM agent member', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final staleAgent = 'a' * 64;
    final activeAgent = 'c' * 64;
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
      fetchMembers: (_) async => [_member(sender), _member(activeAgent)],
      readUserCache: () => {staleAgent: UserProfile(pubkey: staleAgent)},
      readKnownAgentPubkeys: () => {activeAgent},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );

    final result = send(
      channelId: _channelId,
      content: 'hello without a visible mention',
      // Metadata still names the replaced agent. Delivery must follow the
      // authoritative current membership snapshot instead.
      channel: _dmChannel([sender, staleAgent]),
      mentionPubkeys: const [],
    );
    await session.published;

    expect(session.event.content, 'hello without a visible mention');
    // The agent wakes only on a p tag.
    expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
      ['p', activeAgent],
    ]);

    session.accept();
    await result;
  });

  test('a known human DM partner is tagged only by a typed mention, even '
      'in a muted DM', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final human = 'b' * 64;
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
      fetchMembers: (_) async => [_member(sender), _member(human)],
      // A cached profile without an owner: a person, so a muted DM with
      // them stays quiet.
      readUserCache: () => {human: UserProfile(pubkey: human)},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );

    final result = send(
      channelId: _channelId,
      content: 'hello human',
      channel: _dmChannel([sender, human]),
      mentionPubkeys: const [],
    );
    await session.published;

    expect(session.event.tags.where((tag) => tag.first == 'p'), isEmpty);

    session.accept();
    await result;

    final mentioned = _PendingPublishRelaySession();
    final typed = SendMessage(
      signedEventRelay: SignedEventRelay(session: mentioned, nsec: signingKey),
      fetchMembers: (_) async => [_member(sender), _member(human)],
      // A cached profile without an owner: a person, so a muted DM with
      // them stays quiet.
      readUserCache: () => {human: UserProfile(pubkey: human)},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );
    final second = typed(
      channelId: _channelId,
      content: 'hello again',
      channel: _dmChannel([sender, human]),
      mentionPubkeys: [human],
    );
    await mentioned.published;

    expect(mentioned.event.tags.where((tag) => tag.first == 'p').toList(), [
      ['p', human],
    ]);

    mentioned.accept();
    await second;
  });

  for (final source in ['directory', 'profile owner', 'declared is_agent']) {
    test('a 1:1 DM agent known from its $source is tagged', () async {
      final session = _PendingPublishRelaySession();
      final signingKey = nostr.Keys.generate().nsec;
      final sender = nostr.Keys(
        nostr.Nip19.decode(payload: signingKey).data,
      ).public;
      final agent = 'a' * 64;
      final send = SendMessage(
        signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
        fetchMembers: (_) async => [_member(sender), _member(agent)],
        readUserCache: () => {
          agent: switch (source) {
            'profile owner' => UserProfile(pubkey: agent, ownerPubkey: sender),
            'declared is_agent' => UserProfile(
              pubkey: agent,
              declaresAgent: true,
            ),
            _ => UserProfile(pubkey: agent),
          },
        },
        readKnownAgentPubkeys: () => source == 'directory' ? {agent} : {},
        addLocalMessage: (_, _) {},
        completeLocalMessage: (_, _) {},
        removeLocalMessage: (_, _) {},
      );

      final result = send(
        channelId: _channelId,
        content: 'hello agent',
        channel: _dmChannel([sender, agent]),
        mentionPubkeys: const [],
      );
      await session.published;

      expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
        ['p', agent],
      ]);

      session.accept();
      await result;
    });
  }

  test('a group DM of agents, humans and an unknown partner gets no implicit '
      'tags and reads no directory', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final unknown = 'a' * 64;
    final human = 'b' * 64;
    final agent = 'c' * 64;
    final declared = 'd' * 64;
    var directoryReads = 0;
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
      fetchMembers: (_) async => [
        _member(sender),
        _member(unknown),
        _member(human),
        _member(agent),
        _member(declared),
      ],
      readUserCache: () => {
        human: UserProfile(pubkey: human),
        declared: UserProfile(pubkey: declared, declaresAgent: true),
      },
      readKnownAgentPubkeys: () {
        directoryReads++;
        return {agent};
      },
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );

    final result = send(
      channelId: _channelId,
      content: 'hello everyone',
      channel: _dmChannel([sender, unknown, human, agent, declared]),
      mentionPubkeys: const [],
    );
    await session.published;

    // Like desktop, a group DM tags only typed mentions.
    expect(session.event.tags.where((tag) => tag.first == 'p'), isEmpty);
    expect(directoryReads, 0);

    session.accept();
    await result;
  });

  test(
    'falls back to metadata DM recipients when membership is empty',
    () async {
      final session = _PendingPublishRelaySession();
      final signingKey = nostr.Keys.generate().nsec;
      final sender = nostr.Keys(
        nostr.Nip19.decode(payload: signingKey).data,
      ).public;
      final recipient = 'b' * 64;
      final send = SendMessage(
        signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
        fetchMembers: (_) async => const [],
        readUserCache: () => const {},
        addLocalMessage: (_, _) {},
        completeLocalMessage: (_, _) {},
        removeLocalMessage: (_, _) {},
      );

      final result = send(
        channelId: _channelId,
        content: 'hello from an unavailable roster',
        channel: _dmChannel([sender, recipient]),
        mentionPubkeys: const [],
      );
      await session.published;

      // Found from metadata, and unknown to the app, so tagged.
      expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
        ['p', recipient],
      ]);

      session.accept();
      await result;
    },
  );

  test('falls back to metadata DM recipients when membership fails', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final recipientOne = 'b' * 64;
    final recipientTwo = 'c' * 64;
    final send = SendMessage(
      signedEventRelay: SignedEventRelay(session: session, nsec: signingKey),
      fetchMembers: (_) async => throw StateError('membership unavailable'),
      readUserCache: () => const {},
      addLocalMessage: (_, _) {},
      completeLocalMessage: (_, _) {},
      removeLocalMessage: (_, _) {},
    );

    final result = send(
      channelId: _channelId,
      content: 'hello group',
      channel: _dmChannel([sender, recipientOne, recipientTwo]),
      mentionPubkeys: [recipientOne.toUpperCase()],
    );
    await session.published;

    // Found from metadata, a group, so only the typed mention is tagged.
    expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
      ['p', recipientOne],
    ]);

    session.accept();
    await result;
  });

  test('a live send to a member who joined a DM in place still sends when '
      'the roster read fails, from the metadata as the preflight admits it, '
      'not an older cached roster', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final human = 'b' * 64;
    final joined = 'c' * 64;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(() => _Config(signingKey)),
        relaySessionProvider.overrideWith(() => session),
        channelMembersProvider.overrideWith(
          (ref, _) async => throw StateError('membership unavailable'),
        ),
        // Cached before the member joined.
        latestChannelMembersProvider.overrideWith(
          (ref, _) => [_member(sender), _member(human)],
        ),
        userCacheProvider.overrideWith(
          () => _Cache({
            human: UserProfile(pubkey: human),
            joined: UserProfile(pubkey: joined),
          }),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = container.read(sendMessageProvider)(
      channelId: _channelId,
      content: 'welcome',
      // The metadata already names the member who joined.
      channel: _dmChannel([sender, human, joined]),
      mentionPubkeys: [joined],
    );
    await session.published;

    expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
      ['p', joined],
    ]);

    session.accept();
    await result;
  });

  test('a 1:1 agent the DM resolved directly, outside the latest-100 '
      'directory and with a plain profile, is tagged on a live send', () async {
    final session = _PendingPublishRelaySession();
    final signingKey = nostr.Keys.generate().nsec;
    final sender = nostr.Keys(
      nostr.Nip19.decode(payload: signingKey).data,
    ).public;
    final agent = 'd' * 64;
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(() => _Config(signingKey)),
        relaySessionProvider.overrideWith(() => session),
        channelMembersProvider.overrideWith(
          (ref, _) async => [_member(sender), _member(agent)],
        ),
        // No owner and no declaration: only the DM's direct lookup knows.
        userCacheProvider.overrideWith(
          () =>
              _Cache({agent: UserProfile(pubkey: agent, declaresAgent: false)}),
        ),
      ],
    );
    addTearDown(container.dispose);
    // The DM page found the agent's own kind 10100.
    container.read(resolvedAgentPubkeysProvider.notifier).add(agent);

    final result = container.read(sendMessageProvider)(
      channelId: _channelId,
      content: 'hello',
      channel: _dmChannel([sender, agent]),
    );
    await session.published;

    expect(session.event.tags.where((tag) => tag.first == 'p').toList(), [
      ['p', agent],
    ]);
    expect(container.exists(knownAgentPubkeysProvider), isFalse);

    session.accept();
    await result;
  });

  test('cancels delivery after the active community changes', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://first.example');
    final send = container.read(sendMessageProvider);

    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://second.example');

    await expectLater(
      send(channelId: _channelId, content: 'old community draft'),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('active community changed'),
        ),
      ),
    );
  });

  group('a relay refusal of the g tag', () {
    const refusal = 'invalid: g tag must name a mentionable group';
    const groupId = '22222222-2222-4222-8222-222222222222';

    _GroupRefusalRun start(List<String?> outcomes) {
      final run = _GroupRefusalRun(_ScriptedRelaySession(outcomes));
      run.send = SendMessage(
        signedEventRelay: SignedEventRelay(
          session: run.session,
          nsec: nostr.Keys.generate().nsec,
        ),
        fetchMembers: (_) async => const [],
        readUserCache: () => const {},
        addLocalMessage: (_, _) {},
        completeLocalMessage: (_, id) => run.completed.add(id),
        removeLocalMessage: (_, id) => run.removed.add(id),
        onGroupTagRefused: (error, ids) => run.forgotten.addAll(ids),
      );
      return run;
    }

    final imeta = ['imeta', 'url https://example.test/a.png', 'm image/png'];

    test('sends the message once more without its group tags', () async {
      final run = start([refusal, null]);
      await run.send(
        channelId: _channelId,
        content: '@eng look at this',
        mentionPubkeys: const [],
        mediaTags: [
          ['g', groupId],
          ['mention', 'a' * 64],
          imeta,
        ],
      );
      final [first, second] = run.session.published;
      expect(first.tags.where((tag) => tag[0] == 'g').toList(), [
        ['g', groupId],
      ]);
      expect(second.tags.where((tag) => tag[0] == 'g'), isEmpty);
      expect(second.content, first.content);
      List<List<String>> kept(NostrEvent event) => [
        for (final tag in event.tags)
          if (const {'h', 'mention', 'imeta'}.contains(tag[0])) tag,
      ];
      expect(kept(second), kept(first));
      expect(kept(second), anyElement(equals(imeta)));
      expect(run.forgotten, [groupId]);
      expect(run.removed, [first.id]);
      expect(run.completed, [second.id]);
    });

    test("a second failure is the send's failure, with no third try", () async {
      final run = start([refusal, 'relay rejected event']);
      await expectLater(
        run.send(
          channelId: _channelId,
          content: '@eng hi',
          mentionPubkeys: const [],
          mediaTags: [
            ['g', groupId],
          ],
        ),
        throwsException,
      );
      expect(run.session.published, hasLength(2));
      expect(run.completed, isEmpty);
      expect(run.removed, hasLength(2));
    });

    test('another rejection is not retried', () async {
      final run = start(['relay rejected event', null]);
      await expectLater(
        run.send(
          channelId: _channelId,
          content: '@eng hi',
          mentionPubkeys: const [],
          mediaTags: [
            ['g', groupId],
          ],
        ),
        throwsException,
      );
      expect(run.session.published, hasLength(1));
      expect(run.forgotten, isEmpty);
    });
  });
}

const _channelId = '11111111-1111-4111-8111-111111111111';

Channel _dmChannel(List<String> participantPubkeys) => Channel(
  id: _channelId,
  name: 'DM',
  channelType: 'dm',
  visibility: 'private',
  description: '',
  createdBy: participantPubkeys.first,
  createdAt: DateTime(2025),
  memberCount: participantPubkeys.length,
  participantPubkeys: participantPubkeys,
  isMember: true,
);

ChannelMember _member(String pubkey, {String role = 'member'}) =>
    ChannelMember(pubkey: pubkey, role: role, joinedAt: DateTime(2025));

class _PendingPublishRelaySession extends RelaySessionNotifier {
  final Completer<NostrEvent> _result = Completer<NostrEvent>();
  final Completer<void> _published = Completer<void>();
  late NostrEvent event;

  Future<void> get published => _published.future;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) {
    this.event = event;
    _published.complete();
    return _result.future;
  }

  void accept() => _result.complete(event);

  final queries = <List<NostrFilter>>[];
  var stored = <NostrEvent>[];

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    queries.add(filters);
    return stored;
  }

  void reject([Object reason = 'relay rejected event']) =>
      _result.completeError(reason is String ? Exception(reason) : reason);
}

class _Config extends RelayConfigNotifier {
  _Config(this._nsec);

  final String _nsec;

  @override
  RelayConfig build() =>
      RelayConfig(baseUrl: 'https://relay.example', nsec: _nsec);
}

class _Cache extends UserCacheNotifier {
  _Cache(this._profiles);

  final Map<String, UserProfile> _profiles;

  @override
  Map<String, UserProfile> build() => _profiles;
}

class _GroupRefusalRun {
  _GroupRefusalRun(this.session);

  final _ScriptedRelaySession session;
  late SendMessage send;
  final forgotten = <String>[];
  final removed = <String>[];
  final completed = <String>[];
}

/// Answers each publish from [outcomes]: null accepts it, a string rejects it.
class _ScriptedRelaySession extends RelaySessionNotifier {
  _ScriptedRelaySession(this.outcomes);

  final List<String?> outcomes;
  final published = <NostrEvent>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async {
    published.add(event);
    final outcome = outcomes[published.length - 1];
    if (outcome != null) throw Exception(outcome);
    return event;
  }
}
