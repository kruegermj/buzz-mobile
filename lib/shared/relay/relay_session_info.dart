part of 'relay_session.dart';

/// The relay's NIP-11 document for one session context, fetched once and
/// shared by everything that needs it: the read-state snapshot's discovery
/// and the relay's signing key.
class _RelayInfo {
  ({int generation, String baseUrl, Future<Map<String, dynamic>> document})?
  fetch;

  /// The context's one backoff, so a single run serves every read in it
  /// rather than one per read or channel.
  ({int generation, Object run})? retry;
  Timer? retryTimer;

  /// Changes on every reset (a reconnect or the end of a context), so a
  /// document read begun before one can't publish or return its key after.
  int epoch = 0;

  void reset() {
    epoch++;
    fetch = null;
    retry = null;
    retryTimer?.cancel();
    retryTimer = null;
  }
}

/// Waits between this context's retries of a failed document read. Few and
/// capped: past them, the next read that needs the key asks again itself.
const _relayInfoRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 6),
  Duration(seconds: 15),
];

const _relayInfoDefaultTimeout = Duration(seconds: 8);
const _relayInfoMaxBytes = 64 * 1024;

extension on RelaySessionNotifier {
  /// The document, fetched at most once per context while it succeeds. A
  /// failure is not kept: the next ask fetches again. Everyone waiting shares
  /// one request, bounded by the first asker's [timeout].
  Future<Map<String, dynamic>> _relayDocument({required Duration timeout}) {
    final generation = _relayInfo.epoch;
    final config = _snapshotConfig;
    final held = _relayInfo.fetch;
    if (held != null &&
        held.generation == generation &&
        held.baseUrl == config.baseUrl) {
      return held.document;
    }
    final document = _fetchRelayDocument(
      config,
      generation,
      _contextGeneration,
      timeout,
    );
    final entry = (
      generation: generation,
      baseUrl: config.baseUrl,
      document: document,
    );
    _relayInfo.fetch = entry;
    document.then(
      (info) {
        final key = _relaySignerOf(info);
        if (key != null && !_disposed && generation == _relayInfo.epoch) {
          _publishRelaySigner(key);
        }
      },
      onError: (Object _) {
        if (identical(_relayInfo.fetch, entry)) _relayInfo.fetch = null;
      },
    );
    return document;
  }

  Future<Map<String, dynamic>> _fetchRelayDocument(
    RelayConfig config,
    int generation,
    int contextGeneration,
    Duration timeout,
  ) async {
    void checkContext() {
      if (_disposed ||
          _ageRestricted ||
          generation != _relayInfo.epoch ||
          contextGeneration != _contextGeneration ||
          _snapshotConfig.baseUrl != config.baseUrl) {
        throw StateError('Relay information belongs to a retired session');
      }
    }

    checkContext();
    final request = http.Request('GET', Uri.parse(config.baseUrl).resolve('/'))
      ..headers['Accept'] = 'application/nostr+json';
    final response = await _sendRelayHttp(
      request,
      _relayInfoMaxBytes,
      timeout: timeout,
      config: config,
      generation: contextGeneration,
      checkContext: checkContext,
    );
    final info = jsonDecode(
      relayResponseText(
        response.bodyBytes,
        response.headers['content-type'],
        maxInflatedBytes: _relayInfoMaxBytes,
      ),
    );
    return info is Map<String, dynamic> ? info : const {};
  }

  /// One bounded HTTP exchange with the relay as the session's identity. Only
  /// the `/query` POST is a [RelayCall.query]; the discovery GET is not.
  Future<http.Response> _sendRelayHttp(
    http.Request request,
    int maxBytes, {
    required Duration timeout,
    required RelayConfig config,
    required int generation,
    required void Function() checkContext,
    bool query = false,
  }) async {
    final response = await _httpQueryClient.sendBounded(
      request,
      maxBytes: maxBytes,
      timeout: timeout,
      call: query ? RelayCall.query : null,
      decorate: (client, active) => HostedRelayHttpClient(
        _snapshotAuth,
        config,
        inner: client,
        canSend: () =>
            active() && !_disposed && generation == _contextGeneration,
      ),
    );
    checkContext();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final text = relayResponseText(
        response.bodyBytes,
        response.headers['content-type'],
        maxInflatedBytes: maxBytes,
      );
      _activateRateLimitGateFromHttpError(text);
      throw query
          ? RelayQueryException(response.statusCode, text)
          : RelayException(response.statusCode, text);
    }
    return response;
  }

  /// The key the active relay signs its own events with: NIP-11 `self`.
  /// Throws [RelaySignerUnavailable] if it can't be learned within [timeout]
  /// (default 8 seconds, as long as a history read), and
  /// [RelaySignerSuperseded] if the session moved to another context (a
  /// community switch or rebuild) while waiting.
  Future<String> _relaySigner({Duration? timeout}) async {
    final wait = timeout ?? _relayInfoDefaultTimeout;
    // The document's epoch: a reconnect or a new context changes it, so a key
    // from a read begun before either is never returned.
    final generation = _relayInfo.epoch;
    try {
      final info = await _relayDocument(timeout: wait).timeout(wait);
      if (generation != _relayInfo.epoch) throw const RelaySignerSuperseded();
      final key = _relaySignerOf(info);
      if (key != null) return key;
      // A reply without a key is not kept either: the relay may only be
      // serving a stale copy.
      if (_relayInfo.fetch?.generation == generation) _relayInfo.fetch = null;
    } on RelaySignerSuperseded {
      rethrow;
    } catch (error) {
      if (generation != _relayInfo.epoch) throw const RelaySignerSuperseded();
      _retryRelayDocument(generation);
      throw RelaySignerUnavailable(cause: error);
    }
    _retryRelayDocument(generation);
    throw const RelaySignerUnavailable();
  }

  String? _relaySignerOf(Map<String, dynamic> info) {
    final key = info['self'];
    return key is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(key)
        ? key
        : null;
  }

  /// Asks for the document again after a failed read of the key, with capped
  /// backoff and one run per context, so readers don't each need their own
  /// retries. Stops once the key is learned, the context changes or the
  /// session is disposed.
  void _retryRelayDocument(int generation) {
    if (_relayInfo.retry?.generation == generation) return;
    final run = Object();
    _relayInfo.retry = (generation: generation, run: run);
    bool current() =>
        !_disposed &&
        generation == _relayInfo.epoch &&
        identical(_relayInfo.retry?.run, run);
    var attempt = 0;
    void schedule() {
      if (attempt >= _relayInfoRetryDelays.length) return;
      _relayInfo.retryTimer = _retryTimerFactory(
        _relayInfoRetryDelays[attempt++],
        () async {
          if (!current()) return;
          try {
            final info = await _relayDocument(
              timeout: _relayInfoDefaultTimeout,
            );
            if (_relaySignerOf(info) != null) return;
            if (_relayInfo.fetch?.generation == generation) {
              _relayInfo.fetch = null;
            }
          } catch (_) {
            // Not learned yet: the next attempt asks again.
          }
          if (current()) schedule();
        },
      );
    }

    schedule();
  }
}

extension on RelaySessionNotifier {
  /// Forgets the document and the key it gave, for a reconnect or the end of
  /// a context.
  void _resetRelayInfo() {
    _relayInfo.reset();
    _publishRelaySigner(null);
  }
}
