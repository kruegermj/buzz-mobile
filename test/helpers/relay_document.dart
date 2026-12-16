import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/relay/relay_document.dart';
import 'package:hooks_riverpod/misc.dart' show Override;

class _FixedRelayDocument extends RelayDocumentNotifier {
  _FixedRelayDocument(this.document);
  final Future<RelayInformation> Function() document;

  @override
  RelayInformation? build() {
    document().then((info) {
      if (ref.mounted) state = info;
    });
    return super.build();
  }
}

/// The community's NIP-11 document as [document] gives it, once it does:
/// until then, no document has been read. Asked again for each launch.
Override relayDocumentOverride(Future<RelayInformation> Function() document) =>
    relayDocumentProvider.overrideWith(() => _FixedRelayDocument(document));
