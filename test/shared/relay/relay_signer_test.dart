import 'dart:async';
import 'dart:convert';

import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Config extends RelayConfigNotifier {
  @override
  RelayConfig build() => const RelayConfig(baseUrl: 'wss://relay.example');
}

void main() {
  final relay = 'e' * 64;

  // The relay's key comes only from NIP-11 `self`; anything else leaves
  // member lists unverifiable, so reads that need it fail.
  for (final (info, expected) in <(Map<String, Object?>, String?)>[
    ({'self': relay, 'pubkey': 'a' * 64}, relay),
    ({'pubkey': 'a' * 64}, null),
    ({'self': 'not-a-key'}, null),
  ]) {
    test('NIP-11 $info gives ${expected ?? 'no signer'}', () async {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          relayConfigProvider.overrideWith(_Config.new),
          relayInformationClientProvider.overrideWithValue(
            MockClient((_) async => http.Response(jsonEncode(info), 200)),
          ),
        ],
      );
      addTearDown(container.dispose);
      final read = container.read(relaySignerProvider.future);
      if (expected == null) {
        await expectLater(read, throwsA(isA<RelaySignerUnavailable>()));
      } else {
        expect(await read, expected);
      }
    });
  }

  // A failed NIP-11 read must fail the member list read now and must not
  // stick: the next read asks the relay again. Default retry, as in the app.
  for (final (label, first) in <(String, Future<http.Response> Function())>[
    ('a 503', () async => http.Response('', 503)),
    ('a reply without self', () async => http.Response('{}', 200)),
    ('a dropped connection', () => throw http.ClientException('dropped')),
  ]) {
    test('after $label, the next read asks the relay again', () async {
      var calls = 0;
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(_Config.new),
          relayInformationClientProvider.overrideWithValue(
            MockClient((_) async {
              calls++;
              if (calls == 1) return first();
              return http.Response(jsonEncode({'self': relay}), 200);
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      // A reader's Ref, as the member list reads have.
      final reader = Provider((ref) => ref);
      Future<String> read() => readRelaySigner(
        container.read(reader),
      ).timeout(const Duration(seconds: 5));

      if (calls == 0 && label != 'a dropped connection') {
        await expectLater(read(), throwsA(isA<RelaySignerUnavailable>()));
      } else {
        // A transport error is retried by the NIP-11 read itself.
        expect(await read(), relay);
      }
      expect(await read(), relay);
      expect(calls, 2);
    });
  }

  test('a failure seen by a reader that has gone does not stick', () async {
    var calls = 0;
    final firstReply = Completer<http.Response>();
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_Config.new),
        relayInformationClientProvider.overrideWithValue(
          MockClient((_) async {
            calls++;
            if (calls == 1) return firstReply.future;
            return http.Response(jsonEncode({'self': relay}), 200);
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    // A members sheet closed while NIP-11 is still answering.
    final closing = Provider.autoDispose((ref) => ref);
    final open = container.listen(closing, (_, _) {});
    final read = readRelaySigner(open.read());
    open.close();
    await container.pump();
    firstReply.complete(http.Response('', 503));
    await expectLater(read, throwsA(anything));

    final reader = Provider((ref) => ref);
    expect(
      await readRelaySigner(
        container.read(reader),
      ).timeout(const Duration(seconds: 5)),
      relay,
    );
    expect(calls, 2);
  });

  // A community switch rebuilds the session in place: a read begun for the
  // old relay must not go on to ask the new one about the old channel.
  test('a key read that outlives its relay fails instead of reading', () async {
    final key = Completer<String>();
    final session = RelaySessionNotifier()..debugRelayUrl = 'wss://first.test';
    final container = ProviderContainer(
      overrides: [relaySignerProvider.overrideWith((ref) => key.future)],
    );
    addTearDown(container.dispose);
    final reader = Provider((ref) => readRelaySignerFor(ref, session));
    final read = container.read(reader);
    session.debugRelayUrl = 'wss://second.test';
    key.complete(relay);
    await expectLater(read, throwsA(isA<RelaySignerSuperseded>()));

    final same = Completer<String>();
    final container2 = ProviderContainer(
      overrides: [relaySignerProvider.overrideWith((ref) => same.future)],
    );
    addTearDown(container2.dispose);
    final read2 = container2.read(reader);
    same.complete(relay);
    expect(await read2, relay);
  });

  test('only the relay signs a member list', () {
    NostrEvent list(String author, {int kind = 39002}) => NostrEvent(
      id: 'c' * 64,
      pubkey: author,
      createdAt: 1,
      kind: kind,
      tags: const [
        ['d', 'channel'],
      ],
      content: '',
      sig: 'sig',
    );
    expect(isRelayMemberList(list(relay), relay), isTrue);
    expect(isRelayMemberList(list('b' * 64), relay), isFalse);
    expect(isRelayMemberList(list(relay, kind: 39000), relay), isFalse);
  });
}
