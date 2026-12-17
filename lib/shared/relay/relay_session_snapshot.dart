part of 'relay_session.dart';

extension on RelaySessionNotifier {
  Future<List<NostrEvent>> _fetchReadStateSnapshot({
    required Duration timeout,
  }) async {
    if (_disposed || _ageRestricted) {
      throw StateError('Relay session is unavailable');
    }
    final generation = _contextGeneration;
    final config = _snapshotConfig;
    final nsec = config.nsec;
    if (nsec == null || nsec.isEmpty) {
      throw StateError('Snapshot requires a signing identity');
    }
    final viewer = nostr.Keys(nsec).public;
    void checkContext() {
      if (_disposed ||
          _ageRestricted ||
          generation != _contextGeneration ||
          _snapshotConfig.baseUrl != config.baseUrl ||
          _snapshotConfig.nsec != nsec) {
        throw StateError('Snapshot belongs to a retired session');
      }
    }

    final origin = Uri.parse(config.baseUrl);
    // The relay's document is shared with its signing key's lookup: one
    // request per session context, however many read it.
    final info = await _relayDocument(timeout: timeout);
    checkContext();
    final descriptor = info['read_state_snapshot'];
    final community = readStateSnapshotCommunity(descriptor);
    final url = origin.resolve('/query');
    final body = utf8.encode(
      jsonEncode([
        {
          'kinds': [30078],
          'authors': [viewer],
          'read_state_snapshot': 1,
        },
      ]),
    );
    checkContext();
    final request = http.Request('POST', url)
      ..bodyBytes = body
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Authorization': buildNip98AuthHeader(
          method: 'POST',
          url: url.toString(),
          bodyBytes: body,
          nsec: nsec,
        ),
      });
    final response = await _sendRelayHttp(
      request,
      readStateSnapshotMaxEnvelopeBytes,
      timeout: timeout,
      config: config,
      generation: generation,
      checkContext: checkContext,
      query: true,
    );
    // Inflating, parsing and Schnorr verification must not block Flutter's
    // UI isolate.
    final List<NostrEvent> events;
    try {
      events = await _snapshotDecoder((
        bytes: response.bodyBytes,
        contentType: response.headers['content-type'],
        viewer: viewer,
        community: community,
      ));
    } catch (error, stackTrace) {
      // A retired session reports that, not whatever its bytes decoded to.
      checkContext();
      _diagnostics.reportError(
        error,
        stackTrace,
        operation: DiagnosticOperation.relayQuery,
      );
      rethrow;
    }
    checkContext();
    return events;
  }

  void _activateRateLimitGateFromHttpError(String body) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    final message = decoded['error'];
    if (message is! String ||
        classifyRelayClosed(message) != RelayClosedClass.rateLimited) {
      return;
    }
    _rateLimitGate.activate(parseRateLimitRetrySeconds(message));
  }
}
