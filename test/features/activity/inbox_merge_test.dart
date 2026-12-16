import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/features/activity/inbox_item.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/shared/mentions/mention_tags.dart' show GroupMentionScope;
import 'package:buzz/shared/relay/relay_provider.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The inbox merges what the channel list received with what the feed read:
/// where both have an event, the higher category stands.
void main() {
  const groupId = '22222222-2222-4222-8222-222222222222';
  const author =
      'a11ce00000000000000000000000000000000000000000000000000000000000';
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final dm = Channel(
    id: 'dm1',
    name: 'dm',
    channelType: 'dm',
    visibility: 'private',
    description: '',
    createdBy: 'x',
    createdAt: DateTime(2025),
    memberCount: 2,
    isMember: true,
    participants: const ['Alice'],
  );

  // A kind:9 DM message that names a group and no one: the channel list, which
  // knows the viewer's groups, calls it a mention; the feed's DM history does
  // not read the groups, and calls the same event activity.
  FeedItem groupOnly(String category) => FeedItem(
    id: 'g1',
    kind: 9,
    pubkey: author,
    content: '@eng please look',
    createdAt: now - 60,
    channelId: 'dm1',
    channelName: '',
    tags: const [
      ['h', 'dm1'],
      ['g', groupId],
    ],
    category: category,
  );

  const me = 'b0b0000000000000000000000000000000000000000000000000000000000000';

  Future<List<InboxItem>> inbox({
    String? observed,
    required String fed,
    GroupMentionScope groups = const {groupId: null},
    FeedItem? feedItem,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        savedPrefsProvider.overrideWithValue(prefs),
        myPubkeyProvider.overrideWithValue(me),
        effectiveMentionGroupsProvider.overrideWithValue(groups),
        channelMutesProvider.overrideWith(_NoMutes.new),
        channelsProvider.overrideWith(() => _Channels([dm])),
        activityProvider.overrideWith(
          () => _Feed(
            HomeFeedResponse(
              mentions: const [],
              needsAction: const [],
              activity: [feedItem ?? groupOnly(fed)],
              agentActivity: const [],
            ),
          ),
        ),
        observedActivityItemsProvider.overrideWithValue([
          if (observed != null) groupOnly(observed),
        ]),
      ],
    );
    addTearDown(container.dispose);
    await container.read(channelsProvider.future);
    await container.read(activityProvider.future);
    return container.read(inboxItemsProvider);
  }

  test('the feed does not lower the category the channel list gave an event, '
      'so a group-only mention in a DM stays under Mentions', () async {
    final rows = await inbox(observed: 'mention', fed: 'activity');
    expect(rows, hasLength(1));
    expect(rows.single.item.category, 'mention');
    expect(matchesInboxFilter(rows.single, InboxFilter.mention), isTrue);
  });

  test('the feed raises it, and on a tie the feed’s item stands', () async {
    final raised = await inbox(observed: 'activity', fed: 'mention');
    expect(raised.single.item.category, 'mention');
    final tie = await inbox(
      observed: 'activity',
      fed: 'activity',
      groups: const <String, int?>{},
    );
    expect(tie.single.item.category, 'activity');
  });

  // A read message has no observed copy: unread catch-up skips what is at or
  // before the read marker, so after a restart only the feed's DM history has
  // it, and that classifies by `p` tags alone.
  group('a message only the feed has', () {
    test('names a group of the viewer\'s, so it is a mention', () async {
      final rows = await inbox(fed: 'activity');
      expect(rows.single.item.category, 'mention');
      expect(matchesInboxFilter(rows.single, InboxFilter.mention), isTrue);
    });

    test('stays activity when the group is not the viewer\'s', () async {
      final rows = await inbox(fed: 'activity', groups: const <String, int?>{});
      expect(rows.single.item.category, 'activity');
    });

    test('stays activity when the viewer wrote it', () async {
      final own = FeedItem(
        id: 'g1',
        kind: 9,
        pubkey: me,
        content: 'note to the group',
        createdAt: now - 60,
        channelId: 'dm1',
        channelName: '',
        tags: const [
          ['h', 'dm1'],
          ['g', groupId],
        ],
        category: 'activity',
      );
      final rows = await inbox(fed: 'activity', feedItem: own);
      expect(rows.single.item.category, 'activity');
    });
  });
}

class _Feed extends ActivityNotifier {
  _Feed(this._feed);
  final HomeFeedResponse _feed;

  @override
  Future<HomeFeedResponse> build() async => _feed;
}

class _Channels extends ChannelsNotifier {
  _Channels(this._channels);
  final List<Channel> _channels;

  @override
  Future<List<Channel>> build() async => _channels;
}

class _NoMutes extends ChannelMutesNotifier {
  @override
  ChannelMutesState build() =>
      ChannelMutesState(isReady: true, store: ChannelMuteStore(channels: {}));
}
