import 'dart:async';
import 'dart:math' show max;

import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/features/activity/activity_provider.dart'
    show groupMentionsSafetyNetInterval;
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../helpers/fake_relay.dart';
import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _eng = '22222222-2222-4222-8222-222222222222';
const _design = '33333333-3333-4333-8333-333333333333';
const _random = '44444444-4444-4444-8444-444444444444';
// A channel the phone is not in.
const _launch = '66666666-6666-4666-8666-666666666666';
// A mentionable group of 32, the phone among them.
const _staff = '77777777-7777-4777-8777-777777777777';

void main() {
  testWidgets('a teammate mentions a group the phone is in, and the phone '
      'mentions a group back', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    // In random with the phone, not in general and not in staff.
    final quinn = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    // When the relay's NIP-11 document arrives; the last step holds it back.
    var relayInfo = Completer<void>()..complete();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        // The relay's NIP-11 document: it signs as `relayKeys` and routes
        // group mentions.
        mentionableGroupsRelayProvider.overrideWith(
          (ref) async => relayInfo.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {
                'buzz-mentionable-groups',
                'buzz-live-mentions',
              },
              liveMentionsMaxGroups: 32,
              liveMentionsMaxSubscriptions: 4,
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        NostrEvent group(String id, String handle, {bool mentionable = true}) =>
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: launchedAt - 1000,
              tags: [
                ['d', id],
                ['name', handle],
                ['t', 'group'],
                if (mentionable) ['t', 'mentionable'],
                ['handle', handle],
                if (mentionable) ['mentionable'],
              ],
            );
        app.relay.seed([
          group(_eng, 'eng'),
          group(_staff, 'staff'),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _staff],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
              for (var i = 0; i < 30; i++) ['p', nostr.Keys.generate().public],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            createdAt: launchedAt + 5,
            tags: [
              ['d', _random],
              ['p', app.relay.pubkey],
              ['p', quinn.public],
            ],
          ),
          app.relay.sign(
            kind: 0,
            author: quinn,
            content: '{"name":"Quinn","display_name":"Quinn"}',
            tags: const [],
          ),
          // Not mentionable: never offered, never a chip.
          group(_design, 'design', mentionable: false),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    expect(app.badges, isEmpty);

    // A group mention reaches the phone as a mention of its own.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng please review the launch plan',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _general],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['general'], 'Needs your attention');

    // A group that isn't mentionable mentions nobody: ordinary unread.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@design have a look',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _random],
          ['g', _design],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Unread');

    // A dropped connection keeps the phone's groups: the mention keeps its
    // attention through the reconnect.
    app.relay.drop();
    await app.settle(const Duration(seconds: 10));
    expect(app.relay.sockets.length, greaterThan(1), reason: 'reconnected');
    expect(app.badges['general'], 'Needs your attention');

    // An admin re-adds the phone to eng while it is already in it. The relay
    // sends a fresh join notice; the mention from before it still counts.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['general'], 'Needs your attention');

    // A group mention in a channel the phone isn't in reaches Activity.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng the beta ships friday',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _launch],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    await tester.tap(find.bySemanticsLabel(RegExp('^Activity')).first);
    await app.settle();
    app.expectSees(['the beta ships friday']);
    // It came live through a live-mentions REQ (NIP-LM): the opt-in marker,
    // and the group-mention kinds, forum posts included, not the
    // descriptor's `#p` kinds.
    final liveGroupReqs = [
      for (final req in app.relay.reqs)
        for (final filter in req.skip(2).whereType<Map>())
          if ((filter['#g'] as List?)?.contains(_eng) ?? false)
            if ((filter['#t'] as List?)?.contains('buzz:mentions') ?? false)
              filter,
    ];
    expect(liveGroupReqs, isNotEmpty);
    expect(liveGroupReqs.first['kinds'], containsAll([9, 40002, 45001, 45003]));

    // With Activity open, a new one arrives live.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng launch moved to monday',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _launch],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    app.expectSees(['launch moved to monday']);
    // One the relay dropped without saying so still shows, from the periodic
    // read of history.
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng retro at four',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _launch],
          ['g', _eng],
        ],
      ),
    ]);
    await app.settle();
    expect(app.sees('retro at four'), isFalse);
    await app.settle(groupMentionsSafetyNetInterval);
    app.expectSees(['retro at four']);
    await app.openTab('Messages');

    await app.tapText('general');
    expect(app.sees('please review the launch plan'), isTrue);
    // The received group mention draws as the group's chip.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MessageMentionPill &&
            widget.pubkey == groupMentionKey(_eng) &&
            widget.label == 'eng',
      ),
      findsOneWidget,
    );

    // The phone mentions the group: one chip, sent as one `g` tag.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    expect(
      find.descendant(of: popover, matching: find.text('group')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'thanks all',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    // Avery is in the group but not in general: asked about, as a person
    // outside the conversation would be. Doing nothing still sends the
    // group mention, and adds no reference per member.
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');

    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.content, '@eng thanks all');
    expect(
      sent.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['g', _eng],
      ],
    );

    // A group of 32 and one person outside the conversation: 33 if Quinn
    // is notified, 32 if not. Doing nothing names Quinn without notifying,
    // so the message is within the limit and goes.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    String draft() => tester.widget<TextField>(composer).controller!.text;
    await tester.enterText(composer, '@sta');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('staff')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Qui');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('Quinn')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}standup moved');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('at most 32 people'), isFalse);
    await app.tapText('Do nothing');
    final within = app.sent(EventKind.streamMessage).last;
    expect(within.content, '@staff and @Quinn standup moved');
    expect(
      within.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['g', _staff],
        ['mention', quinn.public],
      ],
    );

    // An admin turns the group off while its chip sits in the composer: the
    // live metadata drops it, and the send keeps `@eng` as text, no `g`.
    // The relay stamps metadata when it changes: now, and newer than the
    // last, so the live replay window (opened at the last connection)
    // includes it.
    var metadataClock = launchedAt;
    NostrEvent engMetadata({required bool mentionable}) => app.relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: metadataClock = max(
        metadataClock + 1,
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
      tags: [
        ['d', _eng],
        ['name', 'eng'],
        ['t', 'group'],
        if (mentionable) ['t', 'mentionable'],
        ['handle', 'eng'],
        if (mentionable) ['mentionable'],
      ],
    );
    Future<void> openComposer() async {
      if (find.byType(TextField).evaluate().isNotEmpty) return;
      await tester.tap(find.text('Message'));
      await app.settle(const Duration(seconds: 1));
    }

    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    app.relay.deliver(engMetadata(mentionable: false));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'never mind',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final textOnly = app.sent(EventKind.streamMessage).last;
    expect(textOnly.content, '@eng never mind');
    expect(textOnly.tags.where((tag) => tag[0] == 'g'), isEmpty);
    // Turned back on: offered again without a reconnect.
    app.relay.deliver(engMetadata(mentionable: true));
    await app.settle(const Duration(seconds: 1));
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle();
    expect(
      find.descendant(of: popover, matching: find.text('group')),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), '');
    await app.settle(const Duration(seconds: 1));

    // A reply mentions the group in a thread the phone isn't in: only the
    // group makes it a mention.
    await app.openTab('Messages');
    final root = app.relay.sign(
      kind: EventKind.streamMessage,
      content: 'release checklist',
      createdAt: ++clock,
      author: avery,
      tags: [
        ['h', _random],
      ],
    );
    app.relay.deliver(root);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng can someone sign off?',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _random],
          ['e', root.id, '', 'root'],
          ['e', root.id, '', 'reply'],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(
      app.badges['random'],
      'Needs your attention',
      reason: app.screen.join(' | ').replaceAll('\n', ' '),
    );

    // Removed from the group: its mentions no longer mention the phone.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: ++clock,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Unread');
    // While the app is closed, another reply mentions the group in a thread
    // the phone isn't in. On the next launch the groups load only after the
    // first catch-up has read the channel; the mention still earns attention.
    await app.quit();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final laterRoot = app.relay.sign(
      kind: EventKind.streamMessage,
      content: 'retro notes',
      createdAt: now,
      author: avery,
      tags: [
        ['h', _random],
      ],
    );
    app.relay.seed([
      laterRoot,
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng please add yours',
        createdAt: now,
        author: avery,
        tags: [
          ['h', _random],
          ['e', laterRoot.id, '', 'root'],
          ['e', laterRoot.id, '', 'reply'],
          ['g', _eng],
        ],
      ),
    ]);
    relayInfo = Completer<void>();
    await app.launch();
    await app.openTab('Messages');
    // The row may also announce how many updates it holds.
    String? random() => app.badges.entries
        .where((entry) => entry.key.startsWith('random'))
        .map((entry) => entry.value)
        .firstOrNull;
    // The first catch-up has read random without the groups.
    await app.settle();
    expect(random(), 'Unread');
    relayInfo.complete();
    await app.settle();
    expect(random(), 'Needs your attention');
    await app.quit();
  });

  testWidgets('a group the phone is in turns mentionable while it is '
      'connected, and its mentions count at once', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // The relay stamps metadata when it changes: now, so the live replay
    // window (opened at the connection) includes it.
    var metadataClock = clock;
    NostrEvent metadata(
      FakeRelay relay,
      String id,
      String handle, {
      required bool mentionable,
    }) => relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: metadataClock = max(
        metadataClock + 1,
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
      tags: [
        ['d', id],
        ['name', handle],
        ['t', 'group'],
        if (mentionable) ['t', 'mentionable'],
        ['handle', handle],
        if (mentionable) ['mentionable'],
      ],
    );
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        mentionableGroupsRelayProvider.overrideWith(
          (ref) async => RelayInformation(
            self: relayKeys.public,
            extensions: const {'buzz-mentionable-groups', 'buzz-live-mentions'},
            liveMentionsMaxGroups: 32,
            liveMentionsMaxSubscriptions: 4,
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          // The phone is in eng, which nobody can mention yet.
          metadata(app.relay, _eng, 'eng', mentionable: false),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    // Live work: the list of mentionable groups is read once per
    // connection, and a group the phone joins costs one subscription naming
    // only it.
    bool metadataFilter(Map<dynamic, dynamic> filter) =>
        ((filter['kinds'] as List?)?.contains(39000) ?? false) &&
        ((filter['authors'] as List?)?.contains(relayKeys.public) ?? false);
    Iterable<Map<dynamic, dynamic>> metadataFilters() => [
      for (final query in app.relay.queries) ...query,
      for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
    ].where(metadataFilter);
    int listReads() => metadataFilters()
        .where((f) => (f['#t'] as List?)?.contains('mentionable') ?? false)
        .length;
    List<List<dynamic>> namedMetadata() => [
      for (final filter in metadataFilters())
        if (filter['#d'] != null) filter['#d'] as List,
    ];
    expect(listReads(), 1);

    // An admin turns eng on; a teammate mentions it. No reconnect.
    app.relay.deliver(metadata(app.relay, _eng, 'eng', mentionable: true));
    await app.settle(const Duration(seconds: 1));
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _general],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['general'], 'Needs your attention');

    // A teammate creates design, mentionable from the start, with the phone
    // in it, and mentions it. No reconnect.
    final namedBefore = namedMetadata().length;
    app.relay.seed([metadata(app.relay, _design, 'design', mentionable: true)]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _design],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 1));
    expect(listReads(), 1);
    expect(namedMetadata().skip(namedBefore).toList(), [
      [_design],
    ]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@design mocks are up',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _random],
          ['g', _design],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Needs your attention');

    // Home and Activity say a group the phone is in was mentioned, not the
    // phone itself.
    await app.openTab('Home');
    app.expectSees(["mentioned a group you're in"]);
    expect(app.sees('mentioned you'), isFalse);
    await app.openTab('Activity');
    app.expectSees(["Mentioned a group you're in"]);

    // A direct mention that names the group too still mentions the phone.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng and you, can you sign off?',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _general],
          ['g', _eng],
          ['p', app.relay.pubkey],
        ],
      ),
    );
    await app.settle();
    await app.openTab('Home');
    app.expectSees(['mentioned you']);
    await app.quit();
  });
}
