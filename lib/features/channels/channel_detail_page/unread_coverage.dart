part of '../channel_detail_page.dart';

extension on _MessageList {
  /// Whether [visible] holds every row newer than the channel's read
  /// position. Before relay history loads the list shows a saved page, whose
  /// bottom reads the rows above it only when they were all seen, and only
  /// when the page reaches back to the read position: a page that starts
  /// after it can have left out an unread message. A page with a removed row
  /// has no entry for it to check, so it never qualifies, nor does a page a
  /// catch-up extended once a prune lands, even before this list rebuilds.
  /// The reading effect re-runs when history loads, which can let the bottom
  /// read.
  bool _showsAllUnread(
    WidgetRef ref,
    ReadStateState readState,
    Iterable<TimelineMessage> visible,
  ) {
    final readAt = readState.effectiveTimestamp(channelId);
    final revision = savedPage.revision;
    if (!savedPage.gapless ||
        revision != null &&
            !identical(
              revision,
              ref.read(savedMessagePreviewRevisionProvider(channelId)),
            ) ||
        readAt == null ||
        !entries.any((entry) => entry.message.createdAt <= readAt)) {
      return false;
    }
    final shown = {for (final message in visible) message.id};
    final self = currentPubkey?.toLowerCase();
    return entries.every((entry) {
      final message = entry.message;
      return message.isSystem ||
          message.pubkey.toLowerCase() == self ||
          message.createdAt <= readAt ||
          shown.contains(message.id);
    });
  }

  /// [readingMarks] for this list: what reading [visible] marks read.
  Map<String, int> _readingMarks(
    WidgetRef ref, {
    required bool isDm,
    required List<TimelineMessage> loaded,
    required Iterable<TimelineMessage> visible,
    required TimelineMessage? bottom,
    required void Function(String scope) onCatchUp,
  }) => readingMarks(
    readState: ref.read(readStateProvider),
    channelId: channelId,
    isDm: isDm,
    currentPubkey: currentPubkey,
    loaded: loaded,
    visible: visible,
    bottom: bottom,
    flat: flat,
    onCatchUp: onCatchUp,
    mentionGroups: ref.read(effectiveMentionGroupsProvider),
  );
}
