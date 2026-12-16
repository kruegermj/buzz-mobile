import 'dart:async';
import 'dart:math' show max;

import 'package:buzz/app.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/features/channels/channels_provider.dart';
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
// A quiet channel: one old mention of a group, under many newer ones elsewhere.
const _quiet = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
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
      channels: {
        _general: 'general',
        _random: 'random',
        _projects: 'projects',
        _quiet: 'quiet',
      },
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
    // A mention the relay dropped without saying so is found by the periodic
    // read of group mentions (NIP-LM), once per interval.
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
    expect(groupReads(), readsBefore + 2);
    expect(app.sees('retro at four'), isTrue);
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
    var edits = 0;
    Future<void> adminEditsEng({required bool mentionable}) async {
      _replaceMetadata(app.relay, engMetadata(mentionable: mentionable));
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.nip29EditMetadata,
          author: avery,
          // Each edit is its own event, even within one second.
          content: 'mentionable=$mentionable #${++edits}',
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

    // The phone is in eng, whose member Avery is outside this channel. With
    // the prompt open an admin turns eng off, and the phone hears nothing of
    // it. The sender confirmed Avery, so Avery is added as shown, with no
    // second look at eng. The relay rejects the message for its `g` tag: the
    // send fails as any other, with the draft kept. The refusal makes the
    // channel list read eng again, so sending again goes out as text and adds
    // nobody more.
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'while you were deciding',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    _replaceMetadata(app.relay, engMetadata(mentionable: false));
    bool namesEng(NostrEvent event) =>
        event.tags.any((tag) => tag[0] == 'g' && tag[1] == _eng);
    app.relay.rejectNext(groupTagRefusal, match: namesEng);
    await app.tapText('Invite');
    await app.settle(const Duration(milliseconds: 500));
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    await app.settle(const Duration(milliseconds: 1500));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [avery.public],
    );
    // The notice has gone, and the list has read eng again, before the send
    // button can be reached. The draft is kept.
    await app.settle(const Duration(seconds: 10));
    expect(
      find.textContaining('while you were deciding', findRichText: true),
      findsOneWidget,
    );
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final disabled = app.sent(EventKind.streamMessage).last;
    expect(disabled.content, '@eng while you were deciding');
    expect(disabled.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(
      app.relay.published.where((event) => event.kind == 9000),
      hasLength(1),
    );
    expect(app.sees('g tag must name a mentionable group'), isFalse);

    // Two groups, and only one of them is off: eng, which the phone is in,
    // and ops, which it is not. The refusal reads both again, and sending
    // again keeps ops as a group and sends eng as text.
    await adminEditsEng(mentionable: true);
    await app.settle(const Duration(seconds: 10));
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'and @ops',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'one of us is off',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng', '1 member of @ops']);
    _replaceMetadata(app.relay, engMetadata(mentionable: false));
    app.relay.rejectNext(groupTagRefusal, match: namesEng);
    await app.tapText('Invite');
    await app.settle(const Duration(milliseconds: 500));
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    await app.settle(const Duration(seconds: 10));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    // Avery is asked about again here, since the roster read has not changed.
    await app.tapText('Do nothing');
    await app.settle();
    final oneOff = app.sent(EventKind.streamMessage).last;
    expect(oneOff.content, '@eng and @ops one of us is off');
    expect(
      oneOff.tags.where((tag) => tag[0] == 'g').map((tag) => tag[1]).toList(),
      [_ops],
    );
    // Back as it was for what follows.
    await adminEditsEng(mentionable: true);
    await app.settle(const Duration(seconds: 10));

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
    // One in each message that names ops: this one and the two-group one.
    expect(chip(groupMentionKey(_ops), 'ops'), findsNWidgets(2));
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

    // Two groups share Avery. Each group's entry counts its own members, and
    // Avery is added once.
    await openComposer();
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}share the notes');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng', '1 member of @ops']);
    await app.tapText('Invite');
    await app.settle(const Duration(seconds: 2));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [avery.public, avery.public, avery.public],
      reason: 'one add for Avery in each of the steps above, and one in this',
    );
    final shared = app.sent(EventKind.streamMessage).last;
    expect(
      shared.tags.where((tag) => tag[0] == 'g').map((tag) => tag[1]).toSet(),
      {_eng, _ops},
    );

    // The relay turns ops off after the picker listed it, and the phone is
    // not in it, so nothing tells the phone. The send reads the group again:
    // it goes as text, with no `g` and nobody invited for it.
    NostrEvent groupOff(String id, String handle) => app.relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
      tags: [
        ['d', id],
        ['name', handle],
        ['t', 'group'],
        ['handle', handle],
      ],
    );
    await openComposer();
    await tester.enterText(composer, '@ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    _replaceMetadata(app.relay, groupOff(_ops, 'ops'));
    await tester.enterText(composer, '${draft()}is closed');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('members of @ops'), isFalse);
    final closed = app.sent(EventKind.streamMessage).last;
    expect(closed.content, '@ops is closed');
    expect(closed.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(
      app.relay.published.where((event) => event.kind == 9000),
      hasLength(3), // Avery, once in each step above.
    );

    // The relay can still refuse one: a group turned off between the read
    // and the send. The send says so, and sending again goes as text.
    final manyZero = _manyGroup(0);
    await openComposer();
    await tester.enterText(composer, '@many0');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('many0')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}is closed');
    await app.settle(const Duration(seconds: 1));
    bool namesMany(NostrEvent event) =>
        event.tags.any((tag) => tag[0] == 'g' && tag[1] == manyZero);
    app.relay.rejectNext(groupTagRefusal, match: namesMany);
    app.relay.onPublish = (event) {
      if (namesMany(event)) {
        _replaceMetadata(app.relay, groupOff(manyZero, 'many0'));
      }
    };
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    app.relay.onPublish = null;
    // The notice goes away before the send button can be reached.
    await app.settle(const Duration(seconds: 10));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final retried = app.sent(EventKind.streamMessage).last;
    expect(retried.content, '@many0 is closed');
    expect(retried.tags.where((tag) => tag[0] == 'g'), isEmpty);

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
    // More mentions of eng than one page holds, the oldest in a channel
    // nothing else mentions a group in.
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng the quiet one',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _quiet],
          ['g', _eng],
        ],
      ),
      for (var i = 0; i < 60; i++)
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng busy $i',
          createdAt: ++clock,
          author: avery,
          tags: [
            ['h', _random],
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
    // Its mention is older than the newest 50, and still found.
    expect(sinces(_quiet).last, lessThan(wholeWindow));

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
    // Invite still adds both, as shown: the message keeps its `g` tag, and
    // the relay, which here takes it, decides what to do with it.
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
      [quinn.public, avery.public],
    );
    final invited = app.sent(EventKind.streamMessage).last;
    expect(invited.content, '@eng and @Quinn tomorrow');
    expect(invited.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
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

    // NIP-LM's periodic read: the group mentions alone, once an interval
    // while the phone is in the foreground and connected, and none while it
    // is in the background.
    final fullQuiet = fullReads();
    final groupsQuiet = groupReads();
    for (var i = 0; i < 3; i++) {
      await app.settle(
        groupMentionsRecoveryInterval + const Duration(seconds: 10),
      );
    }
    expect(groupReads(), groupsQuiet + 3);
    expect(fullReads(), fullQuiet);
    await background();
    final groupsAway = groupReads();
    for (var i = 0; i < 2; i++) {
      await app.settle(
        groupMentionsRecoveryInterval + const Duration(seconds: 10),
      );
    }
    expect(groupReads(), groupsAway);
    resume();
    await app.settle(_listReads);

    final fullConnected = fullReads();
    final groupsConnected = groupReads();
    app.relay.drop();
    await app.settle(_listReads);
    expect(fullReads(), fullConnected + 1);
    expect(groupReads(), groupsConnected + 1);
    expect(scopes, everyElement(greaterThan(0)));
    scopeListener.close();

    // The phone leaves eng and is added back while it is offline: the
    // notices are stored, and none comes live. The group is the same one, but
    // the phone counts its mentions from the new join, so the join times are
    // read again on reconnecting.
    final joinedBefore = container.read(myMentionableGroupsProvider)[_eng];
    expect(joinedBefore, isNotNull);
    final left = ++clock;
    final gap = ++clock;
    final rejoined = ++clock;
    final whileOut = app.relay.sign(
      kind: EventKind.streamMessage,
      content: '@eng while you were out',
      createdAt: gap,
      author: avery,
      tags: [
        ['h', _general],
        ['g', _eng],
      ],
    );
    final rejoinNotice = notice(
      app.relay,
      _eng,
      EventKind.memberAddedNotification,
      at: rejoined,
    );
    app.relay.seed([
      notice(app.relay, _eng, EventKind.memberRemovedNotification, at: left),
      whileOut,
      rejoinNotice,
    ]);
    // The replicas have the leave but not the rejoin yet.
    app.relay.lagReplicas([rejoinNotice]);
    app.relay.drop();
    await app.settle(_listReads);
    expect(container.read(myMentionableGroupsProvider)[_eng], rejoined);
    // A mention from the gap, before the new join, is not one of the phone's.
    expect(
      container.read(activityProvider).value!.mentions.map((item) => item.id),
      isNot(contains(whileOut.id)),
    );

    // The same when only the group notices' subscription is down: the relay
    // closes it for capacity, and the retry that reopens it finds a leave and
    // a rejoin it missed.
    app.relay.closeLive(
      (filter) =>
          (filter['kinds'] as List?)?.contains(
                EventKind.memberAddedNotification,
              ) ==
              true &&
          (filter['#t'] as List?)?.contains('group') == true,
      'error: too many subscriptions',
    );
    await app.settle(const Duration(seconds: 1));
    final rejoinedAgain = (clock += 3);
    app.relay.seed([
      notice(
        app.relay,
        _eng,
        EventKind.memberRemovedNotification,
        at: rejoinedAgain - 1,
      ),
      notice(
        app.relay,
        _eng,
        EventKind.memberAddedNotification,
        at: rejoinedAgain,
      ),
    ]);
    await app.settle(const Duration(seconds: 60));
    expect(container.read(myMentionableGroupsProvider)[_eng], rejoinedAgain);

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

    // Added back to eng, then removed while the connection is down, with the
    // replicas still listing the phone: after the reconnect the group is
    // gone, not installed with no join time.
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: ++clock);
    app.relay.deliver(
      notice(app.relay, _eng, EventKind.memberAddedNotification),
    );
    await app.settle(_listReads);
    expect(container.read(channelGroupsProvider), contains(_eng));
    final listing = app.relay.stored.lastWhere(
      (event) => event.kind == 39002 && event.getTagValue('d') == _eng,
    );
    _setRoster(app.relay, relayKeys, _eng, [avery.public], at: ++clock);
    app.relay.lagReplicas([
      app.relay.stored.lastWhere(
        (event) => event.kind == 39002 && event.getTagValue('d') == _eng,
      ),
    ]);
    app.relay.staleOnReplicas([listing]);
    app.relay.seed([
      notice(app.relay, _eng, EventKind.memberRemovedNotification),
    ]);
    app.relay.drop();
    await app.settle(_listReads);
    expect(container.read(channelGroupsProvider), isNot(contains(_eng)));

    // The phone joins eng again through a join request, which writes the
    // roster and emits no member-added notice. The roster is newer than the
    // leave, so after the next reconnect the group is installed again.
    app.relay.catchUpReplicas();
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: ++clock);
    app.relay.drop();
    await app.settle(_listReads);
    expect(container.read(channelGroupsProvider), contains(_eng));
    await app.quit();
  });

  testWidgets('an older read of the groups opens no edit subscription once a '
      'newer one has replaced them', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // 700 groups with the phone in each: six chunks of edit subscriptions,
    // opened one after another.
    final ids = ([for (var i = 0; i < 700; i++) _bulkGroup(i)]..sort());
    NostrEvent roster(FakeRelay relay, String id, {required bool phoneIn}) =>
        relay.sign(
          kind: 39002,
          author: relayKeys,
          createdAt: ++clock,
          tags: [
            ['d', id],
            ['t', 'group'],
            if (phoneIn) ['p', relay.pubkey],
            ['p', avery.public],
          ],
        );
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          for (final id in ids) roster(app.relay, id, phoneIn: true),
        ]);
      },
    );
    await app.openTab('Messages');
    await app.settle(_listReads);
    Iterable<Set<String>> editReqs(int from) => [
      for (final req in app.relay.reqs.skip(from))
        for (final filter in req.skip(2).whereType<Map>())
          if ((filter['kinds'] as List?)?.contains(
                EventKind.nip29EditMetadata,
              ) ==
              true)
            if (((filter['#h'] as List?) ?? const []).any(ids.contains))
              {...?filter['#h'] as List?}.cast<String>(),
    ];
    expect(editReqs(0).map((chunk) => chunk.length).toList()..sort(), [
      60,
      128,
      128,
      128,
      128,
      128,
    ]);

    // Every batch of edit subscriptions is open before the metadata is
    // read, so an edit made after that read is not missed.
    bool editsOfGroups(Map<dynamic, dynamic> f) =>
        (f['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) == true &&
        ((f['#h'] as List?) ?? const []).any(ids.contains);
    bool metadataOfGroups(Map<dynamic, dynamic> f) =>
        (f['kinds'] as List?)?.contains(39000) == true &&
        ((f['#d'] as List?) ?? const []).any(ids.contains);
    int indexOf(
      bool Function(Map<dynamic, dynamic>) match, {
      bool last = false,
    }) {
      final at = [
        for (final (i, req) in app.relay.reqs.indexed)
          if (req.skip(2).whereType<Map>().any(match)) i,
      ];
      return last ? at.last : at.first;
    }

    expect(
      indexOf(editsOfGroups, last: true),
      lessThan(indexOf(metadataOfGroups)),
    );

    // Ten groups drop the phone, which re-chunks the rest; the new chunks'
    // REQs are slow to be admitted. Before the first is, 135 more drop it:
    // the phone is left in five. The older read has nothing more to open.
    final from = app.relay.reqs.length;
    final held = app.relay.holdReq(
      match: (filter) =>
          (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
              true &&
          ((filter['#h'] as List?) ?? const []).any(ids.contains),
    );
    Future<void> leave(Iterable<String> left, {bool notify = true}) async {
      for (final id in left) {
        app.relay.stored.removeWhere(
          (event) => event.kind == 39002 && event.getTagValue('d') == id,
        );
        app.relay.seed([roster(app.relay, id, phoneIn: false)]);
      }
      if (!notify) return;
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.memberRemovedNotification,
          createdAt: ++clock,
          author: relayKeys,
          tags: [
            ['p', app.relay.pubkey],
            ['h', left.first],
            ['t', 'group'],
          ],
        ),
      );
    }

    final afterFirst = ids.sublist(10);
    await leave(ids.take(10));
    // Until the first of its chunks has been asked for.
    for (var i = 0; i < 100 && editReqs(from).isEmpty; i++) {
      await app.settle(const Duration(milliseconds: 100));
    }
    expect(editReqs(from), isNotEmpty);
    // The phone resumes, reading the list afresh.
    await leave(afterFirst.sublist(5), notify: false);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 5));
    held.complete();
    await app.settle(_listReads);
    final obsolete = afterFirst.sublist(128 * 5).toSet();
    expect(
      editReqs(from).where((chunk) => chunk.any(obsolete.contains)),
      isEmpty,
      reason: '${editReqs(from).map((c) => c.length).toList()}',
    );

    // The phone is added to a group again. Its edits are followed before its
    // metadata is read, so an edit made after that read is not missed: while
    // the metadata read is held, the follow is already asked for.
    final addedBack = ids.first;
    bool readsAddedBack(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39000) == true &&
        ((filter['#d'] as List?) ?? const []).contains(addedBack);
    final metadataHold = app.relay.holdReq(match: readsAddedBack);
    final fromAdded = app.relay.reqs.length;
    app.relay.stored.removeWhere(
      (event) => event.kind == 39002 && event.getTagValue('d') == addedBack,
    );
    app.relay.seed([roster(app.relay, addedBack, phoneIn: true)]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', addedBack],
          ['t', 'group'],
        ],
      ),
    );
    for (var i = 0; i < 100; i++) {
      final readingMetadata = app.relay.reqs
          .skip(fromAdded)
          .any(
            (req) => req
                .skip(2)
                .whereType<Map<String, dynamic>>()
                .any(readsAddedBack),
          );
      if (readingMetadata) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    expect(
      editReqs(fromAdded).any((chunk) => chunk.contains(addedBack)),
      isTrue,
    );
    metadataHold.complete();
    await app.settle(const Duration(seconds: 5));

    // The relay closes the edit subscription for capacity: it is asked for
    // again after a backoff. One it refuses for another reason is not asked
    // for again on its own (the next list read tries it afresh).
    bool editsOfFive(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
            true &&
        ((filter['#h'] as List?) ?? const []).any(afterFirst.take(5).contains);
    int askedFor() => app.relay.reqs
        .where(
          (req) =>
              req.skip(2).whereType<Map<String, dynamic>>().any(editsOfFive),
        )
        .length;
    var asked = askedFor();
    app.relay.closeLive(editsOfFive, 'error: too many subscriptions');
    // An admin makes a group mentionable while the follow is down: the edit
    // reaches nobody, and shows once the reopened follow reads the list.
    final toggled = afterFirst.first;
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(channelGroupsProvider)[toggled]?.group,
      isNull,
    );
    _replaceMetadata(
      app.relay,
      app.relay.sign(
        kind: 39000,
        author: relayKeys,
        createdAt: ++clock,
        tags: [
          ['d', toggled],
          ['name', 'bulk'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['handle', 'bulk'],
          ['mentionable'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 40));
    expect(askedFor(), asked + 1);
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(channelGroupsProvider)[toggled]?.group,
      isNotNull,
    );
    asked = askedFor();
    app.relay.closeLive(editsOfFive, 'restricted: not allowed');
    await app.settle(const Duration(minutes: 2));
    expect(askedFor(), asked);

    // The phone is added to one more group while the relay is slow to admit
    // its edit follow: the REQ waits past the half second a subscription is
    // waited for, so the metadata is read first. An admin makes the group
    // mentionable in that gap. The follow's EOSE then reads the list once
    // more, and the edit shows without another trigger.
    final late = _bulkGroup(700);
    bool editsOfLate(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
            true &&
        ((filter['#h'] as List?) ?? const []).contains(late);
    bool readsLate(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39000) == true &&
        ((filter['#d'] as List?) ?? const []).contains(late);
    final slowFollow = app.relay.holdReq(match: editsOfLate);
    final fromLate = app.relay.reqs.length;
    app.relay.seed([roster(app.relay, late, phoneIn: true)]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', late],
          ['t', 'group'],
        ],
      ),
    );
    for (var i = 0; i < 300; i++) {
      final readingMetadata = app.relay.reqs
          .skip(fromLate)
          .any(
            (req) =>
                req.skip(2).whereType<Map<String, dynamic>>().any(readsLate),
          );
      if (readingMetadata) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    await app.settle(const Duration(seconds: 2));
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    expect(scope.read(channelGroupsProvider), contains(late));
    expect(scope.read(channelGroupsProvider)[late]?.group, isNull);
    _replaceMetadata(
      app.relay,
      app.relay.sign(
        kind: 39000,
        author: relayKeys,
        createdAt: ++clock,
        tags: [
          ['d', late],
          ['name', 'late'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['handle', 'late'],
          ['mentionable'],
        ],
      ),
    );
    slowFollow.complete();
    await app.settle(_listReads);
    expect(scope.read(channelGroupsProvider)[late]?.group, isNotNull);
    await app.quit();
  });

  testWidgets('a forum post the relay refuses for a group tag reads the group '
      'again, and sending again goes as text', (tester) async {
    const forum = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    NostrEvent engMetadata(FakeRelay relay, {required bool mentionable}) =>
        relay.sign(
          kind: 39000,
          author: relayKeys,
          createdAt: ++clock,
          tags: [
            ['d', _eng],
            ['name', 'eng'],
            ['t', 'group'],
            if (mentionable) ['t', 'mentionable'],
            ['handle', 'eng'],
            if (mentionable) ['mentionable'],
          ],
        );
    final app = await AppJourney.start(
      tester,
      channels: {forum: 'ideas'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.stored.removeWhere(
          (event) => event.kind == 39000 && event.getTagValue('d') == forum,
        );
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            tags: [
              ['d', forum],
              ['name', 'ideas'],
              ['t', 'forum'],
              ['public'],
            ],
          ),
          engMetadata(app.relay, mentionable: true),
          app.relay.sign(
            kind: EventKind.forumPost,
            content: 'first post',
            createdAt: launchedAt - 100,
            author: avery,
            tags: [
              ['h', forum],
            ],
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
          app.relay.sign(
            kind: EventKind.memberAddedNotification,
            createdAt: launchedAt - 500,
            author: relayKeys,
            tags: [
              ['p', app.relay.pubkey],
              ['h', _eng],
              ['t', 'group'],
            ],
          ),
        ]);
      },
    );
    // Mobile lists no forums: this one is reached from a mention of the
    // phone in a post, and answered in its thread.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.forumPost,
        content: 'please weigh in',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', forum],
          ['p', app.relay.pubkey],
        ],
      ),
    );
    await app.openTab('Activity');
    await app.settle(const Duration(seconds: 3));
    await app.tapText('please weigh in');
    await app.settle(const Duration(seconds: 3));
    await tester.tap(find.byTooltip('New post'));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.text('Write your post…'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      composer,
      '${tester.widget<TextField>(composer).controller!.text}new idea',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    // An admin turns eng off with the prompt open, and the phone hears
    // nothing of it. The relay rejects the post for its `g` tag.
    _replaceMetadata(app.relay, engMetadata(app.relay, mentionable: false));
    app.relay.rejectNext(
      groupTagRefusal,
      match: (event) =>
          event.tags.any((tag) => tag[0] == 'g' && tag[1] == _eng),
    );
    await app.tapText('Invite');
    await app.settle(const Duration(milliseconds: 500));
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    await app.settle(const Duration(seconds: 1));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [avery.public],
    );
    // The refusal made the channel list read eng again before the send
    // button can be reached; the draft is kept.
    await app.settle(const Duration(seconds: 10));
    expect(find.textContaining('new idea', findRichText: true), findsOneWidget);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final posts = app.sent(EventKind.forumPost);
    expect(posts, hasLength(2));
    expect(posts.last.content, '@eng new idea');
    expect(posts.last.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(
      app.relay.published.where((event) => event.kind == 9000),
      hasLength(1),
    );
    await app.quit();
  });

  // A phone with the group eng and a relay slow to answer the first read of
  // the phone's groups. Returns once that read is waiting: it belongs to the
  // list's first read, so the channels listed meanwhile are that read's.
  Future<
    ({
      AppJourney app,
      ProviderContainer container,
      Completer<void> slowRoster,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int clock,
    })
  >
  startWithSlowGroups(WidgetTester tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    bool readsRosters(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39002) == true &&
        (filter['#t'] as List?)?.contains('group') == true;
    late final Completer<void> slowRoster;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        NostrEvent metadata(String id, String handle) => app.relay.sign(
          kind: 39000,
          author: relayKeys,
          createdAt: launchedAt - 1000,
          tags: [
            ['d', id],
            ['name', handle],
            ['t', 'group'],
            ['t', 'mentionable'],
            ['handle', handle],
            ['mentionable'],
          ],
        );
        app.relay.seed([
          metadata(_eng, 'eng'),
          metadata(_staff, 'staff'),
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
        slowRoster = app.relay.delayQuery(readsRosters);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    for (var i = 0; i < 150; i++) {
      final held = [
        for (final query in app.relay.queries) ...query,
      ].any(readsRosters);
      if (held) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    await app.settle(const Duration(milliseconds: 200));
    return (
      app: app,
      container: container,
      slowRoster: slowRoster,
      relayKeys: relayKeys,
      avery: avery,
      clock: clock,
    );
  }

  bool listsRandom(ProviderContainer container) =>
      container
          .read(channelsProvider)
          .value
          ?.any((channel) => channel.name == 'random') ??
      false;

  testWidgets('a slow read of the phone’s groups does not hold back the '
      'channel list, and installs them once it answers', (tester) async {
    final run = await startWithSlowGroups(tester);
    expect(listsRandom(run.container), isTrue);
    expect(run.container.read(channelGroupsProvider), isEmpty);
    run.slowRoster.complete();
    await run.app.settle(const Duration(seconds: 3));
    expect(
      run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
      'eng',
    );
    await run.app.quit();
  });

  testWidgets('a slow read of the phone’s groups that a newer read has '
      'replaced is dropped when it answers', (tester) async {
    // The slow read must answer, not time out, for it to be a stale answer.
    final logged = <String>[];
    final printed = debugPrint;
    debugPrint = (message, {wrapWidth}) => logged.add(message ?? '');
    final run = await startWithSlowGroups(tester);
    final app = run.app;
    var clock = run.clock + 10;
    expect(listsRandom(run.container), isTrue);
    expect(run.container.read(channelGroupsProvider), isEmpty);
    // The phone leaves eng and joins staff, with no notice to read the list
    // again for: the phone resumes instead, and that read is fast and
    // installs staff.
    _setRoster(app.relay, run.relayKeys, _eng, [run.avery.public], at: ++clock);
    _setRoster(app.relay, run.relayKeys, _staff, [
      app.relay.pubkey,
      run.avery.public,
    ], at: ++clock);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 1));
    expect(run.container.read(channelGroupsProvider).keys, [_staff]);
    // The slow answer, which lists eng, arrives late and writes nothing.
    run.slowRoster.complete();
    await app.settle(const Duration(milliseconds: 500));
    expect(run.container.read(channelGroupsProvider).keys, [_staff]);
    debugPrint = printed;
    expect(logged.where((line) => line.contains('group read failed')), isEmpty);
    await app.quit();
  });

  testWidgets('a refused subscription for the phone’s own mentions leaves the '
      'group mentions followed and read again', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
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
        // Activity's live subscription for mentions of the phone is refused,
        // each time it is asked for.
        for (var i = 0; i < 8; i++) {
          app.relay.refuseReq(
            (filter) =>
                filter['#p'] != null &&
                (filter['kinds'] as List?)?.contains(46010) == true &&
                (filter['kinds'] as List?)?.contains(40002) == true,
            'restricted: not available',
          );
        }
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: launchedAt - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: EventKind.memberAddedNotification,
            createdAt: launchedAt - 500,
            author: relayKeys,
            tags: [
              ['p', app.relay.pubkey],
              ['h', _eng],
              ['t', 'group'],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Activity');
    await app.settle(_listReads);
    int groupReads() => app.relay.reqs
        .where(
          (req) => req
              .skip(2)
              .whereType<Map>()
              .any((f) => f['#g'] != null && f['#t'] == null),
        )
        .length;
    expect(
      [
        for (final filters in app.relay.liveFilters)
          for (final filter in filters)
            if (filter['#g'] != null) ...filter['#g'] as List,
      ],
      [_eng],
      reason: 'the group mentions are followed live',
    );
    expect(
      app.relay.liveFilters.any(
        (filters) => filters.any(
          (f) =>
              f['#p'] != null && (f['kinds'] as List?)?.contains(46010) == true,
        ),
      ),
      isFalse,
      reason: 'the subscription for the phone’s own mentions was refused',
    );
    final before = groupReads();
    for (var i = 0; i < 2; i++) {
      await app.settle(
        groupMentionsRecoveryInterval + const Duration(seconds: 10),
      );
    }
    expect(groupReads(), before + 2);
    await app.quit();
  });
}

String _bulkGroup(int i) =>
    '77777777-7777-4777-8777-${i.toRadixString(16).padLeft(12, '0')}';
