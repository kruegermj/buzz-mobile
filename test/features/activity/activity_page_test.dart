import 'package:buzz/features/activity/inbox_local_state_provider.dart';
import 'package:buzz/features/activity/inbox_unread_provider.dart';
import 'package:buzz/shared/read_state/thread_follows_format.dart';
import 'package:buzz/shared/widgets/inbox_read_swipe.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:flutter/rendering.dart';
import 'package:buzz/shared/widgets/ios_message_create_button.dart';
import 'package:buzz/shared/widgets/ios_glass_navigation_button.dart';

import 'package:flutter/foundation.dart';
import 'package:buzz/features/activity/activity_page.dart';
import 'package:buzz/features/activity/inbox_item.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/shared/activity/thread_participation.dart';
import 'package:buzz/features/activity/reminders_provider.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/message_content.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/thread_follows/thread_follows_provider.dart';
import 'package:buzz/shared/identity_names/identity_names.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/read_state/read_state_format.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/reminders/reminder_service.dart' as reminder;
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/anchored_popover_menu.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/navigation_backdrop.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/shared/widgets/avatar_shape.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/thread_ids.dart';
import '../../helpers/top_level_header_expectations.dart';

part 'activity_page_test/tabs_journey.dart';
part 'activity_page_test/top_level_header_journey.dart';

Finder _unreadRow(String id) => find.ancestor(
  of: find.byKey(ValueKey('inbox-row-$id')),
  matching: find.byWidgetPredicate(
    (widget) => widget is InboxReadSwipe && !widget.isRead,
  ),
);

void main() {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final testMention = FeedItem(
    id: 'm1',
    kind: 9,
    pubkey: 'a11ce00000000000000000000000000000000000000000000000000000000000',
    content: 'Hey check this out',
    createdAt: now - 120,
    channelId: 'ch1',
    channelName: 'general',
    tags: const [],
    category: 'mention',
  );

  final testThreadReply = FeedItem(
    id: 'a1',
    kind: 9,
    pubkey: 'bob_pk',
    content: 'Deployed the fix',
    createdAt: now - 3600,
    channelId: 'ch2',
    channelName: 'engineering',
    tags: const [
      ['e', threadIdRoot1, '', 'root'],
      ['e', threadIdRoot1, '', 'reply'],
    ],
    category: 'activity',
  );

  final testAgent = FeedItem(
    id: 'ag1',
    kind: 43004,
    pubkey: 'agent_pk',
    content: 'Job completed successfully',
    createdAt: now - 60,
    channelId: 'ch1',
    channelName: 'general',
    tags: const [],
    category: 'agent_activity',
  );

  final testFeed = HomeFeedResponse(
    mentions: [testMention],
    needsAction: const [],
    activity: [testThreadReply],
    agentActivity: [testAgent],
  );

  final testChannels = [
    Channel(
      id: 'ch1',
      name: 'general',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'x',
      createdAt: DateTime(2025),
      memberCount: 5,
      isMember: true,
    ),
    Channel(
      id: 'ch2',
      name: 'engineering',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'x',
      createdAt: DateTime(2025),
      memberCount: 3,
      isMember: true,
    ),
  ];

  final testUsers = <String, UserProfile>{
    'a11ce00000000000000000000000000000000000000000000000000000000000':
        const UserProfile(
          pubkey:
              'a11ce00000000000000000000000000000000000000000000000000000000000',
          displayName: 'Alice',
          nip05Handle: 'alice@example.com',
        ),
    'bob_pk': const UserProfile(pubkey: 'bob_pk', displayName: 'Bob'),
    'agent_pk': const UserProfile(pubkey: 'agent_pk', displayName: 'Scout'),
  };

  Future<Widget> buildTestable({
    bool withPane = false,
    HomeFeedResponse? feed,
    ActivityNotifier Function()? activityNotifier,
    Map<String, UserProfile>? users,
    Map<String, int> readContexts = const {},
    Map<String, String> forced = const {},
    List<Channel>? channels,
    Set<String> hiddenDmIds = const {},
    TextScaler? textScaler,
    EdgeInsets mediaPadding = EdgeInsets.zero,
    ValueListenable<int>? tabReselection,
    List<ComposeDraft> drafts = const [],
    List<Reminder> reminders = const [],
    RemindersNotifier Function()? remindersNotifier,
    Set<String> knownAgentPubkeys = const {},
    List<Override> overrides = const [],
    UserCacheNotifier Function()? userCache,
    TextDirection textDirection = TextDirection.ltr,
    Provider<List<AttentionGroup>?>? groups,
    ValueNotifier<String>? senderFilter,
    bool tab = false,
    Widget? segments,
    ValueNotifier<InboxFilter>? typeFilter,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    return ProviderScope(
      overrides: [
        savedPrefsProvider.overrideWithValue(prefs),
        activityProvider.overrideWith(
          activityNotifier ?? () => _FakeActivityNotifier(feed ?? testFeed),
        ),
        channelsProvider.overrideWith(
          () => _FakeChannelsNotifier(channels ?? testChannels, hiddenDmIds),
        ),
        userCacheProvider.overrideWith(
          userCache ?? () => _FakeUserCacheNotifier(users ?? testUsers),
        ),
        knownAgentPubkeysProvider.overrideWithValue(knownAgentPubkeys),
        readStateProvider.overrideWith(
          () => _FakeReadStateNotifier(readContexts, forced),
        ),
        composeDraftsProvider.overrideWith(
          () => _FakeComposeDraftsNotifier(drafts),
        ),
        remindersProvider.overrideWith(
          remindersNotifier ?? () => _FakeRemindersNotifier(reminders),
        ),
        ...overrides,
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: textScaler, padding: mediaPadding),
          child: Directionality(textDirection: textDirection, child: child!),
        ),
        home: withPane
            ? AdaptiveConversationDestination(
                child: ActivityPage(tabReselection: tabReselection),
              )
            : ActivityPage(
                tabReselection: tabReselection,
                // As a top-level tab, Activity gets the shared header.
                showClose: !tab,
                attentionGroups: groups,
                senderFilter: senderFilter,
                segmentControl: segments,
                typeFilter: typeFilter,
                leading: tab
                    ? const SizedBox.square(
                        key: ValueKey('tab-leading'),
                        dimension: 44,
                      )
                    : null,
                actions: tab
                    ? const [
                        SizedBox.square(
                          key: ValueKey('tab-action'),
                          dimension: 44,
                        ),
                      ]
                    : const [],
              ),
      ),
    );
  }

  testWidgets(
    'unfolded portrait aligns Activity and Close beside the status cluster',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(669, 951);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        IosNavigationMetricsHost(
          child: await buildTestable(
            mediaPadding: const EdgeInsets.only(top: 82),
          ),
        ),
      );
      IosNavigationMetrics.updatePortraitHeader(
        tester.element(find.byType(ActivityPage)),
        [669, 951, 0, 20, 535, 56],
      );
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.byTooltip('Close activity')).dy, 48);
      expect(tester.getCenter(find.text('Activity')).dy, 48);
      expect(
        tester.getSize(find.byKey(const ValueKey('activity-filters'))).width,
        669,
      );
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final hasRail in [true, false]) {
    testWidgets(
      'expanded iOS Activity Close is in the rail only when present ($hasRail)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(951, 669);
        tester.view.viewPadding = FakeViewPadding(right: hasRail ? 76 : 0);
        addTearDown(tester.view.reset);
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.pumpWidget(await buildTestable(withPane: true));
        await tester.pumpAndSettle();
        final railClose = find.byKey(
          const ValueKey('duo-toolbar-Close activity'),
        );
        final inlineClose = find.byTooltip('Close activity');
        final nativeHeader = find.byType(FrostedAppBar);
        final title = find.text('Activity');
        expect(title, findsOneWidget);
        if (hasRail) {
          expect(railClose, findsOneWidget);
          final bar = tester.widget<IosNavigationBar>(
            find.descendant(
              of: railClose,
              matching: find.byType(IosNavigationBar),
            ),
          );
          expect(bar.leading!.label, 'Close activity');
          expect(bar.leading!.symbol, 'xmark');
          expect(inlineClose, findsNothing);
          final header = tester.widget<FrostedAppBar>(nativeHeader);
          expect(header.railOnly, isTrue);
          expect(header.nativeTitle, isEmpty);
          expect(tester.getRect(title).left, Grid.gutter);
        } else {
          expect(railClose, findsNothing);
          expect(nativeHeader, findsNothing);
          expect(inlineClose, findsOneWidget);
          expect(
            tester.getRect(title).left,
            greaterThan(tester.getRect(inlineClose).right),
          );
        }
        final titleStyle = tester.widget<Text>(title).style!;
        expect(titleStyle.fontSize, 22);
        expect(titleStyle.fontWeight, FontWeight.w600);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final (name, platform, size, safeTop, viewPadding, headerTop) in [
    (
      'iOS Duo cover',
      TargetPlatform.iOS,
      const Size(466, 678),
      0.0,
      const FakeViewPadding(right: 84, bottom: 34),
      24.0,
    ),
    (
      'iOS Duo wide',
      TargetPlatform.iOS,
      const Size(951, 669),
      0.0,
      const FakeViewPadding(right: 84, bottom: 34),
      24.0,
    ),
    (
      'iOS phone',
      TargetPlatform.iOS,
      const Size(402, 874),
      62.0,
      const FakeViewPadding(top: 62, bottom: 34),
      8.0,
    ),
    (
      'Android with a side inset',
      TargetPlatform.android,
      const Size(466, 678),
      0.0,
      const FakeViewPadding(right: 84, bottom: 34),
      8.0,
    ),
  ]) {
    testWidgets('Activity header clears the top edge on $name', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.viewPadding = viewPadding;
      addTearDown(tester.view.reset);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(
        await buildTestable(
          withPane: true,
          mediaPadding: EdgeInsets.only(top: safeTop),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('Activity');
      final row = tester.getRect(
        find.ancestor(of: title, matching: find.byType(Row)).first,
      );
      expect(row.top, safeTop + headerTop);
      expect(tester.getRect(title).center.dy, row.center.dy);
      final inlineClose = find.byTooltip('Close activity');
      if (size.width < 600) {
        expect(tester.getRect(inlineClose).center.dy, row.center.dy);
      } else {
        // Close moves to the rail in the wide layout.
        expect(inlineClose, findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  _activityTabJourneys(
    ({Set<String> knownAgentPubkeys = const {}, TextScaler? textScaler}) =>
        buildTestable(
          knownAgentPubkeys: knownAgentPubkeys,
          textScaler: textScaler,
        ),
  );

  _activityTopLevelHeaderJourneys(
    ({feed, mediaPadding = EdgeInsets.zero}) =>
        buildTestable(tab: true, feed: feed, mediaPadding: mediaPadding),
  );

  testWidgets('shows loading skeleton while feed loads', (tester) async {
    await tester.pumpWidget(
      await buildTestable(activityNotifier: _PendingActivityNotifier.new),
    );
    // Single pump - don't settle, the future never completes.
    await tester.pump();

    expect(find.byType(Container), findsWidgets);
    expect(find.text('Hey check this out'), findsNothing);
  });

  testWidgets('shows empty state when feed is empty', (tester) async {
    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: const [],
          needsAction: const [],
          activity: const [],
          agentActivity: const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No activity yet'), findsOneWidget);
  });

  testWidgets(
    'Activity keeps its header above the clipped feed at large text',
    (tester) async {
      await tester.pumpWidget(
        await buildTestable(textScaler: const TextScaler.linear(2)),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Close activity'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.byType(FrostedAppBar), findsNothing);
      final filters = find.byKey(const ValueKey('activity-filters'));
      final viewport = find.byKey(const ValueKey('activity-content-viewport'));
      final cutoff = tester.getBottomLeft(filters).dy;
      expect(tester.getTopLeft(viewport).dy, cutoff);
      expect(
        tester.getBottomLeft(find.text('Activity')).dy,
        lessThanOrEqualTo(tester.getTopLeft(filters).dy),
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(viewport).dy, cutoff);
      expect(tester.getBottomLeft(filters).dy, cutoff);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keeps footer clearance inside the scrollable content', (
    tester,
  ) async {
    await tester.pumpWidget(
      await buildTestable(mediaPadding: const EdgeInsets.only(bottom: 88)),
    );
    await tester.pumpAndSettle();

    final padding = tester.widget<SliverPadding>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(SliverPadding),
      ),
    );
    expect(padding.padding, const EdgeInsets.fromLTRB(0, Grid.xxs, 0, 96));
  });

  testWidgets('scrolls Activity to the top when its tab is selected again', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 180);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final type = ValueNotifier(InboxFilter.all);
    final sender = ValueNotifier('Anyone');
    addTearDown(type.dispose);
    addTearDown(sender.dispose);
    final tabReselection = ValueNotifier(0);
    addTearDown(tabReselection.dispose);
    await tester.pumpWidget(
      await buildTestable(
        tabReselection: tabReselection,
        tab: true,
        typeFilter: type,
        segments: Builder(
          builder: (context) => GestureDetector(
            onTap: () => showActivityFilters(context, type, sender),
            child: const SizedBox(height: 32, child: Text('Segments')),
          ),
        ),
        mediaPadding: const EdgeInsets.only(top: 20),
        drafts: [
          for (var i = 0; i < 12; i++)
            ComposeDraft(
              key: 'ch1:draft-$i',
              channelId: 'ch1',
              threadHeadId: 'draft-$i',
              text: 'Draft $i',
              updatedAt: 1700000000 - i,
            ),
        ],
        reminders: [
          for (var i = 0; i < 12; i++)
            Reminder(
              id: 'reminder-$i',
              notBefore: 1700000000 + i,
              status: 'pending',
              target: null,
              note: 'Reminder $i',
              createdAt: 1690000000,
              eventId: 'reminder-event-$i',
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('activity-filters')).hitTestable(),
      findsNothing,
    );
    expect(find.text('Segments').hitTestable(), findsNothing);
    expect(
      find.byKey(const ValueKey('tab-leading')).hitTestable(),
      findsNothing,
    );
    tabReselection.value++;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));

    expect(
      scrollable.position.pixels,
      lessThan(scrollable.position.maxScrollExtent),
    );
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, scrollable.position.minScrollExtent);

    expect(find.text('Segments').hitTestable(), findsOneWidget);
    // Drafts and Reminders are separate lists, so each opens at its top
    // instead of at the last list's offset.
    tester.view.physicalSize = const Size(320, 360);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Segments'));
    await tester.pumpAndSettle();
    final drafts = find.byKey(const ValueKey('activity-choice-Drafts'));
    await tester.ensureVisible(drafts);
    await tester.pumpAndSettle();
    await tester.tap(drafts);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(drafts)).pop();
    await tester.pumpAndSettle();

    expect(find.text('Draft 0'), findsOneWidget);
    expect(position().maxScrollExtent, greaterThan(0));
    expect(position().pixels, position().minScrollExtent);
  });

  testWidgets('shows error view with retry button', (tester) async {
    await tester.pumpWidget(
      await buildTestable(activityNotifier: _ErrorActivityNotifier.new),
    );
    await tester.pumpAndSettle();

    expect(find.text('Failed to load activity'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('activity popovers use fixed-layout scale and opacity motion', (
    tester,
  ) async {
    await tester.pumpWidget(await buildTestable());
    await tester.pumpAndSettle();

    final filterTrigger = find.byKey(const ValueKey('activity-sender-menu'));
    expect(
      tester.getSize(filterTrigger).height,
      greaterThanOrEqualTo(Grid.xl),
      reason: 'The Activity filter trigger must keep a 48dp touch target.',
    );

    await tester.ensureVisible(filterTrigger);
    await tester.pumpAndSettle();
    await tester.tap(filterTrigger);
    await tester.pump();

    final surface = find.byKey(const ValueKey('activity-sender-popover'));
    final fade = find.byKey(const ValueKey('activity-popover-fade'));
    final scale = find.byKey(const ValueKey('activity-popover-scale'));
    expect(surface, findsOneWidget);
    expect(fade, findsOneWidget);
    expect(scale, findsOneWidget);

    final initialSize = tester.getSize(surface);
    final initialFade = tester.widget<FadeTransition>(fade);
    final initialScale = tester.widget<ScaleTransition>(scale);
    expect(initialSize.width, 240);
    expect(initialFade.opacity.value, lessThan(1));
    expect(initialScale.scale.value, greaterThanOrEqualTo(0.96));
    expect(initialScale.scale.value, lessThan(1));
    expect(initialScale.alignment, Alignment.topLeft);

    await tester.pump(const Duration(milliseconds: 75));

    final movingFade = tester.widget<FadeTransition>(fade);
    final movingScale = tester.widget<ScaleTransition>(scale);
    expect(movingFade.opacity.value, greaterThan(0));
    expect(movingFade.opacity.value, lessThan(1));
    expect(movingScale.scale.value, greaterThan(0.96));
    expect(movingScale.scale.value, lessThan(1));
    expect(tester.getSize(surface), initialSize);

    await tester.pump(const Duration(milliseconds: 75));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    expect(tester.widget<ScaleTransition>(scale).scale.value, 1);
    expect(tester.getSize(surface), initialSize);

    final material = tester.widget<Material>(surface);
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(Radii.popover));
    expect(shape.side.color, tester.element(surface).buzz.borderStandard);
    expect(material.elevation, appPopoverElevation);
    expect(
      material.shadowColor,
      appPopoverShadowColor(tester.element(surface)),
    );
    expect(material.surfaceTintColor, Colors.transparent);
    expect(material.clipBehavior, Clip.antiAlias);

    final rows = find.descendant(
      of: surface,
      matching: find.byType(AppMenuRow),
    );
    expect(rows, findsNWidgets(3));
    final current = rows.evaluate().singleWhere(
      (e) => (e.widget as AppMenuRow).selected,
    );
    expect((current.widget as AppMenuRow).label, 'Anyone');
    final check = find.descendant(
      of: surface,
      matching: find.byIcon(BuzzIcons.check),
    );
    expect(check, findsOneWidget);
    expect(
      tester.getTopRight(check).dx,
      closeTo(tester.getTopRight(surface).dx - appMenuInset - Grid.twelve, 1),
    );
    for (final row in rows.evaluate()) {
      expect(
        tester.getSize(find.byWidget(row.widget)).height,
        greaterThanOrEqualTo(Grid.xl),
      );
      final ink = tester.widget<Ink>(
        find.descendant(
          of: find.byWidget(row.widget),
          matching: find.byType(Ink),
        ),
      );
      expect((ink.decoration as BoxDecoration).color, isNull);
    }

    await tester.tap(
      find.descendant(of: surface, matching: find.text('Anyone')),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('rows lead with sender, contextual label, and preview', (
    tester,
  ) async {
    await tester.pumpWidget(await buildTestable());
    await tester.pumpAndSettle();

    // Sender names resolved from the user cache.
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('alice@example.com'), findsNothing);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Scout'), findsOneWidget);

    expect(
      find.byKey(const ValueKey('activity-section-Unread')),
      findsOneWidget,
    );
    final chip = find.byKey(const ValueKey('activity-destination-m1'));
    final destination = find.descendant(
      of: chip,
      matching: find.text('general'),
    );
    expect(destination, findsOneWidget);
    expect(find.text('engineering'), findsOneWidget);
    expect(find.byIcon(BuzzIcons.atSign), findsOneWidget);
    expect(find.byIcon(BuzzIcons.messagesSquare), findsNothing);
    expect(
      tester
          .getTopRight(find.byKey(const ValueKey('activity-timestamp-m1')))
          .dx,
      greaterThan(tester.getTopRight(find.text('Alice')).dx),
    );

    // Message previews.
    expect(find.textContaining('Hey check this out'), findsOneWidget);
    expect(find.textContaining('Deployed the fix'), findsOneWidget);

    // Activity rows use their conversation-oriented scale.
    final senderText = tester.widget<Text>(find.text('Alice'));
    final theme = Theme.of(tester.element(find.text('Alice')));
    final time = find.byKey(const ValueKey('activity-timestamp-m1'));
    expect(tester.getCenter(chip).dy, closeTo(tester.getCenter(time).dy, 1));
    expect(
      tester.getTopLeft(time).dx - tester.getTopRight(chip).dx,
      greaterThanOrEqualTo(12),
    );
    expect(tester.widget<Text>(destination).overflow, TextOverflow.ellipsis);
    expect(
      tester.widget<Text>(destination).style?.color,
      theme.colorScheme.onSurfaceVariant,
    );
    expect(
      senderText.style,
      chatBodyTextStyle.copyWith(
        color: theme.colorScheme.onSurface,
        fontWeight: FontWeight.w500,
      ),
    );
    final timestampText = tester.widget<Text>(
      find.byKey(const ValueKey('activity-timestamp-m1')),
    );
    expect(timestampText.style?.fontSize, activityTimestampTextStyle.fontSize);
    expect(timestampText.style?.fontWeight, FontWeight.w400);
    expect(
      timestampText.style?.fontSize,
      lessThan(senderText.style!.fontSize!),
    );

    for (final id in ['m1', 'a1', 'ag1']) {
      final badge = find.byKey(ValueKey('activity-badge-$id'));
      expect(tester.getSize(badge), const Size.square(24));
      final decoration =
          tester.widget<Container>(badge).decoration! as ShapeDecoration;
      expect(decoration.color, theme.colorScheme.surfaceContainerHighest);
      if (id == 'a1') {
        final spool = find.descendant(
          of: badge,
          matching: find.byType(SvgPicture),
        );
        expect(tester.getSize(spool), const Size.square(16));
        final svg = tester.widget<SvgPicture>(spool);
        expect(
          (svg.bytesLoader as SvgAssetLoader).assetName,
          'ios/Runner/Assets.xcassets/thread-spool.imageset/icon.svg',
        );
        expect(
          svg.colorFilter,
          ColorFilter.mode(theme.colorScheme.onSurface, BlendMode.srcIn),
        );
        continue;
      }
      final icon = tester.widget<Icon>(
        find.descendant(of: badge, matching: find.byType(Icon)),
      );
      expect(icon.size, 16);
      expect(icon.color, theme.colorScheme.onSurface);
    }
    final avatars = tester.widgetList<AvatarImage>(find.byType(AvatarImage));
    expect(avatars, isNotEmpty);
    expect(
      avatars.every((avatar) => avatar.radius == activityAvatarSize / 2),
      isTrue,
    );

    final previews = tester.widgetList<MessagePreview>(
      find.byType(MessagePreview),
    );
    expect(previews, isNotEmpty);
    expect(
      previews.every(
        (preview) =>
            preview.maxLines == 2 &&
            preview.plainReferences &&
            preview.baseStyle ==
                chatBodyTextStyle.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
      ),
      isTrue,
    );
  });

  testWidgets('blank cached sender names fall back to the compact npub', (
    tester,
  ) async {
    // Relay profiles can cache blank display names (empty and
    // whitespace-only) unchanged, so the sender must resolve through the
    // shared nonblank-name label contract: the row shows the compact npub
    // of the a11ce key instead of a blank author label. Binds the production
    // seam — the sender resolves through the user cache exactly as the live
    // page does. Keyed remounts keep each ProviderScope (and its user-cache
    // override) fresh between scenarios, so each iteration actually
    // consumes its own blank-name fixture.
    const sender =
        'a11ce00000000000000000000000000000000000000000000000000000000000';
    for (final blankName in const ['', '   ']) {
      await tester.pumpWidget(
        KeyedSubtree(
          key: ValueKey('blank-sender-${blankName.length}'),
          child: await buildTestable(
            users: {
              ...testUsers,
              sender: UserProfile(pubkey: sender, displayName: blankName),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(blankName), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('inbox-row-m1')),
          matching: find.text('npub15yw…ccpw'),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('same-name senders get their channel\'s contextual label', (
    tester,
  ) async {
    // Another ch1 member shares the sender's name, so the row must use the
    // channel's disambiguated label rather than the bare profile name.
    const sender =
        'a11ce00000000000000000000000000000000000000000000000000000000000';
    const twin =
        'b0b0000000000000000000000000000000000000000000000000000000000000';
    final members = [
      for (final pubkey in const [sender, twin])
        ChannelMember(pubkey: pubkey, role: 'member', joinedAt: DateTime(2025)),
    ];
    final users = {
      ...testUsers,
      sender: const UserProfile(pubkey: sender, displayName: 'Scout'),
      twin: const UserProfile(pubkey: twin, displayName: 'Scout'),
    };
    await tester.pumpWidget(
      await buildTestable(
        users: users,
        overrides: [
          channelMembersProvider('ch1').overrideWith((ref) async => members),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final expected = IdentityNameSources(
      profiles: users,
    ).scope(const [sender, twin]).labelFor(sender);
    expect(expected, isNot('Scout'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('inbox-row-m1')),
        matching: find.textContaining(expected),
      ),
      findsWidgets,
    );
  });

  testWidgets('directory-known Activity authors use agent avatars', (
    tester,
  ) async {
    await tester.pumpWidget(
      await buildTestable(knownAgentPubkeys: const {'bob_pk'}),
    );
    await tester.pumpAndSettle();

    final agentRow = find.byKey(const ValueKey('inbox-row-a1'));
    final agentAvatar = tester.widget<AvatarImage>(
      find.descendant(of: agentRow, matching: find.byType(AvatarImage)),
    );
    final humanRow = find.byKey(const ValueKey('inbox-row-m1'));
    final humanAvatar = tester.widget<AvatarImage>(
      find.descendant(of: humanRow, matching: find.byType(AvatarImage)),
    );
    expect(agentAvatar.isAgent, isTrue);
    expect(humanAvatar.isAgent, isFalse);
    for (final (id, isAgent) in [('a1', true), ('m1', false)]) {
      final badge = find.byKey(ValueKey('activity-badge-$id'));
      final fill =
          tester.widget<Container>(badge).decoration! as ShapeDecoration;
      final gap =
          tester
                  .widget<DecoratedBox>(
                    find
                        .ancestor(
                          of: badge,
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as ShapeDecoration;
      expect(fill.shape, avatarShape(isAgent: isAgent));
      expect(gap.shape, fill.shape);
    }
  });

  testWidgets(
    'switching filters while reopening a DM keeps the tapped destination',
    (tester) async {
      final self = '1' * 64;
      final actions = _HeldDmActions();
      await tester.pumpWidget(
        await buildTestable(
          feed: HomeFeedResponse(
            mentions: [testMention],
            needsAction: const [],
            activity: const [],
            agentActivity: const [],
          ),
          channels: const [],
          hiddenDmIds: const {'ch1'},
          overrides: [
            myPubkeyProvider.overrideWithValue(self),
            channelMembersProvider('ch1').overrideWith(
              (ref) async => [
                for (final key in [self, testMention.pubkey])
                  ChannelMember(
                    pubkey: key,
                    role: 'member',
                    joinedAt: DateTime(2025),
                  ),
              ],
            ),
            channelActionsProvider.overrideWithValue(actions),
          ],
        ),
      );
      await tester.pumpAndSettle();
      ProviderScope.containerOf(
        tester.element(find.byType(ActivityPage)),
      ).read(threadParticipationProvider).publish(self, {testMention.id});
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('inbox-row-m1')));
      await tester.pumpAndSettle();
      expect(actions.started, isTrue);
      await _chooseActivityType(tester, 'Threads');
      actions.result.complete(
        Channel(
          id: 'ch1',
          name: 'dm',
          channelType: 'dm',
          visibility: 'private',
          description: '',
          createdBy: self,
          createdAt: DateTime(2025),
          memberCount: 2,
          isMember: true,
          participants: [testMention.pubkey],
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.widget<ChannelDetailPage>(
        find.byType(ChannelDetailPage),
      );
      expect(page.initialMessageId, testMention.id);
      expect(page.initialThreadRootId, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  for (final (hidden, thread) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      thread
          ? 'an unrelated manual mark allows one frontier for 900 replies'
          : hidden
          ? 'a grouped DM swipe preserves a hidden manual unread post'
          : 'People reads a complete 900-message DM with one frontier',
      (tester) async {
        final dmChannel = Channel(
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
        FeedItem dmMessage(String id, int age) => FeedItem(
          id: id,
          kind: 9,
          pubkey:
              'a11ce00000000000000000000000000000000000000000000000000000000000',
          content: 'dm body $id',
          createdAt: now - age,
          channelId: 'dm1',
          channelName: '',
          tags: thread
              ? const [
                  ['e', threadIdRoot1, '', 'reply'],
                ]
              : const [],
          category: 'activity',
        );

        final messages = [
          for (int i = 0; i < (hidden ? 1 : 900); i++) dmMessage('m-$i', i + 1),
        ];
        final sender = ValueNotifier(hidden ? 'Anyone' : 'People');
        addTearDown(sender.dispose);
        await tester.pumpWidget(
          await buildTestable(
            senderFilter: sender,
            forced: hidden || thread
                ? const {'msg:older': 'dm1'}
                : const {'dm1': 'dm1'},
            channels: [dmChannel],
            feed: HomeFeedResponse(
              mentions: const [],
              needsAction: const [],
              activity: messages,
              agentActivity: const [],
            ),
            groups: Provider<List<AttentionGroup>?>(
              (_) => [(events: messages, soloMarks: const <String, int>{})],
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(_unreadRow('m-0'), const Offset(-600, 0));
        await tester.pumpAndSettle();
        final reads = ProviderScope.containerOf(
          tester.element(find.byType(ActivityPage)),
        ).read(readStateProvider).contexts;
        expect(reads, {
          if (hidden)
            'msg:m-0': now - 1
          else if (thread)
            threadContextKey(threadIdRoot1): now - 1
          else
            'dm1': now - 1,
        });
      },
    );
  }
  testWidgets('multiple top-level messages in one DM render one row', (
    tester,
  ) async {
    final dmChannel = Channel(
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
    FeedItem dmMessage(String id, int age) => FeedItem(
      id: id,
      kind: 9,
      pubkey:
          'a11ce00000000000000000000000000000000000000000000000000000000000',
      content: 'dm body $id',
      createdAt: now - age,
      channelId: 'dm1',
      channelName: '',
      tags: const [],
      category: 'activity',
    );

    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: const [],
          needsAction: const [],
          activity: [dmMessage('dm-a', 300), dmMessage('dm-b', 200)],
          agentActivity: const [],
        ),
        channels: [...testChannels, dmChannel],
      ),
    );
    await tester.pumpAndSettle();

    // One conversation row for the DM, represented by the latest message.
    expect(find.byKey(const ValueKey('inbox-row-dm-b')), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-row-dm-a')), findsNothing);
    expect(find.textContaining('dm body dm-b'), findsOneWidget);
    expect(find.textContaining('dm body dm-a'), findsNothing);
  });

  testWidgets('marking a DM row read covers replies under every thread root', (
    tester,
  ) async {
    final dmChannel = Channel(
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
    FeedItem reply(String id, String root, int age) => FeedItem(
      id: id,
      kind: 9,
      pubkey:
          'a11ce00000000000000000000000000000000000000000000000000000000000',
      content: 'dm reply $id',
      createdAt: now - age,
      channelId: 'dm1',
      channelName: '',
      tags: [
        ['e', root, '', 'root'],
        ['e', root, '', 'reply'],
      ],
      category: 'activity',
    );
    const rootA =
        'aaaa000000000000000000000000000000000000000000000000000000000001';
    const rootB =
        'bbbb000000000000000000000000000000000000000000000000000000000002';

    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: const [],
          needsAction: const [],
          activity: [reply('dm-r1', rootA, 300), reply('dm-r2', rootB, 200)],
          agentActivity: const [],
        ),
        channels: [...testChannels, dmChannel],
      ),
    );
    await tester.pumpAndSettle();
    expect(_unreadRow('dm-r2'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('inbox-row-dm-r2')),
      const Offset(-500, 0),
    );
    await tester.pumpAndSettle();

    expect(_unreadRow('dm-r2'), findsNothing);
  });

  testWidgets(
    'sender filter keeps a person\'s message under a later agent reply',
    (tester) async {
      FeedItem threadEvent(String id, String pubkey, String body, int age) =>
          FeedItem(
            id: id,
            kind: 9,
            pubkey: pubkey,
            content: body,
            createdAt: now - age,
            channelId: 'ch1',
            channelName: 'general',
            tags: const [
              ['e', threadIdRoot1, '', 'root'],
              ['e', threadIdRoot1, '', 'reply'],
            ],
            category: 'mention',
          );

      await tester.pumpWidget(
        await buildTestable(
          knownAgentPubkeys: const {'agent_pk'},
          feed: HomeFeedResponse(
            mentions: [
              threadEvent('p1', 'bob_pk', 'person asks', 300),
              threadEvent('g1', 'agent_pk', 'agent answers', 200),
            ],
            needsAction: const [],
            activity: const [],
            agentActivity: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('agent answers'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('People').last);
      await tester.pumpAndSettle();

      expect(find.textContaining('person asks'), findsOneWidget);
      expect(find.textContaining('agent answers'), findsNothing);
    },
  );

  testWidgets('Agents filter counts channel bot members as agents', (
    tester,
  ) async {
    FeedItem event(String id, String pubkey, String body, int age) => FeedItem(
      id: id,
      kind: 9,
      pubkey: pubkey,
      content: body,
      createdAt: now - age,
      channelId: 'ch1',
      channelName: 'general',
      tags: const [],
      category: 'mention',
    );

    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: [
            event('b1', 'bot_pk', 'bot reports', 300),
            event('p1', 'bob_pk', 'person asks', 200),
          ],
          needsAction: const [],
          activity: const [],
          agentActivity: const [],
        ),
        overrides: [
          channelBotPubkeysProvider(
            'ch1',
          ).overrideWith((ref) async => {'bot_pk'}),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Agents').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('bot reports'), findsOneWidget);
    expect(find.textContaining('person asks'), findsNothing);
  });

  testWidgets('Threads filter shows a DM reply, not a later DM message', (
    tester,
  ) async {
    final dmChannel = Channel(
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
    FeedItem dmEvent(
      String id,
      String body,
      int age,
      List<List<String>> tags,
    ) => FeedItem(
      id: id,
      kind: 9,
      pubkey:
          'a11ce00000000000000000000000000000000000000000000000000000000000',
      content: body,
      createdAt: now - age,
      channelId: 'dm1',
      channelName: '',
      tags: tags,
      category: 'activity',
    );

    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: const [],
          needsAction: const [],
          activity: [
            dmEvent('dm-reply', 'reply in thread', 300, const [
              ['e', threadIdRoot1, '', 'root'],
              ['e', threadIdRoot1, '', 'reply'],
            ]),
            dmEvent('dm-top', 'later top level', 200, const []),
          ],
          agentActivity: const [],
        ),
        channels: [...testChannels, dmChannel],
      ),
    );
    await tester.pumpAndSettle();
    await _chooseActivityType(tester, 'Threads');

    expect(find.textContaining('reply in thread'), findsOneWidget);
    expect(find.textContaining('later top level'), findsNothing);
  });

  testWidgets(
    'reading a DM reply under Threads leaves other DM messages unread',
    (tester) async {
      final dmChannel = Channel(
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
      FeedItem dmEvent(String id, int age, List<List<String>> tags) => FeedItem(
        id: id,
        kind: 9,
        pubkey:
            'a11ce00000000000000000000000000000000000000000000000000000000000',
        content: 'dm body $id',
        createdAt: now - age,
        channelId: 'dm1',
        channelName: '',
        tags: tags,
        category: 'activity',
      );

      await tester.pumpWidget(
        await buildTestable(
          feed: HomeFeedResponse(
            mentions: const [],
            needsAction: const [],
            activity: [
              dmEvent('dm-top', 300, const []),
              dmEvent('dm-reply', 200, const [
                ['e', threadIdRoot1, '', 'root'],
                ['e', threadIdRoot1, '', 'reply'],
              ]),
            ],
            agentActivity: const [],
          ),
          channels: [...testChannels, dmChannel],
        ),
      );
      await tester.pumpAndSettle();
      await _chooseActivityType(tester, 'Threads');
      await tester.drag(
        find.byKey(const ValueKey('inbox-row-dm-reply')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(_unreadRow('dm-reply'), findsNothing);

      await _chooseActivityType(tester, 'All');
      expect(_unreadRow('dm-reply'), findsOneWidget);
    },
  );

  testWidgets(
    'reading a thread row under People leaves hidden agent replies unread',
    (tester) async {
      FeedItem threadEvent(String id, String pubkey, int age) => FeedItem(
        id: id,
        kind: 9,
        pubkey: pubkey,
        content: 'body $id',
        createdAt: now - age,
        channelId: 'ch1',
        channelName: 'general',
        tags: const [
          ['e', threadIdRoot1, '', 'root'],
          ['e', threadIdRoot1, '', 'reply'],
        ],
        category: 'mention',
      );

      await tester.pumpWidget(
        await buildTestable(
          knownAgentPubkeys: const {'agent_pk'},
          feed: HomeFeedResponse(
            mentions: [
              threadEvent('g1', 'agent_pk', 300),
              threadEvent('p1', 'bob_pk', 200),
            ],
            needsAction: const [],
            activity: const [],
            agentActivity: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> chooseSender(String label) async {
        await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await chooseSender('People');
      await tester.drag(
        find.byKey(const ValueKey('inbox-row-p1')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(_unreadRow('p1'), findsNothing);

      await chooseSender('Anyone');
      expect(_unreadRow('p1'), findsOneWidget);
      int? threadMarker() => ProviderScope.containerOf(
        tester.element(find.byType(ActivityPage)),
      ).read(readStateProvider).contexts[threadContextKey(threadIdRoot1)];
      // The synced marker stops short of the hidden agent reply.
      expect(threadMarker(), now - 301);

      await chooseSender('Agents');
      await tester.drag(
        find.byKey(const ValueKey('inbox-row-g1')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      // With the agent reply read too, the synced marker covers both.
      expect(threadMarker(), now - 200);
      await chooseSender('Anyone');
      expect(_unreadRow('p1'), findsNothing);
    },
  );

  testWidgets('sender filter preloads authors hidden under newer rows', (
    tester,
  ) async {
    final cache = _RecordingUserCacheNotifier(testUsers);
    FeedItem threadEvent(String id, String pubkey, int age) => FeedItem(
      id: id,
      kind: 9,
      pubkey: pubkey,
      content: 'body $id',
      createdAt: now - age,
      channelId: 'ch1',
      channelName: 'general',
      tags: const [
        ['e', threadIdRoot1, '', 'root'],
        ['e', threadIdRoot1, '', 'reply'],
      ],
      category: 'mention',
    );

    await tester.pumpWidget(
      await buildTestable(
        feed: HomeFeedResponse(
          mentions: [
            threadEvent('g1', 'owned_agent_pk', 300),
            threadEvent('p1', 'bob_pk', 200),
          ],
          needsAction: const [],
          activity: const [],
          agentActivity: const [],
        ),
        userCache: () => cache,
      ),
    );
    await tester.pumpAndSettle();
    expect(cache.preloaded, isNot(contains('owned_agent_pk')));

    await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Agents').last);
    await tester.pumpAndSettle();

    expect(cache.preloaded, contains('owned_agent_pk'));
  });

  testWidgets('Unread heading precedes unread rows and read rows follow', (
    tester,
  ) async {
    await tester.pumpWidget(
      await buildTestable(
        // ch1 fully read; ch2 (thread) unread.
        readContexts: {'ch1': now},
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.byKey(const ValueKey('inbox-row-a1'))).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('inbox-row-ag1'))).dy,
      ),
    );
    expect(_unreadRow('m1'), findsNothing);
    expect(_unreadRow('ag1'), findsNothing);
    expect(_unreadRow('a1'), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('Unread')).dy,
      lessThanOrEqualTo(tester.getTopLeft(_unreadRow('a1')).dy),
    );
  });

  testWidgets(
    'chronological Activity does not imply a contiguous unread boundary',
    (tester) async {
      await tester.pumpWidget(
        await buildTestable(
          // Mention (2m ago) and agent (1m ago) unread; thread (1h ago) read.
          readContexts: {'thread:$threadIdRoot1': now, 'ch2': now},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('New'), findsNothing);
    },
  );

  testWidgets('tabs switch sources and show empty states', (tester) async {
    await tester.pumpWidget(await buildTestable());
    await tester.pumpAndSettle();

    await _chooseActivityType(tester, 'Mentions');
    await tester.pumpAndSettle();

    expect(find.textContaining('Hey check this out'), findsOneWidget);
    expect(find.textContaining('Deployed the fix'), findsNothing);
    expect(find.textContaining('Job completed successfully'), findsNothing);

    await _chooseActivityType(tester, 'DMs');
    await tester.pumpAndSettle();

    expect(find.text('No direct messages yet'), findsOneWidget);
  });

  testWidgets('an idle reminder list shows a reminder coming due', (
    tester,
  ) async {
    final dueAt = clock.now().millisecondsSinceEpoch ~/ 1000 + 90;
    await tester.pumpWidget(
      await buildTestable(
        reminders: [
          Reminder(
            id: 'reminder-soon',
            notBefore: dueAt,
            status: 'pending',
            target: null,
            note: 'Call back',
            createdAt: dueAt - 600,
            eventId: 'reminder-event-soon',
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _chooseActivityType(tester, 'Reminders');
    expect(find.textContaining('Due '), findsOneWidget);
    expect(find.text('Due now'), findsNothing);

    await tester.pump(const Duration(minutes: 2));
    await tester.pump();
    expect(find.text('Due now'), findsOneWidget);
  });

  testWidgets('older read activity groups by weekday, last week and month', (
    tester,
  ) async {
    final day = DateTime(2026, 12, 15, 12);
    await withClock(Clock.fixed(day), () async {
      await tester.binding.setSurfaceSize(const Size(420, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        await buildTestable(
          readContexts: {'ch1': day.millisecondsSinceEpoch ~/ 1000},
          feed: HomeFeedResponse(
            mentions: [
              for (final age in [4, 8, 10, 30])
                FeedItem(
                  id: 'm$age',
                  kind: 9,
                  pubkey: testMention.pubkey,
                  content: 'Update $age',
                  createdAt:
                      day
                          .subtract(Duration(days: age))
                          .millisecondsSinceEpoch ~/
                      1000,
                  channelId: 'ch1',
                  channelName: 'general',
                  tags: const [],
                  category: 'mention',
                ),
            ],
            needsAction: const [],
            activity: const [],
            agentActivity: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final title in ['Friday', 'Last week', 'November']) {
        expect(find.byKey(ValueKey('activity-section-$title')), findsOneWidget);
      }
    });
  });

  testWidgets('read activity moves from Today to Yesterday at midnight', (
    tester,
  ) async {
    // A fixed local evening, so the run never starts just after midnight.
    final start = tester.binding.clock.now();
    final evening = DateTime(2026, 6, 1, 23, 58);
    final pinned = Clock(
      () => evening.add(tester.binding.clock.now().difference(start)),
    );
    await withClock(pinned, () async {
      final now = clock.now();
      await tester.pumpWidget(
        await buildTestable(
          readContexts: {'ch1': now.millisecondsSinceEpoch ~/ 1000},
          feed: HomeFeedResponse(
            mentions: [
              FeedItem(
                id: 'm1',
                kind: 9,
                pubkey: testMention.pubkey,
                content: 'Late question',
                createdAt: now.millisecondsSinceEpoch ~/ 1000 - 60,
                channelId: 'ch1',
                channelName: 'general',
                tags: const [],
                category: 'mention',
              ),
            ],
            needsAction: const [],
            activity: const [],
            agentActivity: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      String timestamp() => tester
          .widget<Text>(find.byKey(const ValueKey('activity-timestamp-m1')))
          .data!;
      final originalTime = timestamp();
      expect(
        find.byKey(const ValueKey('activity-section-Today')),
        findsOneWidget,
      );

      final midnight = DateTime(now.year, now.month, now.day + 1);
      await tester.pump(midnight.difference(clock.now()));
      await tester.pump();
      expect(timestamp(), originalTime);
      expect(
        find.byKey(const ValueKey('activity-section-Yesterday')),
        findsOneWidget,
      );
    });
  });

  testWidgets('sender menu supports accessibility text scaling', (
    tester,
  ) async {
    await tester.pumpWidget(
      await buildTestable(textScaler: const TextScaler.linear(3)),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('activity-sender-menu')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('activity-sender-popover')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens a thread reply at the referenced message', (tester) async {
    final dmChannel = Channel(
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
    // A DM reply must still open its thread: the DM timeline hides replies.
    for (final scenario in [
      (channel: 'ch1', wide: false),
      (channel: 'dm1', wide: false),
      (channel: 'ch1', wide: true),
    ]) {
      final channelId = scenario.channel;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = scenario.wide
          ? const Size(1100, 800)
          : const Size(800, 600);
      addTearDown(tester.view.reset);
      final threadMention = FeedItem(
        id: 'reply-event',
        kind: 9,
        pubkey:
            'a11ce00000000000000000000000000000000000000000000000000000000000',
        content: 'Reply in a thread',
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        channelId: channelId,
        channelName: 'general',
        tags: const [
          ['e', threadIdThreadDashRoot, '', 'root'],
          ['e', threadIdParentDashReply, '', 'reply'],
        ],
        category: 'mention',
      );
      final feed = HomeFeedResponse(
        mentions: [threadMention],
        needsAction: const [],
        activity: const [],
        agentActivity: const [],
      );

      await tester.pumpWidget(
        await buildTestable(
          withPane: scenario.wide,
          feed: feed,
          channels: [...testChannels, dmChannel],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('inbox-row-reply-event')));
      await tester.pumpAndSettle();

      final page = tester.widget<ChannelDetailPage>(
        find.byType(ChannelDetailPage),
      );
      expect(page.channel.id, channelId);
      expect(page.initialThreadRootId, threadIdParentDashReply);
      expect(page.initialMessageId, 'reply-event');
      // The thread is the page itself, so one Back returns to Activity.
      expect(
        page.initialThreadRouteBehavior,
        InitialThreadRouteBehavior.inPlace,
      );
      if (scenario.wide) {
        final controller = ConversationPaneScope.maybeOf(
          tester.element(find.byType(ChannelDetailPage)),
        )!;
        final previousKey = controller.selectionKey;
        await tester.tap(find.byKey(const ValueKey('inbox-row-reply-event')));
        await tester.pumpAndSettle();
        expect(controller.selectedId, 'reply-event');
        expect(controller.selectionKey, isNot(previousKey));
        expect(
          tester
              .widget<ChannelDetailPage>(find.byType(ChannelDetailPage))
              .initialThreadRootId,
          threadIdParentDashReply,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('Threads checks senders only for eligible conversations', (
    tester,
  ) async {
    final feed = _FakeActivityNotifier(
      HomeFeedResponse(
        mentions: const [],
        needsAction: const [],
        activity: [testThreadReply],
        agentActivity: const [],
      ),
    );
    var rosterReads = 0;
    await tester.pumpWidget(
      await buildTestable(
        activityNotifier: () => feed,
        overrides: [
          channelMembersProvider('ch1').overrideWith((ref) async {
            rosterReads++;
            return const <ChannelMember>[];
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _chooseActivityType(tester, 'Threads');
    // Deliver the mention after leaving All, where its row would need the roster.
    feed.replace(
      HomeFeedResponse(
        mentions: [testMention],
        needsAction: const [],
        activity: [testThreadReply],
        agentActivity: const [],
      ),
    );
    await tester.pumpAndSettle();
    for (final sender in ['People', 'Agents']) {
      await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
      await tester.pumpAndSettle();
      final option = find.descendant(
        of: find.byKey(const ValueKey('activity-sender-popover')),
        matching: find.text(sender),
      );
      await tester.tapAt(tester.getCenter(option));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Deployed the fix'),
        sender == 'People' ? findsOneWidget : findsNothing,
      );
      expect(find.textContaining('Hey check this out'), findsNothing);
      expect(rosterReads, 0, reason: sender);
    }
  });

  testWidgets('Unread section keeps read history visible without a chip', (
    tester,
  ) async {
    await tester.pumpWidget(await buildTestable(readContexts: {'ch1': now}));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('activity-options-menu')), findsNothing);
    expect(find.text('Mark all as read'), findsNothing);
    expect(find.byKey(const ValueKey('activity-unread-filter')), findsNothing);
    expect(
      find.byKey(const ValueKey('activity-section-Unread')),
      findsOneWidget,
    );
    expect(find.textContaining('Deployed the fix'), findsOneWidget);
    expect(find.textContaining('Hey check this out'), findsOneWidget);
    expect(find.textContaining('Job completed successfully'), findsOneWidget);
  });

  testWidgets('filtered Solo reads only the displayed agent', (tester) async {
    final sender = ValueNotifier('Agents');
    addTearDown(sender.dispose);
    await tester.pumpWidget(
      await buildTestable(
        senderFilter: sender,
        knownAgentPubkeys: {'agent_pk'},
        groups: Provider<List<AttentionGroup>?>(
          (_) => [
            (
              events: [testAgent],
              soloMarks: {'ag1': testAgent.createdAt, 'person': now - 400},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(_unreadRow('ag1'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    final reads = ProviderScope.containerOf(
      tester.element(find.byType(ActivityPage)),
    ).read(readStateProvider).contexts;
    expect(reads, {'msg:ag1': testAgent.createdAt});
  });

  testWidgets('Solo coverage stays separate from unread agent activity', (
    tester,
  ) async {
    final groups = Provider<List<AttentionGroup>?>(
      (ref) => [
        (
          events: [testMention],
          soloMarks: {'m1': testMention.createdAt, 'older': now - 400},
        ),
      ],
    );
    await tester.pumpWidget(await buildTestable(groups: groups));
    await tester.pumpAndSettle();
    Future<void> action(String id, String label) async {
      await tester.longPress(find.byKey(ValueKey('inbox-row-$id')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(label),
        ),
      );
      await tester.pumpAndSettle();
    }

    expect(_unreadRow('ag1'), findsOneWidget);
    await action('m1', 'Mark as read');
    final reads = ProviderScope.containerOf(
      tester.element(find.byType(ActivityPage)),
    ).read(readStateProvider).contexts;
    expect(reads['msg:m1'], testMention.createdAt);
    expect(reads['msg:older'], now - 400);
    expect(reads['ch1'], isNull);
    await action('ag1', 'Mark as read');
    expect(_unreadRow('ag1'), findsNothing);
    await action('ag1', 'Mark unread');
    expect(_unreadRow('ag1'), findsOneWidget);
  });

  testWidgets('filtered older mention keeps the full thread baseline', (
    tester,
  ) async {
    final mention = FeedItem(
      id: 'older',
      kind: 9,
      pubkey: testMention.pubkey,
      content: 'Older mention',
      createdAt: now - 4000,
      channelId: 'ch2',
      channelName: 'engineering',
      tags: testThreadReply.tags,
      category: 'mention',
    );
    final filter = ValueNotifier(InboxFilter.mention);
    addTearDown(filter.dispose);
    await tester.pumpWidget(
      await buildTestable(
        typeFilter: filter,
        groups: Provider<List<AttentionGroup>?>((_) => []),
        feed: HomeFeedResponse(
          mentions: [mention],
          activity: [testThreadReply],
          needsAction: [],
          agentActivity: [],
        ),
        readContexts: {
          'msg:older': mention.createdAt,
          'msg:a1': testThreadReply.createdAt,
        },
      ),
    );
    await tester.pumpAndSettle();
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ActivityPage)),
    );
    final subscription = scope.listen(inboxUnreadProvider, (_, _) {});
    await tester.longPress(find.byKey(const ValueKey('inbox-row-older')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Mark unread'),
      ),
    );
    await tester.pumpAndSettle();
    expect(scope.read(inboxLocalStateProvider).unreadBaselines, {
      'older': testThreadReply.createdAt,
    });
    expect(_unreadRow('older'), findsOneWidget);
    subscription.close();
  });

  testWidgets('long-press mark unread reopens a read row', (tester) async {
    await tester.pumpWidget(
      await buildTestable(
        readContexts: {'ch1': now, 'ch2': now, 'thread:$threadIdRoot1': now},
      ),
    );
    await tester.pumpAndSettle();

    expect(_unreadRow('m1'), findsNothing);

    await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Mark unread'),
      ),
    );
    await tester.pumpAndSettle();

    expect(_unreadRow('m1'), findsOneWidget);
  });

  testWidgets('reading one row keeps another row\'s mark unread in the same '
      'channel', (tester) async {
    await tester.pumpWidget(
      await buildTestable(
        readContexts: {'ch1': now, 'ch2': now, 'thread:$threadIdRoot1': now},
      ),
    );
    await tester.pumpAndSettle();

    Future<void> rowAction(String id, String action) async {
      await tester.longPress(find.byKey(ValueKey('inbox-row-$id')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(action),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Two top-level rows in ch1, both already read through the channel.
    await rowAction('m1', 'Mark unread');
    await rowAction('ag1', 'Mark unread');
    expect(_unreadRow('ag1'), findsOneWidget);

    await rowAction('m1', 'Mark as read');
    expect(_unreadRow('m1'), findsNothing);
    expect(_unreadRow('ag1'), findsOneWidget);
  });

  testWidgets('long-press follows a thread and sets a reminder', (
    tester,
  ) async {
    final reminders = _CapturingReminderService();
    final remindersNotifier = _FakeRemindersNotifier(const []);
    await tester.pumpWidget(
      await buildTestable(
        remindersNotifier: () => remindersNotifier,
        overrides: [
          reminder.reminderServiceProvider.overrideWithValue(reminders),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ActivityPage)),
    );
    Finder sheetText(String text) => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text(text),
    );

    // A thread row follows its root, and the menu then offers unfollow.
    await tester.longPress(find.byKey(const ValueKey('inbox-row-a1')));
    await tester.pumpAndSettle();
    await tester.tap(sheetText('Follow thread'));
    await tester.pumpAndSettle();
    expect(
      container.read(threadFollowsProvider).isFollowing(threadIdRoot1),
      isTrue,
    );

    await tester.longPress(find.byKey(const ValueKey('inbox-row-a1')));
    await tester.pumpAndSettle();
    expect(sheetText('Follow thread'), findsNothing);
    await tester.tap(sheetText('Unfollow thread'));
    await tester.pumpAndSettle();
    expect(
      container.read(threadFollowsProvider).isFollowing(threadIdRoot1),
      isFalse,
    );

    // A top-level row follows the message itself as a potential thread head.
    await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
    await tester.pumpAndSettle();
    await tester.tap(sheetText('Follow thread'));
    await tester.pumpAndSettle();
    expect(container.read(threadFollowsProvider).isFollowing('m1'), isTrue);

    // Remind me opens the shared reminder sheet for the row's message.
    await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
    await tester.pumpAndSettle();
    await tester.tap(sheetText('Remind me'));
    await tester.pumpAndSettle();
    expect(find.text('Remind me about this message'), findsOneWidget);
    await tester.tap(find.text('In 1 hour'));
    await tester.pumpAndSettle();

    final first = reminders.saved.single;
    expect(first.content['target'], {
      'eventId': 'm1',
      'channelId': 'ch1',
      'preview': 'Hey check this out',
      'authorPubkey':
          'a11ce00000000000000000000000000000000000000000000000000000000000',
    });
    expect(first.content['status'], 'pending');
    expect(first.content.containsKey('label'), isFalse);
    // A new reminder gets a fresh random `d` tag.
    expect(first.dTag, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(find.text('Reminder set'), findsOneWidget);
    expect(remindersNotifier.refreshes, 1);
  });

  testWidgets('long-press reschedules an existing reminder instead of adding '
      'one, keeping its note and label', (tester) async {
    final reminders = _CapturingReminderService();
    // An undated saved item another client labeled, and a dated reminder
    // with a note and no label.
    final bookmark = Reminder(
      id: 'reminder-d1',
      notBefore: null,
      status: 'pending',
      target: const ReminderTarget(
        eventId: 'm1',
        channelId: 'ch1',
        preview: 'Hey check this out',
        authorPubkey:
            'a11ce00000000000000000000000000000000000000000000000000000000000',
      ),
      note: 'Reply after standup',
      label: 'bookmark',
      createdAt: now - 60,
      eventId: 'reminder-event-1',
    );
    final unlabeled = Reminder(
      id: 'reminder-d2',
      notBefore: now + 600,
      status: 'pending',
      target: const ReminderTarget(
        eventId: 'a1',
        channelId: 'ch2',
        preview: 'Deployed the fix',
        authorPubkey: 'bob_pk',
      ),
      note: 'Check the dashboards',
      createdAt: now - 60,
      eventId: 'reminder-event-2',
    );
    final remindersNotifier = _FakeRemindersNotifier(
      [bookmark, unlabeled],
      heads: {'reminder-d1': 'bookmark'},
    );
    await tester.pumpWidget(
      await buildTestable(
        remindersNotifier: () => remindersNotifier,
        overrides: [
          reminder.reminderServiceProvider.overrideWithValue(reminders),
        ],
      ),
    );
    await tester.pumpAndSettle();

    Future<void> remindInAnHour(String rowId) async {
      await tester.longPress(find.byKey(ValueKey('inbox-row-$rowId')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remind me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('In 1 hour'));
      await tester.pumpAndSettle();
    }

    await remindInAnHour('m1');
    final saved = reminders.saved.single;
    expect(saved.dTag, 'reminder-d1');
    expect(saved.notBefore, greaterThan(now));
    expect(saved.content['note'], 'Reply after standup');
    expect(saved.content['status'], 'pending');
    expect(saved.content['label'], 'bookmark');
    expect(find.text('Reminder updated'), findsOneWidget);

    await remindInAnHour('a1');
    final second = reminders.saved.last;
    expect(second.dTag, 'reminder-d2');
    expect(second.content['note'], 'Check the dashboards');
    expect(second.content.containsKey('label'), isFalse);
    expect(remindersNotifier.currentLabelCalls, ['reminder-d1']);
  });

  group('rescheduling a labeled reminder keeps the relay head label', () {
    Reminder bookmarked() => Reminder(
      id: 'reminder-d1',
      notBefore: null,
      status: 'pending',
      target: const ReminderTarget(
        eventId: 'm1',
        channelId: 'ch1',
        preview: 'Hey check this out',
        authorPubkey:
            'a11ce00000000000000000000000000000000000000000000000000000000000',
      ),
      note: 'Reply after standup',
      label: 'bookmark',
      createdAt: now - 60,
      eventId: 'reminder-event-1',
    );

    Future<_CapturingReminderService> rescheduleWithHead(
      WidgetTester tester,
      Object? head,
    ) async {
      final reminders = _CapturingReminderService();
      await tester.pumpWidget(
        await buildTestable(
          remindersNotifier: () => _FakeRemindersNotifier(
            [bookmarked()],
            heads: {'reminder-d1': head},
          ),
          overrides: [
            reminder.reminderServiceProvider.overrideWithValue(reminders),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remind me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('In 1 hour'));
      await tester.pumpAndSettle();
      return reminders;
    }

    testWidgets('a label removed elsewhere stays removed', (tester) async {
      final reminders = await rescheduleWithHead(tester, null);
      final saved = reminders.saved.single;
      expect(saved.dTag, 'reminder-d1');
      expect(saved.content['note'], 'Reply after standup');
      expect(saved.content.containsKey('label'), isFalse);
    });

    testWidgets('a label changed elsewhere keeps the new label', (
      tester,
    ) async {
      final reminders = await rescheduleWithHead(tester, 'read-later');
      expect(reminders.saved.single.content['label'], 'read-later');
    });

    testWidgets('a failed head read publishes nothing', (tester) async {
      final reminders = await rescheduleWithHead(
        tester,
        Exception('relay unavailable'),
      );
      expect(reminders.saved, isEmpty);
      expect(find.text('Couldn’t set reminder. Try again.'), findsOneWidget);
    });
  });

  testWidgets('long-press offers Follow in a Solo chat only inside a thread', (
    tester,
  ) async {
    Channel solo(String id) => Channel(
      id: id,
      name: 'Notes',
      channelType: 'stream',
      visibility: 'private',
      description: '',
      createdBy: 'x',
      createdAt: DateTime(2025),
      memberCount: 1,
      isMember: true,
      labels: const ['buzz.solo'],
    );
    await tester.pumpWidget(
      await buildTestable(channels: [solo('ch1'), solo('ch2')]),
    );
    await tester.pumpAndSettle();

    // A top-level Solo message is part of the continuous chat.
    await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
    await tester.pumpAndSettle();
    expect(find.text('Open conversation'), findsOneWidget);
    expect(find.text('Follow thread'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('inbox-row-a1')));
    await tester.pumpAndSettle();
    expect(find.text('Follow thread'), findsOneWidget);
  });

  testWidgets('long-press hides reminders when signed out', (tester) async {
    await tester.pumpWidget(
      await buildTestable(
        overrides: [reminder.reminderServiceProvider.overrideWithValue(null)],
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('inbox-row-m1')));
    await tester.pumpAndSettle();
    expect(find.text('Follow thread'), findsOneWidget);
    expect(find.text('Remind me'), findsNothing);
  });

  testWidgets('iOS Reduce Motion keeps partial swipe feedback at full size', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(await buildTestable());
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(_unreadRow('m1')));
    await drag.moveBy(const Offset(-50, 0));
    await drag.moveBy(const Offset(-120, 0));
    await tester.pump();
    final feedback = find.byKey(const ValueKey('inbox-swipe-background-m1'));
    final scale = tester.widget<Transform>(
      find.descendant(of: feedback, matching: find.byType(Transform)).first,
    );
    expect(scale.transform.getMaxScaleOnAxis(), 1);
    expect(scale.transform.entry(0, 0), 1);
    await drag.up();
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final direction in TextDirection.values) {
    testWidgets(
      'Activity shares the Summary ring and snaps back on a short swipe (${direction.name})',
      (tester) async {
        await tester.pumpWidget(
          await buildTestable(
            textDirection: direction,
            readContexts: {
              'ch1': now,
              'ch2': now,
              'thread:$threadIdRoot1': now,
            },
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('inbox-row-m1'));
        final origin = tester.getCenter(row);
        final sign = direction == TextDirection.ltr ? -1.0 : 1.0;
        final drag = await tester.startGesture(origin);
        await drag.moveBy(Offset(50 * sign, 0));
        await drag.moveBy(Offset(120 * sign, 0));
        await tester.pump();
        expect((tester.getCenter(row).dx - origin.dx) * sign, greaterThan(0));
        final action = find.byKey(const ValueKey('inbox-swipe-background-m1'));
        expect(
          find.descendant(of: action, matching: find.text('Mark unread')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: action, matching: find.byType(Material)),
          findsNothing,
        );
        final ring = find.descendant(
          of: action,
          matching: find.byType(CircularProgressIndicator),
        );
        expect(
          tester.widget<CircularProgressIndicator>(ring).value,
          inExclusiveRange(0, 1),
        );
        await drag.up();
        await tester.pumpAndSettle();
        expect(tester.getCenter(row), origin);
        if (ring.evaluate().isNotEmpty) {
          expect(tester.widget<CircularProgressIndicator>(ring).value, 0);
        }
        expect(_unreadRow('m1'), findsNothing);
      },
    );
  }

  testWidgets('commits the inbox read-state action past the swipe threshold', (
    tester,
  ) async {
    await tester.pumpWidget(
      await buildTestable(
        readContexts: {'ch1': now, 'ch2': now, 'thread:$threadIdRoot1': now},
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('inbox-row-m1'));
    await tester.drag(row, const Offset(-500, 0));
    await tester.pumpAndSettle();

    expect(_unreadRow('m1'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('inbox-swipe-background-m1')),
      findsNothing,
    );
  });

  testWidgets('falls back to a compact npub when user is not cached', (
    tester,
  ) async {
    await tester.pumpWidget(await buildTestable(users: const {}));
    await tester.pumpAndSettle();

    // Sender label falls back to the compact npub of the author's key.
    expect(
      find.text(
        'a11ce00000000000000000000000000000000000000000000000000000000000',
      ),
      findsNothing,
    );
    expect(find.text('npub15yw\u2026ccpw'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
  });

  group('replies also sent to the channel', () {
    const alice =
        'a11ce00000000000000000000000000000000000000000000000000000000000';
    final olderMention = FeedItem(
      id: 'm-old',
      kind: 9,
      pubkey: alice,
      content: 'older mention elsewhere',
      createdAt: now - 500,
      channelId: 'ch1',
      channelName: 'general',
      tags: const [],
      category: 'mention',
    );
    FeedItem reply(String id, int age, {bool sentToChannel = false}) =>
        FeedItem(
          id: id,
          kind: 9,
          pubkey: 'bob_pk',
          content: 'reply $id',
          createdAt: now - age,
          channelId: 'ch1',
          channelName: 'general',
          tags: [
            const ['e', threadIdRoot1, '', 'root'],
            const ['e', threadIdRoot1, '', 'reply'],
            if (sentToChannel) const ['broadcast', '1'],
          ],
          category: 'activity',
        );
    final broadcast = reply('bc', 200, sentToChannel: true);
    final ordinary = reply('r2', 100);
    HomeFeedResponse feedOf(List<FeedItem> activity) => HomeFeedResponse(
      mentions: [olderMention],
      needsAction: const [],
      activity: activity,
      agentActivity: const [],
    );

    // Marking the row read reads each reply also sent to the channel by its
    // own mark, never the channel marker, so the older mention stays unread.
    for (final scenario in [
      (
        name: 'a row of only that reply',
        activity: [broadcast],
        row: 'bc',
        people: false,
        thread: false,
      ),
      (
        name: 'a thread row with an ordinary reply',
        activity: [broadcast, ordinary],
        row: 'r2',
        people: false,
        thread: true,
      ),
      (
        name: 'a sender-filtered row of only that reply',
        activity: [broadcast],
        row: 'bc',
        people: true,
        thread: false,
      ),
    ]) {
      testWidgets('Mark read on ${scenario.name} keeps other unread', (
        tester,
      ) async {
        await tester.pumpWidget(
          await buildTestable(feed: feedOf(scenario.activity)),
        );
        await tester.pumpAndSettle();
        if (scenario.people) {
          await tester.tap(find.byKey(const ValueKey('activity-sender-menu')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('People').last);
          await tester.pumpAndSettle();
        }

        final row = find.byKey(ValueKey('inbox-row-${scenario.row}'));
        await tester.drag(row, const Offset(-500, 0));
        await tester.pumpAndSettle();

        final contexts = ProviderScope.containerOf(
          tester.element(find.byType(ActivityPage)),
        ).read(readStateProvider).contexts;
        expect(contexts[msgContextKey('bc')], broadcast.createdAt);
        expect(contexts.containsKey('ch1'), isFalse);
        expect(
          contexts[threadContextKey(threadIdRoot1)],
          scenario.thread ? ordinary.createdAt : isNull,
        );
        expect(_unreadRow('m-old'), findsOneWidget);
      });
    }

    testWidgets('a thread row led by that reply opens the thread', (
      tester,
    ) async {
      await tester.pumpWidget(
        await buildTestable(feed: feedOf([broadcast, ordinary])),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('inbox-row-r2')));
      await tester.pumpAndSettle();

      final page = tester.widget<ChannelDetailPage>(
        find.byType(ChannelDetailPage),
      );
      expect(page.initialMessageId, 'bc');
      expect(page.initialThreadRootId, threadIdRoot1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });
}

class _FakeActivityNotifier extends ActivityNotifier {
  final HomeFeedResponse _feed;
  _FakeActivityNotifier(this._feed);

  void replace(HomeFeedResponse feed) => state = AsyncData(feed);

  @override
  Future<HomeFeedResponse> build() async => _feed;
}

class _PendingActivityNotifier extends ActivityNotifier {
  @override
  Future<HomeFeedResponse> build() => Completer<HomeFeedResponse>().future;
}

class _ErrorActivityNotifier extends ActivityNotifier {
  @override
  Future<HomeFeedResponse> build() => Future.error('Connection refused');
}

class _FakeChannelsNotifier extends ChannelsNotifier {
  @override
  bool hasCompleteUnreadWindow(String id) => true;
  final List<Channel> _channels;
  @override
  final Set<String> hiddenDmIds;
  _FakeChannelsNotifier(this._channels, this.hiddenDmIds);

  @override
  Future<List<Channel>> build() async => _channels;
}

class _FakeUserCacheNotifier extends UserCacheNotifier {
  final Map<String, UserProfile> _users;
  _FakeUserCacheNotifier(this._users);

  @override
  Map<String, UserProfile> build() => _users;
}

class _RecordingUserCacheNotifier extends _FakeUserCacheNotifier {
  _RecordingUserCacheNotifier(super._users);
  final preloaded = <String>{};

  @override
  Future<bool> preload(List<String> pubkeys) async {
    preloaded.addAll(pubkeys);
    return true;
  }
}

class _FakeReadStateNotifier extends ReadStateNotifier {
  final Map<String, int> _contexts;
  final Map<String, String> forced;
  _FakeReadStateNotifier(this._contexts, this.forced);

  @override
  ReadStateState build() => ReadStateState(
    isReady: true,
    pubkey: 'me_pk',
    contexts: Map.unmodifiable(_contexts),
    forcedUnreadContexts: forced,
    version: 1,
  );

  @override
  void markMessagesRead(Map<String, int> messages) {
    for (final mark in messages.entries) {
      markContextRead('msg:${mark.key}', mark.value, explicit: true);
    }
  }

  @override
  void markContextRead(
    String contextId,
    int unixTimestamp, {
    bool clearForcedMessages = false,
    bool explicit = false,
    bool fromReadingDwell = false,
  }) {
    state = state.copyWithContext(contextId, unixTimestamp);
  }

  @override
  Future<bool> setThreadFollow(
    String channelId,
    String rootId,
    bool follow,
  ) async {
    state = ReadStateState(
      isReady: state.isReady,
      pubkey: state.pubkey,
      contexts: state.contexts,
      version: state.version + 1,
      forcedUnreadContexts: state.forcedUnreadContexts,
      threadFollows: {
        ...state.threadFollows,
        threadFollowKey(channelId, rootId): (follow: follow, at: 1),
      },
      threadFollowsIncomplete: false,
    );
    return true;
  }
}

class _FakeRemindersNotifier extends RemindersNotifier {
  final List<Reminder> _reminders;
  _FakeRemindersNotifier(this._reminders, {this.heads = const {}});

  int refreshes = 0;

  /// The relay's current head label per `d` tag; an [Exception] value makes
  /// [currentLabel] throw it. A missing key reads as no head.
  final Map<String, Object?> heads;
  final currentLabelCalls = <String>[];

  @override
  Future<String?> currentLabel(String dTag) async {
    currentLabelCalls.add(dTag);
    final head = heads[dTag];
    if (head is Exception) throw head;
    return head as String?;
  }

  @override
  Future<List<Reminder>> build() async => _reminders;

  @override
  Future<void> refresh() async => refreshes++;
}

class _FakeComposeDraftsNotifier extends ComposeDraftsNotifier {
  final List<ComposeDraft> _drafts;
  _FakeComposeDraftsNotifier(this._drafts);

  @override
  String get scope => 'test';

  @override
  List<ComposeDraft> build() => _drafts;
}

/// The real [reminder.ReminderService] over a relay that records what it
/// would publish, so tests read back the decrypted reminder it wrote.
class _CapturingReminderService extends reminder.ReminderService {
  final _RecordingReminderRelay _relay;
  final reminder.ReminderCrypto _crypto;

  _CapturingReminderService._(this._relay, this._crypto)
    : super(signedEventRelay: _relay, crypto: _crypto);

  factory _CapturingReminderService() {
    final keys = nostr.Keys.generate();
    return _CapturingReminderService._(
      _RecordingReminderRelay(keys.nsec),
      reminder.ReminderCrypto(keys.nsec, keys.public),
    );
  }

  /// Each published reminder: its tags and decrypted JSON content.
  List<({String dTag, int notBefore, Map<String, dynamic> content})>
  get saved => [
    for (final event in _relay.submitted)
      (
        dTag: event.tags.firstWhere((tag) => tag.first == 'd')[1],
        notBefore: int.parse(
          event.tags.firstWhere((tag) => tag.first == 'not_before')[1],
        ),
        content:
            jsonDecode(_crypto.decrypt(event.content)) as Map<String, dynamic>,
      ),
  ];
}

class _RecordingReminderRelay extends SignedEventRelay {
  _RecordingReminderRelay(String nsec)
    : super(session: RelaySessionNotifier(), nsec: nsec);

  final submitted = <({String content, List<List<String>> tags})>[];

  @override
  Future<NostrEvent> submit({
    required int kind,
    required String content,
    required List<List<String>> tags,
    int? createdAt,
    FutureOr<void> Function(NostrEvent event)? onSigned,
    Future<bool> Function()? mayPublish,
  }) async {
    submitted.add((content: content, tags: tags));
    return NostrEvent(
      id: 'ok',
      pubkey: '',
      createdAt: 0,
      kind: kind,
      tags: const [],
      content: '',
      sig: '',
    );
  }
}

class _HeldDmActions extends Fake implements ChannelActions {
  final result = Completer<Channel>();
  bool started = false;

  @override
  Future<Channel> openDm({
    required List<String> pubkeys,
    bool waitForChannelList = true,
    bool includeHistory = false,
  }) {
    started = true;
    return result.future;
  }
}
