part of 'channels_provider.dart';

/// Relay-signed notices that tag this reader when its channel list changes:
/// it was added to a channel (including a new DM) or removed from one, or one
/// of its DMs was hidden or shown on another device.
const _channelListNoticeKinds = [
  EventKind.memberAddedNotification,
  EventKind.memberRemovedNotification,
  EventKind.dmVisibility,
];

/// System notices (kind:40099) on a listed channel that change the channel
/// itself rather than its messages or members.
const _channelChangeSystemTypes = {
  'auto_join_changed',
  'channel_archived',
  'channel_auto_archived',
  'channel_deleted',
  'channel_unarchived',
  'join_role_changed',
  'purpose_changed',
  'topic_changed',
  'ttl_changed',
  'unlisted_changed',
  'visibility_changed',
};

/// How far before its roster read's start the group notices are asked for.
const _groupNoticeLookbackSeconds = 10;

/// Tracks whether the channel list may have changed since it was last read.
///
/// The list is read on every launch, resume, reconnect and pull to refresh.
/// Between those, live events say when it changed: a notice for this reader,
/// or a metadata edit or system notice on a listed channel. Each one schedules
/// a read (see [_ChannelsNotifierLiveSubscriptions._noteListChanged]).
///
/// The live subscriptions ask for no stored events (`limit: 0`), so nothing
/// sent while one is down is replayed. Each list read therefore opens the
/// notice subscription before it reads, and reopening a subscription between
/// reads schedules a read to catch up on what it missed.
extension _ChannelListChanges on ChannelsNotifier {
  /// Notes a live event on a listed channel that changes the channel itself.
  /// Returns whether it was one.
  bool _noteChannelChange(NostrEvent event) {
    final changed =
        event.kind == EventKind.nip29EditMetadata ||
        (event.kind == EventKind.systemMessage &&
            _channelChangeSystemTypes.contains(_systemMessageType(event)));
    if (changed) _noteListChanged();
    return changed;
  }

  /// Subscribes [sub] to [filter] unless already subscribed. The notifier
  /// rebuilds when the relay or identity changes, so one subscription serves
  /// its whole lifetime. A refused or failed subscription is retried with
  /// backoff. Notices sent while it was down are not replayed, so reopening
  /// it ([isRetry]) schedules a read (see
  /// [_ChannelsNotifierLiveSubscriptions._noteReopenedSubscriptions]).
  Future<void> _subscribeNotices(
    _NoticeSubscription sub,
    NostrFilter filter, {
    bool isRetry = false,
  }) async {
    if (sub.subscribed) return;
    sub.subscribed = true;
    sub.retry.cancelPending();
    final generation = ++sub.generation;
    // Group notices change only the groups, which have a read of their own:
    // none of them costs a channel list read.
    final groups = identical(sub, _groupNotices);
    var closed = false;
    try {
      final unsubscribe = await _lifecycleRef
          .read(relaySessionProvider.notifier)
          .subscribeWithStatus(
            filter,
            (event) {
              if (generation != sub.generation) return;
              if (groups) {
                _groups.noticesLiveAt = _noticeClockSeconds();
                // A notice replayed after a reconnect that was applied
                // already proves nothing new.
                if (!_groups.noteNotice(event.id)) return;
                // A notice proves a change a replica may not show yet, so
                // the roster read goes to the writer.
                _readGroupsSoon(strong: true);
                return;
              }
              _noteListChanged();
              if (event.kind == EventKind.memberAddedNotification) {
                _recheckRefusedChannel(event.channelId);
              }
            },
            onClosed: (message) {
              if (generation != sub.generation) return;
              closed = true;
              sub.unsubscribe = null;
              sub.interrupted = false;
              debugPrint(
                '[ChannelsNotifier] channel list notices closed: $message',
              );
              if (_isRelayCapacityClose(message)) {
                _retryNotices(sub, filter);
              } else {
                sub.refused = true;
              }
            },
            // RelaySession reopens a REQ the relay closed for a transient
            // reason itself, and reports it only here.
            onStatusChanged: (status) {
              if (generation != sub.generation) return;
              if (groups && status == RelaySubscriptionStatus.ready) {
                _groups.noticesLiveAt = _noticeClockSeconds();
              }
              if (status == RelaySubscriptionStatus.retrying) {
                sub.interrupted = true;
              } else if (sub.interrupted) {
                sub.interrupted = false;
                // What it missed while down is not replayed.
                if (groups) {
                  _readGroupsSoon();
                } else {
                  sub.reopened = true;
                  _scheduleListRead();
                }
              }
            },
          );
      if (generation != sub.generation || closed) {
        unsubscribe();
        return;
      }
      sub.unsubscribe = unsubscribe;
      if (isRetry) {
        sub.retry.opened();
        if (groups) {
          _readGroupsSoon();
        } else {
          sub.reopened = true;
          _scheduleListRead();
        }
      }
    } catch (error) {
      // A refusal before readiness also throws; onClosed has handled it.
      if (generation != sub.generation || sub.refused) return;
      debugPrint('[ChannelsNotifier] channel list notices failed: $error');
      _retryNotices(sub, filter);
    }
  }

  /// The viewer's own notices on every channel kind but groups, and its
  /// DM visibility snapshots.
  Future<void> _subscribeChannelListNotices(String myPk) => _subscribeNotices(
    _listNotices,
    NostrFilter(
      kinds: _channelListNoticeKinds,
      tags: {
        '#p': [myPk],
      },
      limit: 0,
    ),
  );

  /// The viewer's notices for groups, which the relay sends only to a
  /// subscription that asks for them with `#t: ["group"]`. Asked for from when
  /// they were last live ([_GroupReads.noticesLiveAt]), or from when the roster
  /// read that opens them starts on the first connection, so a change between
  /// that read and the subscription's admission, or while the connection was
  /// down, is replayed by the subscription itself. Each connection opens it
  /// afresh (see [ChannelsNotifier.build]). The few seconds of lookback cover
  /// a clock that runs a little behind the relay's; a notice already read
  /// replays as one more read of the groups.
  Future<void> _subscribeGroupNotices(String myPk) => _subscribeNotices(
    _groupNotices,
    NostrFilter(
      kinds: const [
        EventKind.memberAddedNotification,
        EventKind.memberRemovedNotification,
      ],
      tags: {
        '#p': [myPk],
        '#t': const ['group'],
      },
      since:
          (_groups.noticesLiveAt ?? _noticeClockSeconds()) -
          _groupNoticeLookbackSeconds,
    ),
  );

  /// A refused chat stays refused until a read succeeds. Being added back
  /// reads it again, as Retry would; a refusal still in force shows again.
  void _recheckRefusedChannel(String? channelId) {
    if (channelId == null) return;
    // A chat the reader left stays cached, and reading it would rebuild it
    // and subscribe again. It reads afresh when it is opened.
    final session = _lifecycleRef.read(relaySessionProvider.notifier);
    if (!session.showsChannel(channelId)) return;
    final messages = channelMessagesProvider(channelId);
    if (_lifecycleRef.exists(messages) &&
        _lifecycleRef.read(messages.notifier).isAccessDenied) {
      _lifecycleRef.invalidate(messages);
      // Typing and huddle state were refused with it. Each subscribes again
      // only if it used up its retries; one that recovered is left alone.
      final typing = channelTypingProvider(channelId);
      if (_lifecycleRef.exists(typing)) {
        _lifecycleRef.read(typing.notifier).resubscribeIfGaveUp();
      }
      final huddle = huddleLifecycleProvider(channelId);
      if (_lifecycleRef.exists(huddle)) {
        final state = _lifecycleRef.read(huddle);
        // A pending retry keeps it loading. Reloading restarts its retries.
        if (state.hasError && !state.isLoading) {
          _lifecycleRef.invalidate(huddle, asReload: true);
        }
      }
    }
  }

  void _retryNotices(_NoticeSubscription sub, NostrFilter filter) {
    sub.subscribed = false;
    sub.retry.schedule(() {
      // Disconnected: the reconnect's list read subscribes again.
      if (!_lifecycleRef.mounted ||
          _lifecycleRef.read(relaySessionProvider).status !=
              SessionStatus.connected) {
        return;
      }
      unawaited(_subscribeNotices(sub, filter, isRetry: true));
    });
  }

  void _clearChannelListNotices() {
    _listNotices.clear();
    _groupNotices.clear();
  }
}

/// One live notice subscription of the channel list and how it recovers.
class _NoticeSubscription {
  void Function()? unsubscribe;
  bool subscribed = false;
  // Refused for good, so left alone until the next connection.
  bool refused = false;
  // Closed by the relay and being reopened by RelaySession itself.
  bool interrupted = false;
  // Reopened by a retry since the last list read was due.
  bool reopened = false;
  int generation = 0;
  final retry = _Backoff();

  /// A new connection retries what was refused at once.
  void onConnected() {
    retry.cancel();
    if (refused) {
      refused = false;
      subscribed = false;
    }
  }

  void clear() {
    generation++;
    retry.cancel();
    reopened = false;
    interrupted = false;
    refused = false;
    unsubscribe?.call();
    unsubscribe = null;
    subscribed = false;
  }
}

/// Whether the relay closed a REQ for lack of capacity, which can clear on
/// its own. Its other terminal reasons (`restricted:`, `invalid:` and so on)
/// cannot succeed unchanged on this connection, so those REQs are not retried.
bool _isRelayCapacityClose(String message) =>
    message.trim().toLowerCase().startsWith('error: too many subscriptions');

String? _systemMessageType(NostrEvent event) {
  try {
    final content = jsonDecode(event.content);
    return content is Map ? content['type'] as String? : null;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}
