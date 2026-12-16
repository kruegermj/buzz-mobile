import 'dart:async';
import 'dart:convert';

import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_discovery_fetch.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../../../helpers/fake_relay.dart';

void main() {
  test('a connection reads the relay document once, for profiles and '
      'groups alike', () {
    fakeAsync((async) {
      final relay = FakeRelay();
      final relayKeys = nostr.Keys.generate();
      final document = {
        'self': relayKeys.public,
        'supported_extensions': ['buzz-mentionable-groups'],
      };
      var discoveryReads = 0;
      final otherRequests = <Uri>[];
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          verifiedProfileDiscoveryFetchProvider.overrideWith(
            (ref) => () async {
              discoveryReads++;
              return document;
            },
          ),
          // Any request made outside profile discovery lands here.
          relayInformationClientProvider.overrideWithValue(
            MockClient((request) async {
              otherRequests.add(request.url);
              return http.Response(jsonEncode(document), 200);
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(relaySessionProvider, (_, _) {});
      container.listen(mentionableGroupsRelayProvider, (_, _) {});
      container.listen(mentionableGroupsEnabledProvider, (_, _) {});
      async.elapse(const Duration(seconds: 2));

      expect(
        container.read(mentionableGroupsRelayProvider).value?.self,
        relayKeys.public,
      );
      expect(container.read(mentionableGroupsEnabledProvider), isTrue);
      expect(discoveryReads, 1);
      expect(otherRequests, isEmpty);

      // A reconnect is a new connection: one more read, and still no other.
      relay.drop();
      async.elapse(const Duration(seconds: 30));
      expect(container.read(mentionableGroupsEnabledProvider), isTrue);
      expect(discoveryReads, 2);
      expect(otherRequests, isEmpty);
    });
  });

  group('a send relies on current groups', () {
    const opsId = '88888888-8888-4888-8888-888888888888';

    // The relay turns ops off after the picker listed it.
    ({ProviderContainer container, FakeRelay relay, nostr.Keys keys}) start(
      FakeAsync async,
    ) {
      final relay = FakeRelay();
      final keys = nostr.Keys.generate();
      NostrEvent ops({required bool mentionable}) => relay.sign(
        kind: 39000,
        author: keys,
        tags: [
          ['d', opsId],
          ['name', 'ops'],
          ['t', 'group'],
          if (mentionable) ['t', 'mentionable'],
          ['handle', 'ops'],
          if (mentionable) ['mentionable'],
        ],
      );
      relay.seed([ops(mentionable: true)]);
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          verifiedProfileDiscoveryFetchProvider.overrideWith(
            (ref) =>
                () async => {
                  'self': keys.public,
                  'supported_extensions': ['buzz-mentionable-groups'],
                },
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(relaySessionProvider, (_, _) {});
      container.listen(mentionableGroupsProvider, (_, _) {});
      async.elapse(const Duration(seconds: 2));
      expect(container.read(mentionableGroupsProvider).value, contains(opsId));
      relay.stored.removeWhere((event) => event.kind == 39000);
      relay.seed([ops(mentionable: false)]);
      return (container: container, relay: relay, keys: keys);
    }

    // The reads of group metadata by id: a send's own, from the writer.
    int metadataReads(FakeRelay relay) => [
      for (final query in relay.queries)
        for (final filter in query)
          if ((filter['kinds'] as List?)?.contains(39000) == true &&
              filter['#d'] != null &&
              filter['consistency'] == 'strong')
            filter,
    ].length;

    test('a group turned off since the picker read it is sent as text', () {
      fakeAsync((async) {
        final run = start(async);
        // The picker's list is read once per connection: still stale.
        expect(
          run.container.read(mentionableGroupsProvider).value,
          contains(opsId),
        );
        Map<String, bool>? verdicts;
        final before = metadataReads(run.relay);
        unawaited(
          readNamedGroups(run.container.read, [
            opsId,
          ]).then((found) => verdicts = found),
        );
        async.elapse(const Duration(seconds: 2));
        expect(verdicts, {opsId: false});
        expect(metadataReads(run.relay) - before, 1);
        expect(
          run.container.read(mentionableGroupsProvider).value,
          isNot(contains(opsId)),
        );
      });
    });

    // A lookup of one group answers and is cached, which is not the community
    // read answering: the list stays unknown.
    test('a lookup of one group does not settle a community read that '
        'failed', () {
      fakeAsync((async) {
        final relay = FakeRelay();
        final keys = nostr.Keys.generate();
        relay.seed([
          relay.sign(
            kind: 39000,
            author: keys,
            tags: [
              ['d', opsId],
              ['name', 'ops'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'ops'],
              ['mentionable'],
            ],
          ),
        ]);
        for (var i = 0; i < 20; i++) {
          relay.refuseReq(
            (filter) =>
                (filter['kinds'] as List?)?.contains(39000) == true &&
                filter['#d'] == null,
            'error: unavailable',
          );
        }
        final container = ProviderContainer(
          overrides: [
            ...relay.overrides,
            verifiedProfileDiscoveryFetchProvider.overrideWith(
              (ref) =>
                  () async => {
                    'self': keys.public,
                    'supported_extensions': ['buzz-mentionable-groups'],
                  },
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(relaySessionProvider, (_, _) {});
        container.listen(mentionableGroupsProvider, (_, _) {});
        // Every state it takes, not only the one at the end: the cache says
        // the list is known for a moment between a lookup and the next read.
        final settled = <bool>[];
        container.listen(
          communityGroupsSettledProvider,
          (_, value) => settled.add(value),
          fireImmediately: true,
        );
        async.elapse(const Duration(seconds: 2));
        expect(container.read(communityGroupsSettledProvider), isFalse);
        Map<String, bool>? verdicts;
        bool? settledAtOnce;
        unawaited(
          readNamedGroups(container.read, [opsId]).then((v) {
            verdicts = v;
            // As the send reads it, in the same turn as the answer.
            settledAtOnce = container.read(communityGroupsSettledProvider);
          }),
        );
        async.elapse(const Duration(seconds: 1));
        // The lookup found ops, and the picker has it, but the list is not
        // known.
        expect(verdicts, {opsId: true});
        expect(
          container.read(mentionableGroupsProvider).value,
          contains(opsId),
        );
        expect(container.read(communityGroupsSettledProvider), isFalse);
        expect(settledAtOnce, isFalse);
        expect(settled, isNot(contains(true)));
      });
    });

    test('a send that names no group reads no group', () {
      fakeAsync((async) {
        final run = start(async);
        final before = metadataReads(run.relay);
        Map<String, bool>? verdicts;
        unawaited(
          readNamedGroups(
            run.container.read,
            const [],
          ).then((found) => verdicts = found),
        );
        async.elapse(const Duration(seconds: 2));
        expect(verdicts, isEmpty);
        expect(metadataReads(run.relay), before);
      });
    });
  });
}
