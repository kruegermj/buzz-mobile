import 'dart:async';
import 'dart:math';

/// Retries a failed subscription or read after a jittered backoff that starts
/// at 5s and doubles up to 5 minutes, until it succeeds or is torn down.
class Backoff {
  static const _baseDelayMs = 5000;
  static const _maxDelayMs = 300000;
  // How long a reopened subscription must stay up to restart the backoff.
  static const _stableAfter = Duration(minutes: 1);
  static final _random = Random();

  Timer? _timer;
  Timer? _stableTimer;
  var _attempts = 0;

  /// Whether a retry is waiting for its backoff.
  bool get pending => _timer != null;

  /// Runs [retry] after the next backoff, unless one is already pending.
  void schedule(void Function() retry) {
    _stableTimer?.cancel();
    _stableTimer = null;
    if (_timer != null) return;
    final backoffMs = min(_baseDelayMs << min(_attempts, 6), _maxDelayMs);
    _attempts++;
    _timer = Timer(
      Duration(
        milliseconds: (backoffMs * (0.75 + _random.nextDouble() * 0.5)).round(),
      ),
      () {
        _timer = null;
        retry();
      },
    );
  }

  /// Drops a pending retry and keeps the backoff, for an attempt made sooner.
  void cancelPending() {
    _timer?.cancel();
    _timer = null;
  }

  /// Notes a reopened subscription. Its backoff restarts only once it has
  /// stayed up for a minute, so a relay that admits a REQ and then closes it
  /// keeps backing off.
  void opened() {
    _stableTimer?.cancel();
    _stableTimer = Timer(_stableAfter, () {
      _stableTimer = null;
      _attempts = 0;
    });
  }

  /// Drops a pending retry and restarts the backoff.
  void cancel() {
    cancelPending();
    _stableTimer?.cancel();
    _stableTimer = null;
    _attempts = 0;
  }
}
