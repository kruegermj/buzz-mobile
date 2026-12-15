import 'dart:math' as math;

import 'package:buzz/features/home/catch_up_page.dart';
import '../../helpers/widget_helpers.dart';

import 'package:buzz/shared/widgets/navigation_backdrop.dart';
import 'package:buzz/shared/widgets/ios_glass_navigation_button.dart';
import 'package:buzz/features/channels/channel_sections/section_show_more.dart';
import 'package:buzz/features/channels/open_conversation.dart';
import 'package:buzz/shared/widgets/app_list.dart';
import 'package:buzz/shared/widgets/section_state_chevron.dart';
import 'package:buzz/shared/widgets/anchored_popover_menu.dart';
import 'package:buzz/shared/widgets/filter_chip_bar.dart';
import 'package:buzz/shared/widgets/unread_count_badge.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/features/channels/channel_filter/channel_filter_activity.dart';
import 'package:buzz/features/channels/channel_filter/channel_filter_provider.dart';
import 'package:buzz/features/channels/channel_filter/channel_filter_manager.dart';
import 'package:buzz/features/channels/channel_filter/channel_filter_store.dart';
import 'package:buzz/features/channels/channel_sort/channel_sort_manager.dart';
import 'package:buzz/shared/hosted/known_community_sync_provider.dart';
import 'package:buzz/shared/widgets/ios_message_create_button.dart';
import 'package:buzz/shared/hosted/browser_auth.dart';
import 'package:buzz/shared/hosted/builderlab_account.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/hosted/known_communities_provider.dart';
import 'package:buzz/shared/hosted/organization_sign_in.dart';
import 'package:buzz/features/agents/agents_page.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_sections/section_reorder_sheet.dart';
import 'package:buzz/features/channels/conversation_row_icon.dart';
import 'package:buzz/features/channels/me/me_page.dart';
import 'package:buzz/features/channels/me/me_unread_provider.dart';
import 'package:buzz/shared/shortcuts/keyboard_shortcuts.dart';

import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:buzz/shared/read_state/read_state_storage.dart';
import 'package:buzz/shared/read_state/read_state_format.dart';
import 'package:buzz/features/home/home_page.dart';
import 'package:buzz/features/home/messages_navigation_bar.dart';
import 'package:buzz/shared/widgets/app_route_observer.dart';
import 'package:buzz/features/pairing/pairing_provider.dart';
import 'package:buzz/shared/community/paired_community_landing.dart';

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:buzz/shared/channels/channel_list_snapshot.dart';

import '../profile/presence_snapshot_test.dart'
    show PresenceTestRelay, presenceEvent;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';

import 'package:buzz/shared/widgets/buzz_sheet_header.dart';
import 'package:buzz/shared/widgets/concentric_sheet_surface.dart';
import 'package:flutter/rendering.dart';
import 'package:buzz/shared/community/community_membership_provider.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/navigation_control_finders.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:buzz/features/channels/channel_stars/channel_stars_provider.dart';
import 'package:buzz/features/channels/channel_stars/channel_stars_storage.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/channel_sort/channel_sort_provider.dart';
import 'package:buzz/features/channels/channel_sort/channel_sort_storage.dart';
import 'package:buzz/features/channels/channels_page/messages_display.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_actions_sheet.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/channel_sections/channel_sections_provider.dart';
import 'package:buzz/features/channels/channel_sections/workspace_layout.dart';
import 'package:buzz/features/channels/channel_sections/channel_sections_storage.dart';
import 'package:buzz/features/channels/channels_page.dart';
import 'package:buzz/features/channels/mentions/mention_ranking.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/features/channels/unread_badge/observed_unread_event.dart';
import 'package:buzz/features/pairing/pairing_page.dart';
import 'package:buzz/features/pairing/pairing_qr_scanner.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/features/profile/presence_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/utils/string_utils.dart';
import 'package:buzz/shared/auth/auth.dart';
import 'package:buzz/shared/community/community_icon_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/me/me_groups.dart';
import 'package:buzz/shared/me/me_sync.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/shared/widgets/swipe_read_action.dart';
import 'package:buzz/shared/emoji/emoji_avatar.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/frosted_scroll_under_scope.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:buzz/shared/widgets/skeleton.dart';
import 'package:buzz/shared/widgets/bee_refresh_indicator.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_directory.dart';

import '../../shared/community/community_storage_test.dart'
    show FakeSecureStorage;
import '../../helpers/recipient_directory_session.dart';
import '../../helpers/thread_ids.dart';
import '../../helpers/fake_relay.dart';

part 'channels_page_test/presence_tests.dart';
part 'channels_page_test/native_creation_tests.dart';
part 'channels_page_test/dm_recipient_layout_tests.dart';
part 'channels_page_test/unread_readiness_tests.dart';
part 'channels_page_test/filter_feedback_tests.dart';
part 'channels_page_test/home_community_flight.dart';
part 'channels_page_test/read_seed_journey.dart';
part 'channels_page_test/messages_activity_journey.dart';
part 'channels_page_test/messages_chip_tests.dart';
part 'channels_page_test/messages_row_unread_tests.dart';
part 'channels_page_test/live_list_work.dart';

/// The relay's own key, which signs member lists.
const _relayKey = 'relay';

Future<void> _chooseSectionOption(
  WidgetTester tester,
  String row,
  String value,
) async {
  await tester.tap(find.byKey(ValueKey('section-menu-$row')));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(MenuItemButton, value));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    if (Platform.environment.containsKey('COMMUNITY_SCREENSHOTS') ||
        Platform.environment.containsKey('CREATE_SHEET_SCREENSHOTS')) {
      for (final font in {
        'Inter': 'assets/fonts/InterVariable.ttf',
        'BuzzTabler': 'assets/fonts/TablerIcons.ttf',
        'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
      }.entries) {
        await (FontLoader(
          font.key,
        )..addFont(rootBundle.load(font.value))).load();
      }
    }
  });
  late SharedPreferences emptyPrefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'inbox.optionsTip.v2': true});
    emptyPrefs = await SharedPreferences.getInstance();
  });
  Widget buildTestable({
    required List<Override> overrides,
    Brightness brightness = Brightness.light,
    double keyboardInset = 0,
    bool disableAnimations = false,
    double bottomPadding = 0,
    Map<String, String?> communityIcons = const {},
    ValueChanged<String>? onCommunityIconLoad,
    Future<String?> Function(String)? loadCommunityIcon,
    TextScaler textScaler = TextScaler.noScaling,
    Gradient? topSectionGradient,
    ValueChanged<double>? onSettingsTransitionProgress,
    _FakeProfileNotifier? profile,
    bool realHome = false,
    bool messages = false,
    VoidCallback? onSearch,
    Widget? soloSliver,
    ConversationPaneController? pane,
    ConversationStepperSlot? conversationStepper,
    SharedPreferences? prefs,
    TextDirection textDirection = TextDirection.ltr,
  }) {
    final channelsPage = ChannelsPage(
      unreadsPageBuilder: ChannelUnreadsPage.new,
      settingsPageBuilder: _buildSettingsPage,
      communityInvitePageBuilder: (_) =>
          const Scaffold(body: Text('Invite destination')),
      communityAppearancePageBuilder: (_) =>
          const Scaffold(body: Text('Appearance destination')),
      onSettingsTransitionProgress: onSettingsTransitionProgress ?? (_) {},
      soloSliver: soloSliver,
      onSearch: onSearch,
      messagesActionsBuilder: messages ? (_, _) => [] : null,
      conversationStepper: conversationStepper,
    );
    return ProviderScope(
      overrides: [
        // Provide a fake profile and presence so the avatar doesn't hit the
        // network. [profile] swaps the current user for tests keyed to a
        // different identity (without a signing key the page falls back to it).
        profileProvider.overrideWith(() => profile ?? _FakeProfileNotifier()),
        presenceProvider.overrideWith(() => _FakePresenceNotifier()),
        knownCommunitiesProvider.overrideWith((ref) async => const []),
        knownCommunitySyncProvider.overrideWithValue(null),
        communityIconProvider.overrideWith((ref, relayUrl) async {
          onCommunityIconLoad?.call(relayUrl);
          if (loadCommunityIcon != null) return loadCommunityIcon(relayUrl);
          return communityIcons[relayUrl];
        }),
        appLifecycleProvider.overrideWith(() => _CommunitySettingsLifecycle()),
        savedPrefsProvider.overrideWithValue(prefs ?? emptyPrefs),
        relaySignerProvider.overrideWith((ref) async => _relayKey),
        ...overrides,
      ],
      child: MaterialApp(
        navigatorObservers: [appRouteObserver],
        theme: brightness == Brightness.dark
            ? AppTheme.dark()
            : AppTheme.light(topSectionGradient: topSectionGradient),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: disableAnimations,
            textScaler: textScaler,
            padding: EdgeInsets.only(bottom: bottomPadding),
            viewInsets: EdgeInsets.only(bottom: keyboardInset),
          ),
          child: Directionality(textDirection: textDirection, child: child!),
        ),
        home: realHome
            ? HomePage(
                onAgents: showAgents,
                openBestieConversation: (_, _, _) async {},
                settingsPageBuilder: _buildSettingsPage,
              )
            : pane == null
            ? channelsPage
            : ConversationPaneScope(controller: pane, child: channelsPage),
      ),
    );
  }

  _homeCommunityFlightTests(buildTestable);
  _communityUnreadLandingTests(buildTestable);
  _filterFeedbackTests(buildTestable);
  _readSeedJourney(buildTestable);
  _communityCachedLandingTests(buildTestable);

  final testChannels = [
    Channel(
      id: '1',
      name: 'general',
      channelType: 'stream',
      visibility: 'open',
      description: 'General discussion',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 10,
      isMember: true,
    ),
    Channel(
      id: '2',
      name: 'design-forum',
      channelType: 'forum',
      visibility: 'open',
      description: 'Discuss designs',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 3,
      isMember: true,
    ),
    Channel(
      id: '3',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 2,
      participants: const ['Alice', 'Test'],
      participantPubkeys: const ['alice', 'aabb'],
      isMember: true,
    ),
  ];

  _messagesActivityJourney(buildTestable, () => emptyPrefs, testChannels);
  _messagesChipTests(buildTestable, () => emptyPrefs);
  _messagesRowUnreadTests(buildTestable, () => emptyPrefs);
  _liveListWorkTests(buildTestable, testChannels);

  testWidgets('See all uses the portrait row throughout the route push', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(669, 951);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext metrics;
    await tester.pumpWidget(
      ProviderScope(
        child: IosNavigationMetricsHost(
          child: MaterialApp(
            home: Builder(
              builder: (context) {
                metrics = context;
                return Scaffold(
                  body: SectionShowMore(
                    title: 'Team',
                    channels: testChannels,
                    buildRow: (channel, [onTap]) => Text(channel.name),
                    conversationFor: (c) => ConversationTarget(channel: c),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    IosNavigationMetrics.updatePortraitHeader(metrics, [
      669,
      951,
      0,
      20,
      535,
      56,
    ]);
    await tester.pump();
    await tester.tap(find.text('See all'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final header = find.byWidgetPredicate(
      (widget) => widget is IosNavigationBar && widget.title == 'Team',
    );
    final bar = tester.widget<IosNavigationBar>(header);
    expect(bar.centerTitleInPane, isTrue);
    expect(bar.titleInsets.left, greaterThanOrEqualTo(48));
    expect(bar.titleInsets.right - 134, bar.titleInsets.left);
    expect(tester.getSize(header).width, 669);
    expect(bar.leadingTitleRowTop, 26);
    expect(bar.leading, isNull);
    final field = find.byType(TextField);
    final searchY = tester.getTopLeft(field).dy;
    expect(searchY, greaterThanOrEqualTo(76 + Grid.gutter));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(field).dy, searchY);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.getCenter(field).dy, closeTo(48, 1));
    expect(
      tester
          .getRect(
            find.byWidgetPredicate(
              (w) =>
                  w is IosGlassNavigationButton &&
                  w.semanticLabel == 'Cancel search',
            ),
          )
          .right,
      lessThanOrEqualTo(535),
    );
    expect(header, findsNothing);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('See all opens a searchable section page and selects a chat', (
    tester,
  ) async {
    // Rooms enough to scroll the filtered list, each a real chat on the relay.
    final rooms = [
      for (var i = 0; i < 24; i++)
        Channel(
          id: 'design-room-$i',
          name: 'design-room-$i',
          channelType: 'stream',
          visibility: 'open',
          description: '',
          createdBy: 'abc',
          createdAt: DateTime(2025),
          memberCount: 2,
          isMember: true,
        ),
    ];
    final relay = FakeRelay();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    relay.seed([
      relay.sign(
        kind: EventKind.streamMessage,
        content: 'Room 20 kickoff notes',
        createdAt: now - 60,
        tags: [
          ['h', 'design-room-20'],
        ],
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(emptyPrefs),
          appLifecycleProvider.overrideWith(_CommunitySettingsLifecycle.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SectionShowMore(
              buildRow: (channel, [onTap]) =>
                  TextButton(onPressed: onTap, child: Text(channel.name)),
              title: 'Team',
              channels: [...testChannels, ...rooms],
              conversationFor: (c) => ConversationTarget(channel: c),
            ),
          ),
        ),
      ),
    );
    expect(tester.getTopLeft(find.text('See all')).dx, 48);
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    void expectSectionTitle() {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final bar = tester.widget<IosNavigationBar>(
          find.byType(IosNavigationBar),
        );
        expect(bar.title, 'Team');
        expect(bar.externalExpandedTitle, isFalse);
      } else {
        expect(find.widgetWithText(AppBar, 'Team'), findsOneWidget);
      }
    }

    expectSectionTitle();
    expect(find.text('general'), findsOneWidget);
    expect(find.text('design-forum'), findsOneWidget);
    void expectSearchAlignment({required bool editing}) {
      final field = find.byType(TextField);
      final center = tester.getCenter(field).dy;
      expect(
        tester.getCenter(find.byIcon(BuzzIcons.search)).dy,
        closeTo(center, 1),
      );
      expect(
        tester.getCenter(find.byType(EditableText)).dy,
        closeTo(center, 1),
      );
      if (defaultTargetPlatform == TargetPlatform.android) {
        final box = tester.widget<DecoratedBox>(
          find.ancestor(of: field, matching: find.byType(DecoratedBox)).first,
        );
        final decoration = box.decoration as BoxDecoration;
        expect(decoration.color, BuzzTokens.light.surfaceApp);
        expect(decoration.border, isNotNull);
        return;
      }
      final surface = tester.widget<ConcentricSheetSurface>(
        find.byType(ConcentricSheetSurface),
      );
      if (!editing) {
        final painted = tester.widget<DecoratedBox>(
          find.ancestor(of: field, matching: find.byType(DecoratedBox)).first,
        );
        expect(
          (painted.decoration as BoxDecoration).color,
          const Color(0xFFF5F5F6),
        );
      }
      expect(
        surface.usesGlass,
        editing && defaultTargetPlatform == TargetPlatform.iOS,
      );
    }

    expect(find.text('Search...'), findsOneWidget);
    expectSearchAlignment(editing: false);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final header = tester.widget<IosNavigationBar>(
        find.byType(IosNavigationBar),
      );
      expect(header.title, 'Team');
      expect(header.largeTitle, isFalse);
      expect(header.alignCollapsedTitleToLeading, isFalse);
      expect(
        find.byKey(const ValueKey('expanded-navigation-title')),
        findsNothing,
      );
      expect(header.leading!.symbol, 'chevron.backward');
      header.leading!.onPressed!();
    } else {
      await tester.pageBack();
    }
    await tester.pumpAndSettle();
    expect(find.byType(ChannelDetailPage), findsNothing);
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final idleTop = tester.getTopLeft(find.byType(TextField)).dy;
    if (defaultTargetPlatform == TargetPlatform.android) {
      final capsule = tester.getRect(
        find
            .ancestor(
              of: find.byType(TextField),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      await tester.tapAt(capsule.topCenter + const Offset(0, 2));
    } else {
      await tester.tap(find.byType(TextField));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final movingTop = tester.getTopLeft(find.byType(TextField)).dy;
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Team'), findsNothing);
    expect(movingTop, lessThan(idleTop));
    expect(
      movingTop,
      greaterThan(tester.getTopLeft(find.byType(TextField)).dy),
    );
    expectSearchAlignment(editing: true);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(TextField), 'unknown');
    await tester.pump();
    expect(find.text('No results'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expectSectionTitle();
    expect(find.text('general'), findsOneWidget);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'DESIGN');
    await tester.pump();
    expect(find.text('general'), findsNothing);
    final sectionRoute = ModalRoute.of(tester.element(find.byType(TextField)))!;
    // Resolved once: the row it is found by scrolls away.
    final listElement = tester.element(
      find
          .ancestor(
            of: find.text('design-forum'),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final list = find.byElementPredicate(
      (element) => identical(element, listElement),
    );
    await tester.scrollUntilVisible(
      find.text('design-room-20'),
      200,
      scrollable: list,
    );
    await tester.pumpAndSettle();
    final scrolled = tester.state<ScrollableState>(list).position.pixels;
    expect(scrolled, greaterThan(0));
    await tester.tap(find.text('design-room-20'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sectionRoute.secondaryAnimation!.value, 0);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChannelDetailPage>(find.byType(ChannelDetailPage))
          .channel
          .id,
      'design-room-20',
    );
    expect(find.text('Room 20 kickoff notes'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ChannelDetailPage), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'DESIGN',
    );
    expect(tester.state<ScrollableState>(list).position.pixels, scrolled);
    expect(find.text('design-room-20'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('design-forum'),
      -200,
      scrollable: list,
    );
    expect(find.text('design-forum'), findsOneWidget);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(466, 678);
      tester.view.viewPadding = const FakeViewPadding(right: 76);
      tester.view.padding = const FakeViewPadding(right: 76);
      addTearDown(tester.view.reset);
      await tester.pumpAndSettle();
      final back = find.byKey(const ValueKey('duo-toolbar-Close'));
      expect(tester.getCenter(back).dx, greaterThan(390));
      expect(find.byType(IosGlassNavigationButton), findsNothing);
      tester
          .widget<IosNavigationBar>(
            find.descendant(of: back, matching: find.byType(IosNavigationBar)),
          )
          .leading!
          .onPressed!();
      await tester.pumpAndSettle();
      expect(find.text('See all'), findsOneWidget);
      tester.view.physicalSize = const Size(951, 669);
      await tester.pumpAndSettle();
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      final teamHeader = tester.widget<IosNavigationBar>(
        find.byWidgetPredicate(
          (w) => w is IosNavigationBar && w.title == 'Team',
        ),
      );
      expect(teamHeader.largeTitle, isFalse);
      expect(teamHeader.alignCollapsedTitleToLeading, isTrue);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(
        tester
            .getTopLeft(
              find
                  .ancestor(
                    of: find.byType(ConcentricSheetSurface),
                    matching: find.byType(Row),
                  )
                  .first,
            )
            .dy,
        24,
      );
      await tester.tap(find.text('general'));
      await tester.pumpAndSettle();
      expect(tester.getTopRight(find.byType(TextField)).dx, lessThan(400));
      expect(
        tester.getTopLeft(find.byType(ChannelDetailPage)).dx,
        greaterThanOrEqualTo(375),
      );
      expect(find.byType(TextField), findsOneWidget);
      final close = tester
          .widget<IosNavigationBar>(
            find.descendant(of: back, matching: find.byType(IosNavigationBar)),
          )
          .leading!;
      expect(close.symbol, 'xmark');
      close.onPressed!();
      await tester.pumpAndSettle();
      expect(find.text('See all'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    }
  }, variant: TargetPlatformVariant.mobile());

  testWidgets(
    'See all keeps the Messages row height and label column while searching',
    (tester) async {
      final channels = [
        for (var i = 0; i < 8; i++)
          Channel(
            id: 'team-$i',
            name: 'Team chat $i',
            description: '',
            memberCount: 1,
            channelType: 'stream',
            visibility: 'open',
            createdBy: 'abc',
            createdAt: DateTime(2025),
            isMember: true,
          ),
      ];
      await tester.pumpWidget(
        buildTestable(
          realHome: true,
          overrides: [
            channelFilterProvider.overrideWithValue(
              _filterTestManager(
                cached: ChannelFilterStore.empty().edit(
                  'channels',
                  ChannelFilterMode.all,
                ),
              ),
            ),
            channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          ],
        ),
      );
      WidgetHelpers.selectMessagesTab(tester);
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomePage)),
      );
      final notifier =
          container.read(channelsProvider.notifier) as _FakeNotifier;
      final first = find.text('Team chat 0');
      final left = tester.getTopLeft(first).dx;
      final rowHeight = tester
          .getSize(find.byKey(const ValueKey('team-0')))
          .height;
      // Mid-screen, clear of the header and its chips.
      await Scrollable.ensureVisible(
        tester.element(find.text('See all')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dx, left);
      expect(
        tester.getSize(find.byKey(const ValueKey('team-0'))).height,
        rowHeight,
      );
      await tester.enterText(find.byType(TextField), 'chat 0');
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dx, left);
      expect(
        tester.getSize(find.byKey(const ValueKey('team-0'))).height,
        rowHeight,
      );
      expect(find.text('Team chat 1'), findsNothing);
      notifier.replaceChannels(channels.skip(1).toList());
      await tester.pumpAndSettle();
      expect(first, findsNothing);
      expect(find.text('No results'), findsOneWidget);
    },
  );

  for (final reducedMotion in [false, true]) {
    testWidgets('swiping Messages and Solo rows toggles read state'
        '${reducedMotion ? ' with reduced motion' : ''}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 900);
      addTearDown(tester.view.reset);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final team = Channel(
        id: 'swipe-team',
        name: 'swipe-team',
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'alice',
        createdAt: DateTime(2025),
        lastMessageAt: DateTime.fromMillisecondsSinceEpoch((now - 10) * 1000),
        memberCount: 2,
        isMember: true,
      );
      final solo = Channel(
        id: 'swipe-solo',
        name: 'Swipe planning',
        channelType: 'stream',
        labels: const ['buzz.solo'],
        visibility: 'private',
        description: '',
        createdBy: 'aabb',
        createdAt: DateTime(2025),
        memberCount: 1,
        isMember: true,
      );
      final read = _FakeReadStateNotifier(
        ReadStateState(
          isReady: true,
          pubkey: 'aabb',
          contexts: {team.id: now - 60, solo.id: now - 60},
          version: 1,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('messages-display.v1:swipe', '{"mode":"all"}');
      await tester.pumpWidget(
        buildTestable(
          messages: true,
          disableAnimations: reducedMotion,
          prefs: prefs,
          soloSliver: const MePage(sliver: true),
          overrides: [
            mobileSectionOrderKeyProvider.overrideWithValue('swipe'),
            channelsProvider.overrideWith(
              () => _FakeNotifier(
                [team, solo],
                observedEventsByChannel: {
                  team.id: [_observed(id: 'team-post', createdAt: now - 10)],
                  solo.id: [_observed(id: 'solo-post', createdAt: now - 5)],
                },
              ),
            ),
            meGroupsProvider.overrideWith(
              (_) => Stream.value(const MeGroups()),
            ),
            readStateProvider.overrideWith(() => read),
            activityProvider.overrideWith(
              () => _MessagesActivityTestFeed(
                HomeFeedResponse(
                  mentions: const [],
                  needsAction: const [],
                  activity: const [],
                  agentActivity: const [],
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      FontWeight? weight(Channel channel) =>
          tester.widget<Text>(find.text(channel.name).first).style?.fontWeight;
      Future<void> swipe(Channel channel) async {
        final row = find.byKey(ValueKey(channel.id)).first;
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.drag(row, Offset(tester.getSize(row).width * .85, 0));
        await tester.pumpAndSettle();
      }

      for (final channel in [team, solo]) {
        expect(weight(channel), FontWeight.w600, reason: channel.name);
        await swipe(channel);
        expect(
          read.markedContexts[channel.id],
          channel == solo ? now - 5 : now - 10,
          reason: channel.name,
        );
        expect(weight(channel), FontWeight.w400, reason: channel.name);
        await swipe(channel);
        expect(read.markedUnread, contains(channel.id));
        expect(weight(channel), FontWeight.w600, reason: channel.name);
      }

      // Assistive tech gets the swipe as a row action with the same label.
      final action = tester
          .widget<Semantics>(
            find
                .descendant(
                  of: find.byKey(ValueKey(team.id)).first,
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is Semantics &&
                        w.properties.customSemanticsActions != null,
                  ),
                )
                .first,
          )
          .properties
          .customSemanticsActions!;
      expect(action.keys.single.label, 'Mark as read');
      read.markedContexts.clear();
      action.values.single();
      await tester.pumpAndSettle();
      expect(read.markedContexts[team.id], now - 10);

      // The row that swipes keeps its long-press actions and still opens
      // its conversation.
      for (final channel in [team, solo]) {
        final row = find.byKey(ValueKey(channel.id)).first;
        await tester.longPress(row);
        await tester.pumpAndSettle();
        expect(find.byType(AppMenuRow), findsWidgets, reason: channel.name);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AppMenuRow), findsNothing, reason: channel.name);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ChannelDetailPage>(find.byType(ChannelDetailPage))
              .channel
              .id,
          channel.id,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ChannelDetailPage), findsNothing);
      }
    });
  }

  testWidgets(
    'search and the chips hold their place for an empty chip and an empty account',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.reset);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final team = Channel(
        id: 'still-team',
        name: 'still-team',
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'alice',
        createdAt: DateTime(2025),
        memberCount: 2,
        isMember: true,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('messages-display.v1:still', '{"mode":"all"}');
      Future<void> pumpAccount(List<Channel> channels) async {
        await tester.pumpWidget(
          KeyedSubtree(
            key: ValueKey(channels.length),
            child: buildTestable(
              messages: true,
              prefs: prefs,
              onSearch: () {},
              overrides: [
                mobileSectionOrderKeyProvider.overrideWithValue('still'),
                channelsProvider.overrideWith(() => _FakeNotifier(channels)),
                readStateProvider.overrideWith(
                  () => _FakeReadStateNotifier(
                    ReadStateState(
                      isReady: true,
                      pubkey: 'aabb',
                      contexts: {for (final c in channels) c.id: now},
                      version: 1,
                    ),
                  ),
                ),
                activityProvider.overrideWith(
                  () => _MessagesActivityTestFeed(
                    HomeFeedResponse(
                      mentions: const [],
                      needsAction: const [],
                      activity: const [],
                      agentActivity: const [],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // The large title is native; its header holds it.
      final title = find.byType(FrostedAppBar);
      final bar = find.byWidgetPredicate((w) => w is FilterChipBar);
      List<Rect> header() => [tester.getRect(title), tester.getRect(bar)];

      await pumpAccount([team]);
      final onAll = header();
      expect(find.text('still-team'), findsOneWidget);
      final pill = find.byKey(const ValueKey('filter-selection'));
      final fill =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: pill,
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as ShapeDecoration;
      expect(fill.color!.a, 1);
      expect(
        DefaultTextStyle.of(
          tester.element(find.text('Unreads')),
        ).style.fontSize,
        17,
      );
      expect(
        DefaultTextStyle.of(
          tester.element(find.text('Unreads')),
        ).style.fontWeight,
        FontWeight.w500,
      );
      final start = tester.getRect(pill);
      expect(start.left, Grid.gutter);
      expect(find.text('Favorites'), findsNothing);
      await tester.tap(find.text('Unreads'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      final middle = tester.getRect(pill);
      await tester.pumpAndSettle();
      final end = tester.getRect(pill);
      expect(
        middle.left,
        closeTo(
          start.left + (end.left - start.left) * Curves.easeOut.transform(.5),
          .1,
        ),
      );
      expect(end.left, greaterThan(start.left));
      await tester.pumpAndSettle();
      expect(find.text('still-team'), findsNothing);
      expect(find.text("You're all caught up"), findsOneWidget);
      expect(header(), onAll);

      // On a short list the chips follow the drag under the fixed toolbar.
      await pumpAccount(const []);
      expect(find.text('still-team'), findsNothing);
      expect(header(), onAll);
      final drag = await tester.startGesture(
        tester.getRect(bar).bottomCenter + const Offset(0, 80),
      );
      await drag.moveBy(const Offset(0, -40));
      await drag.moveBy(const Offset(0, -40));
      await tester.pump();
      final [movedTitle, movedBar] = header();
      expect(movedTitle, onAll[0]);
      expect(movedBar.top, lessThan(onAll[1].top));
      await drag.up();
      await tester.pumpAndSettle();
      expect(header(), onAll);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'Messages spacing from filter chips to the first section on ${platform.name}',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.reset);
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final team = Channel(
          id: 'gap-team',
          name: 'gap-team',
          channelType: 'stream',
          visibility: 'open',
          description: '',
          createdBy: 'alice',
          createdAt: DateTime(2025),
          memberCount: 2,
          isMember: true,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('messages-display.v1:gap', '{"mode":"all"}');
        await tester.pumpWidget(
          buildTestable(
            messages: true,
            prefs: prefs,
            onSearch: () {},
            overrides: [
              mobileSectionOrderKeyProvider.overrideWithValue('gap'),
              channelsProvider.overrideWith(() => _FakeNotifier([team])),
              readStateProvider.overrideWith(
                () => _FakeReadStateNotifier(
                  ReadStateState(
                    isReady: true,
                    pubkey: 'aabb',
                    contexts: {team.id: now},
                    version: 1,
                  ),
                ),
              ),
              activityProvider.overrideWith(
                () => _MessagesActivityTestFeed(
                  HomeFeedResponse(
                    mentions: const [],
                    needsAction: const [],
                    activity: const [],
                    agentActivity: const [],
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final heading = tester.getRect(
          find.descendant(
            of: find.widgetWithText(SectionHeadingLabel, 'Team'),
            matching: find.text('Team'),
          ),
        );
        final chip = tester.getRect(
          find
              .descendant(
                of: find.byWidgetPredicate((w) => w is FilterChipBar),
                matching: platform == TargetPlatform.iOS
                    ? find.byKey(const ValueKey('filter-selection'))
                    : find.byType(FilterChip),
              )
              .first,
        );
        if (platform == TargetPlatform.iOS) {
          final paintedBottom = chip.bottom;
          expect(heading.top - paintedBottom, Grid.inventorySectionTopInset);
        } else {
          final title = tester.getRect(find.text('Messages').first);
          expect(
            heading.top + Grid.half - chip.bottom,
            chip.top - title.bottom,
          );
        }
        // On both, the list starts below the see-through header, which
        // takes taps.
        expect(
          heading.top,
          greaterThanOrEqualTo(
            tester.getRect(find.byType(FrostedAppBar)).bottom,
          ),
        );
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('Solo stays collapsed when the pins above it go', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.reset);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    Channel solo(String id, String name) => Channel(
      id: id,
      name: name,
      channelType: 'stream',
      labels: const ['buzz.solo'],
      visibility: 'private',
      description: '',
      createdBy: 'aabb',
      createdAt: DateTime(2025),
      memberCount: 1,
      isMember: true,
    );
    final unread = solo('collapse-unread', 'Unread planning');
    final quiet = solo('collapse-quiet', 'Quiet planning');
    final read = _FakeReadStateNotifier(
      ReadStateState(
        isReady: true,
        pubkey: 'aabb',
        contexts: {unread.id: now - 60, quiet.id: now},
        version: 1,
      ),
    );
    final pins = _ActivityPins();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('messages-display.v1:collapse', '{"mode":"all"}');
    await tester.pumpWidget(
      buildTestable(
        messages: true,
        prefs: prefs,
        soloSliver: const MePage(sliver: true),
        overrides: [
          mobileSectionOrderKeyProvider.overrideWithValue('collapse'),
          channelPinsProvider.overrideWith(() => pins),
          channelsProvider.overrideWith(
            () => _FakeNotifier(
              [unread, quiet],
              observedEventsByChannel: {
                unread.id: [_observed(id: 'unread-post', createdAt: now - 5)],
              },
            ),
          ),
          meGroupsProvider.overrideWith((_) => Stream.value(const MeGroups())),
          readStateProvider.overrideWith(() => read),
          activityProvider.overrideWith(
            () => _MessagesActivityTestFeed(
              HomeFeedResponse(
                mentions: const [],
                needsAction: const [],
                activity: const [],
                agentActivity: const [],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    // The unread chat sits in Solo with the quiet one, bold.
    expect(find.text('Unread'), findsNothing);
    expect(find.text(quiet.name), findsOneWidget);
    expect(
      tester.widget<Text>(find.text(unread.name)).style?.fontWeight,
      FontWeight.w600,
    );

    // Pinning it puts a pins card above Solo, which then collapses.
    pins.show({unread.id});
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Open pinned ${unread.name}'), findsOneWidget);
    await tester.tap(find.text('Solo'));
    await tester.pumpAndSettle();
    expect(find.text(quiet.name), findsNothing);

    // The pins above it go; Solo keeps its collapsed state.
    pins.show({});
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Open pinned ${unread.name}'), findsNothing);
    expect(find.text('Solo'), findsOneWidget);
    expect(find.text(quiet.name), findsNothing);
    expect(find.text(unread.name), findsNothing);
  });

  for (final direction in TextDirection.values) {
    testWidgets(
      'Messages and Solo swipe icons line up with the row icon (${direction.name})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(800, 900);
        addTearDown(tester.view.reset);
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final team = Channel(
          id: 'align-team',
          name: 'align-team',
          channelType: 'stream',
          visibility: 'open',
          description: '',
          createdBy: 'aabb',
          createdAt: DateTime(2025),
          memberCount: 2,
          isMember: true,
        );
        final solo = Channel(
          id: 'align-solo',
          name: 'Align planning',
          channelType: 'stream',
          labels: const ['buzz.solo'],
          visibility: 'private',
          description: '',
          createdBy: 'aabb',
          createdAt: DateTime(2025),
          memberCount: 1,
          isMember: true,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('messages-display.v1:align', '{"mode":"all"}');
        await tester.pumpWidget(
          buildTestable(
            messages: true,
            prefs: prefs,
            textDirection: direction,
            soloSliver: const MePage(sliver: true),
            overrides: [
              mobileSectionOrderKeyProvider.overrideWithValue('align'),
              channelsProvider.overrideWith(() => _FakeNotifier([team, solo])),
              meGroupsProvider.overrideWith(
                (_) => Stream.value(const MeGroups()),
              ),
              readStateProvider.overrideWith(
                () => _FakeReadStateNotifier(
                  ReadStateState(
                    isReady: true,
                    pubkey: 'aabb',
                    contexts: {team.id: now, solo.id: now},
                    version: 1,
                  ),
                ),
              ),
              activityProvider.overrideWith(
                () => _MessagesActivityTestFeed(
                  HomeFeedResponse(
                    mentions: const [],
                    needsAction: const [],
                    activity: const [],
                    agentActivity: const [],
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final toTrailing = direction == TextDirection.ltr ? 1.0 : -1.0;
        for (final channel in [team, solo]) {
          final row = find.byKey(ValueKey(channel.id)).first;
          final rowIcon = tester.getRect(
            find.descendant(of: row, matching: find.byType(Icon)).first,
          );
          await tester.drag(row, Offset(60 * toTrailing, 0));
          await tester.pumpAndSettle();
          // One row is open at a time, so its action's icon is the only one.
          final icon = tester.getRect(
            find.descendant(
              of: find.byType(SwipeReadAction),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Icon &&
                    (w.icon == BuzzIcons.mail || w.icon == BuzzIcons.mailOpen),
              ),
            ),
          );
          direction == TextDirection.ltr
              ? expect(
                  icon.left,
                  closeTo(rowIcon.left, .01),
                  reason: channel.name,
                )
              // Solo's row has no end padding, so its icon meets the edge;
              // the action stops at the edge rather than pass it.
              : expect(
                  icon.right,
                  closeTo(
                    math.min(
                      rowIcon.right,
                      800 - (Grid.xl - Grid.inventoryIconSize) / 2,
                    ),
                    .01,
                  ),
                  reason: channel.name,
                );
        }
      },
    );
  }

  for (final direction in TextDirection.values) {
    testWidgets(
      'an open swipe keeps its icon aligned when the badge clears (${direction.name})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(800, 900);
        addTearDown(tester.view.reset);
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final team = Channel(
          id: 'badge-team',
          name: 'badge-team',
          channelType: 'stream',
          visibility: 'open',
          description: '',
          createdBy: 'alice',
          createdAt: DateTime(2025),
          lastMessageAt: DateTime.fromMillisecondsSinceEpoch((now - 5) * 1000),
          memberCount: 2,
          isMember: true,
        );
        final read = _FakeReadStateNotifier(
          ReadStateState(
            isReady: true,
            pubkey: 'aabb',
            contexts: {team.id: now - 60},
            version: 1,
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('messages-display.v1:badge', '{"mode":"all"}');
        await tester.pumpWidget(
          buildTestable(
            messages: true,
            prefs: prefs,
            textDirection: direction,
            overrides: [
              mobileSectionOrderKeyProvider.overrideWithValue('badge'),
              channelsProvider.overrideWith(() => _FakeNotifier([team])),
              readStateProvider.overrideWith(() => read),
              activityProvider.overrideWith(
                () => _MessagesActivityTestFeed(
                  HomeFeedResponse(
                    mentions: [
                      for (final age in [10, 5])
                        FeedItem(
                          id: 'badge-$age',
                          kind: 9,
                          pubkey: 'alice',
                          content: 'Update $age',
                          createdAt: now - age,
                          channelId: team.id,
                          channelName: team.name,
                          tags: const [
                            ['p', 'aabb'],
                          ],
                          category: 'mention',
                        ),
                    ],
                    needsAction: const [],
                    activity: const [],
                    agentActivity: const [],
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byKey(ValueKey(team.id)).first;
        expect(find.text('2'), findsOneWidget);
        final toTrailing = direction == TextDirection.ltr ? 1.0 : -1.0;
        await tester.drag(row, Offset(60 * toTrailing, 0));
        await tester.pumpAndSettle();

        // Reading both mentions elsewhere clears the status while the row
        // rests open. (One left would leave the attention dot.)
        read.markContextRead(msgContextKey('badge-10'), now);
        read.markContextRead(msgContextKey('badge-5'), now);
        await tester.pumpAndSettle();
        expect(find.text('2'), findsNothing);
        final icon = find.descendant(
          of: find.byType(SwipeReadAction),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                (w.icon == BuzzIcons.mail || w.icon == BuzzIcons.mailOpen),
          ),
        );
        expect(icon, findsOneWidget);
        final iconRect = tester.getRect(icon);
        // Closed again, the row's own icon sits where the action's did.
        await tester.drag(row, Offset(-60 * toTrailing, 0));
        await tester.pumpAndSettle();
        expect(icon, findsNothing);
        final rowIcon = tester.getRect(
          find.byKey(ValueKey('channel-icon-${team.id}')),
        );
        direction == TextDirection.ltr
            ? expect(iconRect.left, closeTo(rowIcon.left, .01))
            : expect(iconRect.right, closeTo(rowIcon.right, .01));
      },
    );
  }

  for (final row in ['channel', 'Solo', 'DM']) {
    testWidgets('Android long press on a $row keeps main\'s actions', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 900);
      addTearDown(tester.view.reset);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final team = Channel(
        id: 'menu-team',
        name: 'menu-team',
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'aabb',
        createdAt: DateTime(2025),
        memberCount: 2,
        isMember: true,
      );
      final solo = Channel(
        id: 'menu-solo',
        name: 'Menu planning',
        channelType: 'stream',
        labels: const ['buzz.solo'],
        visibility: 'private',
        description: '',
        createdBy: 'aabb',
        createdAt: DateTime(2025),
        memberCount: 1,
        isMember: true,
      );
      final dm = testChannels.last;
      expect(dm.isDm, isTrue);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('messages-display.v1:menus', '{"mode":"all"}');
      await tester.pumpWidget(
        buildTestable(
          messages: true,
          prefs: prefs,
          soloSliver: const MePage(sliver: true),
          overrides: [
            mobileSectionOrderKeyProvider.overrideWithValue('menus'),
            currentPubkeyProvider.overrideWithValue('aabb'),
            channelsProvider.overrideWith(
              () => _FakeNotifier([team, solo, dm]),
            ),
            for (final channel in [team, solo])
              channelMembersProvider(channel.id).overrideWith(
                (_) async => [
                  ChannelMember(
                    pubkey: 'aabb',
                    role: 'owner',
                    joinedAt: DateTime(2025),
                  ),
                ],
              ),
            meGroupsProvider.overrideWith(
              (_) => Stream.value(const MeGroups()),
            ),
            readStateProvider.overrideWith(
              () => _FakeReadStateNotifier(
                ReadStateState(
                  isReady: true,
                  pubkey: 'aabb',
                  contexts: {team.id: now, solo.id: now, dm.id: now},
                  version: 1,
                ),
              ),
            ),
            activityProvider.overrideWith(
              () => _MessagesActivityTestFeed(
                HomeFeedResponse(
                  mentions: const [],
                  needsAction: const [],
                  activity: const [],
                  agentActivity: const [],
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Main showed channels and Solo through the same popover item builder
      // (natively on Android), and DMs through the actions sheet.
      if (row != 'DM') {
        await tester.longPress(
          find.text(row == 'Solo' ? solo.name : team.name).first,
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          [
            for (final item in tester.widgetList<AppMenuRow>(
              find.byType(AppMenuRow),
            ))
              item.label,
          ],
          ['Mark unread', 'Pin', 'Rename', 'Move to section…', 'Archive'],
        );
      } else {
        await tester.longPress(find.byKey(ValueKey(dm.id)).first);
        await tester.pumpAndSettle();
        expect(find.byType(AppMenuRow), findsNothing);
        final sheet = find.byType(BottomSheet);
        for (final action in [
          'Mark Unread',
          'Mute conversation',
          'Pin',
          'Star',
          'Copy conversation name',
          'Copy conversation ID',
        ]) {
          expect(
            find.descendant(of: sheet, matching: find.text(action)),
            findsOneWidget,
          );
        }
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('See all sort shows, saves and yields to the page-wide sort', (
    tester,
  ) async {
    // Newest first is the reverse of A–Z, so the order shows the sort.
    final channels = [
      for (var i = 0; i < 8; i++)
        Channel(
          id: 'team-$i',
          name: 'Team chat $i',
          description: '',
          memberCount: 1,
          channelType: 'stream',
          visibility: 'open',
          createdBy: 'abc',
          createdAt: DateTime(2025),
          lastMessageAt: DateTime(2025, 1, 1 + i),
          isMember: true,
        ),
    ];
    await tester.pumpWidget(
      buildTestable(
        realHome: true,
        overrides: [
          channelFilterProvider.overrideWithValue(
            _filterTestManager(
              cached: ChannelFilterStore.empty().edit(
                'channels',
                ChannelFilterMode.all,
              ),
            ),
          ),
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          channelSortProvider.overrideWith(_SavedSort.new),
        ],
      ),
    );
    WidgetHelpers.selectMessagesTab(tester);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomePage)),
    );
    expect(container.read(channelSortProvider).store.groups, isEmpty);
    // Mid-screen, clear of the header and its chips.
    await Scrollable.ensureVisible(
      tester.element(find.text('See all')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    double top(int i) => tester.getTopLeft(find.text('Team chat $i')).dy;
    expect(top(7), lessThan(top(6)));
    final sortMenu = find.byKey(const ValueKey('section-menu-Sort'));
    Future<void> openOptions() async {
      await tester.tap(find.byTooltip('Team options').last);
      await tester.pumpAndSettle();
    }

    // Fresh preferences: the sheet shows the Recent order the list uses, and
    // choosing A–Z saves it.
    await openOptions();
    expect(
      find.descendant(of: sortMenu, matching: find.text('Recent')),
      findsOneWidget,
    );
    await tester.tap(sortMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'A–Z'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Apply changes'));
    await tester.pumpAndSettle();
    expect(
      container.read(channelSortProvider).store.groups['channels'],
      ChannelSortMode.alpha,
    );
    expect(top(0), lessThan(top(1)));
    await openOptions();
    expect(
      find.descendant(of: sortMenu, matching: find.text('A–Z')),
      findsOneWidget,
    );

    // A sort synced while the sheet is open shows there, and Apply without
    // touching Sort keeps it rather than saving the old one back.
    container
        .read(channelSortProvider.notifier)
        .setSortModeFor('channels', ChannelSortMode.recent);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: sortMenu, matching: find.text('Recent')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Apply changes'));
    await tester.pumpAndSettle();
    expect(
      container.read(channelSortProvider).store.groups['channels'],
      ChannelSortMode.recent,
    );
    container
        .read(channelSortProvider.notifier)
        .setSortModeFor('channels', ChannelSortMode.alpha);
    await tester.pumpAndSettle();

    // A page-wide sort owns every section: the section's sort shows it,
    // can't change, and says why.
    await container
        .read(messagesDisplayProvider.notifier)
        .update(const MessagesDisplay(sort: ChannelSortMode.recent));
    await tester.pumpAndSettle();
    expect(top(7), lessThan(top(6)));
    await openOptions();
    expect(find.text('Sort follows Display options'), findsOneWidget);
    expect(
      find.descendant(of: sortMenu, matching: find.text('Recent')),
      findsOneWidget,
    );
    expect(tester.widget<AppListRow>(sortMenu).onTap, isNull);
    await tester.tap(find.byTooltip('Discard changes'));
    await tester.pumpAndSettle();

    // Per section hands the order back to the section's saved A–Z.
    await container
        .read(messagesDisplayProvider.notifier)
        .update(const MessagesDisplay());
    await tester.pumpAndSettle();
    expect(top(0), lessThan(top(1)));
    expect(
      container.read(channelSortProvider).store.groups['channels'],
      ChannelSortMode.alpha,
    );
  });

  testWidgets(
    'Messages keeps a desktop Unreads section when only its window changes',
    (tester) async {
      final keys = nostr.Keys.generate();
      final crypto = ChannelSortCrypto(keys.nsec, keys.public);
      final remote = NostrEvent.fromJson(
        nostr.Event.from(
          kind: EventKind.readState,
          tags: [
            ['d', 'channel-filter'],
          ],
          content: crypto.encrypt(
            jsonEncode(
              ChannelFilterStore.empty()
                  .edit('channels', ChannelFilterMode.unreads)
                  .toJson(),
            ),
          ),
          secretKey: nostr.Nip19.decode(payload: keys.nsec).data,
          createdAt: 10,
          verify: false,
        ).toMap(),
      );
      final manager = _filterTestManager(
        fetch: () async => [remote],
        testKeys: keys,
      );
      final channels = [
        for (var i = 0; i < 8; i++)
          Channel(
            id: 'team-$i',
            name: 'Team chat $i',
            description: '',
            memberCount: 1,
            channelType: 'stream',
            visibility: 'open',
            createdBy: 'abc',
            createdAt: DateTime(2025),
            lastMessageAt: DateTime(2025, 1, 1 + i),
            isMember: true,
          ),
      ];
      await tester.pumpWidget(
        buildTestable(
          realHome: true,
          overrides: [
            channelFilterProvider.overrideWithValue(manager),
            channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          ],
        ),
      );
      WidgetHelpers.selectMessagesTab(tester);
      await manager.refresh();
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
      await tester.ensureVisible(find.text('See all'));
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      Future<void> openOptions() async {
        await tester.tap(find.byTooltip('Team options').last);
        await tester.pumpAndSettle();
      }

      // Messages has no Unreads view: the section reads as Active, and
      // changing only its window saves the window beside desktop's Unreads.
      await openOptions();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('section-menu-View')),
          matching: find.text('Active'),
        ),
        findsOneWidget,
      );
      await _chooseSectionOption(tester, 'Active in the past', '3 days');
      await tester.tap(find.byTooltip('Apply changes'));
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
      expect(manager.store.windowFor('channels'), 3 * 86400);

      // Picking a view on Messages is a choice, and saves it.
      await openOptions();
      expect(find.text('3 days'), findsOneWidget);
      await _chooseSectionOption(tester, 'View', 'Active');
      await _chooseSectionOption(tester, 'Active in the past', '7 days');
      await tester.tap(find.byTooltip('Apply changes'));
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.active);
      expect(manager.store.windowFor('channels'), 7 * 86400);
      await tester.pumpWidget(const SizedBox());
      manager.dispose();
    },
  );

  testWidgets('See all saves a sort against the sections live at the time', (
    tester,
  ) async {
    final channels = [
      for (var i = 0; i < 8; i++)
        Channel(
          id: 'team-$i',
          name: 'Team chat $i',
          description: '',
          memberCount: 1,
          channelType: 'stream',
          visibility: 'open',
          createdBy: 'abc',
          createdAt: DateTime(2025),
          lastMessageAt: DateTime(2025, 1, 1 + i),
          isMember: true,
        ),
    ];
    final sort = _LiveIdSort();
    await tester.pumpWidget(
      buildTestable(
        realHome: true,
        overrides: [
          channelFilterProvider.overrideWithValue(
            _filterTestManager(
              cached: ChannelFilterStore.empty().edit(
                'channels',
                ChannelFilterMode.all,
              ),
            ),
          ),
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          channelSortProvider.overrideWith(() => sort),
          _testLayoutProvider.overrideWith(_TestLayout.new),
          sidebarLayoutProvider.overrideWith(
            (ref) => ref.watch(_testLayoutProvider),
          ),
        ],
      ),
    );
    WidgetHelpers.selectMessagesTab(tester);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomePage)),
    );
    await tester.ensureVisible(find.text('See all'));
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    // A section syncs in while See all is open.
    container.read(_testLayoutProvider.notifier).state = const WorkspaceLayout(
      sections: [WorkspaceSection(id: 'synced', name: 'Synced', order: 0)],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Team options').last);
    await tester.pumpAndSettle();
    await _chooseSectionOption(tester, 'Sort', 'A–Z');
    await tester.tap(find.byTooltip('Apply changes'));
    await tester.pumpAndSettle();
    expect(sort.saved, [('channels', ChannelSortMode.alpha)]);
    // The synced section counts as live, so its saved sort isn't pruned.
    expect(sort.liveIds.single, contains('synced'));
  });

  presenceListTests(
    (overrides) => buildTestable(overrides: overrides),
    testChannels,
  );

  testWidgets('a filter refresh that reads the same store keeps the list', (
    tester,
  ) async {
    final manager = _filterTestManager(cached: ChannelFilterStore.empty())
      ..ready = true;
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          channelFilterProvider.overrideWithValue(manager),
        ],
      ),
    );
    await tester.pumpAndSettle();

    var listBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget.runtimeType.toString() == '_SliverChannelsList') {
        listBuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    // A resume refresh notifies busy, then settles on an equal store.
    await manager.refresh();
    await tester.pumpAndSettle();
    expect(listBuilds, 0);

    await manager.save('channels', ChannelFilterMode.unreads);
    await tester.pumpAndSettle();
    expect(listBuilds, greaterThan(0));
    expect(find.text('general'), findsNothing);

    debugOnRebuildDirtyWidget = previous;
    await tester.pumpWidget(const SizedBox());
    manager.dispose();
  });

  testWidgets('read-only filter retains an empty header when no chats match', (
    tester,
  ) async {
    final manager = _filterTestManager(
      cached: ChannelFilterStore.empty().edit(
        'channels',
        ChannelFilterMode.unreads,
      ),
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          channelFilterProvider.overrideWithValue(manager),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('general'), findsNothing);
    expect(find.byTooltip('Team options'), findsOneWidget);
    await tester.tap(find.byTooltip('Team options'));
    await tester.pumpAndSettle();
    expect(find.text('general'), findsNothing);
    expect(
      tester
          .widget<AppListRow>(find.byKey(const ValueKey('section-menu-View')))
          .onTap,
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('See all'), findsOneWidget);
    expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
    await tester.pumpWidget(const SizedBox());
    manager.dispose();
  });

  testWidgets(
    'section view stages choices until Apply and reopens saved duration',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var publications = 0;
      final keys = nostr.Keys.generate();
      final crypto = ChannelSortCrypto(keys.nsec, keys.public);
      final remote = NostrEvent.fromJson(
        nostr.Event.from(
          kind: EventKind.readState,
          tags: [
            ['d', 'channel-filter'],
          ],
          content: crypto.encrypt(
            jsonEncode(
              ChannelFilterStore.empty()
                  .edit('channels', ChannelFilterMode.unreads)
                  .toJson(),
            ),
          ),
          secretKey: nostr.Nip19.decode(payload: keys.nsec).data,
          createdAt: 10,
          verify: false,
        ).toMap(),
      );
      final manager = _filterTestManager(
        fetch: () async => [remote],
        testKeys: keys,
        onPublish: () => publications++,
      );
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            channelFilterProvider.overrideWithValue(manager),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Team options'));
      await tester.pumpAndSettle();
      // Sort is available while preferences load. A late verified load must
      // update the untouched filter draft and never cause an All publication.
      await _chooseSectionOption(tester, 'Sort', 'Recent');
      await tester.pumpAndSettle();
      await manager.refresh();
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
      final unreads = tester.widget<AppListRow>(
        find.ancestor(
          of: find.text('Unreads'),
          matching: find.byType(AppListRow),
        ),
      );
      expect(unreads.trailing, isA<Icon>());
      await tester.tap(find.byTooltip('Apply changes'));
      await tester.pumpAndSettle();
      expect(publications, 0);
      expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
      await tester.tap(find.byTooltip('Team options'));
      await tester.pumpAndSettle();
      expect(find.text('Active in the past'), findsNothing);
      await _chooseSectionOption(tester, 'View', 'Active');
      await _chooseSectionOption(tester, 'Active in the past', '3 days');
      await _chooseSectionOption(tester, 'Active in the past', 'Custom…');
      expect(find.text('Active in the past'), findsNothing);
      await tester.drag(find.byType(ListWheelScrollView), const Offset(0, -44));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('3 days'), findsOneWidget);
      await _chooseSectionOption(tester, 'Active in the past', 'Custom…');
      final wheel = tester.widget<ListWheelScrollView>(
        find.byType(ListWheelScrollView),
      );
      (wheel.controller! as FixedExtentScrollController).jumpToItem(10);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Use period'));
      await tester.pumpAndSettle();
      expect(find.text('11 days'), findsOneWidget);
      expect(manager.store.modeFor('channels'), ChannelFilterMode.unreads);
      await tester.tap(find.byTooltip('Apply changes'));
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.active);
      expect(manager.store.windowFor('channels'), 11 * 86400);
      await tester.tap(find.byTooltip('Team options'));
      await tester.pumpAndSettle();
      final days = tester.widget<AppListRow>(
        find.ancestor(
          of: find.text('11 days'),
          matching: find.byType(AppListRow),
        ),
      );
      expect(days.trailing, isA<Icon>());
      await _chooseSectionOption(tester, 'View', 'All chats');
      expect(find.text('Active in the past'), findsNothing);
      await tester.tap(find.byTooltip('Discard changes'));
      await tester.pumpAndSettle();
      expect(manager.store.modeFor('channels'), ChannelFilterMode.active);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
      manager.dispose();
    },
  );

  testWidgets(
    'failed save keeps the duration draft until dismissal at enlarged text',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();
      try {
        final manager = _filterTestManager(failPublish: true)..ready = true;
        await tester.pumpWidget(
          buildTestable(
            textScaler: const TextScaler.linear(2),
            overrides: [
              channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
              channelFilterProvider.overrideWithValue(manager),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Team options'));
        await tester.pumpAndSettle();
        await _chooseSectionOption(tester, 'View', 'Active');
        await tester.pumpAndSettle();

        await _chooseSectionOption(tester, 'Active in the past', '7 days');
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Apply changes'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Could not confirm the filter save. Your choices are kept; try again.',
          ),
          findsOneWidget,
        );
        final failure = find.text(
          'Could not confirm the filter save. Your choices are kept; try again.',
        );
        final status = tester.getSemantics(failure);
        expect(status.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
        final errorRect = tester.getRect(failure);
        final headerRect = tester.getRect(find.byTooltip('Apply changes'));
        expect(errorRect.top, greaterThanOrEqualTo(0));
        expect(headerRect.bottom, lessThanOrEqualTo(errorRect.top));
        expect(errorRect.bottom, lessThanOrEqualTo(844));
        final selected = tester.widget<AppListRow>(
          find.ancestor(
            of: find.text('7 days'),
            matching: find.byType(AppListRow),
          ),
        );
        expect(selected.trailing, isA<Icon>());
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(manager.store.modeFor('channels'), ChannelFilterMode.all);
        expect(manager.store.windowFor('channels'), defaultActiveWindowSeconds);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        manager.dispose();
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('DM tile presence observation failure hides the dot', (
    tester,
  ) async {
    final relay = PresenceTestRelay();
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          relaySessionProvider.overrideWith(() => relay),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final dot = find.descendant(
      of: _dmTileFor('Alice'),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.constraints?.maxWidth == 8 &&
            widget.constraints?.maxHeight == 8,
      ),
    );
    expect(dot, findsNothing);
    relay.results.removeAt(0).complete([
      presenceEvent('relay', 'online', subject: 'alice', timestamp: 20),
    ]);
    await tester.pumpAndSettle();
    expect(dot, findsOneWidget);
    final onlineColor =
        (tester.widget<Container>(dot).decoration as BoxDecoration).color;
    await tester.pump(const Duration(seconds: 60));
    relay.results.removeAt(0).completeError(Exception('unavailable'));
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
    await tester.pump(const Duration(seconds: 60));
    relay.results.removeAt(0).complete([]);
    await tester.pumpAndSettle();
    expect(dot, findsOneWidget);
    expect(
      (tester.widget<Container>(dot).decoration as BoxDecoration).color,
      isNot(onlineColor),
    );
    relay.emit(presenceEvent('alice', 'online', timestamp: 21));
    await tester.pumpAndSettle();
    expect(
      (tester.widget<Container>(dot).decoration as BoxDecoration).color,
      onlineColor,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a DM row stops following presence once it is gone', (
    tester,
  ) async {
    final relay = PresenceTestRelay();
    final channels = _FakeNotifier(testChannels);
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => channels),
          relaySessionProvider.overrideWith(() => relay),
        ],
      ),
    );
    await tester.pumpAndSettle();
    relay.results.removeAt(0).complete([
      presenceEvent('relay', 'online', subject: 'alice', timestamp: 20),
    ]);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(_dmTileFor('Alice')),
    );
    expect(container.read(presenceCacheProvider)['alice'], 'online');

    channels.replaceChannels([
      for (final channel in testChannels)
        if (channel.channelType != 'dm') channel,
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsNothing);
    await tester.pump(PresenceCacheNotifier.releaseDelay);
    expect(relay.unsubscribes, 1);
    expect(container.read(presenceCacheProvider), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final label in ['Team options', 'Design options']) {
    testWidgets('$label exposes a labeled button and tap action', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          buildTestable(
            overrides: [
              channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
              channelSectionsProvider.overrideWith(
                () => _FakeChannelSectionsNotifier(
                  const ChannelSectionStore(
                    sections: [
                      ChannelSection(
                        id: 'section-1',
                        name: 'Design',
                        icon: '🎨',
                        order: 0,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final control = find.bySemanticsLabel(label);
        expect(control, findsOneWidget);
        final node = tester.getSemantics(control);
        expect(node.flagsCollection.isButton, isTrue);
        expect(
          node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
        node.owner!.performAction(node.id, ui.SemanticsAction.tap);
        await tester.pumpAndSettle();
        // The approved section-view sheet replaces the original popover;
        // the same accessible button must still open the section controls.
        final title = tester.widget<Text>(
          find.byKey(const ValueKey('buzz-sheet-title')),
        );
        expect(title.data, label == 'Team options' ? 'Team' : 'Design');
        expect(find.text('Sort'), findsOneWidget);
        expect(find.text('View'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('section ellipsis aligns with temporary channel icon', (
    tester,
  ) async {
    final temporary = Channel(
      id: 'temporary',
      name: 'temporary',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 1,
      isMember: true,
      ttlSeconds: 3600,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier([temporary])),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final ellipsis = find.descendant(
      of: find.byTooltip('Team options'),
      matching: find.byIcon(BuzzIcons.ellipsis),
    );
    expect(
      tester.getCenter(ellipsis).dx,
      closeTo(
        tester
            .getCenter(find.byKey(const Key('channel-ephemeral-temporary')))
            .dx,
        0.01,
      ),
    );
  });

  testWidgets(
    'unread dots align with trailing icons and follow the temporary clock',
    (tester) async {
      final temporary = Channel(
        id: 'temporary',
        name: 'temporary',
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 1,
        isMember: true,
        ttlSeconds: 3600,
      );
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(
              () => _FakeNotifier(
                [temporary, testChannels.first],
                observedEventsByChannel: {
                  for (final id in ['temporary', testChannels.first.id])
                    id: [
                      _observed(
                        id: 'mention-$id',
                        createdAt: 20,
                        highPriority: true,
                      ),
                    ],
                },
              ),
            ),
            readStateProvider.overrideWith(
              () => _FakeReadStateNotifier(
                const ReadStateState(
                  isReady: true,
                  pubkey: 'pk',
                  contexts: {},
                  version: 0,
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final ellipsis = find.descendant(
        of: find.byTooltip('Team options'),
        matching: find.byIcon(BuzzIcons.ellipsis),
      );
      final clock = tester.getCenter(
        find.byKey(const Key('channel-ephemeral-temporary')),
      );
      final dot = tester.getCenter(
        find.byKey(const ValueKey('channel-attention-dot-temporary')),
      );
      final otherDot = tester.getCenter(
        find.byKey(ValueKey('channel-attention-dot-${testChannels.first.id}')),
      );
      expect(dot.dx, closeTo(tester.getCenter(ellipsis).dx, 0.01));
      expect(dot.dx, closeTo(otherDot.dx, 0.01));
      expect(clock.dx, lessThan(dot.dx));
      expect(clock.dy, closeTo(dot.dy, 0.01));
    },
  );

  testWidgets('shows channel visibility icons and excludes Solo chats', (
    tester,
  ) async {
    final channels = [
      testChannels.first,
      for (final creator in ['aabb', 'other', 'agent'])
        for (final visibility in ['private', 'open'])
          Channel(
            id: 'labeled-$creator-$visibility',
            name: 'labeled-$creator-$visibility',
            channelType: 'stream',
            visibility: visibility,
            labels: const ['buzz.solo'],
            description: '',
            createdBy: creator,
            createdAt: DateTime(2025),
            memberCount: 2,
            isMember: true,
          ),
      for (final type in ['stream', 'solo'])
        Channel(
          id: 'private-$type',
          name: 'private-$type',
          channelType: type,
          visibility: 'private',
          description: '',
          createdBy: 'aabb',
          createdAt: DateTime(2025),
          memberCount: 1,
          isMember: true,
        ),
    ];
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          myPubkeyProvider.overrideWithValue('aabb'),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final publicIcon = find.byKey(const ValueKey('channel-icon-1'));
    final privateIcon = find.byKey(
      const ValueKey('channel-icon-private-stream'),
    );
    expect(tester.widget<Icon>(publicIcon).icon, BuzzIcons.hash);
    expect(tester.widget<Icon>(privateIcon).icon, BuzzIcons.lock);
    expect(tester.getTopLeft(publicIcon).dx, tester.getTopLeft(privateIcon).dx);
    expect(find.text('private-solo'), findsNothing);
    for (final creator in ['aabb', 'other', 'agent']) {
      for (final visibility in ['private', 'open']) {
        expect(find.text('labeled-$creator-$visibility'), findsNothing);
      }
    }
  });

  testWidgets('shows grouped channel list when data loads', (tester) async {
    // Valid fixture keys whose npub encodings were verified against the
    // NIP-19 codec independently of the code under test.
    const a11ce =
        'a11ce00000000000000000000000000000000000000000000000000000000000';
    const b0b =
        'b0b0000000000000000000000000000000000000000000000000000000000000';
    final unnamedDm = Channel(
      id: 'dm-unnamed',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: 'aabb',
      createdAt: DateTime(2025),
      memberCount: 2,
      participants: [shortPubkey(a11ce), 'Test'],
      participantPubkeys: const [a11ce, 'aabb'],
      isMember: true,
    );
    final groupDm = Channel(
      id: 'dm-group',
      name: 'Group DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: 'aabb',
      createdAt: DateTime(2025),
      memberCount: 3,
      participants: [shortPubkey(a11ce), shortPubkey(b0b), 'Test'],
      participantPubkeys: const [a11ce, b0b, 'aabb'],
      isMember: true,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(
            () => _FakeNotifier([...testChannels, unnamedDm, groupDm]),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('general'), findsOneWidget);
    expect(find.text('design-forum'), findsNothing);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Team'), findsOneWidget);
    expect(find.text('FORUMS'), findsNothing);
    expect(find.text('Direct messages'), findsOneWidget);
    expect(find.text('Community'), findsNothing);
    expect(find.byTooltip('Create'), findsOneWidget);
    expect(find.byTooltip('Team options'), findsOneWidget);
    expect(find.byIcon(BuzzIcons.ellipsis), findsWidgets);
    expect(find.byIcon(BuzzIcons.arrowUpDown), findsNothing);
    expect(find.byTooltip('Direct messages options'), findsOneWidget);

    // DM identity display: the unnamed counterpart tile renders its
    // compact npub label, but its avatar initial stays keyed to the hex
    // public key — never the `N` the npub label starts with. The named
    // tile keeps its authored initial from the positional participant
    // label even without a cached profile.
    expect(find.text(shortPubkey(a11ce)), findsOneWidget);
    expect(_dmTileAvatarInitial(tester, shortPubkey(a11ce)), 'A');
    expect(_dmTileAvatarInitial(tester, 'Alice'), 'A');
    // A multi-counterpart DM still takes the group count badge — the
    // single-counterpart avatar above is not shared with it.
    final groupTile = _dmTileFor('${shortPubkey(a11ce)}, ${shortPubkey(b0b)}');
    expect(
      find.descendant(of: groupTile, matching: find.byType(AvatarImage)),
      findsNothing,
    );
    expect(
      find.descendant(of: groupTile, matching: find.text('2')),
      findsOneWidget,
    );

    expect(
      tester
          .getTopRight(
            find.descendant(
              of: find.byTooltip('Team options'),
              matching: find.byIcon(BuzzIcons.ellipsis),
            ),
          )
          .dx,
      closeTo(tester.getTopRight(find.byTooltip('Team options')).dx - 15, 0.01),
    );
    await tester.tap(find.byTooltip('Team options'));
    await tester.pumpAndSettle();
    expect(find.text('Recent'), findsNothing);
    expect(find.text('A–Z'), findsOneWidget);
    expect(find.text('View'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    final alpha = tester.widget<AppListRow>(
      find.ancestor(of: find.text('A–Z'), matching: find.byType(AppListRow)),
    );
    expect(alpha.trailing, isA<Icon>());
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    for (final label in ['general', 'Alice']) {
      final text = tester.widget<Text>(find.text(label));
      expect(text.style?.fontSize, navigationChatTitleTextStyle.fontSize);
      expect(text.style?.height, navigationChatTitleTextStyle.height);
      expect(text.style?.color, const Color(0xFF404040));
    }
    expect(find.byKey(const ValueKey('channel-icon-1')), findsOneWidget);
    final sectionTitle = tester.widget<Text>(find.text('Team'));
    expect(sectionTitle.style?.fontSize, navigationChatTitleTextStyle.fontSize);
    expect(sectionTitle.style?.fontWeight, FontWeight.w600);
  });

  testWidgets('section titles toggle their rows at the list gutter', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestable(
        soloSliver: const SliverToBoxAdapter(),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Team')).dx, Grid.gutter);
    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    expect(find.text('general'), findsNothing);
    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    expect(find.text('general'), findsOneWidget);
  });

  testWidgets('keys DM tile fallback avatars to the non-self counterpart', (
    tester,
  ) async {
    // Valid fixture keys whose npub encodings were verified against the
    // NIP-19 codec independently of the code under test. The current user
    // (aabb, from the fake profile) is listed FIRST — member order does
    // not guarantee the counterpart is first — so an avatar that keys off
    // the first participant would identify the current user while the
    // label beside it identifies the counterpart.
    const b0b =
        'b0b0000000000000000000000000000000000000000000000000000000000000';
    final selfFirstUnnamedDm = Channel(
      id: 'dm-self-first-unnamed',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: 'aabb',
      createdAt: DateTime(2025),
      memberCount: 2,
      participants: ['Test', shortPubkey(b0b)],
      participantPubkeys: const ['aabb', b0b],
      isMember: true,
    );
    final selfFirstNamedDm = Channel(
      id: 'dm-self-first-named',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: 'aabb',
      createdAt: DateTime(2025),
      memberCount: 2,
      participants: const ['Test', 'Dana'],
      participantPubkeys: const ['aabb', b0b],
      isMember: true,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(
            () => _FakeNotifier([selfFirstUnnamedDm, selfFirstNamedDm]),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // Label and avatar agree on the counterpart's key: the compact npub
    // names the unnamed counterpart, and the avatar initial is keyed to
    // that same hex key — never the current user's `A`.
    expect(find.text(shortPubkey(b0b)), findsOneWidget);
    expect(_dmTileAvatarInitial(tester, shortPubkey(b0b)), 'B');
    // A named counterpart listed second keeps its authored initial too —
    // `D`, not its key's `B`, proves the name is the initial's source.
    expect(_dmTileAvatarInitial(tester, 'Dana'), 'D');
  });

  testWidgets('keys the self-DM tile avatar to the current user key', (
    tester,
  ) async {
    // A self-DM lists only the current user, so the tile label falls back
    // to the sole participant — the compact npub of the current user's
    // own key.
    const b0b =
        'b0b0000000000000000000000000000000000000000000000000000000000000';
    final selfDm = Channel(
      id: 'dm-self',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: b0b,
      createdAt: DateTime(2025),
      memberCount: 1,
      participants: [shortPubkey(b0b)],
      participantPubkeys: const [b0b],
      isMember: true,
    );
    await tester.pumpWidget(
      buildTestable(
        // Without a signing key the tile falls back to the profile's pubkey,
        // so the self-DM needs the fake profile keyed to the same participant.
        profile: _FakeProfileNotifier(pubkey: b0b),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier([selfDm])),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // The compact-npub label and its avatar identify the same key: the
    // hex-key initial `B`, never the `N` the npub label starts with.
    expect(find.text(shortPubkey(b0b)), findsOneWidget);
    expect(_dmTileAvatarInitial(tester, shortPubkey(b0b)), 'B');
  });

  testWidgets('a 1:1 DM row leaves out the viewer before a profile loads', (
    tester,
  ) async {
    // A fresh invite join has a signing key but no saved profile, so the
    // relay labels the viewer by compact npub.
    const me =
        'c0de000000000000000000000000000000000000000000000000000000000000';
    const carol =
        'ca40100000000000000000000000000000000000000000000000000000000000';
    final dm = Channel(
      id: 'dm-carol',
      name: 'DM',
      channelType: 'dm',
      visibility: 'open',
      description: 'Direct message',
      createdBy: carol,
      createdAt: DateTime(2025),
      memberCount: 2,
      participants: ['Carol', shortPubkey(me)],
      participantPubkeys: const [carol, me],
      isMember: true,
    );
    await tester.pumpWidget(
      buildTestable(
        profile: _NoProfileNotifier(),
        overrides: [
          myPubkeyProvider.overrideWithValue(me),
          channelsProvider.overrideWith(() => _FakeNotifier([dm])),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Carol'), findsOneWidget);
    expect(find.textContaining(shortPubkey(me)), findsNothing);
    // A single counterpart gets its own avatar, not a "2" group count.
    expect(_dmTileAvatarInitial(tester, 'Carol'), 'C');
  });

  testWidgets(
    'a DM peer with no profile is not asked for again on presence changes',
    (tester) async {
      const me =
          'c0de000000000000000000000000000000000000000000000000000000000000';
      const peer =
          'ca40100000000000000000000000000000000000000000000000000000000000';
      final dm = Channel(
        id: 'dm-without-profiles',
        name: 'DM',
        channelType: 'dm',
        visibility: 'private',
        description: 'Direct message',
        createdBy: peer,
        createdAt: DateTime(2025),
        memberCount: 2,
        participants: [shortPubkey(peer), shortPubkey(me)],
        participantPubkeys: const [peer, me],
        isMember: true,
      );
      // The relay answers every profile query empty, so the peer stays unnamed.
      final relay = _PeerProfileQueryRelay(peer)..emptySnapshots = true;
      await tester.pumpWidget(
        buildTestable(
          messages: true,
          profile: _NoProfileNotifier(),
          overrides: [
            myPubkeyProvider.overrideWithValue(me),
            channelsProvider.overrideWith(() => _FakeNotifier([dm])),
            relaySessionProvider.overrideWith(() => relay),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.textContaining(shortPubkey(peer)), findsOneWidget);
      expect(relay.subscriptions, greaterThan(0));
      final initial = relay.peerProfileQueries;
      for (final (index, status) in ['online', 'away', 'online'].indexed) {
        relay.emit(presenceEvent(peer, status, timestamp: 1000 + index));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
      }
      // The empty answer is remembered, so presence rebuilds don't re-ask.
      expect(relay.peerProfileQueries, initial);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('sizes the community header for accessible text', (tester) async {
    await tester.pumpWidget(
      buildTestable(
        textScaler: const TextScaler.linear(2),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final appBar = tester.widget<FrostedAppBar>(
      find.byType(FrostedAppBar).last,
    );
    final titleStyle = appBar.titleStyle!;
    expect(titleStyle.fontSize, 22);
    expect(
      tester
          .getSize(
            find.descendant(
              of: find.byType(FrostedAppBar).last,
              matching: find.byKey(
                const ValueKey('frosted-app-bar-background'),
              ),
            ),
          )
          .height,
      closeTo(
        frostedAppBarHeight(
          tester.element(find.byType(FrostedAppBar).last),
          titleStyle: titleStyle,
          bottomHeight: appBar.bottomHeight,
        ),
        0.01,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('interrupts a ballistic scroll from a transparent list gap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final channels = List.generate(
      40,
      (index) => Channel(
        id: 'channel-$index',
        name: 'channel-$index',
        channelType: 'stream',
        visibility: 'open',
        description: 'Channel $index',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 10,
        isMember: true,
      ),
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelFilterProvider.overrideWithValue(
            _filterTestManager(
              cached: ChannelFilterStore.empty().edit(
                'channels',
                ChannelFilterMode.all,
                previewCount: 0,
              ),
            ),
          ),
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final scrollView = find.byType(CustomScrollView);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scrollView, matching: find.byType(Scrollable)).first,
    );
    await tester.fling(scrollView, const Offset(0, -300), 2400);
    await tester.pump(const Duration(milliseconds: 32));
    final ballisticOffset = scrollable.position.pixels;
    await tester.pump(const Duration(milliseconds: 32));
    expect(scrollable.position.pixels, greaterThan(ballisticOffset));

    // x=1 is inside the scroll viewport but outside the padded section rows.
    // A drag beginning here must still enter the scrollable's gesture arena.
    final interruptingDrag = await tester.startGesture(const Offset(1, 300));
    await interruptingDrag.moveBy(const Offset(0, 80));
    await tester.pump();

    expect(scrollable.position.pixels, lessThan(ballisticOffset));
    await interruptingDrag.up();
  });

  testWidgets('pull to refresh restarts the Solo reader', (tester) async {
    var soloReads = 0;
    await tester.pumpWidget(
      buildTestable(
        soloSliver: const SliverToBoxAdapter(child: Text('Solo inventory')),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          meGroupsProvider.overrideWith((ref) {
            soloReads++;
            return Stream.value(const MeGroups());
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BeeRefreshIndicator), findsNothing);
    final before = soloReads;

    await tester.timedDrag(
      find.byType(CustomScrollView),
      const Offset(0, 320),
      const Duration(milliseconds: 500),
    );
    await tester.pumpAndSettle();

    expect(soloReads, before + 1);
  });

  testWidgets('keeps the Buzz background fixed behind the channels list', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestable(
        topSectionGradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.yellow, Colors.blue],
        ),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('frosted-scaffold-pinned-gradient')),
      findsOneWidget,
    );
    expect(find.byType(DecoratedSliver), findsNothing);
    final gradientBackground = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('frosted-scaffold-pinned-gradient')),
    );
    final gradient =
        (gradientBackground.decoration as BoxDecoration).gradient
            as LinearGradient;
    expect(gradient.end, Alignment.bottomCenter);

    final appBar = tester.widget<FrostedAppBar>(
      find.byType(FrostedAppBar).last,
    );
    expect(appBar.frosted, isFalse);

    expect(appBar.bottomHeight, Grid.xxs);
  });

  testWidgets('builds Home header frost progressively while scrolling', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 160);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      buildTestable(
        topSectionGradient: const LinearGradient(
          colors: [Colors.yellow, Colors.blue],
        ),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThanOrEqualTo(Grid.xxl));

    scrollable.position.jumpTo(Grid.xl / 2);
    await tester.pump();
    var appBar = tester.widget<FrostedAppBar>(find.byType(FrostedAppBar).last);
    expect(appBar.frosted, isTrue);

    scrollable.position.jumpTo(Grid.xxl);
    await tester.pump();
    appBar = tester.widget<FrostedAppBar>(find.byType(FrostedAppBar).last);
    expect(appBar.frosted, isTrue);
  });

  testWidgets(
    'iPhone Messages pins controls and scrolls filters with the list',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(390, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final channels = List.generate(
        35,
        (i) => Channel(
          id: 'scroll-$i',
          name: 'scroll-$i',
          channelType: 'stream',
          visibility: 'open',
          description: '',
          createdBy: 'abc',
          createdAt: DateTime.now(),
          memberCount: 2,
          isMember: true,
          lastMessageAt: DateTime.now(),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'messages-display.v1:reverse',
        '{"mode":"all","count":0}',
      );
      await tester.pumpWidget(
        buildTestable(
          messages: true,
          prefs: prefs,
          overrides: [
            mobileSectionOrderKeyProvider.overrideWithValue('reverse'),
            channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final toolbar = find.byType(FrostedAppBar).first;
      final start = tester.getRect(toolbar);
      Future<void> scroll(double offset) async {
        position.jumpTo(offset);
        await tester.pumpAndSettle();
      }

      expect(position.maxScrollExtent, greaterThan(400));
      await scroll(400);
      expect(tester.getRect(toolbar), start);
      expect(find.text('Unreads').hitTestable(), findsNothing);
      await scroll(240);
      expect(tester.getRect(toolbar), start);
      expect(find.text('Unreads').hitTestable(), findsNothing);
      await scroll(0);
      expect(find.text('Unreads').hitTestable(), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('Home keeps its header fade after returning from search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      buildTestable(
        realHome: true,
        topSectionGradient: const LinearGradient(
          colors: [Colors.yellow, Colors.blue],
        ),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    WidgetHelpers.selectMessagesTab(tester);
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    final header = find.byType(FrostedAppBar).first;
    // Messages is always frosted, so check the scrolled-under state itself.
    bool scrolledUnder() => tester
        .widget<FrostedScrollUnderScope>(
          find
              .ancestor(
                of: header,
                matching: find.byType(FrostedScrollUnderScope),
              )
              .first,
        )
        .isScrolledUnder;
    final headerFade = find.byWidgetPredicate(
      (w) => w is NavigationBackdrop && w.fade,
    );
    expect(scrolledUnder(), isFalse);
    // Enter Search with the list already scrolled.
    position.jumpTo(24);
    await tester.pumpAndSettle();
    // Content scrolled under the header fades out toward the top.
    expect(scrolledUnder(), isTrue);
    expect(find.descendant(of: header, matching: headerFade), findsOneWidget);
    final offset = position.pixels;
    tester
        .widget<MessagesNavigationBar>(find.byType(MessagesNavigationBar))
        .selectTab(MobileTab.search);
    await tester.pumpAndSettle();
    WidgetHelpers.selectMessagesTab(tester);
    await tester.pumpAndSettle();
    expect(position.pixels, offset);
    expect(scrolledUnder(), isTrue);
    expect(find.descendant(of: header, matching: headerFade), findsOneWidget);
    // On a tablet the list fills the screen behind the header, and screen
    // readers still reach the title and chips before the channels.
    tester.view.physicalSize = const Size(1024, 600);
    await tester.pumpAndSettle();
    final order = [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        node.label,
    ];
    final firstChannel = order.indexOf('general');
    expect(firstChannel, isNot(-1));
    expect(order.indexOf('Messages'), inInclusiveRange(0, firstChannel - 1));
    expect(order.indexOf('Unreads'), inInclusiveRange(0, firstChannel - 1));
  });

  for (final routeKind in ['material', 'custom']) {
    testWidgets(
      'Channels replays native scroll state on return: route=$routeKind',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(390, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <int, List<MethodCall>>{};
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          if (call.method == 'create') {
            final args = call.arguments as Map;
            if (args['viewType'] == IosNavigationBar.viewType) {
              final id = args['id'] as int;
              calls[id] = [];
              messenger.setMockMethodCallHandler(
                MethodChannel('${IosNavigationBar.viewType}/$id'),
                (call) async {
                  calls[id]!.add(call);
                  return null;
                },
              );
            }
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            null,
          );
          for (final id in calls.keys) {
            messenger.setMockMethodCallHandler(
              MethodChannel('${IosNavigationBar.viewType}/$id'),
              null,
            );
          }
        });
        await tester.pumpWidget(
          buildTestable(
            realHome: false,
            overrides: [
              channelFilterProvider.overrideWithValue(
                _filterTestManager(
                  cached: ChannelFilterStore.empty().edit(
                    'channels',
                    ChannelFilterMode.all,
                    previewCount: 0,
                  ),
                ),
              ),
              channelsProvider.overrideWith(
                () => _FakeNotifier(
                  List.generate(
                    40,
                    (i) => Channel(
                      id: 'channel-$i',
                      description: '',
                      createdBy: 'test',
                      createdAt: DateTime(2026),
                      memberCount: 1,
                      visibility: 'open',
                      name: 'channel-$i',
                      channelType: 'stream',
                      isMember: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final homeCalls = calls.values.single;
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(CustomScrollView),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        position.jumpTo(200);
        await tester.pumpAndSettle();
        final scrolledOffset =
            homeCalls.where((call) => call.method == 'scroll').last.arguments
                as double;
        expect(scrolledOffset, greaterThan(0));
        final navigator = tester.state<NavigatorState>(
          find.byType(Navigator).first,
        );
        void openCoveringRoute() {
          unawaited(
            navigator.push<void>(
              routeKind == 'custom'
                  ? PageRouteBuilder<void>(
                      opaque: true,
                      pageBuilder: (_, _, _) =>
                          const Scaffold(body: Text('Custom route')),
                    )
                  : MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('Channel')),
                    ),
            ),
          );
        }

        openCoveringRoute();
        await tester.pumpAndSettle();
        homeCalls.clear();
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final earlyRestores = homeCalls
            .where((call) => call.method == 'prepareForReveal')
            .length;
        expect(earlyRestores, greaterThan(0));
        await tester.pumpAndSettle();
        expect(
          homeCalls.where((call) => call.method == 'prepareForReveal').length,
          greaterThan(earlyRestores),
          reason:
              'Replay again after the outgoing route and Home transform settle.',
        );
        expect(position.pixels, 200);
        expect(
          homeCalls
              .where((call) => call.method == 'scroll')
              .map((call) => call.arguments),
          contains(scrolledOffset),
        );
        expect(homeCalls.last.method, 'prepareForReveal');
        // The replay must use the live offset, including returning at the top.
        position.jumpTo(0);
        await tester.pumpAndSettle();
        openCoveringRoute();
        await tester.pumpAndSettle();
        homeCalls.clear();
        navigator.pop();
        await tester.pumpAndSettle();
        expect(
          homeCalls
              .where((call) => call.method == 'scroll')
              .map((call) => call.arguments),
          contains(0.0),
        );
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('a custom section with a built-in ID sits beside that section', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestable(
        messages: true,
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          channelSectionsProvider.overrideWith(
            () => _FakeChannelSectionsNotifier(
              const ChannelSectionStore(
                sections: [
                  ChannelSection(id: 'channels', name: 'Launch', order: 0),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Launch'), findsOneWidget);
    expect(find.text('Team'), findsOneWidget);
  });

  testWidgets('truncates long custom section names beside the menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const sectionName = 'A deliberately long custom section name for testing';
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          channelSectionsProvider.overrideWith(
            () => _FakeChannelSectionsNotifier(
              const ChannelSectionStore(
                sections: [
                  ChannelSection(id: 'section-1', name: sectionName, order: 0),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final label = tester.widget<Text>(find.text(sectionName));
    expect(label.maxLines, 1);
    expect(label.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'section options preserve management actions and open the same sheet on Duo',
    (tester) async {
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            myPubkeyProvider.overrideWithValue('aabb'),
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            channelSectionsProvider.overrideWith(
              () => _FakeChannelSectionsNotifier(
                const ChannelSectionStore(
                  sections: [
                    ChannelSection(
                      id: 'section-1',
                      name: 'Design',
                      icon: '🎨',
                      order: 0,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Desktop draws workspace icons as decoration before the name.
      expect(find.text('🎨'), findsOneWidget);
      final sectionRow = find
          .ancestor(of: find.text('Design'), matching: find.byType(Row))
          .first;
      final chevron = find.descendant(
        of: sectionRow,
        matching: find.byIcon(BuzzIcons.chevronDown),
      );
      final fade = find.ancestor(
        of: chevron,
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(fade.first).opacity, 0);
      for (final divider in tester.widgetList<Divider>(find.byType(Divider))) {
        expect(
          divider.color,
          AppTheme.light().colorScheme.onSurface.withValues(alpha: 0.07),
        );
      }
      expect(
        tester
            .getTopRight(
              find.descendant(
                of: find.byKey(const Key('section-menu-section-1')),
                matching: find.byIcon(BuzzIcons.ellipsis),
              ),
            )
            .dx,
        closeTo(
          tester
                  .getTopRight(find.byKey(const Key('section-menu-section-1')))
                  .dx -
              15,
          0.01,
        ),
      );
      await tester.tap(find.byKey(const Key('section-menu-section-1')));
      await tester.pumpAndSettle();

      for (final (label, icon) in [
        ('Rename section', BuzzIcons.pencil),
        ('Reorder sections', BuzzIcons.arrowUpDown),
        ('Delete section', BuzzIcons.trash2),
      ]) {
        final row = find.ancestor(
          of: find.text(label),
          matching: find.byType(AppListRow),
        );
        expect(
          find.descendant(of: row, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }
      final deleteText = tester.widget<Text>(find.text('Delete section'));
      expect(
        deleteText.style?.color,
        Theme.of(tester.element(find.text('Delete section'))).colorScheme.error,
      );
      final deleteIcon = tester.widget<Icon>(
        find.descendant(
          of: find.ancestor(
            of: find.text('Delete section'),
            matching: find.byType(AppListRow),
          ),
          matching: find.byIcon(BuzzIcons.trash2),
        ),
      );
      expect(deleteIcon.color, deleteText.style?.color);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(951, 669);
        tester.view.padding = const FakeViewPadding(right: 76);
        tester.view.viewPadding = const FakeViewPadding(right: 76);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(const SizedBox.shrink());
        final sections = _FakeChannelSectionsNotifier(
          const ChannelSectionStore(
            sections: [
              ChannelSection(id: 'section-1', name: 'Design\u0085', order: 0),
            ],
          ),
        );
        await tester.pumpWidget(
          buildTestable(
            realHome: true,
            overrides: [
              myPubkeyProvider.overrideWithValue('aabb'),
              channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
              channelSectionsProvider.overrideWith(() => sections),
            ],
          ),
        );
        WidgetHelpers.selectMessagesTab(tester);
        await tester.pumpAndSettle();
        Future<void> menuAction(
          String trigger,
          String action, {
          bool prefix = false,
        }) async {
          final menu = tester.widget<IosMessageCreateButton>(
            find.byWidgetPredicate(
              (w) =>
                  w is IosMessageCreateButton &&
                  (prefix
                      ? w.accessibilityLabel.startsWith(trigger)
                      : w.accessibilityLabel == trigger),
            ),
          );
          menu.actions.singleWhere((a) => a.label == action).onPressed!();
          await tester.pumpAndSettle();
        }

        pressNativeNavigationControl(tester, 'Messages options');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Edit sections'));
        await tester.tap(find.text('Edit sections'));
        await tester.pumpAndSettle();
        expect(find.text('Display Options'), findsNothing);
        expect(find.byType(ReorderableListView), findsOneWidget);
        const editor = MethodChannel('buzz/profile_text_editor');
        final messenger = tester.binding.defaultBinaryMessenger;
        MethodCall? rename;
        messenger.setMockMethodCallHandler(editor, (call) async {
          rename = call;
          return {'name': 'Design', 'icon': '🎨'};
        });
        addTearDown(() => messenger.setMockMethodCallHandler(editor, null));
        await menuAction('Design', 'Rename', prefix: true);
        await tester.pumpAndSettle();
        expect(sections.lastRename, (name: null, icon: '🎨'));
        expect(rename?.method, 'presentSection');
        expect(rename?.arguments.containsKey('icon'), isTrue);
        expect(rename?.arguments['title'], 'Rename section');
        expect(rename?.arguments['initialValue'], 'Design\u0085');
        expect(rename?.arguments['requireNonEmpty'], isTrue);
        final actions = tester.widget<IosMessageCreateButton>(
          find.byWidgetPredicate(
            (w) =>
                w is IosMessageCreateButton &&
                w.accessibilityLabel.startsWith('Design'),
          ),
        );
        expect(actions.iconSize, 16);
        expect(actions.actions.map((a) => a.label), ['Rename', 'Remove']);
        expect(find.byType(ReorderableListView), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        final options = nativeNavigationControl('Messages options');
        expect(ModalRoute.of(tester.element(options))!.isCurrent, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('channel rows keep their full width as the touch target', (
    tester,
  ) async {
    final pane = ConversationPaneController();
    addTearDown(pane.dispose);
    await tester.pumpWidget(
      buildTestable(
        pane: pane,
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final bounds = tester.getRect(find.byKey(const ValueKey('1')));
    final edges = [
      Offset(bounds.left + 6, bounds.center.dy),
      Offset(bounds.right - 6, bounds.center.dy),
    ];
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    for (final edge in edges) {
      await tester.longPressAt(edge);
      await tester.pumpAndSettle();
      expect(find.byType(ChannelDetailsPage), findsNothing);
      expect(find.text('Mark unread'), findsOneWidget);
      expect(find.text('Move to section…'), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();

      await tester.tapAt(edge);
      await tester.pump();
      expect(pane.selectedId, '1');
      pane.clear();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('aligns the top, section, row, and skeleton label columns', (
    tester,
  ) async {
    final relaySession = _ReconnectingRelaySession();
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          relaySessionProvider.overrideWith(() => relaySession),
        ],
      ),
    );
    relaySession.connect();
    await tester.pumpAndSettle();

    expect(find.text('Community'), findsNothing);
    final sectionLabelX = tester.getTopLeft(find.text('Team')).dx;
    final rowLabelX = tester.getTopLeft(find.text('general')).dx;
    final rowIconX = tester
        .getTopLeft(find.byKey(const ValueKey('channel-icon-1')))
        .dx;
    final row = find.byKey(const ValueKey('1'));
    final bounds = tester.getRect(row);
    final selection = tester.getRect(
      find.descendant(of: row, matching: find.byType(InkWell)).first,
    );
    expect(selection.left - bounds.left, Grid.gutter - Grid.xxs);
    expect(bounds.right - selection.right, Grid.gutter - Grid.xxs);
    expect(sectionLabelX, rowIconX);
    expect(rowLabelX, greaterThan(rowIconX));

    relaySession.setReconnecting();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    final skeletonSectionLabelX = tester
        .getTopLeft(
          find.byKey(const Key('channels-skeleton-section-label')).first,
        )
        .dx;
    final skeletonRowLabelX = tester
        .getTopLeft(
          find.byKey(const Key('channels-skeleton-row-label-0')).first,
        )
        .dx;
    expect(skeletonRowLabelX, rowLabelX);
    expect(skeletonSectionLabelX, sectionLabelX);
  });

  testWidgets(
    'community avatar remains in Home while profile moves out of header',
    (tester) async {
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final appBar = find.byType(FrostedAppBar).last;
      final community = find.descendant(
        of: appBar,
        matching: find.byType(ClipRSuperellipse),
      );
      expect(tester.getSize(community), const Size.square(36));
      expect(find.byTooltip('Create'), findsOneWidget);
    },
  );

  testWidgets('keeps cached channels visible while reconnecting', (
    tester,
  ) async {
    final relaySession = _ReconnectingRelaySession();
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          relaySessionProvider.overrideWith(() => relaySession),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(
      tester.widget<SkeletonReveal>(find.byType(SkeletonReveal)).loading,
      isFalse,
    );
    expect(
      tester
          .widget<Opacity>(find.byKey(const Key('skeleton-reveal-content')))
          .opacity,
      1,
    );
    expect(find.text('general'), findsOneWidget);
    relaySession.connect();
    await tester.pumpAndSettle();
    expect(find.text('general'), findsOneWidget);
  });

  testWidgets('keeps a fetched empty channel list visible during reconnect', (
    tester,
  ) async {
    final relaySession = _ReconnectingRelaySession(
      initialStatus: SessionStatus.connected,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(const [])),
          relaySessionProvider.overrideWith(() => relaySession),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No conversations yet'), findsOneWidget);
    relaySession.setReconnecting();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(
      tester.widget<SkeletonReveal>(find.byType(SkeletonReveal)).loading,
      isFalse,
    );
    expect(
      tester
          .widget<Opacity>(find.byKey(const Key('skeleton-reveal-content')))
          .opacity,
      1,
    );
    expect(find.text('No conversations yet'), findsOneWidget);
  });

  testWidgets('announces neutral loading outside connection transitions', (
    tester,
  ) async {
    final relaySession = _ReconnectingRelaySession(
      initialStatus: SessionStatus.connected,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _LoadingNotifier()),
          relaySessionProvider.overrideWith(() => relaySession),
        ],
      ),
    );
    await tester.pump();

    expect(
      tester
          .widget<Semantics>(
            find.byKey(const Key('channels-connection-skeleton')),
          )
          .properties
          .label,
      'Loading',
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('community settings opens destinations in ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final community = Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      );
      await tester.pumpWidget(
        buildTestable(
          brightness: brightness,
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            communityListProvider.overrideWith(
              () => _FakeCommunityListNotifier([community]),
            ),
            activeCommunityProvider.overrideWith((ref) async => community),
            currentCommunityRoleProvider.overrideWithValue(
              const AsyncData(CommunityMemberRole.admin),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(
          find.bySemanticsLabel(RegExp('Community settings')),
          findsOneWidget,
        );
      } finally {
        semantics.dispose();
      }
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BuzzSheetHeader), findsNothing);
      expect(find.text('Community settings'), findsOneWidget);
      expect(find.text('Invite'), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Remove community'), findsNothing);

      expect(
        tester.getTopLeft(find.text('Appearance')).dy,
        lessThan(tester.getTopLeft(find.text('Switch Community')).dy),
      );
      if (Platform.environment['COMMUNITY_SCREENSHOTS'] case final directory?) {
        final boundary = tester
            .element(find.byKey(const Key('community-switcher-sheet')))
            .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(directory).create(recursive: true);
          await File(
            '$directory/community-${brightness.name}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.text('Appearance'));
      await tester.pumpAndSettle();
      expect(find.text('Appearance destination'), findsOneWidget);
      expect(find.text('Community settings'), findsNothing);
      Navigator.of(tester.element(find.text('Appearance destination'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(find.text('Invite destination'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final role in [CommunityMemberRole.admin, CommunityMemberRole.member]) {
    testWidgets('prefetches $role permissions and keeps an open menu stable', (
      tester,
    ) async {
      final ready = Completer<CommunityMemberRole?>();
      var lookups = 0;
      final permission = FutureProvider<CommunityMemberRole?>((ref) {
        lookups++;
        return ready.future;
      });
      final community = Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      );
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            communityListProvider.overrideWith(
              () => _FakeCommunityListNotifier([community]),
            ),
            activeCommunityProvider.overrideWith((ref) async => community),
            currentCommunityRoleProvider.overrideWith(
              (ref) => ref.watch(permission),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(lookups, 1);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      final appearanceBefore = tester.getRect(find.text('Appearance'));
      expect(find.text('Invite'), findsNothing);
      ready.complete(role);
      await tester.pumpAndSettle();
      expect(find.text('Invite'), findsNothing);
      expect(tester.getRect(find.text('Appearance')), appearanceBefore);
      Navigator.of(tester.element(find.text('Appearance'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Invite'),
        role == CommunityMemberRole.admin ? findsOneWidget : findsNothing,
      );
      expect(lookups, 1);
    });
  }

  for (final removingInactive in [false, true]) {
    for (final confirmed in [false, true]) {
      testWidgets(
        'iOS switcher removal uses native confirmation (inactive: $removingInactive, confirmed: $confirmed)',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          const channel = MethodChannel('buzz/confirmation_dialog');
          final answer = Completer<bool>();
          final calls = <MethodCall>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            (call) {
              calls.add(call);
              return answer.future;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(channel, null),
          );
          final communities = [
            for (final name in ['Alpha', 'Bravo'])
              Community(
                id: name.toLowerCase(),
                name: name,
                relayUrl: 'wss://${name.toLowerCase()}.example.com',
                addedAt: DateTime(2025),
              ),
          ];
          final notifier = _FakeCommunityListNotifier(communities);
          await tester.pumpWidget(
            buildTestable(
              overrides: [
                channelsProvider.overrideWith(
                  () => _FakeNotifier(testChannels),
                ),
                communityListProvider.overrideWith(() => notifier),
                activeCommunityProvider.overrideWith(
                  (ref) async => communities.first,
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          tester
              .widget<FrostedAppBar>(find.byType(FrostedAppBar))
              .nativeLeading!
              .onPressed!();
          await tester.pumpAndSettle();
          expect(find.text('Remove community'), findsNothing);
          await tester.tap(find.byKey(const Key('community-menu-switch')));
          await tester.pumpAndSettle();
          tester
              .widget<IosNavigationBar>(find.byType(IosNavigationBar).last)
              .actions
              .single
              .onPressed!();
          await tester.pumpAndSettle();
          await tester.tap(
            find.byTooltip(removingInactive ? 'Remove Bravo' : 'Remove Alpha'),
          );
          await tester.pumpAndSettle();
          expect(calls.single.method, 'present');
          expect(calls.single.arguments['title'], 'Remove community?');
          expect(calls.single.arguments['confirmLabel'], 'Remove');
          expect(calls.single.arguments['cancelLabel'], 'Cancel');
          expect(
            calls.single.arguments['message'],
            contains(removingInactive ? 'Bravo' : 'Alpha'),
          );
          expect(find.byType(AlertDialog), findsNothing);
          expect(notifier.removedIds, isEmpty);
          answer.complete(confirmed);
          await tester.pumpAndSettle();
          expect(
            notifier.removedIds,
            confirmed ? [removingInactive ? 'bravo' : 'alpha'] : isEmpty,
          );
          expect(
            find.byKey(const Key('community-switcher-page')),
            confirmed && !removingInactive ? findsNothing : findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  }

  testWidgets(
    'community menu is a bounded bottom sheet when open and full width when compact',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      tester.view.padding = const FakeViewPadding(right: 76, bottom: 21);
      tester.view.viewPadding = const FakeViewPadding(right: 76, bottom: 21);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final community = Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      );
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            communityListProvider.overrideWith(
              () => _FakeCommunityListNotifier([community]),
            ),
            activeCommunityProvider.overrideWith((ref) async => community),
          ],
        ),
      );
      for (final size in [
        const Size(951, 669),
        const Size(669, 951),
        const Size(466, 678),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        void openMenu() => tester
            .widget<FrostedAppBar>(find.byType(FrostedAppBar))
            .nativeLeading!
            .onPressed!();
        openMenu();
        await tester.pumpAndSettle();
        final dialog = find.byType(BottomSheet);
        if (size.shortestSide >= 600) {
          expect(dialog, findsOneWidget);
          final surface = find.descendant(
            of: dialog,
            matching: find.byType(ConcentricSheetSurface),
          );
          final rect = tester.getRect(surface);
          final menuContext = tester.element(
            find.byKey(const Key('community-switcher-sheet')),
          );
          expect(MediaQuery.paddingOf(menuContext).right, 0);
          final menu = tester.getRect(
            find.byKey(const Key('community-switcher-sheet')),
          );
          expect(menu.center.dx, closeTo(size.width / 2, 1));
          expect(rect.width, lessThanOrEqualTo(480));
          expect(rect.height, lessThan(size.height - 48));
          expect(rect.center.dx, closeTo(size.width / 2, 1));
          expect(rect.bottom, closeTo(size.height, 1));
        } else {
          expect(dialog, findsOneWidget);
          expect(
            find.byKey(const Key('community-switcher-sheet')),
            findsOneWidget,
          );
        }
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('community-switcher-sheet')), findsNothing);
        openMenu();
        await tester.pumpAndSettle();
        await tester.drag(find.byType(BottomSheet), const Offset(0, 500));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        openMenu();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Appearance'));
        await tester.pumpAndSettle();
        expect(find.text('Appearance destination'), findsOneWidget);
        expect(dialog, findsNothing);
        Navigator.of(tester.element(find.text('Appearance destination'))).pop();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('community settings hides invite for members', (tester) async {
    final community = Community(
      id: 'alpha',
      name: 'Alpha',
      relayUrl: 'wss://alpha.example.com',
      addedAt: DateTime(2025),
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(
            () => _FakeCommunityListNotifier([community]),
          ),
          activeCommunityProvider.overrideWith((ref) async => community),
          currentCommunityRoleProvider.overrideWithValue(
            const AsyncData(CommunityMemberRole.member),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Invite'), findsNothing);
    expect(find.text('Appearance'), findsOneWidget);
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('community-switcher-sheet')), findsNothing);
    expect(find.byKey(const Key('community-switcher-page')), findsOneWidget);
    await tester.tap(find.byTooltip('Close community switcher'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('community-switcher-page')), findsNothing);
    expect(find.byKey(const Key('community-switcher-sheet')), findsNothing);
    expect(find.text('Alpha'), findsNothing);
  });

  testWidgets('community switcher separates selection from edit removal', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final communities = [
      Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      ),
      Community(
        id: 'bravo',
        // Hosted communities without relay metadata store their host.
        name: 'bravo.communities.buzz.xyz',
        relayUrl: 'wss://bravo.communities.buzz.xyz',
        addedAt: DateTime(2025),
      ),
    ];
    final communityNotifier = _FakeCommunityListNotifier(communities);

    await tester.pumpWidget(
      buildTestable(
        communityIcons: const {
          'wss://alpha.example.com':
              'data:image/png;base64,'
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        },
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(() => communityNotifier),
          activeCommunityProvider.overrideWith(
            (ref) async => communities.first,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Community settings'), findsOneWidget);
    expect(find.text('Switch communities'), findsNothing);
    expect(find.text('Edit'), findsNothing);
    expect(find.byKey(const Key('community-switcher-options')), findsNothing);
    expect(find.byKey(const Key('community-menu-switch')), findsOneWidget);
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('community-switcher-sheet')), findsNothing);

    expect(find.text('Switch Community'), findsOneWidget);
    final options = find.byKey(const Key('community-switcher-options'));
    expect(options, findsOneWidget);

    expect(find.byTooltip('Close community switcher'), findsOneWidget);
    expect(find.text('alpha.example.com'), findsNothing);
    expect(find.text('bravo.communities.buzz.xyz'), findsNothing);
    expect(
      find.descendant(of: options, matching: find.text('bravo')),
      findsOneWidget,
    );

    expect(find.text('Rename'), findsNothing);
    expect(
      find.descendant(of: options, matching: find.byIcon(BuzzIcons.ellipsis)),
      findsNothing,
    );
    expect(find.text('Edit'), findsOneWidget);
    expect(find.byIcon(BuzzIcons.trash2), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('community-switcher-avatar-alpha'))),
      const Size.square(88),
    );
    final alphaAvatar = tester.widget<AvatarImageContent>(
      find.descendant(
        of: find.byKey(const Key('community-switcher-avatar-alpha')),
        matching: find.byType(AvatarImageContent),
      ),
    );
    expect(alphaAvatar.imageUrl, startsWith('data:image/png;base64,'));
    final activeSelection = find.byKey(
      const Key('community-switcher-selection-alpha'),
    );
    final inactiveSelection = find.byKey(
      const Key('community-switcher-selection-bravo'),
    );
    expect(
      tester
          .getTopLeft(find.byKey(const Key('community-switcher-row-alpha')))
          .dy,
      tester
          .getTopLeft(find.byKey(const Key('community-switcher-row-bravo')))
          .dy,
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('community-switcher-add'))).dy,
      greaterThan(
        tester
            .getBottomLeft(
              find.byKey(const Key('community-switcher-row-alpha')),
            )
            .dy,
      ),
    );
    expect(
      find.descendant(
        of: activeSelection,
        matching: find.byIcon(BuzzIcons.check),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: inactiveSelection,
        matching: find.byIcon(BuzzIcons.check),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: options, matching: find.byType(Divider)),
      findsNothing,
    );

    await tester.tap(find.text('Edit'));
    await tester.pump();

    await tester.pumpAndSettle();

    expect(find.text('Done'), findsOneWidget);
    expect(find.byIcon(BuzzIcons.trash2), findsNWidgets(2));
    expect(activeSelection, findsNothing);
    expect(inactiveSelection, findsNothing);

    await tester.tap(find.byTooltip('Remove bravo'));
    await tester.pumpAndSettle();

    expect(find.text('Remove community?'), findsOneWidget);
    expect(
      find.text(
        'Are you sure you want to remove “bravo”? '
        'You can pair with it again later.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();

    expect(communityNotifier.removedIds, ['bravo']);
    expect(find.text('Switch Community'), findsOneWidget);
    expect(find.text('bravo'), findsNothing);
    expect(find.text('Done'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('Edit'), findsOneWidget);
    expect(
      find.byKey(const Key('community-switcher-selection-alpha')),
      findsOneWidget,
    );
  });

  testWidgets('opening the community switcher refreshes visible icons', (
    tester,
  ) async {
    final community = Community(
      id: 'alpha',
      name: 'Alpha',
      relayUrl: 'wss://alpha.example.com',
      addedAt: DateTime(2025),
    );
    var iconLoads = 0;

    await tester.pumpWidget(
      buildTestable(
        onCommunityIconLoad: (_) => iconLoads++,
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(
            () => _FakeCommunityListNotifier([community]),
          ),
          activeCommunityProvider.overrideWith((ref) async => community),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final initialIconLoads = iconLoads;

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();

    expect(iconLoads, greaterThan(initialIconLoads));
  });

  testWidgets('community switcher header grows with accessible text', (
    tester,
  ) async {
    final community = Community(
      id: 'alpha',
      name: 'Alpha',
      relayUrl: 'wss://alpha.example.com',
      addedAt: DateTime(2025),
    );

    await tester.pumpWidget(
      buildTestable(
        textScaler: TextScaler.linear(2),
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(
            () => _FakeCommunityListNotifier([community]),
          ),
          activeCommunityProvider.overrideWith((ref) async => community),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(const Key('community-switcher-title'))).height,
      greaterThan(32),
    );
  });

  testWidgets(
    'Edit morphs the check in place and fades other actions reversibly',
    (tester) async {
      final communities = [
        for (final id in ['alpha', 'bravo'])
          Community(
            id: id,
            name: id,
            relayUrl: 'wss://$id.example.com',
            addedAt: DateTime(2025),
          ),
      ];
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            communityListProvider.overrideWith(
              () => _FakeCommunityListNotifier(communities),
            ),
            activeCommunityProvider.overrideWith(
              (ref) async => communities.first,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('community-menu-switch')));
      await tester.pumpAndSettle();
      final badge = find.byKey(const Key('community-switcher-badge-alpha'));
      final center = tester.getCenter(badge);
      final avatar = find.byKey(const Key('community-switcher-avatar-alpha'));
      final avatarBounds = tester.getRect(avatar);
      double opacity() => tester
          .widget<Opacity>(
            find.byKey(const Key('community-switcher-action-opacity-bravo')),
          )
          .opacity;
      double scale() => tester
          .widget<Transform>(
            find.byKey(const Key('community-switcher-action-scale-bravo')),
          )
          .transform
          .storage[0];
      expect(opacity(), 0);
      expect(find.byIcon(BuzzIcons.check), findsOneWidget);
      await tester.tap(find.text('Edit'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getCenter(badge), center);
      expect(tester.getRect(avatar), avatarBounds);
      expect(tester.getSize(badge).width, inExclusiveRange(24, 36));
      expect(opacity(), inExclusiveRange(0, 1));
      expect(scale(), inExclusiveRange(.9, 1));
      final midSize = tester.getSize(badge);
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(tester.getSize(badge), midSize);
      await tester.pumpAndSettle();
      expect(tester.getCenter(badge), center);
      expect(opacity(), 0);
      expect(find.byIcon(BuzzIcons.check), findsOneWidget);
      expect(find.byIcon(BuzzIcons.trash2), findsNothing);
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(tester.getCenter(badge), center);
      expect(opacity(), 1);
      expect(scale(), 1);
      expect(find.byIcon(BuzzIcons.trash2), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('community switcher disables icon motion when requested', (
    tester,
  ) async {
    final communities = [
      Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      ),
    ];

    await tester.pumpWidget(
      buildTestable(
        disableAnimations: true,
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(
            () => _FakeCommunityListNotifier(communities),
          ),
          activeCommunityProvider.overrideWith(
            (ref) async => communities.first,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pump();

    expect(find.byIcon(BuzzIcons.trash2), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('community-switcher-badge-alpha'))),
      const Size.square(36),
    );
    expect(
      find.byKey(const Key('community-switcher-selection-alpha')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('community-switcher-remove-alpha')),
      findsOneWidget,
    );
  });

  for (final reduceMotion in [false, true]) {
    testWidgets(
      'paired community waits then uses the community landing (reduced motion: $reduceMotion)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final community = Community(
          id: 'alpha',
          name: 'Alpha',
          relayUrl: 'wss://alpha.example.com',
          addedAt: DateTime(2025),
        );
        final notifier = _FakeCommunityListNotifier([community]);
        final loaded = Completer<List<Channel>>();
        await tester.pumpWidget(
          buildTestable(
            disableAnimations: reduceMotion,
            overrides: [
              pairingProvider.overrideWith(_CompletedPairingNotifier.new),
              channelsProvider.overrideWith(
                () => _FakeNotifier(testChannels, load: () => loaded.future),
              ),
              communityListProvider.overrideWith(() => notifier),
              activeCommunityProvider.overrideWith((ref) async => community),
            ],
          ),
        );
        await tester.pump();
        final context = tester.element(find.byType(ChannelsPage));
        final container = ProviderScope.containerOf(context);
        // A successful add-community pairing still has a route to dismiss.
        final navigator = Navigator.of(context);
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('Pairing complete')),
            ),
          ),
        );
        await tester.pump();
        container
            .read(pairedCommunityLandingProvider.notifier)
            .request(community);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const Key('community-flying-avatar')), findsNothing);
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        await tester.pump();
        final avatar = find.byKey(const Key('community-flying-avatar'));
        expect(avatar, findsOneWidget);
        expect(tester.getCenter(avatar), const Offset(195, 422));
        expect(
          find.byKey(const Key('community-switch-loading')),
          findsOneWidget,
        );
        expect(container.read(pairedCommunityLandingProvider), isNull);
        expect(notifier.switchedIds, isEmpty);
        loaded.complete(
          testChannels.where((channel) => channel.channelType != 'dm').toList(),
        );
        for (var i = 0; i < 12; i++) {
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 450));
        for (var i = 0; i < 6; i++) {
          await tester.pump();
        }
        if (!reduceMotion) {
          await tester.pump(const Duration(milliseconds: 260));
          expect(tester.getCenter(avatar).dy, lessThan(422));
        }
        await tester.pumpAndSettle();
        expect(avatar, findsNothing);
        expect(find.byKey(const Key('community-switch-loading')), findsNothing);
        expect(notifier.switchedIds, isEmpty);
        expect(container.read(pairingProvider).status, PairingStatus.idle);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final (nativeHeader, duo) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    for (final reduceMotion in [false, true]) {
      testWidgets(
        'community selection holds enlarged until content loads (native header: $nativeHeader, Duo: $duo, reduced motion: $reduceMotion)',
        (tester) async {
          debugDefaultTargetPlatformOverride = nativeHeader
              ? TargetPlatform.iOS
              : TargetPlatform.android;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.physicalSize = duo
              ? const Size(466, 678)
              : const Size(390, 844);
          if (duo) {
            tester.view.viewPadding = const FakeViewPadding(
              right: 76,
              bottom: 21,
            );
            tester.view.padding = const FakeViewPadding(right: 76, bottom: 21);
            addTearDown(tester.view.resetViewPadding);
            addTearDown(tester.view.resetPadding);
          }
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final communities = [
            Community(
              id: 'alpha',
              name: 'Alpha',
              relayUrl: 'wss://alpha.example.com',
              addedAt: DateTime(2025),
            ),
            Community(
              id: 'bravo',
              name: 'Bravo',
              relayUrl: 'wss://bravo.example.com',
              addedAt: DateTime(2025),
            ),
          ];
          final notifier = _FakeCommunityListNotifier(communities)
            ..switchCompleter = Completer<void>();
          final loadedChannels = Completer<List<Channel>>();
          final unreadCatchUp = Completer<void>();
          final profiles = _SwitchingUserCache();
          final progress = <double>[];
          await tester.pumpWidget(
            buildTestable(
              communityIcons: nativeHeader
                  ? {
                      'wss://bravo.example.com': emojiAvatarDataUrl(
                        '🥳',
                        0xFFFF8652,
                      ),
                    }
                  : const {},
              disableAnimations: reduceMotion,
              // An offline cosmetic refresh must not block ready content.
              loadCommunityIcon: nativeHeader
                  ? null
                  : (relayUrl) => relayUrl.contains('bravo')
                        ? Completer<String?>().future
                        : Future.value(null),
              onSettingsTransitionProgress: progress.add,
              overrides: [
                userCacheProvider.overrideWith(() => profiles),
                readStateProvider.overrideWith(
                  () => _FakeReadStateNotifier(
                    const ReadStateState(
                      isReady: true,
                      pubkey: 'aabb',
                      contexts: {'1': 100},
                      version: 0,
                    ),
                  ),
                ),
                channelsProvider.overrideWith(
                  () => _FakeNotifier(
                    testChannels,
                    load: () => notifier.activeId == 'bravo'
                        ? loadedChannels.future
                        : Future.value(testChannels),
                    unreadCatchUp: unreadCatchUp.future,
                  ),
                ),
                communityListProvider.overrideWith(() => notifier),
                activeCommunityProvider.overrideWith((ref) async {
                  await ref.watch(communityListProvider.future);
                  return communities.firstWhere(
                    (community) => community.id == notifier.activeId,
                  );
                }),
              ],
            ),
          );
          await tester.pumpAndSettle();
          final Rect destinationRect;
          if (nativeHeader) {
            destinationRect = const Rect.fromLTWH(16, 68, 36, 36);
            final bar = tester.widget<FrostedAppBar>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is FrostedAppBar &&
                    widget.onNativeReadyChanged != null,
              ),
            );
            bar.nativeLeading!.onAvatarBoundsChanged!(destinationRect);
            bar.nativeLeading!.onPressed!();
          } else {
            final headerAvatar = find.descendant(
              of: find.byType(FrostedAppBar).last,
              matching: find.byType(ClipRSuperellipse),
            );
            destinationRect = tester.getRect(headerAvatar);
            await tester.tap(
              find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics &&
                    widget.properties.label == 'Community settings',
              ),
            );
          }
          final destination = destinationRect.center;
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('community-menu-switch')));
          await tester.pumpAndSettle();
          expect(progress.last, 1);
          if (duo) {
            expect(
              tester
                  .getCenter(find.byKey(const Key('community-switcher-title')))
                  .dx,
              233,
            );
            IosNavigationAction railAction(String label) => tester
                .widget<IosNavigationBar>(
                  find.descendant(
                    of: find.byKey(ValueKey('duo-toolbar-$label')),
                    matching: find.byType(IosNavigationBar),
                  ),
                )
                .leading!;
            expect(railAction('Close community switcher').symbol, 'xmark');
            expect(railAction('Edit').symbol, 'pencil');
            railAction('Edit').onPressed!();
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('community-switcher-remove-bravo')),
              findsOneWidget,
            );
            expect(railAction('Done').symbol, 'checkmark');
            railAction('Done').onPressed!();
            await tester.pumpAndSettle();
          } else if (nativeHeader) {
            var navigation = tester.widget<IosNavigationBar>(
              find.byType(IosNavigationBar).last,
            );
            expect(navigation.leading!.symbol, 'xmark');
            expect(navigation.leading!.label, 'Close community switcher');
            expect(navigation.actions.single.label, 'Edit');
            navigation.actions.single.onPressed!();
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('community-switcher-remove-bravo')),
              findsOneWidget,
            );
            navigation = tester.widget<IosNavigationBar>(
              find.byType(IosNavigationBar).last,
            );
            expect(navigation.actions.single.label, 'Done');
            navigation.actions.single.onPressed!();
            await tester.pumpAndSettle();
          }
          await tester.tap(
            find.byKey(const Key('community-switcher-row-bravo')),
          );
          await tester.pump();
          final flyingAvatar = find.byKey(const Key('community-flying-avatar'));
          // The switch starts with the centering motion, not after it.
          expect(notifier.switchedIds, ['bravo']);
          if (nativeHeader) {
            expect(
              tester
                  .widget<FrostedAppBar>(
                    find.byWidgetPredicate(
                      (widget) =>
                          widget is FrostedAppBar &&
                          widget.onNativeReadyChanged != null,
                    ),
                  )
                  .nativeLeading!
                  .avatarHidden,
              isTrue,
            );
          }
          if (duo) {
            expect(
              find.byKey(const ValueKey('duo-toolbar-Edit')),
              findsNothing,
            );
            expect(
              find.byKey(
                const ValueKey('duo-toolbar-Close community switcher'),
              ),
              findsNothing,
            );
          }
          final origin = tester.getCenter(flyingAvatar);
          await tester.pump(const Duration(milliseconds: 105));
          if (!reduceMotion) {
            final inFlight = tester.getCenter(flyingAvatar);
            final center = tester.view.physicalSize.center(Offset.zero);
            expect(
              (inFlight - center).distance,
              lessThan((origin - center).distance),
            );
            expect((inFlight - center).distance, greaterThan(0));
            final delta = center - origin;
            final travel = inFlight - origin;
            // A curved approach differs from the old straight-line tween.
            expect(
              (delta.dx * travel.dy - delta.dy * travel.dx).abs(),
              greaterThan(1),
            );
          }
          await tester.pump(const Duration(milliseconds: 325));
          await tester.pump();
          expect(notifier.switchedIds, ['bravo']);
          final loader = find.byKey(const Key('community-switch-loading'));
          final loadingIndicator = tester.widget<BuzzLoadingIndicator>(loader);
          final loaderContext = tester.element(loader);
          expect(loadingIndicator.size, 18);
          expect(
            loadingIndicator.color,
            loaderContext.colors.onSecondaryContainer,
          );
          expect(tester.getSize(loader), const Size.square(18));
          final spinner = find.descendant(
            of: loader,
            matching: find.byType(RotationTransition),
          );
          final turns = tester.widget<RotationTransition>(spinner).turns;
          final before = turns.value;
          await tester.pump(const Duration(milliseconds: 125));
          expect(
            (turns.value - before + 1) % 1,
            closeTo(reduceMotion ? 0 : 0.25, 0.001),
          );
          final initial = tester.widget<RichText>(
            find.descendant(of: flyingAvatar, matching: find.byType(RichText)),
          );
          expect(
            initial.text.style?.decoration,
            anyOf(isNull, TextDecoration.none),
          );
          expect(
            tester.getCenter(flyingAvatar),
            tester.view.physicalSize.center(Offset.zero),
          );
          expect(
            tester.widget<Transform>(flyingAvatar).transform.storage[0],
            1.5,
          );
          expect(
            find.byKey(const Key('community-switch-loading')),
            findsOneWidget,
          );
          expect(
            tester
                .widget<Opacity>(
                  find.byKey(const Key('community-loading-backdrop')),
                )
                .opacity,
            1,
          );
          // Storage completing does not release the avatar: the new channel list
          // is still pending, and the old snapshot must not count as ready.
          notifier.switchCompleter!.complete();
          await tester.pump();
          await tester.pump(const Duration(seconds: 3));
          for (final id in ['alpha', 'bravo']) {
            expect(
              find.descendant(
                of: find.byKey(Key('community-switcher-selection-$id')),
                matching: find.byIcon(BuzzIcons.check),
              ),
              id == 'alpha' ? findsOneWidget : findsNothing,
            );
          }
          expect(
            tester.getCenter(flyingAvatar),
            tester.view.physicalSize.center(Offset.zero),
          );
          expect(
            tester.widget<Transform>(flyingAvatar).transform.storage[0],
            1.5,
          );
          expect(
            find.byKey(const Key('community-switch-loading')),
            findsOneWidget,
          );
          await tester.binding.handlePopRoute();
          await tester.tapAt(const Offset(280, 150));
          expect(notifier.switchedIds, ['bravo']);
          loadedChannels.complete(testChannels);
          // Data is ready, but the page is still revealing its content.
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          if (!reduceMotion || nativeHeader) {
            expect(
              tester.getCenter(flyingAvatar),
              tester.view.physicalSize.center(Offset.zero),
            );
            expect(
              find.byKey(const Key('community-switch-loading')),
              findsOneWidget,
            );
          }
          await tester.pump(const Duration(milliseconds: 220));
          if (nativeHeader) {
            // Native images/layout may finish after the Flutter body. Keep the
            // hold, and use fresh bounds rather than the old community's slot.
            expect(
              tester.getCenter(flyingAvatar),
              tester.view.physicalSize.center(Offset.zero),
            );
            final header = tester.widget<FrostedAppBar>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is FrostedAppBar &&
                    widget.onNativeReadyChanged != null,
              ),
            );
            header.nativeLeading!.onAvatarBoundsChanged!(
              const Rect.fromLTWH(24, 76, 36, 36),
            );
            header.onNativeReadyChanged!(true);
          }
          await tester.pump();
          await tester.pump();
          await tester.pump();
          await tester.pump();
          // The loaded list and header are ready, but unread history and DM
          // labels must also settle before the background can be revealed.
          expect(
            tester.getCenter(flyingAvatar),
            tester.view.physicalSize.center(Offset.zero),
          );
          final container = ProviderScope.containerOf(
            tester.element(find.byType(ChannelsPage)),
          );
          (container.read(channelsProvider.notifier) as _FakeNotifier)
              .addUnread('1', _observed(id: 'late-mention', createdAt: 200));
          unreadCatchUp.complete();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            tester.getCenter(flyingAvatar),
            tester.view.physicalSize.center(Offset.zero),
          );
          expect(
            tester
                .widget<Opacity>(
                  find.byKey(const Key('community-loading-backdrop')),
                )
                .opacity,
            1,
          );
          profiles.finish();
          await tester.pump();
          await tester.pump();
          await tester.pump();
          await tester.pump();
          expect(
            tester.widget<Text>(find.text('general')).style!.fontWeight,
            FontWeight.w600,
          );
          expect(find.text('Alice ready'), findsOneWidget);
          expect(progress.last, 0);
          if (!reduceMotion) {
            await tester.pump(const Duration(milliseconds: 65));
            expect(tester.getCenter(flyingAvatar).dx, lessThan(195));
            await tester.pump(const Duration(milliseconds: 195));
            expect(
              tester.getCenter(flyingAvatar).dy,
              lessThan(tester.view.physicalSize.height / 2),
            );
            expect(
              tester.getCenter(flyingAvatar).dy,
              greaterThan(destination.dy),
            );
            expect(
              tester.widget<Transform>(flyingAvatar).transform.storage[0],
              lessThan(1.5),
            );
            expect(
              find.byKey(const Key('community-switch-loading')),
              findsNothing,
            );
            final opacity = tester
                .widget<Opacity>(
                  find.byKey(const Key('community-loading-backdrop')),
                )
                .opacity;
            expect(opacity, 1);
            await tester.pump(const Duration(milliseconds: 259));
            expect(
              (tester.getCenter(flyingAvatar) -
                      (nativeHeader ? const Offset(42, 94) : destination))
                  .distance,
              lessThan(0.5),
            );
            await tester.pump(const Duration(milliseconds: 11));
            await tester.pump();
            final landed = tester.getCenter(flyingAvatar);
            await tester.pump(const Duration(milliseconds: 80));
            expect(tester.getCenter(flyingAvatar), landed);
            expect(
              tester
                  .widget<Opacity>(
                    find.byKey(const Key('community-loading-backdrop')),
                  )
                  .opacity,
              allOf(greaterThan(0), lessThan(1)),
            );
          }
          await tester.pumpAndSettle();
          expect(notifier.switchedIds, ['bravo']);
          expect(
            find.byKey(const Key('community-switcher-page')),
            findsNothing,
          );
          if (nativeHeader) {
            final bar = tester.widget<FrostedAppBar>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is FrostedAppBar &&
                    widget.onNativeReadyChanged != null,
              ),
            );
            expect(bar.nativeTitle, '');
            expect(bar.nativeLargeTitle, isFalse);
            expect(bar.nativeLeading!.avatarHidden, isFalse);
          } else {
            expect(find.text('Bravo'), findsNothing);
          }
          expect(progress.last, 0);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  }

  testWidgets('failed community switch restores the picker and allows retry', (
    tester,
  ) async {
    final communities = [
      Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      ),
      Community(
        id: 'bravo',
        name: 'Bravo',
        relayUrl: 'wss://bravo.example.com',
        addedAt: DateTime(2025),
      ),
    ];
    final notifier = _FakeCommunityListNotifier(communities)..failSwitch = true;
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(() => notifier),
          activeCommunityProvider.overrideWith(
            (ref) async => communities.first,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not switch communities. Please try again.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('community-flying-avatar')), findsNothing);
    expect(
      tester
          .widget<Opacity>(find.byKey(const Key('community-picker-opacity')))
          .opacity,
      1,
    );
    notifier.failSwitch = false;
    await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
    await tester.pumpAndSettle();
    expect(notifier.switchedIds, ['bravo', 'bravo']);
    expect(find.byKey(const Key('community-switcher-page')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('organization sign-in is reachable before content loads', (
    tester,
  ) async {
    final communities = [
      Community(
        id: 'alpha',
        name: 'Alpha',
        relayUrl: 'wss://alpha.example.com',
        addedAt: DateTime(2025),
      ),
      Community(
        id: 'bravo',
        name: 'Bravo',
        relayUrl: 'wss://bravo.example.com',
        addedAt: DateTime(2025),
      ),
    ];
    final notifier = _FakeCommunityListNotifier(communities);
    final pending = Completer<List<Channel>>();
    final account = BuilderlabAccountClient();
    final signIn = OrganizationSignIn(
      account: account,
      browser: BrowserAuth(),
      reconnect: () async {},
    )..status = OrganizationSessionStatus.signedOut;
    final auth = HostedRelayAuth(
      BuilderlabAccountClient(),
      organization: account,
      organizationRelay: (uri) => uri.host == 'bravo.example.com',
    );
    addTearDown(() {
      signIn.dispose();
      auth.dispose();
      account.dispose();
    });
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          organizationSignInProvider.overrideWithValue(signIn),
          hostedRelayAuthProvider.overrideWithValue(auth),
          channelsProvider.overrideWith(
            () => _FakeNotifier(
              testChannels,
              load: () => notifier.activeId == 'alpha'
                  ? Future.value(testChannels)
                  : pending.future,
            ),
          ),
          communityListProvider.overrideWith(() => notifier),
          activeCommunityProvider.overrideWith((ref) async {
            await ref.watch(communityListProvider.future);
            return communities.firstWhere(
              (community) => community.id == notifier.activeId,
            );
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
    await tester.pumpAndSettle();
    expect(notifier.switchedIds, ['bravo']);
    expect(find.byKey(const Key('community-switcher-page')), findsNothing);
    expect(find.textContaining('taking longer to load'), findsNothing);
    pending.complete(testChannels);
  });

  testWidgets(
    'a refused organization key closes the switcher before content loads',
    (tester) async {
      final communities = [
        Community(
          id: 'alpha',
          name: 'Alpha',
          relayUrl: 'wss://alpha.example.com',
          addedAt: DateTime(2025),
        ),
        Community(
          id: 'bravo',
          name: 'Bravo',
          relayUrl: 'wss://bravo.example.com',
          addedAt: DateTime(2025),
        ),
      ];
      final notifier = _FakeCommunityListNotifier(communities);
      final pending = Completer<List<Channel>>();
      final account = BuilderlabAccountClient();
      final signIn = OrganizationSignIn(
        account: account,
        browser: BrowserAuth(),
        reconnect: () async {},
      )..status = OrganizationSessionStatus.signedIn;
      final auth = HostedRelayAuth(
        BuilderlabAccountClient(),
        organization: account,
        organizationRelay: (uri) => uri.host == 'bravo.example.com',
      );
      addTearDown(() {
        signIn.dispose();
        auth.dispose();
        account.dispose();
      });
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            organizationSignInProvider.overrideWithValue(signIn),
            hostedRelayAuthProvider.overrideWithValue(auth),
            channelsProvider.overrideWith(
              () => _FakeNotifier(
                testChannels,
                load: () => notifier.activeId == 'alpha'
                    ? Future.value(testChannels)
                    : pending.future,
              ),
            ),
            communityListProvider.overrideWith(() => notifier),
            activeCommunityProvider.overrideWith((ref) async {
              await ref.watch(communityListProvider.future);
              return communities.firstWhere(
                (community) => community.id == notifier.activeId,
              );
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('community-menu-switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(notifier.switchedIds, ['bravo']);
      // Signed in with no refusal yet: keep waiting for content.
      expect(find.byKey(const Key('community-switcher-page')), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('community-switcher-page'))),
      );
      auth.rejected(
        container.read(relayConfigProvider),
        'Bearer refused',
        terminal: true,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('community-switcher-page')), findsNothing);
      expect(find.textContaining('taking longer to load'), findsNothing);
      pending.complete(testChannels);
    },
  );

  for (final timeout in [false, true]) {
    testWidgets(
      'community loading failure can retry the active selection (timeout: $timeout)',
      (tester) async {
        final communities = [
          Community(
            id: 'alpha',
            name: 'Alpha',
            relayUrl: 'wss://alpha.example.com',
            addedAt: DateTime(2025),
          ),
          Community(
            id: 'bravo',
            name: 'Bravo',
            relayUrl: 'wss://bravo.example.com',
            addedAt: DateTime(2025),
          ),
        ];
        final notifier = _FakeCommunityListNotifier(communities);
        final pending = Completer<List<Channel>>();
        var retry = false;
        await tester.pumpWidget(
          buildTestable(
            overrides: [
              channelsProvider.overrideWith(
                () => _FakeNotifier(
                  testChannels,
                  load: () {
                    if (notifier.activeId == 'alpha' || retry) {
                      return Future.value(testChannels);
                    }
                    return pending.future;
                  },
                ),
              ),
              communityListProvider.overrideWith(() => notifier),
              activeCommunityProvider.overrideWith((ref) async {
                await ref.watch(communityListProvider.future);
                return communities.firstWhere(
                  (community) => community.id == notifier.activeId,
                );
              }),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.label == 'Community settings',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('community-menu-switch')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 440));
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const Key('community-switch-loading')),
          findsOneWidget,
        );
        if (timeout) {
          await tester.pump(const Duration(seconds: 21));
        } else {
          pending.completeError(StateError('Relay unavailable'));
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('community-switcher-page')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('community-switch-loading')), findsNothing);
        expect(
          find.text(
            timeout
                ? 'This community is taking longer to load. Select it to try again, or choose another.'
                : 'Could not switch communities. Please try again.',
          ),
          findsOneWidget,
        );
        retry = true;
        await tester.tap(find.byKey(const Key('community-switcher-row-bravo')));
        await tester.pumpAndSettle();
        expect(notifier.switchedIds, ['bravo', 'bravo']);
        expect(find.byKey(const Key('community-switcher-page')), findsNothing);
        expect(find.text('Bravo'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final count in [0, 1, 3, 12]) {
    testWidgets('community grid fits $count communities with Add last', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final communities = [
        for (var i = 0; i < count; i++)
          Community(
            id: '$i',
            name: 'Community $i',
            relayUrl: 'wss://community-$i.example.com',
            addedAt: DateTime(2025),
          ),
      ];
      await tester.pumpWidget(
        buildTestable(
          textScaler: TextScaler.linear(2),
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier([])),
            communityListProvider.overrideWith(
              () => _FakeCommunityListNotifier(communities),
            ),
            activeCommunityProvider.overrideWith(
              (ref) async => communities.firstOrNull,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Community settings',
        ),
      );
      await tester.pumpAndSettle();
      final switchRow = find.byKey(const Key('community-menu-switch'));
      await tester.ensureVisible(switchRow);
      await tester.tap(switchRow);
      await tester.pumpAndSettle();
      final add = find.byKey(const Key('community-switcher-add'));
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      expect(tester.getRect(add).bottom, lessThanOrEqualTo(568));
      expect(tester.getRect(add).top, greaterThanOrEqualTo(0));
      if (count > 0) {
        final last = find.byKey(Key('community-switcher-row-${count - 1}'));
        final addPosition = tester.getTopLeft(add);
        final lastPosition = tester.getTopLeft(last);
        if (count.isOdd) {
          expect(addPosition.dy, lastPosition.dy);
          expect(addPosition.dx, greaterThan(lastPosition.dx));
        } else {
          expect(addPosition.dy, greaterThan(lastPosition.dy));
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Add Community opens the pairing page after the picker exits', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          communityListProvider.overrideWith(
            () => _FakeCommunityListNotifier([]),
          ),
          activeCommunityProvider.overrideWith((ref) async => null),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Community settings',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-menu-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('community-switcher-add')));
    // The pairing welcome bee repeats; advance finite frames instead of settling.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.byKey(const Key('community-switcher-page')), findsNothing);
    expect(find.byType(PairingPage), findsOneWidget);
    expect(find.byType(FallbackPairingQrScanner), findsNothing);
    expect(find.text('Scan a QR code'), findsOneWidget);
    expect(find.text('Use pairing code'), findsNothing);
    expect(find.text('Use a pairing code'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  registerNativeCreationTests(
    (overrides) => buildTestable(overrides: overrides),
  );

  testWidgets(
    'create channel sheet uses checked menus and a validated header action',
    (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final actions = _CreateSheetActions();
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            channelActionsProvider.overrideWith((ref) => actions),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New channel'));
      await tester.pumpAndSettle();
      final createSheetRect = tester.getRect(find.byType(BottomSheet).last);
      expect(createSheetRect.top, 0);
      expect(createSheetRect.height, 800);
      tester.testTextInput.hide();
      await tester.pumpAndSettle();

      if (Platform.environment['CREATE_SHEET_SCREENSHOTS']
          case final directory?) {
        final boundary = tester
            .element(find.byType(BottomSheet).last)
            .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(directory).create(recursive: true);
          await File(
            '$directory/new-channel.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      expect(find.text('New channel'), findsOneWidget);
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(find.text('Name'), findsOneWidget);
      expect(find.text('Description  Optional'), findsOneWidget);
      void expectSingleFieldLabels() {
        final nodes = <SemanticsNode>[];
        void collect(SemanticsNode node) {
          nodes.add(node);
          node.visitChildren((child) {
            collect(child);
            return true;
          });
        }

        collect(tester.getSemantics(find.byType(BottomSheet).last));
        for (final label in ['Name', 'Description']) {
          final matches = nodes.where((node) => node.label.contains(label));
          expect(matches, hasLength(1));
          expect(matches.single.flagsCollection.isTextField, isTrue);
        }
      }

      expectSingleFieldLabels();
      expect(find.text('Channel type'), findsOneWidget);
      expect(find.text('Ongoing'), findsOneWidget);
      expect(find.text('Temporary'), findsNothing);
      expect(find.text('Visibility'), findsOneWidget);
      expect(find.text('Public'), findsOneWidget);
      expect(find.text('Private'), findsNothing);
      final submit = find.byKey(const Key('create-channel-submit'));
      expect(tester.widget<TextButton>(submit).onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('create-channel-name')),
        'release-notes',
      );
      await tester.pump();
      expect(tester.widget<TextButton>(submit).onPressed, isNotNull);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(actions.creations.single, {
        'name': 'release-notes',
        'type': 'stream',
        'visibility': 'open',
        'description': '',
        'ttl': null,
      });
      // A StateError shows its message, not Dart's `Bad state: ` wrapper.
      expect(find.text('Try again'), findsOneWidget);
      expectSingleFieldLabels();

      final nameField = tester.widget<TextField>(
        find.byKey(const Key('create-channel-name')),
      );
      final descriptionField = tester.widget<TextField>(
        find.byKey(const Key('create-channel-description')),
      );
      expect(nameField.textInputAction, TextInputAction.done);
      expect(nameField.onSubmitted, isNotNull);
      expect(descriptionField.textInputAction, TextInputAction.done);
      expect(descriptionField.onSubmitted, isNotNull);
      expect(
        tester.getSize(find.byKey(const Key('create-channel-name'))).height,
        greaterThanOrEqualTo(52),
      );
      expect(
        tester.getSize(find.byKey(const Key('create-channel-type'))).height,
        greaterThanOrEqualTo(48),
      );

      await tester.tap(find.byKey(const Key('create-channel-type')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('create-channel-type-temporary')));
      await tester.pumpAndSettle();

      expect(find.text('Expires after'), findsOneWidget);
      expect(find.text('7 days'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('create-channel-ttl'))).height,
        greaterThanOrEqualTo(51),
      );

      await tester.tap(find.byKey(const Key('create-channel-visibility')));
      await tester.pumpAndSettle();
      final privateVisibility = find.byKey(
        const Key('create-channel-visibility-private'),
      );
      await tester.ensureVisible(privateVisibility);
      await tester.pumpAndSettle();
      await tester.tap(privateVisibility);
      await tester.pumpAndSettle();
      expect(find.text('Private'), findsOneWidget);
      expect(find.text('Public'), findsNothing);
      await tester.enterText(
        find.byKey(const Key('create-channel-description')),
        'Release updates',
      );
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(actions.creations.last, {
        'name': 'release-notes',
        'type': 'stream',
        'visibility': 'private',
        'description': 'Release updates',
        'ttl': 7 * 24 * 60 * 60,
      });
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('create-channel-name')), findsNothing);
      semantics.dispose();
    },
  );

  testWidgets(
    'create channel sheet shows refusals and lost connections as plain text',
    (tester) async {
      // Same shape relay_session completes a refused publish with.
      final actions = _RefusingCreateActions(
        Exception('invalid: an open channel named "Launch" already exists'),
      );
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            channelActionsProvider.overrideWith((ref) => actions),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New channel'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('create-channel-name')),
        'Launch',
      );
      await tester.pump();
      // The sheet submits from the keyboard's done action.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        find.text('An open channel named "Launch" already exists'),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('invalid:'), findsNothing);
      // The sheet stays open so the user can pick another name.
      expect(find.text('New channel'), findsOneWidget);

      // Retrying after the connection drops replaces the refusal.
      actions.error = RelayNotConnectedError();
      await tester.tap(find.byKey(const Key('create-channel-submit')));
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t create channel. No connection.'),
        findsOneWidget,
      );
      expect(find.textContaining('already exists'), findsNothing);
      expect(find.textContaining('Bad state'), findsNothing);
    },
  );

  dmRecipientLayoutTests(
    (overrides) => buildTestable(
      keyboardInset: 300,
      overrides: [
        channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
        ...overrides,
      ],
    ),
  );

  testWidgets(
    'new DM sheet finds and selects people like mention autocomplete',
    (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final waits = <bool>[];
      final alice = _dmKey(0);
      final bob = _dmKey(1);
      final charlie = _dmKey(2);
      final danielle = _dmKey(3);
      final session = RecipientDirectorySession({
        alice: 'Alice',
        bob: 'Bob',
        charlie: 'Charlie',
        danielle: 'Danielle',
      });
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
            relaySessionProvider.overrideWith(() => session),
            channelActionsProvider.overrideWith(
              (ref) => _PendingDmActions(waits),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New DM'));
      await tester.pumpAndSettle();

      final dmSheetRect = tester.getRect(find.byType(BottomSheet).last);
      expect(dmSheetRect.top, 0);
      expect(dmSheetRect.height, 800);
      expect(
        find.descendant(
          of: find.byType(BottomSheet).last,
          matching: find.text('New DM'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('new-dm-submit')))
            .onPressed,
        isNull,
      );
      expect(find.text('To:'), findsOneWidget);
      expect(find.text('Search for people or agents'), findsOneWidget);
      final recipientField = find.byKey(const Key('new-dm-recipient-field'));
      final initialRecipientWidth = tester.getSize(recipientField).width;
      expect(tester.getSize(recipientField).height, greaterThanOrEqualTo(48));
      // No directory dump: people are found by name, as with `@`.
      expect(
        find.text('Type a name to find people or agents.'),
        findsOneWidget,
      );
      expect(find.byKey(Key('new-dm-person-$alice')), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('new-dm-search')))
            .autofocus,
        isTrue,
      );

      await _searchDm(tester, 'b');
      expect(find.byKey(Key('new-dm-person-$alice')), findsNothing);
      expect(find.byKey(Key('new-dm-person-$bob')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(Key('new-dm-person-$bob')),
          matching: find.byType(AvatarImage),
        ),
        findsOneWidget,
      );
      // A longer query keeps the shown rows while its own search runs.
      await tester.enterText(find.byKey(const Key('new-dm-search')), 'bo');
      await tester.pump();
      expect(find.byKey(Key('new-dm-person-$bob')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      // A query searched before shows its people at once.
      await tester.enterText(find.byKey(const Key('new-dm-search')), 'b');
      await tester.pump();
      expect(find.byKey(Key('new-dm-person-$bob')), findsOneWidget);
      expect(session.searches, ['b', 'bo']);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      await _searchDm(tester, 'al');
      await tester.tap(find.byKey(Key('new-dm-person-$alice')));
      await tester.pump();

      final aliceChip = find.byKey(Key('new-dm-selected-$alice'));
      final inlineSearch = find.byKey(const Key('new-dm-search'));
      final aliceRect = tester.getRect(aliceChip);
      final inlineSearchRect = tester.getRect(inlineSearch);
      expect(inlineSearchRect.left, greaterThan(aliceRect.right));
      expect(
        (inlineSearchRect.center.dy - aliceRect.center.dy).abs(),
        lessThan(1),
      );
      expect(find.text('Search for people or agents'), findsNothing);
      expect(
        tester.widget<TextField>(inlineSearch).focusNode?.hasFocus,
        isTrue,
      );
      expect(tester.getSize(recipientField).width, initialRecipientWidth);
      expect(tester.getSize(aliceChip).height, 40);
      expect(tester.getSize(aliceChip).width, lessThanOrEqualTo(224));
      final aliceChipMaterial = tester.widget<Material>(
        find.descendant(of: aliceChip, matching: find.byType(Material)).first,
      );
      expect(aliceChipMaterial.shape, isA<StadiumBorder>());
      expect(
        aliceChipMaterial.color,
        Theme.of(tester.element(aliceChip)).colorScheme.surfaceContainerHighest,
      );
      expect(
        tester
            .widget<AvatarImage>(
              find.descendant(
                of: aliceChip,
                matching: find.byType(AvatarImage),
              ),
            )
            .radius,
        16,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(of: aliceChip, matching: find.text('Alice')),
            )
            .style
            ?.fontSize,
        16,
      );
      expect(
        find.descendant(of: aliceChip, matching: find.byIcon(BuzzIcons.x)),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Remove Alice'), findsOneWidget);

      for (final (query, key) in [
        ('bob', bob),
        ('ch', charlie),
        ('da', danielle),
      ]) {
        await _searchDm(tester, query);
        await tester.tap(find.byKey(Key('new-dm-person-$key')));
        await tester.pump();
      }

      expect(aliceChip, findsOneWidget);
      expect(find.byKey(Key('new-dm-selected-$bob')), findsOneWidget);
      expect(find.byKey(Key('new-dm-selected-$charlie')), findsOneWidget);
      final danielleChip = find.byKey(Key('new-dm-selected-$danielle'));
      expect(danielleChip, findsOneWidget);
      expect(tester.getSize(recipientField).width, initialRecipientWidth);
      expect(
        tester.getRect(danielleChip).top,
        greaterThan(tester.getRect(aliceChip).top),
      );
      final recipientScrollViews = tester.widgetList<SingleChildScrollView>(
        find.ancestor(
          of: aliceChip,
          matching: find.byType(SingleChildScrollView),
        ),
      );
      expect(
        recipientScrollViews.every(
          (scrollView) => scrollView.scrollDirection == Axis.vertical,
        ),
        isTrue,
      );
      expect(
        find.ancestor(
          of: aliceChip,
          matching: find.byKey(const Key('new-dm-recipient-wrap')),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(Key('new-dm-selected-$bob')));
      await tester.pump();
      expect(find.byKey(Key('new-dm-selected-$bob')), findsNothing);
      // A Space never picks here: a full name with edge spaces still finds.
      await _searchDm(tester, ' Bob ');
      expect(find.byKey(Key('new-dm-person-$bob')), findsOneWidget);
      expect(
        tester.widget<TextField>(inlineSearch).focusNode?.hasFocus,
        isTrue,
      );
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('Open DM'), findsNothing);
      final searchField = tester.widget<TextField>(
        find.byKey(const Key('new-dm-search')),
      );
      expect(searchField.textInputAction, TextInputAction.done);
      expect(searchField.onSubmitted, isNotNull);

      // The header action opens the DM without waiting on the full channel list.
      await tester.tap(find.byKey(const Key('new-dm-submit')));
      await tester.pump();
      expect(waits, [false]);
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('new-dm-submit')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == 'Close',
              ),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('wraps many recipients without overflowing above the keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final people = {
      for (var index = 0; index < 9; index++)
        _dmKey(index): 'Long recipient name number $index',
    };

    await tester.pumpWidget(
      buildTestable(
        keyboardInset: 300,
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(testChannels)),
          relaySessionProvider.overrideWith(
            () => RecipientDirectorySession(people),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Create'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New DM'));
    await tester.pumpAndSettle();

    for (var index = 0; index < 8; index++) {
      await _searchDm(tester, 'Long recipient name number $index');
      final result = find.byKey(Key('new-dm-person-${_dmKey(index)}'));
      await tester.ensureVisible(result);
      await tester.pumpAndSettle();
      await tester.tap(result);
      await tester.pumpAndSettle();
    }

    expect(find.byKey(const Key('new-dm-recipient-wrap')), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'^Remove Long recipient')),
      findsNWidgets(8),
    );
    expect(
      find.text('DMs support up to nine people, including you.'),
      findsOneWidget,
    );
    await _searchDm(tester, 'Long recipient name number 8');
    expect(find.byKey(Key('new-dm-person-${_dmKey(8)}')), findsNothing);
    final lastChip = find.byKey(Key('new-dm-selected-${_dmKey(7)}'));
    await tester.ensureVisible(lastChip);
    await tester.pumpAndSettle();
    await tester.tap(lastChip);
    await tester.pumpAndSettle();
    expect(find.byKey(Key('new-dm-selected-${_dmKey(7)}')), findsNothing);
    final ninthRecipient = find.byKey(Key('new-dm-person-${_dmKey(8)}'));
    final listScroll = find
        .descendant(
          of: find.byType(BottomSheet).last,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          ),
        )
        .last;
    await tester.scrollUntilVisible(
      ninthRecipient,
      100,
      scrollable: listScroll,
    );
    await tester.pumpAndSettle();
    expect(ninthRecipient.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides unjoined and archived channels from the main list', (
    tester,
  ) async {
    final channels = [
      ...testChannels,
      Channel(
        id: '4',
        name: 'open-stream',
        channelType: 'stream',
        visibility: 'open',
        description: 'Available to join',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 8,
        isMember: false,
      ),
      Channel(
        id: '5',
        name: 'archived-stream',
        channelType: 'stream',
        visibility: 'open',
        description: 'Archived channel',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 4,
        isMember: true,
        archivedAt: DateTime(2025, 1, 2),
      ),
    ];

    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // Unjoined and archived channels should not appear in the main list.
    expect(find.text('general'), findsOneWidget);
    expect(find.text('open-stream'), findsNothing);
    expect(find.text('archived-stream'), findsNothing);
  });

  testWidgets('empty state does not preview unjoined channels', (tester) async {
    final discoveredChannel = Channel(
      id: 'discovered-channel',
      name: 'community-help',
      channelType: 'stream',
      visibility: 'open',
      description: 'Get help from the community',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 7,
    );
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(
            () => _FakeNotifier([discoveredChannel]),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No conversations yet'), findsOneWidget);
    expect(
      find.text('Join an open channel to start a conversation.'),
      findsNothing,
    );
    expect(
      find.byKey(const Key('browse-channel-discovered-channel')),
      findsNothing,
    );
  });

  testWidgets('shows error view with retry button', (tester) async {
    await tester.pumpWidget(
      buildTestable(
        overrides: [channelsProvider.overrideWith(() => _ErrorNotifier())],
      ),
    );
    // The error view is gated on a grace timer in ChannelsPage to absorb
    // transient AsyncError frames during relay reconnect. Pump once to mount
    // and schedule the timer, advance the fake clock past the grace window,
    // then pump again to flush the setState the timer triggered.
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('Could not load channels'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('a refused sign-in names no API token and keeps retry', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _UnauthorizedNotifier()),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(
      find.text("This community couldn't authenticate the request. Try again."),
      findsOneWidget,
    );
    expect(find.textContaining('API token'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets(
    'an ended organization sign-in leaves the action to the banner, not Retry',
    (tester) async {
      final account = BuilderlabAccountClient();
      final signIn = OrganizationSignIn(
        account: account,
        browser: BrowserAuth(),
        reconnect: () async {},
      )..status = OrganizationSessionStatus.signedOut;
      final auth = HostedRelayAuth(
        BuilderlabAccountClient(),
        organization: account,
        organizationRelay: (_) => true,
      );
      addTearDown(() {
        signIn.dispose();
        auth.dispose();
        account.dispose();
      });
      Future<void> pumpError(ChannelsNotifier Function() notifier) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          buildTestable(
            overrides: [
              organizationSignInProvider.overrideWithValue(signIn),
              hostedRelayAuthProvider.overrideWithValue(auth),
              channelsProvider.overrideWith(notifier),
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
      }

      await pumpError(_UnauthorizedNotifier.new);
      expect(find.text('Could not load channels'), findsOneWidget);
      expect(find.text('Use the prompt above to reconnect.'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);

      // A relay that does not require the sign-in can still serve the read,
      // so an error other than the refusal keeps its message and Retry.
      await pumpError(_ErrorNotifier.new);
      expect(
        find.text('Something went wrong. Check your connection.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
    },
  );

  testWidgets('bolds and clears unread channel labels', (tester) async {
    final channels = [
      Channel(
        id: '1',
        name: 'general',
        channelType: 'stream',
        visibility: 'open',
        description: 'General discussion',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 10,
        lastMessageAt: DateTime.fromMillisecondsSinceEpoch(
          20 * 1000,
          isUtc: true,
        ),
        isMember: true,
      ),
    ];
    final readState = _FakeReadStateNotifier(
      const ReadStateState(
        isReady: true,
        pubkey: 'pk',
        contexts: {'1': 10},
        version: 0,
      ),
    );

    await tester.pumpWidget(
      buildTestable(
        brightness: Brightness.dark,
        overrides: [
          channelsProvider.overrideWith(
            () => _FakeNotifier(
              channels,
              observedEventsByChannel: {
                '1': [_observed(id: 'msg-1', createdAt: 20)],
              },
            ),
          ),
          readStateProvider.overrideWith(() => readState),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSemantics(find.byKey(const ValueKey('1'))).value,
      'Unread',
    );
    expect(
      tester.widget<Text>(find.text('general')).style?.fontWeight,
      FontWeight.w600,
    );
    expect(
      tester.widget<Text>(find.text('general')).style?.color,
      const Color(0xFFFFFFFF),
    );

    expect(
      tester.widget<Text>(find.text('Team')).style?.color,
      Theme.of(tester.element(find.text('Team'))).colorScheme.onSurface,
    );
    final options = find.descendant(
      of: find.byTooltip('Team options'),
      matching: find.byIcon(BuzzIcons.ellipsis),
    );
    expect(tester.widget<Icon>(options).color, const Color(0xFFC7C7C7));
    expect(
      tester.widget<Icon>(find.byKey(const ValueKey('channel-icon-1'))).color,
      navigationSecondaryForeground(tester.element(find.text('general'))),
    );
    readState.markContextRead('1', 20);
    await tester.pump();

    expect(
      tester.widget<Text>(find.text('general')).style?.fontWeight,
      FontWeight.w400,
    );
    expect(
      tester.widget<Text>(find.text('general')).style?.color,
      const Color(0xFFC7C7C7),
    );
  });

  for (final viaChannelRead in [false, true]) {
    testWidgets(
      'dots, not bolds, channels with only unread thread replies '
      '(cleared ${viaChannelRead ? 'by reading the channel' : 'by reading the thread'})',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final channels = [
          Channel(
            id: '1',
            name: 'general',
            channelType: 'stream',
            visibility: 'open',
            description: 'General discussion',
            createdBy: 'abc',
            createdAt: DateTime(2025),
            memberCount: 10,
            lastMessageAt: DateTime.fromMillisecondsSinceEpoch(
              30 * 1000,
              isUtc: true,
            ),
            isMember: true,
          ),
        ];
        final readState = _FakeReadStateNotifier(
          const ReadStateState(
            isReady: true,
            pubkey: 'pk',
            contexts: {'1': 10},
            version: 0,
          ),
        );

        final filters = _filterTestManager(
          cached: ChannelFilterStore.empty().edit(
            'channels',
            ChannelFilterMode.unreads,
          ),
        );
        addTearDown(filters.dispose);
        await tester.pumpWidget(
          buildTestable(
            disableAnimations: true,
            overrides: [
              channelsProvider.overrideWith(
                () => _FakeNotifier(
                  channels,
                  observedEventsByChannel: {
                    '1': [
                      _observed(
                        id: 'reply-1',
                        createdAt: 20,
                        rootId: threadIdRoot,
                        isThreadedReply: true,
                      ),
                      _observed(
                        id: 'reply-2',
                        createdAt: 30,
                        rootId: threadIdRoot,
                        isThreadedReply: true,
                      ),
                    ],
                  },
                ),
              ),
              readStateProvider.overrideWith(() => readState),
              channelFilterProvider.overrideWithValue(filters),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(find.text('general')).style?.fontWeight,
          FontWeight.w400,
        );
        expect(
          find.byKey(const ValueKey('channel-attention-dot-1')),
          findsOneWidget,
        );
        expect(
          tester.getSemantics(find.byKey(const ValueKey('1'))).value,
          'Needs your attention',
        );

        if (viaChannelRead) {
          await tester.longPress(find.text('general'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Mark read'));
          await tester.pumpAndSettle();
          await tester.pump();
        } else {
          readState.markContextRead('thread-activity:$threadIdRoot', 30);
          await tester.pump();
        }

        expect(find.text('general'), findsNothing);
        expect(find.text('See all'), findsOneWidget);
        semantics.dispose();
      },
    );
  }

  for (final (label, events, seenAt, bold, dot) in [
    (
      'catch-up marks read ordinary messages and thread replies',
      [
        _observed(id: 'msg-1', createdAt: 20),
        _observed(
          id: 'reply-1',
          createdAt: 30,
          rootId: threadIdRoot,
          isThreadedReply: true,
        ),
      ],
      null,
      false,
      false,
    ),
    (
      'channel catch-up leaves a mention as a dot',
      [_observed(id: 'mention-1', createdAt: 20, highPriority: true)],
      null,
      false,
      true,
    ),
    (
      'unread backlog bolds alongside a mention dot',
      [
        _observed(id: 'msg-1', createdAt: 28),
        _observed(id: 'mention-1', createdAt: 20, highPriority: true),
      ],
      null,
      true,
      true,
    ),
    (
      'desktop seen mark quiets ordinary backlog at the cut',
      [_observed(id: 'msg-1', createdAt: 30)],
      30,
      false,
      false,
    ),
    (
      'desktop seen mark leaves newer backlog bold',
      [
        _observed(id: 'msg-1', createdAt: 26),
        _observed(id: 'msg-2', createdAt: 30),
      ],
      29,
      true,
      false,
    ),
    for (final mentionAt in [26, 30])
      (
        'desktop seen mark leaves a dot for a mention at $mentionAt',
        [
          _observed(id: 'msg-1', createdAt: 27),
          _observed(id: 'mention-1', createdAt: mentionAt, highPriority: true),
        ],
        28,
        false,
        true,
      ),
  ]) {
    testWidgets(label, (tester) async {
      final channels = [
        Channel(
          id: '1',
          name: 'general',
          channelType: 'stream',
          visibility: 'open',
          description: 'General discussion',
          createdBy: 'abc',
          createdAt: DateTime(2025),
          memberCount: 10,
          lastMessageAt: DateTime.fromMillisecondsSinceEpoch(
            30 * 1000,
            isUtc: true,
          ),
          isMember: true,
        ),
      ];
      final readState = _FakeReadStateNotifier(
        ReadStateState(
          isReady: true,
          pubkey: 'pk',
          contexts: {
            '1': 10,
            'activity:1': 25,
            'thread-activity:$threadIdRoot': 30,
            'seen:1': ?seenAt,
          },
          version: 0,
        ),
      );
      final mutes = _FakeChannelMutesNotifier();
      final filters = _filterTestManager(
        cached: ChannelFilterStore.empty().edit(
          'channels',
          seenAt == null ? ChannelFilterMode.all : ChannelFilterMode.unreads,
        ),
      );
      addTearDown(filters.dispose);

      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(
              () => _FakeNotifier(
                channels,
                observedEventsByChannel: {'1': events},
              ),
            ),
            readStateProvider.overrideWith(() => readState),
            channelMutesProvider.overrideWith(() => mutes),
            channelFilterProvider.overrideWithValue(filters),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final hiddenByUnreads = seenAt != null && !bold && !dot;
      if (hiddenByUnreads) {
        expect(find.text('general'), findsNothing);
        expect(find.text('See all'), findsOneWidget);
      }

      if (!hiddenByUnreads) {
        expect(
          tester.widget<Text>(find.text('general')).style?.fontWeight,
          bold ? FontWeight.w600 : FontWeight.w400,
        );
      }
      final attentionDot = find.byKey(
        const ValueKey('channel-attention-dot-1'),
      );
      expect(attentionDot, dot ? findsOneWidget : findsNothing);

      if (dot) {
        await tester.longPress(find.text('general'));
        await tester.pumpAndSettle();
        expect(find.text('Mark read'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      if (dot) {
        mutes.setMute(muted: true, relayMuted: false);
        await tester.pump();
        expect(attentionDot, findsOneWidget);

        mutes.setMute(muted: true, relayMuted: true);
        await tester.pump();
        expect(attentionDot, findsNothing);
        // A screen reader hears what the quiet row shows, not its hidden dot.
        final shownBold =
            tester.widget<Text>(find.text('general')).style?.fontWeight ==
            FontWeight.w600;
        expect(
          tester.getSemantics(find.byKey(const ValueKey('1'))).value,
          shownBold ? 'Unread' : '',
        );

        mutes.setMute(muted: false, relayMuted: true);
        await tester.pump();
        expect(attentionDot, findsOneWidget);

        mutes.setMute(muted: false, relayMuted: false);
        await tester.pump();
        expect(attentionDot, findsOneWidget);
      }
    });
  }

  testWidgets('waits for read-state readiness before initial seeding', (
    tester,
  ) async {
    final channels = [
      Channel(
        id: '1',
        name: 'general',
        channelType: 'stream',
        visibility: 'open',
        description: 'General discussion',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 10,
        lastMessageAt: DateTime.fromMillisecondsSinceEpoch(
          20 * 1000,
          isUtc: true,
        ),
        isMember: true,
      ),
    ];
    final readState = _FakeReadStateNotifier(
      const ReadStateState(
        isReady: false,
        pubkey: 'pk',
        contexts: {},
        version: 0,
      ),
    );

    await tester.pumpWidget(
      buildTestable(
        overrides: [
          channelsProvider.overrideWith(() => _FakeNotifier(channels)),
          readStateProvider.overrideWith(() => readState),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(readState.seededContexts, isEmpty);
    expect(readState.markedContexts, isEmpty);

    readState.setReady();
    await tester.pumpAndSettle();

    expect(readState.seededContexts, {'1': 20});
    expect(readState.markedContexts, isEmpty);
  });

  group('read-state sync notice', () {
    const notice = Key('read-state-sync-notice');
    const retryText =
        'Unread status isn’t syncing with your other devices. Tap to retry.';
    const offlineText =
        'Unread status isn’t syncing with your other devices. It will retry when you’re back online.';
    const unsupportedText =
        'Unread status can’t sync with your other devices right now. Sign in again or restart Buzz to try again.';

    Future<(_FakeReadStateNotifier, _ReconnectingRelaySession)> pumpNotice(
      WidgetTester tester, {
      SessionStatus status = SessionStatus.connected,
    }) async {
      final readState = _FakeReadStateNotifier(
        const ReadStateState(
          isReady: true,
          pubkey: 'pk',
          contexts: {},
          version: 0,
        ),
      );
      final relay = _ReconnectingRelaySession(initialStatus: status);
      await tester.pumpWidget(
        buildTestable(
          overrides: [
            channelsProvider.overrideWith(() => _FakeNotifier(const [])),
            readStateProvider.overrideWith(() => readState),
            relaySessionProvider.overrideWith(() => relay),
          ],
        ),
      );
      await tester.pumpAndSettle();
      return (readState, relay);
    }

    testWidgets('shows on a sync failure, retries on tap, and clears', (
      tester,
    ) async {
      final (readState, _) = await pumpNotice(tester);
      expect(find.byKey(notice), findsNothing);

      readState.setSync(failed: true);
      await tester.pumpAndSettle();
      expect(find.text(retryText), findsOneWidget);
      await tester.tap(find.byKey(notice));
      expect(readState.retries, 1);

      readState.setSync(failed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(notice), findsNothing);
    });

    testWidgets('the unsupported notice stays after an unrelated success', (
      tester,
    ) async {
      final (readState, _) = await pumpNotice(tester);
      readState.setSync(failed: true, unsupported: true);
      await tester.pumpAndSettle();
      expect(find.text(unsupportedText), findsOneWidget);

      readState.setSync(failed: false, unsupported: true);
      await tester.pumpAndSettle();
      expect(find.text(unsupportedText), findsOneWidget);
      await tester.tap(find.byKey(notice));
      expect(readState.retries, 0);
    });

    testWidgets('offline it offers no retry and says it resumes on reconnect', (
      tester,
    ) async {
      final (readState, relay) = await pumpNotice(
        tester,
        status: SessionStatus.reconnecting,
      );
      readState.setSync(failed: true);
      await tester.pumpAndSettle();
      expect(find.text(offlineText), findsOneWidget);
      await tester.tap(find.byKey(notice));
      expect(readState.retries, 0);

      relay.connect();
      await tester.pumpAndSettle();
      expect(find.text(retryText), findsOneWidget);
    });
  });
}

Widget _buildSettingsPage(BuildContext context) =>
    const Scaffold(body: Text('Injected settings'));

class _FakeNotifier extends ChannelsNotifier {
  final List<Channel> _channels;
  final Future<List<Channel>> Function()? load;
  final Future<void>? unreadCatchUp;
  final Map<String, Map<String, ObservedUnreadEvent>> _observedEventsByChannel;

  _FakeNotifier(
    this._channels, {
    this.load,
    this.unreadCatchUp,
    Map<String, List<ObservedUnreadEvent>> observedEventsByChannel = const {},
  }) : _observedEventsByChannel = {
         for (final entry in observedEventsByChannel.entries)
           entry.key: {for (final event in entry.value) event.id: event},
       };

  @override
  Future<List<Channel>> build() async =>
      load == null ? _channels : await load!();

  @override
  Future<void> waitForUnreadCatchUp() async => await unreadCatchUp;

  void replaceChannels(List<Channel> channels) => state = AsyncData(channels);

  void addUnread(String channelId, ObservedUnreadEvent event) {
    (_observedEventsByChannel[channelId] ??= {})[event.id] = event;
    state = AsyncData([...state.requireValue]);
  }

  @override
  Future<void> ensureDirectoryLoaded() async {
    ref
        .read(channelDirectoryLoadStatusProvider.notifier)
        .markLoaded(_activeDirectoryScope(ref));
  }

  @override
  Map<String, int> get latestObservedByChannel => {
    for (final entry in _observedEventsByChannel.entries)
      if (entry.value.isNotEmpty)
        entry.key: entry.value.values
            .map((event) => event.createdAt)
            .reduce((left, right) => left > right ? left : right),
  };

  @override
  Map<String, Map<String, ObservedUnreadEvent>>
  get observedUnreadEventsByChannel => _observedEventsByChannel;
}

String _activeDirectoryScope(Ref ref) => channelDirectoryScope(
  ref.read(relayConfigProvider).baseUrl,
  ref.read(myPubkeyProvider),
);

class _FakeChannelSectionsNotifier extends ChannelSectionsNotifier {
  _FakeChannelSectionsNotifier(this._store);

  final ChannelSectionStore _store;

  ({String? name, String? icon})? lastRename;

  @override
  void renameSection(String sectionId, String? newName, {String? icon}) {
    lastRename = (name: newName, icon: icon);
  }

  @override
  ChannelSectionsState build() =>
      ChannelSectionsState(isReady: true, store: _store, version: 1);
}

class _FakeCommunityListNotifier extends CommunityListNotifier {
  _FakeCommunityListNotifier(this._communities);

  List<Community> _communities;
  final List<String> removedIds = [];
  final List<String> switchedIds = [];
  bool failSwitch = false;
  String activeId = 'alpha';
  Completer<void>? switchCompleter;

  @override
  Future<void> switchCommunity(String id) async {
    switchedIds.add(id);
    if (failSwitch) throw StateError('Storage unavailable');
    await switchCompleter?.future;
    activeId = id;
    state = AsyncData([..._communities]);
  }

  @override
  Future<List<Community>> build() async => _communities;

  @override
  Future<void> removeCommunity(
    String id, {
    String? confirmedSubject,
    bool accountConfirmed = false,
  }) async {
    removedIds.add(id);
    _communities = _communities
        .where((community) => community.id != id)
        .toList();
    state = AsyncData(_communities);
  }
}

class _ErrorNotifier extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() => Future.error('Connection refused');
}

class _UnauthorizedNotifier extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() =>
      Future.error(RelayException(401, 'authentication required\n'));
}

class _LoadingNotifier extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() => Completer<List<Channel>>().future;
}

class _ReconnectingRelaySession extends RelaySessionNotifier {
  final SessionStatus initialStatus;

  _ReconnectingRelaySession({this.initialStatus = SessionStatus.reconnecting});

  @override
  SessionState build() => SessionState(status: initialStatus);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [];

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus) onStatusChanged,
    bool resumeSince = true,
  }) => subscribe(filter, onEvent, onClosed: onClosed);

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => () {};

  void connect() {
    state = const SessionState(status: SessionStatus.connected);
  }

  void setReconnecting() {
    state = const SessionState(status: SessionStatus.reconnecting);
  }
}

class _FakeProfileNotifier extends ProfileNotifier {
  _FakeProfileNotifier({this.pubkey = 'aabb'});

  /// Current-user pubkey; the default keeps the historical 'aabb' fake used
  /// by the other tile tests. The display name stays 'Test'.
  final String pubkey;

  @override
  Future<UserProfile?> build() async =>
      UserProfile(pubkey: pubkey, displayName: 'Test');
}

/// The viewer before any profile loads, as on a fresh invite join.
class _NoProfileNotifier extends _FakeProfileNotifier {
  @override
  Future<UserProfile?> build() async => null;
}

class _FakePresenceNotifier extends PresenceNotifier {
  @override
  Future<String> build() async => 'online';
}

class _FakeChannelMutesNotifier extends ChannelMutesNotifier {
  @override
  ChannelMutesState build() => const ChannelMutesState(isReady: true);

  void setMute({required bool muted, required bool relayMuted}) {
    state = ChannelMutesState(
      isReady: true,
      store: ChannelMuteStore(
        channels: {'1': ChannelMuteEntry(muted: muted, updatedAt: 40)},
      ),
      confirmedMutedChannelIds: relayMuted ? {'1'} : {},
    );
  }
}

class _FakeReadStateNotifier extends ReadStateNotifier {
  final ReadStateState _initialState;
  final Map<String, int> seededContexts = {};
  final Map<String, int> markedContexts = {};

  int retries = 0;

  _FakeReadStateNotifier(this._initialState);

  void setSync({required bool failed, bool unsupported = false}) {
    state = ReadStateState(
      isReady: state.isReady,
      pubkey: state.pubkey,
      contexts: state.contexts,
      version: state.version + 1,
      syncFailed: failed,
      syncUnsupported: unsupported,
    );
  }

  @override
  Future<void> retrySync() async => retries++;

  @override
  ReadStateState build() => _initialState;

  void setReady() {
    state = ReadStateState(
      isReady: true,
      pubkey: state.pubkey,
      contexts: state.contexts,
      version: state.version + 1,
      forcedUnreadContexts: state.forcedUnreadContexts,
    );
  }

  @override
  void seedContextsRead(Map<String, int> contexts) {
    for (final entry in contexts.entries) {
      seedContextRead(entry.key, entry.value);
    }
  }

  @override
  void seedContextRead(String contextId, int unixTimestamp) {
    seededContexts[contextId] = unixTimestamp;
    state = state.copyWithContext(contextId, unixTimestamp);
  }

  @override
  void markContextRead(
    String contextId,
    int unixTimestamp, {
    bool clearForcedMessages = false,
    bool explicit = false,
    bool fromReadingDwell = false,
  }) {
    markedContexts[contextId] = unixTimestamp;
    state = state.copyWithContext(contextId, unixTimestamp);
  }

  final List<String> markedUnread = [];

  @override
  bool markContextUnread(
    String contextId, {
    required String channelId,
    String? threadRootId,
    bool channelCatchUp = false,
  }) {
    markedUnread.add(contextId);
    state = ReadStateState(
      isReady: state.isReady,
      pubkey: state.pubkey,
      contexts: state.contexts,
      version: state.version + 1,
      forcedUnreadContexts: {
        ...state.forcedUnreadContexts,
        contextId: channelId,
      },
    );
    return true;
  }
}

ObservedUnreadEvent _observed({
  required String id,
  required int createdAt,
  String? rootId,
  bool highPriority = false,
  bool isThreadedReply = false,
}) => makeObservedUnreadEvent(
  id: id,
  createdAt: createdAt,
  rootId: rootId,
  highPriority: highPriority,
  channelType: 'stream',
  isThreadedReply: isThreadedReply,
);

/// The channel tile (its `InkWell`) that renders [labelText] as its row
/// label.
Finder _dmTileFor(String labelText) => find
    .ancestor(of: find.text(labelText), matching: find.byType(InkWell))
    .first;

/// Avatar fallback initial for the DM tile rendering [labelText] — asserts at
/// the production seam (the tile's `_DmAvatar`), not the label helper.
String _dmTileAvatarInitial(WidgetTester tester, String labelText) {
  final tile = _dmTileFor(labelText);
  final avatar = find.descendant(of: tile, matching: find.byType(AvatarImage));
  final initial = tester.widget<Text>(
    find.descendant(of: avatar, matching: find.byType(Text)),
  );
  return initial.data!;
}

class _CommunitySettingsLifecycle extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}

class _SwitchingUserCache extends UserCacheNotifier {
  final loaded = Completer<bool>();

  @override
  Map<String, UserProfile> build() => {};

  @override
  UserProfile? get(String pubkey) => state[pubkey];

  @override
  Future<bool> preload(List<String> pubkeys) => loaded.future;

  void finish() {
    state = {
      'alice': const UserProfile(pubkey: 'alice', displayName: 'Alice ready'),
    };
    loaded.complete(true);
  }
}

class _CompletedPairingNotifier extends PairingNotifier {
  @override
  PairingState build() => const PairingState(status: PairingStatus.success);
}

ChannelFilterManager _filterTestManager({
  Future<List<NostrEvent>> Function()? fetch,
  nostr.Keys? testKeys,
  ChannelFilterStore? cached,
  bool failPublish = false,
  VoidCallback? onPublish,
}) {
  final keys = testKeys ?? nostr.Keys.generate();
  final crypto = ChannelSortCrypto(keys.nsec, keys.public);
  var history = <NostrEvent>[];
  return ChannelFilterManager(
    pubkey: keys.public,
    crypto: crypto,
    cached: cached,
    cache: (_) {},
    fetch: () async =>
        history.isEmpty && fetch != null ? await fetch() : history,
    publish: (content, at) async {
      onPublish?.call();
      if (failPublish) throw StateError('rejected');
      history = [
        NostrEvent.fromJson(
          nostr.Event.from(
            kind: EventKind.readState,
            tags: [
              ['d', 'channel-filter'],
            ],
            content: content,
            secretKey: nostr.Nip19.decode(payload: keys.nsec).data,
            createdAt: at,
            verify: false,
          ).toMap(),
        ),
      ];
    },
  );
}

class _PendingDmActions implements ChannelActions {
  _PendingDmActions(this.waits);

  final List<bool> waits;

  @override
  Future<Channel> openDm({
    required List<String> pubkeys,
    bool waitForChannelList = true,
    bool includeHistory = false,
  }) {
    waits.add(waitForChannelList);
    return Completer<Channel>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CreateSheetActions implements ChannelActions {
  final creations = <Map<String, Object?>>[];

  @override
  Future<Channel> createChannel({
    String? channelId,
    required String name,
    required String channelType,
    required String visibility,
    List<String> labels = const [],
    String? description,
    int? ttlSeconds,
    bool waitForChannelList = true,
  }) async {
    creations.add({
      'name': name,
      'type': channelType,
      'visibility': visibility,
      'description': description,
      'ttl': ttlSeconds,
    });
    throw StateError('Try again');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RefusingCreateActions implements ChannelActions {
  _RefusingCreateActions(this.error);

  Object error;

  @override
  Future<Channel> createChannel({
    String? channelId,
    required String name,
    required String channelType,
    required String visibility,
    List<String> labels = const [],
    String? description,
    int? ttlSeconds,
    bool waitForChannelList = true,
  }) async => throw error;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Counts kind-0 history queries that name [peer].
class _PeerProfileQueryRelay extends PresenceTestRelay {
  _PeerProfileQueryRelay(this.peer);

  final String peer;
  int peerProfileQueries = 0;

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.kinds.contains(EventKind.profile) &&
        filter.authors?.contains(peer) == true) {
      peerProfileQueries++;
    }
    return [];
  }
}

final _testLayoutProvider = NotifierProvider<_TestLayout, WorkspaceLayout>(
  _TestLayout.new,
);

class _TestLayout extends Notifier<WorkspaceLayout> {
  @override
  WorkspaceLayout build() => const WorkspaceLayout();

  @override
  set state(WorkspaceLayout value) => super.state = value;
}

/// Records each section sort saved and the sections it counted as live.
class _LiveIdSort extends ChannelSortNotifier {
  final saved = <(String, ChannelSortMode)>[];
  final liveIds = <List<String>>[];

  @override
  ChannelSortState build() => const ChannelSortState(isReady: true);

  @override
  void setSortModeFor(
    String groupKey,
    ChannelSortMode mode, {
    Iterable<String>? liveSectionIds,
  }) {
    saved.add((groupKey, mode));
    liveIds.add([...?liveSectionIds]);
  }
}

/// Keeps section sorts in memory, as a saved preference would.
class _SavedSort extends ChannelSortNotifier {
  @override
  ChannelSortState build() => const ChannelSortState(isReady: true);

  @override
  void setSortModeFor(
    String groupKey,
    ChannelSortMode mode, {
    Iterable<String>? liveSectionIds,
  }) {
    if (state.store.groups[groupKey] == mode) return;
    state = ChannelSortState(
      isReady: true,
      store: ChannelSortStore(groups: {...state.store.groups, groupKey: mode}),
      version: state.version + 1,
    );
  }
}
