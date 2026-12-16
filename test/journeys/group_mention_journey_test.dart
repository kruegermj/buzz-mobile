import 'dart:async';
import 'dart:math' show max;

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/features/home/catch_up_feed.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/profile/profile_event_parser.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../helpers/fake_relay.dart';
import '../helpers/relay_document.dart';
import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _eng = '22222222-2222-4222-8222-222222222222';
const _design = '33333333-3333-4333-8333-333333333333';
const _random = '44444444-4444-4444-8444-444444444444';
// A channel the phone is not in.
const _launch = '66666666-6666-4666-8666-666666666666';
// A channel nothing mentions a group in.
const _projects = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
// A mentionable group of 33, the phone among them: 32 others.
const _staff = '77777777-7777-4777-8777-777777777777';
// A group whose handle a person in general shares.
const _ops = '88888888-8888-4888-8888-888888888888';

/// How long the channel list takes to read again after a change it was
/// told about: its quiet wait, and the gap it keeps between reads.
const _listReads = Duration(seconds: 12);

/// Replaces [id]'s roster, as the relay does when its members change.
void _setRoster(
  FakeRelay relay,
  nostr.Keys relayKeys,
  String id,
  List<String> members, {
  required int at,
}) {
  relay.stored.removeWhere(
    (event) => event.kind == 39002 && event.getTagValue('d') == id,
  );
  relay.seed([
    relay.sign(
      kind: 39002,
      author: relayKeys,
      createdAt: at,
      tags: [
        ['d', id],
        ['t', 'group'],
        for (final member in members) ['p', member],
      ],
    ),
  ]);
}

String _manyGroup(int i) =>
    '99999999-9999-4999-8999-${i.toRadixString(16).padLeft(12, '0')}';

/// Stores [metadata] as the group's only kind:39000, as the relay does: it is
/// replaceable.
void _replaceMetadata(FakeRelay relay, NostrEvent metadata) {
  relay.stored.removeWhere(
    (event) =>
        event.kind == 39000 &&
        event.getTagValue('d') == metadata.getTagValue('d'),
  );
  relay.seed([metadata]);
}

/// Whether [filter] names a group id among its `#h` channels.
bool _namesInH(Map<dynamic, dynamic> filter, Set<String> groups) =>
    ((filter['#h'] as List?) ?? const []).any(groups.contains);

void main() {
  testWidgets('a teammate mentions a group the phone is in, and the phone '
      'mentions a group back', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    // In random with the phone, not in general and not in staff.
    final quinn = nostr.Keys.generate();
    // In general with the phone, and named like the group ops.
    final opsPerson = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    // When the relay's NIP-11 document arrives; the last step holds it back.
    var relayInfo = Completer<void>()..complete();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random', _projects: 'projects'},
      overrides: [
        // Profile parsing is real, off the isolate fake async can't run.
        profileEventBatchParserProvider.overrideWithValue(
          (events) async => events.map(parseProfileEvent).toList(),
        ),
        // The relay's NIP-11 document: it signs as `relayKeys` and routes
        // group mentions.
        relayDocumentOverride(
          () => relayInfo.future.then(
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
          group(_ops, 'ops'),
          // 33 more groups than a message may mention, for the limit.
          for (var i = 0; i < 33; i++) group(_manyGroup(i), 'many$i'),
          // The phone has been in eng and staff since before the launch.
          for (final id in [_eng, _staff])
            app.relay.sign(
              kind: EventKind.memberAddedNotification,
              createdAt: launchedAt - 500,
              author: relayKeys,
              tags: [
                ['p', app.relay.pubkey],
                ['h', id],
                ['t', 'group'],
              ],
            ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _staff],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
              for (var i = 0; i < 31; i++) ['p', nostr.Keys.generate().public],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _ops],
              ['t', 'group'],
              ['p', avery.public],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            createdAt: launchedAt + 5,
            tags: [
              ['d', _general],
              ['p', app.relay.pubkey],
              ['p', opsPerson.public],
            ],
          ),
          app.relay.sign(
            kind: 0,
            author: opsPerson,
            content: '{"name":"Ops","display_name":"Ops"}',
            tags: const [],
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
    // sends a fresh join notice; the mention from before it still counts,
    // as the phone's join time is its earliest since it last left.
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
    await app.settle(_listReads);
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
    // Nothing reads group mentions again on a timer: one the relay dropped
    // without saying so waits for the next connection, resume or change in
    // the phone's groups.
    int groupReads() => [
      for (final req in app.relay.reqs)
        for (final filter in req.skip(2).whereType<Map>())
          if (filter['#g'] != null && filter['#t'] == null) filter,
    ].length;
    final readsBefore = groupReads();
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
    await app.settle(const Duration(minutes: 11));
    expect(groupReads(), readsBefore);
    expect(app.sees('retro at four'), isFalse);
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

    // A group of 33 with the phone in it, and one person outside the
    // conversation. The relay leaves the sender out of a group's push, so
    // the group reaches 32 people: 33 if Quinn is notified too, 32 if not.
    // Inviting notifies Quinn, so it is refused and nobody is added; doing
    // nothing names Quinn without notifying, so the message goes.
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
    await app.tapText('Invite');
    expect(app.sees('at most 32 people'), isTrue);
    expect(app.relay.published.where((event) => event.kind == 9000), isEmpty);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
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
    // edit reaches the channel list, which reads the group again, and the
    // send keeps `@eng` as text, no `g`. The relay stamps metadata when it
    // changes: now, and newer than the last.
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
    // An admin edit: the relay stores fresh metadata and sends the edit to
    // the groups' members.
    Future<void> adminEditsEng({required bool mentionable}) async {
      _replaceMetadata(app.relay, engMetadata(mentionable: mentionable));
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.nip29EditMetadata,
          author: avery,
          // Each edit is its own event, even within one second.
          content: 'mentionable=$mentionable',
          tags: [
            ['h', _eng],
          ],
        ),
      );
      await app.settle(_listReads);
    }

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
    await adminEditsEng(mentionable: false);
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
    await adminEditsEng(mentionable: true);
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
    _setRoster(app.relay, relayKeys, _eng, [avery.public], at: ++clock);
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
    await app.settle(_listReads);
    expect(app.badges['random'], 'Unread');

    // A message may mention at most 32 groups. 33 chips are refused before
    // any group's members are read or anyone is asked about.
    await app.openTab('Messages');
    await app.tapText('general');
    await openComposer();
    for (var i = 0; i < 33; i++) {
      await tester.enterText(composer, '${draft()}@many$i');
      await app.settle(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: popover, matching: find.text('many$i')),
      );
      await app.settle(const Duration(seconds: 1));
    }
    await tester.enterText(composer, '${draft()}all hands');
    await app.settle(const Duration(seconds: 1));
    final sentBefore = app.sent(EventKind.streamMessage).length;
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('at most 32 groups'), isTrue);
    expect(app.sent(EventKind.streamMessage), hasLength(sentBefore));
    final manyIds = {for (var i = 0; i < 33; i++) _manyGroup(i)};
    Iterable<Map<dynamic, dynamic>> everyFilter() => [
      for (final query in app.relay.queries) ...query,
      for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
    ];
    expect(
      everyFilter().where(
        (filter) => ((filter['#d'] as List?) ?? const []).any(manyIds.contains),
      ),
      isEmpty,
      reason: 'no group roster is read for a send that is refused',
    );
    await tester.enterText(composer, '');
    await app.settle(const Duration(seconds: 1));

    // A group and a person with the same name in one message. The person is
    // written with their key, the group by its handle alone, and each still
    // draws as its own chip.
    await tester.enterText(composer, '@Op');
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '@ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('Ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}please look');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    await app.tapText('Do nothing');
    final namesakes = app.sent(EventKind.streamMessage).last;
    expect(
      namesakes.content,
      '@ops and @Ops (${opsPerson.public}) please look',
    );
    expect(
      namesakes.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['p', opsPerson.public],
        ['g', _ops],
      ],
    );
    Finder chip(String key, String label) => find.byWidgetPredicate(
      (widget) =>
          widget is MessageMentionPill &&
          widget.pubkey == key &&
          widget.label == label,
    );
    expect(chip(groupMentionKey(_ops), 'ops'), findsOneWidget);
    // The group keeps the bare handle, so the person's chip carries the
    // short form of their key.
    expect(
      chip(
        opsPerson.public,
        'Ops (${opsPerson.public.substring(0, 8)}…'
        '${opsPerson.public.substring(60)})',
      ),
      findsOneWidget,
    );

    // The phone is added to eng again, and leaves a draft that mentions it
    // and a person this phone has not loaded. The draft's group key names no
    // profile, so it is never asked of the relay as an author.
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: ++clock);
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
    await app.settle(_listReads);
    await openComposer();
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Qui');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('Quinn')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}tomorrow');
    await app.settle(const Duration(seconds: 2));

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
        createdAt: ++clock,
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
    await app.settle(_listReads);
    expect(random(), 'Needs your attention');
    // Entering the phone's groups at launch caught up again only the channel
    // holding a mention of one: random reads its whole window once more,
    // while projects, which has none, picks up from where it left off.
    List<int> sinces(String channel) => [
      for (final query in app.relay.queries)
        for (final f in query)
          if (((f['#h'] as List?)?.contains(channel) ?? false) &&
              (f['kinds'] as List).contains(9) &&
              f['since'] != null)
            f['since'] as int,
    ];
    final wholeWindow = launchedAt - 86400;
    expect(sinces(_random).last, lessThan(wholeWindow));
    expect(sinces(_projects).last, greaterThan(wholeWindow));

    // The restored draft's group key and its person are both in the open
    // composer, and only real keys were ever asked for as authors.
    await app.tapText('general');
    await app.settle(const Duration(seconds: 2));
    // The restored draft shows collapsed; a tap opens it.
    await tester.tap(find.textContaining('tomorrow', findRichText: true));
    await app.settle(const Duration(seconds: 1));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '@eng and @Quinn tomorrow',
    );
    final authors = [
      for (final filter in everyFilter())
        ...((filter['authors'] as List?) ?? const []).cast<String>(),
    ];
    expect(
      authors.where((author) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(author)),
      isEmpty,
    );

    // Groups never entered the channel list's own reads and subscriptions:
    // no `#h` names one, but the one subscription that follows their edits.
    final groupIds = {_eng, _staff, _ops, _design, ...manyIds};
    for (final filter in everyFilter().where((f) => _namesInH(f, groupIds))) {
      expect(filter['kinds'], [EventKind.nip29EditMetadata]);
    }
    expect(app.badges.keys.where((name) => name.contains('eng')), isEmpty);

    // The restored draft is sent while eng is on, and the prompt asks about
    // eng's member and Quinn. While it is open an admin turns eng off, and
    // Invite adds Quinn, who is named, and nobody on eng's account; the
    // message names no group.
    await app.settle(_listReads);
    // The relay applies an add to the channel's roster, as it would.
    app.relay.onPublish = (event) {
      if (event.kind != 9000) return;
      final channel = event.getTagValue('h');
      final roster = app.relay.stored.lastWhere(
        (stored) => stored.kind == 39002 && stored.getTagValue('d') == channel,
      );
      app.relay.stored.remove(roster);
      app.relay.seed([
        app.relay.sign(
          kind: 39002,
          createdAt: ++clock,
          tags: [
            ...roster.tags,
            ['p', event.getTagValue('p')!],
          ],
        ),
      ]);
    };
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(find.widgetWithText(TextButton, 'Invite'), findsOneWidget);
    await adminEditsEng(mentionable: false);
    await app.tapText('Invite');
    await app.settle(const Duration(seconds: 1));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [quinn.public],
    );
    final invited = app.sent(EventKind.streamMessage).last;
    expect(invited.content, '@eng and @Quinn tomorrow');
    expect(invited.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(invited.tags.where((tag) => tag[0] == 'p').toList(), [
      ['p', quinn.public],
    ]);
    await app.quit();
  });

  testWidgets('a group the phone is in turns mentionable while it is '
      'connected, and joining and leaving move its mentions live', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    // The relay stamps metadata when it changes: now, and newer than the last.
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
    NostrEvent notice(FakeRelay relay, String id, int kind, {int? at}) =>
        relay.sign(
          kind: kind,
          createdAt: at ?? ++clock,
          author: relayKeys,
          tags: [
            ['p', relay.pubkey],
            ['h', id],
            ['t', 'group'],
          ],
        );
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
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
        app.relay.seed([
          // An earlier mention of eng in a channel the phone isn't in: the
          // group-mention read has something to answer, and to be slow with.
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng the beta ships friday',
            createdAt: launchedAt - 100,
            author: avery,
            tags: [
              ['h', _launch],
              ['g', _eng],
            ],
          ),
          // The phone is in eng, which nobody can mention yet.
          metadata(app.relay, _eng, 'eng', mentionable: false),
          notice(
            app.relay,
            _eng,
            EventKind.memberAddedNotification,
            at: launchedAt - 500,
          ),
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
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    Iterable<Map<dynamic, dynamic>> everyFilter() => [
      for (final query in app.relay.queries) ...query,
      for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
    ];
    // Live work: the community's mentionable groups are only the picker's
    // list, read when something shows it, with no live follow of any group's
    // own metadata; the groups the phone is in are read with the channel list.
    int communityReads() => everyFilter()
        .where((f) => (f['#t'] as List?)?.contains('mentionable') ?? false)
        .length;
    expect(communityReads(), 0);

    // An admin turns eng on and a teammate mentions it. No reconnect.
    Future<void> adminEdits(
      String id,
      String handle,
      bool mentionable, {
      Duration wait = _listReads,
    }) async {
      app.relay.seed([
        metadata(app.relay, id, handle, mentionable: mentionable),
      ]);
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.nip29EditMetadata,
          author: avery,
          content: 'mentionable=$mentionable',
          tags: [
            ['h', id],
          ],
        ),
      );
      await app.settle(wait);
    }

    // The relay is slow to answer the first read of group mentions. Eng turns
    // on, so Activity reads its mentions; Home's count is ready without that
    // read, which merges when it lands.
    app.relay.stallReplay(
      (filter) => filter['#g'] != null && filter['#t'] == null,
      after: 0,
    );
    await adminEdits(_eng, 'eng', true, wait: const Duration(seconds: 6));
    expect(container.read(myMentionableGroupsProvider), contains(_eng));
    expect(container.read(catchUpCountReadyProvider), isTrue);
    await app.settle(_listReads);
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

    // A teammate mentions design before the phone is in it: ordinary unread.
    app.relay.seed([metadata(app.relay, _design, 'design', mentionable: true)]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@design early look',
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

    // The phone is added to design, mentionable from the start. No reconnect:
    // the join notice reaches the channel list, which reads the groups again.
    // The mention from before the join stays ordinary, as one before a
    // person's tag would.
    _setRoster(app.relay, relayKeys, _design, [
      app.relay.pubkey,
      avery.public,
    ], at: ++clock);
    app.relay.deliver(
      notice(app.relay, _design, EventKind.memberAddedNotification),
    );
    await app.settle(_listReads);
    expect(app.badges['random'], 'Unread');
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
    expect(communityReads(), 0);

    // Home and Activity say a group the phone is in was mentioned, not the
    // phone itself.
    await app.openTab('Home');
    app.expectSees(["mentioned a group you're in"]);
    expect(app.sees('mentioned you'), isFalse);
    await app.openTab('Activity');
    app.expectSees(["Mentioned a group you're in"]);

    // Activity's subscriptions for the phone's own mentions and its
    // direct-message channels stay up while its groups change: only the
    // group-mention subscriptions are replaced.
    bool addressed(Map<dynamic, dynamic> f) =>
        f['#p'] != null && (f['kinds'] as List).contains(46010);
    // Activity's groups changing re-reads only the group mentions, never the
    // rest of its feed, and the phone's groups never read as empty while the
    // connection drops and returns: one more full read, one more read of the
    // group mentions, for a set that did not change.
    int fullReads() => app.relay.queries
        .where(
          (query) => query.any(
            (f) =>
                f['#g'] == null &&
                (f['#p'] as List?)?.contains(app.relay.pubkey) == true &&
                (f['kinds'] as List).contains(45003),
          ),
        )
        .length;
    int groupReads() => app.relay.reqs
        .where(
          (req) => req
              .skip(2)
              .whereType<Map>()
              .any((f) => f['#g'] != null && f['#t'] == null),
        )
        .length;
    final scopes = <int>[];
    final scopeListener = container.listen(
      myMentionableGroupsProvider,
      (_, next) => scopes.add(next.length),
      fireImmediately: true,
    );
    await app.settle(_listReads);
    final fullBefore = fullReads();
    final groupsBefore = groupReads();
    final addressedReqs = app.relay.reqs
        .where((req) => req.skip(2).whereType<Map>().any(addressed))
        .length;
    final closesBefore = app.relay.closes.length;
    _setRoster(app.relay, relayKeys, _design, [avery.public], at: ++clock);
    app.relay.deliver(
      notice(app.relay, _design, EventKind.memberRemovedNotification),
    );
    await app.settle(_listReads);
    expect(
      app.relay.reqs
          .where((req) => req.skip(2).whereType<Map>().any(addressed))
          .length,
      addressedReqs,
    );
    expect(fullReads(), fullBefore);
    expect(groupReads(), groupsBefore + 1);
    // Only the group-mention subscription for design went; the rest stayed.
    expect(app.relay.closes.length, greaterThan(closesBefore));
    final liveGroupIds = [
      for (final filters in app.relay.liveFilters)
        for (final filter in filters)
          if (filter['#g'] != null) ...filter['#g'] as List,
    ];
    expect(liveGroupIds, [_eng]);
    expect(
      app.relay.liveFilters.any((filters) => filters.any(addressed)),
      isTrue,
    );

    final fullConnected = fullReads();
    final groupsConnected = groupReads();
    app.relay.drop();
    await app.settle(_listReads);
    expect(fullReads(), fullConnected + 1);
    expect(groupReads(), groupsConnected + 1);
    expect(scopes, everyElement(greaterThan(0)));
    scopeListener.close();

    // The phone left design: a mention after that is ordinary, and the one
    // that counted while it was in the group no longer does.
    await app.openTab('Messages');
    expect(app.badges['random'], 'Unread');
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@design standup',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _general],
          ['g', _design],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Unread');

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

    // A slow list read cannot undo a newer one. The phone resumes and its
    // read of the groups is held up on the way, describing the phone as still
    // in eng; meanwhile eng drops the phone and the phone resumes again,
    // reading the list afresh. When the slow answer lands, the groups stay
    // as the fresh read left them: a mention of eng no longer counts.
    await app.openTab('Messages');
    bool groupRoster(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39002) == true &&
        (filter['#t'] as List?)?.contains('group') == true;
    Future<void> background() async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await app.settle();
    }

    void resume() {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    await background();
    final slow = app.relay.delayQuery(groupRoster);
    resume();
    await app.settle(const Duration(seconds: 1));
    _setRoster(app.relay, relayKeys, _eng, [avery.public], at: ++clock);
    app.relay.deliver(
      notice(app.relay, _eng, EventKind.memberRemovedNotification),
    );
    await background();
    resume();
    // Within the time a read is allowed, so the slow one still answers.
    await app.settle(const Duration(seconds: 3));
    slow.complete();
    await app.settle(_listReads);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng one more thing',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _random],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Unread');
    await app.quit();
  });
}
