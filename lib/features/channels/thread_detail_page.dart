import 'text_outbox_provider.dart';
import 'text_outbox_rows.dart';
import 'message_author_visibility.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'message_swipe_reply.dart';
import '../../shared/widgets/ios_scroll_to_top.dart';
import 'message_footer_layout.dart';
import 'reply_summary_link.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart'
    show Drag, GestureBinding, PointerScrollEvent;
import 'package:flutter/rendering.dart' show RenderViewport;
import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../shared/identity_names/identity_names_provider.dart';
import '../../shared/mentions/agent_identity_provider.dart';
import '../../shared/relay/relay.dart';
import 'edit_authority.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/avatar_image.dart';
import '../../shared/widgets/covered_route_keyboard_insets.dart';
import '../../shared/widgets/frosted_app_bar.dart';
import '../../shared/widgets/frosted_scaffold.dart';
import '../../shared/widgets/ios_glass_navigation_button.dart';
import '../../shared/widgets/keyboard_dismiss_on_drag.dart';
import '../../shared/widgets/message_author_meta.dart';
import '../../shared/widgets/use_clock.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/profile/user_profile.dart';
import 'channel.dart';
import 'channel_management_provider.dart' show currentPubkeyProvider;
import 'channel_identity_names_provider.dart';
import 'channel_link_navigation.dart';
import 'package:buzz/shared/channels/open_channel_routes.dart';
import 'open_conversation.dart';
import 'channel_messages_provider.dart';
import 'channel_typing_provider.dart';
import 'inline_agent_typing.dart';
import '../../shared/me/me_assistants.dart';
import 'thread_replies_provider.dart';
import 'channel_ids_by_name_provider.dart';
import 'channels_provider.dart';
import 'compose_bar.dart';
import 'composer_dock_size_reporter.dart';
import 'composer_geometry.dart';
import 'date_formatters.dart';
import 'dm_channel_labels.dart';
import 'day_divider.dart';
import 'ime_metrics_settle_observer.dart';
import 'initial_thread_tail_settle.dart';
import 'laid_out_viewport.dart';
import 'jump_to_latest_button.dart';
import 'jump_to_latest_switcher.dart';
import 'local_message_send_animation_provider.dart';
import 'local_message_send_transition.dart';
import '../profile/user_profile_sheet.dart';
import 'message_actions.dart';
import 'message_action_backdrop_state.dart';
import 'message_long_press_region.dart';
import 'message_reply_drag_target.dart';
import 'message_row_cache.dart';
import 'message_content.dart';
import 'message_mention_pill.dart';
import 'message_media_avatar.dart';
import 'reaction_row.dart';
import '../../shared/read_state/read_state_provider.dart';
import 'send_message_provider.dart';
import 'sticky_date_header.dart';
import 'date_header_scroll_activity.dart';
import 'reading_marks.dart';
import 'saved_channel_page.dart';
import 'timeline_message.dart';
import 'mentions/mentionable_groups_provider.dart';

part 'thread_detail_page/nested_thread_summary_row.dart';
part 'thread_detail_page/message_list.dart';
part 'thread_detail_page/head_layout.dart';
part 'thread_detail_page/sticky_date.dart';
part 'thread_detail_helpers.dart';
part 'thread_detail_page/initial_target.dart';
part 'thread_detail_page/tail_alignment.dart';
part 'thread_detail_page/thread_message.dart';
part 'thread_detail_page/avatar.dart';
part 'thread_detail_page/app_bar.dart';
part 'thread_detail_page/composer.dart';
part 'thread_detail_page/landing_highlight.dart';
part 'thread_detail_page/geometry.dart';
part 'thread_detail_page/page_route.dart';

class _ThreadDetailView extends HookConsumerWidget {
  const _ThreadDetailView(this.page);

  final ThreadDetailPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThreadDetailPage(
      :threadHead,
      :headFromSavedPage,
      :allMessages,
      :channelId,
      :isMember,
      :isArchived,
      :initialMessageId,
      :focusComposer,
      :jumpThreadTailForTesting,
    ) = page;
    // A route can open before profile metadata arrives. Follow the active
    // signing identity instead of freezing that incomplete route snapshot.
    final currentPubkey =
        ref.watch(currentPubkeyProvider) ?? page.currentPubkey;
    // A Solo chat's threads are read-only: its agents answer at top level.
    final canReply =
        isMember &&
        !isArchived &&
        ref.watch(channelStartsThreadsProvider(channelId));
    final appView = View.of(context);
    final geometry = useMemoized(_ThreadGeometry.new);
    useEffect(() => geometry.dispose, [geometry]);
    final composerDockHeight = geometry.dock;
    final composerFocusNode = useFocusNode();
    final restoreComposerFocus = useRef<VoidCallback?>(null);
    // Stable, so reused rows keep a working reply action.
    final restoreThreadComposer = useCallback(
      () => restoreComposerFocus.value?.call(),
      const [],
    );
    // Android: whether the keyboard settled open, for the linked reply.
    final keyboardSettledOpen = useState(appView.viewInsets.bottom > 0);
    final shown = TickerMode.valuesOf(context).enabled;
    useEffect(() {
      if (!shown) return null;
      final session = ref.read(relaySessionProvider.notifier);
      return session.registerVisibleChannel(channelId);
    }, [channelId, shown]);
    final localSendAnimations = ref.watch(
      localMessageSendAnimationProvider(channelId),
    );
    // Relay thread queries are keyed by the outermost root, even when this
    // page displays a nested branch. Query that root, then select this head's
    // direct children from the returned subtree below.
    final queryRootId = threadHead.rootId ?? threadHead.id;
    final repliesArgs = ThreadRepliesArgs(
      channelId: channelId,
      rootId: queryRootId,
    );
    final (
      :relayReplyState,
      :allMsgs,
      :savedHead,
      :savedOnlyIds,
      :accessDenied,
      :liveDeletionHidesHead,
      :hasFetchedReplies,
      :canUseMessagesForInitialTarget,
    ) = _watchThreadMessages(
      ref,
      repliesArgs,
      threadHead,
      allMessages,
      currentPubkey,
      headFromSavedPage: headFromSavedPage,
      initialMessageId: initialMessageId,
    );
    final relayRepliesAvailable = relayReplyState.value != null;
    final initialTargetReadyForHighlight = useState(false);
    final highlightedMessageId = _useLandingHighlight(
      context,
      initialMessageId,
      ready: initialTargetReadyForHighlight.value,
    );

    // Index all messages by parentId so we can find direct children of any
    // message and compute thread summaries for nested threads.
    final childrenByParent = useMemoized(() {
      final byParent = <String, List<TimelineMessage>>{};
      for (final msg in allMsgs) {
        final pid = msg.parentId;
        if (pid == null) continue;
        byParent.putIfAbsent(pid, () => []).add(msg);
      }
      return byParent;
    }, [allMsgs]);

    final replies = childrenByParent[threadHead.id] ?? const [];
    final showingSavedReplies = replies.any(
      (reply) => savedOnlyIds.contains(reply.id),
    );
    final previewCanSettle = initialMessageId == null && showingSavedReplies;
    final canSettleInitialTail = hasFetchedReplies || previewCanSettle;
    final liveHead =
        allMsgs.where((m) => m.id == threadHead.id).firstOrNull ??
        savedHead ??
        (headFromSavedPage ? null : threadHead);
    final itemScrollController = useMemoized(ItemScrollController.new);
    final itemPositionsListener = useMemoized(ItemPositionsListener.create);
    final listViewport = useMemoized(LaidOutViewport.new);
    useEffect(() => listViewport.dispose, [listViewport]);
    final dateScrollActivity = useDateHeaderScrollActivity(threadHead.id);
    final stickyDateHeaderState = useValueNotifier(
      StickyDateHeaderState.hidden,
    );
    final stickyDayTimestamp = useValueNotifier<int?>(null);
    final didJumpToInitialMessage = useRef(false);
    final initialHighlightTargetIndex = useState<int?>(null);
    final initialViewportReady = useState(false);
    final headHeight = useState<double?>(null);
    final followsThreadTail = useRef(false);
    final userOptedOutOfTailFollow = useRef(false);
    final userDragDetachedTailFollow = useRef(false);
    final tailIntent = useMemoized(_ThreadTailIntent.new);
    final initialTailSettle = useMemoized(InitialThreadTailSettle.new);
    final isAtThreadTail = useState(true);
    final isNavigatingToThreadTail = useState(false);
    // Ordinary thread entry owns a tail-follow intent before lazy item
    // positions settle. Keep Latest suppressed through those initial layout
    // frames; a deep-link entry must expose it for its older target instead.
    final hidesLatestForInitialTailSettle = useState(initialMessageId == null);
    final hidesLatestForComposerTailCorrection = useState(false);
    final tailCorrectionInProgress = useRef(false);
    final tailCorrectionGeneration = useRef(0);
    final activeThreadScrollPosition = useRef<ScrollPosition?>(null);
    final activeThreadViewport = useRef<RenderViewport?>(null);
    final threadMaxScrollExtents = useMemoized(Expando<double>.new);
    final (tailPhysics, followsTailAtEnd, linkedReplyPlacement) =
        _useThreadTailPhysics();
    final composerHasFocus = useListenable(composerFocusNode).hasFocus;
    // Keyboard and composer frames reach only the list's padding and Latest.
    // The page reads them when it acts, and rebuilds for them only until the
    // first tail settle, which waits on them.
    final settleInputs = useMemoized(
      () => Listenable.merge([listViewport.height, composerDockHeight]),
      [listViewport, composerDockHeight],
    );
    useListenable(initialTailSettle.isComplete ? null : settleInputs);
    double viewportHeight() => listViewport.height.value;
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final reservesComposer = canReply && !accessDenied;
    double bottomObstruction() => geometry.bottomObstruction(
      reservesComposer: reservesComposer,
      safeBottom: safeBottom,
    );
    // A landscape keyboard can hide the header, leaving only the status bar.
    final screenSize = MediaQuery.sizeOf(context);
    final statusBarHeight = MediaQuery.viewPaddingOf(context).top;
    final headerHeight = _threadHeaderHeight(context);
    // Position callbacks run on every scrolled frame; they read this instead
    // of resolving the header height again.
    final scrollHeaderHeight = useRef(headerHeight)..value = headerHeight;
    final stickyHeaderHeight = useRef(0.0)
      ..value = StickyDateHeader.heightOf(context);
    double linkedReplyTop() =>
        FrostedScaffold.yieldsHeaderToKeyboard(screenSize, geometry.keyboard)
        ? statusBarHeight
        : headerHeight;
    final keepLinkedReplyVisible =
        focusComposer &&
        initialMessageId != null &&
        defaultTargetPlatform == TargetPlatform.android;
    // Keep the route snapshot usable during loading. While the hydrated list
    // settles, the message-list view keeps the original message visible and
    // reveals the positioned list in one frame, for empty and populated threads.
    final threadViewportVisible =
        accessDenied ||
        !(relayRepliesAvailable || previewCanSettle) ||
        initialViewportReady.value;

    // Item 0 is the thread head; reply `i` lives at `i + 1`.
    const headIndex = 0;
    int indexForReply(int chronologicalIndex) => chronologicalIndex + 1;
    final tailAnchorIndex = replies.length + 1;
    final stickyHead = liveHead ?? threadHead;
    final stickyDateIndex = useMemoized(
      () => _ThreadStickyDateIndex(head: stickyHead, replies: replies),
      [stickyHead, replies],
    );

    void updateStickyDateHeader(Iterable<ItemPosition> positions) {
      final update = stickyDateIndex.resolve(
        positions: positions,
        viewportHeight: viewportHeight(),
        stickyTop: scrollHeaderHeight.value + Grid.twelve,
        stickyHeaderHeight: stickyHeaderHeight.value,
      );
      stickyDateHeaderState.value = update.state;
      stickyDayTimestamp.value = update.activeDayTimestamp;
    }

    double threadTailAlignment() => _threadTailAlignmentForViewport(
      // This reporter already reflects Scaffold resize, typing rows, and every
      // other layout consumer above or below the list.
      fullHeight: viewportHeight() > 0 ? viewportHeight() : screenSize.height,
      bottomInset: Grid.xs + bottomObstruction(),
    );

    bool threadTailIsVisible() {
      if (canReply &&
          (!viewportHeight().isFinite ||
              viewportHeight() <= 0 ||
              composerDockHeight.value <= 0)) {
        return false;
      }
      if (!viewportHeight().isFinite || viewportHeight() <= 0) return false;
      final boundary = _tailBoundary(bottomObstruction(), viewportHeight());
      final lastMessageIndex = _threadTailIndex(replies.length);
      var tailItemIsLaidOut = false;
      var tailItemIsVisible = false;
      for (final item in itemPositionsListener.itemPositions.value) {
        if (item.index != lastMessageIndex) continue;
        tailItemIsLaidOut = true;
        tailItemIsVisible = item.itemTrailingEdge <= boundary;
        break;
      }
      final position = activeThreadScrollPosition.value;
      return threadTailIsAtEffectiveEnd(
        tailIsLaidOut: tailItemIsLaidOut,
        tailIsVisible: tailItemIsVisible,
        extentAfter: position != null && position.hasContentDimensions
            ? position.extentAfter
            : null,
      );
    }

    Widget trackActiveScrollPosition(Widget child) =>
        _trackActiveThreadScrollPosition(
          child,
          activeThreadScrollPosition,
          activeThreadViewport,
        );

    bool jumpActiveScrollPositionToTail() => _jumpActiveThreadScrollToTail(
      activeThreadScrollPosition,
      jumpThreadTailForTesting,
    );

    Future<bool> animateActiveScrollPositionToTail() =>
        _animateActiveThreadScrollToTail(context, activeThreadScrollPosition);

    void finishThreadTailCorrection({
      required bool revealViewport,
      required int generation,
      int corrections = 0,
    }) {
      if (!context.mounted) return;
      if (generation != tailCorrectionGeneration.value) return;
      // A finger drag interrupts the correction. Do not take control back
      // from the user with another jump after they detach from the tail.
      if (!tailCorrectionInProgress.value ||
          tailIntent.isDragging ||
          userOptedOutOfTailFollow.value) {
        tailCorrectionInProgress.value = false;
        hidesLatestForComposerTailCorrection.value = false;
        isNavigatingToThreadTail.value = false;
        isAtThreadTail.value = threadTailIsVisible();
        return;
      }
      final reachedTail = threadTailIsVisible();
      // Lazy children can revise maxScrollExtent for several frames. Keep
      // moving the same active position until the measured tail is visible;
      if (!reachedTail && corrections < _latestTailCorrectionLimit) {
        jumpActiveScrollPositionToTail();
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => finishThreadTailCorrection(
            revealViewport: revealViewport,
            generation: generation,
            corrections: corrections + 1,
          ),
        );
        WidgetsBinding.instance.scheduleFrame();
        return;
      }
      tailCorrectionInProgress.value = false;
      hidesLatestForComposerTailCorrection.value = false;
      isNavigatingToThreadTail.value = false;
      if (revealViewport) initialViewportReady.value = true;
      isAtThreadTail.value = reachedTail;
    }

    void correctThreadTailInstantly() {
      if (!jumpActiveScrollPositionToTail()) return;
      tailCorrectionInProgress.value = true;
      final generation = ++tailCorrectionGeneration.value;
      isAtThreadTail.value = threadTailIsVisible();
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => finishThreadTailCorrection(
          revealViewport: false,
          generation: generation,
        ),
      );
      WidgetsBinding.instance.scheduleFrame();
    }

    void followThreadTailFromComposer() {
      if (userDragDetachedTailFollow.value) return;
      hidesLatestForComposerTailCorrection.value = true;
      initialTailSettle.abandon();
      initialViewportReady.value = true;
      tailIntent.endDrag();
      tailIntent.detach();
      userOptedOutOfTailFollow.value = false;
      followsThreadTail.value = true;
      final reachedTail = threadTailIsVisible();
      isAtThreadTail.value = reachedTail;
      if (reachedTail) {
        hidesLatestForComposerTailCorrection.value = false;
      } else {
        correctThreadTailInstantly();
      }
    }

    useEffect(() {
      if (!composerHasFocus) {
        hidesLatestForComposerTailCorrection.value = false;
      }
      return null;
    }, [composerHasFocus]);

    final tailIsVisibleNow = useRef(threadTailIsVisible)
      ..value = threadTailIsVisible;
    useEffect(() {
      void onPositionsChanged() {
        updateStickyDateHeader(itemPositionsListener.itemPositions.value);
        final tailIsVisible = tailIsVisibleNow.value();
        if (!userOptedOutOfTailFollow.value && tailIsVisible) {
          followsThreadTail.value = true;
        }
        if (tailCorrectionInProgress.value) return;
        if (isAtThreadTail.value != tailIsVisible) {
          isAtThreadTail.value = tailIsVisible;
        }
      }

      itemPositionsListener.itemPositions.addListener(onPositionsChanged);
      return () => itemPositionsListener.itemPositions.removeListener(
        onPositionsChanged,
      );
    }, [itemPositionsListener, replies.length, liveHead?.createdAt]);

    useEffect(() {
      stickyDateHeaderState.value = StickyDateHeaderState.hidden;
      stickyDayTimestamp.value = null;
      return null;
    }, [threadHead.id]);

    void scrollToThreadLatest() {
      if (!itemScrollController.isAttached) return;
      initialTailSettle.abandon();
      tailIntent.endDrag();
      tailIntent.detach();
      // An explicit Latest tap supersedes a still-pending Inbox/Activity
      // deep-link. Without consuming that one-shot intent, the authoritative
      // thread query can finish after this navigation and jump back to the
      // originally linked older message.
      didJumpToInitialMessage.value = true;
      initialHighlightTargetIndex.value = null;
      initialTargetReadyForHighlight.value = false;
      userOptedOutOfTailFollow.value = false;
      userDragDetachedTailFollow.value = false;
      followsThreadTail.value = true;
      isNavigatingToThreadTail.value = true;
      tailCorrectionInProgress.value = true;
      final generation = ++tailCorrectionGeneration.value;

      Future<void> navigateToTail() async {
        if (!await animateActiveScrollPositionToTail()) {
          if (generation == tailCorrectionGeneration.value) {
            tailCorrectionInProgress.value = false;
            isNavigatingToThreadTail.value = false;
          }
          return;
        }
        finishThreadTailCorrection(
          revealViewport: true,
          generation: generation,
        );
      }

      unawaited(navigateToTail());
    }

    useEffect(
      () {
        final messageId = initialMessageId;
        if (messageId == null ||
            !canUseMessagesForInitialTarget ||
            headHeight.value == null) {
          return null;
        }
        final chronologicalIndex = replies.indexWhere(
          (reply) => reply.id == messageId,
        );
        final targetIndex = messageId == threadHead.id
            ? headIndex
            : chronologicalIndex < 0
            ? null
            : indexForReply(chronologicalIndex);
        if (targetIndex == null) {
          initialTailSettle.abandon();
          initialViewportReady.value = true;
          return null;
        }
        if (didJumpToInitialMessage.value) return null;
        didJumpToInitialMessage.value = true;
        initialTailSettle.abandon();
        userOptedOutOfTailFollow.value = true;
        userDragDetachedTailFollow.value = false;
        tailIntent.schedule(
          allowed: true,
          revalidate: () =>
              context.mounted &&
              itemScrollController.isAttached &&
              !tailIntent.isDragging,
          action: () {
            // The provisional route snapshot can make the linked reply look like
            // the tail. This authoritative deep-link jump intentionally leaves
            // the user at an older item, so it must opt out of follow-tail first.
            tailIntent.detach();
            followsThreadTail.value = false;
            isAtThreadTail.value = false;
            itemScrollController.jumpTo(index: targetIndex, alignment: 0.35);
            initialHighlightTargetIndex.value = targetIndex;
          },
        );
        return null;
      },
      [
        initialMessageId,
        headHeight.value,
        canUseMessagesForInitialTarget,
        allMsgs,
        replies.length,
      ],
    );

    _useInitialTargetReady(
      context,
      initialHighlightTargetIndex.value,
      itemPositionsListener,
      initialTargetReadyForHighlight,
      initialViewportReady,
    );
    // The saved index goes stale when a reply before the target is deleted or
    // arrives late, so find the linked reply again.
    int? linkedReplyIndex() {
      if (initialMessageId == threadHead.id) return headIndex;
      final index = replies.indexWhere((r) => r.id == initialMessageId);
      return index < 0 ? null : indexForReply(index);
    }

    _useKeepLinkedReplyVisible(
      // Wait for the 0.35 jump to lay the target out, so its height is known.
      enabled:
          keepLinkedReplyVisible &&
          composerHasFocus &&
          keyboardSettledOpen.value &&
          initialTargetReadyForHighlight.value,
      target:
          keepLinkedReplyVisible && initialHighlightTargetIndex.value != null
          ? linkedReplyIndex()
          : null,
      heightOf: viewportHeight,
      topOf: linkedReplyTop,
      bottomInsetOf: bottomObstruction,
      controller: itemScrollController,
      positions: itemPositionsListener,
      userScrolled: userDragDetachedTailFollow,
    );

    // A top-anchored list doesn't stick to the newest item the way the old
    // reversed one did, so follow the tail explicitly: when a reply arrives
    // while the last item is on screen, scroll it into view. If the user has
    // scrolled up to read, leave them where they are.
    final previousReplyCount = useRef(replies.length);
    final topOverlayFraction = viewportHeight() > 0
        ? headerHeight / viewportHeight()
        : 0.0;
    final settleGeometry = initialTailSettle.isComplete
        ? null
        : (bottomObstruction(), viewportHeight());
    final previousPreview = useRef<List<TimelineMessage>?>(null);
    if (!relayRepliesAvailable) {
      previousPreview.value = showingSavedReplies ? replies : null;
    }
    useEffect(
      () {
        if (!canSettleInitialTail ||
            viewportHeight() <= 0 ||
            headHeight.value == null) {
          return null;
        }
        // A targeted entry starts at its target, not the tail. Absorb the
        // replies it hydrates with (a provisional list, then the relay's) until
        // the target jump reveals the list; a tail correction scheduled earlier
        // would cancel that one-shot jump and leave the list hidden. Later
        // arrivals use the ordinary rules below, so a sent reply comes into view.
        if (initialMessageId != null && !initialViewportReady.value) {
          initialTailSettle.abandon();
          previousReplyCount.value = replies.length;
          return null;
        }
        if (canReply && composerDockHeight.value <= 0) {
          return null;
        }
        if (!initialTailSettle.isComplete) {
          previousReplyCount.value = replies.length;
          followsThreadTail.value = true;
          initialTailSettle.schedule(
            context: context,
            controller: itemScrollController,
            positionsListener: itemPositionsListener,
            targetIndex: replies.isEmpty
                ? null
                : indexForReply(replies.length - 1),
            hiddenTopFraction: topOverlayFraction,
            hiddenBottomFraction: bottomObstruction() / viewportHeight(),
            onSettled: () {
              if (context.mounted) initialViewportReady.value = true;
            },
          );
          return null;
        }

        final previous = previousReplyCount.value;
        previousReplyCount.value = replies.length;
        final preview = previousPreview.value;
        if (relayRepliesAvailable && preview != null) {
          previousPreview.value = null;
          if (!followsThreadTail.value) {
            final anchor = _threadPreviewAnchor(
              itemPositionsListener.itemPositions.value,
              preview,
              replies,
              topOverlayFraction,
            );
            if (anchor != null) {
              tailIntent.scheduleNextFrame(
                allowed: true,
                revalidate: () =>
                    context.mounted &&
                    itemScrollController.isAttached &&
                    !tailIntent.isDragging,
                action: () => itemScrollController.jumpTo(
                  index: anchor.index,
                  alignment: anchor.alignment,
                ),
              );
            }
            return null;
          }
        }
        if (replies.length <= previous && preview == null) return null;
        final positions = itemPositionsListener.itemPositions.value;
        // Positions still describe the list as it was *before* these replies, so
        // compare against the old tail. Measuring against the new one only reads
        // as "at the tail" when exactly one reply arrived.
        final previousTailAnchorIndex = previous + 1;
        final wasAtTail =
            (preview != null && followsThreadTail.value) ||
            positions.isEmpty ||
            positions.any(
              (position) => position.index >= previousTailAnchorIndex,
            );
        final localPubkey = currentPubkey?.toLowerCase();
        final hasNewLocalReply =
            localPubkey != null &&
            replies
                .skip(previous)
                .any((reply) => reply.pubkey.toLowerCase() == localPubkey);
        // A reply the current user just sent must be visible even if they were
        // reading at the head of a long thread. Remote arrivals still respect
        // the user's scroll position.
        if (tailIntent.isDragging) return null;
        if (!hasNewLocalReply &&
            (userOptedOutOfTailFollow.value || !wasAtTail)) {
          return null;
        }
        if (hasNewLocalReply) {
          userOptedOutOfTailFollow.value = false;
          userDragDetachedTailFollow.value = false;
        }
        followsThreadTail.value = true;
        tailIntent.scheduleNextFrame(
          allowed: true,
          revalidate: () =>
              context.mounted &&
              itemScrollController.isAttached &&
              !tailIntent.isDragging &&
              !userOptedOutOfTailFollow.value,
          // A reply arrival changes list geometry. Keep this correction instant;
          // only an explicit tap on Latest should animate navigation.
          action: correctThreadTailInstantly,
        );
        return null;
      },
      [
        canSettleInitialTail,
        relayRepliesAvailable,
        replies.length,
        settleGeometry,
        headHeight.value,
      ],
    );
    final appInUse = isAppInUse(useAppLifecycleState());
    final readStateReady = ref.watch(
      readStateProvider.select((state) => state.isReady),
    );
    final route = ModalRoute.of(context);
    final pageReadable =
        threadViewportVisible && !accessDenied && readStateReady && appInUse;
    final readingActive =
        pageReadable &&
        (route?.isCurrent ?? true) &&
        ConversationPaneScope.isActiveOf(context);
    // The page's own message actions sheet leaves its rows shown, so a mark
    // unread made from it holds after it closes.
    final clearCovered = useClearsCoveredUnread(
      ref,
      active:
          readingActive || (pageReadable && isMessageActionsSheetOpen(route)),
    );
    void readVisibleReplies() {
      final readState = ref.read(readStateProvider);
      if (!context.mounted ||
          !readState.isReady ||
          !viewportHeight().isFinite ||
          viewportHeight() <= 0) {
        return;
      }
      // Rows hidden under the app bar, the composer or the keyboard are not
      // read. The keyboard covers rows even when the list does not follow
      // the tail, so this uses the whole covered height.
      final topEdge = linkedReplyTop() / viewportHeight() - 0.01;
      final bottomEdge =
          1 - ((Grid.xs + bottomObstruction()) / viewportHeight()) + 0.01;
      final visible = <TimelineMessage>[];
      for (final position in itemPositionsListener.itemPositions.value) {
        // The head is read like a reply. A thread opened directly, from a
        // link or a notification, may be the only place it is seen.
        final replyIndex = position.index - indexForReply(0);
        final message = position.index == headIndex
            ? (liveDeletionHidesHead || identical(liveHead, savedHead)
                  ? null
                  : liveHead)
            : replyIndex < 0 || replyIndex >= replies.length
            ? null
            : replies[replyIndex];
        if (message != null &&
            !savedOnlyIds.contains(message.id) &&
            isReadableRow(
              position,
              start: topEdge,
              end: bottomEdge,
              linked: message.id == initialMessageId,
            )) {
          visible.add(message);
        }
      }
      // The tail can sit at the scroll end while the keyboard still covers
      // it, so it counts as the bottom only when its end is above the
      // keyboard and composer.
      final tailIndex = _threadTailIndex(replies.length);
      final atBottom =
          savedOnlyIds.isEmpty &&
          replies.isNotEmpty &&
          threadTailIsVisible() &&
          itemPositionsListener.itemPositions.value.any(
            (position) =>
                position.index == tailIndex &&
                position.itemTrailingEdge <=
                    _tailBoundary(bottomObstruction(), viewportHeight()),
          );
      final isDm =
          ref.read(channelsProvider.notifier).channelById(channelId)?.isDm ??
          false;
      // Displaying a row ends its device-local unread before it is read.
      final endCatchUp = clearCovered(visible);
      final marks = readingMarks(
        mentionGroups: ref.read(myMentionableGroupsProvider),
        readState: ref.read(readStateProvider),
        channelId: channelId,
        isDm: isDm,
        currentPubkey: currentPubkey,
        loaded: allMsgs,
        visible: visible,
        bottom: atBottom ? replies.last : null,
        threadRootId: queryRootId,
        isRootThread: threadHead.parentId == null,
        onCatchUp: endCatchUp,
      );
      final notifier = ref.read(readStateProvider.notifier);
      for (final mark in marks.entries) {
        notifier.markContextRead(mark.key, mark.value, fromReadingDwell: true);
      }
    }

    final liveContentKey = useMemoized(
      () => readingContentKey(
        allMsgs.where((message) => !savedOnlyIds.contains(message.id)),
      ),
      [allMsgs, savedOnlyIds],
    );
    useReadingDwell(
      positions: _useDwellInputs(itemPositionsListener, geometry),
      active: readingActive,
      onDwell: readVisibleReplies,
      keys: [threadHead.id, liveContentKey],
    );

    // Thread-scoped typing indicators (exclude self).
    final threadTyping = ref
        .watch(
          visibleTypingProvider(
            channelId,
            selfPubkey: currentPubkey,
            include: (e) => e.threadHeadId == threadHead.id,
          ),
        )
        .entries;

    // The root of the entire thread chain. If the current thread head is
    // itself a root message its rootId is null, so fall back to its own id.
    final effectiveRootId = threadHead.rootId ?? threadHead.id;

    // Composer size changes and keyboard metrics changes are independent:
    // the dock grows first, then the Scaffold's viewport shrinks once the
    // keyboard appears. Re-align after that latter layout pass too, but only
    // while the user was already following the thread tail.
    void realignThreadTailAfterMetricsChange() {
      listViewport.reportAfterLayout();
      final shouldFollowTail =
          !tailIntent.isDragging &&
          !userOptedOutOfTailFollow.value &&
          (followsThreadTail.value || threadTailIsVisible());
      if (!shouldFollowTail || !initialTailSettle.isComplete) return;
      followsThreadTail.value = true;
      tailIntent.scheduleNextFrame(
        allowed: true,
        revalidate: () =>
            context.mounted &&
            itemScrollController.isAttached &&
            !tailIntent.isDragging &&
            !userOptedOutOfTailFollow.value &&
            followsThreadTail.value,
        action: () {
          final targetAlignment = threadTailAlignment();
          final positions = itemPositionsListener.itemPositions.value;
          final anchorPosition = positions
              .where((position) => position.index == tailAnchorIndex)
              .firstOrNull;
          final headIsVisible = positions.any(
            (position) =>
                position.index == headIndex && position.itemTrailingEdge > 0,
          );
          if (anchorPosition != null &&
              ((anchorPosition.itemLeadingEdge - targetAlignment).abs() <
                      0.005 ||
                  (headIsVisible &&
                      anchorPosition.itemLeadingEdge < targetAlignment))) {
            return;
          }
          // This runs once after Android's frame-by-frame IME metrics settle.
          // Keep the resulting layout correction instant.
          correctThreadTailInstantly();
        },
      );
    }

    final realignAfterMetricsChange = useRef(
      realignThreadTailAfterMetricsChange,
    );
    realignAfterMetricsChange.value = realignThreadTailAfterMetricsChange;
    useEffect(() {
      var previousHeight = listViewport.height.value;
      void onHeightChanged() {
        final height = listViewport.height.value;
        final changed = (height - previousHeight).abs() >= 0.5;
        previousHeight = height;
        if (changed && initialTailSettle.isComplete) {
          realignAfterMetricsChange.value();
        }
      }

      listViewport.height.addListener(onHeightChanged);
      return () => listViewport.height.removeListener(onHeightChanged);
    }, [listViewport]);

    // Typing now occupies the timeline, so follow its changing height only
    // when the reader was already following the tail.
    useEffect(() {
      final shouldFollow =
          isMember &&
          !isArchived &&
          initialTailSettle.isComplete &&
          !tailIntent.isDragging &&
          !userOptedOutOfTailFollow.value &&
          (followsThreadTail.value || threadTailIsVisible());
      if (shouldFollow) followsThreadTail.value = true;
      // Positioned-list item positions still describe the old row height in
      // this frame. Correct after layout rather than accepting that stale
      // tail position as proof the new typing group is visible.
      tailIntent.schedule(
        allowed: shouldFollow,
        revalidate: () =>
            context.mounted &&
            itemScrollController.isAttached &&
            !tailIntent.isDragging &&
            !userOptedOutOfTailFollow.value &&
            followsThreadTail.value,
        action: correctThreadTailInstantly,
      );
      return null;
    }, [threadTyping.isNotEmpty]);

    void updateComposerDockHeight(double height) {
      listViewport.reportAfterLayout();
      final previousHeight = composerDockHeight.value;
      final heightDelta = height - previousHeight;
      if (heightDelta.abs() < 0.5) return;

      final shouldFollowTail =
          !tailIntent.isDragging &&
          !userOptedOutOfTailFollow.value &&
          (followsThreadTail.value || threadTailIsVisible());
      if (shouldFollowTail) followsThreadTail.value = true;
      composerDockHeight.value = height;
      if (shouldFollowTail) realignThreadTailAfterMetricsChange();
    }

    useEffect(() {
      final observer = ImeMetricsSettleObserver(
        onMetricsSettled: () {
          realignAfterMetricsChange.value();
          if (!context.mounted) return;
          keyboardSettledOpen.value = appView.viewInsets.bottom > 0;
        },
      );
      WidgetsBinding.instance.addObserver(observer);
      return () {
        WidgetsBinding.instance.removeObserver(observer);
        observer.dispose();
      };
    }, [appView, itemScrollController]);

    followsTailAtEnd.value = () =>
        followsThreadTail.value &&
        initialTailSettle.isComplete &&
        !tailIntent.isDragging &&
        !userOptedOutOfTailFollow.value &&
        !isNavigatingToThreadTail.value &&
        // A jump away from the tail can briefly leave the position at an
        // estimated end; only content growing at the real tail is followed.
        itemPositionsListener.itemPositions.value.any(
          (item) => item.index == _threadTailIndex(replies.length),
        );

    linkedReplyPlacement.value = (oldPosition, newPosition) {
      final target =
          keepLinkedReplyVisible &&
              initialTargetReadyForHighlight.value &&
              !userDragDetachedTailFollow.value
          ? linkedReplyIndex()
          : null;
      if (target == null) return null;
      return _linkedReplyPlacement(
        oldPosition: oldPosition,
        newPosition: newPosition,
        row: itemPositionsListener.itemPositions.value
            .where((item) => item.index == target)
            .firstOrNull,
        anchor: activeThreadViewport.value?.anchor ?? 0,
        top: linkedReplyTop(),
        bottomInset: bottomObstruction(),
        followsKeyboard: composerHasFocus,
      );
    };

    final channel = ref.watch(channelByIdProvider(channelId));
    final channelNamesMap = ref.watch(channelIdsByNameProvider);

    return _ThreadObstruction(
      geometry: geometry,
      reservesComposer: reservesComposer,
      safeBottom: safeBottom,
      child: FrostedScaffold(
        yieldHeaderToLandscapeKeyboard: true,
        foreground: threadViewportVisible
            ? Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: _threadHeaderHeight(context) + Grid.twelve,
                    child: StickyDateHeader(
                      key: const ValueKey('thread-sticky-date-header'),
                      state: stickyDateHeaderState,
                      scrollVisible: dateScrollActivity,
                    ),
                  ),
                ],
              )
            : null,
        appBar: _threadAppBar(context, ref, channel, currentPubkey),
        body: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                Expanded(
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (notification) {
                      if (notification.depth == 0) {
                        _followThreadTailOnMetricsChange(
                          notification,
                          activePosition: activeThreadScrollPosition.value,
                          previousMaxExtents: threadMaxScrollExtents,
                          followsTail: followsTailAtEnd.value,
                        );
                      }
                      return false;
                    },
                    child: _ThreadMessageList(
                      tailPhysics: tailPhysics,
                      dateScrollActivity: dateScrollActivity,
                      headHeight: headHeight.value ?? 0,
                      onHeadHeightChanged: (height) {
                        if (context.mounted) headHeight.value = height;
                      },
                      viewport: listViewport,
                      onUserScrollStart: () {
                        hidesLatestForInitialTailSettle.value = false;
                        hidesLatestForComposerTailCorrection.value = false;
                        initialTailSettle.abandon();
                        initialViewportReady.value = true;
                        didJumpToInitialMessage.value = true;
                        tailCorrectionInProgress.value = false;
                        isNavigatingToThreadTail.value = false;
                        tailIntent.beginDrag();
                        userOptedOutOfTailFollow.value = true;
                        userDragDetachedTailFollow.value = true;
                        followsThreadTail.value = false;
                      },
                      onUserScrollEnd: () {
                        tailIntent.endDrag();
                        tailIntent.schedule(
                          allowed: userOptedOutOfTailFollow.value,
                          revalidate: () =>
                              context.mounted &&
                              itemScrollController.isAttached &&
                              !tailIntent.isDragging &&
                              userOptedOutOfTailFollow.value,
                          action: () {
                            _resumeThreadTailFollow(
                              isVisible: threadTailIsVisible,
                              userOptedOut: userOptedOutOfTailFollow,
                              followsTail: followsThreadTail,
                            );
                            if (!userOptedOutOfTailFollow.value) {
                              userDragDetachedTailFollow.value = false;
                            }
                          },
                        );
                      },
                      visible: threadViewportVisible,
                      itemScrollController: itemScrollController,
                      itemPositionsListener: itemPositionsListener,
                      replies: replies,
                      knownAgents: threadTyping.isEmpty
                          ? const {}
                          : ref.watch(meAgentInventoryProvider).value ??
                                const {},
                      inlineTyping: isMember && !isArchived
                          ? threadTyping
                          : const [],
                      relayReplyState: relayReplyState,
                      showingSavedReplies: showingSavedReplies,
                      savedOnlyIds: savedOnlyIds,
                      accessDenied: accessDenied,
                      onRetryReplies: () =>
                          ref.invalidate(threadRepliesProvider(repliesArgs)),
                      localSendAnimations: localSendAnimations,
                      trackActiveScrollPosition: trackActiveScrollPosition,
                      headIsDeleted: liveDeletionHidesHead,
                      headId: threadHead.id,
                      head: liveHead,
                      stickyDayTimestamp: stickyDayTimestamp,
                      channelNames: channelNamesMap,
                      channelId: channelId,
                      currentPubkey: currentPubkey,
                      highlightedMessageId: highlightedMessageId,
                      allMessages: allMsgs,
                      isMember: isMember,
                      isArchived: isArchived,
                      composerFocusNode: composerFocusNode,
                      restoreComposerFocus: canReply
                          ? restoreThreadComposer
                          : null,
                      childrenByParent: childrenByParent,
                    ),
                  ),
                ),
                if (!canReply || accessDenied)
                  _ThreadOutbox(
                    channelId: channelId,
                    parentId: threadHead.id,
                    visibleEventIds: replies.map((reply) => reply.id),
                    atBottom: true,
                  ),
              ],
            ),
            if (canReply && !accessDenied)
              Align(
                alignment: Alignment.bottomCenter,
                child: ComposerDockSizeReporter(
                  key: const ValueKey('thread-composer-dock'),
                  onHeightChanged: updateComposerDockHeight,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ThreadComposer(
                        focusOnOpen: focusComposer,
                        channelId: channelId,
                        channel: channel,
                        head: threadHead,
                        effectiveRootId: effectiveRootId,
                        focusNode: composerFocusNode,
                        onFocusRestorerChanged: (restoreFocus) =>
                            restoreComposerFocus.value = restoreFocus,
                        onFocusRequested: followThreadTailFromComposer,
                        prefillScopeMessages: [
                          if (!liveDeletionHidesHead && liveHead != null)
                            liveHead,
                          ...replies,
                        ],
                        prefillWholeLevel: relayRepliesAvailable,
                      ),
                    ],
                  ),
                ),
              ),
            _ThreadLatestPosition(
              child: Center(
                child: JumpToLatestSwitcher(
                  id: 'thread',
                  visible:
                      threadViewportVisible &&
                      (hasFetchedReplies || showingSavedReplies) &&
                      !isNavigatingToThreadTail.value &&
                      !hidesLatestForInitialTailSettle.value &&
                      !hidesLatestForComposerTailCorrection.value &&
                      !(composerHasFocus &&
                          !userDragDetachedTailFollow.value) &&
                      !isAtThreadTail.value,
                  onPressed: scrollToThreadLatest,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
