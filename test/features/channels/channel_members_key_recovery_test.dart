import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../helpers/relay_roster.dart';

const _channelId = '11111111-1111-4111-8111-111111111111';
final _teammate = 'c' * 64;

/// A roster read that failed because the session could not learn the relay's
/// key reads again once the session learns it, with nothing else changing.
void main() {
  test('a roster read that lacked the relay key reads again once it is '
      'known', () async {
    final session = _KeylessSession();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [relaySessionProvider.overrideWith(() => session)],
    );
    addTearDown(container.dispose);
    container.read(relaySessionProvider);
    final members = container.listen(
      channelMembersProvider(_channelId),
      (_, _) {},
    );
    addTearDown(members.close);

    await expectLater(
      container.read(channelMembersProvider(_channelId).future),
      throwsA(isA<RelaySignerUnavailable>()),
    );
    expect(session.signerReads, 1);

    session.learnKey();
    await Future<void>.delayed(Duration.zero);

    expect(
      (await container.read(
        channelMembersProvider(_channelId).future,
      )).map((m) => m.pubkey),
      [_teammate],
    );
    expect(session.signerReads, 2);
  });

  test('a successful roster read is not repeated when the key is learned '
      'later', () async {
    final session = _KeylessSession()..known = true;
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [relaySessionProvider.overrideWith(() => session)],
    );
    addTearDown(container.dispose);
    container.read(relaySessionProvider);
    final members = container.listen(
      channelMembersProvider(_channelId),
      (_, _) {},
    );
    addTearDown(members.close);
    await container.read(channelMembersProvider(_channelId).future);

    session.learnKey();
    await Future<void>.delayed(Duration.zero);
    await container.read(channelMembersProvider(_channelId).future);

    expect(session.signerReads, 1);
  });
}

/// A connected session that can't tell the relay's key until [learnKey].
class _KeylessSession extends RelaySessionNotifier {
  bool known = false;
  int signerReads = 0;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  void learnKey() {
    known = true;
    ref.read(relaySignerKeyProvider.notifier).set(testRelayKey);
  }

  @override
  Future<String> relaySigner({Duration? timeout}) async {
    signerReads++;
    if (!known) throw const RelaySignerUnavailable();
    return testRelayKey;
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    relayMemberList(_channelId, [(pubkey: _teammate, role: 'member')]),
  ];

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    onStatusChanged(RelaySubscriptionStatus.ready);
    return () {};
  }
}
