part of 'activity_provider.dart';

/// Activity items for the DM messages, mentions and eligible thread replies
/// the channel list received. Channel discovery already catches up and
/// subscribes to joined channels, so Activity, the bell and the icon have
/// these even when a history read fails, lags or misses them, and no extra
/// subscription or read is needed. They always belong to the current
/// community: the channel list resets when it changes.
final observedActivityItemsProvider = Provider<List<FeedItem>>((ref) {
  final channels =
      ref.watch(channelsProvider).asData?.value ?? const <Channel>[];
  final myPk = ref.watch(myPubkeyProvider);
  final groups = ref.watch(effectiveMentionGroupsProvider);
  return [
    for (final event
        in ref.read(channelsProvider.notifier).observedActivityEvents(channels))
      FeedItem(
        id: event.id,
        kind: event.kind,
        pubkey: event.pubkey,
        content: event.content,
        createdAt: event.createdAt,
        channelId: event.channelId,
        channelName: '',
        tags: event.tags,
        category:
            myPk != null &&
                tagsAddress(
                  event.tags,
                  myPk,
                  groups: groups,
                  createdAt: event.createdAt,
                )
            ? 'mention'
            : 'activity',
      ),
  ];
});

/// Conversation-grouped inbox rows derived from the raw feed. DM messages
/// group by DM channel so one conversation renders as one row.
final inboxItemsProvider = Provider<List<InboxItem>>((ref) {
  final feed = ref.watch(activityProvider).value;
  final channelsNotifier = ref.read(channelsProvider.notifier);
  // A mute applies to DM traffic the feed already read, as the channel list
  // applies it to what it received; follows count only while it's muted, and
  // a follow change rebuilds this through the channel list. Mentions still
  // count.
  ref.watch(channelMutesProvider.select(ActivityNotifier._mutedKey));
  final muted = mutedChannelIdsOf(ref.read(channelMutesProvider));
  bool quieted(FeedItem item) {
    final channelId = item.channelId;
    if (item.category != 'activity' || channelId == null) return false;
    // Plain activity is DM traffic, and an unmuted DM is never filtered.
    if (!muted.contains(channelId)) return false;
    return !channelsNotifier.admitsUnread(
      NostrEvent(
        id: item.id,
        pubkey: item.pubkey,
        createdAt: item.createdAt,
        kind: item.kind,
        tags: item.tags,
        content: item.content,
        sig: '',
      ),
      channelId,
      isDm: true,
      muted: muted,
    );
  }

  final myPk = ref.watch(myPubkeyProvider);
  // The effective scope, so a roster change re-projects without another read.
  final groups = ref.watch(effectiveMentionGroupsProvider);
  // The feed's DM history classifies by `p` tags only, so a message that names
  // only a group of the viewer's comes back as plain activity, even once read.
  FeedItem projected(FeedItem item) =>
      item.category == 'activity' &&
          myPk != null &&
          feedMentionKinds.contains(item.kind) &&
          item.pubkey.toLowerCase() != myPk.toLowerCase() &&
          tagsAddress(
            item.tags,
            myPk,
            groups: groups,
            createdAt: item.createdAt,
          )
      ? FeedItem(
          id: item.id,
          kind: item.kind,
          pubkey: item.pubkey,
          content: item.content,
          createdAt: item.createdAt,
          channelId: item.channelId,
          channelName: item.channelName,
          tags: item.tags,
          category: 'mention',
        )
      : item;

  final byId = <String, FeedItem>{
    for (final item in ref.watch(observedActivityItemsProvider)) item.id: item,
  };
  // The channel list applies live deletions; the feed does not see them.
  for (final fed in feed?.all ?? const <FeedItem>[]) {
    final item = projected(fed);
    if (quieted(item) ||
        channelsNotifier.isUnreadDeleted(item.id, channelId: item.channelId)) {
      continue;
    }
    // Where both read an event the feed's item stands. It never lowers the
    // channel list's: both judge a mention by the same groups, and the feed's
    // is projected above, over the kinds the channel list observes.
    byId[item.id] = item;
  }
  return _inboxRows(ref, byId.values);
});

/// Inbox rows for only the events the channel list received. The icon reads
/// these while the feed loads, because a loading feed can still hold the
/// previous community's rows.
final observedInboxItemsProvider = Provider<List<InboxItem>>(
  (ref) => _inboxRows(ref, ref.watch(observedActivityItemsProvider)),
);

List<InboxItem> _inboxRows(Ref ref, Iterable<FeedItem> items) {
  final channels =
      ref.watch(channelsProvider).asData?.value ?? const <Channel>[];
  final dmChannelIds = {
    for (final channel in channels)
      if (channel.isDm) channel.id,
  };
  // During refresh the feed can still contain messages admitted only
  // because a now-hidden DM was visible. Addressed posts remain eligible
  // and still belong to one DM, even after it leaves the channel list.
  final hidden = ref.read(channelsProvider.notifier).hiddenDmIds;
  return buildInboxItems(
    items.where(
      (item) => item.category != 'activity' || !hidden.contains(item.channelId),
    ),
    isDmChannel: (id) => dmChannelIds.contains(id) || hidden.contains(id),
  );
}
