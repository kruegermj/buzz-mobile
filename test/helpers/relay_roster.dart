import 'package:buzz/shared/relay/relay.dart';
import 'package:nostr/nostr.dart' as nostr;

import 'signed_event.dart';

/// The keys the relay in a unit test signs its member lists with.
final testRelayKeys = nostr.Keys('a' * 64);

/// The key a unit test's relay advertises as NIP-11 `self`.
final testRelayKey = testRelayKeys.public;

/// A kind:39002 member list for [channelId], really signed by [testRelayKeys]
/// (or [author]), as the app verifies it. Each of [members] is a `p` tag
/// `[pubkey, '', role]`.
NostrEvent relayMemberList(
  String channelId,
  Iterable<({String pubkey, String role})> members, {
  int createdAt = 1,
  nostr.Keys? author,
}) => signedBy(
  author ?? testRelayKeys,
  NostrEvent(
    id: '',
    pubkey: (author ?? testRelayKeys).public,
    createdAt: createdAt,
    kind: 39002,
    tags: [
      ['d', channelId],
      for (final member in members) ['p', member.pubkey, '', member.role],
    ],
    content: '',
    sig: '',
  ),
);

/// A fake session whose relay says it signs with [testRelayKey], for tests
/// that script a session's reads instead of serving NIP-11.
mixin TestRelaySigner on RelaySessionNotifier {
  @override
  Future<String> relaySigner({Duration? timeout}) async => testRelayKey;
}
