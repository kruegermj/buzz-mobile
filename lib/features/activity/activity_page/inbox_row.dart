part of '../activity_page.dart';

const _inboxReminderPreviewLength = 100;

/// One conversation row, matching desktop's inbox item hierarchy:
/// avatar | sender + time | contextual label | preview.
///
/// Swiping left reveals the row's read-state action. Opening remains a tap or
/// long-press action, so the swipe has one clear, easily recoverable outcome.
const _inboxRowPadding = EdgeInsets.symmetric(
  horizontal: Grid.gutter,
  vertical: Grid.twelve,
);

class _InboxRow extends HookConsumerWidget {
  final InboxItem item;
  final DateTime today;
  final Channel? channel;
  final String? currentPubkey;
  final bool isDone;
  final VoidCallback onTap;
  final VoidCallback onMarkRead;
  final VoidCallback onMarkUnread;

  const _InboxRow({
    super.key,
    required this.item,
    required this.today,
    required this.channel,
    required this.currentPubkey,
    required this.isDone,
    required this.onTap,
    required this.onMarkRead,
    required this.onMarkUnread,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      item.latestActivityAt * 1000,
    );
    // Day headings supply the date. Broader groups and older unreads
    // still need a date on each row.
    final timeOnly =
        isDone &&
        date.isAfter(
          DateTime(today.year, today.month, today.day - 7, 23, 59, 59),
        );
    final senderPubkey = item.item.pubkey.toLowerCase();
    final mentionPubkeys = mentionedPubkeysFromTags(item.item.tags);
    // Identity links name their own keys: resolve those for display only.
    // Resolve links in both visible preview lines.
    final linkedPubkeys = useMemoized(
      () => messagePreviewIdentityKeys(item.item.displayContent, maxLines: 2),
      [item.item.displayContent],
    );
    final relevantPubkeys = {senderPubkey, ...mentionPubkeys, ...linkedPubkeys};
    final profiles = <String, UserProfile?>{
      for (final pubkey in relevantPubkeys)
        pubkey: ref.watch(userCacheProvider.select((cache) => cache[pubkey])),
    };
    final profile = profiles[senderPubkey];
    // The shared label contract: blank cached names (empty or whitespace-only
    // are relay-valid) fall back to the compact npub, never a blank sender.
    // Rows compare names within their own channel, like the channel itself.
    final channelId = channel?.id ?? item.item.channelId;
    final Map<String, String> contextualLabels;
    if (channelId == null) {
      // No channel: the row's own identities are the comparison context.
      final names = watchIdentityNames(ref, relevantPubkeys);
      requestLinkedProfiles(ref, linkedPubkeys);
      contextualLabels = identityLabels(names, {
        senderPubkey,
        ...mentionPubkeys,
      }, linkedPubkeys);
    } else {
      contextualLabels = watchChannelIdentityLabels(ref, channelId, {
        senderPubkey,
        ...mentionPubkeys,
      }, linkedPubkeys: linkedPubkeys);
    }
    final senderLabel =
        contextualLabels[senderPubkey] ??
        profile?.label ??
        shortPubkey(item.item.pubkey);
    final profileMentionNames = {
      for (final pubkey in mentionPubkeys)
        if (profiles[pubkey]?.displayName?.trim().isNotEmpty == true)
          pubkey: profiles[pubkey]!.displayName!.trim(),
    };
    final knownAgentPubkeys = channel == null
        ? ref.watch(knownAgentPubkeysProvider)
        : ref.watch(agentMentionPubkeysProvider(channel!.id));
    final isAgent =
        knownAgentPubkeys.contains(senderPubkey) ||
        profile?.ownerPubkey != null;
    final agentMentionPubkeys = agentPubkeysWithProfileOwners(
      knownAgentPubkeys: knownAgentPubkeys,
      profileOwnedAgentPubkeys: [
        for (final pubkey in {...mentionPubkeys, ...linkedPubkeys})
          if (profiles[pubkey]?.ownerPubkey != null) pubkey,
      ],
    );
    final mentionNames = mentionNamesWithDirectoryLabels(
      mentionPubkeys: mentionPubkeys,
      profileMentionNames: profileMentionNames,
      directoryDisplayNames: ref.watch(agentDirectoryDisplayNamesProvider),
      agentMentionPubkeys: agentMentionPubkeys,
    );

    final isDm = channel?.isDm == true || item.conversationId.startsWith('dm:');
    final channelName = channel != null && !isDm
        ? (channel!.name.isNotEmpty ? channel!.name : null)
        : null;
    final label = inboxTypeLabel(
      item,
      channelName: channelName,
      isDm: isDm,
      senderLabel: senderLabel,
    );

    final mutedColor = context.colors.onSurfaceVariant;
    final labelColor = item.isActionRequired && !isDone
        ? context.colors.tertiary
        : mutedColor;

    return InboxReadSwipe(
      id: 'inbox-swipe-read-${item.id}',
      isRead: isDone,
      onAction: isDone ? onMarkUnread : onMarkRead,
      backgroundKey: ValueKey('inbox-swipe-background-${item.id}'),
      child: Material(
        color: context.colors.surface,
        child: InkWell(
          key: ValueKey('inbox-row-${item.id}'),
          onTap: onTap,
          onLongPress: () => _showRowActions(context, ref),
          child: Padding(
            padding: _inboxRowPadding,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _ActivityAvatarBadge(
                  item: item,
                  isDm: isDm,
                  isAgent: isAgent,
                  child: _RowAvatar(
                    pubkey: item.item.pubkey,
                    profile: profile,
                    isAgent: isAgent,
                  ),
                ),
                const SizedBox(width: Grid.xs),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Keep the destination clear of the timestamp.
                      Row(
                        children: [
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, bounds) => Row(
                                children: [
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: bounds.maxWidth * .6,
                                    ),
                                    child: Text(
                                      senderLabel,
                                      key: ValueKey(
                                        'activity-author-${item.id}',
                                      ),
                                      style: activityUsernameTextStyle.copyWith(
                                        color: context.colors.onSurface,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: Grid.xxs),
                                  Flexible(
                                    child: Container(
                                      key: ValueKey(
                                        'activity-destination-${item.id}',
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: Grid.half + Grid.quarter,
                                        vertical: Grid.quarter / 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: context
                                            .colors
                                            .surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(
                                          Grid.half,
                                        ),
                                      ),
                                      child: Text(
                                        isDm
                                            ? 'DM'
                                            : label.channelLabel ?? label.text,
                                        semanticsLabel: [
                                          label.text,
                                          ?label.channelLabel,
                                        ].join(' '),
                                        style: activityContextTextStyle
                                            .copyWith(color: labelColor),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: Grid.twelve),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.sizeOf(context).width * .32,
                            ),
                            child: Text(
                              _inboxTimestamp(
                                item.latestActivityAt,
                                timeOnly ? date : today,
                              ),
                              key: ValueKey('activity-timestamp-${item.id}'),
                              style: activityTimestampTextStyle.copyWith(
                                color: mutedColor,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: Grid.quarter),
                      // Message preview.
                      MessagePreview(
                        plainReferences: true,
                        content: item.item.displayContent,
                        mentionNames: mentionNames,
                        mentionLabels: contextualLabels,
                        agentMentionPubkeys: agentMentionPubkeys,
                        tags: item.item.tags,
                        maxLines: 2,
                        baseStyle: chatBodyTextStyle.copyWith(
                          color: mutedColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Messages, not other inbox activity, can start a Solo chat.
  bool get _canStartSoloChat =>
      item.item.channelId != null &&
      item.item.content.trim().isNotEmpty &&
      const {
        EventKind.streamMessage,
        EventKind.streamMessageV2,
        EventKind.forumPost,
        EventKind.forumComment,
      }.contains(item.item.kind);

  /// Thread root that Follow acts on: the conversation's root for thread
  /// rows, the message itself for top-level rows (matching the message
  /// actions sheet). A Solo chat is continuous at its top level, so only a
  /// row already in one of its threads offers Follow, and grouped DM
  /// conversations have no single thread, so they don't.
  String? get _followRootId {
    if (item.conversationId.startsWith('dm:')) return null;
    if ((channel?.isSolo ?? false) && item.threadRootId == null) return null;
    return item.conversationId;
  }

  void _showRowActions(BuildContext context, WidgetRef ref) {
    final followRootId = _followRootId;
    final following =
        followRootId != null &&
        ref.read(threadFollowsProvider).isFollowing(followRootId);
    final reminderChannelId = item.item.channelId;
    final canRemind =
        reminderChannelId != null && ref.read(reminderServiceProvider) != null;

    showBuzzModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Grid.gutter,
              0,
              Grid.gutter,
              Grid.xs,
            ),
            child: IconTheme.merge(
              data: const IconThemeData(size: 18),
              child: SheetActionSection(
                children: [
                  ListTile(
                    leading: AppListRowIcon(
                      isDone ? BuzzIcons.mail : BuzzIcons.mailOpen,
                    ),
                    title: Text(isDone ? 'Mark unread' : 'Mark as read'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      isDone ? onMarkUnread() : onMarkRead();
                    },
                  ),
                  if (followRootId != null)
                    ListTile(
                      leading: AppListRowIcon(
                        following ? BuzzIcons.bellOff : BuzzIcons.bellRing,
                      ),
                      title: Text(
                        following ? 'Unfollow thread' : 'Follow thread',
                      ),
                      onTap: () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        Navigator.of(sheetContext).pop();
                        final notifier = ref.read(
                          threadFollowsProvider.notifier,
                        );
                        final channelId = item.item.channelId;
                        if (channelId == null) return;
                        final saved = await (following
                            ? notifier.unfollowThread(channelId, followRootId)
                            : notifier.followThread(channelId, followRootId));
                        if (!saved) {
                          messenger?.showFeedbackSnackBar(
                            SnackBar(content: Text(notifier.failureMessage)),
                            kind: ToastKind.error,
                          );
                        }
                      },
                    ),
                  if (canRemind)
                    ListTile(
                      leading: const AppListRowIcon(BuzzIcons.clock),
                      title: const Text('Remind me'),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(
                          _remindMe(context, ref, channelId: reminderChannelId),
                        );
                      },
                    ),
                  ListTile(
                    leading: const AppListRowIcon(BuzzIcons.externalLink),
                    title: const Text('Open conversation'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onTap();
                    },
                  ),
                  if (_canStartSoloChat)
                    ListTile(
                      leading: const AppListRowIcon(BuzzIcons.messageCircle),
                      title: const Text('Start Solo chat'),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        final message = item.item;
                        unawaited(
                          openSoloChatFromMessage(
                            context,
                            ref,
                            channel: channel,
                            channelId: message.channelId!,
                            messageId: message.id,
                            threadRootId: parseThreadReference(
                              message.tags,
                            ).rootId,
                            content: message.content,
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the reminder sheet for the row's message. An existing pending
  /// reminder for that message is rescheduled rather than duplicated, so the
  /// reminder list must be loaded first (it otherwise loads only with the
  /// Reminders filter).
  Future<void> _remindMe(
    BuildContext context,
    WidgetRef ref, {
    required String channelId,
  }) async {
    final List<Reminder> reminders;
    try {
      reminders = await ref.read(remindersProvider.future);
    } catch (error) {
      debugPrint('[Inbox] loading reminders failed: $error');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showFeedbackSnackBar(
        const SnackBar(content: Text('Couldn’t load reminders. Try again.')),
        kind: ToastKind.error,
      );
      return;
    }
    if (!context.mounted) return;
    final existing = reminders
        .where(
          (reminder) =>
              reminder.status == 'pending' &&
              reminder.target?.eventId == item.item.id,
        )
        .firstOrNull;
    showRemindMeLaterSheet(
      context: context,
      ref: ref,
      target: ReminderTarget(
        eventId: item.item.id,
        channelId: channelId,
        preview: item.item.displayContent.characters
            .take(_inboxReminderPreviewLength)
            .toString(),
        authorPubkey: item.item.pubkey,
      ),
      existing: existing == null
          ? null
          : (
              dTag: existing.id,
              note: existing.note,
              // Only a labeled record re-reads its head: an unlabeled one
              // reschedules exactly as before labels existed.
              currentLabel: existing.label == null
                  ? null
                  : () => ref
                        .read(remindersProvider.notifier)
                        .currentLabel(existing.id),
            ),
      onSaved: () => unawaited(ref.read(remindersProvider.notifier).refresh()),
    );
  }
}

class _RowAvatar extends StatelessWidget {
  final String pubkey;
  final UserProfile? profile;
  final bool isAgent;

  const _RowAvatar({
    required this.pubkey,
    required this.profile,
    required this.isAgent,
  });

  @override
  Widget build(BuildContext context) {
    final initial =
        profile?.initial ?? (pubkey.isNotEmpty ? pubkey[0].toUpperCase() : '?');
    return AvatarImage(
      imageUrl: profile?.avatarUrl,
      radius: activityAvatarSize / 2,
      notificationSender: pubkey,
      backgroundColor: context.controlSurface,
      fallback: Text(
        initial,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: context.colors.onPrimaryContainer,
        ),
      ),
      isAgent: isAgent,
    );
  }
}

Widget _threadSpool(BuildContext context, double size) => SvgPicture.asset(
  'ios/Runner/Assets.xcassets/thread-spool.imageset/icon.svg',
  width: size,
  height: size,
  colorFilter: ColorFilter.mode(context.colors.onSurface, BlendMode.srcIn),
);

class _ActivityAvatarBadge extends StatelessWidget {
  const _ActivityAvatarBadge({
    required this.item,
    required this.isDm,
    required this.isAgent,
    required this.child,
  });
  final InboxItem item;
  final bool isDm;
  final bool isAgent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shape = avatarShape(isAgent: isAgent);
    final color = context.colors.onSurface;
    Widget bubble(String asset) => Center(
      child: SvgPicture.asset(
        asset,
        width: activityBadgeIconSize,
        height: activityBadgeIconSize,
        colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      ),
    );
    Widget glyph(IconData data) =>
        Icon(data, size: activityBadgeIconSize, color: color);
    final icon = switch (item.item.category) {
      _ when isDm => glyph(BuzzIcons.messageCircle),
      'mention' => glyph(BuzzIcons.atSign),
      'solo' => bubble('assets/images/tabler-message-circle-spark.svg'),
      _ when item.threadRootId != null => Center(
        child: _threadSpool(context, activityBadgeIconSize),
      ),
      _ => glyph(BuzzIcons.bot),
    };
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          end: -Grid.xxs - activityBadgeGap,
          bottom: -Grid.xxs - activityBadgeGap,
          child: ExcludeSemantics(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: shape,
                color: context.colors.surface,
              ),
              child: Padding(
                padding: const EdgeInsets.all(activityBadgeGap),
                child: Container(
                  key: ValueKey('activity-badge-${item.id}'),
                  width: activityBadgeSize,
                  height: activityBadgeSize,
                  decoration: ShapeDecoration(
                    shape: shape,
                    color: context.colors.surfaceContainerHighest,
                  ),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
