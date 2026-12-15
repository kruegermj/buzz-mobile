part of '../message_content.dart';

/// A [maxLines] preview of a message for list rows such as the inbox and
/// search results.
///
/// The preview is one [Text.rich] built by [messagePreviewPieces], not
/// parsed Markdown: mentions, channels and custom emoji keep their chips,
/// links show their label and media shows its kind. Opening the row shows the
/// message in full.
class MessagePreview extends HookConsumerWidget {
  final String content;
  final Map<String, String> mentionNames;
  final Map<String, String> mentionLabels;
  final Set<String> agentMentionPubkeys;
  final List<List<String>> tags;
  final int maxLines;
  final TextStyle? baseStyle;
  final TextAlign? textAlign;

  /// Draws links as links that open their target, as in the thread view.
  final bool openLinks;

  /// Compact lists can keep resolved mentions and channels inline.
  final bool plainReferences;

  /// Opens a channel link; without it, the deep-link dispatcher does.
  final void Function(String channelId)? onChannelTap;

  const MessagePreview({
    super.key,
    required this.content,
    this.mentionNames = const {},
    this.mentionLabels = const {},
    this.agentMentionPubkeys = const {},
    this.tags = const [],
    this.maxLines = 2,
    this.baseStyle,
    this.textAlign,
    this.openLinks = false,
    this.plainReferences = false,
    this.onChannelTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style =
        baseStyle ??
        context.textTheme.bodyMedium?.copyWith(color: context.colors.onSurface);
    final mentionPubkeys = loadMentionProfiles(ref, tags, mentionNames);
    final groupNames = _groupMentionNames(ref, tags);
    final names = groupNames.isEmpty
        ? mentionNames
        : {...mentionNames, ...groupNames};
    final channelNames = ref.watch(channelIdsByNameProvider);
    final palette = ref.watch(customEmojiListProvider);
    final pieces = useMemoized(
      () {
        final kept = messagePreviewSource(content, maxLines: maxLines);
        final source = openLinks ? _linkedSource(kept) : kept;
        return messagePreviewPieces(
          normalizeBareLinks(source),
          maxLines: maxLines,
          mentionBindings: renderedMentionBindings(
            source,
            names,
            mentionPubkeys,
          ),
          mentionNames: names,
          mentionLabels: mentionLabels,
          customEmoji: _referencedCustomEmoji(
            source,
            _mergeCustomEmoji(customEmojiFromTags(tags), palette),
          ),
          channelNames: channelNames,
          imetaByUrl: {
            for (final entry in parseImetaTags(tags).entries)
              normalizeMarkdownDestination(entry.key): entry.value,
          },
          links: openLinks,
        );
      },
      [
        content,
        tags,
        maxLines,
        mentionNames,
        // Group handles, as a value: the map itself is new on each build.
        [for (final e in groupNames.entries) '${e.key}=${e.value}'].join(','),
        mentionLabels,
        channelNames,
        palette,
        openLinks,
      ],
    );
    final channelTap = useRef(onChannelTap)..value = onChannelTap;
    final recognizers = useMemoized(
      () => {
        // Equal links share one recognizer, so none is created and dropped.
        for (final piece in pieces.whereType<PreviewLink>().toSet())
          // Files on the relay stay readable text until the shared
          // attachment opener bounds its download.
          if (!ref.read(mediaGetAuthServiceProvider).isRelayMediaUrl(piece.url))
            piece: TapGestureRecognizer()
              ..onTap = () =>
                  unawaited(_openLink(ref, piece, channelTap.value)),
      },
      [pieces],
    );
    useEffect(
      () => () {
        for (final recognizer in recognizers.values) {
          recognizer.dispose();
        }
      },
      [recognizers],
    );
    if (pieces.isEmpty) return const SizedBox.shrink();

    final agents = {for (final key in agentMentionPubkeys) key.toLowerCase()};
    final mutedStyle = style?.copyWith(color: context.colors.onSurfaceVariant);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          for (final piece in pieces)
            switch (piece) {
              PreviewText(:final text, :final emphasis) => TextSpan(
                text: text,
                style: _emphasisStyle(emphasis),
              ),
              PreviewLink(
                :final label,
                :final url,
                :final message,
                :final emphasis,
              ) =>
                TextSpan(
                  // An untappable link keeps its destination readable.
                  text: message == null
                      ? (recognizers.containsKey(piece) || label == url
                            ? label
                            : '$label ($url)')
                      : ref.watch(
                          linkedMessageLabelProvider((
                            link: message,
                            knownName: _channelNameForId(
                              channelNames,
                              message.channelId,
                            ),
                            cacheOnly: true,
                          )),
                        ),
                  style: !recognizers.containsKey(piece)
                      ? _emphasisStyle(emphasis)
                      : TextStyle(
                          color: context.colors.tertiary,
                          fontWeight: emphasis == PreviewEmphasis.bold
                              ? FontWeight.w600
                              : null,
                          fontStyle: emphasis == PreviewEmphasis.italic
                              ? FontStyle.italic
                              : null,
                          decoration: TextDecoration.combine([
                            TextDecoration.underline,
                            if (emphasis == PreviewEmphasis.strikethrough)
                              TextDecoration.lineThrough,
                          ]),
                        ),
                  recognizer: recognizers[piece],
                ),
              PreviewMessageLink(:final link) => TextSpan(
                text: ref.watch(
                  linkedMessageLabelProvider((
                    link: link,
                    knownName: _channelNameForId(channelNames, link.channelId),
                    cacheOnly: true,
                  )),
                ),
              ),
              PreviewMention(:final label, :final semanticsLabel)
                  when plainReferences =>
                TextSpan(text: '@$label', semanticsLabel: '@$semanticsLabel'),
              PreviewChannel(:final name) when plainReferences => TextSpan(
                text: '#$name',
              ),
              PreviewMention(
                :final pubkey,
                :final label,
                :final semanticsLabel,
              ) =>
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: MessageMentionPill(
                    label: label,
                    pubkey: pubkey,
                    semanticsLabel: semanticsLabel,
                    isAgent: agents.contains(pubkey),
                    textStyle: style,
                    showPortrait: false,
                  ),
                ),
              PreviewEmoji(:final shortcode, :final url) => WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _customEmoji(shortcode, url, whenPainted: openLinks),
              ),
              PreviewChannel(:final name) => WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: _TokenPill(
                  icon: BuzzIcons.hash,
                  semanticLabel: 'Channel $name',
                  text: name,
                  textStyle: style?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              PreviewMedia(:final kind) => TextSpan(
                text: switch (kind) {
                  MessageMediaKind.image => 'Image',
                  MessageMediaKind.video => 'Video',
                  MessageMediaKind.audio => 'Audio',
                },
                style: mutedStyle,
              ),
            },
        ],
      ),
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}

Widget _customEmoji(String shortcode, String url, {required bool whenPainted}) {
  final image = CustomEmojiImage(
    shortcode: shortcode,
    url: url,
    size: kCustomEmojiInlineSize,
  );
  return whenPainted
      ? _BuildWhenPainted(
          key: ValueKey(url),
          size: kCustomEmojiInlineSize,
          child: image,
        )
      : image;
}

/// Builds [child] only once a [size] box in its place has painted.
///
/// [Text.rich] builds every [WidgetSpan], including those laid out past
/// `maxLines` that it never paints, so an image there would download for
/// nothing.
class _BuildWhenPainted extends HookWidget {
  final double size;
  final Widget child;

  const _BuildWhenPainted({super.key, required this.size, required this.child});

  @override
  Widget build(BuildContext context) {
    final painted = useState(false);
    final scheduled = useRef(false);
    if (painted.value) return child;
    return CustomPaint(
      size: Size.square(size),
      painter: _OnPaint(() {
        if (scheduled.value) return;
        scheduled.value = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) painted.value = true;
        });
      }),
    );
  }
}

class _OnPaint extends CustomPainter {
  final VoidCallback onPaint;

  const _OnPaint(this.onPaint);

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_OnPaint oldDelegate) => false;
}

/// [source] cut by [previewCutNear] to about [_maxLinkedSourceLength] UTF-16
/// units, then ` …`. Links mode draws only a few lines, so a longer source
/// would only cost parsing.
String _linkedSource(String source) {
  if (source.length <= _maxLinkedSourceLength) return source;
  final end = previewCutNear(source, _maxLinkedSourceLength);
  return end >= source.length
      ? source
      : '${source.substring(0, end).trimRight()} …';
}

const _maxLinkedSourceLength = 600;

TextStyle? _emphasisStyle(PreviewEmphasis? emphasis) => switch (emphasis) {
  null => null,
  PreviewEmphasis.bold => const TextStyle(fontWeight: FontWeight.w600),
  PreviewEmphasis.italic => const TextStyle(fontStyle: FontStyle.italic),
  PreviewEmphasis.strikethrough => const TextStyle(
    decoration: TextDecoration.lineThrough,
  ),
  PreviewEmphasis.underline => const TextStyle(
    decoration: TextDecoration.underline,
  ),
};

/// Opens [link] as the thread view does: channels through [onChannelTap],
/// message and invite links through the dispatcher, and web links outside.
Future<void> _openLink(
  WidgetRef ref,
  PreviewLink link,
  void Function(String channelId)? onChannelTap,
) async {
  final uri = Uri.parse(link.url);
  if (uri.scheme == 'buzz') {
    if (parseBuzzDeepLink(uri) case ChannelDeepLink(
      :final channelId,
    ) when onChannelTap != null) {
      onChannelTap(channelId);
    } else {
      ref.read(pendingDeepLinkProvider.notifier).open(uri);
    }
    return;
  }
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// The palette entries [content] names, so a large community palette does
/// not cost every row.
Map<String, String> _referencedCustomEmoji(
  String content,
  List<CustomEmoji> palette,
) {
  final referenced = {
    for (final match in _previewShortcodeScan.allMatches(content))
      match.group(1)!.toLowerCase(),
  };
  if (referenced.isEmpty) return const {};
  return {
    for (final emoji in palette)
      if (referenced.contains(emoji.shortcode)) emoji.shortcode: emoji.url,
  };
}

final _previewShortcodeScan = RegExp(
  r'(?=:([a-z0-9_-]+):)',
  caseSensitive: false,
);
