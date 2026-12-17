part of 'relay_session.dart';

extension on RelaySessionNotifier {
  /// POSTs [payload] as JSON to relay [path] with NIP-98 auth and decodes
  /// the event array it answers.
  Future<List<NostrEvent>> _postForEvents(
    Ref ref,
    String path,
    Object payload, {
    required Duration timeout,
  }) async {
    if (_disposed || _ageRestricted) {
      throw StateError('Relay session is unavailable');
    }
    final generation = _contextGeneration;
    final config = ref.read(relayConfigProvider);
    final url = Uri.parse(config.baseUrl).resolve(path).toString();
    final bodyBytes = utf8.encode(jsonEncode(payload));
    // Reuse the session transport on success. A timeout rotates immediately
    // for new queries, then closes the retired client after its peers finish.
    final response = await _httpQueryClient.post(
      Uri.parse(url),
      headers: {
        'Authorization': buildNip98AuthHeader(
          method: 'POST',
          url: url,
          bodyBytes: bodyBytes,
          nsec: config.nsec,
          pubkey: ref.read(myPubkeyProvider),
        ),
        'Content-Type': 'application/json',
      },
      body: bodyBytes,
      timeout: timeout,
      decorate: (client, active) => HostedRelayHttpClient(
        ref.read(hostedRelayAuthProvider),
        config,
        inner: client,
        canSend: () =>
            active() && !_disposed && generation == _contextGeneration,
      ),
    );
    bool retired() =>
        _disposed || _ageRestricted || generation != _contextGeneration;
    if (retired()) {
      throw StateError('Relay query belongs to a retired session');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = relayResponseText(
        response.bodyBytes,
        response.headers['content-type'],
      );
      _activateRateLimitGateFromHttpError(body);
      throw RelayQueryException(response.statusCode, body);
    }
    // Decoding runs off the UI isolate, so the session can retire meanwhile.
    // A retired session reports that, not whatever its bytes decoded to.
    final List<NostrEvent> events;
    try {
      events = await _queryDecoder(response);
    } catch (error, stackTrace) {
      if (retired()) {
        throw StateError('Relay query belongs to a retired session');
      }
      _diagnostics.reportError(
        error,
        stackTrace,
        operation: DiagnosticOperation.relayQuery,
      );
      rethrow;
    }
    if (retired()) {
      throw StateError('Relay query belongs to a retired session');
    }
    return events;
  }
}
