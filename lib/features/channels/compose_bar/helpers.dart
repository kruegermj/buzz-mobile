part of '../compose_bar.dart';

class _ComposerAccessibilityObserver extends WidgetsBindingObserver {
  _ComposerAccessibilityObserver(this.onChange);
  final VoidCallback onChange;
  @override
  void didChangeAccessibilityFeatures() => onChange();
}

bool _useComposerReducedMotion(BuildContext context) {
  final dispatcher = View.of(context).platformDispatcher;
  final reduceMotion = useState(dispatcher.accessibilityFeatures.reduceMotion);
  useEffect(() {
    final observer = _ComposerAccessibilityObserver(() {
      reduceMotion.value = dispatcher.accessibilityFeatures.reduceMotion;
    });
    WidgetsBinding.instance.addObserver(observer);
    return () => WidgetsBinding.instance.removeObserver(observer);
  }, [dispatcher]);
  return MediaQuery.disableAnimationsOf(context) || reduceMotion.value;
}

String _composerDraftIdentity(WidgetRef ref) =>
    '${ref.watch(relayConfigProvider).baseUrl}'
    ':${ref.watch(myPubkeyProvider) ?? 'anon'}';

void _useComposerFocusRestorer({
  required bool focusOnOpen,
  required ValueChanged<VoidCallback>? onChanged,
  required ValueNotifier<bool> isExpanded,
  required FocusNode focusNode,
  required VoidCallback expand,
}) {
  final context = useContext();
  final latestExpand = useRef(expand)..value = expand;
  useEffect(() {
    if (!focusOnOpen) return null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
        latestExpand.value();
      }
    });
    return null;
  }, [focusOnOpen]);

  useEffect(() {
    if (onChanged == null) return null;

    var isCurrent = true;
    void restoreFocus() {
      if (!isCurrent) return;
      if (isExpanded.value) {
        focusNode.requestFocus();
      } else {
        expand();
      }
    }

    onChanged(restoreFocus);
    return () => isCurrent = false;
  }, [onChanged, focusNode]);
  // Mod+L on a hardware keyboard focuses the composer the same way.
  useEffect(
    () => registerShortcutComposer(context, () {
      isExpanded.value ? focusNode.requestFocus() : latestExpand.value();
    }),
    [focusNode],
  );
}

void _useComposerChannelNames(
  _MarkdownEditingController controller,
  Map<String, String> channelIdsByName,
) {
  useEffect(() {
    controller.setChannelNames(channelIdsByName);
    return null;
  }, [controller, channelIdsByName]);
}

List<ChannelMember> _watchCachedChannelMembers(
  WidgetRef ref,
  String channelId,
) => ref.watch(
  channelsProvider.select(
    (async) => async.asData == null
        ? const <ChannelMember>[]
        : ref
              .read(channelsProvider.notifier)
              .cachedMembersForChannel(channelId),
  ),
);

bool _watchOfferOwnedAgents(WidgetRef ref, String channelId) => ref.watch(
  channelByIdProvider(channelId).select(
    (channel) => channel != null && (channel.isStream || channel.isForum),
  ),
);

List<Channel> _watchChannelSuggestions(WidgetRef ref, String? query) =>
    query == null
    ? const <Channel>[]
    : filterChannels(
        ref.watch(channelsProvider.select((async) => async.asData?.value)) ??
            const <Channel>[],
        query,
      );

Set<String> _readSharedChannelIds(WidgetRef ref) => {
  for (final c in ref.read(channelsProvider).asData?.value ?? const <Channel>[])
    if (c.isMember && !c.isArchived) c.id,
};

// Springs the composer between its capsule and expanded shapes. On Android
// the expansion waits for the IME transition to start.
void _useComposerExpansionMotion({
  required AnimationController controller,
  required ValueNotifier<bool> isExpanded,
  required ValueNotifier<bool> androidImeTransitionStarted,
  required bool reducedMotion,
}) {
  useEffect(() {
    final target = isExpanded.value && androidImeTransitionStarted.value
        ? 1.0
        : 0.0;
    if (reducedMotion) {
      controller.value = target;
    } else if ((controller.value - target).abs() > 0.001) {
      controller.animateWith(
        SpringSimulation(
          SpringDescription.withDurationAndBounce(
            duration: const Duration(milliseconds: 220),
            bounce: 0.08,
          ),
          controller.value,
          target,
          0,
          snapToEnd: true,
        ),
      );
    }
    return null;
  }, [isExpanded.value, androidImeTransitionStarted.value, reducedMotion]);
}

// iOS only: whether the clipboard holds an image, for the paste action.
// Re-checked when the field takes focus and when the app resumes.
void _useComposerClipboardImage({
  required BuildContext context,
  required WidgetRef ref,
  required FocusNode focusNode,
  required ValueNotifier<bool> clipboardHasImage,
}) {
  useEffect(() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;

    var disposed = false;
    Future<void> refreshClipboardAvailability() async {
      final hasImage = await ref
          .read(mediaUploadServiceProvider)
          .clipboardHasImage();
      if (!disposed && context.mounted) {
        clipboardHasImage.value = hasImage;
      }
    }

    void refreshWhenFocused() {
      if (focusNode.hasFocus) refreshClipboardAvailability();
    }

    final lifecycleListener = AppLifecycleListener(
      onResume: refreshClipboardAvailability,
    );
    focusNode.addListener(refreshWhenFocused);
    refreshClipboardAvailability();
    return () {
      disposed = true;
      focusNode.removeListener(refreshWhenFocused);
      lifecycleListener.dispose();
    };
  }, [focusNode]);
}

const _typingThrottleMs = 3000;

/// How long a keyboard that was up before an inactive spell may take to come
/// back after the app resumes. iOS restores it natively a few hundred
/// milliseconds after `resumed` (flutter/flutter#189051 logs about 0.4 s).
const _composerKeyboardRestoreGrace = Duration(seconds: 1);

// Keyboard show/hide drives Android IME lift and collapses on hide.
void _useComposerKeyboardMetrics({
  required BuildContext context,
  required FocusNode focusNode,
  required _ComposerVoiceNote voiceNote,
  required ObjectRef<Timer?> androidImeFallbackTimer,
  required ValueNotifier<bool> androidImeTransitionStarted,
  required VoidCallback collapseComposer,
  required ValueNotifier<_AttachmentSurface> attachmentSurface,
  required ValueNotifier<bool> expanded,
  bool Function()? keepKeyboardSpace,
}) {
  final dismissedBehindMenu = useRef(false);
  useEffect(() {
    void finishDismissal() {
      if (!dismissedBehindMenu.value ||
          attachmentSurface.value != _AttachmentSurface.closed) {
        return;
      }
      dismissedBehindMenu.value = false;
      if (View.of(context).viewInsets.bottom != 0) return;
      expanded.value = false;
      focusNode.unfocus();
    }

    attachmentSurface.addListener(finishDismissal);
    return () => attachmentSurface.removeListener(finishDismissal);
  }, [attachmentSurface, focusNode]);
  final appView = View.of(context);
  // Hidden behind another tab, the composer ignores that tab's keyboard.
  final shown = ConversationPaneScope.isShownOf(context);
  useEffect(() {
    if (!shown) return null;
    // Android reports the IME inset frame by frame, and reaches 0 only when
    // the keyboard is gone. Start the collapse once the inset drops well
    // below its peak, so it runs with the keyboard instead of after it. An
    // inset that settles above 0, or rises again, re-expands it.
    var peakInset = appView.viewInsets.bottom;
    var lastInset = peakInset;
    var rising = false;
    Timer? settle;
    void followAndroidInset(double inset) {
      settle?.cancel();
      // A callback for another metric repeats the inset: keep its direction.
      if (inset != lastInset) rising = inset > lastInset;
      lastInset = inset;
      if (inset <= 0) {
        peakInset = 0;
        return;
      }
      if (inset > peakInset) peakInset = inset;
      final lowering =
          !rising &&
          inset < peakInset * 0.5 &&
          !(keepKeyboardSpace?.call() ?? false);
      if (lowering) {
        androidImeFallbackTimer.value?.cancel();
        androidImeTransitionStarted.value = false;
        settle = Timer(androidImeMetricsSettleDelay, () {
          peakInset = inset;
          androidImeTransitionStarted.value = true;
        });
      } else {
        androidImeTransitionStarted.value = true;
      }
    }

    final observer = _ComposerKeyboardMetricsObserver(
      view: appView,
      onKeyboardInsetChanged: defaultTargetPlatform == TargetPlatform.android
          ? followAndroidInset
          : null,
      onKeyboardShown: () {
        androidImeFallbackTimer.value?.cancel();
        androidImeTransitionStarted.value = true;
      },
      onKeyboardHidden: () {
        androidImeFallbackTimer.value?.cancel();
        if (defaultTargetPlatform == TargetPlatform.android) {
          androidImeTransitionStarted.value = false;
        }
        dismissedBehindMenu.value =
            defaultTargetPlatform == TargetPlatform.android &&
            attachmentSurface.value == _AttachmentSurface.menu;
        if (keepKeyboardSpace?.call() ?? false) return;
        voiceNote.onKeyboardHidden();
        collapseComposer();
        focusNode.unfocus();
      },
    );
    WidgetsBinding.instance.addObserver(observer);
    return () {
      WidgetsBinding.instance.removeObserver(observer);
      observer.dispose();
      settle?.cancel();
    };
  }, [appView, focusNode, voiceNote.isPreparing, shown]);
}

class _ComposerKeyboardMetricsObserver with WidgetsBindingObserver {
  final FlutterView view;
  final VoidCallback onKeyboardShown;
  final VoidCallback onKeyboardHidden;
  final ValueChanged<double>? onKeyboardInsetChanged;
  bool _wasVisible;
  Timer? _restoreGrace;

  _ComposerKeyboardMetricsObserver({
    required this.view,
    required this.onKeyboardShown,
    required this.onKeyboardHidden,
    this.onKeyboardInsetChanged,
  }) : _wasVisible = view.viewInsets.bottom > 0;

  // iOS drops the keyboard inset while the app is inactive (Control Center,
  // the app switcher) and restores the keyboard natively after it resumes.
  // Treating that drop as a dismissal collapsed the composer and left the
  // restored keyboard attached to no field. So ignore metrics until the app
  // resumes, and give a keyboard that was up the restore grace to return
  // before deciding it was dismissed.
  @override
  void didChangeMetrics() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (_restoreGrace != null) {
      if (view.viewInsets.bottom <= 0) return;
      _cancelRestoreGrace();
    }
    _reconcile();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelRestoreGrace();
      return;
    }
    if (_wasVisible && view.viewInsets.bottom <= 0) {
      _restoreGrace ??= Timer(_composerKeyboardRestoreGrace, () {
        _restoreGrace = null;
        _reconcile();
      });
      return;
    }
    _reconcile();
  }

  void dispose() => _cancelRestoreGrace();

  void _cancelRestoreGrace() {
    _restoreGrace?.cancel();
    _restoreGrace = null;
  }

  void _reconcile() {
    onKeyboardInsetChanged?.call(view.viewInsets.bottom);
    final isVisible = view.viewInsets.bottom > 0;
    if (!_wasVisible && isVisible) onKeyboardShown();
    if (_wasVisible && !isVisible) onKeyboardHidden();
    _wasVisible = isVisible;
  }
}

void _runComposerAction(VoidCallback action) {
  unawaited(HapticFeedback.selectionClick());
  action();
}

void _showComposerEmojiPicker(
  BuildContext context,
  ValueChanged<String> onSelect,
  bool Function(ComposerGif) onGifSelected,
  VoidCallback onDismiss,
) {
  showEmojiPicker(
    onGifSelected: onGifSelected,
    context: context,
    onSelect: (emoji) => _runComposerAction(() => onSelect(emoji)),
    onDismiss: onDismiss,
  );
}

void _dismissComposerKeyboard(FocusNode focusNode) {
  focusNode.unfocus();
  unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
}

void _chooseComposerAttachment(
  BuildContext context,
  ValueNotifier<_AttachmentSurface> attachmentSurface,
  ValueNotifier<String?> uploadError,
  Future<void> Function() choose, {
  ValueNotifier<_InputTool?>? inputTool,
  String? errorMessage,
}) {
  if (defaultTargetPlatform == TargetPlatform.android) inputTool?.value = null;
  attachmentSurface.value = _AttachmentSurface.closed;
  unawaited(() async {
    try {
      await choose();
    } catch (error) {
      if (context.mounted) {
        uploadError.value = errorMessage ?? _formatUploadError(error);
      }
    } finally {
      if (context.mounted &&
          inputTool?.value == _InputTool.attachments &&
          attachmentSurface.value == _AttachmentSurface.closed) {
        attachmentSurface.value = _AttachmentSurface.menu;
      }
    }
  }());
}

Duration _composerMotionDuration(
  bool reducedMotion,
  _AttachmentSurface surface,
) => reducedMotion
    ? Duration.zero
    : Duration(
        milliseconds:
            surface == _AttachmentSurface.camera ||
                surface == _AttachmentSurface.photos
            ? 320
            : 250,
      );

void _expandComposer({
  required BuildContext context,
  required ValueNotifier<bool> isExpanded,
  required ValueNotifier<_AttachmentSurface> attachmentSurface,
  required VoidCallback? onFocusRequested,
  required FocusNode focusNode,
  required FlutterView view,
  required ValueNotifier<bool> androidImeTransitionStarted,
  required ObjectRef<Timer?> androidImeFallbackTimer,
}) {
  if (isExpanded.value) return;
  attachmentSurface.value = _AttachmentSurface.closed;
  onFocusRequested?.call();
  isExpanded.value = true;
  // Attach the editor before requesting focus so native restoration cannot
  // reopen a composer behind a popped route.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (context.mounted && isExpanded.value) focusNode.requestFocus();
  });
  if (defaultTargetPlatform != TargetPlatform.android) return;
  androidImeFallbackTimer.value?.cancel();
  if (view.viewInsets.bottom > 0) {
    androidImeTransitionStarted.value = true;
    return;
  }
  androidImeTransitionStarted.value = false;
  androidImeFallbackTimer.value = Timer(const Duration(milliseconds: 250), () {
    if (context.mounted && isExpanded.value) {
      androidImeTransitionStarted.value = true;
    }
  });
}

/// The chooser above an editor's field. Its rows and Retry sit in the
/// field's [TextFieldTapRegion]: a mouse or stylus press outside that region
/// unfocuses the field, and the chooser follows focus, so a press on a row
/// would remove the row before its release could pick it.
Widget _composerSuggestionPanel({
  required List<Channel> channelSuggestions,
  required List<MentionCandidate> mentionSuggestions,
  required Set<String> unavailableMentions,
  required bool mentionSearchFailed,
  required bool reserveMentionHeight,
  required bool mentionSearching,
  required VoidCallback onMentionSearchRetry,
  required Map<String, UserProfile> userCache,
  required String? currentPubkey,
  required ValueChanged<Channel> onChannelSelect,
  required ValueChanged<MentionCandidate> onMentionSelect,
}) => channelSuggestions.isNotEmpty
    ? KeyedSubtree(
        key: const ValueKey('channel-suggestions'),
        child: TextFieldTapRegion(
          child: _ComposerSearchSuggestions<Channel>(
            surfaceKey: const ValueKey('channel-suggestions-popover'),
            leading: (context, _) => Icon(
              BuzzIcons.hash,
              size: 20,
              color: context.colors.onSurfaceVariant,
            ),
            label: (channel) => channel.name,
            suggestions: channelSuggestions,
            onSelect: onChannelSelect,
          ),
        ),
      )
    : mentionSuggestions.isNotEmpty || mentionSearchFailed
    ? KeyedSubtree(
        key: const ValueKey('mention-suggestions'),
        child: TextFieldTapRegion(
          child: _MentionSuggestions(
            suggestions: mentionSuggestions,
            unavailable: unavailableMentions,
            searchFailed: mentionSearchFailed,
            reserveHeight: reserveMentionHeight,
            searching: mentionSearching,
            onRetry: onMentionSearchRetry,
            userCache: userCache,
            currentPubkey: currentPubkey,
            onSelect: onMentionSelect,
          ),
        ),
      )
    : const SizedBox.shrink(key: ValueKey('no-suggestions'));

_AttachmentSurfacePanel _composerAttachmentPanel({
  required _AttachmentSurface surface,
  required Widget suggestionPanel,
  required VoidCallback onBack,
  required VoidCallback onCamera,
  required VoidCallback onPhotos,
  required VoidCallback onVideo,
  required VoidCallback onVoiceNote,
  required VoidCallback onFiles,
  required Future<void> Function(XFile image) onCapture,
  required Future<List<XFile>> Function() onPickAllPhotos,
  required Future<void> Function(List<XFile> photos) onChoosePhotos,
  required Future<void> Function(List<XFile> photos) onChooseAllPhotos,
  required Future<void> Function(Future<void> Function()) preparePhotos,
}) => _AttachmentSurfacePanel(
  key: ValueKey(
    surface == _AttachmentSurface.closed
        ? 'composer-suggestions'
        : 'attachment-surface',
  ),
  surface: surface,
  suggestionPanel: suggestionPanel,
  onBack: onBack,
  onCamera: onCamera,
  onPhotos: onPhotos,
  onVideo: onVideo,
  onVoiceNote: onVoiceNote,
  onFiles: onFiles,
  onCapture: onCapture,
  onPickAllPhotos: onPickAllPhotos,
  onChoosePhotos: onChoosePhotos,
  onChooseAllPhotos: onChooseAllPhotos,
  preparePhotos: preparePhotos,
);

const _pastedImageMimeTypes = <String>[
  'image/jpeg',
  'image/jpg',
  'image/png',
  'image/webp',
];

/// Walk backward from [cursor] looking for [trigger] (e.g. `@` or `#`) at a
/// word boundary. Returns the index of the trigger character, or `null` if none
/// is found.
///
/// When [stopAtSpace] is `true` the walk stops at both spaces and newlines —
/// appropriate for `#channel` names which are kebab-case slugs without spaces.
/// When `false`, only newlines stop the walk, allowing multi-word queries like
/// `@Alice Smith` to match members with multi-word display names.
@visibleForTesting
int? findTrigger(
  String text,
  int cursor,
  String trigger, {
  bool stopAtSpace = true,
}) {
  for (var i = cursor - 1; i >= 0; i--) {
    final ch = text[i];
    if (ch == '\n') break;
    if (stopAtSpace && ch == ' ') break;
    if (ch == trigger) {
      if (i == 0 || text[i - 1] == ' ' || text[i - 1] == '\n') {
        return i;
      }
      break;
    }
  }
  return null;
}

/// Replace the range `[start, cursor)` with [replacement] and move the cursor
/// to the end of the replacement. Used by both mention and channel insertion.
@visibleForTesting
void spliceAndMoveCursor(
  TextEditingController controller,
  FocusNode focusNode, {
  required int start,
  required String replacement,
}) {
  final text = controller.text;
  final cursor =
      (controller.selection.isValid
              ? controller.selection.baseOffset
              : text.length)
          .clamp(start, text.length);

  _replaceComposerRange(
    controller,
    start: start,
    end: cursor,
    replacement: replacement,
    caret: start + replacement.length,
  );
  focusNode.requestFocus();
}

/// Replaces `[start, end)` of [controller]'s text for a composer command.
/// The composer's own controller moves its bound mentions by the exact
/// range, see [_MarkdownEditingController.replaceRange]; [keptShift] says
/// the replaced text is kept inside [replacement], that far in.
void _replaceComposerRange(
  TextEditingController controller, {
  required int start,
  required int end,
  required String replacement,
  required int caret,
  int? keptShift,
}) {
  if (controller is _MarkdownEditingController) {
    controller.replaceRange(
      start: start,
      end: end,
      replacement: replacement,
      caret: caret,
      keptShift: keptShift,
    );
    return;
  }
  controller.value = TextEditingValue(
    text: controller.text.replaceRange(start, end, replacement),
    selection: TextSelection.collapsed(offset: caret),
  );
}

/// Channel members as the send resolves typed names: loaded members, or the
/// cached roster while they load.
List<MentionCandidate> _typedMemberCandidates({
  required AsyncValue<List<ChannelMember>> membersAsync,
  required SessionStatus sessionStatus,
  required List<ChannelMember> cachedMembers,
  required Map<String, UserProfile> userCache,
  required Map<String, String>? agentOwners,
}) => buildMentionCandidates(
  members: channelMembersForAutocomplete(
    membersAsync: membersAsync,
    sessionStatus: sessionStatus,
    cachedMembers: cachedMembers,
  ),
  relayAgents: const [],
  sharedChannelIds: const {},
  userCache: userCache,
  ownerByAgentPubkey: agentOwners ?? const {},
);

/// Outcome of the non-member mention prompt. `null` (dialog dismissed)
/// cancels the send and keeps the draft.
enum _NonMemberMentionChoice { invite, sendWithoutInviting }

/// User-facing text for a failed add or send.
String _composeSendErrorMessage(Object error) {
  if (error is AddMembersException) return error.message;
  return relayErrorText(error);
}

/// Describes why a text send failed. A community switch is reported
/// separately by [_reportSendCancelledByCommunitySwitch]. Failures after the
/// EVENT went out say "Not confirmed": the relay may have accepted it.
String _sendFailureMessage(Object error) => switch (error) {
  RelayNotConnectedError() => 'Not sent. No connection.',
  RelayAckTimeoutError() => "Not confirmed. The relay didn't respond.",
  RelayAckLostError() => 'Not confirmed. Connection lost.',
  TimeoutException() => "Not sent. The relay didn't respond.",
  StateError(:final message) => 'Not sent: $message',
  _ => 'Not sent: ${_composeSendErrorMessage(error)}',
};

/// Ask whether to invite mentioned humans who aren't channel members, or
/// send without inviting them. Mirrors desktop's `NonMemberMentionDialog`.
/// [canInvite] false (a private channel the sender doesn't own/administer)
/// drops the Invite action — the relay rejects that add, so offering it would
/// only produce an error.
Future<_NonMemberMentionChoice?> _promptNonMemberMention(
  BuildContext context, {
  required List<String> names,
  required bool canInvite,
}) {
  final verb = names.length == 1 ? 'is' : 'are';
  return showBuzzDialog<_NonMemberMentionChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Mention people outside this conversation?'),
      content: Text(
        canInvite
            ? '${names.join(', ')} $verb not in this conversation. Invite them, '
                  'or send without inviting them.'
            : '${names.join(', ')} $verb not in this conversation. '
                  '$privateChannelAddDeniedMessage You can still send without '
                  'inviting them.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(
            dialogContext,
          ).pop(_NonMemberMentionChoice.sendWithoutInviting),
          child: Text(canInvite ? 'Do nothing' : 'Send anyway'),
        ),
        if (canInvite)
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(_NonMemberMentionChoice.invite),
            child: const Text('Invite'),
          ),
      ],
    ),
  );
}

/// Send a typing indicator over the WebSocket (fire-and-forget).
///
/// Desktop sends these as `["EVENT", signedEvent]` over the WebSocket — not
/// via HTTP. Ephemeral events like typing indicators are broadcast-only and
/// the relay doesn't persist them, so the HTTP `/api/events` endpoint may
/// silently discard them.
void _sendTypingIndicator(
  WidgetRef ref, {
  required String channelId,
  String? threadHeadId,
  String? rootId,
}) {
  try {
    final config = ref.read(relayConfigProvider);
    final nsec = config.nsec;
    if (nsec == null || nsec.isEmpty) return;

    final privkeyHex = nostr.Nip19.decode(payload: nsec).data;
    if (privkeyHex.isEmpty) return;

    final tags = <List<String>>[
      ['h', channelId],
      if (threadHeadId != null && rootId != null && rootId != threadHeadId) ...[
        ['e', rootId, '', 'root'],
        ['e', threadHeadId, '', 'reply'],
      ] else if (threadHeadId != null)
        ['e', threadHeadId, '', 'reply'],
    ];

    final event = signNostrEvent(
      kind: EventKind.typingIndicator,
      content: '',
      tags: tags,
      secretKey: privkeyHex,
    );

    // Send directly over WebSocket — fire-and-forget, matching desktop.
    final session = ref.read(relaySessionProvider.notifier);
    session.sendRaw(['EVENT', event.toMap()]);
  } catch (_) {
    // Fire-and-forget — typing indicator failure is non-fatal.
  }
}

/// Reports a send that was cancelled because the active community changed.
///
/// The send path is fire-and-forget, so a `StateError` escaping it would be
/// silent. The composer's own error line cannot carry this message either: the
/// identity change that causes the failure also resets that state on the next
/// frame, so [messenger] must be resolved before the send's first `await`.
void _reportSendCancelledByCommunitySwitch(ScaffoldMessengerState? messenger) {
  messenger?.showFeedbackSnackBar(
    const SnackBar(content: Text('Not sent. Community changed.')),
    kind: ToastKind.error,
  );
}

VoidCallback _composerEmojiAction(
  BuildContext context,
  FocusNode focusNode,
  ValueNotifier<_InputTool?> inputTool,
  ValueNotifier<_AttachmentSurface> attachmentSurface,
  ValueNotifier<bool> isEmojiPickerOpen,
  ValueChanged<String> insertEmoji,
  bool Function(ComposerGif) onGifSelected,
) => () {
  if (isEmojiPickerOpen.value) return;
  _dismissComposerKeyboard(focusNode);
  inputTool.value = null;
  attachmentSurface.value = _AttachmentSurface.closed;
  isEmojiPickerOpen.value = true;
  _showComposerEmojiPicker(context, insertEmoji, onGifSelected, () {
    if (!context.mounted) return;
    isEmojiPickerOpen.value = false;
    focusNode.requestFocus();
    // Native sheets can hide the keyboard without removing Flutter focus.
    // Wait for an unfocused draft to reconnect before showing its keyboard.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || !focusNode.hasFocus) return;
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    });
  });
};

OverlayPortalController _useComposerSuggestionPortal(BuildContext context) {
  final controller = useMemoized(OverlayPortalController.new);
  useEffect(() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) controller.show();
    });
    return null;
  }, [controller]);
  return controller;
}

/// Insert an emoji without restoring the keyboard underneath a native picker.
void _insertComposerEmoji(
  TextEditingController controller,
  FocusNode focusNode,
  String emoji, {
  required bool restoreFocus,
}) {
  final text = controller.text;
  final selection = controller.selection;
  final cursor = selection.isValid
      ? selection.baseOffset.clamp(0, text.length)
      : text.length;
  _replaceComposerRange(
    controller,
    start: cursor,
    end: cursor,
    replacement: emoji,
    caret: cursor + emoji.length,
  );
  if (restoreFocus) focusNode.requestFocus();
}

/// Replaces the `:query` before the caret with [choice] when [emojiQuery] is
/// still the active query.
void _selectComposerEmoji(
  _MarkdownEditingController controller,
  FocusNode focusNode,
  ValueNotifier<String?> emojiQuery,
  _EmojiChoice choice,
) {
  final query = _emojiQuery(controller.value);
  if (query == null || query != emojiQuery.value) return;
  final caret = controller.selection.end;
  final start = caret - query.length - 1;
  final suffix = _emojiSuffix.matchAsPrefix(controller.text, caret)!;
  _replaceComposerRange(
    controller,
    start: start,
    end: suffix.end,
    replacement: choice.text,
    caret: start + choice.text.length,
  );
  focusNode.requestFocus();
  emojiQuery.value = null;
}
