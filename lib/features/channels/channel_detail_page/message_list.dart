part of '../channel_detail_page.dart';

class _MessageList extends HookConsumerWidget {
  final DateHeaderScrollActivity dateScrollActivity;
  final ValueNotifier<StickyDateHeaderState> stickyDateHeaderState;
  final List<MainTimelineEntry> entries;
  final List<TypingEntry> inlineTyping;

  /// Agents typing in each thread, by lowercase root message ID.
  final Map<String, List<String>> threadWorking;
  final List<TimelineMessage> allMessages;
  final String? initialMessageId;
  final String? initialThreadRootId;
  final ChannelMessageTarget? messageTarget;
  final ChannelMessageTarget? pendingTarget;
  final bool focusComposer;
  final InitialThreadRouteBehavior initialThreadRouteBehavior;

  /// Replaces the whole channel page with the initial thread, for
  /// [InitialThreadRouteBehavior.inPlace].
  final ValueChanged<Widget>? showThreadInPlace;
  final Set<String> initialOrdinaryUnreadMessageIds;
  final String? initialOldestOrdinaryUnreadMessageId;
  final Set<String> initialForcedUnreadMessageIds;
  final bool hasInitialUnread;
  final String channelId;
  final String? welcomeAgent;
  final ChannelMessagesNotifier notifier;
  final bool relayHistoryReady;
  final SavedPageCoverage savedPage;
  final bool isDm;
  final bool flat;
  final String? currentPubkey;
  final bool isMember;
  final bool isArchived;
  final double appBarTitleContentHeight;

  /// What covers the timeline's bottom, above the bottom safe area.
  final ValueListenable<double>? composerDockHeight;

  /// Whether the timeline also clears the bottom safe area, which the
  /// keyboard shrinks as it rises.
  final bool clearsBottomSafeArea;
  final FocusNode? composerFocusNode;
  final VoidCallback? restoreComposerFocus;

  const _MessageList({
    required this.dateScrollActivity,
    required this.entries,
    this.inlineTyping = const [],
    this.threadWorking = const {},
    required this.stickyDateHeaderState,
    required this.allMessages,
    required this.initialMessageId,
    this.focusComposer = false,
    required this.initialThreadRootId,
    this.messageTarget,
    this.pendingTarget,
    required this.initialThreadRouteBehavior,
    this.showThreadInPlace,
    required this.initialOrdinaryUnreadMessageIds,
    required this.initialOldestOrdinaryUnreadMessageId,
    required this.initialForcedUnreadMessageIds,
    required this.hasInitialUnread,
    required this.channelId,
    this.welcomeAgent,
    required this.notifier,
    required this.relayHistoryReady,
    this.savedPage = (gapless: true, revision: null),
    required this.isDm,
    required this.flat,
    required this.currentPubkey,
    required this.isMember,
    required this.isArchived,
    required this.appBarTitleContentHeight,
    this.composerDockHeight,
    this.clearsBottomSafeArea = false,
    this.composerFocusNode,
    this.restoreComposerFocus,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handoff = useAgentReplyHandoffs(channelId, inlineTyping, allMessages);
    final displayedTyping = handoff.typing;
    final workingAgents = {for (final ids in threadWorking.values) ...ids};
    final localSendAnimations = ref.watch(
      localMessageSendAnimationProvider(channelId),
    );
    final displayEntries = useMemoized(
      () => groupMembershipTimelineEntries(entries),
      [entries],
    );
    final typingRow = _useTypingRow(this, displayEntries, displayedTyping);
    final slotIndexById = useMemoized(
      () => <String, int>{
        for (var i = 0; i < displayEntries.length; i++)
          displayEntries[i].first.message.id: i,
      },
      [displayEntries],
    );
    final readAllMessages = useLatestMessagesReader(allMessages);
    final itemScrollController = useMemoized(ItemScrollController.new);
    final itemPositionsListener = useMemoized(ItemPositionsListener.create);
    final stickyDayTimestamp = useValueNotifier<int?>(null);
    final timelineViewportHeight = useRef(MediaQuery.sizeOf(context).height);
    // Scroll listeners run on every frame the list moves. They read the
    // header height and the sticky day's label from here instead of deriving
    // them again each time: this build already depends on what decides both.
    final headerHeight = useRef(0.0)
      ..value = _conversationHeaderHeight(
        context,
        titleContentHeight: appBarTitleContentHeight,
      );
    final stickyHeaderHeight = useRef(0.0)
      ..value = StickyDateHeader.heightOf(context);
    final stickyDayLabel = useRef<String Function(int)>(formatDayHeading)
      ..value = useMemoized(() {
        int? day;
        var label = '';
        return (int timestamp) => timestamp == day
            ? label
            : label = formatDayHeading(day = timestamp);
      }, [useToday()]);
    final isLoadingOlder = useState(false);
    final navigatingOldest = useRef(false);
    final olderFetchPaused = useRef(false);
    final viewportFillPages = useRef(0);
    final checkOlderPages = useRef<VoidCallback?>(null);
    final boundaryFetchInFlight = useRef(false);
    final showLoadEarlier = useState(false);
    final oldestNavigationGeneration = useRef(0);
    final isAtLatest = useState(true);
    final isJumpToLatestVisible = useState(false);
    final hasUserScrolled = useState(false);
    final distanceFromLatest = useRef(0.0);
    final hasUnseenLatestEntry = useRef(false);
    final followsLatest = useState(
      initialMessageId == null && initialThreadRootId == null,
    );
    final isAutoScrolling = useRef(false);
    final latestRealignmentQueued = useRef(false);
    final latestEntryId = entries.isEmpty ? null : entries.last.message.id;
    final previousLatestEntryId = useRef<String?>(null);
    final observedLocalSendIds = useRef(localSendAnimations.keys.toSet());
    final didJumpToInitialMessage = useRef(false);
    // The target's last placed index. Releasing also ends a pending jump.
    final initialMessageAnchor = useRef<int?>(null);
    final initialMessagePlacement = useRef(0);
    useEffect(() {
      didJumpToInitialMessage.value = false;
      initialMessageAnchor.value = null;
      initialMessagePlacement.value++;
      return null;
    }, [messageTarget]);
    final isUnreadNavigationDismissed = useState(false);
    final detachedWhileUnreadShown = useRef(false);
    final oldestUnreadMessageId = useState<String?>(null);
    final unreadBoundaryLoadFailed = useState(false);
    final unreadBoundaryFetchCount = useRef(0);
    // Reaching the oldest page publishes no messages, so nothing else
    // rebuilds this list to re-run the unread effect below. A count, not a
    // flag: a reconnect can reset the notifier and reach the oldest page again.
    final unreadBoundaryReachedOldestCount = useState(0);
    final hasUnreadDeepLink =
        initialMessageId != null || initialThreadRootId != null;
    final dayTimestampByReversedIndex = <int, int>{};
    final dayStartByReversedIndex = <int, int>{};
    final dayHeaderTimestampByReversedIndex = <int, int>{};
    // Added in the frame the keyboard changes it, so the timeline's bottom
    // stays on the dock while the Scaffold resizes.
    final safeBottom = clearsBottomSafeArea
        ? MediaQuery.viewPaddingOf(context).bottom
        : 0.0;
    final bottomGeometry = (dock: composerDockHeight, safeArea: safeBottom);
    final liveBottomGeometry = useRef(bottomGeometry)..value = bottomGeometry;
    double timelineBottomInset() {
      final (:dock, :safeArea) = liveBottomGeometry.value;
      return (dock?.value ?? 0.0) + safeArea;
    }

    Widget withTimelineInset(Widget Function(double bottom) builder) =>
        HookBuilder(
          builder: (_) {
            useListenable(composerDockHeight);
            return builder(timelineBottomInset());
          },
        );
    // A landscape keyboard can hide the header, leaving only the status bar.
    final headerYielded = FrostedScaffold.headerYieldedOf(context);
    var currentDayTimestamp =
        displayEntries.firstOrNull?.first.message.createdAt;
    var currentDayStartIndex = displayEntries.isEmpty
        ? -1
        : displayEntries.length - 1;
    for (
      var chronologicalIndex = 0;
      chronologicalIndex < displayEntries.length;
      chronologicalIndex += 1
    ) {
      final message = displayEntries[chronologicalIndex].first.message;
      // A membership group can span days; it sits under its first change's
      // day, so the next row compares against that same change.
      final previousMessage = chronologicalIndex > 0
          ? displayEntries[chronologicalIndex - 1].first.message
          : null;
      final startsDay =
          previousMessage == null ||
          !isSameDay(previousMessage.createdAt, message.createdAt);
      final reversedIndex = displayEntries.length - 1 - chronologicalIndex;
      if (startsDay) {
        currentDayTimestamp = message.createdAt;
        currentDayStartIndex = reversedIndex;
        dayHeaderTimestampByReversedIndex[reversedIndex] = message.createdAt;
      }
      final dayTimestamp = currentDayTimestamp;
      if (dayTimestamp != null) {
        dayTimestampByReversedIndex[reversedIndex] = dayTimestamp;
        dayStartByReversedIndex[reversedIndex] = currentDayStartIndex;
      }
    }
    useEffect(
      () {
        if (!relayHistoryReady ||
            !hasInitialUnread ||
            hasUnreadDeepLink ||
            oldestUnreadMessageId.value != null ||
            unreadBoundaryLoadFailed.value ||
            entries.isEmpty) {
          return null;
        }

        final hasLoadedOrdinaryTarget =
            initialOldestOrdinaryUnreadMessageId != null &&
            entries.any(
              (entry) =>
                  entry.message.id == initialOldestOrdinaryUnreadMessageId,
            );
        final hasLoadedForcedTarget = entries.any(
          (entry) => initialForcedUnreadMessageIds.contains(entry.message.id),
        );
        final hasKnownTarget =
            initialOldestOrdinaryUnreadMessageId != null ||
            initialForcedUnreadMessageIds.isNotEmpty;
        final hasLoadedFetchTarget =
            initialOldestOrdinaryUnreadMessageId != null
            ? hasLoadedOrdinaryTarget
            : hasLoadedForcedTarget;
        final canFetchTarget =
            hasKnownTarget &&
            !hasLoadedFetchTarget &&
            !notifier.reachedOldest &&
            unreadBoundaryFetchCount.value < 4;
        if (canFetchTarget) {
          unreadBoundaryFetchCount.value += 1;
          var cancelled = false;
          boundaryFetchInFlight.value = true;
          unawaited(
            Future<void>(() async {
              final loaded = await notifier.fetchOlder().whenComplete(
                () => boundaryFetchInFlight.value = false,
              );
              if (cancelled || loaded) return;
              if (notifier.reachedOldest) {
                unreadBoundaryReachedOldestCount.value += 1;
              } else {
                unreadBoundaryLoadFailed.value = true;
              }
            }),
          );
          return () => cancelled = true;
        }

        if (hasKnownTarget &&
            !hasLoadedFetchTarget &&
            !notifier.reachedOldest) {
          unreadBoundaryLoadFailed.value = true;
        }

        final ordinaryUnread = entries
            .where(
              (entry) =>
                  initialOrdinaryUnreadMessageIds.contains(entry.message.id),
            )
            .map((entry) => entry.message)
            .firstOrNull;
        final forcedUnread = entries
            .where(
              (entry) =>
                  initialForcedUnreadMessageIds.contains(entry.message.id),
            )
            .map((entry) => entry.message)
            .firstOrNull;
        final candidates = [ordinaryUnread, forcedUnread].nonNulls.toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        oldestUnreadMessageId.value = candidates.firstOrNull?.id;
        return null;
      },
      [
        hasInitialUnread,
        hasUnreadDeepLink,
        initialOrdinaryUnreadMessageIds,
        initialOldestOrdinaryUnreadMessageId,
        initialForcedUnreadMessageIds,
        entries.length,
        allMessages.length, // A page of hidden notices adds no entry.
        relayHistoryReady,
        notifier.reachedOldest,
        unreadBoundaryLoadFailed.value,
      ],
    );

    final showUnreadNavigation =
        !isUnreadNavigationDismissed.value &&
        oldestUnreadMessageId.value != null;

    int? reversedIndexOf(String? messageId) {
      if (messageId == null) return null;
      final chronologicalIndex = displayEntries.indexWhere(
        (group) => group.any((entry) => entry.message.id == messageId),
      );
      return chronologicalIndex < 0
          ? null
          : displayEntries.length - 1 - chronologicalIndex;
    }

    double latestAlignment() {
      final viewportHeight = timelineViewportHeight.value;
      return viewportHeight > 0
          ? (timelineBottomInset() / viewportHeight).clamp(0.0, 1.0).toDouble()
          : 0.0;
    }

    void updateStickyDateHeader(Iterable<ItemPosition> rawPositions) {
      void setStickyDateHeader(
        StickyDateHeaderState state, {
        int? activeDayTimestamp,
      }) {
        stickyDateHeaderState.value = showUnreadNavigation
            ? StickyDateHeaderState.hidden
            : state;
        stickyDayTimestamp.value = activeDayTimestamp;
      }

      final viewportHeight = timelineViewportHeight.value;
      if (viewportHeight <= 0 || displayEntries.isEmpty) {
        setStickyDateHeader(StickyDateHeaderState.hidden);
        return;
      }

      final positions = rawPositions
          .where(
            (position) =>
                position.index < displayEntries.length &&
                position.itemLeadingEdge < 1 &&
                position.itemTrailingEdge > 0,
          )
          .toList();
      if (positions.isEmpty) {
        if (!isLoadingOlder.value) {
          setStickyDateHeader(StickyDateHeaderState.hidden);
        }
        return;
      }

      final stickyTop = headerHeight.value + Grid.twelve;
      double physicalTop(ItemPosition position) =>
          viewportHeight * (1 - position.itemTrailingEdge);
      double physicalBottom(ItemPosition position) =>
          viewportHeight * (1 - position.itemLeadingEdge);

      final positionAtStickyTop = positions
          .where(
            (position) =>
                physicalTop(position) <= stickyTop &&
                physicalBottom(position) > stickyTop,
          )
          .firstOrNull;
      if (positionAtStickyTop == null) {
        if (!isLoadingOlder.value) {
          setStickyDateHeader(StickyDateHeaderState.hidden);
        }
        return;
      }

      final activeDayTimestamp =
          dayTimestampByReversedIndex[positionAtStickyTop.index];
      final activeDayStartIndex =
          dayStartByReversedIndex[positionAtStickyTop.index];
      if (activeDayTimestamp == null || activeDayStartIndex == null) {
        setStickyDateHeader(StickyDateHeaderState.hidden);
        return;
      }

      final activeHeaderPosition = positions
          .where((position) => position.index == activeDayStartIndex)
          .firstOrNull;
      final oldestVisibleIndex = positions
          .map((position) => position.index)
          .reduce((a, b) => a > b ? a : b);
      final activeHeaderHasCrossed = activeHeaderPosition != null
          ? physicalTop(activeHeaderPosition) <= stickyTop
          : activeDayStartIndex > oldestVisibleIndex;
      if (!activeHeaderHasCrossed) {
        setStickyDateHeader(StickyDateHeaderState.hidden);
        return;
      }

      double? nextHeaderTop;
      for (final position in positions) {
        if (!dayHeaderTimestampByReversedIndex.containsKey(position.index) ||
            position.index >= activeDayStartIndex) {
          continue;
        }
        final top = physicalTop(position);
        if (top <= stickyTop ||
            (nextHeaderTop != null && top >= nextHeaderTop)) {
          continue;
        }
        nextHeaderTop = top;
      }

      final rawTranslateY = nextHeaderTop == null
          ? 0.0
          : min(0.0, nextHeaderTop - stickyTop - stickyHeaderHeight.value - 5);
      final translateY = rawTranslateY
          .clamp(-(stickyHeaderHeight.value + 5), 0.0)
          .toDouble();
      setStickyDateHeader(
        StickyDateHeaderState(
          label: stickyDayLabel.value(activeDayTimestamp),
          translateY: (translateY * 2).round() / 2,
        ),
        activeDayTimestamp: activeDayTimestamp,
      );
    }

    // A thread target is placed by its thread push, even when the list
    // also positions on its root.
    void markTargetPlaced() {
      final pending = pendingTarget;
      if (pending != null && (pending.threadRootId == null || flat)) {
        pending.placed = true;
      }
    }

    void releaseInitialMessage() {
      didJumpToInitialMessage.value = true;
      initialMessageAnchor.value = null;
      markTargetPlaced();
    }

    final scrollToLatest = _useScrollToLatest(
      context,
      itemScrollController: itemScrollController,
      isAutoScrolling: isAutoScrolling,
      reversedIndexOf: reversedIndexOf,
      latestAlignment: latestAlignment,
      onStart: () {
        releaseInitialMessage();
        followsLatest.value = true;
        hasUserScrolled.value = false;
        hasUnseenLatestEntry.value = false;
      },
      onArrived: (index) {
        if (hasUserScrolled.value) return;
        isAtLatest.value = index == 0;
        isJumpToLatestVisible.value = false;
      },
    );

    Future<void> scrollToOldestUnread() async {
      final targetIndex = reversedIndexOf(oldestUnreadMessageId.value);
      if (targetIndex == null ||
          !itemScrollController.isAttached ||
          isAutoScrolling.value) {
        return;
      }
      isUnreadNavigationDismissed.value = true;
      releaseInitialMessage();
      followsLatest.value = false;
      hasUserScrolled.value = false;
      isAtLatest.value = false;
      isAutoScrolling.value = true;
      try {
        await itemScrollController.scrollTo(
          index: targetIndex,
          alignment: 0.35,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      } finally {
        isAutoScrolling.value = false;
      }
    }

    bool latestIsAtBoundary() {
      // Item 0's leading edge meets the composer; a row pulled off it stays.
      final boundary = latestAlignment();
      return itemPositionsListener.itemPositions.value.any(
        (position) =>
            position.index == 0 &&
            (position.itemLeadingEdge - boundary).abs() < 0.01,
      );
    }

    void updateJumpToLatestVisibility(
      Iterable<ItemPosition> positions, {
      double? viewportDimension,
    }) {
      final latestIsVisible = positions.any(
        (position) =>
            position.index == 0 &&
            position.itemLeadingEdge < 1 &&
            position.itemTrailingEdge > latestAlignment(),
      );
      final viewportHeight = viewportDimension ?? timelineViewportHeight.value;
      final visiblePageHeight = max(
        0.0,
        viewportHeight - headerHeight.value - timelineBottomInset(),
      );
      final hidesJumpToLatest = shouldHideChannelJumpToLatest(
        isAtLatest: latestIsAtBoundary(),
        followsLatest: followsLatest.value,
        userHasDetached: hasUserScrolled.value,
      );
      final shouldShow =
          !hidesJumpToLatest &&
          (hasUnseenLatestEntry.value ||
              !latestIsVisible ||
              distanceFromLatest.value > visiblePageHeight);
      if (isJumpToLatestVisible.value != shouldShow) {
        isJumpToLatestVisible.value = shouldShow;
      }
    }

    void realignLatestAfterLayoutChange() {
      if (latestRealignmentQueued.value ||
          isAutoScrolling.value ||
          !followsLatest.value ||
          hasUserScrolled.value) {
        return;
      }
      latestRealignmentQueued.value = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        latestRealignmentQueued.value = false;
        if (!context.mounted ||
            !itemScrollController.isAttached ||
            isAutoScrolling.value ||
            !followsLatest.value ||
            hasUserScrolled.value ||
            latestIsAtBoundary()) {
          return;
        }
        // A dock or keyboard resize is a layout correction, not a navigation
        // action. Keeping it instant avoids restarting a smooth scroll for
        // every position report while the viewport settles.
        itemScrollController.jumpTo(index: 0);
      });
    }

    useEffect(
      () {
        var disposed = false;
        void onPositionsChanged() {
          final positions = itemPositionsListener.itemPositions.value;
          if (positions.isEmpty) return;
          updateStickyDateHeader(positions);
          updateJumpToLatestVisibility(positions);
          final nextIsAtLatest = latestIsAtBoundary();
          if (showUnreadNavigation &&
              nextIsAtLatest &&
              detachedWhileUnreadShown.value) {
            isUnreadNavigationDismissed.value = true;
          }
          if (nextIsAtLatest) {
            hasUnseenLatestEntry.value = false;
            if (!isAtLatest.value) isAtLatest.value = true;
            if (isJumpToLatestVisible.value) {
              isJumpToLatestVisible.value = false;
            }
          } else if (!followsLatest.value && isAtLatest.value) {
            isAtLatest.value = false;
          }
          if (!relayHistoryReady) return;
          final oldestVisible = positions
              .map((position) => position.index)
              .reduce((a, b) => a > b ? a : b);
          final (:fills, :offerLoadEarlier) = _viewportFill(
            fits: _historyFits(positions, displayEntries, notifier),
            scrolled: hasUserScrolled.value,
            busy: boundaryFetchInFlight.value || isLoadingOlder.value,
            pages: viewportFillPages.value,
            reachedOldest: notifier.reachedOldest,
            paused: olderFetchPaused.value,
          );
          if (showLoadEarlier.value != offerLoadEarlier) {
            showLoadEarlier.value = offerLoadEarlier;
          }
          if ((!hasUserScrolled.value && !fills) ||
              oldestVisible < displayEntries.length - 3 ||
              isLoadingOlder.value ||
              navigatingOldest.value ||
              olderFetchPaused.value ||
              viewportFillPages.value >= _maxAutoOlderPages) {
            return;
          }
          if (notifier.reachedOldest) return;
          viewportFillPages.value++;
          _fetchOlderPage(
            context,
            notifier,
            isLoadingOlder,
            olderFetchPaused,
            // Re-check: a page of hidden notices adds no entry to re-run this.
            onDone: () => WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!disposed && context.mounted) onPositionsChanged();
            }),
          );
        }

        void checkAfterLayout() {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!disposed && context.mounted) onPositionsChanged();
          });
        }

        checkOlderPages.value = onPositionsChanged;
        itemPositionsListener.itemPositions.addListener(onPositionsChanged);
        composerDockHeight?.addListener(checkAfterLayout);
        checkAfterLayout();
        return () {
          disposed = true;
          itemPositionsListener.itemPositions.removeListener(
            onPositionsChanged,
          );
          composerDockHeight?.removeListener(checkAfterLayout);
        };
      },
      [
        channelId,
        displayEntries,
        itemPositionsListener,
        appBarTitleContentHeight,
        composerDockHeight,
        safeBottom,
        relayHistoryReady,
        showUnreadNavigation,
        stickyDateHeaderState,
      ],
    );

    final appInUse = isAppInUse(useAppLifecycleState());
    final readStateReady = ref.watch(
      readStateProvider.select((state) => state.isReady),
    );
    final route = ModalRoute.of(context);
    final readingActive =
        readStateReady &&
        appInUse &&
        (route?.isCurrent ?? true) &&
        ConversationPaneScope.isActiveOf(context);
    // The page's own message actions sheet leaves its rows shown, so a mark
    // unread made from it holds after it closes.
    final clearCovered = useClearsCoveredUnread(
      ref,
      active:
          readingActive ||
          (readStateReady && appInUse && isMessageActionsSheetOpen(route)),
    );
    void readVisibleRows() {
      final readState = ref.read(readStateProvider);
      final viewportHeight = timelineViewportHeight.value;
      if (!context.mounted ||
          !readState.isReady ||
          isAutoScrolling.value ||
          viewportHeight <= 0 ||
          entries.isEmpty) {
        return;
      }
      // Rows hidden under the app bar, the composer or the keyboard are not
      // read. The keyboard covers rows even when the list does not follow
      // the latest message, so this uses the whole covered height, not the
      // list's own bottom inset.
      final bottomEdge =
          (timelineBottomInset() / viewportHeight).clamp(0.0, 1.0) - 0.01;
      final top = headerYielded
          ? MediaQuery.viewPaddingOf(context).top
          : _conversationHeaderHeight(
              context,
              titleContentHeight: appBarTitleContentHeight,
            );
      final topEdge = 1 - top / viewportHeight + 0.01;
      final visible = <TimelineMessage>[];
      for (final position in itemPositionsListener.itemPositions.value) {
        if (position.index >= displayEntries.length) continue;
        final group = displayEntries.reversed.elementAt(position.index);
        if (isReadableRow(
          position,
          start: bottomEdge,
          end: topEdge,
          linked: group.any((e) => e.message.id == initialMessageId),
        )) {
          visible.addAll(group.map((entry) => entry.message));
        }
      }
      final latest = entries.last.message;
      final atBottom =
          latestIsAtBoundary() &&
          itemPositionsListener.itemPositions.value.any(
            (position) =>
                position.index == 0 && position.itemLeadingEdge >= bottomEdge,
          ) &&
          (relayHistoryReady || _showsAllUnread(ref, readState, visible));
      // Displaying a row ends its device-local unread before it is read.
      final endCatchUp = clearCovered(visible);
      final marks = _readingMarks(
        ref,
        isDm: isDm,
        loaded: allMessages,
        visible: visible,
        bottom: atBottom ? latest : null,
        onCatchUp: endCatchUp,
      );
      final notifier = ref.read(readStateProvider.notifier);
      // Reading to the bottom ends a manual "mark unread" on the channel.
      if (atBottom && readState.isForcedUnread(channelId)) {
        notifier.clearForcedUnread(channelId);
      }
      for (final mark in marks.entries) {
        notifier.markContextRead(mark.key, mark.value, fromReadingDwell: true);
      }
    }

    final dwellInputs = useMemoized(
      () => Listenable.merge([
        itemPositionsListener.itemPositions,
        composerDockHeight,
      ]),
      [itemPositionsListener, composerDockHeight],
    );
    useReadingDwell(
      positions: dwellInputs,
      active: readingActive,
      onDwell: readVisibleRows,
      keys: [
        channelId,
        readingContentKey(allMessages),
        safeBottom,
        headerYielded,
        relayHistoryReady,
        savedPage,
      ],
    );

    useEffect(() {
      stickyDayTimestamp.value = null;
      return null;
    }, [channelId]);

    // Composer size changes and keyboard metrics changes arrive in separate
    // layout passes. Preserve the latest-message anchor for both, but only
    // while the user has not deliberately left the tail.
    useEffect(() {
      composerDockHeight?.addListener(realignLatestAfterLayoutChange);
      realignLatestAfterLayoutChange();
      return () =>
          composerDockHeight?.removeListener(realignLatestAfterLayoutChange);
    }, [composerDockHeight, safeBottom]);

    useEffect(() {
      final observer = ImeMetricsSettleObserver(
        onMetricsSettled: realignLatestAfterLayoutChange,
      );
      WidgetsBinding.instance.addObserver(observer);
      return () {
        WidgetsBinding.instance.removeObserver(observer);
        observer.dispose();
      };
    }, [itemScrollController]);

    _useInitialThreadRoute(context, ref);

    // Pages and live posts move the target's index; re-place it until released.
    final target = (messageTarget, initialMessageId, initialThreadRootId);
    final initialTargetIndex = reversedIndexOf(initialMessageId);
    useEffect(() {
      final placed = initialMessageAnchor.value;
      if (initialThreadRootId != null ||
          initialTargetIndex == null ||
          (didJumpToInitialMessage.value &&
              (placed == null || placed == initialTargetIndex))) {
        return null;
      }
      final placement = ++initialMessagePlacement.value;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (placement != initialMessagePlacement.value ||
            !context.mounted ||
            !itemScrollController.isAttached ||
            (didJumpToInitialMessage.value &&
                initialMessageAnchor.value == null)) {
          return;
        }
        didJumpToInitialMessage.value = true;
        initialMessageAnchor.value = initialTargetIndex;
        followsLatest.value = false;
        hasUserScrolled.value = false;
        isAtLatest.value = false;
        itemScrollController.jumpTo(index: initialTargetIndex, alignment: 0.35);
        markTargetPlaced();
      });
      return null;
    }, [target, initialTargetIndex]);

    useEffect(() {
      final previous = previousLatestEntryId.value;
      previousLatestEntryId.value = latestEntryId;
      final entryIds = entries.map((entry) => entry.message.id).toSet();
      final newlyInsertedLocalSendIds = localSendAnimations.keys
          .where(
            (eventId) =>
                !observedLocalSendIds.value.contains(eventId) &&
                entryIds.contains(eventId),
          )
          .toList();
      observedLocalSendIds.value
        ..removeWhere((eventId) => !localSendAnimations.containsKey(eventId))
        ..addAll(newlyInsertedLocalSendIds);
      final localSendId = newlyInsertedLocalSendIds.firstOrNull;
      final latestEntryChanged =
          previous != null &&
          latestEntryId != null &&
          previous != latestEntryId;
      if (!latestEntryChanged && localSendId == null) {
        return null;
      }
      if (localSendId != null) {
        releaseInitialMessage();
        followsLatest.value = true;
        hasUserScrolled.value = false;
      }
      if (!followsLatest.value || hasUserScrolled.value) {
        hasUnseenLatestEntry.value = true;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        final awaitingTarget =
            pendingTarget?.placed == false &&
            initialThreadRootId == null &&
            localSendId == null;
        if (followsLatest.value && !hasUserScrolled.value && !awaitingTarget) {
          scrollToLatest(targetMessageId: localSendId, afterArrival: true);
          return;
        }
        final positions = itemPositionsListener.itemPositions.value;
        if (positions.isNotEmpty) {
          if (latestIsAtBoundary()) {
            hasUnseenLatestEntry.value = false;
          }
          updateJumpToLatestVisibility(positions);
        }
      });
      return null;
    }, [latestEntryId, localSendAnimations]);

    _useChannelScrollToOldest(
      context,
      notifier: notifier,
      itemScrollController: itemScrollController,
      displayCount: displayEntries.length,
      relayHistoryReady: relayHistoryReady,
      isLoadingOlder: isLoadingOlder,
      navigatingOldest: navigatingOldest,
      olderFetchPaused: olderFetchPaused,
      oldestNavigationGeneration: oldestNavigationGeneration,
      onStart: () {
        releaseInitialMessage();
        followsLatest.value = false;
        hasUserScrolled.value = true;
        isAtLatest.value = false;
        if (showUnreadNavigation) detachedWhileUnreadShown.value = true;
      },
    );

    final hiddenHistory = _useHiddenHistoryPaging(
      context: context,
      noRows: entries.isEmpty,
      relayHistoryReady: relayHistoryReady,
      loaded: allMessages,
      notifier: notifier,
      isLoadingOlder: isLoadingOlder,
      olderFetchPaused: olderFetchPaused,
    );

    if (entries.isEmpty) {
      return _emptyChannelTimeline(
        context,
        channelId: channelId,
        welcomeAgent: welcomeAgent,
        hiddenHistory: hiddenHistory,
        displayedTyping: displayedTyping,
        workingAgents: workingAgents,
        appBarTitleContentHeight: appBarTitleContentHeight,
        withTimelineInset: withTimelineInset,
      );
    }

    final channelNamesMap = ref.watch(channelIdsByNameProvider);
    final rowCache = _useRowCache(this, [channelNamesMap]);

    return Stack(
      children: [
        NotificationListener<Notification>(
          onNotification: (notification) {
            if (notification is ScrollMetricsNotification &&
                notification.depth != 0) {
              return false;
            }
            if (notification is ScrollNotification && notification.depth != 0) {
              return false;
            }
            if (notification is ScrollMetricsNotification) {
              timelineViewportHeight.value =
                  notification.metrics.viewportDimension;
              return false;
            }
            if (notification is! ScrollNotification) return false;
            dateScrollActivity.onNotification(notification);
            timelineViewportHeight.value =
                notification.metrics.viewportDimension;
            distanceFromLatest.value = max(
              0.0,
              notification.metrics.pixels -
                  notification.metrics.minScrollExtent,
            );
            updateJumpToLatestVisibility(
              itemPositionsListener.itemPositions.value,
              viewportDimension: notification.metrics.viewportDimension,
            );
            if (notification is UserScrollNotification &&
                notification.direction != ScrollDirection.idle) {
              navigatingOldest.value = false;
              releaseInitialMessage();
              oldestNavigationGeneration.value++;
              olderFetchPaused.value = false;
              viewportFillPages.value = 0;
              hasUserScrolled.value = true;
              followsLatest.value = false;
              // A drag at a clamped older edge moves no positions.
              if (notification.direction == ScrollDirection.reverse) {
                checkOlderPages.value?.call();
              }
              if (showUnreadNavigation) {
                detachedWhileUnreadShown.value = true;
              }
            } else if (notification is ScrollEndNotification &&
                hasUserScrolled.value) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!context.mounted || !latestIsAtBoundary()) return;
                hasUserScrolled.value = false;
                followsLatest.value = true;
                if (!isAtLatest.value) isAtLatest.value = true;
              });
            }
            return false;
          },
          child: KeyboardDismissOnDrag(
            child: withTimelineInset(
              (bottom) => ScrollablePositionedList.builder(
                key: const ValueKey('channel-message-list'),
                // Rows are keyed by message id; no id can equal the loader's key.
                itemKeyBuilder: (index) {
                  final chron = displayEntries.length - 1 - index;
                  return chron < 0
                      ? const ValueKey<int>(0)
                      : ValueKey<String>(
                          displayEntries[chron].first.message.id,
                        );
                },
                findItemIndex: (key) {
                  if (key == const ValueKey<int>(0)) {
                    return isLoadingOlder.value || showLoadEarlier.value
                        ? displayEntries.length
                        : null;
                  }
                  final chron = key is ValueKey<String>
                      ? slotIndexById[key.value]
                      : null;
                  return chron == null
                      ? null
                      : displayEntries.length - 1 - chron;
                },
                itemScrollController: itemScrollController,
                itemPositionsListener: itemPositionsListener,
                reverse: true,
                padding: EdgeInsets.only(
                  left: messageListHorizontalGutter,
                  right: messageListHorizontalGutter,
                  top: _conversationHeaderHeight(
                    context,
                    titleContentHeight: appBarTitleContentHeight,
                  ),
                  bottom: bottom,
                ),
                itemCount:
                    displayEntries.length +
                    (isLoadingOlder.value || showLoadEarlier.value ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index >= displayEntries.length && !isLoadingOlder.value) {
                    return _LoadEarlierButton(
                      onPressed: () {
                        showLoadEarlier.value = false;
                        viewportFillPages.value = 0;
                        _fetchOlderPage(
                          context,
                          notifier,
                          isLoadingOlder,
                          olderFetchPaused,
                        );
                      },
                    );
                  }
                  if (index >= displayEntries.length) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: Grid.xs),
                      child: Center(
                        child: BuzzLoadingIndicator(
                          size: 24,
                          semanticLabel: 'Loading older messages',
                        ),
                      ),
                    );
                  }

                  // Reversed list: index 0 = newest (bottom of screen).
                  final chronIdx = displayEntries.length - 1 - index;
                  final entryGroup = displayEntries[chronIdx];
                  final entry = entryGroup.first;
                  final message = entry.message;

                  // Day boundary for all messages, against the change that
                  // dates the previous group (see the day index above).
                  final (:showDayDivider, :showAuthor, :showAvatar, :endsDay) =
                      _rowDisplayFlags(displayEntries, chronIdx);
                  final joinsTyping = index == 0 && typingRow.joined;
                  final animate = isRecentLocalMessageSendAnimation(
                    localSendAnimations,
                    message.id,
                  );
                  final isHandoff = isRecentAgentReplyHandoff(
                    handoff.messageIds,
                    message.id,
                  );
                  final inputs = _rowInputs(entryGroup, [
                    chronIdx == 0,
                    index == 0,
                    showDayDivider,
                    showAuthor,
                    showAvatar && !joinsTyping,
                    endsDay,
                    animate,
                    isHandoff,
                    threadWorking[message.id.toLowerCase()],
                    if (index == 0) ...[displayedTyping, workingAgents],
                  ]);
                  if (rowCache.reuse(message, inputs) case final row?) {
                    return row;
                  }
                  final row = LocalMessageSendTransition(
                    messageId: message.id,
                    channelId: channelId,
                    key: ValueKey('channel-message-send-${message.id}'),
                    animate: animate,
                    startOffsetFactor: showAuthor
                        ? localMessageSendTransitionAvatarStartOffset
                        : localMessageSendTransitionStartOffset,
                    child: Padding(
                      key: ValueKey('channel-message-group-${message.id}'),
                      padding: EdgeInsets.only(
                        bottom: index == 0 ? Grid.xs : 0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (chronIdx == 0 &&
                              notifier.reachedOldest &&
                              welcomeAgent != null)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: Grid.md,
                                bottom: Grid.md,
                              ),
                              child: BestieWelcome(agent: welcomeAgent!),
                            ),
                          if (showDayDivider)
                            DayDivider(
                              label: formatDayHeading(message.createdAt),
                              dayTimestamp: message.createdAt,
                              stickyDayTimestamp: stickyDayTimestamp,
                              scrollVisible: dateScrollActivity,
                            ),
                          if (message.isSystem)
                            _SystemMessageRow(
                              message: message,
                              startsDay: showDayDivider,
                              endsDay: endsDay,
                              groupedMessages: entryGroup.length > 1
                                  ? entryGroup
                                        .map((entry) => entry.message)
                                        .toList()
                                  : null,
                              channelId: channelId,
                              currentPubkey: currentPubkey,
                              huddleEndedAt: entry.huddleEndedAt,
                              isMember: isMember,
                              isArchived: isArchived,
                            )
                          else ...[
                            _MessageBubble(
                              message: message,
                              startsDay: showDayDivider,
                              endsDay: endsDay,
                              showAuthor: showAuthor,
                              typingHandoff: isHandoff,
                              showAvatar: showAvatar && !joinsTyping,
                              hasReplies: entry.summary != null,
                              replyFooter:
                                  entry.summary == null &&
                                      !threadWorking.containsKey(
                                        message.id.toLowerCase(),
                                      )
                                  ? null
                                  : _ThreadSummaryRow(
                                      summary: entry.summary,
                                      working:
                                          threadWorking[message.id
                                              .toLowerCase()] ??
                                          const [],
                                      message: message,
                                      readAllMessages: readAllMessages,
                                      channelId: channelId,
                                      currentPubkey: currentPubkey,
                                      isMember: isMember,
                                      isArchived: isArchived,
                                    ),
                              channelNames: channelNamesMap,
                              currentChannelId: channelId,
                              currentPubkey: currentPubkey,
                              readAllMessages: readAllMessages,
                              isMember: isMember,
                              isArchived: isArchived,
                              composerFocusNode: composerFocusNode,
                              restoreComposerFocus: restoreComposerFocus,
                            ),
                          ],
                          if (index == 0) ?typingRow.row,
                        ],
                      ),
                    ),
                  );
                  return rowCache.keep(message, inputs, row);
                },
              ),
            ),
          ),
        ),
        if (showUnreadNavigation)
          Positioned(
            left: 0,
            right: 0,
            top:
                _conversationHeaderHeight(
                  context,
                  titleContentHeight: appBarTitleContentHeight,
                ) +
                Grid.xs,
            child: Center(
              child: _JumpToOldestUnreadButton(onPressed: scrollToOldestUnread),
            ),
          )
        else
          withTimelineInset(
            (bottom) => Positioned(
              left: 0,
              right: 0,
              bottom: bottom + Grid.xs,
              child: Center(
                child: JumpToLatestSwitcher(
                  id: 'channel',
                  visible: isJumpToLatestVisible.value,
                  onPressed: scrollToLatest,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
