import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../../helpers/relay_roster.dart';
import '../../helpers/signed_event.dart';

/// Which member lists the app trusts: only ones the relay really signed.
void main() {
  const channel = 'channel';
  final relay = testRelayKey;
  final member = 'b' * 64;

  NostrEvent list({nostr.Keys? signer, int kind = 39002, int createdAt = 1}) {
    final keys = signer ?? testRelayKeys;
    return signedBy(
      keys,
      NostrEvent(
        id: '',
        pubkey: keys.public,
        createdAt: createdAt,
        kind: kind,
        tags: [
          ['d', channel],
          ['p', member, '', 'member'],
        ],
        content: '',
        sig: '',
      ),
    );
  }

  group('isRelayMemberList', () {
    test('is the kind and the author, whatever the signature', () {
      NostrEvent claimed(String author, {int kind = 39002}) => NostrEvent(
        id: 'c' * 64,
        pubkey: author,
        createdAt: 1,
        kind: kind,
        tags: const [
          ['d', channel],
        ],
        content: '',
        sig: 'sig',
      );
      expect(isRelayMemberList(claimed(relay), relay), isTrue);
      expect(isRelayMemberList(claimed('b' * 64), relay), isFalse);
      expect(isRelayMemberList(claimed(relay, kind: 39000), relay), isFalse);
    });
  });

  group('relayMemberLists', () {
    test('keeps a list the relay really signed', () async {
      final signed = list();
      expect(await relayMemberLists([signed], relay), [signed]);
    });

    test(
      'drops a list that claims the relay key with a bad signature',
      () async {
        final forged = list();
        // A genuine signature, made by someone else over the same event.
        final other = nostr.Keys.generate();
        final wrong = nostr.Event.from(
          kind: 39002,
          tags: forged.tags,
          content: forged.content,
          createdAt: forged.createdAt,
          secretKey: other.secret,
        );
        final claimsRelay = NostrEvent(
          id: forged.id,
          pubkey: forged.pubkey,
          createdAt: forged.createdAt,
          kind: 39002,
          tags: forged.tags,
          content: forged.content,
          sig: wrong.sig,
        );
        expect(isRelayMemberList(claimsRelay, relay), isTrue);
        expect(await relayMemberLists([claimsRelay], relay), isEmpty);
      },
    );

    test('drops a list whose content was changed after signing', () async {
      final signed = list();
      final edited = NostrEvent(
        id: signed.id,
        pubkey: signed.pubkey,
        createdAt: signed.createdAt,
        kind: signed.kind,
        tags: [
          ...signed.tags,
          ['p', 'c' * 64, '', 'admin'],
        ],
        content: signed.content,
        sig: signed.sig,
      );
      expect(await relayMemberLists([edited], relay), isEmpty);
    });

    test('a tampered copy sharing a genuine list\'s id is dropped, placed '
        'first', () async {
      final signed = list();
      final copy = NostrEvent(
        id: signed.id,
        pubkey: signed.pubkey,
        createdAt: signed.createdAt,
        kind: signed.kind,
        tags: [
          ...signed.tags,
          ['p', 'c' * 64, '', 'admin'],
        ],
        content: signed.content,
        sig: signed.sig,
      );
      final kept = await relayMemberLists([copy, signed], relay);
      expect(kept, hasLength(1));
      expect(identical(kept.single, signed), isTrue);
    });

    test('drops a validly signed list from any other key, or kind', () async {
      expect(
        await relayMemberLists([
          list(signer: nostr.Keys.generate()),
          list(kind: 39000),
        ], relay),
        isEmpty,
      );
    });

    test('keeps the genuine lists among forged ones, in order', () async {
      final first = list(createdAt: 2);
      final second = list(createdAt: 1);
      final forged = list(signer: nostr.Keys.generate());
      expect(await relayMemberLists([forged, first, second], relay), [
        first,
        second,
      ]);
    });
  });
}
