import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../shared/relay/relay.dart';

/// A membership notice as the fold reads it: when, its kind, and the group.
typedef GroupNotice = (int createdAt, int kind, String groupId);

/// Runs [foldGroupNotices] off the UI isolate. Tests run it in place, since
/// fake time never delivers another isolate's result.
@visibleForTesting
Future<({Map<String, int> joinedAt, Map<String, int> leftAt})> Function(
  List<GroupNotice> notices,
)
debugRunGroupNoticeFold = _foldGroupNoticesOffIsolate;

// Its own function, so the isolate's closure captures only [notices].
Future<({Map<String, int> joinedAt, Map<String, int> leftAt})>
_foldGroupNoticesOffIsolate(List<GroupNotice> notices) =>
    Isolate.run(() => foldGroupNotices(notices));

/// When the viewer joined and left each group, from its membership notices:
/// the earliest join since the last leave. Notices go oldest first, and at the
/// same second a leave before a join. Sorts [notices] in place.
///
/// Bounded by the notices read: each of the two kinds is paged at most
/// `_maxChannelDirectoryPages` (100) times of `_channelDirectoryPageSize`
/// (500), so at most 100,000 notices in all. One sort, O(n log n), and one
/// pass over the sorted list, O(n), with a map entry per group at most.
@visibleForTesting
({Map<String, int> joinedAt, Map<String, int> leftAt}) foldGroupNotices(
  List<GroupNotice> notices,
) {
  final joinedAt = <String, int>{};
  final leftAt = <String, int>{};
  notices.sort((a, b) {
    final time = a.$1.compareTo(b.$1);
    return time != 0 ? time : b.$2.compareTo(a.$2);
  });
  for (final (createdAt, kind, id) in notices) {
    if (kind == EventKind.memberRemovedNotification) {
      joinedAt.remove(id);
      leftAt[id] = createdAt;
    } else if (kind == EventKind.memberAddedNotification) {
      joinedAt.putIfAbsent(id, () => createdAt);
      leftAt.remove(id);
    }
  }
  return (joinedAt: joinedAt, leftAt: leftAt);
}
