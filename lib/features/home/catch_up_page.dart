import '../../shared/widgets/use_scroll_to_top_on.dart';

import 'dart:async';

import 'package:duo_kit/duo_kit.dart';

import '../../shared/widgets/duo_toolbar.dart';
import '../../shared/widgets/buzz_navigation_metrics.dart';
import '../../shared/widgets/pause_when_hidden.dart';
import '../../shared/widgets/skeleton.dart';

import 'dart:ui' as ui;

import '../channels/message_content.dart';
import '../channels/message_actions.dart';
import '../channels/edit_authority.dart';
import '../channels/channels_provider.dart';
import '../channels/channel_messages_provider.dart';
import '../../shared/channels/cached_thread_summary.dart';
import '../../shared/relay/thread_reference.dart';
import '../channels/message_mention_pill.dart';
import '../channels/channel_identity_names_provider.dart';
import '../channels/dm_channel_labels.dart';
import '../../shared/identity_names/identity_names_provider.dart';
import '../../shared/mentions/mention_tags.dart';
import '../../shared/mentions/agent_identity_provider.dart';
import '../profile/user_profile_sheet.dart';
import '../channels/reaction_row.dart';
import '../channels/message_footer_layout.dart';
import '../channels/timeline_message.dart';
import '../../shared/channels/thread_events.dart';

import 'dart:math' as math;

import '../../shared/widgets/inbox_read_swipe.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import '../../shared/widgets/ios_message_create_button.dart';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../../shared/widgets/android_expanding_menu_button.dart';
import '../../shared/community/community_avatar.dart';
import '../../shared/widgets/frosted_app_bar.dart';
import '../../shared/widgets/frosted_scaffold.dart';
import '../../shared/widgets/pinned_activity_controls.dart';
import '../../shared/widgets/top_level_page_header.dart';
import '../../shared/animated_avatar.dart';
import '../../shared/widgets/avatar_image.dart';
import '../../shared/widgets/preset_agent_avatar.dart';
import '../../shared/widgets/progressive_animated_avatar.dart';

import '../../shared/theme/theme.dart';
import '../../shared/theme/buzz_icons.dart';

import '../channels/open_conversation.dart';
import '../channels/typing_avatar_cluster.dart';
import '../../shared/widgets/adaptive_conversation_pane.dart';
import 'catch_up_feed.dart';
import 'rolling_count.dart';
import '../channels/date_formatters.dart';
import '../../shared/widgets/message_author_meta.dart';
import '../../shared/profile/user_profile.dart';
import '../../shared/relay/relay.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/read_state/read_state_format.dart';
import '../../shared/read_state/read_state_provider.dart';
import '../activity/inbox_local_state_provider.dart';

part 'catch_up_page/held_position.dart';
part 'catch_up_page/cards.dart';
part 'catch_up_page/feed_card.dart';
part 'catch_up_page/channel_unreads.dart';
part 'catch_up_page/unread_thread_exchange.dart';
part 'catch_up_page/motion.dart';

final _recapSpacing = TextStyle(
  letterSpacing: messageBodyTextStyle.letterSpacing,
);

({Color background, Color card}) _catchUpColors(ThemeData theme) {
  if (theme.brightness == Brightness.dark) {
    return (
      background: theme.colorScheme.surface,
      card: utilitySheetThemeData(theme).scaffoldBackgroundColor,
    );
  }
  final surfaces = utilitySurfaceThemeData(theme);
  return (
    background: surfaces.scaffoldBackgroundColor,
    card: surfaces.colorScheme.surfaceContainerHighest,
  );
}

// Dark neutral 4 sits one palette step above the neutral 3 Home card.
Color _homeMessageSurface(BuildContext context) =>
    context.theme.brightness == Brightness.dark
    ? const Color(0xFF232323)
    : context.colors.surface;

const _caughtUpHeadline = 'You’re all caught up.';
TextStyle _catchUpHeading(BuildContext context) =>
    messageBodyTextStyle.copyWith(
      fontSize: 40,
      height: 1,
      fontWeight: FontWeight.w500,
      color: context.colors.onSurface,
    );

TextStyle? _catchUpEmptyBody(BuildContext context) => Theme.of(
  context,
).textTheme.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant);

class CatchUpPage extends HookConsumerWidget {
  const CatchUpPage({
    super.key,
    this.visible = true,
    this.fullWidth = false,
    this.tabBarTopInset,
    this.communityName = '',
    this.communityIcon,
    this.communityRelay,
    this.communityAvatarKey,
    this.communityActions = const [],
    this.creationActions = const [],
    this.headerActions = const [],
    this.segmentControl,
    this.showAllActivity,
    this.mayOpenMenu,
    this.tabReselection,
  });

  /// Fires when the tab already showing this page is tapped again.
  final ValueListenable<int>? tabReselection;
  final bool visible;
  final bool fullWidth;
  final double? tabBarTopInset;
  final String communityName;
  final String? communityIcon;
  final String? communityRelay;
  final GlobalKey? communityAvatarKey;
  final List<({String label, String symbol, VoidCallback onPressed})>
  communityActions;
  final List<({String label, String symbol, VoidCallback? onPressed})>
  creationActions;

  /// Global header controls drawn before New, such as Search.
  final Widget? segmentControl;
  final VoidCallback? showAllActivity;
  final List<Widget> headerActions;

  /// Asked before an Android header menu opens over the page.
  final bool Function()? mayOpenMenu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    useHomeFeedSnapshotWriter(
      ref,
      visible: visible && TickerMode.valuesOf(context).enabled,
    );
    final viewer = ref.watch(myPubkeyProvider);
    // While hidden, hold what Home last showed instead of rebuilding for
    // each post that arrives, and catch up when it shows again.
    final (digest, total, ready, incomplete, cached) = _useWhileVisible(
      ref,
      visible,
      (get) {
        final ready = get(catchUpCountReadyProvider);
        final cached = get(
          homeCachedFeedProvider.select((entries) => entries != null),
        );
        return (
          get(_feedLayoutProvider).rows,
          get(catchUpCountProvider),
          ready,
          !ready && !cached && get(catchUpIncompleteProvider),
          cached,
        );
      },
    );
    // Hold the feed for the first load only. After that, a reconnect or
    // refresh keeps showing what Home already has.
    final scope = (viewer, ref.watch(relayConfigProvider).baseUrl);
    final settledScope = useRef<(String?, String)?>(null);
    if (ready || incomplete) settledScope.value = scope;
    final feedPending =
        viewer != null &&
        !ready &&
        !incomplete &&
        !cached &&
        (settledScope.value != scope || digest.isEmpty);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final reveal = useAnimationController(
      duration: _feedRevealDuration,
      initialValue: feedPending ? 0 : 1,
    );
    final showLoadingHeader = useState(feedPending);
    useEffect(() {
      if (feedPending || reducedMotion || cached) {
        showLoadingHeader.value = feedPending;
        reveal.value = feedPending ? 0 : 1;
        return null;
      }
      // Lay out the incoming cards under the loader before starting its exit.
      var active = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!active || reveal.isCompleted) return;
        showLoadingHeader.value = false;
        reveal.forward();
      });
      return () => active = false;
    }, [feedPending, reducedMotion, cached]);
    final cardsInteractive = useListenableSelector(
      reveal,
      () => reveal.value == 1,
    );
    final phraseIndex = useState(0);
    final hasShownLoader = useRef(false);
    if (feedPending && visible) hasShownLoader.value = true;
    final (sessionStatus, retrying) = ref.watch(
      relaySessionProvider.select((s) => (s.status, s.reconnectAttempt > 0)),
    );
    final offline =
        sessionStatus == SessionStatus.disconnected ||
        sessionStatus == SessionStatus.reconnecting;
    final waiting = cached ? sessionStatus != SessionStatus.connected : offline;
    final waitingForConnection = useState(false);
    useEffect(() {
      waitingForConnection.value = false;
      if (!waiting || !visible) return null;
      final timer = Timer(
        const Duration(seconds: 3),
        () => waitingForConnection.value = true,
      );
      return timer.cancel;
    }, [waiting, visible]);
    // A retry may transition through connecting again before it succeeds.
    final showStaleNotice =
        cached && waiting && (retrying || waitingForConnection.value);
    useEffect(() {
      if (!feedPending || !visible || waitingForConnection.value) return null;
      final timer = Timer.periodic(const Duration(seconds: 3), (_) {
        phraseIndex.value =
            (phraseIndex.value + 1) % _LoadingGreeting.phrases.length;
      });
      return timer.cancel;
    }, [feedPending, visible, waitingForConnection.value]);
    final caughtUp = ready && total == 0 && digest.isEmpty;
    final hasShownCards = useRef(false);
    final displayed = feedPending ? const <_FeedRow>[] : digest;
    if (displayed.isNotEmpty) hasShownCards.value = true;
    final headline = caughtUp
        ? _caughtUpHeadline
        : '$total ${total == 1 ? 'update' : 'updates'}.';
    final sections = <String, List<_FeedRow>>{};
    for (final item in displayed) {
      (sections[item.section] ??= []).add(item);
    }
    final ordered = sections.values.expand((rows) => rows).toList();
    final ids = digest.map((item) => item.id).toSet();
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = _catchUpColors(theme);
    final controller = useScrollController(keepScrollOffset: false);
    useScrollToTopOn(tabReselection, controller);
    final feedKey = useMemoized(GlobalKey.new);
    final fold = FoldGeometry.of(context);
    final strip = DuoToolbarScope.maybeStripOf(context) ?? fold.strip;
    final window =
        View.of(context).physicalSize / View.of(context).devicePixelRatio;
    final cover =
        defaultTargetPlatform == TargetPlatform.iOS &&
        strip != null &&
        isCompactDuoWindow(context) &&
        window.height > window.width;
    final camera = cover
        ? fold.occlusions
              .where(
                (rect) =>
                    strip.rect.overlaps(rect) &&
                    rect.width > 0 &&
                    (rect.width - rect.height).abs() < 1 &&
                    rect.center.dy < 100,
              )
              .firstOrNull
        : null;
    final navHeight = cover
        ? (camera?.top ?? 29.3)
        : frostedAppBarHeight(context);
    final heading = _catchUpHeading(context);
    final updateStyle = heading.copyWith(fontSize: 32);
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(40),
    );
    final cards = useMemoized(() => <String, Widget>{}, [
      viewer,
      theme,
      ref.watch(relayConfigProvider).baseUrl,
    ]);
    cards.removeWhere((id, _) => !ids.contains(id));
    Widget buildCard(_FeedRow row) => cards.putIfAbsent(row.id, () {
      return _VisibleHomeValue<CatchUpEntry?>(
        key: ValueKey(('card', row.id)),
        initial: null,
        read: (ref) => ref
            .watch(
              _feedIndexProvider.select(
                (index) => _SelectedEntry(index[row.id]),
              ),
            )
            .entry,
        equals: (a, b) => _SelectedEntry(a) == _SelectedEntry(b),
        builder: (item) => _FeedCard(
          key: ValueKey(('card-body', row.id)),
          item: item,
          strokeColor: theme.brightness == Brightness.dark
              ? colors.card
              : context.colors.surface,
          cardColor: colors.card,
        ),
      );
    });
    // Each card already contributes Grid.half below its painted edge.
    final feedBottomPadding = tabBarTopInset == null
        ? 190.0
        : tabBarTopInset! + Grid.xs - Grid.half;
    final content = Padding(
      padding: EdgeInsets.fromLTRB(Grid.half, 0, Grid.half, feedBottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final height in [312.0, 344.0])
            Padding(
              padding: const EdgeInsets.only(bottom: Grid.half),
              child: Card(
                margin: EdgeInsets.zero,
                color: colors.card,
                shape: cardShape,
                child: SizedBox(
                  height: height,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: TickerMode(
                      enabled: visible && !waitingForConnection.value,
                      child: SkeletonShimmer(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SkeletonBar(width: 110, height: 14),
                            const SizedBox(height: 24),
                            SkeletonBar(
                              width: 60,
                              height: 60,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            const SizedBox(height: 12),
                            const SkeletonBar(width: 164, height: 24),
                            const SizedBox(height: 16),
                            const Expanded(
                              child: SkeletonBar(
                                width: double.infinity,
                                height: double.infinity,
                                borderRadius: _messageBubbleCorners,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    IosNavigationAction menuItem(
      ({String label, String symbol, VoidCallback? onPressed}) item,
    ) => IosNavigationAction(
      label: item.label,
      symbol: item.symbol,
      onPressed: item.onPressed,
    );
    final route = ModalRoute.of(context);
    final pushed = route?.isFirst == false;
    final messageMenuOpen = isMessageActionsSheetOpen(route);
    final sharedHeader = defaultTargetPlatform == TargetPlatform.iOS && !pushed;
    final Widget communityMenu = sharedHeader
        ? IosMessageCreateButton(
            key: communityAvatarKey,
            keepVisibleBehindSheet: messageMenuOpen,
            actions: communityActions,
            avatarUrl: communityIcon,
            avatarInitial: communityName.isEmpty
                ? '?'
                : communityName.characters.first.toUpperCase(),
            accessibilityLabel: 'Community menu',
            width: 44,
            height: 44,
            plain: false,
          )
        : AndroidExpandingMenuButton(
            key: communityAvatarKey,
            label: 'Community menu',
            width: androidNavigationActionSize,
            height: androidNavigationActionSize,
            actions: communityActions,
            mayOpen: mayOpenMenu,
            trigger: CommunityAvatar(
              name: communityName,
              relayUrl: communityRelay,
              size: buzzNavigationAvatarSize,
            ),
          );
    final railOwnsHeader =
        (defaultTargetPlatform == TargetPlatform.iOS && strip != null) ||
        fullWidth;
    final scrollHeader = segmentControl != null && !railOwnsHeader;
    final pinnedInbox = scrollHeader && usesPinnedInboxToolbar(context);
    final toolbar = FrostedAppBar(
      useNativeNavigation: !pinnedInbox,
      prefersSoftTopEdge: pinnedInbox,
      seeThrough: pinnedInbox,
      nativeTitle: '',
      automaticallyImplyLeading: pushed,
      alignWithStatusRegion: sharedHeader,
      nativeLargeTitleWithActions: sharedHeader,
      horizontalInset: Grid.gutter,
      nativeActions: sharedHeader
          ? const []
          : [
              if (communityActions.isNotEmpty)
                IosNavigationAction(
                  label: 'Community menu',
                  imageUrl: communityIcon,
                  avatarInitial: communityName.isEmpty
                      ? '?'
                      : communityName.characters.first.toUpperCase(),
                  children: communityActions.map(menuItem).toList(),
                ),
              if (creationActions.isNotEmpty)
                IosNavigationAction(
                  label: 'New',
                  symbol: 'plus',
                  children: creationActions.map(menuItem).toList(),
                ),
            ],
      leading: pushed || communityActions.isEmpty ? null : communityMenu,
      actions: [
        if (pushed && communityActions.isNotEmpty) communityMenu,
        ...headerActions,
        if (creationActions.isNotEmpty) ...[
          if (pushed && communityActions.isNotEmpty)
            const SizedBox(width: Grid.xs),
          if (sharedHeader)
            IosMessageCreateButton(
              keepVisibleBehindSheet: messageMenuOpen,
              actions: creationActions,
              dividerBefore: const {3},
              accessibilityLabel: 'New',
              width: 44,
              height: 44,
              plain: false,
            )
          else
            AndroidExpandingMenuButton(
              label: 'New',
              actions: creationActions,
              mayOpen: mayOpenMenu,
              dividerBefore: const {3},
              width: androidNavigationActionSize,
              height: androidNavigationActionSize,
              trigger: const Icon(BuzzIcons.plus),
            ),
        ],
      ],
    );
    Widget summaryScaffold(Widget body) {
      if (scrollHeader) {
        final page = ActivityScrollScaffold(
          toolbar: toolbar,
          backgroundColor: colors.background,
          body: body,
        );
        return dark
            ? page
            : Theme(data: utilitySurfaceThemeData(theme), child: page);
      }
      return FrostedScaffold(
        useUtilitySurfaceTheme: !dark,
        backgroundColor: colors.background,
        appBar: toolbar,
        body: body,
      );
    }

    final countInTabs =
        segmentControl != null &&
        (total ?? 0) > 0 &&
        !incomplete &&
        !showLoadingHeader.value;
    final intro = SliverLayoutBuilder(
      builder: (context, constraints) => SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.only(top: segmentControl == null ? navHeight : 0),
          child: ClipRect(
            child: _ScrollingIntro(
              scrollOffset: sections.isEmpty ? 0 : constraints.scrollOffset,
              availableHeight: constraints.viewportMainAxisExtent - navHeight,
              child: _IntroSize(
                animate: !reducedMotion,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    Grid.sm,
                    cover || segmentControl != null ? 0 : Grid.sm,
                    Grid.sm,
                    caughtUp ? (fullWidth ? Grid.xxs : 0) : Grid.sm,
                  ),
                  child: _ScrollFade(
                    offset: sections.isEmpty ? 0 : constraints.scrollOffset,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          header: true,
                          child: _LoadingTransition(
                            child: showLoadingHeader.value
                                ? _LoadingGreeting(
                                    style: heading.copyWith(
                                      color: context.colors.primary,
                                    ),
                                    waitingForConnection:
                                        waitingForConnection.value,
                                    index: phraseIndex.value,
                                  )
                                : incomplete
                                ? Text(
                                    'Some updates couldn’t be loaded.',
                                    style: heading,
                                  )
                                : caughtUp
                                ? Text(
                                    headline,
                                    style: heading,
                                    // The intro is clipped with no bottom
                                    // padding here, and `height: 1` would
                                    // cut the last line's descenders.
                                    textHeightBehavior:
                                        const TextHeightBehavior(
                                          applyHeightToLastDescent: false,
                                        ),
                                  )
                                : countInTabs || feedPending || total == null
                                ? const SizedBox.shrink()
                                : Wrap(
                                    spacing: Grid.xxs,
                                    children: [
                                      _UpdateHeadline(
                                        text: 'You have',
                                        hasUpdates: visible,
                                        wipe: hasShownLoader.value,
                                        count: 0,
                                        style: updateStyle.copyWith(
                                          color:
                                              context.colors.onSurfaceVariant,
                                        ),
                                      ),
                                      _UpdateHeadline(
                                        text: headline,
                                        style: updateStyle,
                                        hasUpdates: visible,
                                        wipe: hasShownLoader.value,
                                        count: total,
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                        if (showStaleNotice) ...[
                          const SizedBox(height: Grid.xs),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              'Showing saved updates. They may be out of date.',
                              style: _catchUpEmptyBody(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final cardSlivers = <Widget>[
      SliverLayoutBuilder(
        builder: (context, constraints) {
          Widget firstCard;
          if (caughtUp) {
            const imageSize = 144.0;
            final gap = math.max(
              0.0,
              (constraints.viewportMainAxisExtent - imageSize) / 2 -
                  constraints.precedingScrollExtent,
            );
            firstCard = Padding(
              padding: const EdgeInsets.symmetric(horizontal: Grid.sm),
              child: Column(
                children: [
                  SizedBox(height: gap),
                  TweenAnimationBuilder<double>(
                    tween: Tween(
                      begin:
                          hasShownCards.value &&
                              !MediaQuery.disableAnimationsOf(context)
                          ? 0.0
                          : 1.0,
                      end: 1,
                    ),
                    duration: _feedRevealDuration,
                    curve: Curves.easeInOutCubic,
                    builder: (context, value, child) => Opacity(
                      opacity: value,
                      child: Transform.scale(
                        scale: .9 + .1 * value,
                        child: child,
                      ),
                    ),
                    child: Column(
                      children: [
                        PauseWhenHidden(
                          child: Image.asset(
                            MediaQuery.disableAnimationsOf(context)
                                ? 'assets/images/inbox-meditation-still.webp'
                                : 'assets/images/inbox-meditation.webp',
                            width: imageSize,
                            height: imageSize,
                            excludeFromSemantics: true,
                          ),
                        ),
                        const SizedBox(height: Grid.xs),
                        Text(
                          'If anything needs you, it’ll show up here.',
                          style: _catchUpEmptyBody(context),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: navHeight),
                ],
              ),
            );
          } else if (ordered.isNotEmpty) {
            firstCard = Padding(
              padding: const EdgeInsets.symmetric(horizontal: Grid.half),
              child: buildCard(ordered.first),
            );
          } else {
            firstCard = const SizedBox.shrink();
          }
          return SliverToBoxAdapter(
            child: Stack(
              alignment: Alignment.topCenter,
              clipBehavior: Clip.none,
              children: [
                FadeTransition(opacity: reveal, child: firstCard),
                AnimatedBuilder(
                  animation: reveal,
                  child: content,
                  builder: (context, loader) {
                    if (reveal.isCompleted) return const SizedBox.shrink();
                    // Once cards take over the layout, keep painting the live
                    // shimmer at the same origin while the intro expands.
                    return ExcludeSemantics(
                      child: IgnorePointer(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: showLoadingHeader.value ? 1 : 0,
                          child: Opacity(
                            opacity: 1 - reveal.value,
                            child: loader,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
      if (ordered.length > 1)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: Grid.half),
          sliver: _HeldFeedPosition(
            rowAt: (index) => ordered.elementAtOrNull(index + 1),
            sliver: SliverList.builder(
              itemCount: ordered.length - 1,
              findChildIndexCallback: (key) {
                final index = ordered.indexWhere(
                  (entry) => ValueKey(('card', entry.id)) == key,
                );
                return index < 1 ? null : index - 1;
              },
              itemBuilder: (_, index) => buildCard(ordered[index + 1]),
            ),
          ),
        ),
      if (ready &&
          total != null &&
          total > ordered.length &&
          showAllActivity != null)
        SliverToBoxAdapter(
          child: TextButton(
            onPressed: showAllActivity,
            child: Text('View ${total - ordered.length} more in All Activity'),
          ),
        ),
      if (!feedPending && !caughtUp)
        SliverToBoxAdapter(child: SizedBox(height: feedBottomPadding)),
    ];
    final feed = CustomScrollView(
      // Rotation swaps the wrapper; the key moves the feed with its scroll.
      key: feedKey,
      controller: controller,
      slivers: [
        if (segmentControl case final control?)
          ...activityHeaderSlivers(
            context,
            top: scrollHeader ? MediaQuery.paddingOf(context).top : navHeight,
            toolbarHeight: pinnedInbox
                ? phoneFilterToolbarHeight(context)
                : navHeight,
            scrollingToolbar: scrollHeader ? toolbar : null,
            segments: control,
          ),
        // The title gap travels with the tabs and feed.
        if (segmentControl != null)
          SliverToBoxAdapter(
            child: SizedBox(
              key: const ValueKey('summary-title-gap'),
              height: countInTabs
                  ? Grid.twelve
                  : pinnedInbox
                  ? inboxHeadingGap
                  : Grid.sm,
            ),
          ),
        if (!countInTabs || showStaleNotice) intro,
        for (final (i, sliver) in cardSlivers.indexed)
          SliverIgnorePointer(
            ignoring: !cardsInteractive,
            sliver: i == 0
                ? sliver
                : SliverFadeTransition(opacity: reveal, sliver: sliver),
          ),
      ],
    );
    // The Duo rail carries the header's controls in every pose. One wrapper
    // for all of them keeps the feed and its scroll across folds.
    if (railOwnsHeader) {
      final themedFeed = dark
          ? feed
          : Theme(data: utilitySurfaceThemeData(theme), child: feed);
      return _HomeVisibility(
        visible: visible,
        cached: cached,
        child: ColoredBox(
          color: colors.background,
          child: CenteredConversationColumn(
            child: Builder(
              builder: (context) => Padding(
                padding: duoContentInsetsOf(context),
                child: themedFeed,
              ),
            ),
          ),
        ),
      );
    }
    return _HomeVisibility(
      visible: visible,
      cached: cached,
      child: summaryScaffold(feed),
    );
  }
}

/// Watches through [read] while [visible]. Hidden, it returns the last value
/// it read, or a one-time snapshot on a hidden first mount, without watching
/// anything, so hidden Home does no work.
T _useWhileVisible<T>(
  WidgetRef ref,
  bool visible,
  T Function(R Function<R>(ProviderListenable<R> provider) get) read,
) {
  final held = useRef<(T,)?>(null);
  if (visible) {
    held.value = (read(ref.watch),);
  } else {
    held.value ??= (read(ref.read),);
  }
  return held.value!.$1;
}

enum _HomeAspect { visibility, cache }

class _HomeVisibility extends InheritedModel<_HomeAspect> {
  const _HomeVisibility({
    required this.visible,
    this.cached = false,
    required super.child,
  });
  final bool visible;
  final bool cached;
  static bool of(BuildContext context) =>
      InheritedModel.inheritFrom<_HomeVisibility>(
        context,
        aspect: _HomeAspect.visibility,
      )!.visible;
  static bool cachedOf(BuildContext context) =>
      InheritedModel.inheritFrom<_HomeVisibility>(
        context,
        aspect: _HomeAspect.cache,
      )!.cached;
  @override
  bool updateShouldNotify(_HomeVisibility oldWidget) =>
      oldWidget.visible != visible || oldWidget.cached != cached;

  @override
  bool updateShouldNotifyDependent(
    _HomeVisibility oldWidget,
    Set<_HomeAspect> aspects,
  ) =>
      (aspects.contains(_HomeAspect.visibility) &&
          oldWidget.visible != visible) ||
      (aspects.contains(_HomeAspect.cache) && oldWidget.cached != cached);
}

/// Only this leaf watches visibility. Preserve the rendered child when
/// resubscribing delivers the same value as before the tab switch.
class _VisibleHomeValue<T> extends HookConsumerWidget {
  const _VisibleHomeValue({
    super.key,
    required this.read,
    required this.initial,
    required this.builder,
    this.equals,
    this.requireCurrentRoute = false,
  });
  final T Function(WidgetRef) read;
  final T initial;
  final Widget Function(T) builder;
  final bool Function(T, T)? equals;
  final bool requireCurrentRoute;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final latest = useRef<T>(initial);
    if (_HomeVisibility.of(context) &&
        (!requireCurrentRoute || ModalRoute.isCurrentOf(context) != false)) {
      final next = read(ref);
      if (!(equals?.call(latest.value, next) ?? (latest.value == next))) {
        latest.value = next;
      }
    }
    return useMemoized(() => builder(latest.value), [builder, latest.value]);
  }
}
