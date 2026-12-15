import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;

import 'app_journey.dart';

const _real = '44444444-4444-4444-8444-444444444444';
const _forged = '55555555-5555-4555-8555-555555555555';

void main() {
  testWidgets('a member list the relay did not sign joins nobody to anything', (
    tester,
  ) async {
    final app = await AppJourney.start(
      tester,
      channels: {_real: 'real'},
      beforeLaunch: (app) {
        final relay = app.relay;
        final impostor = nostr.Keys.generate();
        relay.seed([
          // Someone other than the relay signs a list naming the viewer.
          relay.sign(
            kind: 39002,
            author: impostor,
            tags: [
              ['d', _forged],
              ['p', relay.pubkey],
            ],
          ),
          relay.sign(
            kind: 39000,
            tags: [
              ['d', _forged],
              ['name', 'forged'],
              ['t', 'stream'],
              ['private'],
            ],
          ),
          // And a list for the real channel, newer than the relay's, that
          // leaves the viewer out.
          relay.sign(
            kind: 39002,
            author: impostor,
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
            tags: [
              ['d', _real],
            ],
          ),
        ]);
      },
    );
    // Both have something new, so either would be listed if joined.
    app.teammatePosts(_real, 'from the real channel');
    app.teammatePosts(_forged, 'from the forged channel');
    await app.openTab('Messages');
    app.expectSees(['real']);
    expect(app.sees('forged'), isFalse, reason: '${app.screen}');
    await app.quit();
  });
}
