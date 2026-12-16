import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mine = NostrFilter(
    kinds: [9],
    tags: {
      '#p': ['me'],
    },
    since: 100,
    limit: 100,
  );
  const groups = NostrFilter(
    kinds: [9, 45003],
    tags: {
      '#g': ['eng'],
    },
    since: 100,
    limit: 100,
  );

  test('a REQ carries every filter of the set', () {
    final set = NostrFilterSet([mine, groups]);
    expect(set.toReqFilters(), [mine.toJson(), groups.toJson()]);
    expect(set.since, 100);
  });

  test('a reconnect narrows every filter of the set', () {
    final resumed = NostrFilterSet([mine, groups]).copyWithSince(250);
    expect(resumed, isA<NostrFilterSet>());
    expect([for (final f in resumed.toReqFilters()) f['since']], [250, 250]);
    expect(resumed.toReqFilters().last['#g'], ['eng']);
  });
}
