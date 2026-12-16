import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'nostr_models.dart';
import 'relay_author_provider.dart';
import 'relay_provider.dart';
import 'relay_session.dart';

/// The active relay did not say which key signs its own events.
class RelaySignerUnavailable implements Exception {
  const RelaySignerUnavailable();

  @override
  String toString() => 'The relay did not advertise its signing key';
}

/// The key the active relay signs its own events with: NIP-11 `self`, read
/// once per relay. Read it with [readRelaySigner], which forgets a failure so
/// the next read asks the relay again.
final relaySignerProvider = FutureProvider<String>(
  (ref) async {
    final relay = ref.watch(relayConfigProvider.select((c) => c.baseUrl));
    final key = await ref.watch(relayAuthorProvider(relay).future);
    if (key == null) throw const RelaySignerUnavailable();
    return key;
  },
  // A failure is reported at once and retried by the next read, not held
  // in a retry loop that leaves every member list read waiting.
  retry: (_, _) => null,
);

/// The active relay's signing key. A read that can't learn it fails rather
/// than trusting an event from an unknown signer, and the failure isn't
/// kept: the next read asks the relay again, whoever saw the failure.
Future<String> readRelaySigner(Ref ref) async {
  // Listening, not just reading, keeps the NIP-11 read active while it
  // retries a dropped connection; an unlistened provider is paused.
  var reading = ref.listen(relaySignerProvider, (_, _) {});
  final earlier = reading.read();
  if (earlier is AsyncError && !earlier.isLoading) {
    // An earlier failure whose reader was disposed before it could clear
    // it. The caller is surely mounted here, so clear it now.
    reading.close();
    _forgetRelaySigner(ref);
    reading = ref.listen(relaySignerProvider, (_, _) {});
  }
  var failed = false;
  try {
    return await ref.read(relaySignerProvider.future);
  } catch (_) {
    failed = true;
    rethrow;
  } finally {
    // Stop listening first, so forgetting the failure doesn't start a new
    // read nobody asked for.
    reading.close();
    if (failed && ref.mounted) _forgetRelaySigner(ref);
  }
}

/// A relay key read that outlived its relay: the session moved to another
/// community while the key loaded.
class RelaySignerSuperseded implements Exception {
  const RelaySignerSuperseded();

  @override
  String toString() => 'The relay changed while its signing key loaded';
}

/// [readRelaySigner] for a read about to go through [session]. A community
/// switch rebuilds the session in place, and a backgrounded app runs no frame
/// to rebuild the reader, so a read begun for one community could otherwise
/// ask the next community's relay about a channel it never had. Fails if the
/// session moved to another relay while the key loaded.
Future<String> readRelaySignerFor(Ref ref, RelaySessionNotifier session) async {
  final began = session.relayUrl;
  final relay = await readRelaySigner(ref);
  if (session.relayUrl != began) throw const RelaySignerSuperseded();
  return relay;
}

/// Drops a failed signer and the NIP-11 reply it was built on, which is
/// cached as a value even when it was refused or had no key.
void _forgetRelaySigner(Ref ref) => ref
  ..invalidate(relayAuthorProvider(ref.read(relayConfigProvider).baseUrl))
  ..invalidate(relaySignerProvider);

/// Whether [event] is a kind:39002 member list signed by [relay].
///
/// A Buzz relay signs every member list itself, so a list signed by any
/// other key says nothing about who is in a channel.
bool isRelayMemberList(NostrEvent event, String relay) =>
    event.kind == 39002 && event.pubkey == relay;
