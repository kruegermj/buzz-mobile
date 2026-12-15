import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOS hands the app a `BGAppRefreshTask` over this channel, and expects an
/// answer when the refresh is done. Native calls `run` and `expire`; Dart
/// calls `attach` once its handler is installed, so a task that arrived first
/// is held natively until then.
const backgroundRefreshChannel = MethodChannel('buzz/background_refresh');

/// How long a background refresh runs before it reports what it has. iOS
/// gives a refresh task about 30 seconds in all, and ends it when they pass.
const backgroundRefreshSoftDeadline = Duration(seconds: 25);

/// How a background refresh ended.
enum BackgroundRefreshOutcome {
  /// The channel list and unread history are current.
  completed,

  /// Both settled, but reading unread history failed for some channels.
  incomplete,

  /// The soft deadline passed first.
  deadline,

  /// iOS ended the task first.
  expired,

  /// The app opened first, and its own refresh on open took over.
  opened,

  /// No one is signed in or sign-in state did not load in time, the session
  /// may not connect (an age-restricted device), or no channel list is saved,
  /// so there is nothing to refresh.
  signedOut,

  /// The relay session did not connect in time.
  unreachable,
}

/// Runs the app's ordinary refresh while iOS grants background time: connects
/// the relay session and keeps it connected until the channel list and unread
/// history, which the app loads itself on every connect, are current.
///
/// It adds no fetching of its own. Its parts are passed in so the deadline
/// and expiry rules can be tested apart from the app's providers.
class BackgroundRefresh {
  BackgroundRefresh({
    required this.holdSession,
    required this.prepare,
    required this.connect,
    required this.refresh,
    this.softDeadline = backgroundRefreshSoftDeadline,
  });

  /// Keeps the relay session from disconnecting for up to the given time, and
  /// returns the callback that ends the hold, disconnecting at once when
  /// asked rather than after the usual grace period. Reaching the time
  /// disconnects at once too.
  final void Function({bool disconnect}) Function(Duration maxHold) holdSession;

  /// Returns whether there is a session to refresh: someone is signed in and
  /// may connect, and a channel list is saved or loaded. It waits only briefly
  /// for sign-in state, and opens no socket.
  final Future<bool> Function() prepare;

  /// Connects the relay session, and returns whether it did within the time.
  final Future<bool> Function(Duration timeout) connect;

  /// Completes when the channel list and unread history have settled, and
  /// returns whether reading the history succeeded throughout. Once
  /// `stopped` returns true the run has ended, and the refresh starts no
  /// further read.
  final Future<bool> Function(bool Function() stopped) refresh;

  final Duration softDeadline;

  Completer<BackgroundRefreshOutcome>? _stop;

  /// Runs one refresh. [elapsed] is how long the task already ran before this
  /// call, which counts against the soft deadline. The session is held only
  /// once [prepare] finds something to refresh, and the hold ends before this
  /// returns, whatever the outcome.
  Future<BackgroundRefreshOutcome> run({
    Duration elapsed = Duration.zero,
  }) async {
    if (_stop != null) {
      throw StateError('A background refresh is already running');
    }
    final budget = softDeadline - elapsed;
    if (budget <= Duration.zero) return BackgroundRefreshOutcome.deadline;

    final stop = _stop = Completer<BackgroundRefreshOutcome>();
    void stopWith(BackgroundRefreshOutcome outcome) {
      if (!stop.isCompleted) stop.complete(outcome);
    }

    final deadline = Timer(
      budget,
      () => stopWith(BackgroundRefreshOutcome.deadline),
    );
    void Function({bool disconnect})? release;
    var cutOff = false;
    try {
      final outcome = await Future.any([
        _work(budget, stop, (hold) => release = hold),
        stop.future,
      ]);
      cutOff = outcome != BackgroundRefreshOutcome.completed;
      return outcome;
    } finally {
      deadline.cancel();
      // A run that ended short of a current list may have left a read out on
      // the socket. Disconnecting now means an open after it reconnects and
      // reads the list rather than keep that socket.
      release?.call(disconnect: cutOff);
      _stop = null;
    }
  }

  /// iOS is ending the task: stops the refresh now. Does nothing when none
  /// is running.
  void expire() => _stopRunning(BackgroundRefreshOutcome.expired);

  /// The app opened: stops the refresh now, and the app's own refresh on
  /// open takes over. Does nothing when none is running.
  void appOpened() => _stopRunning(BackgroundRefreshOutcome.opened);

  void _stopRunning(BackgroundRefreshOutcome outcome) {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete(outcome);
  }

  /// Runs the stages in turn. Each await may outlast the run, which by then
  /// has released the session, so a stopped run starts no later stage: a
  /// connect after that would leave a socket open with no hold to end it.
  Future<BackgroundRefreshOutcome> _work(
    Duration budget,
    Completer<BackgroundRefreshOutcome> stop,
    void Function(void Function({bool disconnect}) release) held,
  ) async {
    final startedAt = clock.stopwatch()..start();
    final signedIn = await prepare();
    if (stop.isCompleted) return stop.future;
    if (!signedIn) return BackgroundRefreshOutcome.signedOut;
    // Only now, so a run with nothing to refresh builds no session.
    held(holdSession(budget - startedAt.elapsed));
    // A run that returned has ended too, though nothing completed its stop.
    bool stopped() => stop.isCompleted || !identical(_stop, stop);
    final connected = await connect(budget - startedAt.elapsed);
    if (stop.isCompleted) return stop.future;
    if (!connected) return BackgroundRefreshOutcome.unreachable;
    return await refresh(stopped)
        ? BackgroundRefreshOutcome.completed
        : BackgroundRefreshOutcome.incomplete;
  }
}

/// Answers native's calls with [refresh], and tells native it may deliver.
///
/// Native replies to iOS only when `run` returns. A run that throws answers
/// false, so the task still ends.
Future<void> attachBackgroundRefresh(BackgroundRefresh refresh) async {
  backgroundRefreshChannel.setMethodCallHandler(
    (call) => _handleCall(refresh, call),
  );
  try {
    await backgroundRefreshChannel.invokeMethod<void>('attach');
  } on MissingPluginException {
    // No native side to wait on, as in tests of widgets that build the app.
    debugPrint('[BackgroundRefresh] no native side to attach to');
  }
}

/// Stops answering native's calls.
void detachBackgroundRefresh() =>
    backgroundRefreshChannel.setMethodCallHandler(null);

Future<Object?> _handleCall(BackgroundRefresh refresh, MethodCall call) async {
  switch (call.method) {
    case 'run':
      final arguments = call.arguments as Map<Object?, Object?>;
      final elapsed = Duration(milliseconds: arguments['elapsedMs']! as int);
      try {
        final outcome = await refresh.run(elapsed: elapsed);
        debugPrint('[BackgroundRefresh] ${outcome.name}');
        return outcome == BackgroundRefreshOutcome.completed;
      } catch (error) {
        // Native treats an error reply as a protocol bug, so a refresh that
        // failed, for example on unreadable sign-in state, answers false.
        debugPrint('[BackgroundRefresh] failed: ${error.runtimeType}');
        return false;
      }
    case 'expire':
      refresh.expire();
      return null;
    default:
      throw MissingPluginException(call.method);
  }
}
