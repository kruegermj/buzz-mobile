import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'relay.dart';
import 'relay_author_provider.dart';

/// The community's NIP-11 document as its profile discovery last read it, or
/// null until it has read one in this community. Discovery already downloads
/// the document on each connection, so what else needs from it (such as the
/// groups a relay routes) reads it here rather than asking the relay again.
/// A document read for another community never lands here, and switching
/// community forgets the answer until the new relay's own arrives.
class RelayDocumentNotifier extends Notifier<RelayInformation?> {
  late String _baseUrl;

  @override
  RelayInformation? build() {
    _baseUrl = ref.watch(
      relayConfigProvider.select((config) => config.baseUrl),
    );
    return null;
  }

  /// Keeps [document], read from [baseUrl], when that is still this
  /// community's relay. An answer that changes nothing notifies no one.
  void update(String baseUrl, Object? document) {
    if (baseUrl != _baseUrl) return;
    final next = RelayInformation.fromJson(document);
    if (next != state) state = next;
  }
}

final relayDocumentProvider =
    NotifierProvider<RelayDocumentNotifier, RelayInformation?>(
      RelayDocumentNotifier.new,
    );
