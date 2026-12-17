import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../crypto/event_signing.dart';
import 'nostr_models.dart';

/// The key the active relay signs its own events with (NIP-11 `self`), once
/// the session has learned it for its current context; null until then. The
/// session sets and clears it (a new context, a reconnect, a disposal), and
/// reads ask the session itself via `RelaySessionNotifier.relaySigner`. This
/// is only for a reader that must react when the key arrives, so a rebuild or
/// a reconnect never rebuilds a watcher of the whole session state.
final relaySignerKeyProvider =
    NotifierProvider<RelaySignerKeyNotifier, String?>(
      RelaySignerKeyNotifier.new,
    );

class RelaySignerKeyNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Writing the key it already holds notifies no one.
  void set(String? key) {
    if (ref.mounted && state != key) state = key;
  }
}

/// Whether [event] is a kind:39002 member list signed by [relay].
///
/// A Buzz relay signs every member list itself, so a list signed by any
/// other key says nothing about who is in a channel.
bool isRelayMemberList(NostrEvent event, String relay) =>
    event.kind == 39002 && event.pubkey == relay;

/// Runs member-list signature checks off the UI isolate. Tests run them in
/// place, since fake time never delivers another isolate's result.
@visibleForTesting
Future<Set<String>> Function(Set<String> Function() checks)
debugRunMemberListChecks = (checks) => Isolate.run(checks);

/// The member lists among [events] that [relay] really signed: the right kind
/// and author, and a valid event id and Schnorr signature. A list that only
/// claims the relay's key changes nothing. Signatures are checked off the UI
/// isolate.
Future<List<NostrEvent>> relayMemberLists(
  Iterable<NostrEvent> events,
  String relay,
) async {
  final candidates = [
    for (final event in events)
      if (isRelayMemberList(event, relay)) event,
  ];
  if (candidates.isEmpty) return const [];
  final authentic = await _authenticIds(candidates);
  return [
    for (final event in candidates)
      if (authentic.contains(event.id)) event,
  ];
}

// Its own function, so the isolate's closure captures only [events].
Future<Set<String>> _authenticIds(List<NostrEvent> events) =>
    debugRunMemberListChecks(
      () => {
        for (final event in events)
          if (_isAuthentic(event)) event.id,
      },
    );

bool _isAuthentic(NostrEvent event) {
  try {
    verifiedNostrEventFromJson(jsonEncode(event.toJson()));
    return true;
  } catch (_) {
    return false;
  }
}
