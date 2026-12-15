import 'dart:async';

import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/mobile_huddle_controller.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../../helpers/fake_relay.dart';

const _channelId = '66666666-6666-4666-8666-666666666666';
final _teammate = 'b' * 64;

/// Every read of a channel's member list, other than the channel list (see
/// the forged member list journey). Each starts from the relay's list, which
/// names only the teammate, and a newer list signed by someone else that
/// says otherwise; only the relay's list may decide the outcome.
void main() {
  for (final (name, forgedMembers, check)
      in <
        (
          String,
          List<String> Function(FakeRelay),
          Future<void> Function(ProviderContainer, FakeRelay),
        )
      >[
        (
          'the members sheet lists only who the relay says',
          (relay) => [relay.pubkey, _teammate],
          (container, _) async {
            final provider = channelMembersProvider(_channelId);
            container.listen(provider, (_, _) {});
            final members = await container.read(provider.future);
            expect(members.map((m) => m.pubkey), [_teammate]);
          },
        ),
        (
          'a huddle stays open while the relay lists a person',
          (_) => [],
          (container, _) async {
            final count = await container.read(huddleHumanCountProvider)(
              _channelId,
            );
            expect(count, 1);
          },
        ),
        (
          'a created channel is not found through a forged list',
          (relay) => [relay.pubkey],
          (container, _) async {
            final channel = await container
                .read(channelActionsProvider)
                .findJoinedChannel(_channelId);
            expect(channel, isNull);
          },
        ),
        (
          'a join is not confirmed by a forged list',
          (relay) => [relay.pubkey],
          (container, relay) async {
            await expectLater(
              container.read(channelActionsProvider).recheckJoin(_channelId),
              throwsA(isA<ChannelJoinUnconfirmed>()),
            );
            // The channel list would also refuse it, so prove the
            // confirmation itself never saw a join: it asked every time.
            final strongReads = relay.queries.where(
              (filters) => filters.any((f) => f['consistency'] == 'strong'),
            );
            expect(strongReads, hasLength(4));
          },
        ),
      ]) {
    test(name, () async {
      final relay = FakeRelay();
      final impostor = nostr.Keys.generate();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      relay.seed([
        relay.sign(
          kind: 39000,
          createdAt: now - 60,
          tags: [
            ['d', _channelId],
            ['name', 'channel'],
            ['t', 'stream'],
          ],
        ),
        relay.sign(
          kind: 39002,
          createdAt: now - 60,
          tags: [
            ['d', _channelId],
            ['p', _teammate, '', 'member'],
          ],
        ),
        relay.sign(
          kind: 39002,
          author: impostor,
          createdAt: now,
          tags: [
            ['d', _channelId],
            for (final pubkey in forgedMembers(relay))
              ['p', pubkey, '', 'member'],
          ],
        ),
      ]);
      final container = ProviderContainer(overrides: relay.overrides);
      addTearDown(container.dispose);
      final connected = Completer<void>();
      container.listen(relaySessionProvider, (_, state) {
        if (state.status == SessionStatus.connected && !connected.isCompleted) {
          connected.complete();
        }
      }, fireImmediately: true);
      await connected.future;
      await check(container, relay);
    });
  }
}
