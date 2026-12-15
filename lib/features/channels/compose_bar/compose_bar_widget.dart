part of '../compose_bar.dart';

class ComposeBar extends HookConsumerWidget {
  final Widget? aboveComposer;
  final VoidCallback? removeEmptyEdit;
  final String? queuedEditText;
  final List<dynamic> queuedBindings;
  final ValueChanged<List<Map<String, dynamic>>>? onQueuedBindingsChanged;
  final ValueChanged<String>? onQueuedEditChanged;
  final String channelId;
  final String channelName;
  final String? hintText;
  final ComposeBarOnSend onSend;
  final ComposeBarOnQueueText? onQueueText;
  final String? soloDestination;
  final Future<void> Function()? onMissingRecipient;

  /// Temporarily freezes composition while its destination is being changed.
  final bool interactionLocked;

  /// Intended recipients before a new Solo channel exists. Suppresses typing
  /// and membership writes; other mentions are references until creation.
  final List<ChannelMember>? draftMembers;

  /// Reports whether a send or upload is in flight.
  final ValueChanged<bool>? onSendingChanged;

  /// Lets a parent prepare its layout before the editor requests focus.
  final VoidCallback? onFocusRequested;

  /// Parent-owned if set; otherwise internally created and disposed.
  final FocusNode? focusNode;

  /// Opens the composer when its conversation is presented for a reply.
  final bool focusOnOpen;

  /// Receives a restorer which becomes a no-op after replacement/unmount.
  final ValueChanged<VoidCallback>? onFocusRestorerChanged;

  /// Optional thread IDs for thread-scoped typing indicators.
  final String? threadHeadId;
  final String? rootId;

  /// The conversation's displayed messages, oldest first; prefills the agents
  /// the viewer's latest one notified. Null turns the prefill off.
  final List<TimelineMessage>? prefillScopeMessages;

  /// Whether [prefillScopeMessages] are the whole level headed by
  /// [threadHeadId]: the head and every direct reply to it, not replies nested
  /// further down. Before the viewer writes there, a level that only one of
  /// the viewer's own agents has written in prefills that agent.
  final bool prefillWholeLevel;

  /// The draft's text style. Null uses [chatBodyTextStyle], which matches chat
  /// bubbles; Forum passes [messageBodyTextStyle] to match its published posts.
  final TextStyle? textStyle;
  const ComposeBar({
    super.key,
    required this.channelId,
    this.queuedEditText,
    this.queuedBindings = const [],
    this.onQueuedBindingsChanged,
    this.onQueuedEditChanged,
    this.aboveComposer,
    this.removeEmptyEdit,
    this.interactionLocked = false,
    this.channelName = '',
    this.hintText,
    this.draftMembers,
    this.onSendingChanged,
    this.threadHeadId,
    this.rootId,
    this.focusNode,
    this.onFocusRestorerChanged,
    this.focusOnOpen = false,
    this.onFocusRequested,
    this.prefillScopeMessages,
    this.prefillWholeLevel = false,
    this.textStyle,
    required this.onSend,
    this.onQueueText,
    this.soloDestination,
    this.onMissingRecipient,
  });
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sendSurfaceKey = useMemoized(GlobalKey.new);
    final controller = useMemoized(_MarkdownEditingController.new);
    useEffect(() => controller.dispose, [controller]);
    final draftKey = _composeEditorKey(channelId, threadHeadId, queuedEditText);
    final draftRevision = useRef(0);
    final draftIdentity = _composerDraftIdentity(ref);
    final isComposerExpanded = useState(queuedEditText != null);
    final androidImeTransitionStarted = useState(
      defaultTargetPlatform != TargetPlatform.android,
    );
    final androidImeFallbackTimer = useRef<Timer?>(null);
    final ownedFocusNode = useFocusNode();
    final focusNode = this.focusNode ?? ownedFocusNode;
    final stylusHandwriting = useMemoized(
      () => StylusHandwritingCutoff(controller, focusNode),
      [controller, focusNode],
    );
    useEffect(() => stylusHandwriting.dispose, [stylusHandwriting]);
    useEffect(
      () => () {
        androidImeFallbackTimer.value?.cancel();
        // A replacement route may already own the keyboard.
        if (focusNode.hasFocus) _dismissComposerKeyboard(focusNode);
      },
      [focusNode],
    );
    final isEmojiPickerOpen = useState(false);
    final inputTool = useState<_InputTool?>(null);
    useEffect(() {
      inputTool.value = null;
      isEmojiPickerOpen.value = false;
      return null;
    }, [draftIdentity, draftKey]);
    final attachmentSurface = useState(_AttachmentSurface.closed);
    final iosAttachmentPopover = useMemoized(
      _IOSAttachmentPopoverController.new,
    );
    useEffect(
      () =>
          () => unawaited(iosAttachmentPopover.dispose()),
      [iosAttachmentPopover],
    );
    final isSending = useState(false);
    final uploadError = useState<String?>(null);
    final uploadingCount = useState(0);
    final uploadProgress = useState(0.0);
    final preparingAttachments = useState(0);
    final attachments = _useDraftAttachments(
      ref,
      draftKey,
      draftIdentity,
      preparingAttachments,
      uploadError,
      queuedEdit: queuedEditText != null,
    );
    final lockedNow = useRef(interactionLocked);
    lockedNow.value = interactionLocked;
    bool rejectsAttachment() =>
        !attachments.current ||
        draftMembers != null &&
            (isSending.value || uploadingCount.value > 0 || lockedNow.value);
    Future<T> prepare<T>(Future<T> Function() action) =>
        _prepareComposerAttachment(context, preparingAttachments, action);
    final sending =
        isSending.value ||
        uploadingCount.value > 0 ||
        (draftMembers != null && preparingAttachments.value > 0);
    _useComposerBusy(
      isSending: isSending,
      uploadingCount: uploadingCount,
      preparingAttachments: preparingAttachments,
      isDraft: draftMembers != null,
      onChanged: onSendingChanged,
    );
    final uploadGeneration = useRef(0);
    final activeUploadCancellation = useRef<UploadCancellationToken?>(null);
    final voiceNote = _useComposerVoiceNote(
      controller: controller,
      inputTool: inputTool,
      scope: '$draftIdentity:$draftKey',
      draftKey: draftKey,
      context: context,
      ref: ref,
      focusNode: focusNode,
      isComposerExpanded: isComposerExpanded,
      attachmentSurface: attachmentSurface,
      uploadError: uploadError,
      draftRevision: draftRevision,
      attachments: attachments,
    );
    usePinPopGuard(
      context,
      () => attachments.holdsWork || uploadingCount.value > 0,
      lostWhenCovered: () => voiceNote.isPreparing || voiceNote.isRecording,
    );
    final voiceNoteRef = useRef(voiceNote)..value = voiceNote;
    final mentions = useListenableSelector(
      controller,
      () => controller.mentions,
    );
    final prefillText = useRef<String?>(null);
    final outbox = _useComposeDraftLifecycle(
      queuedEditText: queuedEditText,
      queuedBindings: queuedBindings,
      onQueuedBindingsChanged: onQueuedBindingsChanged,
      onQueuedEditChanged: onQueuedEditChanged,
      focusNode: focusNode,
      context: context,
      voiceNote: voiceNoteRef,
      prefillText: prefillText,
      ref: ref,
      controller: controller,
      draftKey: draftKey,
      channelId: channelId,
      threadHeadId: threadHeadId,
      draftIdentity: draftIdentity,
      draftRevision: draftRevision,
      attachments: attachments,
      uploadGeneration: uploadGeneration,
      activeUploadCancellation: activeUploadCancellation,
      uploadingCount: uploadingCount,
      isSending: isSending,
      attachmentSurface: attachmentSurface,
      uploadError: uploadError,
      iosAttachmentPopover: iosAttachmentPopover,
      onDraftIdentityChanged: voiceNote.onDraftIdentityChanged,
    );
    final clipboardHasImage = useState(false);
    final customEmoji = ref.watch(customEmojiListProvider);
    final reducedMotion = _useComposerReducedMotion(context);
    final composerExpansionController = useAnimationController(
      initialValue: 0,
      upperBound: 1.05,
    );

    void collapseComposer() {
      if (!isComposerExpanded.value || inputTool.value != null) return;
      isComposerExpanded.value = false;
    }

    _useCollapseWhenUnfocused(focusNode, isEmojiPickerOpen, collapseComposer);
    _useComposerKeyboardMetrics(
      context: context,
      focusNode: focusNode,
      voiceNote: voiceNote,
      androidImeFallbackTimer: androidImeFallbackTimer,
      androidImeTransitionStarted: androidImeTransitionStarted,
      collapseComposer: collapseComposer,
      attachmentSurface: attachmentSurface,
      expanded: isComposerExpanded,
      keepKeyboardSpace: () =>
          inputTool.value != null || isEmojiPickerOpen.value,
    );
    final resolvedHint = hintText ?? 'Message';
    _useComposerExpansionMotion(
      controller: composerExpansionController,
      isExpanded: isComposerExpanded,
      androidImeTransitionStarted: androidImeTransitionStarted,
      reducedMotion: reducedMotion,
    );
    _useComposerClipboardImage(
      context: context,
      ref: ref,
      focusNode: focusNode,
      clipboardHasImage: clipboardHasImage,
    );

    // Channel autocomplete state ----------------------------------------------
    final emojiQuery = useState<String?>(null);
    final channelQuery = useState<String?>(null);
    final channelStartIdx = useState(-1);
    final channelIdsByName = ref.watch(channelIdsByNameProvider);
    _useComposerChannelNames(controller, channelIdsByName);

    final membersAsync = draftMembers == null
        ? ref.watch(channelMembersProvider(channelId))
        : AsyncData(draftMembers!);
    final sessionStatus = ref.watch(relaySessionProvider).status;
    final cachedMembers = _watchCachedChannelMembers(ref, channelId);
    final currentPubkey = ref.watch(currentPubkeyProvider);
    final userCache = ref.watch(userCacheProvider);
    final offerOwnedAgents = _watchOfferOwnedAgents(ref, channelId);

    // Preload profiles for channel members, mentionable agents, and their
    // owners so @mention suggestions show names ("managed by …" included).
    final relayAgents = ref.watch(agentDirectoryProvider).asData?.value;
    final agentOwners = ref.watch(agentOwnersProvider).asData?.value;
    final ownedAgents = ref.watch(ownedAgentDirectoryProvider).asData?.value;
    List<MentionCandidate> memberMentionCandidates() => _typedMemberCandidates(
      membersAsync: membersAsync,
      sessionStatus: sessionStatus,
      cachedMembers: cachedMembers,
      userCache: userCache,
      agentOwners: agentOwners,
    );

    final memberMentions = _useMemberMentions(memberMentionCandidates, [
      membersAsync.asData?.value,
      sessionStatus,
      cachedMembers,
      userCache,
      agentOwners,
    ]);

    _useMentionChipQualifiers(
      ref: ref,
      controller: controller,
      roster: channelMembersForAutocomplete(
        membersAsync: membersAsync,
        sessionStatus: sessionStatus,
        cachedMembers: cachedMembers,
      ),
      userCache: userCache,
      agentOwners: agentOwners,
    );
    // Bindings migrated from a label-keyed draft give way to longer member
    // names as the roster arrives, and are ordinary once it has loaded.
    final hasLegacyMentions = mentions.any((mention) => mention.legacy);
    final membersLoaded = membersAsync.hasValue;
    useEffect(
      () {
        if (!hasLegacyMentions) return null;
        // After the frame: the change is saved, which a build must not do.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          controller.settleLegacyMentions(
            memberMentions,
            complete: membersLoaded,
          );
        });
        return null;
      },
      [
        controller,
        hasLegacyMentions,
        membersLoaded,
        membersAsync.asData?.value,
        cachedMembers,
        userCache,
      ],
    );
    useEffect(
      () {
        final memberList = channelMembersForAutocomplete(
          membersAsync: membersAsync,
          sessionStatus: sessionStatus,
          cachedMembers: cachedMembers,
        );
        final pubkeys = [
          ...memberList.map((m) => m.pubkey),
          for (final m in controller.bindings)
            if (m.candidate.requiresRevalidation) m.candidate.pubkey,
          ...?relayAgents?.map((a) => a.pubkey),
          ...?agentOwners?.values,
        ];
        if (pubkeys.isNotEmpty) {
          ref.read(userCacheProvider.notifier).preload(pubkeys);
        }
        return null;
      },
      [
        draftIdentity,
        draftKey,
        membersAsync.asData?.value.length,
        cachedMembers.length,
        relayAgents?.length,
        agentOwners?.length,
      ],
    );

    // Typing indicator broadcast — throttled to one event per 3 seconds.
    final lastTypingSentMs = useRef(0);
    final isModifyingText = useRef(false);
    final lastObservedEditingValue = useRef(controller.value);

    _usePlatformUndoBindings(controller, focusNode);
    // The `@` chooser: query, rows and chip insertion, shared with the
    // message edit sheet.
    final mentionChooser = _useMentionChooser(
      ref,
      channelId: channelId,
      controller: controller,
      focusNode: focusNode,
      isModifyingText: isModifyingText,
      viewer: currentPubkey,
    );

    _useAgentMentionPrefill(
      ref: ref,
      channelId: channelId,
      scopeMessages: prefillScopeMessages,
      threadHeadId: prefillWholeLevel ? threadHeadId : null,
      draftKey: draftKey,
      controller: controller,
      prefillText: prefillText,
      isModifyingText: isModifyingText,
      hasAttachments: attachments.hasMedia,
    );

    // Detect @mention query and broadcast typing on text / selection change.
    useEffect(() {
      lastObservedEditingValue.value = controller.value;
      void listener() {
        final editingValue = controller.value;
        final previousValue = lastObservedEditingValue.value;
        // A notify without an edit, such as new channel names, must not
        // reopen a query the user dismissed.
        if (editingValue == previousValue) return;
        lastObservedEditingValue.value = editingValue;
        emojiQuery.value = _emojiQuery(editingValue);
        if (isModifyingText.value) return;
        final text = editingValue.text;
        final sel = editingValue.selection;
        final textChanged = text != previousValue.text;

        // Broadcast typing indicator (throttled).
        if (draftMembers == null && textChanged && text.isNotEmpty) {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastTypingSentMs.value > _typingThrottleMs) {
            lastTypingSentMs.value = now;
            _sendTypingIndicator(
              ref,
              channelId: channelId,
              threadHeadId: threadHeadId,
              rootId: rootId,
            );
          }
        }

        // Channel autocomplete detection — only when no @mention is active.
        if (mentionChooser.track(previousValue, editingValue) ||
            !sel.isValid ||
            !sel.isCollapsed ||
            sel.baseOffset < 1) {
          channelQuery.value = null;
          return;
        }
        final cursor = sel.baseOffset;
        final hashPos = findTrigger(text, cursor, '#');
        if (hashPos != null) {
          channelQuery.value = text
              .substring(hashPos + 1, cursor)
              .toLowerCase();
          channelStartIdx.value = hashPos;
        } else {
          channelQuery.value = null;
        }
      }

      controller.addListener(listener);
      return () => controller.removeListener(listener);
    }, [controller]);

    final mentionRows = mentionChooser.rows;
    final suggestions = mentionRows.rows;

    final channelSuggestions = _watchChannelSuggestions(
      ref,
      channelQuery.value,
    );

    // Load the catalog on the first colon query, then keep it so the next
    // token reuses the index instead of rebuilding it.
    final emojiIndexWanted = useRef(false);
    if (emojiQuery.value != null) emojiIndexWanted.value = true;
    final dataset = emojiIndexWanted.value
        ? ref.watch(emojiDatasetOrEmptyProvider)
        : null;
    final emojiIndex = useMemoized(
      () => dataset == null
          ? null
          : ShortcodeIndex<_EmojiChoice>([
              for (final entry in customEmoji)
                (
                  code: entry.shortcode,
                  text: ':${entry.shortcode}:',
                  url: entry.url,
                ),
              for (final entry in dataset.all)
                if (entry.skinIndex == 0)
                  (code: entry.id, text: entry.native, url: null),
            ], (entry) => entry.code),
      [dataset, customEmoji],
    );
    final emojiSuggestions = useMemoized(() {
      final query = emojiQuery.value;
      if (query == null || emojiIndex == null) return const <_EmojiChoice>[];
      return emojiIndex.rank(query, limit: _emojiSuggestionLimit);
    }, [emojiQuery.value, emojiIndex]);

    void selectEmoji(_EmojiChoice choice) =>
        _selectComposerEmoji(controller, focusNode, emojiQuery, choice);

    void insertChannel(Channel channel) => _insertChannelSuggestion(
      controller,
      focusNode,
      channelStartIdx.value,
      isModifyingText,
      channelQuery,
      inputTool,
      channel,
    );

    // A picked row returns the composer to the keyboard, as a channel does.
    void insertMention(MentionCandidate candidate) {
      mentionChooser.insert(candidate);
      inputTool.value = null;
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    }

    void insertEmoji(String emoji) => _insertComposerEmoji(
      controller,
      focusNode,
      emoji,
      restoreFocus: !isEmojiPickerOpen.value,
    );

    void clearComposer() {
      draftRevision.value += 1;
      controller.replaceDraft(TextEditingValue.empty, mentions: const []);
      attachments.value = [];
      mentionChooser.close();
      channelQuery.value = null;
      attachmentSurface.value = _AttachmentSurface.closed;
      uploadError.value = null;
      focusNode.requestFocus();
    }

    void removeAttachment(int id) {
      _removePendingAttachment(attachments, draftRevision, id);
    }

    bool canSend() =>
        preparingAttachments.value == 0 &&
        !attachments.drafts.cameraOpen(draftKey) &&
        !attachments.unavailable &&
        !interactionLocked &&
        (controller.text.trim().isNotEmpty || attachments.value.isNotEmpty) &&
        !isSending.value &&
        uploadingCount.value == 0;

    Future<void> send([ComposeDraft? retry]) async {
      if (retry == null
          ? !canSend()
          : interactionLocked || isSending.value || uploadingCount.value > 0) {
        return;
      }
      if (retry != null && retry.soloDestination != soloDestination) {
        showBuzzToast(
          context,
          'Select the original Solo agent and workspace or edit the message first.',
        );
        return;
      }
      final input = retry == null ? controller : _retryInput(retry);
      // A draft saved by an earlier Buzz yields to member names first.
      input.settleLegacyMentions(memberMentions, complete: false);
      final draft = input.text;
      final mentions = input.mentions;
      final code = input._styledCodeRanges(draft);
      final submittedOrigin = ComposerSendOrigin.capture(sendSurfaceKey);
      final bindings = [for (final m in input.bindings) m.toDraft().toJson()];
      final fingerprint =
          retry?.fingerprint ??
          (draftMembers != null && attachments.saved.isNotEmpty
              ? attachments.drafts.draftFor(draftKey)?.fingerprint
              : null);
      final submittedDraftRevision = draftRevision.value;
      final invalid = input.mentionsInvalid;
      final originalText = input.value;
      final originalBindings = input.bindings;
      if (retry != null) input.dispose();
      final cleanupStoredDraft = attachments.drafts.cleanupAfterSend(draftKey);
      // Resolved before any await: see
      // `_reportSendCancelledByCommunitySwitch`.
      final messenger = ScaffoldMessenger.maybeOf(context);

      // The recipients: every chip, then typed names the fallback resolves.
      final List<MentionCandidate> selectedMentions;
      final Map<int, int> nameEnds;
      try {
        (recipients: selectedMentions, :nameEnds) = _resolveComposerMentions(
          draft,
          mentions,
          mentionsInvalid: invalid,
          members: memberMentions(),
          code: code,
          restoredCandidates: buildMentionCandidates(
            members: membersAsync.asData?.value ?? const [],
            relayAgents: relayAgents ?? const [],
            sharedChannelIds: _readSharedChannelIds(ref),
            userCache: userCache,
            ownerByAgentPubkey: agentOwners ?? const {},
            currentPubkey: currentPubkey,
            ownedAgents: ownedAgents,
            offerOwnedAgents: offerOwnedAgents,
            // Reuse ordinary search-result classification, not membership as
            // permission. Persisted keys/flags themselves prove no role.
            searchResults: [
              for (final m in mentions)
                if (m.candidate.requiresRevalidation)
                  ?userCache[m.candidate.pubkey],
            ],
          )..addAll(_restoredGroupCandidates(ref, mentions)),
        );
      } on FormatException catch (error) {
        messenger?.showFeedbackSnackBar(
          SnackBar(content: Text(error.message)),
          kind: ToastKind.error,
        );
        return;
      }
      // Namesakes of different keys are told apart on the wire; the
      // composer itself never showed the key.
      final text = _qualifiedMentionContent(
        draft,
        mentions,
        nameEnds: nameEnds,
      ).trim();
      final sendWithOrigin = _withSubmittedDraft(
        onSend,
        submittedOrigin,
        draft,
        bindings,
        text,
        fingerprint,
      );
      // Read before any await. These actions belong to this community and
      // refuse to run after a switch, so an Invite answered after a switch
      // cannot add people in the new community.
      final channelActions = ref.read(channelActionsProvider);
      final _NonMemberMentionScan scan;
      try {
        scan = await _scanNonMemberMentions(
          ref,
          channelId: channelId,
          selectedMentions: selectedMentions,
          currentPubkey: currentPubkey,
          draftMembers: draftMembers,
          queuesOffline:
              retry == null && onQueueText != null && attachments.value.isEmpty,
        );
      } catch (error) {
        // Nothing was sent and the draft is untouched, so Retry sends it again.
        if (context.mounted) {
          showBuzzToast(
            context,
            _scanFailureMessage(error),
            kind: ToastKind.error,
            onRetry: () => unawaited(send(retry)),
          );
        }
        return;
      }

      final outgoing = _OutgoingMentions(scan.mentions);
      // Mentioning anyone outside the channel, person or agent, prompts
      // "Invite" / "Do nothing" (portable mention rules, section 7). Nobody
      // can be added to a DM, so a DM sends them as references without asking.
      if (scan.anyOutside && scan.isDm) {
        outgoing.resolveOutsideChoice(
          _NonMemberMentionChoice.sendWithoutInviting,
          scan,
        );
      } else if (scan.anyOutside) {
        if (!context.mounted) return;
        final choice = await _promptNonMemberMention(
          context,
          names: scan.promptNames,
          canInvite: scan.canAddMembers,
        );
        if (choice == null) return; // Dismissed — keep the draft, send nothing.
        outgoing.resolveOutsideChoice(choice, scan);
      }
      try {
        scan.checkReach(outgoing);
      } on MentionTagException catch (error) {
        if (context.mounted) {
          showBuzzToast(
            context,
            _scanFailureMessage(error),
            kind: ToastKind.error,
          );
        }
        return;
      }

      if (!context.mounted || !attachments.current) return;
      if (outgoing.pubkeys.isEmpty && onMissingRecipient != null) {
        await onMissingRecipient!();
        return;
      }
      final queuedAttachments = retry == null
          ? List<_PendingAttachment>.of(attachments.value)
          : await attachments.load(retry.attachments);
      if (!context.mounted ||
          !attachments.current ||
          uploadingCount.value != 0) {
        return;
      }
      if (retry == null) {
        if (!canSend() || draftRevision.value != submittedDraftRevision) return;
      } else {
        if (attachments.drafts.draftFor(retry.key) != retry) return;
        if (queuedAttachments.any(
          (a) => a.localFile == null && a.gif == null,
        )) {
          uploadError.value = _DraftAttachments.missingFile;
          return;
        }
      }

      Future<void> addMentionedNonMembers() => outgoing.addNonMembers(
        channelActions,
        scan: scan,
        messenger: messenger,
      );

      // Another submission may have finished the same asynchronous checks.
      if (!context.mounted || isSending.value) return;
      isSending.value = true;
      try {
        if (queuedAttachments.isEmpty) {
          await _sendTextOnlyDraft(
            context: context,
            controller: controller,
            draftRevision: draftRevision,
            submittedDraftRevision: submittedDraftRevision,
            submittedText: draft,
            cleanupStoredDraft: cleanupStoredDraft,
            focusNode: focusNode,
            clearComposer: clearComposer,
            addMentionedNonMembers: addMentionedNonMembers,
            payload: _ComposeDraftPayload.fromDraft(
              text: text,
              attachments: const [],
              customEmoji: customEmoji,
            ),
            outgoing: outgoing,
            onSend: sendWithOrigin,
            onQueueText: onQueueText,
            outbox: outbox,
            messenger: messenger,
          );
          return;
        }

        final finish = retry == null
            ? attachments.beginUpload(clearComposer, soloDestination)
            : attachments.drafts.beginUpload(retry.key);
        if (retry != null && finish == null) return;
        final clearedDraftRevision = draftRevision.value;
        uploadError.value = null;
        uploadingCount.value += 1;
        uploadProgress.value = 0;
        isSending.value = false;
        final queueGeneration = uploadGeneration.value;
        final cancellation = UploadCancellationToken();
        final uploadService = ref.read(mediaUploadServiceProvider);
        activeUploadCancellation.value = cancellation;
        unawaited(() async {
          var sent = false;
          // The separate queue editor has no draft store. Its original
          // behavior is to restore on failure when no newer edit exists.
          var restored = false;
          void restoreEdit() {
            if (finish != null ||
                !context.mounted ||
                !attachments.current ||
                queueGeneration != uploadGeneration.value ||
                draftRevision.value != clearedDraftRevision) {
              return;
            }
            attachments.restoreAfterFailure(queuedAttachments);
            restored = true;
            controller.replaceDraft(
              originalText,
              mentions: originalBindings,
              mentionsInvalid: invalid,
            );
            focusNode.requestFocus();
          }

          attachments.cancel = restoreEdit;
          try {
            final uploaded = await _uploadBatch(
              queuedAttachments,
              uploadService,
              cancellation,
              (progress) {
                if (context.mounted &&
                    queueGeneration == uploadGeneration.value) {
                  uploadProgress.value = progress;
                }
              },
            );
            if (queueGeneration != uploadGeneration.value) return;
            final payload = _ComposeDraftPayload.fromDraft(
              text: _withGifMarkdown(text, queuedAttachments),
              attachments: uploaded,
              customEmoji: customEmoji,
            );
            if (queueGeneration != uploadGeneration.value) return;
            await addMentionedNonMembers();
            if (queueGeneration != uploadGeneration.value) return;
            attachments.cancel = null;
            await _deliverUploadedMessage(
              payload,
              outgoing,
              sendWithOrigin,
              onQueueText,
            );
            sent = true;
            if (finish == null && queuedEditText == null) {
              cleanupStoredDraft();
            }
            _reportSentGifs(queuedAttachments);
          } catch (error) {
            if (cancellation.isCancelled) return;
            if (context.mounted && attachments.current) {
              uploadError.value = _formatUploadError(error);
              restoreEdit();
            }
          } finally {
            final cleanup = _finishAttachmentUpload(finish, sent, messenger);
            if (!sent) await cleanup;
            if (attachments.cancel == restoreEdit) attachments.cancel = null;
            if (!restored) {
              unawaited(_deleteOwnedAttachments(queuedAttachments));
            }
            if (activeUploadCancellation.value == cancellation) {
              activeUploadCancellation.value = null;
            }
            if (context.mounted && queueGeneration == uploadGeneration.value) {
              uploadingCount.value = math.max(0, uploadingCount.value - 1);
            }
          }
        }());
      } finally {
        if (context.mounted && isSending.value) isSending.value = false;
      }
    }

    final queueAttachment = useCallback(
      _singleAttachmentQueue(
        rejectsAttachment,
        voiceNoteRef,
        attachments,
        uploadError,
        draftRevision,
      ),
      [voiceNoteRef, draftRevision, uploadError, attachments],
    );
    bool queueImages(List<XFile> images, {bool deleteAfterUse = false}) =>
        !rejectsAttachment() &&
        _queueComposerImages(
          images,
          voiceNote,
          attachments,
          uploadError,
          draftRevision,
          deleteAfterUse,
        );

    Future<void> retainAndQueueImages(List<XFile> images) => prepare(
      () => _retainAndQueueImages(context, attachments, images, queueImages),
    );

    final pasteClipboardImage = _useClipboardImage(
      context,
      ref,
      uploadError,
      queueAttachment,
      prepare,
    );
    final format = _composerFormatter(controller, focusNode, isModifyingText);
    final buildContextMenu = useCallback<EditableTextContextMenuBuilder>((
      context,
      editable,
    ) {
      return _ComposerSelectionMenu(
        editable: editable,
        onFormat: format,
        clipboardHasImage: clipboardHasImage.value,
        onPasteImage: pasteClipboardImage,
      );
    }, [clipboardHasImage, pasteClipboardImage, controller, focusNode]);
    void uploadPastedImage(KeyboardInsertedContent content) =>
        _queuePastedImage(content, queueAttachment, uploadError);

    void chooseAttachment(
      Future<void> Function() choose, {
      String? errorMessage,
    }) => _rejectsNonVoiceAttachment(voiceNote, attachments, uploadError)
        ? attachmentSurface.value = _AttachmentSurface.closed
        : _chooseComposerAttachment(
            context,
            attachmentSurface,
            uploadError,
            () => prepare(choose),
            inputTool: inputTool,
            errorMessage: errorMessage,
          );
    void toggleAttachments() =>
        _toggleComposerAttachments(attachmentSurface, inputTool);

    final motionDuration = _composerMotionDuration(
      reducedMotion,
      attachmentSurface.value,
    );
    final resizeDuration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 140);
    final suggestionOverlayController = _useComposerSuggestionPortal(context);
    void expandComposer() => _expandComposer(
      context: context,
      isExpanded: isComposerExpanded,
      attachmentSurface: attachmentSurface,
      onFocusRequested: onFocusRequested,
      focusNode: focusNode,
      view: View.of(context),
      androidImeTransitionStarted: androidImeTransitionStarted,
      androidImeFallbackTimer: androidImeFallbackTimer,
    );
    _useComposerFocusRestorer(
      focusOnOpen: focusOnOpen,
      onChanged: onFocusRestorerChanged,
      isExpanded: isComposerExpanded,
      focusNode: focusNode,
      expand: expandComposer,
    );

    final readOnly = interactionLocked || (draftMembers != null && sending);
    // The chooser belongs to the focused field (recommendation 8). It hides
    // while the field has no focus, after the keyboard is dismissed or a tap
    // lands elsewhere, and comes back unchanged when focus returns: the query,
    // its rows and its search are kept, only the panel is withheld. A tap on
    // a row is a touch outside the field, which never takes its focus.
    final chooserOpen = useListenable(focusNode).hasFocus;
    // Matches what _composerSuggestionPanel renders, and only while the field
    // can be edited.
    final pickerVisible =
        chooserOpen &&
        (emojiSuggestions.isNotEmpty ||
            channelSuggestions.isNotEmpty ||
            suggestions.isNotEmpty ||
            mentionRows.searchFailed) &&
        attachmentSurface.value == _AttachmentSurface.closed &&
        !readOnly;
    final topChannel = channelSuggestions.firstOrNull;
    final topMention = suggestions
        .where((s) => !mentionRows.unavailable.contains(s.pubkey))
        .firstOrNull;
    String? activeQuery() =>
        emojiQuery.value == null ? channelQuery.value : ':${emojiQuery.value}';
    final pickerQuery = (mentionChooser.query, activeQuery());
    KeyEventResult handleHardwareKey(FocusNode _, KeyEvent event) =>
        _handleComposerHardwareKey(
          event,
          controller,
          inputOwned: iosAttachmentPopover.isActive || isEmojiPickerOpen.value,
          query: (mentionChooser.liveQuery.value, activeQuery()),
          renderedQuery: pickerQuery,
          pickerVisible: pickerVisible,
          acceptSuggestion: emojiSuggestions.isNotEmpty
              ? () => _runComposerAction(
                  () => selectEmoji(emojiSuggestions.first),
                )
              : topChannel != null
              ? () => _runComposerAction(() => insertChannel(topChannel))
              : topMention != null
              ? () => _runComposerAction(() => insertMention(topMention))
              : null,
          send: () async {
            if (attachmentSurface.value != _AttachmentSurface.closed) return;
            if (canSend()) _runComposerAction(() => unawaited(send()));
          },
          format: readOnly ? null : format,
        );

    final suggestionPanel = chooserOpen && emojiSuggestions.isNotEmpty
        ? TextFieldTapRegion(
            child: _ComposerSearchSuggestions<_EmojiChoice>(
              surfaceKey: const ValueKey('emoji-suggestions-popover'),
              suggestions: emojiSuggestions,
              label: (entry) => ':${entry.code}:',
              horizontalTitleGap: 8,
              singleLineLabel: true,
              labelStyle: context.textTheme.bodyLarge?.copyWith(fontSize: 14),
              leading: _emojiSuggestionPreview,
              onSelect: selectEmoji,
            ),
          )
        : _composerSuggestionPanel(
            channelSuggestions: chooserOpen ? channelSuggestions : const [],
            mentionSuggestions: chooserOpen ? suggestions : const [],
            unavailableMentions: mentionRows.unavailable,
            mentionSearchFailed: chooserOpen && mentionRows.searchFailed,
            reserveMentionHeight: mentionRows.reserveHeight,
            mentionSearching: mentionRows.searching,
            onMentionSearchRetry: () {
              if (mentionChooser.query case final query?) {
                ref.invalidate(mentionUserSearchProvider(query));
              }
            },
            userCache: userCache,
            currentPubkey: currentPubkey,
            onChannelSelect: insertChannel,
            onMentionSelect: insertMention,
          );
    bool reserveCamera(bool Function() open) =>
        attachments.reserveCamera(voiceNoteRef.value, open);
    void pick(DraftAttachmentKind kind) => chooseAttachment(
      () => _pickThenQueue(context, ref, uploadError, queueAttachment, kind),
    );
    void openMedia(_AttachmentSurface surface) => _openComposerMedia(
      surface,
      inputTool,
      isComposerExpanded,
      focusNode,
      attachmentSurface,
    );
    _AttachmentSurfacePanel buildOverlayPanel(_AttachmentSurface surface) {
      return _composerAttachmentPanel(
        preparePhotos: prepare,
        surface: surface,
        suggestionPanel: suggestionPanel,
        onBack: () => attachmentSurface.value = _AttachmentSurface.menu,
        onCamera: () {
          if (reserveCamera(
            () => attachmentSurface.value == _AttachmentSurface.camera,
          )) {
            openMedia(_AttachmentSurface.camera);
          } else {
            attachmentSurface.value = _AttachmentSurface.closed;
          }
        },
        onPhotos: () => openMedia(_AttachmentSurface.photos),
        onVideo: () => pick(DraftAttachmentKind.video),
        onVoiceNote: () {
          inputTool.value = null;
          attachmentSurface.value = _AttachmentSurface.closed;
          voiceNote.start();
        },
        onFiles: () => pick(DraftAttachmentKind.file),
        onCapture: (image) async {
          inputTool.value = null;
          attachmentSurface.value = _AttachmentSurface.closed;
          await prepare(() => attachments.capture(image, queueImages));
        },
        onPickAllPhotos: () =>
            prepare(ref.read(mediaUploadServiceProvider).pickGalleryImages),
        onChoosePhotos: (photos) async {
          inputTool.value = null;
          attachmentSurface.value = _AttachmentSurface.closed;
          await retainAndQueueImages(photos);
        },
        onChooseAllPhotos: (photos) async {
          inputTool.value = null;
          attachmentSurface.value = _AttachmentSurface.closed;
          queueImages(photos);
        },
      );
    }

    void handleAttachmentTap(BuildContext triggerContext) {
      if (defaultTargetPlatform != TargetPlatform.iOS ||
          attachmentSurface.value != _AttachmentSurface.closed) {
        toggleAttachments();
        return;
      }
      mentionChooser.close();
      channelQuery.value = null;
      unawaited(
        iosAttachmentPopover.open(
          context,
          triggerContext,
          sendSurfaceKey,
          buildOverlayPanel(_AttachmentSurface.closed),
          reserveCamera,
          chooseAttachment,
          () {
            focusNode.unfocus();
            toggleAttachments();
          },
        ),
      );
    }

    final openEmoji = _composerEmojiAction(
      context,
      focusNode,
      inputTool,
      attachmentSurface,
      isEmojiPickerOpen,
      insertEmoji,
      _stageComposerGif(
        rejectsAttachment,
        attachments,
        draftRevision,
        voiceNoteRef,
        uploadError,
      ),
    );
    final turns = _useDictationTurns(voiceNote, reducedMotion);
    // After the draft hooks: hydrating a saved draft notifies during this
    // build, which cannot schedule another, so select the text once it is in.
    final draftText = useListenableSelector(controller, () => controller.text);
    return _ComposerDockFrame(
      expansionAnimation: composerExpansionController,
      hasDraft: draftText.isNotEmpty && !voiceNote.usesInactiveWidth,
      mediaPickerOpen: _androidMediaPickerOpen(attachmentSurface.value),
      forceFullWidth: _voiceNoteFullWidth(voiceNote, attachments.value),
      reducedMotion: reducedMotion,
      child: _ComposerInputTray(
        tool: inputTool,
        attachments: buildOverlayPanel,
        attachmentSurface: attachmentSurface,
        focusNode: focusNode,
        enabled:
            _usesMobileComposer && !interactionLocked && !voiceNote.isRecording,
        suggestions:
            defaultTargetPlatform == TargetPlatform.iOS &&
                ((chooserOpen && emojiSuggestions.isNotEmpty) ||
                    mentionChooser.query != null ||
                    channelQuery.value != null)
            ? suggestionPanel
            : null,
        onDismissSuggestions: () {
          emojiQuery.value = null;
          mentionChooser.close();
          channelQuery.value = null;
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (aboveComposer != null) Flexible(child: aboveComposer!),
            if (queuedEditText == null)
              Flexible(
                child: _FailedSends(
                  editor: draftKey,
                  canEdit: () =>
                      attachments.current &&
                      !lockedNow.value &&
                      !isSending.value &&
                      uploadingCount.value == 0 &&
                      preparingAttachments.value == 0 &&
                      !voiceNote.isPreparing &&
                      voiceNote.recorder == null &&
                      controller.text.isEmpty &&
                      !attachments.hasMedia &&
                      !attachments.drafts.cameraOpen(draftKey),
                  retry: sending || interactionLocked ? null : send,
                ),
              ),
            _UploadProgressMotion(
              visible: uploadingCount.value > 0,
              progress: uploadProgress.value,
              reducedMotion: reducedMotion,
              onCancel: () => attachments.cancelUpload(
                activeUploadCancellation.value,
                uploadGeneration,
                uploadingCount,
                uploadProgress,
              ),
            ),
            _ComposerOverlayPortal(
              controller: suggestionOverlayController,
              suppressed:
                  defaultTargetPlatform == TargetPlatform.iOS ||
                  (defaultTargetPlatform == TargetPlatform.android &&
                      attachmentSurface.value != _AttachmentSurface.closed) ||
                  (inputTool.value != null &&
                      inputTool.value != _InputTool.keyboard),
              attachmentSurface: attachmentSurface,
              reducedMotion: reducedMotion,
              buildOverlayPanel: buildOverlayPanel,
              onDismissAttachmentSurface: () {
                attachmentSurface.value = _AttachmentSurface.closed;
              },
              child: AbsorbPointer(
                absorbing:
                    interactionLocked || (draftMembers != null && sending),
                child: _ComposeBarLayout(
                  surfaceKey: sendSurfaceKey,
                  removeEmptyEdit: preparingAttachments.value == 0
                      ? removeEmptyEdit
                      : null,
                  textStyle: textStyle ?? chatBodyTextStyle,
                  voiceNoteRecorder: voiceNote.buildRecorder(turns: turns),
                  dictationTurns: turns,
                  onTextTap: () {
                    inputTool.value = null;
                    attachmentSurface.value = _AttachmentSurface.closed;
                  },
                  attachments: attachments.value,
                  onRemoveAttachment: removeAttachment,
                  uploadError: uploadError.value,
                  isExpanded: isComposerExpanded.value,
                  controller: controller,
                  focusNode: focusNode,
                  contextMenuBuilder: buildContextMenu,
                  onContentInserted: uploadPastedImage,
                  onSend: () => unawaited(send()),
                  onKeyEvent: handleHardwareKey,
                  resolvedHint: resolvedHint,
                  attachmentSurface: attachmentSurface.value,
                  onAttachmentTap: handleAttachmentTap,
                  onExpand: expandComposer,
                  expansionAnimation: composerExpansionController,
                  motionDuration: motionDuration,
                  resizeDuration: resizeDuration,
                  onVoiceNote: voiceNote.startTranscription,
                  onEmoji: openEmoji,
                  hasPendingUploads: uploadingCount.value > 0,
                  canSend: canSend(),
                  isSending:
                      isSending.value || (draftMembers != null && sending),
                  readOnly: readOnly,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
