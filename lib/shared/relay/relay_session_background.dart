part of 'relay_session.dart';

extension _RelaySessionBackgroundWork on RelaySessionNotifier {
  /// Reconnects on returning to the foreground, unless the socket stayed open
  /// through a short absence or for background work.
  void _resumeFromBackground(SessionStatus status, Ref ref) {
    _paused = false;
    final backgroundedAt = _backgroundedAt;
    _backgroundedAt = null;
    _backgroundGraceTimer?.cancel();
    _backgroundGraceTimer = null;

    final backgroundedLongEnoughToRequireReconnect =
        backgroundedAt != null &&
        _now().difference(backgroundedAt) >=
            RelaySessionNotifier._backgroundGraceDuration;
    // Keep a socket held open for background work: an OK may still come.
    final heldOpen = _socketKeepingHolds > 0 && _socketConnected;
    if ((heldOpen || !backgroundedLongEnoughToRequireReconnect) &&
        status == SessionStatus.connected) {
      return;
    }
    // A return from a brief inactive spell (Control Center) keeps an attempt
    // a network change just started, or its spread-out wait.
    if (backgroundedAt == null &&
        (_liveness.networkAttempt || _liveness.spreadReconnect)) {
      return;
    }

    // Cancel any in-flight reconnect backoff timer so we reconnect immediately
    // instead of waiting for the (possibly large) exponential delay. This
    // attempt replaces any a network change started.
    _endNetworkReconnect();
    _reconnectTimer?.cancel();
    _reconnectDelayMs = RelaySessionNotifier._baseReconnectDelayMs;
    final config = ref.read(relayConfigProvider);
    _connect(config);
  }

  /// Keeps the background grace period from disconnecting the session while
  /// the app does work in the background, such as sending a notification
  /// reply. Returns a callback that ends the hold; it also ends by itself
  /// after [maxHold]. When the last hold ends in the background, the usual
  /// grace period starts again, or with `disconnect`, the session disconnects
  /// at once.
  ///
  /// A hold that doesn't [keepSocket] keeps the socket only for its work,
  /// as a background refresh does: an open replaces the socket as after any
  /// long absence, and reaching [maxHold] disconnects at once.
  ///
  /// A grace disconnect already waiting on its before-pause callbacks checks
  /// for holds before it disconnects, so it can't cut off work that started
  /// after it began.
  void Function({bool disconnect}) _holdForBackgroundWork(
    Duration maxHold,
    bool keepSocket,
  ) {
    _backgroundWorkHolds++;
    if (keepSocket) _socketKeepingHolds++;
    var released = false;
    late final Timer limit;
    void release({bool disconnect = false}) {
      if (released) return;
      released = true;
      limit.cancel();
      _backgroundWorkHolds--;
      if (keepSocket) _socketKeepingHolds--;
      if (_backgroundWorkHolds > 0 || _backgroundedAt == null || _paused) {
        return;
      }
      if (disconnect) {
        _backgroundGraceTimer?.cancel();
        unawaited(_pauseAfterCallbacks());
      } else {
        onAppPaused();
      }
    }

    limit = Timer(maxHold, () => release(disconnect: !keepSocket));
    return release;
  }

  Future<void> _pauseAfterCallbacks() async {
    final callbacks = _beforePauseCallbacks.values.toList();
    try {
      await Future.wait(callbacks.map((callback) => callback()));
    } catch (error) {
      debugPrint('Background cleanup failed: $error');
    }
    if (_backgroundedAt != null && _backgroundWorkHolds == 0) _pauseNow();
  }

  /// Connects for background work and waits up to [timeout] until the session
  /// can publish. Returns whether it can, and calls [onConnect] when it opens
  /// the connection itself. Hold the session with
  /// [_holdForBackgroundWork] first, or the grace period may disconnect it.
  ///
  /// Joins a connect that is under way instead of adding one. A session built
  /// a moment ago, as at a launch in the background, queues its own connect,
  /// so this lets that run before it looks.
  Future<bool> _connectForBackgroundWork(
    Duration timeout,
    SessionStatus Function() status,
    Ref ref,
    void Function()? onConnect,
  ) async {
    await Future<void>.value();
    if (_disposed) return false;
    if (_socketConnected) return true;
    // A connection the relay refused for good stays down until the app opens
    // or its settings change, as for any retry.
    if (_authorizationDenied && status() == SessionStatus.disconnected) {
      return false;
    }
    if (_paused ||
        _reconnectTimer?.isActive == true ||
        status() == SessionStatus.disconnected) {
      _paused = false;
      _endNetworkReconnect();
      _reconnectTimer?.cancel();
      _reconnectDelayMs = RelaySessionNotifier._baseReconnectDelayMs;
      onConnect?.call();
      unawaited(_connect(ref.read(relayConfigProvider)));
    }
    var timedOut = false;
    await Future.doWhile(() async {
      if (_socketConnected || _disposed || timedOut) return false;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return true;
    }).timeout(timeout, onTimeout: () => timedOut = true);
    return _socketConnected;
  }
}

/// The session's background work holds, for the work that holds it.
extension RelaySessionBackgroundHolds on RelaySessionNotifier {
  /// How many holds from [RelaySessionNotifier.holdForBackgroundWork] are
  /// active.
  int get backgroundWorkHolds => _backgroundWorkHolds;
}
