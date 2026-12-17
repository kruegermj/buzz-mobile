import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/features/channels/channel_timeline_projection.dart';
import 'package:buzz/main.dart' show buildRootProviderScope;
import 'package:buzz/shared/channels/channel_list_snapshot.dart';
import 'package:buzz/shared/home/home_feed_snapshot_storage.dart';
import 'package:buzz/shared/relay/channel_window.dart';
import 'package:buzz/shared/read_state/read_state_format.dart';
import 'package:flutter/semantics.dart';
import 'package:buzz/shared/widgets/skeleton.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/features/forum/forum_thread_page.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:buzz/features/home/home_page.dart';
import 'package:buzz/features/home/messages_navigation_bar.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/reaction_row.dart';
import 'package:buzz/features/channels/message_footer_layout.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:buzz/shared/emoji/emoji_picker.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/features/activity/activity_page.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/features/activity/inbox_item.dart';
import 'package:buzz/shared/auth/auth.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/shared/widgets/message_author_meta.dart';
import 'package:buzz/features/channels/compose_bar.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/unread_badge/observed_unread_event.dart';
import 'package:buzz/features/home/catch_up_page.dart';
import 'package:buzz/features/home/catch_up_feed.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/widgets/android_expanding_menu_button.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/flapping_bee.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/open_conversation.dart';
import 'package:buzz/features/channels/thread_detail_page.dart';
import 'package:buzz/features/channels/channel_messages_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/relay_roster.dart';
import '../../helpers/signed_event.dart';

part 'catch_up_page_review_cases.dart';
part 'catch_up_page_fixtures.dart';
part 'catch_up_wes_cases.dart';
part 'catch_up_thread_loop_cases.dart';

const author =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const root = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

const nestedParentId =
    'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

class _ConnectingRelay extends RelaySessionNotifier {
  @override
  SessionState build() => const SessionState(status: SessionStatus.connecting);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [];
}

class _Profiles extends UserCacheNotifier {
  @override
  Map<String, UserProfile> build() => {
    author: const UserProfile(pubkey: author, displayName: 'Honey'),
    'long-byline': const UserProfile(
      pubkey: 'long-byline',
      displayName:
          'A very long display name that reaches the opposite side of the thread card',
    ),
  };

  @override
  void requestLinked(Iterable<String> pubkeys) {}
}

List<InboxItem> inboxRows(String mentionBody) => buildInboxItems([
  for (final mention in [true, false])
    FeedItem(
      id: mention ? 'mention' : 'reply',
      kind: 9,
      pubkey: mention ? author : 'reply-author',
      content: mention ? mentionBody : 'Keep the wide shot.',
      createdAt: mention ? 99 : 100,
      channelId: 'mobile',
      channelName: 'mobile',
      tags: [
        if (!mention) ['e', root, '', 'reply'],
        if (mention && mentionBody.contains('@Honey')) ['p', author],
      ],
      category: mention ? 'mention' : 'activity',
    ),
]);

Future<void> _openHome(
  WidgetTester tester, {
  ConversationPaneController? pane,
  _Reactions? reactions,
  _ReactionRelay? relay,
  bool hasExistingReaction = true,
  bool dark = false,
  bool settle = true,
  bool? historyReady = true,
  SharedPreferences? existingPrefs,
  HomeFeedSnapshotStorage? homeSnapshots,
  String? relayUrl,
  ReadStateNotifier Function()? reads,
  bool restoreChannels = false,
  ValueNotifier<bool>? liveReady,
  ValueNotifier<bool>? liveIncomplete,
  bool completeWindow = true,
  ValueNotifier<int>? liveCount,
  ValueNotifier<List<CatchUpEntry>>? liveFeed,
  Widget page = const CatchUpPage(),
  bool extraChannel = false,
  bool forum = false,
  bool includeDm = false,
  bool groupDm = false,
  Future<HomeFeedResponse> Function()? activityLoad,
  bool useLiveRows = false,
  List<InboxItem>? observedRows,
  List<InboxItem>? inbox,
  ValueNotifier<List<InboxItem>>? liveInbox,
  List<NostrEvent> history = const [],
  List<NostrEvent>? timeline,
  String viewer = 'reader',
  String openerBody = 'Which shot should we keep?',
  String mentionBody = 'Which frame?',
  int openerKind = 9,
  bool relayParents = false,
  List<CatchUpReactionTarget>? auxLoads,
  bool iosMetricsHost = false,
  ChannelWindowThreadSummary? cachedSummary,
}) async {
  final rows = [
    ...?inbox,
    if (inbox == null) ...inboxRows(mentionBody),
    if (includeDm)
      ...buildInboxItems([
        for (final threaded in [false, true])
          FeedItem(
            id: threaded ? 'dm-reply' : 'DM',
            kind: 9,
            pubkey: author,
            content: threaded ? 'Here is my reply' : 'Update in DM',
            createdAt: threaded ? 110 : 100,
            channelId: 'DM',
            channelName: 'DM',
            tags: [
              if (threaded) ['e', root, '', 'reply'],
            ],
            category: threaded ? 'mention' : 'activity',
          ),
      ]),
  ];
  List<InboxItem> readInbox(Ref ref) {
    if (liveInbox == null) return rows;
    liveInbox.addListener(ref.invalidateSelf);
    ref.onDispose(() => liveInbox.removeListener(ref.invalidateSelf));
    return liveInbox.value;
  }

  if (existingPrefs == null) SharedPreferences.setMockInitialValues({});
  final prefs = existingPrefs ?? await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (reactions != null)
          channelActionsProvider.overrideWithValue(reactions),
        if (relay != null) relaySessionProvider.overrideWith(() => relay),
        if (relay == null && liveReady != null)
          relaySessionProvider.overrideWith(_ConnectingRelay.new),
        if (relay != null)
          homeAuxObserverProvider.overrideWithValue(relay.observe),
        if (!relayParents)
          catchUpReactionHistoryProvider.overrideWith((ref, channelId) async {
            auxLoads?.add(channelId);
            return [
              ...history,
              if (reactions != null)
                for (final target in ['Walkthrough prep', 'earlier'])
                  for (final (emoji, sender) in [
                    if (hasExistingReaction) ('🌱', author),
                    if (reactions.target == target) ('👍', viewer),
                  ])
                    NostrEvent(
                      id: 'reaction-$target-$sender',
                      pubkey: sender,
                      createdAt: 110,
                      kind: EventKind.reaction,
                      tags: [
                        ['e', target],
                      ],
                      content: emoji,
                      sig: '',
                    ),
            ];
          }),
        if (forum)
          forumThreadProvider((
            channelId: 'mobile',
            eventId: root,
          )).overrideWith(
            (ref) async => const ForumThreadResponse(
              post: ForumPost(
                eventId: root,
                pubkey: author,
                content: 'Forum opener',
                kind: EventKind.forumPost,
                createdAt: 50,
                channelId: 'mobile',
                tags: [],
              ),
              replies: [],
              totalReplies: 0,
            ),
          ),
        if (timeline != null)
          channelMessagesProvider(
            'mobile',
          ).overrideWith(() => _LoadedTimeline('mobile', timeline)),
        authProvider.overrideWithBuild(
          (ref, notifier) async =>
              const AuthState(status: AuthStatus.authenticated),
        ),
        myPubkeyProvider.overrideWithValue(viewer),
        if (relayUrl != null)
          relayConfigProvider.overrideWithBuild(
            (ref, notifier) => RelayConfig(baseUrl: relayUrl),
          ),
        if (liveFeed != null)
          catchUpFeedProvider.overrideWith((ref) {
            liveFeed.addListener(ref.invalidateSelf);
            ref.onDispose(() => liveFeed.removeListener(ref.invalidateSelf));
            return liveFeed.value;
          }),
        if (liveCount != null)
          catchUpCountProvider.overrideWith((ref) {
            liveCount.addListener(ref.invalidateSelf);
            ref.onDispose(() => liveCount.removeListener(ref.invalidateSelf));
            return liveCount.value;
          }),
        if (historyReady != null)
          catchUpCountReadyProvider.overrideWith((ref) {
            if (liveReady == null) return historyReady;
            liveReady.addListener(ref.invalidateSelf);
            ref.onDispose(() => liveReady.removeListener(ref.invalidateSelf));
            return liveReady.value;
          }),
        if (liveIncomplete != null)
          catchUpIncompleteProvider.overrideWith((ref) {
            liveIncomplete.addListener(ref.invalidateSelf);
            ref.onDispose(
              () => liveIncomplete.removeListener(ref.invalidateSelf),
            );
            return liveIncomplete.value;
          })
        else if (liveReady != null)
          catchUpIncompleteProvider.overrideWithValue(false)
        else if (historyReady == false && !completeWindow)
          catchUpIncompleteProvider.overrideWithValue(true),
        ...buildRootProviderScope(
          prefs: prefs,
          homeFeedSnapshots: homeSnapshots,
          child: page,
        ).overrides,
        if (cachedSummary != null)
          channelThreadSummariesProvider((
            channelId: 'mobile',
            personal: false,
          )).overrideWithBuild((ref, notifier) => {root: cachedSummary}),
        if (!relayParents)
          catchUpParentProvider.overrideWith(
            (ref, target) async => NostrEvent(
              id: target.messageId,
              pubkey: target.messageId == nestedParentId ? author : 'reader',
              createdAt: 50,
              kind: openerKind,
              tags: [
                ['h', target.channelId],
              ],
              content: target.messageId == nestedParentId
                  ? 'The wide one?'
                  : openerBody,
              sig: '',
            ),
          ),

        if (!restoreChannels)
          channelsProvider.overrideWith(
            () => _Channels(
              extraChannel: extraChannel,
              forum: forum,
              includeDm: includeDm,
              groupDm: groupDm,
              completeWindow: completeWindow,
            ),
          ),
        readStateProvider.overrideWith(reads ?? _Reads.new),
        userCacheProvider.overrideWith(_Profiles.new),
        if (activityLoad != null)
          activityProvider.overrideWithBuild((ref, notifier) {
            ref.watch(relayConfigProvider);
            return activityLoad();
          }),
        if (!useLiveRows)
          observedInboxItemsProvider.overrideWith(
            observedRows == null ? readInbox : (_) => observedRows,
          ),
        if (!useLiveRows) inboxItemsProvider.overrideWith(readInbox),
      ],
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: iosMetricsHost
            ? (context, child) => IosNavigationMetricsHost(child: child!)
            : null,
        home: pane == null
            ? page
            : ConversationPaneScope(
                controller: pane,
                child: const CatchUpPage(),
              ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

Future<void> _scrollToCard(WidgetTester tester, String section) async {
  final feed = ProviderScope.containerOf(
    tester.element(find.byType(CatchUpPage)),
    listen: false,
  ).read(catchUpFeedProvider);
  final card = find.byKey(
    ValueKey(feed.firstWhere((entry) => entry.section == section).id),
  );
  if (card.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      card,
      280,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await Scrollable.ensureVisible(tester.element(card), alignment: .12);
}

void main() {
  testWidgets(
    'partial history waits for read sync before publishing the badge',
    (tester) async {
      for (final alreadyRead in [true, false]) {
        const prior = {'Walkthrough prep': 100, 'msg:reply': 100};
        final reads = _Reads(
          initial: const ReadStateState(
            isReady: false,
            pubkey: 'reader',
            contexts: prior,
            version: 0,
          ),
        );
        await _openHome(
          tester,
          reads: () => reads,
          historyReady: false,
          page: Consumer(
            builder: (context, ref, _) =>
                Text('Badge ${ref.watch(attentionBadgeProvider)}'),
          ),
        );
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(Text)),
        );
        expect(scope.read(catchUpCountProvider), 1);
        expect(find.text('Badge null'), findsOneWidget);
        // Initialization timed out. The first remote snapshot is still pending.
        reads.apply(
          const ReadStateState(
            isReady: true,
            loadPending: true,
            pubkey: 'reader',
            contexts: prior,
            version: 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(scope.read(attentionBadgeProvider), isNull);
        reads.apply(
          ReadStateState(
            isReady: true,
            pubkey: 'reader',
            contexts: {...prior, if (alreadyRead) 'msg:mention': 99},
            version: 2,
          ),
        );
        await tester.pumpAndSettle();
        expect(scope.read(catchUpCountProvider), alreadyRead ? 0 : 1);
        expect(
          find.text(alreadyRead ? 'Badge null' : 'Badge 1'),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  final manualDm = Channel(
    id: 'manual-dm',
    name: 'DM',
    channelType: 'dm',
    visibility: 'private',
    description: '',
    createdBy: author,
    createdAt: DateTime(2026),
    memberCount: 2,
    isMember: true,
  );

  testWidgets(
    'All Activity keeps manual and Solo rows during refresh and partial history',
    (tester) async {
      final ready = ValueNotifier(true);
      addTearDown(ready.dispose);
      final pending = Completer<HomeFeedResponse>();
      HomeFeedResponse feed(bool complete) => HomeFeedResponse(
        mentions: [],
        needsAction: [],
        activity: [],
        agentActivity: [],
        complete: complete,
      );
      var refresh = false;
      await _openHome(
        tester,
        inbox: const [],
        liveReady: ready,
        reads: () => _Reads(
          initial: const ReadStateState(
            isReady: true,
            pubkey: 'reader',
            contexts: {},
            version: 0,
            forcedUnreadContexts: {'manual-dm': 'manual-dm'},
          ),
        ),
        activityLoad: () async => refresh ? pending.future : feed(true),
        page: ActivityPage(
          attentionGroups: attentionGroupsProvider,
          manualChannels: manualInboxChannelsProvider,
        ),
      );
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(ActivityPage)),
      );
      final directory = scope.read(channelsProvider.notifier) as _Channels;
      directory.loaded([
        ...scope.read(channelsProvider).requireValue,
        manualDm,
      ]);
      await tester.pumpAndSettle();
      await scope.read(authProvider.future);
      void checkRows() {
        expect(scope.read(attentionBadgeProvider), 2);
        expect(find.text('Marked unread'), findsOneWidget);
        expect(
          find.textContaining('Update in Walkthrough prep'),
          findsOneWidget,
        );
      }

      checkRows();
      ready.value = false;
      refresh = true;
      scope.invalidate(activityProvider);
      await tester.pump();
      expect(scope.read(activityProvider).isRefreshing, isTrue);
      checkRows();
      pending.complete(feed(false));
      await tester.pumpAndSettle();
      expect(scope.read(activityProvider).requireValue.complete, isFalse);
      checkRows();

      // A partial view may only mark the messages it actually shows.
      await tester.drag(
        find.byKey(const ValueKey('inbox-row-Walkthrough prep')),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(scope.read(readStateProvider).contexts, {
        'msg:earlier': 90,
        'msg:Walkthrough prep': 100,
      });
    },
  );

  for (final refreshing in [true, false]) {
    testWidgets(
      'one read per conversation during ${refreshing ? 'refresh' : 'partial Activity'}',
      (tester) async {
        final messages = [
          for (final thread in [false, true])
            for (var i = 0; i < 900; i++)
              FeedItem(
                id: '${thread ? 'reply' : 'dm'}-$i',
                kind: 9,
                pubkey: author,
                content: 'Message $i',
                createdAt: 2000 - i,
                channelId: thread ? 'mobile' : manualDm.id,
                channelName: '',
                tags: thread
                    ? const [
                        ['e', root, '', 'reply'],
                      ]
                    : const [],
                category: 'activity',
              ),
        ];
        HomeFeedResponse feed(bool complete) => HomeFeedResponse(
          mentions: [],
          needsAction: [],
          activity: messages,
          agentActivity: [],
          complete: complete,
        );
        final pending = Completer<HomeFeedResponse>();
        var reload = false;
        await _openHome(
          tester,
          historyReady: null,
          relay: _ReactionRelay(),
          useLiveRows: true,
          reads: () => _Reads(
            initial: const ReadStateState(
              isReady: true,
              pubkey: 'reader',
              contexts: {},
              version: 0,
              forcedUnreadContexts: {'manual-dm': 'manual-dm'},
            ),
          ),
          activityLoad: () async => reload ? pending.future : feed(true),
          page: ActivityPage(
            attentionGroups: attentionGroupsProvider,
            manualChannels: manualInboxChannelsProvider,
          ),
        );
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(ActivityPage)),
        );
        final directory = scope.read(channelsProvider.notifier) as _Channels;
        final ready = scope.listen(catchUpCountReadyProvider, (_, _) {});
        addTearDown(ready.close);
        directory.loaded([
          ...scope.read(channelsProvider).requireValue,
          manualDm,
        ]);
        await tester.pumpAndSettle();
        expect(scope.read(catchUpCountReadyProvider), isTrue);
        reload = true;
        scope.invalidate(activityProvider);
        if (!refreshing) pending.complete(feed(false));
        await tester.pumpAndSettle();
        expect(scope.read(activityProvider).isRefreshing, refreshing);
        expect(scope.read(activityProvider).requireValue.complete, refreshing);
        expect(scope.read(catchUpCountReadyProvider), isFalse);
        for (final id in ['dm-0', 'reply-0']) {
          await tester.drag(
            find.byKey(ValueKey('inbox-row-$id')),
            const Offset(-600, 0),
          );
          await tester.pumpAndSettle();
        }
        final markers = scope.read(readStateProvider).contexts;
        expect(markers.length, 2);
        expect(markers, {manualDm.id: 2000, threadContextKey(root): 2000});
        if (refreshing) pending.complete(feed(true));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'DM changes retain approvals and group only addressed posts after hiding',
    (tester) async {
      NostrEvent event(String id, {bool addressed = false}) => NostrEvent(
        id: id,
        kind: id == 'approval' ? 46010 : 9,
        pubkey: author,
        content: id,
        createdAt: 101,
        sig: '',
        tags: [
          if (id != 'approval') ['h', manualDm.id],
          if (addressed) ['p', 'reader'],
        ],
      );
      final approval = event('approval', addressed: true);
      final relay = _ReactionRelay()
        ..activityResponse = Future.value([approval]);
      await _openHome(
        tester,
        relay: relay,
        relayUrl: 'wss://one.example.org',
        historyReady: false,
        useLiveRows: true,
        page: Consumer(
          builder: (context, ref, _) =>
              Text('Badge ${ref.watch(attentionBadgeProvider)}'),
        ),
      );
      final scope = ProviderScope.containerOf(
        tester.element(find.text('Badge 2')),
      );
      final directory = scope.read(channelsProvider.notifier) as _Channels;
      final visible = [...scope.read(channelsProvider).requireValue, manualDm];
      for (final (hide, addressed) in [
        (false, false),
        (true, false),
        (true, true),
      ]) {
        final pending = Completer<List<NostrEvent>>();
        relay.activityResponse = pending.future;
        directory.hiddenDmIds = const {};
        directory.loaded(visible);
        await tester.pump();
        expect(scope.read(activityProvider).isLoading, isTrue);
        expect(scope.read(attentionBadgeProvider), 2);
        expect(scope.read(catchUpCountProvider), 2);
        pending.complete([
          approval,
          event('plain-1'),
          event('plain-2'),
          if (addressed) event('mention-1', addressed: true),
          if (addressed) event('mention-2', addressed: true),
        ]);
        await tester.pumpAndSettle();
        expect(scope.read(attentionBadgeProvider), 3);

        final hidden = Completer<List<NostrEvent>>();
        relay.activityResponse = hidden.future;

        directory.hiddenDmIds = hide ? {manualDm.id} : const {};
        directory.loaded(visible.where((c) => !c.isDm).toList());
        await tester.pump();
        expect(scope.read(activityProvider).isRefreshing, isTrue);
        expect(scope.read(attentionBadgeProvider), addressed ? 3 : 2);
        final dm = scope
            .read(inboxItemsProvider)
            .where((row) => row.item.channelId == manualDm.id);
        if (addressed) {
          expect(
            dm.single.groupItems.map((e) => e.id),
            unorderedEquals(['mention-1', 'mention-2']),
          );
        } else if (hide) {
          expect(dm, isEmpty);
        }
        if (addressed) {
          hidden.complete([approval]);
        } else {
          // Fall back to separate queries and leave one source incomplete.
          relay.failAgentHistory = true;
          relay.parentEvents.add(approval);
          hidden.completeError(StateError('Batch unavailable'));
        }
        await tester.pumpAndSettle();
        expect(scope.read(activityProvider).requireValue.complete, addressed);
        expect(scope.read(attentionBadgeProvider), 2);
      }

      // A second DM-list update during a relay switch must not restore the old approval.
      final next = Completer<List<NostrEvent>>();
      relay.activityResponse = next.future;
      scope
          .read(relayConfigProvider.notifier)
          .update(baseUrl: 'wss://two.example.org');
      await tester.pump();
      expect(scope.read(attentionBadgeProvider), 1);
      directory.hiddenDmIds = const {};
      directory.loaded(visible);
      await tester.pump();
      expect(scope.read(attentionBadgeProvider), 1);
      next.complete([]);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('reconnect keeps cards and badge until a community change', (
    tester,
  ) async {
    final response = HomeFeedResponse(
      mentions: [],
      needsAction: [],
      activity: [],
      agentActivity: [],
    );
    final pending = Completer<HomeFeedResponse>();
    var reload = false;
    await _openHome(
      tester,
      relayUrl: 'wss://one.example.org',
      historyReady: false,
      activityLoad: () async => reload ? pending.future : response,
      observedRows: const [],
      page: Consumer(
        builder: (context, ref, _) =>
            Text('Badge ${ref.watch(attentionBadgeProvider)}'),
      ),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.text('Badge 3')),
    );
    final directory = scope.read(channelsProvider.notifier) as _Channels;
    final channels = scope.read(channelsProvider).requireValue;
    final cards = scope.listen(catchUpFeedProvider, (_, _) {});
    addTearDown(cards.close);
    final before = cards.read().map((entry) => entry.id).toList();
    expect(before, hasLength(3));

    // Reconnecting refreshes Activity without changing the relay.
    reload = true;
    scope.invalidate(activityProvider);
    await tester.pump();
    expect(scope.read(activityProvider).isRefreshing, isTrue);
    expect(scope.read(attentionBadgeProvider), 3);
    expect(scope.read(catchUpCountProvider), 3);
    expect(cards.read().map((entry) => entry.id), before);

    directory.reload();
    await tester.pump();
    expect(scope.read(attentionBadgeProvider), isNull);
    scope
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'wss://two.example.org');
    directory.loaded(channels);
    await tester.pump();
    expect(scope.read(activityProvider).isReloading, isTrue);
    expect(scope.read(attentionBadgeProvider), 1);
    expect(scope.read(catchUpCountProvider), 1);
    expect(cards.read().single.section, 'Solo');
    pending.complete(response);
    await tester.pumpAndSettle();
    expect(scope.read(attentionBadgeProvider), 3);
  });

  testWidgets(
    'partial counts publish all known updates and defer only the clear',
    (tester) async {
      final count = ValueNotifier(4);
      final ready = ValueNotifier(false);
      addTearDown(count.dispose);
      addTearDown(ready.dispose);
      await _openHome(
        tester,
        liveCount: count,
        liveReady: ready,
        page: Consumer(
          builder: (context, ref, _) =>
              Text('Badge ${ref.watch(attentionBadgeProvider)}'),
        ),
      );
      expect(find.text('Badge 4'), findsOneWidget);
      count.value = 0;
      await tester.pumpAndSettle();
      expect(find.text('Badge null'), findsOneWidget);
      ready.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Badge 0'), findsOneWidget);
    },
  );

  testWidgets('badge skips hidden DM presentation after a profile update', (
    tester,
  ) async {
    await _openHome(
      tester,
      includeDm: true,
      page: Consumer(
        builder: (context, ref, _) =>
            Text('Badge ${ref.watch(attentionBadgeProvider)}'),
      ),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.text('Badge 5')),
    );
    expect(scope.exists(catchUpFeedProvider), isFalse);
    final directory = scope.read(channelsProvider.notifier) as _Channels;
    expect(directory.dmWindowReads, 0);
    scope.invalidate(inboxItemsProvider);
    scope.invalidate(observedInboxItemsProvider);
    await tester.pumpAndSettle();
    expect(scope.read(attentionBadgeProvider), 5);
    expect(directory.dmWindowReads, 0);
    final reads = scope.read(readStateProvider.notifier) as _Reads;
    reads.markContextRead(activityContextKey('Walkthrough prep'), 100);
    expect(scope.read(attentionBadgeProvider), 4);
    final scans = directory.soloWindowReads;
    reads.markContextRead('unrelated', 101);
    scope.invalidate(observedInboxItemsProvider);
    scope.invalidate(inboxItemsProvider);
    await tester.pumpAndSettle();
    expect(scope.read(attentionBadgeProvider), 4);
    expect(directory.soloWindowReads, scans);
    directory.deliver(
      const ObservedUnreadEvent(
        id: 'fresh',
        createdAt: 102,
        rootId: null,
        highPriority: false,
        countsTowardBadge: false,
        channelCatchUp: true,
        recapEvent: NostrEvent(
          id: 'fresh',
          pubkey: author,
          createdAt: 102,
          kind: 9,
          tags: [],
          content: 'New message',
          sig: '',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(scope.read(attentionBadgeProvider), 5);
    final subscription = scope.listen(attentionGroupsProvider, (_, _) {});
    addTearDown(subscription.close);
    expect(subscription.read(), hasLength(5));
    scope.invalidate(userCacheProvider);
    await tester.pumpAndSettle();
    expect(find.text('Badge 5'), findsOneWidget);
    expect(scope.exists(catchUpFeedProvider), isFalse);
  });

  testWidgets('cached reply stays a mention without a live copy', (
    tester,
  ) async {
    await _openHome(
      tester,
      inbox: buildInboxItems([
        FeedItem(
          id: 'reply',
          kind: 9,
          pubkey: author,
          content: 'Mentioned in a reply',
          createdAt: 100,
          channelId: 'mobile',
          channelName: 'mobile',
          tags: const [
            ['e', root, '', 'reply'],
          ],
          category: 'mention',
        ),
      ]),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
    );
    final reply = scope
        .read(catchUpFeedProvider)
        .firstWhere((e) => e.messageId == 'reply');
    final cached = ProviderContainer(
      overrides: [
        homeCachedFeedProvider.overrideWithValue([reply]),
        activityProvider.overrideWithBuild(
          (ref, notifier) => Completer<HomeFeedResponse>().future,
        ),
        observedInboxItemsProvider.overrideWithValue([]),
        catchUpCountReadyProvider.overrideWithValue(false),
        inboxItemsProvider.overrideWithValue([]),
      ],
    );
    addTearDown(cached.dispose);
    expect(reply.channelMessages, isNotEmpty);
    expect(
      cached
          .listen(attentionGroupsProvider, (_, _) {})
          .read()!
          .single
          .events
          .single
          .category,
      'mention',
    );
    await tester.pump();
  });

  _reviewRegressionTests();
  _wesRegressionTests();
  _threadLoopTests();
  testWidgets('with animations disabled, revealed cards accept taps', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final ready = ValueNotifier(false);
    addTearDown(ready.dispose);
    await tester.binding.setSurfaceSize(const Size(500, 6000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openHome(
      tester,
      includeDm: true,
      viewer: root,
      liveReady: ready,
      settle: false,
    );
    await tester.pump();
    ready.value = true;
    await tester.pump();
    await tester.pumpAndSettle();
    // AnimatedSize asserts on a zero duration under disabled animations,
    // as it does on main.
    tester.takeException();
    expect(find.byKey(const ValueKey('source:DM')).hitTestable(), findsWidgets);
  });

  testWidgets(
    'Home counts top-level and threaded DMs once and shows their conversation layouts',
    (tester) async {
      final ready = ValueNotifier(false);
      addTearDown(ready.dispose);
      await tester.binding.setSurfaceSize(const Size(500, 6000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _openHome(
        tester,
        includeDm: true,
        viewer: root,
        liveReady: ready,
        settle: false,
      );
      await tester.pump();
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(CatchUpPage)),
      );
      await scope.read(authProvider.future);
      expect(scope.read(catchUpCountReadyProvider), isFalse);
      expect(scope.read(attentionBadgeProvider), 5);
      expect(scope.read(catchUpCountProvider), 5);
      expect(find.byKey(const ValueKey('source:DM')), findsNothing);
      expect(find.text('Update in DM'), findsNothing);
      expect(find.byType(SkeletonShimmer), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('Collecting your updates')),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('Checking your mentions')),
        findsOneWidget,
      );
      expect(find.textContaining('Hey'), findsNothing);
      expect(find.text('You have'), findsNothing);
      final loader = find.byType(SkeletonShimmer).first;
      final origin = tester.getTopLeft(loader);
      ready.value = true;
      await tester.pump();
      expect(tester.getTopLeft(loader), origin);
      expect(
        find.byKey(const ValueKey('source:DM')).hitTestable(),
        findsNothing,
      );
      await tester.pump(); // First tick after the ready layout.
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(SkeletonShimmer), findsWidgets);
      expect(find.byKey(const ValueKey('source:DM')), findsOneWidget);
      final cards = tester.widget<SliverFadeTransition>(
        find.byType(SliverFadeTransition).first,
      );
      expect(cards.opacity.value, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(SkeletonShimmer), findsNothing);
      expect(find.textContaining('Hey'), findsNothing);
      expect(find.text('You have'), findsOneWidget);
      expect(find.byKey(const ValueKey('source:DM')), findsOneWidget);
      expect(scope.read(attentionBadgeProvider), 5);
      expect(scope.read(attentionGroupsProvider), hasLength(5));
      expect(find.text('5 updates.'), findsOneWidget);
      final top = find.byKey(const ValueKey('source:DM'));
      final thread = find.byKey(const ValueKey('dm-thread:DM:$root'));
      for (final card in [top, thread]) {
        await tester.scrollUntilVisible(
          card,
          280,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.descendant(
            of: card,
            matching: find.text(
              card == thread ? 'Thread in DM with Honey' : 'DM with Honey',
            ),
          ),
          findsOneWidget,
        );
      }
      final heading = find.descendant(
        of: top,
        matching: find.text('DM with Honey'),
      );
      final avatar = find.descendant(
        of: top,
        matching: find.byType(AvatarImage),
      );
      expect(
        find.descendant(of: top, matching: find.byType(Card)),
        findsOneWidget,
      );
      expect(
        tester.getBottomLeft(heading).dy,
        lessThan(tester.getTopLeft(avatar).dy),
      );
      expect(tester.widget<Text>(heading).style?.fontSize, 16);
      final earlier = find.descendant(
        of: top,
        matching: find.text('Earlier DM message'),
      );
      final latest = find.descendant(
        of: top,
        matching: find.text('Update in DM'),
      );
      expect(
        tester.getTopLeft(earlier).dy,
        lessThan(tester.getTopLeft(latest).dy),
      );
      expect(
        find.descendant(of: top, matching: find.byType(AvatarImage)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: top, matching: find.byType(MessageAuthorMeta)),
        findsNothing,
      );
      expect(
        find.descendant(of: thread, matching: find.text('Here is my reply')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: thread,
          matching: find.text('Which shot should we keep?'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('empty Home shows the desktop meditation and caption', (
    tester,
  ) async {
    Widget home({required bool visible}) => ProviderScope(
      overrides: [
        myPubkeyProvider.overrideWithValue('reader'),
        userCacheProvider.overrideWith(_Profiles.new),
        catchUpFeedProvider.overrideWithValue(const []),
        catchUpCountProvider.overrideWithValue(0),
        catchUpCountReadyProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        // As HomePage hides it: another tab selected in an IndexedStack.
        home: IndexedStack(
          index: visible ? 0 : 1,
          children: [
            CatchUpPage(visible: visible),
            const SizedBox(),
          ],
        ),
      ),
    );
    await tester.pumpWidget(home(visible: true));
    expect(find.text('You have'), findsNothing);
    final art = find.image(
      const AssetImage('assets/images/inbox-meditation.webp'),
    );
    expect(
      tester.getCenter(art).dy,
      closeTo(tester.getCenter(find.byType(CustomScrollView)).dy, 1),
    );
    expect(find.text('You’re all caught up.'), findsOneWidget);
    expect(
      find.text('If anything needs you, it’ll show up here.'),
      findsOneWidget,
    );
    expect(
      find.image(const AssetImage('assets/images/inbox-meditation.webp')),
      findsOneWidget,
    );
    expect(TickerMode.valuesOf(tester.element(art)).enabled, isTrue);

    // The animated art stops while another tab is showing.
    await tester.pumpWidget(home(visible: false));
    final hiddenArt = find.image(
      const AssetImage('assets/images/inbox-meditation.webp'),
      skipOffstage: false,
    );
    expect(TickerMode.valuesOf(tester.element(hiddenArt)).enabled, isFalse);
  });

  testWidgets(
    'open Duo keeps the caught-up headline inside the greeting clip',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(951, 669);
      tester.view.viewPadding = const FakeViewPadding(right: 76);
      tester.view.padding = const FakeViewPadding(right: 76);
      addTearDown(tester.view.reset);
      final feed = ValueNotifier<List<CatchUpEntry>>([]);
      final count = ValueNotifier(0);
      addTearDown(feed.dispose);
      addTearDown(count.dispose);
      await _openHome(
        tester,
        liveFeed: feed,
        liveCount: count,
        page: const CatchUpPage(fullWidth: true),
      );
      final title = find.text('You’re all caught up.');
      final introClip = find
          .ancestor(of: title, matching: find.byType(ClipRect))
          .first;
      expect(
        tester.getRect(introClip).bottom - tester.getRect(title).bottom,
        greaterThanOrEqualTo(8),
      );
      expect(
        tester.getRect(title).bottom,
        lessThan(
          tester
              .getRect(
                find.image(
                  const AssetImage('assets/images/inbox-meditation.webp'),
                ),
              )
              .top,
        ),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Home keeps its cards and scroll when readiness drops after the reveal',
    (tester) async {
      final ready = ValueNotifier(true);
      addTearDown(ready.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _openHome(
        tester,
        includeDm: true,
        extraChannel: true,
        viewer: root,
        liveReady: ready,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CatchUpPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      position.jumpTo(300);
      await tester.pumpAndSettle();
      final extent = position.maxScrollExtent;

      ready.value = false;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SkeletonShimmer), findsNothing);
      expect(position.maxScrollExtent, extent);
      expect(position.pixels, 300);

      ready.value = true;
      await tester.pumpAndSettle();
      expect(position.pixels, 300);
    },
  );

  testWidgets(
    'pending feed cycles loading phrases until the greeting is ready',
    (tester) async {
      final ready = ValueNotifier(false);
      addTearDown(ready.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            myPubkeyProvider.overrideWithValue('reader'),
            relaySessionProvider.overrideWith(_ConnectingRelay.new),
            userCacheProvider.overrideWith(_Profiles.new),
            catchUpFeedProvider.overrideWithValue(const []),
            catchUpCountProvider.overrideWithValue(4),
            catchUpIncompleteProvider.overrideWithValue(false),
            catchUpCountReadyProvider.overrideWith((ref) {
              ready.addListener(ref.invalidateSelf);
              ref.onDispose(() => ready.removeListener(ref.invalidateSelf));
              return ready.value;
            }),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const CatchUpPage(),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('You have'), findsNothing);
      expect(find.byType(Divider), findsNothing);
      expect(find.byType(FlappingBee), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('Checking your mentions')),
        findsOneWidget,
      );
      ready.value = true;
      await tester.pump();

      expect(find.text('4 updates.'), findsNothing);
      await tester.pump();
      expect(find.text('4 updates.'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        find.byKey(const ValueKey('Checking your mentions')),
        findsOneWidget,
      );
      final reveal = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.text('You have'),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(reveal.opacity.value, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 360));
      expect(
        find.byKey(const ValueKey('Checking your mentions')),
        findsNothing,
      );
      expect(find.text('You have'), findsOneWidget);
      expect(find.byType(FlappingBee), findsNothing);

      ready.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('Pulling on threads')), findsOneWidget);
      expect(find.byType(FlappingBee), findsNothing);
      ready.value = true;
      await tester.pump();
      expect(find.byType(FlappingBee), findsNothing);
    },
  );

  testWidgets('live update count rolls changed digits in either direction', (
    tester,
  ) async {
    final count = ValueNotifier(12);
    await _openHome(tester, liveCount: count);
    for (final next in [13, 12]) {
      count.value = next;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final incoming = find
          .ancestor(
            of: find.text(next == 13 ? '3' : '2'),
            matching: find.byType(FractionalTranslation),
          )
          .first;
      final dy = tester.widget<FractionalTranslation>(incoming).translation.dy;
      expect(dy, next == 13 ? greaterThan(0) : lessThan(0));
      await tester.pumpAndSettle();
      expect(find.text('$next updates.'), findsOneWidget);
    }
  });

  testWidgets('A long Home card expands and collapses in place', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(500, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openHome(
      tester,
      viewer: author,
      mentionBody: List.filled(90, 'Long message line').join('\n'),
    );
    final more = find.text('See more');
    expect(more, findsOneWidget);
    final card = find.byKey(const ValueKey('mention'));
    final cardElement = tester.element(card);
    final limit = MediaQuery.sizeOf(cardElement).height / 3;
    final collapsedHeight = tester.getSize(card).height;
    final fade = find
        .ancestor(
          of: more,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).gradient != null,
          ),
        )
        .first;
    expect(tester.getSize(fade).height, 96);
    final preview = find.ancestor(of: more, matching: find.byType(Stack)).first;
    expect(tester.getSize(preview).height, closeTo(limit, 1));
    expect(tester.getBottomLeft(preview).dy - tester.getBottomLeft(more).dy, 8);
    final reply = find.descendant(of: card, matching: find.text('Reply'));
    final emoji = find.descendant(
      of: card,
      matching: find.byTooltip('React with emoji'),
    );
    expect(
      tester.getTopLeft(reply).dy,
      greaterThan(tester.getBottomLeft(more).dy),
    );
    expect(
      tester.getTopLeft(emoji).dy,
      greaterThan(tester.getBottomLeft(more).dy),
    );
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(cardElement.size!.height, greaterThan(collapsedHeight));
    final less = find.text('Show less');
    final expandedPreview = find
        .ancestor(of: less, matching: find.byType(Stack))
        .first;
    expect(
      tester.getBottomLeft(expandedPreview).dy - tester.getBottomLeft(less).dy,
      8,
    );
    await Scrollable.ensureVisible(tester.element(less), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(less);
    await tester.pumpAndSettle();
    expect(less, findsNothing);
    expect(more, findsOneWidget);
    expect(cardElement.size!.height, collapsedHeight);
    expect(find.byType(CatchUpPage), findsOneWidget);
  });

  testWidgets('mention card renders emphasis and a signed mention chip', (
    tester,
  ) async {
    await _openHome(
      tester,
      viewer: author,
      mentionBody: '**Review** with @Honey',
    );
    final card = find.byKey(const ValueKey('mention'));
    expect(card, findsOneWidget);
    final pill = tester.widget<MessageMentionPill>(
      find.byType(MessageMentionPill),
    );
    final title = find.descendant(
      of: card,
      matching: find.text('Honey mentioned you in'),
    );
    final channel = find.descendant(of: card, matching: find.text('#mobile'));
    expect(tester.widget<Text>(title).style?.fontSize, 16);
    expect(tester.widget<Text>(title).style?.fontWeight, FontWeight.w600);
    expect(
      tester.widget<Text>(channel).style,
      tester.widget<Text>(title).style,
    );
    expect(
      tester.getBottomLeft(title).dy,
      lessThanOrEqualTo(tester.getTopLeft(channel).dy),
    );
    expect(
      find.descendant(of: card, matching: find.byType(Card)),
      findsOneWidget,
    );
    expect(pill.pubkey, author);
    expect(pill.label, 'Honey');
    final surface = tester.widget<Container>(
      find
          .descendant(of: find.byWidget(pill), matching: find.byType(Container))
          .first,
    );
    expect(
      (surface.decoration as BoxDecoration).color,
      Colors.black.withValues(alpha: 0.10),
    );
    bool hasEmphasis(InlineSpan span) {
      if (span is! TextSpan) return false;
      return (span.text == 'Review' &&
              (span.style?.fontWeight?.value ?? 0) >= 600) ||
          (span.children?.any(hasEmphasis) ?? false);
    }

    expect(
      tester
          .widgetList<RichText>(
            find.descendant(of: card, matching: find.byType(RichText)),
          )
          .any((text) => hasEmphasis(text.text)),
      isTrue,
    );
  });

  testWidgets(
    'Summary scrolls its toolbar and segments out and back together',
    (tester) async {
      await _openHome(
        tester,
        page: const CatchUpPage(
          headerActions: [Icon(Icons.search)],
          segmentControl: SizedBox(
            height: 64,
            child: Center(child: Text('Segments')),
          ),
        ),
      );
      final search = find.byIcon(Icons.search);
      final segments = find.text('Segments');
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final start = tester.getTopLeft(search);
      final segmentStart = tester.getTopLeft(segments);
      controller.jumpTo(24);
      await tester.pump();
      expect(tester.getTopLeft(search).dy, start.dy - 24);
      expect(tester.getTopLeft(segments).dy, segmentStart.dy - 24);
      controller.jumpTo(200);
      await tester.pump();
      expect(search.hitTestable(), findsNothing);
      expect(segments.hitTestable(), findsNothing);
      controller.jumpTo(0);
      await tester.pump();
      expect(tester.getTopLeft(search), start);
      expect(tester.getTopLeft(segments), segmentStart);
    },
  );

  testWidgets(
    'cards scroll over the greeting beneath the untitled navigation bar',
    (tester) async {
      await _openHome(tester);
      final intro = find.text('3 updates.');
      final card = find.byKey(const ValueKey('mention'));
      final viewport = find.byType(CustomScrollView);
      final top = tester.getTopLeft(viewport).dy;
      expect(top, lessThan(tester.getTopLeft(find.text('You have')).dy));
      final introTop = tester.getTopLeft(intro).dy;
      final cardTop = tester.getTopLeft(card).dy;
      final controller = tester.widget<CustomScrollView>(viewport).controller!;
      expect(find.text('Updates'), findsNothing);
      controller.jumpTo(48);
      await tester.pump();
      final fade = find
          .ancestor(of: intro, matching: find.byType(Opacity))
          .last;
      expect(tester.widget<Opacity>(fade).opacity, closeTo(.76, .001));
      expect(tester.getTopLeft(intro).dy, closeTo(introTop, 2));
      expect(tester.getTopLeft(card).dy, cardTop - 48);
      // The shorter greeting can leave the viewport before the full fade.
      controller.jumpTo(100);
      await tester.pump();
      expect(tester.widget<Opacity>(fade).opacity, .5);
      final scale = find
          .descendant(of: fade, matching: find.byType(Transform))
          .first;
      expect(
        tester.widget<Transform>(scale).transform.entry(0, 0),
        closeTo(.95, .001),
      );
      controller.jumpTo(cardTop - top);
      await tester.pump();
      expect(tester.getTopLeft(card).dy, closeTo(top, 0.1));
      expect(intro.hitTestable(), findsNothing);
      expect(find.text('Updates'), findsNothing);
      controller.jumpTo(controller.offset + 32);
      await tester.pump();
      expect(tester.getTopLeft(viewport).dy, top);
      expect(tester.getTopLeft(card).dy, closeTo(top - 32, 0.1));
      controller.jumpTo(0);
      await tester.pump();
      expect(tester.getTopLeft(intro).dy, introTop);
      expect(find.text('Updates'), findsNothing);
    },
  );

  testWidgets(
    'first live update after a scrolled feed becomes empty uses the normal layout',
    (tester) async {
      await _openHome(tester);
      final entries = ProviderScope.containerOf(
        tester.element(find.byType(CatchUpPage)),
        listen: false,
      ).read(catchUpFeedProvider);
      final feed = ValueNotifier(entries);
      final count = ValueNotifier(entries.length);
      await tester.pumpWidget(const SizedBox());
      await _openHome(tester, liveFeed: feed, liveCount: count);
      final greeting = find.text('You have');
      final initial = tester.getTopLeft(greeting);
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      controller.jumpTo(240);
      await tester.pump();
      feed.value = [entries.first];
      count.value = 1;
      await tester.pumpAndSettle();
      feed.value = [];
      count.value = 0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('1 update.'), findsOneWidget);
      final titleFade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.text('You’re all caught up.'),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      final artFade = tester.widget<Opacity>(
        find
            .ancestor(
              of: find.text('If anything needs you, it’ll show up here.'),
              matching: find.byType(Opacity),
            )
            .first,
      );
      expect(titleFade.opacity.value, inExclusiveRange(0, 1));
      expect(artFade.opacity, closeTo(titleFade.opacity.value, .01));
      await tester.pumpAndSettle();
      feed.value = [entries.first];
      count.value = 1;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(greeting), initial);
      final summary = find.text('1 update.');
      expect(
        tester.getBottomLeft(summary).dy,
        lessThanOrEqualTo(
          tester.getTopLeft(find.byKey(ValueKey(entries.first.id))).dy,
        ),
      );
    },
  );

  testWidgets(
    'a repeat launch waits for current history before revealing a lower count',
    (tester) async {
      await _openHome(tester, viewer: root, includeDm: true);
      expect(find.byKey(const ValueKey('source:DM')), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(const SizedBox());
      final ready = ValueNotifier(false);
      addTearDown(ready.dispose);
      await _openHome(
        tester,
        viewer: root,
        includeDm: true,
        existingPrefs: prefs,
        liveReady: ready,
        liveFeed: ValueNotifier(const []),
        liveCount: ValueNotifier(0),
        settle: false,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('source:DM')), findsNothing);
      expect(find.byType(SkeletonShimmer), findsWidgets);
      ready.value = true;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source:DM')), findsNothing);
      expect(find.text('You’re all caught up.'), findsOneWidget);
    },
  );

  testWidgets('Home restores its scoped cards and reconciles them in place', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final path = Directory.systemTemp.createTempSync('home_snapshot');
    addTearDown(() => path.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final readiness = ValueNotifier(false);
    final incomplete = ValueNotifier(false);
    addTearDown(readiness.dispose);
    addTearDown(incomplete.dispose);
    final io = (await tester.runAsync(() async => Zone.current))!;
    const a = 'https://a.example.org';
    const b = 'https://b.example.org';
    final channels = ChannelListSnapshotStorage(prefs);
    const connectivity = EventChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      connectivity,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    addTearDown(() => messenger.setMockStreamHandler(connectivity, null));

    File fileFor(String relay, {String viewer = root}) => File(
      '${path.path}/home-feed/${HomeFeedSnapshotStorage.key(viewer, relay)}.json',
    );
    Widget homeShell() => HomePage(
      settingsPageBuilder: (_) => const SizedBox(),
      onAgents: (_) {},
      openBestieConversation: (_, _, _) async {},
    );
    Future<void> saveFirstLaunch(String relay, String body) async {
      await tester.pumpWidget(const SizedBox.shrink());
      readiness.value = false;
      final snapshots = _HomeSnapshotWrites(path, io);
      await _openHome(
        tester,
        existingPrefs: prefs,
        relayUrl: relay,
        viewer: root,
        homeSnapshots: snapshots,
        mentionBody: body,
        liveReady: readiness,
        settle: false,
      );
      expect(find.byType(SkeletonShimmer), findsWidgets);
      await tester.pump();
      expect(fileFor(relay).existsSync(), isFalse);
      readiness.value = true;
      await tester.pumpAndSettle();
      expect(find.text('3 updates.'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(CatchUpPage)),
      );
      await channels.write(
        channels.capture(root, relay),
        ChannelListSnapshot(
          channels: [
            for (final channel in container.read(channelsProvider).requireValue)
              channel.toJson(),
          ],
          hiddenDmIds: {},
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => snapshots.written);
      expect(fileFor(relay).existsSync(), isTrue);
    }

    await saveFirstLaunch(a, 'First community mention');
    await saveFirstLaunch(b, 'Second community mention');
    final bChannels = channels.read(root, b)!;
    readiness.value = false;
    final coldStorage = _HomeSnapshotWrites(path, io);
    Future<void> openSaved(
      String relay, {
      String viewer = root,
      _Reads? reads,
      bool restoreChannels = true,
      bool includeDm = false,
      _ReactionRelay? session,
      Widget page = const CatchUpPage(),
      HomeFeedSnapshotStorage? storage,
      List<CatchUpReactionTarget>? auxLoads,
      bool preload = true,
      bool relayParents = false,
    }) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final snapshots = storage ?? coldStorage;
      if (preload) {
        await tester.runAsync(
          () => snapshots.load(snapshots.capture(viewer, relay)),
        );
      }
      await _openHome(
        tester,
        existingPrefs: prefs,
        relayUrl: relay,
        viewer: viewer,
        homeSnapshots: snapshots,
        restoreChannels: restoreChannels,
        includeDm: includeDm,
        reads: reads == null ? null : () => reads,
        relay:
            session ??
            _ReactionRelay(initialStatus: SessionStatus.disconnected),
        liveReady: readiness,
        liveIncomplete: incomplete,
        auxLoads: auxLoads,
        relayParents: relayParents,
        page: page,
        settle: false,
        inbox: inboxRows(
          relay == a ? 'First community mention' : 'Second community mention',
        ),
      );
    }

    await openSaved(a);
    expect(find.text('First community mention'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);
    expect(find.text('3 updates.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(
      find.text('Showing saved updates. They may be out of date.'),
      findsOneWidget,
    );
    expect(find.text('First community mention'), findsOneWidget);
    expect(find.text('Waiting for connection'), findsNothing);
    const incompleteCopy = 'Some updates couldn’t be loaded.';
    incomplete.value = true;
    await tester.pump();
    expect(find.text(incompleteCopy), findsNothing);
    incomplete.value = false;

    const staleNotice = 'Showing saved updates. They may be out of date.';
    final starting = _ReactionRelay(initialStatus: SessionStatus.disconnected);
    await openSaved(b, session: starting);
    expect(find.text('Second community mention'), findsOneWidget);
    expect(find.text('First community mention'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsNothing);
    expect(find.text(staleNotice), findsNothing);
    starting.setStatus(SessionStatus.connecting);
    await tester.pump();
    expect(find.text(staleNotice), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(staleNotice), findsOneWidget);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    final noticeFlags = tester
        .getSemantics(find.text(staleNotice))
        .getSemanticsData()
        .flagsCollection;
    expect(noticeFlags.isLiveRegion, isTrue);
    expect(noticeFlags.isHeader, isFalse);
    semantics.dispose();
    starting.setStatus(SessionStatus.connecting, reconnectAttempt: 1);
    await tester.pump();
    expect(find.text(staleNotice), findsOneWidget);
    starting.setStatus(SessionStatus.connected);
    await tester.pump();
    expect(find.text(staleNotice), findsNothing);
    await openSaved(a);
    expect(find.text('First community mention'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);

    await channels.write(channels.capture(root, b), bChannels);
    final released = Completer<void>();
    final unreadScope = _HomeSnapshotWrites(
      path,
      io,
      beforeLoad: released.future,
    );
    await openSaved(b, storage: unreadScope, preload: false);
    expect(find.byType(SkeletonShimmer), findsWidgets);
    expect(find.text('First community mention'), findsNothing);
    released.complete();
    await tester.runAsync(() => unreadScope.load(unreadScope.capture(root, b)));
    await tester.pumpAndSettle();
    expect(find.text('Second community mention'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);

    final revisedRoot = Directory('${path.path}/revised');
    final revisedCache = Directory('${revisedRoot.path}/home-feed')
      ..createSync(recursive: true);
    fileFor(
      a,
    ).copySync('${revisedCache.path}/${fileFor(a).uri.pathSegments.last}');
    final revisedStore = _HomeSnapshotWrites(revisedRoot, io);
    final deletionRelay = _SnapshotDeletionRelay();
    await openSaved(a, session: deletionRelay, storage: revisedStore);
    final aToken = revisedStore.capture(root, a);
    final originals = revisedStore.read(aToken)!;
    expect(find.text('First community mention'), findsOneWidget);
    await tester.pumpAndSettle();
    deletionRelay.deliverChannelEvent!(
      const NostrEvent(
        id: 'delete-mention',
        pubkey: author,
        kind: EventKind.deletion,
        createdAt: 101,
        tags: [
          ['e', 'mention'],
        ],
        content: '',
        sig: '',
      ),
    );
    await tester.runAsync(() => revisedStore.written);
    await tester.pumpAndSettle();
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Keep the wide shot.'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);
    deletionRelay.deliverChannelEvent!(
      const NostrEvent(
        id: 'edit-reply',
        pubkey: author,
        kind: EventKind.streamMessageEdit,
        createdAt: 102,
        tags: [
          ['h', 'mobile'],
          ['e', 'reply'],
        ],
        content: 'New material',
        sig: '',
      ),
    );
    await tester.runAsync(() => revisedStore.written);
    await tester.pumpAndSettle();
    expect(find.text('Keep the wide shot.'), findsNothing);
    final reopenedRevisions = HomeFeedSnapshotStorage(revisedRoot);
    await openSaved(a, storage: reopenedRevisions);
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Keep the wide shot.'), findsNothing);
    expect(find.text('Update in Walkthrough prep'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);
    await tester.runAsync(() => reopenedRevisions.write(aToken, originals));
    await openSaved(a, storage: HomeFeedSnapshotStorage(revisedRoot));
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Keep the wide shot.'), findsNothing);

    await tester.runAsync(() async {
      await reopenedRevisions.prune(aToken, {
        for (var i = 0; i < 5000; i++) i.toRadixString(16).padLeft(64, '0'),
      });
      await reopenedRevisions.write(aToken, originals);
    });
    final boundedStore = _HomeSnapshotWrites(revisedRoot, io);
    await openSaved(a, storage: boundedStore);
    expect(find.text('Update in Walkthrough prep'), findsOneWidget);
    final revisedFile = File(
      '${revisedCache.path}/${fileFor(a).uri.pathSegments.last}',
    );
    expect(jsonDecode(revisedFile.readAsStringSync())['invalidated'], [
      'mention',
      'reply',
    ]);
    await tester.runAsync(
      () => boundedStore.write(aToken, [
        originals.singleWhere((card) => card.section == 'Solo'),
      ]),
    );
    // The edit record outlives its card, so a returning card stays retired.
    expect(jsonDecode(revisedFile.readAsStringSync())['invalidated'], [
      'mention',
      'reply',
    ]);
    await tester.runAsync(() => boundedStore.write(aToken, originals));
    await openSaved(a, storage: HomeFeedSnapshotStorage(revisedRoot));
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Update in Walkthrough prep'), findsOneWidget);
    final solo = originals.singleWhere((card) => card.section == 'Solo');
    // Cards over the byte budget are dropped, but their edit records stay.
    final overflowStore = HomeFeedSnapshotStorage(revisedRoot);
    await tester.runAsync(
      () => overflowStore.write(overflowStore.capture(root, a), [
        (
          id: 'huge',
          channelId: solo.channelId,
          section: 'Solo',
          source: solo.source,
          primaryId: 'huge',
          threadId: null,
          events: [
            NostrEvent(
              id: 'huge',
              pubkey: author,
              kind: EventKind.streamMessage,
              createdAt: 1,
              tags: const [],
              content: 'x' * maxHomeFeedSnapshotBytes,
              sig: '',
            ),
          ],
          mentionIds: const {},
        ),
      ]),
    );
    var overflowed = jsonDecode(revisedFile.readAsStringSync());
    expect(overflowed['cards'], isEmpty);
    expect(overflowed['invalidated'], ['mention', 'reply']);
    // An edit to a dropped card is still recorded.
    await tester.runAsync(
      () => overflowStore.prune(overflowStore.capture(root, a), {'huge'}),
    );
    overflowed = jsonDecode(revisedFile.readAsStringSync());
    expect(overflowed['invalidated'], ['mention', 'reply', 'huge']);
    final refilled = HomeFeedSnapshotStorage(revisedRoot);
    await tester.runAsync(
      () => refilled.write(refilled.capture(root, a), originals),
    );
    await openSaved(a, storage: HomeFeedSnapshotStorage(revisedRoot));
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Update in Walkthrough prep'), findsOneWidget);
    // At the cap the oldest ids go, not the snapshot. Descending ids tell
    // insertion order from sorted order.
    // Three busy rounds stay under the byte budget but pass the id cap.
    final busy = [
      for (var i = 0; i < 4200; i++)
        NostrEvent(
          id: (4199 - i).toRadixString(16).padLeft(64, '0'),
          pubkey: '',
          kind: EventKind.streamMessage,
          createdAt: 1,
          tags: const [],
          content: '',
          sig: '',
        ),
    ];
    final cappedStore = HomeFeedSnapshotStorage(revisedRoot);
    final cappedToken = cappedStore.capture(root, a);
    await tester.runAsync(() async {
      for (var round = 0; round < 3; round++) {
        final events = busy.sublist(round * 1400, (round + 1) * 1400);
        await cappedStore.write(cappedToken, [
          solo,
          (
            id: 'busy-$round',
            channelId: solo.channelId,
            section: 'Mentions',
            source: solo.source,
            primaryId: events.first.id,
            threadId: null,
            events: events,
            mentionIds: {events.first.id},
          ),
        ]);
        await cappedStore.prune(cappedToken, {
          for (final event in events) event.id,
        });
      }
    });
    final capped = List<String>.from(
      jsonDecode(revisedFile.readAsStringSync())['invalidated'] as List,
    );
    expect(capped, hasLength(4096));
    expect(capped, isNot(contains('mention')));
    expect(capped.last, busy.last.id);
    await openSaved(a, storage: HomeFeedSnapshotStorage(revisedRoot));
    expect(find.text('Update in Walkthrough prep'), findsOneWidget);

    const opener = NostrEvent(
      id: root,
      pubkey: author,
      createdAt: 50,
      kind: EventKind.streamMessage,
      tags: [
        ['h', 'mobile'],
      ],
      content: 'Original opener text',
      sig: '',
    );
    final thread = originals.singleWhere((card) => card.id == 'thread:$root');
    final historyRoot = Directory('${path.path}/history');
    final historyStore = _HomeSnapshotWrites(historyRoot, io);
    await tester.runAsync(
      () => historyStore.write(historyStore.capture(root, a), [
        (
          id: thread.id,
          channelId: thread.channelId,
          section: 'Mentions',
          source: thread.source,
          primaryId: opener.id,
          threadId: null,
          events: [opener, ...thread.events],
          mentionIds: {opener.id},
        ),
      ]),
    );
    final historyRelay = _ReactionRelay(serveThreadWindow: true)
      ..parentEvents.add(opener);
    historyRelay.auxHistory.add(
      const NostrEvent(
        id: 'history-edit',
        pubkey: author,
        kind: EventKind.streamMessageEdit,
        createdAt: 150,
        tags: [
          ['h', 'mobile'],
          ['e', root],
        ],
        content: 'Edited while the app was closed',
        sig: '',
      ),
    );
    await openSaved(
      a,
      session: historyRelay,
      storage: historyStore,
      restoreChannels: false,
      relayParents: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('Original opener text'), findsOneWidget);
    expect(
      historyRelay.queries
          .expand((filters) => filters)
          .where((filter) => filter.extensions['include_summaries'] == true),
      isEmpty,
    );
    incomplete.value = true;
    await tester.pumpAndSettle();
    await tester.runAsync(() => historyStore.written);
    expect(find.text('Edited while the app was closed'), findsOneWidget);
    expect(
      historyRelay.queries
          .expand((filters) => filters)
          .any(
            (filter) =>
                filter.kinds.contains(EventKind.streamMessageEdit) &&
                (filter.tags['#e']?.contains(root) ?? false),
          ),
      isTrue,
    );
    incomplete.value = false;
    await openSaved(a, storage: HomeFeedSnapshotStorage(historyRoot));
    expect(find.text('Original opener text'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsWidgets);

    final threadRelay = _ReactionRelay(serveThreadWindow: true)
      ..parentEvents.addAll(historyRelay.parentEvents);
    await openSaved(
      a,
      session: threadRelay,
      restoreChannels: false,
      relayParents: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('Keep the wide shot.'), findsOneWidget);
    expect(
      threadRelay.parents.where(
        (filter) => filter.ids?.contains(root) ?? false,
      ),
      isEmpty,
    );
    expect(
      threadRelay.queries
          .expand((filters) => filters)
          .where((filter) => filter.extensions['include_summaries'] == true),
      isEmpty,
    );
    // Take over with live results without waiting for the debounced save.
    incomplete.value = true;
    await tester.pumpAndSettle();
    expect(
      threadRelay.parents.where(
        (filter) => filter.ids?.contains(root) ?? false,
      ),
      isNotEmpty,
    );
    expect(
      threadRelay.queries
          .expand((filters) => filters)
          .where((filter) => filter.extensions['include_summaries'] == true),
      isNotEmpty,
    );
    incomplete.value = false;

    final members = channels.read(root, a)!;
    final memberToken = channels.capture(root, a);
    await channels.write(
      memberToken,
      ChannelListSnapshot(
        channels: [
          for (final channel in members.channels)
            {
              ...channel,
              if (channel['id'] == 'mobile') 'is_member': false,
              if (channel['id'] == 'Walkthrough prep')
                'archived_at': '2026-01-01T00:00:00Z',
            },
        ],
        hiddenDmIds: {},
      ),
    );
    await openSaved(a);
    expect(find.text('You’re all caught up.'), findsNothing);
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Walkthrough prep'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsWidgets);
    await channels.write(memberToken, members);

    // A saved feed without a channel list cannot supply the first frame.
    await channels.remove(root, b);
    await openSaved(b);
    expect(find.byType(SkeletonShimmer), findsWidgets);
    expect(find.text('You’re all caught up.'), findsNothing);
    await channels.write(channels.capture(root, b), bChannels);

    await openSaved(a, viewer: author);
    expect(find.text('First community mention'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsWidgets);

    final localReads = _Reads(
      initial: const ReadStateState(
        isReady: false,
        pubkey: root,
        contexts: {'msg:mention': 99},
        version: 0,
      ),
    );
    final auxLoads = <CatchUpReactionTarget>[];
    await openSaved(
      a,
      reads: localReads,
      restoreChannels: false,
      auxLoads: auxLoads,
    );
    await tester.pumpAndSettle();
    expect(find.text('First community mention'), findsNothing);
    expect(find.text('Keep the wide shot.'), findsOneWidget);
    expect(find.text('2 updates.'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);
    expect(auxLoads, isEmpty);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);

    localReads.apply(
      const ReadStateState(
        isReady: true,
        pubkey: root,
        contexts: {'msg:mention': 99},
        version: 1,
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
    );
    expect(
      container.read(catchUpFeedProvider).map((entry) => entry.message),
      contains('Keep the wide shot.'),
    );
    localReads.apply(
      const ReadStateState(
        isReady: true,
        pubkey: root,
        contexts: {'msg:mention': 99, 'msg:reply': 100},
        version: 2,
      ),
    );
    readiness.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Keep the wide shot.'), findsNothing);
    expect(find.text('1 update.'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);
    expect(tester.state(find.byType(Scrollable).first), same(scroll));
    expect(auxLoads.map((target) => target.messageId), ['Walkthrough prep']);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() => coldStorage.written);

    // An empty saved feed uses the normal first-load view until live sync.
    await tester.runAsync(
      () => coldStorage.write(coldStorage.capture(root, b), []),
    );
    readiness.value = false;
    await openSaved(b);
    expect(find.text('You’re all caught up.'), findsNothing);
    expect(find.text('0 updates.'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(staleNotice), findsNothing);
    expect(find.text(incompleteCopy), findsNothing);
    expect(find.text('You’re all caught up.'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsWidgets);

    final liveRelay = _ReactionRelay(initialStatus: SessionStatus.connecting);
    await openSaved(
      a,
      session: liveRelay,
      restoreChannels: false,
      includeDm: true,
    );
    await tester.pumpAndSettle();
    final live = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
    );
    final liveChannels = live.read(channelsProvider.notifier) as _Channels;
    void receiveDm(String id, int at, String message) {
      liveChannels.deliver(
        ObservedUnreadEvent(
          id: id,
          createdAt: at,
          rootId: null,
          highPriority: true,
          countsTowardBadge: true,
          recapEvent: NostrEvent(
            id: id,
            pubkey: author,
            createdAt: at,
            kind: EventKind.streamMessage,
            tags: const [
              ['h', 'DM'],
            ],
            content: message,
            sig: '',
          ),
        ),
      );
    }

    final diskBeforePartial = fileFor(a).readAsStringSync();
    liveRelay.setStatus(SessionStatus.connected);
    incomplete.value = true;
    receiveDm('partial-dm', 111, 'DM received during partial sync');
    await tester.pumpAndSettle();
    expect(find.text('DM received during partial sync'), findsOneWidget);
    expect(find.text(incompleteCopy), findsOneWidget);
    expect(find.text('You have'), findsNothing);
    expect(fileFor(a).readAsStringSync(), diskBeforePartial);

    liveRelay.setStatus(SessionStatus.reconnecting);
    await tester.pumpAndSettle();
    expect(find.text('DM received during partial sync'), findsOneWidget);
    expect(find.byType(SkeletonShimmer), findsNothing);

    liveRelay.setStatus(SessionStatus.connected);
    incomplete.value = false;
    readiness.value = true;
    await tester.pumpAndSettle();
    await tester.runAsync(() => coldStorage.written);
    readiness.value = false;
    liveRelay.setStatus(SessionStatus.reconnecting);
    receiveDm('last-live-dm', 112, 'DM from the last live batch');
    await tester.pumpAndSettle();
    expect(find.text('DM from the last live batch'), findsOneWidget);
    expect(find.text(staleNotice), findsNothing);
    expect(find.byType(SkeletonShimmer), findsNothing);

    final homeReads = _Reads(
      initial: const ReadStateState(
        isReady: true,
        pubkey: root,
        contexts: {'mobile': 110, 'Walkthrough prep': 110},
        version: 0,
      ),
    );
    await openSaved(
      b,
      reads: homeReads,
      restoreChannels: false,
      page: homeShell(),
    );
    readiness.value = true;
    await tester.pumpAndSettle();
    expect(find.text('You’re all caught up.'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() => coldStorage.written);
    final empty = fileFor(b).readAsStringSync();
    final hiddenChannels =
        ProviderScope.containerOf(
              tester.element(find.byType(HomePage)),
            ).read(channelsProvider.notifier)
            as _Channels;
    tester
        .widget<MessagesNavigationBar>(find.byType(MessagesNavigationBar))
        .selectTab(MobileTab.messages);
    await tester.pumpAndSettle();
    const hiddenBody = 'Delivered while Home was hidden';
    hiddenChannels.deliver(
      const ObservedUnreadEvent(
        id: 'hidden-post',
        createdAt: 120,
        rootId: null,
        highPriority: false,
        countsTowardBadge: false,
        channelCatchUp: true,
        recapEvent: NostrEvent(
          id: 'hidden-post',
          pubkey: author,
          kind: EventKind.streamMessage,
          createdAt: 120,
          tags: [
            ['h', 'Walkthrough prep'],
          ],
          content: hiddenBody,
          sig: '',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(fileFor(b).readAsStringSync(), empty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.runAsync(() => coldStorage.written);
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(fileFor(b).readAsStringSync(), contains(hiddenBody));
    readiness.value = false;
    await openSaved(b, storage: HomeFeedSnapshotStorage(path));
    await tester.pumpAndSettle();
    expect(find.text(hiddenBody), findsOneWidget);
    expect(find.text('You’re all caught up.'), findsNothing);
    expect(find.byType(SkeletonShimmer), findsNothing);

    await tester.runAsync(() async {
      final reopened = HomeFeedSnapshotStorage(path);
      const invalid = 'https://invalid.example.org';
      const oversized = 'https://oversized.example.org';
      fileFor(invalid).writeAsStringSync('{invalid');
      fileFor(
        oversized,
      ).writeAsStringSync('x' * (maxHomeFeedSnapshotBytes + 1));
      for (final relay in [invalid, oversized]) {
        final token = reopened.capture(root, relay);
        await reopened.load(token);
        expect(reopened.read(token), isNull);
      }
      // A subsequent write completes after discarding both bad files.
      await reopened.write(
        reopened.capture(root, 'https://probe.example.org'),
        [],
      );
      expect([
        fileFor(invalid).existsSync(),
        fileFor(oversized).existsSync(),
      ], everyElement(isFalse));
    });
  });

  testWidgets(
    'badge and Summary include Activity-only rows and manual channels once',
    (tester) async {
      final reads = _Reads(
        initial: const ReadStateState(
          isReady: true,
          pubkey: 'reader',
          contexts: {},
          version: 1,
          forcedUnreadContexts: {'design': 'design', 'mobile': 'mobile'},
        ),
      );
      await _openHome(
        tester,
        includeDm: true,
        extraChannel: true,
        viewer: root,
        reads: () => reads,
        inbox: [
          ...inboxRows('Which frame?'),
          ...buildInboxItems([
            for (final kind in ['needs_action', 'agent_activity'])
              FeedItem(
                id: kind,
                kind: 43004,
                pubkey: author,
                content: kind,
                createdAt: 101,
                channelId: kind == 'needs_action' ? null : 'mobile',
                channelName: '',
                tags: const [],
                category: kind,
              ),
          ]),
        ],
      );
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(CatchUpPage)),
      );
      expect(scope.read(attentionBadgeProvider), 8);
      expect(scope.read(catchUpCountProvider), 8);
      expect(scope.read(manualInboxChannelsProvider).single.id, 'design');
      expect(scope.read(attentionGroupsProvider), hasLength(5));
      expect(scope.read(catchUpFeedProvider), hasLength(5));
    },
  );

  testWidgets('ordinary unread channel posts stay off Home', (tester) async {
    await _openHome(tester, extraChannel: true);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
    );
    final groups = container.read(attentionGroupsProvider)!;
    expect(groups, hasLength(3));
    final solo = groups
        .singleWhere(
          (group) => group.events.first.channelId == 'Walkthrough prep',
        )
        .events;
    expect(
      inboxTypeLabel(
        buildInboxItems(solo).single,
        channelName: solo.single.channelName,
        isDm: false,
        senderLabel: 'Scout',
      ),
      (text: 'Solo update in', channelLabel: 'Walkthrough prep'),
    );
    expect(container.read(attentionDotProvider), isTrue);
    expect(container.read(catchUpCountProvider), 3);
    expect(container.read(attentionBadgeProvider), 3);
    expect(
      container.read(catchUpFeedProvider).map((entry) => entry.section),
      unorderedEquals(['Mentions', 'Solo', 'Thread replies']),
    );
  });

  testWidgets('a new card above a scrolled feed leaves the screen still', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    FeedItem mention(int n) => FeedItem(
      id: 'mention-$n',
      kind: 9,
      pubkey: author,
      content: 'Mention number $n',
      createdAt: 100 + n,
      channelId: 'mobile',
      channelName: 'mobile',
      tags: const [],
      category: 'mention',
    );
    final live = ValueNotifier(
      buildInboxItems([for (var n = 0; n < 10; n++) mention(n)]),
    );
    addTearDown(live.dispose);
    await _openHome(tester, liveInbox: live);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    final shown = [
      for (var n = 0; n < 10; n++)
        if (find.text('Mention number $n').hitTestable().evaluate().isNotEmpty)
          find.text('Mention number $n'),
    ];
    expect(shown, isNotEmpty);
    final before = [for (final card in shown) tester.getTopLeft(card)];

    // Two arrive at once, then one more: each lands above the screen.
    for (final batch in [
      [10, 11],
      [12],
    ]) {
      live.value = buildInboxItems([
        for (final n in batch) mention(n),
        ...live.value.map((row) => row.item),
      ]);
      await tester.pump();
      expect(
        [for (final card in shown) tester.getTopLeft(card)],
        before,
        reason: 'the cards on screen do not move in the frame it arrives',
      );
      await tester.pumpAndSettle();
      expect([for (final card in shown) tester.getTopLeft(card)], before);
    }
    expect(find.text('Mention number 12'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling back after a change above follows the finger', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    FeedItem mention(int n) => FeedItem(
      id: 'mention-$n',
      kind: 9,
      pubkey: author,
      content: 'Mention number $n${n == 9 ? '\nLine' * 19 : ''}',
      createdAt: 100 + n,
      channelId: 'mobile',
      channelName: 'mobile',
      tags: const [],
      category: 'mention',
    );
    final live = ValueNotifier(
      buildInboxItems([for (var n = 0; n < 10; n++) mention(n)]),
    );
    addTearDown(live.dispose);
    await _openHome(tester, liveInbox: live);
    final feed = find.byType(CustomScrollView).first;
    await tester.drag(feed, const Offset(0, -1450));
    await tester.pumpAndSettle();
    // A short card replaces the tall first card, so the list's estimate of
    // the cards above the screen is off until they lay out again.
    live.value = buildInboxItems([
      mention(10),
      ...live.value.map((row) => row.item),
    ]);
    await tester.pumpAndSettle();

    final screen = tester.getRect(feed);
    Map<int, double> onScreen() => {
      for (var n = 0; n <= 10; n++)
        if (find.byKey(ValueKey(('card', 'mention-$n'))).evaluate().isNotEmpty)
          n: tester.getTopLeft(find.byKey(ValueKey(('card', 'mention-$n')))).dy,
    }..removeWhere((_, y) => y < screen.top || y > screen.bottom);

    final gesture = await tester.startGesture(screen.center);
    addTearDown(gesture.removePointer);
    // Get past the touch slop before measuring.
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    for (var step = 0; step < 12; step++) {
      final before = onScreen();
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 16));
      final after = onScreen();
      for (final MapEntry(key: n, value: y) in before.entries) {
        if (after[n] case final moved?) {
          expect(
            moved - y,
            moreOrLessEquals(40, epsilon: 0.5),
            reason: 'mention $n at step $step moves with the finger',
          );
        }
      }
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // Each case re-sorts the card across the top edge, given as offsets from
  // that card and how much newer each reply is than the next newer card.
  for (final (name, replies) in [
    ('a reply that re-sorts the top card', [(0, 5)]),
    (
      'replies that re-sort the top card and the one after it',
      [(0, 5), (-1, 4)],
    ),
    (
      'replies to the top card and cards on both sides',
      [(2, 28), (1, 27), (0, 26), (-1, 25)],
    ),
  ]) {
    testWidgets('$name does not scroll the feed', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      String rootId(int n) => n.toRadixString(16).padLeft(64, 'c');
      FeedItem reply(int n, {int? at, bool later = false}) => FeedItem(
        id: (n + (later ? 100 : 200)).toRadixString(16).padLeft(64, 'd'),
        kind: 9,
        pubkey: author,
        content: 'Thread number $n ${later ? 'continued' : 'original'}',
        createdAt: at ?? 1000 + n * 10,
        channelId: 'DM',
        channelName: 'DM',
        tags: [
          ['e', rootId(n), '', 'reply'],
        ],
        category: 'activity',
      );
      final initial = [for (var n = 0; n < 12; n++) reply(n)];
      final live = ValueNotifier(buildInboxItems(initial));
      addTearDown(live.dispose);
      await _openHome(
        tester,
        includeDm: true,
        liveInbox: live,
        viewer: root,
        relay: _ReactionRelay(),
        relayParents: true,
        page: HomePage(
          settingsPageBuilder: (_) => const SizedBox(),
          onAgents: (_) {},
          openBestieConversation: (_, _, _) async {},
        ),
      );
      final feed = find
          .descendant(
            of: find.byType(CatchUpPage),
            matching: find.byType(CustomScrollView),
          )
          .first;
      final scroll = tester.widget<CustomScrollView>(feed).controller!;
      scroll.jumpTo(1300);
      await tester.pumpAndSettle();
      final screenTop = tester.getTopLeft(feed).dy;
      Finder card(int n) =>
          find.byKey(ValueKey(('card', 'dm-thread:DM:${rootId(n)}')));
      Map<int, double> positions() => {
        for (var n = 0; n < 12; n++)
          if (card(n).evaluate().isNotEmpty) n: tester.getTopLeft(card(n)).dy,
      };
      // The card across the top edge is the last one that starts above it.
      final top =
          (positions().entries.where((e) => e.value <= screenTop).toList()
                ..sort((a, b) => a.value.compareTo(b.value)))
              .last
              .key;

      // The reply moves that card up past the next newer one. The cards around
      // it stay where they are in the feed, so the feed must not scroll after it.
      live.value = buildInboxItems([
        ...initial,
        for (final (card, newer) in replies)
          reply(top + card, at: 1000 + (top + 1) * 10 + newer, later: true),
      ]);
      await tester.pump();
      expect(scroll.offset, 1300, reason: 'the frame the reply arrives');
      final nextFrame = positions();
      await tester.pumpAndSettle();
      expect(scroll.offset, 1300, reason: 'at rest');
      expect(positions(), nextFrame);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('source view groups mentions, Solo and thread replies', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(500, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pane = ConversationPaneController();
    await _openHome(tester, pane: pane);
    expect(find.text('3 updates.'), findsOneWidget);
    expect(find.text('1 mention'), findsNothing);
    expect(find.text('1 Solo update'), findsNothing);
    await _scrollToCard(tester, 'Solo');
    await tester.pumpAndSettle();
    final swipe = find.byKey(const ValueKey('source:Walkthrough prep'));
    final card = find.descendant(of: swipe, matching: find.byType(Card));
    final earlier = find.descendant(
      of: card,
      matching: find.text('Earlier Walkthrough prep message'),
    );
    final latest = find.descendant(
      of: card,
      matching: find.text('Update in Walkthrough prep'),
    );
    expect(earlier, findsNothing);
    expect(latest, findsOneWidget);
    final reads = ProviderScope.containerOf(tester.element(card));
    final before = tester.getRect(card);
    final drag = await tester.startGesture(before.center);
    await drag.moveBy(const Offset(-25, 0));
    await tester.pump();
    await drag.moveBy(const Offset(-100, 0));
    await tester.pump();
    final indicator = find.descendant(
      of: swipe,
      matching: find.byType(CircularProgressIndicator),
    );
    final initialProgress = tester
        .widget<CircularProgressIndicator>(indicator)
        .value!;
    expect(initialProgress, inExclusiveRange(0, 1));

    final partial = tester.getRect(card);
    await drag.moveBy(const Offset(-90, 0));
    await tester.pump();
    expect(tester.getRect(card).left, lessThan(partial.left));
    expect(
      tester.widget<CircularProgressIndicator>(indicator).value!,
      greaterThan(initialProgress),
    );

    expect(tester.getSize(indicator), const Size.square(44));
    expect(find.text('Mark read'), findsOneWidget);
    await drag.moveBy(const Offset(-260, 0));
    await tester.pump();
    expect(tester.widget<CircularProgressIndicator>(indicator).value, 1);
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      reads
          .read(readStateProvider)
          .effectiveTimestamp(activityContextKey('Walkthrough prep')),
      100,
    );
    expect(reads.read(attentionBadgeProvider), 2);
    expect(reads.read(attentionGroupsProvider), hasLength(2));
    expect(pane.selectedId, isNull);
    expect(find.text('Update in mobile'), findsNothing);
    expect(find.text('Update in Walkthrough prep'), findsNothing);
  });

  for (final (message, id, channel, thread) in [
    (
      'Update in Walkthrough prep',
      'Walkthrough prep',
      'Walkthrough prep',
      null,
    ),
    ('Keep the wide shot.', 'reply', 'mobile', root),
    ('Which frame?', 'mention', 'mobile', null),
    ('Update in DM', 'DM', 'DM', null),
    ('Here is my reply', 'dm-reply', 'DM', root),
  ]) {
    for (final phone in [false, if (thread == null) true]) {
      testWidgets(
        '${phone ? "Card tap" : "Reply"} opens the conversation at $id with composer focus',
        (tester) async {
          if (phone) {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(390, 844);
            addTearDown(tester.view.reset);
          }
          final pane = ConversationPaneController();
          await _openHome(
            tester,
            pane: pane,
            includeDm: channel == 'DM',
            viewer: channel == 'DM' ? root : 'reader',
          );
          final card = find.ancestor(
            of: find.text(message),
            matching: find.byType(Card),
          );
          final reply = phone
              ? find.text(message)
              : find.descendant(of: card, matching: find.text('Reply'));
          await tester.scrollUntilVisible(
            reply,
            260,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(tester.element(reply), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(reply);
          await tester.pumpAndSettle();
          final page =
              pane.detailBuilder!(tester.element(find.byType(CatchUpPage)))
                  as ChannelDetailPage;
          expect(page.initialMessageId, id);
          expect(page.initialThreadRootId, thread);
          expect(page.channel.id, channel);
          expect(page.focusComposer, isTrue);
        },
      );
    }
  }

  for (final forum in [false, true]) {
    testWidgets(
      'Home ${forum ? 'forum reply' : 'thread'} opens with the keyboard on phones',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        await _openHome(
          tester,
          forum: forum,
          timeline: [
            NostrEvent(
              id: root,
              pubkey: author,
              createdAt: 50,
              kind: 9,
              tags: const [
                ['h', 'mobile'],
              ],
              content: 'Thread head',
              sig: '',
            ),
          ],
        );
        final message = find.text('Keep the wide shot.');
        await tester.scrollUntilVisible(
          message,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(tester.element(message), alignment: .5);
        await tester.pumpAndSettle();
        expect(find.text('Reply'), findsNothing);
        await tester.tap(message);
        await tester.pumpAndSettle();
        expect(
          find.byType(forum ? ForumThreadPage : ThreadDetailPage),
          findsOneWidget,
        );
        expect(tester.testTextInput.isVisible, isTrue);
      },
      variant: TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  for (final (name, size, inset) in [
    ('a tablet', const Size(1024, 768), 0.0),
    ('the unfolded Duo', const Size(951, 669), 76.0),
  ]) {
    testWidgets('a plain Home thread tap keeps the keyboard hidden on $name', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.viewPadding = FakeViewPadding(right: inset);
      tester.view.padding = FakeViewPadding(right: inset);
      addTearDown(tester.view.reset);
      await _openHome(
        tester,
        page: CatchUpPage(fullWidth: inset > 0),
        timeline: [
          NostrEvent(
            id: root,
            pubkey: author,
            createdAt: 50,
            kind: 9,
            tags: const [
              ['h', 'mobile'],
            ],
            content: 'Thread head',
            sig: '',
          ),
        ],
      );
      final message = find.text('Keep the wide shot.');
      await tester.scrollUntilVisible(
        message,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(message), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(message);
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('Summary forum mention stays unread until the pane accepts it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final pane = ConversationPaneController()..onOpen = (_, _) => false;
    await _openHome(tester, forum: true, pane: pane);
    final message = find.text('Which frame?');
    await tester.scrollUntilVisible(
      message,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(message), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(message);
    await tester.pumpAndSettle();
    expect(pane.selectedId, isNull);
    expect(message, findsOneWidget);
    pane.onOpen = (_, _) => true;
    await tester.tap(message);
    await tester.pumpAndSettle();
    expect(pane.selectedId, isNotNull);
    expect(find.text('Which frame?'), findsNothing);
  });

  testWidgets('Tapping a phone Summary forum card reads it', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await _openHome(tester, forum: true);
    final message = find.text('Keep the wide shot.');
    await tester.scrollUntilVisible(
      message,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(message), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(message);
    await tester.pumpAndSettle();
    final thread = find.byType(ForumThreadPage);
    expect(thread, findsOneWidget);
    await Navigator.of(tester.element(thread)).maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(CatchUpPage), findsOneWidget);
    expect(find.text('Keep the wide shot.'), findsNothing);
  });

  testWidgets('a portrait Duo thread list starts under its aligned header', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(669, 951);
    tester.view.padding = const FakeViewPadding(top: 82);
    tester.view.viewPadding = const FakeViewPadding(top: 82);
    addTearDown(tester.view.reset);
    await _openHome(
      tester,
      iosMetricsHost: true,
      timeline: [
        NostrEvent(
          id: root,
          pubkey: author,
          createdAt: 50,
          kind: 9,
          tags: const [
            ['h', 'mobile'],
          ],
          content: 'Thread head',
          sig: '',
        ),
      ],
    );
    IosNavigationMetrics.updatePortraitHeader(
      tester.element(find.byType(CatchUpPage)),
      [669, 951, 0, 20, 535, 56],
    );
    await tester.pumpAndSettle();
    final message = find.text('Keep the wide shot.');
    await tester.scrollUntilVisible(
      message,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(message), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(message);
    await tester.pumpAndSettle();
    final thread = find.byType(ThreadDetailPage);
    final list = find.byKey(const ValueKey('thread-message-list'));
    final header = find.descendant(
      of: thread,
      matching: find.byType(FrostedAppBar),
    );
    expect(
      tester.widget<ScrollablePositionedList>(list).padding!.top,
      tester.getSize(header).height,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('rotating the open Duo keeps Home scrolled', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(951, 669);
    tester.view.viewPadding = const FakeViewPadding(right: 76);
    tester.view.padding = tester.view.viewPadding;
    addTearDown(tester.view.reset);
    await _openHome(
      tester,
      timeline: const [],
      page: Builder(
        builder: (context) {
          final size = MediaQuery.sizeOf(context);
          return CatchUpPage(fullWidth: size.width > size.height);
        },
      ),
    );
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CatchUpPage),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position().jumpTo(150);
    await tester.pumpAndSettle();
    // Portrait drops the side strip, so Home leaves the centered column.
    tester.view.physicalSize = const Size(669, 951);
    tester.view.viewPadding = const FakeViewPadding(top: 82, bottom: 34);
    tester.view.padding = tester.view.viewPadding;
    await tester.pumpAndSettle();
    expect(position().maxScrollExtent, greaterThanOrEqualTo(150));
    expect(position().pixels, 150);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Home opens a chat in the same centered Duo column', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(951, 669);
    tester.view.viewPadding = const FakeViewPadding(right: 76);
    tester.view.padding = const FakeViewPadding(right: 76);
    addTearDown(tester.view.reset);
    await _openHome(
      tester,
      page: const CatchUpPage(fullWidth: true),
      timeline: const [],
    );
    final feed = tester.getRect(find.byType(CustomScrollView).first);
    final card = find.ancestor(
      of: find.text('Update in Walkthrough prep'),
      matching: find.byType(Card),
    );
    final reply = find.descendant(of: card, matching: find.text('Reply'));
    await tester.scrollUntilVisible(
      reply,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(reply), alignment: .5);
    await tester.pumpAndSettle();
    final button = tester.widget<TextButton>(
      find.ancestor(of: reply, matching: find.byType(TextButton)).first,
    );
    expect(
      button.style!.backgroundColor!.resolve({}),
      AppTheme.light().colorScheme.surfaceContainerHighest,
    );
    await tester.tap(reply);
    await tester.pump();
    final fade = find.byKey(const ValueKey('conversation-backdrop-fade'));
    double opacity() => tester.widget<Opacity>(fade).opacity;
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(), allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 500));
    final chatPage = find.byType(ChannelDetailPage);
    final chat = tester.getRect(
      find.descendant(of: chatPage, matching: find.byType(ComposeBar)).first,
    );
    expect(
      tester
          .getSize(
            find.descendant(of: chatPage, matching: find.byType(FrostedAppBar)),
          )
          .width,
      951,
    );
    expect(feed.width, 499);
    expect(chat.width, feed.width);
    expect(chat.center.dx, feed.center.dx);
    final back = find.byKey(const ValueKey('duo-toolbar-Back'));
    expect(back, findsOneWidget);
    expect(tester.getCenter(back), const Offset(951 - 76 / 2 - 6, 118 + 22));
    expect(opacity(), 1);
    expect(
      tester
          .widget<ColoredBox>(
            find.descendant(of: fade, matching: find.byType(ColoredBox)),
          )
          .color,
      AppTheme.light().scaffoldBackgroundColor,
    );
    // A thread the chat opens stays in its column, and Back returns to it.
    final column = CenteredConversationRoute.ofFirstPage(
      tester.element(chatPage),
    )!;
    expect(column.popGestureEnabled, isTrue);
    Navigator.of(tester.element(chatPage)).push(
      MaterialPageRoute<void>(builder: (_) => const Text('Follow-up thread')),
    );
    await tester.pumpAndSettle();
    final followUp = find.text('Follow-up thread');
    expect(tester.getCenter(followUp).dx, feed.center.dx);
    expect(
      tester
          .getRect(
            find.ancestor(of: followUp, matching: find.byType(Navigator)).first,
          )
          .width,
      951,
    );
    // System Back closes the column's top page first, and the swipe waits.
    expect(column.popGestureEnabled, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(followUp, findsNothing);
    expect(chatPage, findsOneWidget);
    expect(column.popGestureEnabled, isTrue);
    // Folding keeps the open chat mounted, then Back closes it to Home.
    final chatElement = tester.element(chatPage);
    tester.view.physicalSize = const Size(466, 678);
    await tester.pumpAndSettle();
    expect(tester.element(chatPage), same(chatElement));
    tester.view.physicalSize = const Size(951, 669);
    await tester.pumpAndSettle();
    expect(tester.element(chatPage), same(chatElement));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(), allOf(greaterThan(0), lessThan(1)));
    await tester.pumpAndSettle();
    expect(fade, findsNothing);
    expect(find.byType(CatchUpPage), findsOneWidget);

    // A thread whose root loads late opens only once nothing covers the chat,
    // and replaces the chat so Back returns straight to Home.
    final threadReply = find.descendant(
      of: find.ancestor(
        of: find.text('Keep the wide shot.'),
        matching: find.byType(Card),
      ),
      matching: find.text('Reply'),
    );
    await tester.scrollUntilVisible(
      threadReply,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(threadReply), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(threadReply);
    await tester.pumpAndSettle();
    final app = Navigator.of(tester.element(chatPage), rootNavigator: true);
    app.push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, _, _) => const Center(child: Text('Root cover')),
      ),
    );
    await tester.pumpAndSettle();
    // The covered chat neither reads nor keeps its rail controls.
    expect(back, findsNothing);
    expect(ConversationPaneScope.isActiveOf(tester.element(chatPage)), isFalse);
    (ProviderScope.containerOf(
              tester.element(chatPage),
            ).read(channelMessagesProvider('mobile').notifier)
            as _LoadedTimeline)
        .deliver([
          NostrEvent(
            id: root,
            pubkey: author,
            createdAt: 50,
            kind: 9,
            tags: const [
              ['h', 'mobile'],
            ],
            content: 'Thread head',
            sig: '',
          ),
        ]);
    await tester.pumpAndSettle();
    expect(find.text('Root cover'), findsOneWidget);
    expect(find.byType(ThreadDetailPage), findsNothing);
    app.pop();
    await tester.pumpAndSettle();
    final thread = find.byType(ThreadDetailPage);
    expect(thread, findsOneWidget);
    final header = find.descendant(
      of: thread,
      matching: find.byType(FrostedAppBar),
    );
    expect(tester.getSize(header).width, 951);
    expect(tester.widget<FrostedAppBar>(header).nativePaneSoftEdge, isTrue);
    final editor = find.descendant(
      of: thread,
      matching: find.byType(ComposeBar),
    );
    expect(tester.getSize(editor).width, feed.width);
    expect(tester.getCenter(editor).dx, feed.center.dx);
    expect(tester.testTextInput.isVisible, isTrue);
    // The thread is the chat page's own content: no channel composer remains.
    expect(find.byKey(const ValueKey('channel-composer-dock')), findsNothing);
    await Navigator.of(tester.element(thread)).maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(CatchUpPage), findsOneWidget);
    expect(chatPage, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final (name, features, closesAtOnce) in [
    (
      'disabled animations',
      const FakeAccessibilityFeatures(disableAnimations: true),
      true,
    ),
    // iOS reports Reduce Motion here, without disabling animations.
    (
      'iOS Reduce Motion',
      const FakeAccessibilityFeatures(reduceMotion: true),
      false,
    ),
  ]) {
    testWidgets(
      '$name paints the chat backdrop at once and fades it on close',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue = features;
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  CenteredConversationRoute(builder: (_) => const Text('Chat')),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        );
        final fade = find.byKey(const ValueKey('conversation-backdrop-fade'));
        double opacity() => tester.widget<Opacity>(fade).opacity;
        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('Chat'), findsOneWidget);
        expect(opacity(), 1);
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.text('Chat'))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // Disabled animations close at once; Reduce Motion reveals Home.
        if (closesAtOnce) {
          expect(fade, findsNothing);
        } else {
          expect(opacity(), allOf(greaterThan(0), lessThan(1)));
        }
        await tester.pumpAndSettle();
        expect(find.text('Chat'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('Reply and emoji actions share a height and an eight-point gap', (
    tester,
  ) async {
    await _openHome(tester);
    final card = find.byKey(const ValueKey('source:Walkthrough prep'));
    await tester.scrollUntilVisible(
      card,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    final reply = tester.getRect(
      find.descendant(
        of: card,
        matching: find.widgetWithText(TextButton, 'Reply'),
      ),
    );
    final emoji = tester.getRect(
      find.descendant(of: card, matching: find.byTooltip('React with emoji')),
    );
    expect(emoji.height, reply.height);
    expect(emoji.top, reply.top);
    expect(emoji.left - reply.right, 8);
    expect(reply.height, greaterThanOrEqualTo(48));
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      card,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    final button = find.descendant(
      of: card,
      matching: find.widgetWithText(TextButton, 'Reply'),
    );
    final label = find.descendant(of: button, matching: find.text('Reply'));
    expect(tester.getSize(button).height, greaterThan(reply.height));
    expect(tester.getRect(button).contains(tester.getCenter(label)), isTrue);
  });

  testWidgets(
    'dark Home uses the Messages background and sheet-colored cards',
    (tester) async {
      await _openHome(tester, dark: true);
      final theme = AppTheme.dark();
      final home = find.byType(CatchUpPage);
      final scaffold = tester.widget<Scaffold>(
        find.descendant(of: home, matching: find.byType(Scaffold)).first,
      );
      expect(scaffold.backgroundColor, theme.colorScheme.surface);
      await _scrollToCard(tester, 'Thread replies');
      await tester.pumpAndSettle();
      final cards = tester.widgetList<Card>(
        find.descendant(of: home, matching: find.byType(Card)),
      );
      expect(cards, isNotEmpty);
      for (final card in cards) {
        expect(
          card.color,
          utilitySheetThemeData(theme).scaffoldBackgroundColor,
        );
      }
    },
  );

  testWidgets('light Unreads reaction outline matches the card', (
    tester,
  ) async {
    final relay = _ReactionRelay();
    await _openHome(
      tester,
      relay: relay,
      page: ChannelUnreadsPage(
        channelId: 'mobile',
        conversation: ConversationTarget(
          channel: Channel(
            id: 'mobile',
            name: 'mobile',
            channelType: 'stream',
            visibility: 'private',
            description: '',
            createdBy: author,
            createdAt: DateTime(2026),
            memberCount: 2,
            isMember: true,
          ),
        ),
      ),
      inbox: buildInboxItems([
        FeedItem(
          id: root,
          kind: EventKind.streamMessage,
          pubkey: author,
          content: 'Original mention',
          createdAt: 100,
          channelId: 'mobile',
          channelName: 'mobile',
          tags: const [
            ['h', 'mobile'],
          ],
          category: 'mention',
        ),
      ]),
    );
    relay.deliver(
      'mobile',
      const NostrEvent(
        id: 'light-outline-reaction',
        pubkey: 'another-reader',
        createdAt: 110,
        kind: EventKind.reaction,
        tags: [
          ['e', root],
          ['h', 'mobile'],
        ],
        content: '👍',
        sig: '',
      ),
    );
    await tester.pumpAndSettle();
    final card = find
        .ancestor(
          of: find.text('Original mention'),
          matching: find.byType(Card),
        )
        .first;
    final row = tester.widget<ReactionRow>(
      find.descendant(of: card, matching: find.byType(ReactionRow)),
    );
    expect(
      tester.widget<Card>(card).color,
      AppTheme.light().colorScheme.surface,
    );
    expect(row.strokeColor, AppTheme.light().colorScheme.surface);
  });

  testWidgets(
    'first reaction opens bubble padding and the emoji peaks before the capsule appears',
    (tester) async {
      await _openHome(
        tester,
        reactions: _Reactions(),
        hasExistingReaction: false,
      );
      final text = find.text('Update in Walkthrough prep');
      await tester.scrollUntilVisible(
        text,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(text), alignment: .5);
      await tester.pumpAndSettle();
      final bubble = find
          .ancestor(of: text, matching: find.byType(Container))
          .first;
      final card = find.byKey(const ValueKey('source:Walkthrough prep'));
      final react = find.descendant(
        of: card,
        matching: find.byTooltip('React with emoji'),
      );
      await Scrollable.ensureVisible(tester.element(react), alignment: .5);
      await tester.pumpAndSettle();
      final footer = find
          .ancestor(of: text, matching: find.byType(MessageFooterLayout))
          .first;
      final initialFootprint = tester.getSize(footer).height;
      final initialHeight = tester.getSize(bubble).height;
      await tester.tap(react);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      tester
          .widget<EmojiPickerSheet>(find.byType(EmojiPickerSheet))
          .onSelect('👍');
      await tester.pump();
      await tester.pump();
      // Complete the sheet dismissal before sampling the entrance.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      final row = find.byType(ReactionRow);
      final glyph = find.descendant(
        of: row,
        matching: find.byType(ReactionEmojiGlyph),
      );
      final center = tester.getCenter(glyph);
      expect(tester.getSize(footer).height, initialFootprint);
      await tester.pump(const Duration(milliseconds: 150));
      expect((tester.getCenter(glyph) - center).distance, lessThan(.01));
      final scale = find
          .ancestor(of: glyph, matching: find.byType(Transform))
          .at(1);
      expect(
        tester.widget<Transform>(scale).transform.entry(0, 0),
        closeTo(1.5, .01),
      );
      final decoration = find
          .descendant(of: row, matching: find.byType(DecoratedBox))
          .first;
      BoxDecoration capsule() =>
          tester.widget<DecoratedBox>(decoration).decoration as BoxDecoration;
      expect(capsule().color!.a, inExclusiveRange(0, 1));
      final partialFootprint = tester.getSize(footer).height;
      expect(partialFootprint, greaterThan(initialFootprint));
      final midHeight = tester.getSize(bubble).height;
      expect(midHeight, greaterThan(initialHeight));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<Transform>(scale).transform.entry(0, 0), 1.5);
      expect((tester.getCenter(glyph) - center).distance, lessThan(.01));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect((tester.getCenter(glyph) - center).distance, lessThan(.01));
      expect(tester.getSize(footer).height, greaterThan(partialFootprint));
      expect(tester.getSize(bubble).height, greaterThan(midHeight));
      expect(tester.widget<ReactionRow>(row).enteringEmoji, isNull);
      expect(capsule().color, const Color(0xFFF0F0F0));
      expect(
        (capsule().border! as Border).top,
        const BorderSide(color: Colors.white, width: 2),
      );
      final settledTray = tester.element(row);
      final settledHeight = tester.getSize(bubble).height;
      await tester.tap(react);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.element(row), same(settledTray));
      expect(capsule().color!.a, 1);
      expect(tester.getSize(bubble).height, settledHeight);
      Navigator.of(tester.element(find.byType(EmojiPickerSheet))).pop();
      await tester.pumpAndSettle();
      expect(tester.element(row), same(settledTray));
      expect(capsule().color!.a, 1);
    },
  );

  testWidgets('Home follows tagless reactions and deletions live', (
    tester,
  ) async {
    final relay = _ReactionRelay();
    await _openHome(tester, relay: relay);
    const channel = 'Walkthrough prep';
    final card = find.byKey(const ValueKey('source:Walkthrough prep'));
    final message = find.descendant(
      of: card,
      matching: find.text('Update in Walkthrough prep'),
    );
    await tester.scrollUntilVisible(
      message,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(message), alignment: .5);
    await tester.pumpAndSettle();
    final rows = find.descendant(of: card, matching: find.byType(ReactionRow));
    expect(rows, findsNothing);

    relay.deliver(
      channel,
      const NostrEvent(
        id: 'reaction',
        pubkey: author,
        createdAt: 111,
        kind: EventKind.reaction,
        tags: [
          ['e', channel],
        ],
        content: '👍',
        sig: '',
      ),
    );
    for (var i = 0; i < 300; i++) {
      relay.deliver(
        'unrelated',
        NostrEvent(
          id: 'other-$i',
          pubkey: author,
          createdAt: 111,
          kind: EventKind.reaction,
          tags: const [
            ['e', 'elsewhere'],
          ],
          content: '👍',
          sig: '',
        ),
      );
    }
    await tester.pumpAndSettle();
    expect(tester.widget<ReactionRow>(rows).reactions.single.emoji, '👍');

    relay.deliver(
      channel,
      const NostrEvent(
        id: 'deletion',
        pubkey: author,
        createdAt: 112,
        kind: EventKind.deletion,
        tags: [
          ['e', 'reaction'],
        ],
        content: '',
        sig: '',
      ),
    );
    await tester.pumpAndSettle();
    expect(rows, findsNothing);
  });

  testWidgets(
    'Home keeps both UIKit toolbar views mounted behind message actions',
    (tester) async {
      await _openHome(
        tester,
        reactions: _Reactions(),
        page: CatchUpPage(
          creationActions: [
            (label: 'New chat', symbol: 'plus', onPressed: null),
          ],
          communityActions: [
            (label: 'Switch', symbol: 'person', onPressed: () {}),
          ],
        ),
      );
      final target = find.text('Update in Walkthrough prep');
      await tester.scrollUntilVisible(
        target,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(target), alignment: .5);
      await tester.pumpAndSettle();
      final controls = find.byWidgetPredicate(
        (widget) =>
            widget is UiKitView && widget.viewType == 'buzz/navigation_glass',
      );
      final before = controls.evaluate().toList();
      expect(before, hasLength(2));
      await tester.longPress(target);
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
      expect(controls.evaluate(), orderedEquals(before));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final action in ['React with emoji', 'React']) {
    testWidgets('opens $action directly from a Home message card', (
      tester,
    ) async {
      final reactions = _Reactions();
      await _openHome(tester, reactions: reactions);
      final card = find.byKey(const ValueKey('source:Walkthrough prep'));
      final target = find.descendant(
        of: card,
        matching: action == 'React'
            ? find.text('Update in Walkthrough prep')
            : find.byTooltip(action),
      );
      await tester.scrollUntilVisible(
        target,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(target), alignment: .5);
      await tester.pumpAndSettle();
      final row = find
          .descendant(of: card, matching: find.byType(ReactionRow))
          .last;
      expect(tester.widget<ReactionRow>(row).reactions.single.emoji, '🌱');
      if (action == 'React') {
        final toolbar = find.byType(FrostedAppBar, skipOffstage: false).first;
        expect(
          tester.widget<FrostedAppBar>(toolbar).automaticallyImplyLeading,
          isFalse,
        );
        await tester.longPress(target);
        await tester.pumpAndSettle();
        expect(
          tester.widget<FrostedAppBar>(toolbar).automaticallyImplyLeading,
          isFalse,
        );
        expect(find.text('Copy text'), findsOneWidget);
        expect(find.text('Copy link'), findsOneWidget);
        expect(find.text('Start Solo chat'), findsOneWidget);
        expect(find.byType(EmojiPickerSheet), findsNothing);
        return;
      } else {
        await tester.tap(target);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(EmojiPickerSheet), findsOneWidget);
      expect(find.byType(ComposeBar), findsNothing);
      tester
          .widget<EmojiPickerSheet>(find.byType(EmojiPickerSheet))
          .onSelect('👍');
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      final tray = tester.widget<ReactionRow>(row);
      expect(tray.combined, isTrue);
      expect(tray.reactions.map((r) => r.emoji), containsAll(['🌱', '👍']));
      expect(reactions.target, 'Walkthrough prep');
    });
  }

  for (final viewer in ['reader', 'later-participant']) {
    testWidgets('thread exchange avatar size for $viewer', (tester) async {
      final large = viewer == 'later-participant';
      tester.platformDispatcher.textScaleFactorTestValue = large ? 2 : 1;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.binding.setSurfaceSize(const Size(500, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _openHome(tester, viewer: viewer);
      await _scrollToCard(tester, 'Thread replies');
      await tester.pumpAndSettle();
      final card = find.ancestor(
        of: find.text('Keep the wide shot.'),
        matching: find.byType(Card),
      );
      final avatars = find.descendant(
        of: card,
        matching: find.byType(AvatarImage),
      );
      expect(avatars, findsNWidgets(2));
      for (final avatar in avatars.evaluate()) {
        expect(
          tester.getSize(find.byElementPredicate((e) => e == avatar)),
          Size.square(large ? 64 : 47),
        );
        final fallback = (avatar.widget as AvatarImage).fallback as Center;
        expect((fallback.child as Text).textScaler, TextScaler.noScaling);
      }
    });
  }

  for (final (viewer, scale) in [
    ('reader', 1.0),
    ('reader', 2.0),
    ('reader', 1.5),
    ('earlier-author', 1.0),
    ('visitor', 1.0),
    ('observer', 1.0),
  ]) {
    testWidgets('nested thread opener for $viewer at ${scale}x', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final collision = scale == 1.5;
      if (collision) {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
      }
      final long = viewer == 'observer';
      final body = long
          ? 'Which shot should we keep? ' * 16
          : 'Which shot should we keep?';
      final pane = ConversationPaneController();
      await _openHome(
        tester,
        viewer: viewer,
        pane: pane,
        openerBody: body,
        history: const [
          NostrEvent(
            id: 'opener-reaction',
            pubkey: author,
            createdAt: 110,
            kind: EventKind.reaction,
            tags: [
              ['e', root],
            ],
            content: '👍',
            sig: '',
          ),
        ],
        relay: _ReactionRelay(serveThreadWindow: !long),
        inbox: buildInboxItems([
          FeedItem(
            id: 'earlier-reply',
            kind: 9,
            pubkey: collision ? 'long-byline' : 'earlier-author',
            content: 'I like the wide one.',
            createdAt: 75,
            channelId: 'mobile',
            channelName: 'mobile',
            tags: [
              ['e', root, '', 'reply'],
            ],
            category: 'activity',
          ),
          const FeedItem(
            id: 'nested-reply',
            kind: 9,
            pubkey: 'reply-author',
            content: 'Keep the wide shot.',
            createdAt: 100,
            channelId: 'mobile',
            channelName: 'mobile',
            tags: [
              ['e', root, '', 'root'],
              ['e', nestedParentId, '', 'reply'],
            ],
            category: 'activity',
          ),
        ]),
      );
      await _scrollToCard(tester, 'Thread replies');
      await tester.pumpAndSettle();
      final opener = find.text(body.trim());
      expect(opener, findsOneWidget);
      final earlier = find.text('I like the wide one.');
      final later = find.text('Keep the wide shot.');
      final card = find.ancestor(of: opener, matching: find.byType(Card));
      expect(find.text('Thread in #mobile'), findsOneWidget);
      expect(find.text('The wide one?'), findsNothing);
      expect(
        tester.getTopLeft(opener).dy,
        lessThan(tester.getTopLeft(earlier).dy),
      );
      expect(
        tester.getTopLeft(earlier).dy,
        lessThan(tester.getTopLeft(later).dy),
      );
      final more = find.descendant(of: card, matching: find.text('See more'));
      expect(more, findsNothing);
      final countLink = find.descendant(
        of: card,
        matching: find.text('3 more replies'),
      );
      if (long) {
        expect(countLink, findsNothing);
        expect(
          find.descendant(of: card, matching: find.text('See all replies')),
          findsOneWidget,
        );
        return;
      }
      final link = find.ancestor(
        of: countLink,
        matching: find.byType(TextButton),
      );
      expect(
        tester.getSize(link).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      final loop = find.ancestor(
        of: countLink,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.painter.runtimeType.toString() == '_ThreadLoopPainter',
        ),
      );
      expect(
        find.descendant(of: card, matching: find.byType(ReactionRow)),
        findsOneWidget,
      );
      final canvas = TestRecordingCanvas();
      tester
          .widget<CustomPaint>(loop)
          .painter!
          .paint(canvas, tester.getSize(loop));
      final stroke = canvas.invocations
          .singleWhere((call) => call.invocation.memberName == #drawPath)
          .invocation
          .positionalArguments;
      final path = stroke.first as Path;
      final paint = stroke.last as Paint;
      final strokeTop =
          tester.getTopLeft(loop).dy +
          path.getBounds().top -
          paint.strokeWidth / 2;
      final avatar = find
          .descendant(of: card, matching: find.byType(AvatarImage))
          .first;
      expect(strokeTop - tester.getBottomLeft(avatar).dy, closeTo(8, 0.01));
      final ownOpener = viewer == 'reader';
      final labelGap = ownOpener
          ? tester.getTopLeft(avatar).dx - tester.getTopRight(countLink).dx
          : tester.getTopLeft(countLink).dx - tester.getTopRight(avatar).dx;
      expect(labelGap, closeTo(Grid.xxs + messageBubbleHorizontalInset, 0.01));
      final nextAvatar = find
          .descendant(of: card, matching: find.byType(AvatarImage))
          .at(1);
      final nextBubble = find
          .ancestor(
            of: earlier,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Container && widget.decoration is BoxDecoration,
            ),
          )
          .first;
      final endAt = collision
          ? find
                .descendant(of: card, matching: find.byType(MessageAuthorMeta))
                .at(1)
          : ownOpener || viewer == 'earlier-author'
          ? nextBubble
          : nextAvatar;
      final contour = path.computeMetrics().single;
      final stem = contour.getTangentForOffset(0)!.position;
      final tail = contour.getTangentForOffset(contour.length)!.position;
      expect(tail.dx, closeTo(stem.dx, 0.01));
      final strokeBottom =
          tester.getTopLeft(loop).dy +
          path.getBounds().bottom +
          paint.strokeWidth / 2;
      expect(tester.getTopLeft(endAt).dy - strokeBottom, closeTo(8, 0.01));

      expect(
        tester.getBottomLeft(loop).dy,
        greaterThan(tester.getBottomLeft(earlier).dy),
      );
      await tester.ensureVisible(countLink);
      await tester.tap(countLink);
      await tester.pumpAndSettle();
      final page =
          pane.detailBuilder!(tester.element(find.byType(CatchUpPage)))
              as ChannelDetailPage;
      expect(page.initialThreadRootId, root);
      expect(page.initialMessageId, root);
    });
  }

  testWidgets('Home shows only the total above the cards', (tester) async {
    await tester.runAsync(
      () => (FontLoader(
        'Inter',
      )..addFont(rootBundle.load('assets/fonts/InterVariable.ttf'))).load(),
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.reset);
    final pane = ConversationPaneController();
    await _openHome(tester, pane: pane);
    expect(find.text('Honey · #mobile'), findsNothing);
    expect(find.text('Reply'), findsNothing);
    final count = find.text('1 thread reply');
    final total = find.text('3 updates.');
    final prefix = find.text('You have');
    final colors = Theme.of(tester.element(total)).colorScheme;
    expect(tester.widget<Text>(prefix).style?.color, colors.onSurfaceVariant);
    expect(tester.widget<Text>(total).style?.color, colors.onSurface);
    expect(tester.getTopLeft(prefix).dy, tester.getTopLeft(total).dy);
    expect(
      tester.getTopLeft(total).dx,
      greaterThan(tester.getTopRight(prefix).dx),
    );
    expect(count, findsNothing);
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    await _scrollToCard(tester, 'Thread replies');
    await tester.pumpAndSettle();
    expect(find.text('Keep the wide shot.').hitTestable(), findsOneWidget);
    expect(find.byType(AndroidExpandingMenuButton), findsNothing);
  });

  testWidgets('a forum opener links to all replies without a summary lookup', (
    tester,
  ) async {
    final relay = _ReactionRelay();
    await _openHome(
      tester,
      viewer: 'observer',
      openerKind: EventKind.forumPost,
      relay: relay,
      inbox: buildInboxItems([
        const FeedItem(
          id: 'forum-comment',
          kind: EventKind.forumComment,
          pubkey: 'reply-author',
          content: 'Keep the wide shot.',
          createdAt: 100,
          channelId: 'mobile',
          channelName: 'mobile',
          tags: [
            ['e', root, '', 'reply'],
          ],
          category: 'activity',
        ),
      ]),
    );
    await _scrollToCard(tester, 'Thread replies');
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Keep the wide shot.'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: card, matching: find.text('See all replies')),
      findsOneWidget,
    );
    expect(
      relay.queries
          .expand((query) => query)
          .where((filter) => filter.extensions['include_summaries'] == true),
      isEmpty,
    );
  });

  for (final served in [true, false]) {
    testWidgets(
      'Home loads the root (served: $served) and omits the already-seen nested parent',
      (tester) async {
        final response = Completer<List<NostrEvent>>();
        final relay = _ReactionRelay()..parentResponse = response.future;
        NostrEvent event(String id, String pubkey, String content) =>
            NostrEvent(
              id: id,
              pubkey: pubkey,
              createdAt: 50,
              kind: 9,
              tags: const [
                ['h', 'mobile'],
              ],
              content: content,
              sig: '',
            );
        relay.parentEvents.addAll([
          event(root, 'reader', 'Which shot should we keep?'),
          event(nestedParentId, author, 'The wide one?'),
        ]);
        await _openHome(
          tester,
          viewer: 'observer',
          cachedSummary: const ChannelWindowThreadSummary(
            replyCount: 5,
            descendantCount: 5,
            lastReplyAt: 100,
            participantPubkeys: [],
          ),
          relay: relay,
          relayParents: true,
          inbox: buildInboxItems([
            const FeedItem(
              id: 'nested-reply',
              kind: 9,
              pubkey: 'reply-author',
              content: 'Keep the wide shot.',
              createdAt: 100,
              channelId: 'mobile',
              channelName: 'mobile',
              tags: [
                ['e', root, '', 'root'],
                ['e', nestedParentId, '', 'reply'],
              ],
              category: 'activity',
            ),
          ]),
        );
        await _scrollToCard(tester, 'Thread replies');
        await tester.pumpAndSettle();
        expect(find.text('Loading original message…'), findsOneWidget);
        final cache = channelThreadSummariesProvider((
          channelId: 'mobile',
          personal: false,
        ));
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(CatchUpPage)),
        );
        expect(scope.exists(cache), isFalse);
        if (!served) {
          final subscription = scope.listen(cache, (_, _) {});
          addTearDown(subscription.close);
        }
        response.complete(served ? relay.parentEvents : []);
        await tester.pumpAndSettle();
        expect(
          find.text(
            served
                ? 'Which shot should we keep?'
                : 'Original message unavailable.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(served ? 'See all replies' : '4 more replies'),
          findsOneWidget,
        );
        final histories = [for (final filter in relay.parents) ?filter.ids];
        expect(histories.single, orderedEquals([root]));
        final reactionReads = [
          for (final filters in relay.queries)
            for (final filter in filters)
              if (filter.tags['#h']?.contains('mobile') ?? false)
                ?filter.tags['#e'],
        ];
        // The seen parent has no bubble or reaction lookup.
        expect(
          reactionReads.expand((ids) => ids),
          isNot(contains(nestedParentId)),
        );
      },
    );
  }
}
