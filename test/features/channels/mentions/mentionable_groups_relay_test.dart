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
      container.listen(liveGroupMentionsProvider, (_, _) {});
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
}
