import 'package:buzz/features/channels/group_notice_fold.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

const _added = EventKind.memberAddedNotification;
const _removed = EventKind.memberRemovedNotification;

void main() {
  test('notices in any order fold oldest first: the earliest join since the '
      'last leave', () {
    final folded = foldGroupNotices([
      (300, _removed, 'a'),
      (500, _added, 'a'),
      (100, _added, 'a'),
      // A re-add of a member already in the group does not move the join.
      (200, _added, 'a'),
      (150, _added, 'b'),
    ]);
    expect(folded.joinedAt, {'a': 500, 'b': 150});
    expect(folded.leftAt, isEmpty);
  });

  test('the earliest join counts, whatever order the notices arrive in', () {
    final folded = foldGroupNotices([
      (300, _added, 'a'),
      (100, _added, 'a'),
      (200, _added, 'a'),
    ]);
    expect(folded.joinedAt, {'a': 100});
  });

  test('a group left last has its leave time and no join time', () {
    final folded = foldGroupNotices([(100, _added, 'a'), (200, _removed, 'a')]);
    expect(folded.joinedAt, isEmpty);
    expect(folded.leftAt, {'a': 200});
  });

  test('a leave and a join in the same second: the leave goes first', () {
    for (final order in [
      [(100, _added, 'a'), (100, _removed, 'a')],
      [(100, _removed, 'a'), (100, _added, 'a')],
    ]) {
      final folded = foldGroupNotices(order);
      expect(folded.joinedAt, {'a': 100}, reason: '$order');
      expect(folded.leftAt, isEmpty, reason: '$order');
    }
  });

  test('a kind that is neither a join nor a leave changes nothing', () {
    final folded = foldGroupNotices([(100, 9, 'a')]);
    expect(folded.joinedAt, isEmpty);
    expect(folded.leftAt, isEmpty);
  });
}
