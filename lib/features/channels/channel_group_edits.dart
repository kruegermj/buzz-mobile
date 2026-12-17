part of 'channels_provider.dart';

/// The follow of the groups' metadata edits (kind:9002), one subscription per
/// chunk of group ids, and the reads its registrations and edits ask for.
extension _ChannelGroupEdits on ChannelsNotifier {
  /// Keeps one metadata-edit subscription per chunk of [ids]: an admin edit
  /// (kind:9002) on a group the viewer is in, which makes the relay send its
  /// metadata again, reads the groups again. Cheap: it names only the viewer's
  /// own groups, replays nothing, and follows the set as it changes. One the
  /// relay closes for capacity is retried with backoff, as the notice
  /// subscriptions are; one it refuses for another reason would be refused
  /// again, so the next group read (each launch, resume, reconnect and change)
  /// is what tries it afresh.
  Future<void> _syncGroupEdits(
    Set<String> ids, {
    bool reopening = false,
    _ChannelRefreshFence? fence,
  }) async {
    var opened = false;
    final generation = ++_groups.editsGeneration;
    _groups.wanted = ids;
    final desired = {
      for (final chunk in chunkChannelIdsForLiveSubscriptions(ids))
        _liveChunkKey(chunk): chunk,
    };
    _groups.wantedKeys = desired.keys.toSet();
    for (final key in _groups.edits.keys.toList()) {
      if (!desired.containsKey(key)) _groups.edits.remove(key)?.call();
    }
    final session = _lifecycleRef.read(relaySessionProvider.notifier);
    for (final MapEntry(key: key, value: chunk) in desired.entries) {
      // A newer sync has replaced the groups: what is left of this one's
      // chunks is its to open, not this one's.
      if (generation != _groups.editsGeneration) return;
      // A read that a community switch retired opens no more follows (the
      // teardown has cleared the ones it had).
      if (fence != null && !fence.isCurrent) return;
      if (_groups.edits.containsKey(key)) continue;
      void Function() stop = () {};
      void stopped() => stop();
      _groups.edits[key] = stopped;
      var closed = false;
      try {
        stop = await session.subscribeWithStatus(
          NostrFilter(
            kinds: const [EventKind.nip29EditMetadata],
            tags: {'#h': chunk},
            limit: 0,
          ),
          (_) => _readGroupsSoon(edited: true),
          onClosed: (message) {
            closed = true;
            if (identical(_groups.edits[key], stopped)) {
              _groups.edits.remove(key);
              if (_isRelayCapacityClose(message)) _retryGroupEdits();
            }
          },
          // Every registration on a connection (the first, one the relay
          // admitted after the wait, each replay on a new connection) says
          // an edit before it may be in no read and not in the stream: it
          // counts as an edit heard, so the metadata read that has not asked
          // yet goes to the writer, and one that has is followed by another.
          // With none running, one starts.
          onStatusChanged: (status) {
            if (status != RelaySubscriptionStatus.ready) return;
            _groups.editsHeard++;
            if (_groups.readsInFlight == 0) _readGroupsSoon();
          },
        );
        opened = true;
        final current = identical(_groups.edits[key], stopped);
        if (!_lifecycleRef.mounted ||
            !current ||
            !_groups.wantedKeys.contains(key)) {
          stop();
          if (current) _groups.edits.remove(key);
        }
      } catch (error) {
        if (identical(_groups.edits[key], stopped)) {
          _groups.edits.remove(key);
          if (!closed) _retryGroupEdits();
        }
        debugPrint('[ChannelsNotifier] group edits failed: $error');
      }
      if (!_lifecycleRef.mounted) return;
    }
    if (generation == _groups.editsGeneration) _groups.editsRetry.opened();
    // Edits sent while it was down are not replayed: a reopening reads the
    // groups, as the notice subscriptions' does.
    if (reopening && opened) _readGroupsSoon(edited: true);
  }

  /// Reopens the edit follows the relay closed for capacity, on a backoff of
  /// their own. Come due in the background or offline it waits, as the group
  /// reads' retries do ([_resumeGroupRetry]).
  void _retryGroupEdits() {
    _groups.editsRetry.schedule(_reopenGroupEdits);
  }

  void _reopenGroupEdits() {
    if (!_lifecycleRef.mounted) return;
    if (!_lifecycleRef.read(appForegroundProvider) ||
        _lifecycleRef.read(relaySessionProvider).status !=
            SessionStatus.connected) {
      _groups.editsDue = true;
      return;
    }
    _groups.editsDue = false;
    unawaited(
      _syncGroupEdits(_groups.wanted, reopening: true, fence: _groups.fence),
    );
  }

  void _clearGroupEdits() {
    _groups.editsGeneration++;
    _groups.editsDue = false;
    _groups.wanted = const {};
    _groups.wantedKeys = const {};
    _groups.editsRetry.cancel();
    for (final stop in _groups.edits.values.toList()) {
      stop();
    }
    _groups.edits.clear();
  }
}
