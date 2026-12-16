import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/shared/profile/profile_event_parser.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_discovery_fetch.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_relay.dart';
import '../helpers/relay_document.dart';
import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _eng = '22222222-2222-4222-8222-222222222222';
const _design = '33333333-3333-4333-8333-333333333333';
const _random = '44444444-4444-4444-8444-444444444444';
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

/// How many queries the channel list's own roster read has made: the ones
/// for the viewer's memberships, which opt out of group rosters. Each read is
/// a page and the empty page after it.
int _listRosterQueries(FakeRelay relay) =>
    [for (final query in relay.queries) ...query]
        .where(
          (f) =>
              (f['kinds'] as List?)?.contains(39002) == true &&
              f['#p'] != null &&
              f['#t'] == null,
        )
        .length;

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
              extensions: const {'buzz-mentionable-groups'},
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
    // channel list reads the group again, and the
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
    // An admin edit: the relay stores fresh metadata. The phone is not told;
    // it reads the groups again with its next channel list read, here on a
    // resume.
    Future<void> adminEditsEng({required bool mentionable}) async {
      _replaceMetadata(app.relay, engMetadata(mentionable: mentionable));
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
    // send fails as any other, with the draft kept. Sending again reads eng
    // afresh, so it goes out as text and adds nobody more.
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
    // and ops, which it is not. Sending reads both afresh, and sending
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

    // Removed from the group: its next mentions no longer mention the phone.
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
    // The message is kept, and judged again: without the group it mentions
    // nobody, so what it leaves is ordinary unread.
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

    // While the app is closed, messages mention the group. On the next launch
    // the groups load only after the first catch-up has read the channel; the
    // mention still earns attention.
    await app.quit();
    // Many mentions of eng in random, and one in a channel nothing else
    // mentions a group in.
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
    // The relay's document is not read yet, and the groups saved with the
    // list stand: the first catch-up judges with them.
    await app.settle();
    expect(random(), 'Needs your attention');
    relayInfo.complete();
    await app.settle(_listReads);
    expect(random(), 'Needs your attention');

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
    // no `#h` names one.
    final groupIds = {_eng, _staff, _ops, _design, ...manyIds};
    expect(everyFilter().where((f) => _namesInH(f, groupIds)), isEmpty);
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

  // The saved channel list as an earlier version left it, with no record of
  // the phone's groups: they are then read from scratch, and judged only once
  // read.
  Future<void> forgetSavedGroups() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where(
      (key) => key.startsWith('buzz.channel-list.v1'),
    )) {
      final json = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
      json.remove('group_ids');
      await prefs.setString(key, jsonEncode(json));
    }
  }

  // The reads of group metadata by id that a send makes of the groups it names
  // (queries to the writer: a replica may not have heard of a change).
  bool sendTimeRead(Map<String, dynamic> filter) =>
      (filter['kinds'] as List?)?.contains(39000) == true &&
      (filter['#t'] as List?)?.contains('mentionable') == true &&
      filter['#d'] != null &&
      filter['consistency'] == 'strong';

  int sendTimeReads(FakeRelay relay) => [
    for (final query in relay.queries)
      for (final filter in query)
        if (sendTimeRead(filter)) filter,
  ].length;

  bool readsGroupRoster(Map<String, dynamic> filter) =>
      (filter['kinds'] as List?)?.contains(39002) == true &&
      (filter['#t'] as List?)?.contains('group') == true;

  Future<void> resume(WidgetTester tester) async {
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
  }

  // A refused send is a failed send: sending again reads the group again and
  // sends it as text, with a channel refresh in between or not.
  for (final refresh in [false, true]) {
    testWidgets(
      'a forum post the relay refuses for a group tag reads the group '
      'again, and sending again goes as text'
      '${refresh ? ', with a refresh before the retry' : ''}',
      (tester) async {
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
        final popover = find.byKey(
          const ValueKey('mention-suggestions-popover'),
        );
        await tester.enterText(composer, '@en');
        await app.settle(const Duration(seconds: 1));
        await tester.tap(
          find.descendant(of: popover, matching: find.text('eng')),
        );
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
        final lists = _listRosterQueries(app.relay);
        final reads = sendTimeReads(app.relay);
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
        // The refusal is a failed send: the draft is back.
        expect(
          find.textContaining('new idea', findRichText: true),
          findsOneWidget,
        );
        // The refusal itself reads nothing.
        await app.settle(const Duration(seconds: 1));
        expect(sendTimeReads(app.relay), reads);
        if (refresh) {
          // A channel refresh in the middle changes nothing for the retry.
          await resume(tester);
          await app.settle(const Duration(seconds: 2));
        }
        // The next send reads the group once more, and sends it as text.
        final beforeRetry = sendTimeReads(app.relay);
        await tester.tap(find.byIcon(BuzzIcons.arrowUp));
        await app.settle(const Duration(seconds: 2));
        expect(sendTimeReads(app.relay), beforeRetry + 1);
        if (!refresh) {
          // No group read of the channel list.
          expect(_listRosterQueries(app.relay), lists);
        }
        final posts = app.sent(EventKind.forumPost);
        expect(posts, hasLength(2));
        expect(posts.last.content, '@eng new idea');
        expect(posts.last.tags.where((tag) => tag[0] == 'g'), isEmpty);
        expect(
          app.relay.published.where((event) => event.kind == 9000),
          hasLength(1),
        );
        await app.quit();
      },
    );
  }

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
  startWithSlowGroups(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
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
        ...overrides,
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

  testWidgets('a join that lands between the read of the phone’s groups and '
      'the relay admitting the group notices is read once they open', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    bool opensGroupNotices(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(
              EventKind.memberAddedNotification,
            ) ==
            true &&
        (filter['#t'] as List?)?.contains('group') == true;
    late final Completer<void> admitted;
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
        ]);
        _setRoster(app.relay, relayKeys, _eng, [avery.public], at: clock);
        admitted = app.relay.holdReq(opensGroupNotices);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 3));
    // The roster was read and lists the phone in no group; the relay has not
    // admitted the group notices.
    expect(container.read(channelGroupsProvider), isEmpty);
    // The phone is added to eng now, which the notices, not yet open, miss:
    // the subscription asks for them from when the roster read began, so it
    // replays this one itself.
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: ++clock);
    app.relay.seed([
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
    ]);
    final lists = _listRosterQueries(app.relay);
    admitted.complete();
    await app.settle(const Duration(seconds: 3));
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    // Only the groups were read again, not the channel list.
    expect(_listRosterQueries(app.relay), lists);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: ++clock,
        author: avery,
        tags: [
          ['h', _random],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Needs your attention');
    await app.quit();
  });

  testWidgets('a group whose metadata the phone could not read yet is not '
      'off: a draft naming it still sends its group tag', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // The read of the metadata of the groups the phone is in, which names
    // them (the community's own list does not).
    bool readsOwnGroups(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39000) == true &&
        filter['#d'] != null &&
        (filter['authors'] as List?)?.contains(relayKeys.public) == true;
    late final Completer<void> release;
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
        // The community's list loads, and the draft names the group, before
        // the phone's own read of it. That read fails, and so does every
        // other until the send.
        app.relay.seed([
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: launchedAt - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        release = app.relay.holdReq(readsOwnGroups);
        for (var i = 0; i < 20; i++) {
          app.relay.refuseReq(readsOwnGroups, 'error: unavailable');
        }
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      composer,
      '${tester.widget<TextField>(composer).controller!.text}thanks all',
    );
    await app.settle(const Duration(seconds: 1));
    release.complete();
    await app.settle(const Duration(seconds: 2));
    // Nothing is known of eng: not that it is off.
    expect(container.read(channelGroupsProvider)[_eng]?.unknown, isTrue);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.content, '@eng thanks all');
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // The read made for a send is the last word on the groups it names: an own
  // group the channel list saw turn off, and that has been turned on since,
  // keeps its `g` tag, drafted in the composer or restored from a saved draft.
  for (final restored in [false, true]) {
    testWidgets('a group of the phone’s that the channel list saw turn off, '
        'and that is on again, is sent as a group'
        '${restored ? ' from a restored draft' : ''}', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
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
              kind: EventKind.streamMessage,
              content: 'morning',
              createdAt: clock - 100,
              author: avery,
              tags: [
                ['h', _general],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, _eng, [
            app.relay.pubkey,
            avery.public,
          ], at: clock);
        },
      );
      void setEng({required bool mentionable}) => _replaceMetadata(
        app.relay,
        app.relay.sign(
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
        ),
      );
      await app.settle(const Duration(seconds: 12));
      await app.openTab('Messages');
      await app.tapText('general');
      await tester.tap(find.text('Message'));
      await app.settle(const Duration(seconds: 1));
      final composer = find.byType(TextField);
      final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
      await tester.enterText(composer, '@en');
      await app.settle(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: popover, matching: find.text('eng')),
      );
      await app.settle(const Duration(seconds: 1));
      await tester.enterText(
        composer,
        '${tester.widget<TextField>(composer).controller!.text}hello',
      );
      await app.settle(const Duration(seconds: 2));

      if (restored) {
        // The draft is saved, and eng is off when the phone starts again.
        await app.quit();
        setEng(mentionable: false);
        await app.launch();
        await app.openTab('Messages');
        await app.settle(_listReads);
      } else {
        setEng(mentionable: false);
        await resume(tester);
        await app.settle(_listReads);
      }
      // The channel list saw eng turn off, and has not seen it on again.
      final listed = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(channelGroupsProvider)[_eng];
      expect(listed?.unknown, isFalse);
      expect(listed?.group, isNull);
      setEng(mentionable: true);
      if (restored) {
        await app.tapText('general');
        await app.settle(const Duration(seconds: 2));
        await tester.tap(find.textContaining('hello', findRichText: true));
        await app.settle(const Duration(seconds: 1));
        // The picker's groups are read, and the merged view of them leaves
        // eng out: the channel list's own entry for it is still off.
        final warm = ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        )..listen(mentionableGroupsProvider, (_, _) {});
        await app.settle(const Duration(seconds: 5));
        expect(warm.read(mentionableGroupsProvider).value, isEmpty);
      }
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await app.settle();
      app.expectSees(['1 member of @eng is not in this conversation']);
      await app.tapText('Do nothing');
      final sent = app.sent(EventKind.streamMessage).last;
      expect(sent.content, '@eng hello');
      expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
        ['g', _eng],
      ]);
      await app.quit();
    });
  }

  // A send reads the metadata of the groups it names, once, and nothing when
  // it names none.
  testWidgets('a send that names no group does no group read, and one that '
      'names a group does one', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: launchedAt - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'standup notes',
            createdAt: launchedAt - 90,
            author: avery,
            tags: [
              ['h', _random],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    final reads = sendTimeReads(app.relay);
    await app.tapText('random');
    await app.send('a plain note');
    await app.settle(const Duration(seconds: 2));
    expect(app.sent(EventKind.streamMessage).single.content, 'a plain note');
    expect(sendTimeReads(app.relay), reads);
    await app.back();
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 2));
    // Naming eng reads it once: the prompt asks about its members outside.
    expect(sendTimeReads(app.relay), reads + 1);
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    expect(sendTimeReads(app.relay), reads + 1);
    final sent = app.sent(EventKind.streamMessage).last;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // The reads of group mentions: requests that ask for posts by `g` tag.
  int mentionReads(FakeRelay relay) =>
      relay.queries.where((q) => q.any((f) => f['#g'] != null)).length;

  // The channels a catch-up reads, by the history reads asking for them.
  int channelHistoryReads(FakeRelay relay) => [
    for (final query in relay.queries)
      for (final filter in query)
        if (filter['#h'] != null &&
            (filter['kinds'] as List?)?.contains(EventKind.streamMessage) ==
                true)
          filter,
  ].length;

  // A post that names only a group, arriving in a muted channel while the
  // phone's addition to the group is still being read, is dropped as it
  // arrives. The group's arrival reads that channel again.
  // Whether the phone was in the group when the app started decides which
  // channels the group's return must read again: those that began without it,
  // or those that skipped a post since.
  for (final startedIn in [false, true]) {
    testWidgets('a live post naming a group in a muted channel, while the '
        'phone’s ${startedIn ? 'return to' : 'addition to'} the group is read, '
        'counts once it is read', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general', _random: 'random'},
        overrides: [
          channelMutesProvider.overrideWith(() => _Muted({_random})),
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
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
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
              kind: EventKind.streamMessage,
              content: 'standup notes',
              createdAt: clock - 90,
              author: avery,
              tags: [
                ['h', _random],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, _eng, [
            if (startedIn) app.relay.pubkey,
            avery.public,
          ], at: clock);
        },
      );
      await app.openTab('Messages');
      await app.settle(const Duration(seconds: 12));
      expect(app.badges['random'], isNull);
      if (startedIn) {
        // Out of eng, and back in below.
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
      }
      // Added to eng: the read of the phone's groups is waiting when the post
      // arrives.
      _setRoster(app.relay, relayKeys, _eng, [
        app.relay.pubkey,
        avery.public,
      ], at: ++clock);
      final held = app.relay.delayQuery(readsGroupRoster);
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
      await app.settle(const Duration(seconds: 2));
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng standup moved',
          createdAt: ++clock,
          author: avery,
          tags: [
            ['h', _random],
            ['g', _eng],
          ],
        ),
      );
      await app.settle(const Duration(seconds: 2));
      expect(app.badges['random'], isNull);
      held.complete();
      await app.settle(const Duration(seconds: 12));
      expect(app.badges['random'], 'Needs your attention');
      await app.quit();
    });
  }

  // A group that arrives with nothing to gain, because the phone is in none,
  // makes no channel read again.
  testWidgets('a relay document that lands with no group for the phone reads '
      'no channel again', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final document = Completer<void>();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        channelMutesProvider.overrideWith(() => _Muted({_random})),
        relayDocumentOverride(
          () => document.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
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
            kind: EventKind.streamMessage,
            content: 'standup notes',
            createdAt: launchedAt - 90,
            author: avery,
            tags: [
              ['h', _random],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [avery.public], at: launchedAt);
      },
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 12));
    final reads = channelHistoryReads(app.relay);
    document.complete();
    await app.settle(const Duration(seconds: 12));
    expect(channelHistoryReads(app.relay), reads);
    // No group gained: no read of mentions either.
    expect(mentionReads(app.relay), 0);
    await app.quit();
  });

  testWidgets('a failed read of the phone’s groups is read again by itself, '
      'and never reads the channel list', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    bool readsOwnGroups(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(39000) == true &&
        filter['#d'] != null &&
        (filter['authors'] as List?)?.contains(relayKeys.public) == true;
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
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
            ],
          ),
        ]);
        // The read of eng's metadata beside the list fails.
        app.relay.refuseReq(readsOwnGroups, 'error: unavailable');
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    // The groups are read again on their own backoff.
    await app.settle(const Duration(seconds: 12));
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    expect(_listRosterQueries(app.relay), 2);
    await app.quit();
  });

  testWidgets('a relay document that lands after the channel list reads the '
      'groups only, and judges the unread posts again', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final document = Completer<void>();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        channelMutesProvider.overrideWith(() => _Muted({_random})),
        relayDocumentOverride(
          () => document.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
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
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
            ],
          ),
          // Posted in a muted channel, naming only the group.
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng standup moved',
            createdAt: launchedAt - 50,
            author: avery,
            tags: [
              ['h', _random],
              ['g', _eng],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 4));
    expect(app.badges['random'], isNull);
    final lists = _listRosterQueries(app.relay);
    document.complete();
    await app.settle(const Duration(seconds: 12));
    expect(app.badges['random'], 'Needs your attention');
    // Only the groups were read: the channel list was not.
    expect(_listRosterQueries(app.relay), lists);
    await app.quit();
  });

  // A phone in eng, with the groups read and installed, and a relay whose
  // replicas can lag behind its writer.
  Future<
    ({
      AppJourney app,
      ProviderContainer container,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int clock,
    })
  >
  startInEng(WidgetTester tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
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
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.settle(const Duration(seconds: 12));
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    return (
      app: app,
      container: container,
      relayKeys: relayKeys,
      avery: avery,
      clock: clock,
    );
  }

  NostrEvent leaveNotice(FakeRelay relay, nostr.Keys relayKeys, int at) =>
      relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: at,
        author: relayKeys,
        tags: [
          ['p', relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      );

  // A join while the phone is disconnected is replayed by the group notices,
  // which each connection asks for from the start of its own roster read; the
  // roster read itself reaches a replica that has not heard of it.
  testWidgets('a join while the phone is disconnected is replayed by the '
      'group notices when it reconnects', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    var clock = run.clock + 10;
    // Out of eng, then the connection drops and eng is joined again meanwhile.
    _setRoster(app.relay, run.relayKeys, _eng, [run.avery.public], at: ++clock);
    app.relay.deliver(leaveNotice(app.relay, run.relayKeys, ++clock));
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider), isEmpty);
    app.relay.lagReplica();
    app.relay.drop();
    _setRoster(app.relay, run.relayKeys, _eng, [
      app.relay.pubkey,
      run.avery.public,
    ], at: ++clock);
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    ]);
    await app.settle(_listReads);
    expect(
      run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
      'eng',
    );
    await app.quit();
  });

  // Until the relay's document is read, it is not known whether it routes
  // group mentions, so a draft that names a group is not sent with its tag.
  testWidgets('a restored draft that names a group is not sent while the '
      'relay’s document is unread, and is sent once it is', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var document = Completer<void>()..complete();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => document.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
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
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      composer,
      '${tester.widget<TextField>(composer).controller!.text}hello',
    );
    await app.settle(const Duration(seconds: 2));
    // The draft is saved, and the document is slow when the app starts again.
    await app.quit();
    document = Completer<void>();
    await app.launch();
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.textContaining('hello', findRichText: true));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 2));
    expect(app.sees('Couldn’t check members'), isTrue);
    expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
    // Read, the document lets the send through with its group.
    document.complete();
    await app.settle(const Duration(seconds: 3));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // A replica that still shows a group as off, when the writer has turned it
  // on, must not decide the send: the read is from the writer.
  testWidgets('a group a lagging replica still shows as off, and the writer '
      'shows as on, is sent as a group', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    var clock = run.clock + 10;
    NostrEvent eng({required bool mentionable}) => app.relay.sign(
      kind: 39000,
      author: run.relayKeys,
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
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    // Off, which a replica takes in, and on again, which only the writer has.
    _replaceMetadata(app.relay, eng(mentionable: false));
    app.relay.lagReplica();
    _replaceMetadata(app.relay, eng(mentionable: true));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // When the first read of the relay's document failed, Retry reads it again
  // at once instead of waiting for the next scheduled read (five minutes).
  // A draft edited while that read is out is not what Retry was tapped on: it
  // is not sent, and the edit stays in the editor.
  // Retry is of the draft that failed: written over after the failure, or
  // edited while the document is read, it sends nothing.
  for (final mode in ['plain', 'edited', 'replaced']) {
    final edited = mode == 'edited';
    final replaced = mode == 'replaced';
    testWidgets('Retry of a send that waits on a relay document that failed to '
        'load reads it again, '
        '${edited
            ? 'and sends nothing if the draft is edited meanwhile'
            : replaced
            ? 'and sends nothing if the draft was replaced before the tap'
            : 'and the send carries its group'}', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      var answers = true;
      var reads = 0;
      Completer<void>? hold;
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general'},
        overrides: [
          verifiedProfileDiscoveryFetchProvider.overrideWith(
            (ref) => () async {
              reads++;
              if (!answers) throw Exception('NIP-11 status 503');
              await hold?.future;
              return {
                'self': relayKeys.public,
                'supported_extensions': ['buzz-mentionable-groups'],
              };
            },
          ),
        ],
        beforeLaunch: (app) {
          app.relay.seed([
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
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
              kind: EventKind.streamMessage,
              content: 'morning',
              createdAt: clock - 100,
              author: avery,
              tags: [
                ['h', _general],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, _eng, [
            app.relay.pubkey,
            avery.public,
          ], at: clock);
        },
      );
      await app.openTab('Messages');
      await app.tapText('general');
      await tester.tap(find.text('Message'));
      await app.settle(const Duration(seconds: 1));
      final composer = find.byType(TextField);
      final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
      await tester.enterText(composer, '@en');
      await app.settle(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: popover, matching: find.text('eng')),
      );
      await app.settle(const Duration(seconds: 1));
      await tester.enterText(
        composer,
        '${tester.widget<TextField>(composer).controller!.text}hello',
      );
      await app.settle(const Duration(seconds: 2));
      // The draft is saved, and the document fails on the next start.
      await app.quit();
      answers = false;
      await app.launch();
      await app.openTab('Messages');
      await app.tapText('general');
      await tester.tap(find.textContaining('hello', findRichText: true));
      await app.settle(const Duration(seconds: 1));
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await app.settle(const Duration(seconds: 2));
      expect(app.sees('Couldn’t check members'), isTrue);
      expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
      // The endpoint is back; Retry reads the document now, not in five minutes.
      answers = true;
      final before = reads;
      if (replaced) {
        // The draft is cleared and a plain note typed, with the error showing.
        await tester.enterText(find.byType(TextField), 'a plain note');
        await app.settle(const Duration(milliseconds: 500));
        await app.tapText('Retry');
        expect(reads, before);
        expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'a plain note',
        );
        await app.quit();
        return;
      }
      if (edited) hold = Completer<void>();
      await app.tapText('Retry');
      if (edited) {
        await app.settle(const Duration(seconds: 1));
        await tester.enterText(find.byType(TextField), 'something else');
        await app.settle(const Duration(milliseconds: 500));
        hold!.complete();
        await app.settle(const Duration(seconds: 3));
        expect(reads, greaterThan(before));
        expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'something else',
        );
        await app.quit();
        return;
      }
      await app.settle(const Duration(seconds: 2));
      expect(reads, greaterThan(before));
      app.expectSees(['1 member of @eng is not in this conversation']);
      await app.tapText('Do nothing');
      final sent = app.sent(EventKind.streamMessage).single;
      expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
        ['g', _eng],
      ]);
      await app.quit();
    });
  }

  // A failed send's row in the composer, as a recovered upload leaves one:
  // saved text that names eng, with a Retry of its own.
  Future<void> seedFailedRow(
    ({
      AppJourney app,
      ProviderContainer container,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int clock,
    })
    run,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'compose_drafts_v1:https://relay.test:${run.app.relay.pubkey}',
      jsonEncode([
        {
          'key': 'upload:row-1',
          'channel_id': _general,
          'text': '@eng from a row',
          'mentions': [
            {'start': 0, 'end': 4, 'pubkey': groupMentionKey(_eng)},
          ],
          'updated_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        },
      ]),
    );
    run.container.invalidate(composeDraftsProvider);
  }

  // A row's Retry and the composer's Send are different sends: one waiting on
  // its check of the groups does not hold up the other.
  testWidgets('a composer Send during a failed row’s check of its groups '
      'still sends', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await seedFailedRow(run);
    await app.openTab('Messages');
    await app.tapText('general');
    await app.settle(const Duration(seconds: 1));
    // The composer's draft is written first, so its revision is the one the
    // row's check starts under.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'a plain note');
    await app.settle(const Duration(milliseconds: 500));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(milliseconds: 500));
    expect(sendTimeReads(app.relay), 1);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    held.complete();
    await app.settle(const Duration(seconds: 1));
    await app.quit();
  });

  testWidgets('a failed row’s Retry during the composer’s check of its groups '
      'still runs', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await seedFailedRow(run);
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 500));
    expect(sendTimeReads(app.relay), 1);
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(milliseconds: 500));
    // The row's own check read the group too.
    expect(sendTimeReads(app.relay), 2);
    held.complete();
    await app.settle(const Duration(seconds: 1));
    await app.quit();
  });

  // The Retry a failed check of a row offers is the row's: typing in the
  // composer meanwhile does not take it away.
  testWidgets('typing in the composer before the Retry of a failed row’s '
      'check of its groups still sends the row', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var answers = false;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        verifiedProfileDiscoveryFetchProvider.overrideWith(
          (ref) => () async {
            if (!answers) throw Exception('NIP-11 status 503');
            return {
              'self': relayKeys.public,
              'supported_extensions': ['buzz-mentionable-groups'],
            };
          },
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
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
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'compose_drafts_v1:https://relay.test:${app.relay.pubkey}',
      jsonEncode([
        {
          'key': 'upload:row-1',
          'channel_id': _general,
          'text': '@eng from a row',
          'mentions': [
            {'start': 0, 'end': 4, 'pubkey': groupMentionKey(_eng)},
          ],
          'updated_at': clock,
        },
      ]),
    );
    container.invalidate(composeDraftsProvider);
    await app.openTab('Messages');
    await app.tapText('general');
    await app.settle(const Duration(seconds: 1));
    // The relay's document is unread, so the check of the row's group fails.
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(seconds: 2));
    expect(app.sees('Couldn’t check members'), isTrue);
    // Something typed in the composer, the endpoint back, and Retry on the
    // error: the row's, not the composer's.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'meanwhile');
    await app.settle(const Duration(milliseconds: 500));
    answers = true;
    await tester.tap(find.text('Retry').last);
    await app.settle(const Duration(seconds: 2));
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.content, '@eng from a row');
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // The community's groups failing to be read does not take the phone's own
  // from the picker or from the pills.
  testWidgets('the phone’s own group is offered, and its pill drawn, though '
      'the read of the community’s groups failed', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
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
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
        // The community's list of mentionable groups (no `#d`) is refused.
        for (var i = 0; i < 5; i++) {
          app.relay.refuseReq(
            (filter) =>
                (filter['kinds'] as List?)?.contains(39000) == true &&
                (filter['#t'] as List?)?.contains('mentionable') == true &&
                filter['#d'] == null,
            'error: unavailable',
          );
        }
      },
    );
    await app.settle(const Duration(seconds: 12));
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    // The own group, from the channel list, is offered.
    expect(
      find.descendant(of: popover, matching: find.text('eng')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      composer,
      '${tester.widget<TextField>(composer).controller!.text}hello',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    await app.tapText('Do nothing');
    await app.settle(const Duration(seconds: 2));
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    // The sent message draws the group as a pill.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MessageMentionPill &&
            widget.pubkey == groupMentionKey(_eng) &&
            widget.label == 'eng',
      ),
      findsOneWidget,
    );
    await app.quit();
  });

  // The community's list failing to be read, and a lookup of one of the phone's
  // groups answering (it is cached), does not make the list known: a restored
  // pick of a group outside whose own lookup fails keeps its `g` tag.
  testWidgets('a lookup of one group does not settle a community read that '
      'failed: an outside group’s tag stays when its lookup fails', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
          for (final (id, handle) in [(_eng, 'eng'), (_ops, 'ops')])
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
              tags: [
                ['d', id],
                ['name', handle],
                ['t', 'group'],
                ['t', 'mentionable'],
                ['handle', handle],
                ['mentionable'],
              ],
            ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
        _setRoster(app.relay, relayKeys, _ops, [avery.public], at: clock);
        for (var i = 0; i < 50; i++) {
          app.relay.refuseReq(
            (filter) =>
                (filter['kinds'] as List?)?.contains(39000) == true &&
                (filter['#t'] as List?)?.contains('mentionable') == true &&
                filter['#d'] == null,
            'error: unavailable',
          );
        }
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.settle(const Duration(seconds: 12));
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    await app.tapText('Do nothing');
    await app.settle(const Duration(seconds: 2));
    expect(app.sent(EventKind.streamMessage), hasLength(1));
    // Its lookup answered and was cached, but the community read never did.
    expect(container.read(communityGroupsSettledProvider), isFalse);
    // A restored draft naming ops, outside, whose own lookup fails.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'compose_drafts_v1:https://relay.test:${app.relay.pubkey}',
      jsonEncode([
        {
          'key': _general,
          'channel_id': _general,
          'text': '@ops hello',
          'mentions': [
            {'start': 0, 'end': 4, 'pubkey': groupMentionKey(_ops)},
          ],
          'updated_at': clock,
        },
      ]),
    );
    container.invalidate(composeDraftsProvider);
    await app.settle(const Duration(seconds: 1));
    app.relay.failQuery(
      (filter) =>
          (filter['kinds'] as List?)?.contains(39000) == true &&
          (filter['#d'] as List?)?.contains(_ops) == true,
    );
    await app.back();
    await app.tapText('general');
    await app.settle(const Duration(seconds: 2));
    await tester.tap(find.textContaining('hello', findRichText: true));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @ops is not in this conversation']);
    await app.tapText('Do nothing');
    final last = app.sent(EventKind.streamMessage).last;
    expect(last.content, '@ops hello');
    expect(last.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _ops],
    ]);
    await app.quit();
  });

  // The check a send makes of its groups runs once for two taps.
  testWidgets('a second tap on Send, while the groups are being read for the '
      'first, reads nothing more', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final reads = sendTimeReads(app.relay);
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(sendTimeReads(app.relay), reads + 1);
    held.complete();
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    expect(app.sent(EventKind.streamMessage), hasLength(1));
    await app.quit();
  });

  // The notices are asked for from when they were last live: a join early in
  // a disconnect of minutes is replayed, though the reconnect is long after it
  // and the roster read reaches a replica that has not heard of it.
  testWidgets('a join early in a disconnect of several minutes is replayed '
      'by the group notices when the phone reconnects', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    var now = DateTime.now();
    final startedAt = now.millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        channelDirectoryClockProvider.overrideWithValue(() => now),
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: startedAt - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [avery.public], at: startedAt);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 12));
    expect(container.read(channelGroupsProvider), isEmpty);
    // The connection drops; the replica stays as it is; the phone is added to
    // eng a minute later, and is back five minutes after the drop.
    app.relay.lagReplica();
    app.relay.drop();
    await tester.pump();
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: startedAt + 60);
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: startedAt + 60,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    ]);
    now = now.add(const Duration(minutes: 5));
    await app.settle(_listReads);
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    await app.quit();
  });

  // A tap on a draft that has changed since is another send: the one waiting
  // on the group lookup stops, and the edited message goes out.
  testWidgets('Send tapped on an edited draft, while the groups of the first '
      'are being read, sends the edited one', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 300));
    await tester.enterText(composer, 'a plain note');
    await app.settle(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    // The lookup of the first answers, too late for that draft.
    held.complete();
    await app.settle(const Duration(seconds: 2));
    // The first draft's prompt never comes up over the conversation that moved
    // on.
    expect(app.sees('1 member of @eng'), isFalse);
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    await app.quit();
  });

  // A failed read of the groups is read again by itself, but not while the app
  // is in the background: it would only fail again and back off further.
  testWidgets('a failed read of the phone’s groups waits for the foreground '
      'to be read again', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
        app.relay.failQuery(readsGroupRoster);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    int groupReads() => [
      for (final query in app.relay.queries)
        for (final filter in query)
          if (readsGroupRoster(filter)) filter,
    ].length;
    // The first read failed, and the retry is due in a few seconds.
    expect(container.read(channelGroupsProvider), isEmpty);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    final reads = groupReads();
    await app.settle(const Duration(minutes: 3));
    expect(groupReads(), reads);
    expect(container.read(channelGroupsProvider), isEmpty);
    // Back in the foreground, the read is made.
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(_listReads);
    expect(groupReads(), greaterThan(reads));
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    await app.quit();
  });

  // A notice replayed after a reconnect reads the groups from the writer once
  // more, though it was applied: the reconnect's own read of the groups may
  // come from a replica that has not heard of the join, and would undo it.
  testWidgets('a join the writer confirmed is not undone by a lagging replica '
      'after a reconnect', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    var clock = run.clock + 10;
    // Out of eng, the replica taking that in, and in again, which only the
    // writer has heard of.
    _setRoster(app.relay, run.relayKeys, _eng, [run.avery.public], at: ++clock);
    app.relay.deliver(leaveNotice(app.relay, run.relayKeys, ++clock));
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider), isEmpty);
    app.relay.lagReplica();
    _setRoster(app.relay, run.relayKeys, _eng, [
      app.relay.pubkey,
      run.avery.public,
    ], at: ++clock);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: ++clock,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNotNull);
    app.relay.drop();
    await app.settle(const Duration(seconds: 30));
    expect(app.relay.sockets.length, greaterThan(1), reason: 'reconnected');
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNotNull);
    await app.quit();
  });

  // The read of the groups after a notice is from the writer all through: the
  // metadata of a group just created is not on a replica yet, and a read from
  // there would install the group as off. If that strong read of the metadata
  // fails, the retry is still from the writer (the replica is still behind
  // then): the notice was not read for until a read of it was complete.
  for (final failOnce in [false, true]) {
    testWidgets('a group created and joined while a replica lags its metadata '
        'installs as mentionable after the notice'
        '${failOnce ? ', though the first read of its metadata fails' : ''}', (
      tester,
    ) async {
      final run = await startInEng(tester);
      final app = run.app;
      var clock = run.clock + 10;
      app.relay.lagReplica();
      if (failOnce) {
        app.relay.failQuery(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39000) == true &&
              filter['#d'] != null &&
              filter['consistency'] == 'strong',
        );
      }
      app.relay.seed([
        app.relay.sign(
          kind: 39000,
          author: run.relayKeys,
          createdAt: ++clock,
          tags: [
            ['d', _ops],
            ['name', 'ops'],
            ['t', 'group'],
            ['t', 'mentionable'],
            ['handle', 'ops'],
            ['mentionable'],
          ],
        ),
      ]);
      _setRoster(app.relay, run.relayKeys, _ops, [
        app.relay.pubkey,
        run.avery.public,
      ], at: ++clock);
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.memberAddedNotification,
          createdAt: ++clock,
          author: run.relayKeys,
          tags: [
            ['p', app.relay.pubkey],
            ['h', _ops],
            ['t', 'group'],
          ],
        ),
      );
      await app.settle(_listReads);
      expect(
        run.container.read(channelGroupsProvider)[_ops]?.group?.handle,
        'ops',
      );
      await app.quit();
    });
  }

  // The phone leaves eng, and its writer read of the groups is waiting when
  // the channel list starts a refresh, whose read reaches a replica that
  // still lists eng. Whichever answers first, the phone ends up out of eng.
  for (final replicaFirst in [true, false]) {
    testWidgets('a group read begun by a leave notice and a refresh whose '
        'replica still lists the group: ${replicaFirst ? 'the replica' : 'the writer'} '
        'answers first', (tester) async {
      final run = await startInEng(tester);
      final app = run.app;
      final writer = app.relay.delayQuery(readsGroupRoster);
      final refresh = app.relay.delayQuery(readsGroupRoster);
      app.relay.lagReplica();
      _setRoster(app.relay, run.relayKeys, _eng, [
        run.avery.public,
      ], at: run.clock + 5);
      app.relay.deliver(leaveNotice(app.relay, run.relayKeys, run.clock + 6));
      await app.settle(const Duration(milliseconds: 500));
      await resume(tester);
      await app.settle(const Duration(seconds: 2));
      for (final held in replicaFirst ? [refresh, writer] : [writer, refresh]) {
        held.complete();
        await app.settle(const Duration(seconds: 1));
      }
      await app.settle(const Duration(seconds: 3));
      expect(run.container.read(channelGroupsProvider), isEmpty);
      await app.quit();
    });

    testWidgets('a leave notice that arrives while a refresh reads a replica '
        'that still lists the group: ${replicaFirst ? 'the replica' : 'the writer'} '
        'is released first', (tester) async {
      final run = await startInEng(tester);
      final app = run.app;
      final replica = app.relay.delayQuery(readsGroupRoster);
      final writer = app.relay.delayQuery(readsGroupRoster);
      app.relay.lagReplica();
      await resume(tester);
      await app.settle(const Duration(seconds: 2));
      _setRoster(app.relay, run.relayKeys, _eng, [
        run.avery.public,
      ], at: run.clock + 5);
      app.relay.deliver(leaveNotice(app.relay, run.relayKeys, run.clock + 6));
      await app.settle(const Duration(milliseconds: 500));
      for (final held in replicaFirst ? [replica, writer] : [writer, replica]) {
        held.complete();
        await app.settle(const Duration(seconds: 1));
      }
      await app.settle(const Duration(seconds: 3));
      expect(run.container.read(channelGroupsProvider), isEmpty);
      await app.quit();
    });
  }

  // A group mention is kept as the message it was. Leaving the group takes
  // away the attention it earned (and in a muted channel, the unread), and
  // joining it again brings both back: nothing was dropped on the way.
  for (final muted in [false, true]) {
    testWidgets('a ${muted ? 'muted ' : ''}channel’s mention of a group '
        'loses its attention when the phone leaves the group and gets it '
        'back when it rejoins', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general', _random: 'random'},
        overrides: [
          if (muted) channelMutesProvider.overrideWith(() => _Muted({_random})),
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
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
              tags: [
                ['d', _eng],
                ['name', 'eng'],
                ['t', 'group'],
                ['t', 'mentionable'],
                ['handle', 'eng'],
                ['mentionable'],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, _eng, [
            app.relay.pubkey,
            avery.public,
          ], at: clock);
        },
      );
      await app.openTab('Messages');
      await app.settle(const Duration(seconds: 12));
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng standup moved',
          createdAt: ++clock,
          author: avery,
          tags: [
            ['h', _random],
            ['g', _eng],
          ],
        ),
      );
      await app.settle();
      expect(app.badges['random'], 'Needs your attention');

      // Out of eng: the message mentions the phone no more.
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
      expect(app.badges['random'], muted ? isNull : 'Unread');

      // Back in eng: the message kept mentions the phone again.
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
      expect(app.badges['random'], 'Needs your attention');
      await app.quit();
    });
  }

  testWidgets('a muted channel’s mention of a group is found once a failed '
      'read of the phone’s groups succeeds on retry', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        channelMutesProvider.overrideWith(() => _Muted({_random})),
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
            kind: EventKind.streamMessage,
            content: '@eng standup moved',
            createdAt: launchedAt - 50,
            author: avery,
            tags: [
              ['h', _random],
              ['g', _eng],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: launchedAt);
        // The roster read fails beside the list, and again on its retry: the
        // catch-up judges without the groups.
        for (var i = 0; i < 2; i++) {
          app.relay.failQuery(readsGroupRoster);
        }
      },
    );
    // The retry reads the groups, and the mention is found.
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 20));
    expect(app.badges['random'], 'Needs your attention');
    await app.quit();
  });

  // A launch whose read of the phone's groups is held, after posts [seed]
  // left in the channels while the app was closed. The relay holds the
  // read until the completer completes.
  Future<({AppJourney app, Completer<void> release, String? Function() random})>
  coldStartHeld(
    WidgetTester tester, {
    required bool muted,
    required List<NostrEvent> Function(AppJourney app, nostr.Keys avery) seed,
  }) async {
    final first = await startWithSlowGroups(
      tester,
      overrides: [
        if (muted) channelMutesProvider.overrideWith(() => _Muted({_random})),
      ],
    );
    first.slowRoster.complete();
    await first.app.settle(const Duration(seconds: 3));
    final app = first.app;
    await app.quit();
    await forgetSavedGroups();
    app.relay.seed(seed(app, first.avery));
    final release = app.relay.delayQuery(readsGroupRoster);
    final before = app.relay.queries.length;
    await app.launch();
    await app.openTab('Messages');
    for (var i = 0; i < 150; i++) {
      final held = [
        for (final query in app.relay.queries.skip(before)) ...query,
      ].any(readsGroupRoster);
      if (held) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    await app.settle(const Duration(milliseconds: 500));
    String? random() => app.badges.entries
        .where((entry) => entry.key.startsWith('random'))
        .map((entry) => entry.value)
        .firstOrNull;
    return (app: app, release: release, random: random);
  }

  // A reply that names the group, in a thread the phone never followed, counts
  // as a mention: the read of the group's mentions judges threads as the
  // catch-up does. With no saved word of the groups the catch-up was blind to
  // them everywhere, so the first gain reads every channel, not only a muted
  // one.
  for (final muted in [true, false]) {
    testWidgets('a reply naming a group, in a thread the phone never followed '
        'in ${muted ? 'a muted' : 'an unmuted'} channel, counts once a slow read '
        'of the groups answers', (tester) async {
      final run = await coldStartHeld(
        tester,
        muted: muted,
        seed: (app, avery) {
          final root = app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'release checklist',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 10,
            author: avery,
            tags: [
              ['h', _random],
            ],
          );
          return [
            root,
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: '@eng can someone sign off?',
              createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 20,
              author: avery,
              tags: [
                ['h', _random],
                ['e', root.id, '', 'root'],
                ['e', root.id, '', 'reply'],
                ['g', _eng],
              ],
            ),
          ];
        },
      );
      // Judged without the group: a muted channel counts nothing, and the root
      // is ordinary unread elsewhere.
      expect(run.random(), muted ? isNull : 'Unread');
      run.release.complete();
      await run.app.settle(const Duration(seconds: 3));
      expect(run.random(), 'Needs your attention');
      await run.app.quit();
    });
  }

  // More newer posts than a catch-up window (1,000) cannot hide an older post
  // that names the group: the read asks for posts by their `g` tag.
  testWidgets('a muted channel’s older post naming a group is found behind '
      '1,100 newer posts', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) {
        final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        return [
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng standup moved',
            createdAt: at + 5,
            author: avery,
            tags: [
              ['h', _random],
              ['g', _eng],
            ],
          ),
          for (var i = 0; i < 1100; i++)
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: 'noise $i',
              createdAt: at + 10 + i,
              author: avery,
              tags: [
                ['h', _random],
              ],
            ),
        ];
      },
    );
    expect(run.random(), isNull);
    run.release.complete();
    await run.app.settle(const Duration(seconds: 3));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  // A channel's window is asked for in one request, whatever it holds: 600
  // posts naming a group, with the channels' other windows, are one request.
  testWidgets('600 posts naming a group are read in one request', (
    tester,
  ) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) {
        final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        return [
          for (var i = 0; i < 600; i++)
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: '@eng item $i',
              createdAt: at + 10 + i,
              author: avery,
              tags: [
                ['h', _random],
                ['g', _eng],
              ],
            ),
        ];
      },
    );
    final reads = mentionReads(run.app.relay);
    run.release.complete();
    await run.app.settle(const Duration(seconds: 3));
    expect(run.random(), 'Needs your attention');
    expect(mentionReads(run.app.relay) - reads, 1);
    await run.app.quit();
  });

  // A busy channel's posts naming the group cannot crowd out a quiet muted
  // channel's older one: each channel has a window of its own.
  testWidgets('a busy channel naming a group does not crowd out a quiet '
      'muted one', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) {
        final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        return [
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng standup moved',
            createdAt: at + 5,
            author: avery,
            tags: [
              ['h', _random],
              ['g', _eng],
            ],
          ),
          for (var i = 0; i < 1100; i++)
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: '@eng busy $i',
              createdAt: at + 10 + i,
              author: avery,
              tags: [
                ['h', _general],
                ['g', _eng],
              ],
            ),
        ];
      },
    );
    expect(run.random(), isNull);
    run.release.complete();
    await run.app.settle(const Duration(seconds: 3));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  // A read of mentions that fails is read again on a backoff of its own.
  testWidgets('a failed read of the posts naming a group is read again by '
      'itself', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => [
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng standup moved',
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
          author: avery,
          tags: [
            ['h', _random],
            ['g', _eng],
          ],
        ),
      ],
    );
    // The request fails, and so does each channel's fallback read.
    run.app.relay.failQuery((filter) => filter['#g'] != null);
    for (var i = 0; i < 2; i++) {
      run.app.relay.refuseReq(
        (filter) => filter['#g'] != null,
        'error: unavailable',
      );
    }
    run.release.complete();
    await run.app.settle(const Duration(seconds: 2));
    expect(run.random(), isNull);
    final reads = mentionReads(run.app.relay);
    await run.app.settle(const Duration(seconds: 15));
    expect(mentionReads(run.app.relay), greaterThan(reads));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  NostrEvent engPost(
    FakeRelay relay,
    nostr.Keys author,
    String channel,
    int at, {
    String content = '@eng standup moved',
  }) => relay.sign(
    kind: EventKind.streamMessage,
    content: content,
    createdAt: at,
    author: author,
    tags: [
      ['h', channel],
      ['g', _eng],
    ],
  );

  // The live post that is dropped as it arrives, before the group is known, is
  // the one the read of the group's mentions must find, and a replica may not
  // have heard of it: the read is from the writer.
  testWidgets('a live post a lagging replica has not heard of is found by the '
      'read of a gained group’s mentions', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => const [],
    );
    final avery = nostr.Keys.generate();
    run.app.relay.lagReplica();
    run.app.relay.deliver(
      engPost(
        run.app.relay,
        avery,
        _random,
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
      ),
    );
    await run.app.settle(const Duration(milliseconds: 500));
    expect(run.random(), isNull);
    run.release.complete();
    await run.app.settle(const Duration(seconds: 3));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  // A retry that comes due while the phone is offline, with the app in the
  // foreground throughout, runs when the connection is back.
  testWidgets('a retry of the mentions that comes due offline runs once the '
      'connection is back', (tester) async {
    // An old post: the catch-up that follows a reconnect reads only what is
    // new, so only the read of the group's mentions can find it.
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => [
        engPost(
          app.relay,
          avery,
          _random,
          DateTime.now().millisecondsSinceEpoch ~/ 1000 - 7200,
        ),
      ],
    );
    // The first read of the mentions fails, whatever the route.
    run.app.relay.failQuery((filter) => filter['#g'] != null);
    run.release.complete();
    await run.app.settle(const Duration(seconds: 2));
    expect(run.random(), isNull);
    // The connection is lost, and not back when the retry comes due.
    final auth = run.app.relay.holdAuth();
    run.app.relay.drop();
    await run.app.settle(const Duration(seconds: 20));
    expect(run.random(), isNull);
    auth.complete();
    await run.app.settle(const Duration(seconds: 15));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  // A gain of the same group again, while the read of the first is out, is
  // read after it, not taken for the first.
  testWidgets('a group gained again while its first read is out is read '
      'again', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => const [],
    );
    final app = run.app;
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final firstRead = app.relay.delayQuery((filter) => filter['#g'] != null);
    run.release.complete();
    await app.settle(const Duration(milliseconds: 500));
    // Out of eng, and a post that names it arrives (and is dropped: no group
    // is known), then back in eng, while the first read is still out.
    final relayKeys = nostr.Keys.generate();
    NostrEvent notice(int kind, int at) => app.relay.sign(
      kind: kind,
      createdAt: at,
      author: relayKeys,
      tags: [
        ['p', app.relay.pubkey],
        ['h', _eng],
        ['t', 'group'],
      ],
    );
    _setRoster(app.relay, relayKeys, _eng, [avery.public], at: clock + 10);
    app.relay.deliver(notice(EventKind.memberRemovedNotification, clock + 11));
    await app.settle(const Duration(seconds: 2));
    app.relay.deliver(engPost(app.relay, avery, _random, clock + 20));
    await app.settle(const Duration(seconds: 1));
    expect(run.random(), isNull);
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: clock + 30);
    app.relay.deliver(notice(EventKind.memberAddedNotification, clock + 31));
    await app.settle(const Duration(seconds: 3));
    // The first read answers (it saw none of this, and is held for less than
    // the eight seconds a request waits), and the second follows.
    firstRead.complete();
    await app.settle(const Duration(seconds: 5));
    expect(run.random(), 'Needs your attention');
    await app.quit();
  });

  // More channels than a request holds go in more than one request. What one
  // answers is applied though another failed, and only the channels of the
  // failed one are read again.
  testWidgets('a failed request of the mentions read does not discard the '
      'channels another answered, and only its channels are read again', (
    tester,
  ) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final first = channelId(1);
    final last = channelId(140);
    late final Completer<void> release;
    final app = await AppJourney.start(
      tester,
      channels: {
        for (var i = 1; i <= 140; i++)
          channelId(i): 'c${i.toString().padLeft(3, '0')}',
      },
      overrides: [
        // Every channel is muted, so every channel is read (only muted
        // ones are): 140 of them are two requests.
        channelMutesProvider.overrideWith(
          () => _Muted({for (var i = 1; i <= 140; i++) channelId(i)}),
        ),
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          engPost(app.relay, avery, first, at + 5),
          engPost(app.relay, avery, last, at + 6),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: at);
        release = app.relay.delayQuery(readsGroupRoster);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    Iterable<String> unreadChannels() => container
        .read(channelsProvider.notifier)
        .observedUnreadEventsByChannel
        .entries
        .where((entry) => entry.value.isNotEmpty)
        .map((entry) => entry.key);
    await app.settle(const Duration(seconds: 3));
    expect(unreadChannels(), isEmpty);
    // The request that asks about the last channel fails.
    app.relay.failQuery(
      (filter) =>
          filter['#g'] != null &&
          (filter['#h'] as List?)?.contains(last) == true,
    );
    release.complete();
    await app.settle(const Duration(seconds: 2));
    expect(unreadChannels(), [first]);
    // Read again before the retry: only the failed request's channels.
    final reads = app.relay.queries.where((q) => q.any((f) => f['#g'] != null));
    final before = reads.length;
    await app.settle(const Duration(seconds: 15));
    final retried = app.relay.queries
        .where((q) => q.any((f) => f['#g'] != null))
        .skip(before);
    expect(retried, hasLength(1));
    expect({
      for (final filter in retried.single)
        ...(filter['#h'] as List).cast<String>(),
    }, isNot(contains(first)));
    expect(unreadChannels(), containsAll([first, last]));
    await app.quit();
  });

  // The saved channel list says which groups the phone was in: a launch whose
  // groups read the same gains none, and reads no group's mentions. A list
  // saved with no word of them is read from scratch, as a first launch is.
  for (final saved in [true, false]) {
    testWidgets('a launch ${saved ? 'with' : 'without'} the groups saved '
        '${saved ? 'reads no group’s mentions' : 'reads the gained group’s '
                  'mentions'}', (tester) async {
      // Pumps until [condition] holds, up to [seconds], instead of for a time
      // that merely ought to be enough.
      Future<void> until(
        AppJourney app,
        bool Function() condition, {
        int seconds = 20,
      }) async {
        for (var i = 0; i < seconds * 10 && !condition(); i++) {
          await app.settle(const Duration(milliseconds: 100));
        }
      }

      final first = await startWithSlowGroups(
        tester,
        overrides: [
          channelMutesProvider.overrideWith(() => _Muted({_random})),
        ],
      );
      final app = first.app;
      first.slowRoster.complete();
      await until(app, () => mentionReads(app.relay) > 0);
      // Gained on the first launch, after the list: one read.
      expect(
        first.container.read(channelGroupsProvider),
        isNotEmpty,
        reason: 'the groups were installed',
      );
      await app.settle(const Duration(seconds: 2));
      expect(mentionReads(app.relay), 1);
      await app.quit();
      if (!saved) await forgetSavedGroups();
      // The read of the groups is held just long enough for the list to land
      // first (a request waits eight seconds for its answer).
      final slowRoster = app.relay.delayQuery(readsGroupRoster);
      await app.launch();
      await app.openTab('Messages');
      await until(
        app,
        () => [
          for (final query in app.relay.queries) ...query,
        ].any(readsGroupRoster),
      );
      slowRoster.complete();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      await until(app, () => container.read(channelGroupsProvider).isNotEmpty);
      // Installed. A gain reads at once; give a read that is not coming time
      // to show itself before counting none.
      await until(
        app,
        () => mentionReads(app.relay) > 0,
        seconds: saved ? 5 : 20,
      );
      // (The relay's record of requests starts again with each launch.)
      expect(mentionReads(app.relay), saved ? 0 : 1);
      await app.quit();
    });
  }

  // The saved groups judge a post until the groups are read. If that read finds
  // the phone in none, nothing in the installed groups changes (they were
  // none), yet what was judged by the saved ones is judged again.
  testWidgets('a mention judged by the saved groups loses its attention when '
      'the read finds the phone in none', (tester) async {
    final first = await startWithSlowGroups(tester);
    first.slowRoster.complete();
    await first.app.settle(const Duration(seconds: 3));
    final app = first.app;
    await app.quit();
    // Out of eng since, and a top-level post that names it.
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _setRoster(app.relay, first.relayKeys, _eng, [
      first.avery.public,
    ], at: at + 5);
    app.relay.seed([engPost(app.relay, first.avery, _random, at + 10)]);
    final slowRoster = app.relay.delayQuery(readsGroupRoster);
    await app.launch();
    await app.openTab('Messages');
    String? random() => app.badges.entries
        .where((entry) => entry.key.startsWith('random'))
        .map((entry) => entry.value)
        .firstOrNull;
    for (var i = 0; i < 100 && random() != 'Needs your attention'; i++) {
      await app.settle(const Duration(milliseconds: 100));
    }
    // Judged by the saved groups, while the read of them is held.
    expect(random(), 'Needs your attention');
    slowRoster.complete();
    for (var i = 0; i < 150 && random() != 'Unread'; i++) {
      await app.settle(const Duration(milliseconds: 100));
    }
    expect(random(), 'Unread');
    await app.quit();
  });

  // From not knowing the phone's groups to knowing it is in none is a change
  // worth saving: the next launch is then not blind to them.
  testWidgets('a first read that finds the phone in no group saves that with '
      'the channel list', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> roster;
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [avery.public], at: at);
        roster = app.relay.delayQuery(readsGroupRoster);
      },
    );
    // The list is saved, with no word of the groups, before they are read.
    // Pumps until [condition] holds, up to twenty seconds (a held request
    // waits eight for its answer, so the hold is let go as soon as it is out).
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 200 && !condition(); i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
    }

    final prefs = await SharedPreferences.getInstance();
    Object? savedGroups() {
      final key = prefs.getKeys().where(
        (key) => key.startsWith('buzz.channel-list.v1'),
      );
      if (key.isEmpty) return 'no list saved';
      return (jsonDecode(prefs.getString(key.single)!)
          as Map<String, dynamic>)['group_ids'];
    }

    await until(
      () => [
        for (final query in app.relay.queries) ...query,
      ].any(readsGroupRoster),
    );
    await until(() => savedGroups() != 'no list saved');
    expect(savedGroups(), isNull);
    roster.complete();
    await until(() => savedGroups() != null);
    expect(savedGroups(), isEmpty);
    await app.quit();
  });

  // The saved list says the phone was in no group; it joined one while offline,
  // and someone posted, an hour ago, in a thread it never followed, in a
  // channel it has not muted, naming the group. The catch-up wins the race
  // against the read of the groups, judges the reply with the saved list (none),
  // and drops it: the group that read gains over the saved list is gained
  // blind, so every channel is read.
  testWidgets('a group joined while offline is read for in every channel, '
      'unmuted ones too, when the saved list did not have it', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 10000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [avery.public], at: at - 9000);
      },
    );
    // Pumps until [condition] holds, up to twenty seconds.
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 200 && !condition(); i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
    }

    final prefs = await SharedPreferences.getInstance();
    Object? savedGroups() {
      final key = prefs.getKeys().where(
        (key) => key.startsWith('buzz.channel-list.v1'),
      );
      if (key.isEmpty) return 'no list saved';
      return (jsonDecode(prefs.getString(key.single)!)
          as Map<String, dynamic>)['group_ids'];
    }

    // The list is saved with the groups known to be none.
    await until(() => savedGroups() is List);
    expect(savedGroups(), isEmpty);
    await app.quit();
    // Joined while offline; a reply naming eng in a thread nobody followed.
    final root = app.relay.sign(
      kind: EventKind.streamMessage,
      content: 'release checklist',
      createdAt: at - 3700,
      author: avery,
      tags: [
        ['h', _random],
      ],
    );
    app.relay.seed([
      root,
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng can someone sign off?',
        createdAt: at - 3600,
        author: avery,
        tags: [
          ['h', _random],
          ['e', root.id, '', 'root'],
          ['e', root.id, '', 'reply'],
          ['g', _eng],
        ],
      ),
    ]);
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: at - 1800);
    final roster = app.relay.delayQuery(readsGroupRoster);
    await app.launch();
    await app.openTab('Messages');
    await until(
      () => [
        for (final query in app.relay.queries) ...query,
      ].any(readsGroupRoster),
    );
    String? random() => app.badges.entries
        .where((entry) => entry.key.startsWith('random'))
        .map((entry) => entry.value)
        .firstOrNull;
    // The catch-up has run, with the saved list's groups: the root is unread,
    // and the reply is not a mention.
    await until(() => random() == 'Unread');
    expect(random(), 'Unread');
    roster.complete();
    await until(() => random() == 'Needs your attention');
    expect(random(), 'Needs your attention');
    await app.quit();
  });

  // The app in the background, or offline, reads nothing: the read of a gained
  // group's mentions waits for the foreground.
  testWidgets('a group gained while the app is in the background is read for '
      'once it is back', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => [
        engPost(
          app.relay,
          avery,
          _random,
          DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
        ),
      ],
    );
    final reads = mentionReads(run.app.relay);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    run.release.complete();
    await run.app.settle(const Duration(seconds: 20));
    expect(mentionReads(run.app.relay), reads);
    expect(run.random(), isNull);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await run.app.settle(const Duration(seconds: 10));
    expect(run.random(), 'Needs your attention');
    await run.app.quit();
  });

  // A read that failed is retried for the groups the phone is still in: one it
  // has left since is dropped, not read for.
  testWidgets('a failed read of a group’s mentions is not retried after the '
      'phone leaves the group', (tester) async {
    final run = await coldStartHeld(
      tester,
      muted: true,
      seed: (app, avery) => [
        engPost(
          app.relay,
          avery,
          _random,
          DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
        ),
      ],
    );
    final app = run.app;
    app.relay.failQuery((filter) => filter['#g'] != null);
    run.release.complete();
    await app.settle(const Duration(seconds: 2));
    final reads = mentionReads(app.relay);
    expect(reads, 1);
    // Out of eng before the retry comes due.
    final relayKeys = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _setRoster(app.relay, relayKeys, _eng, [], at: clock + 10);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: clock + 11,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 25));
    expect(mentionReads(app.relay), reads);
    await app.quit();
  });

  // The read goes four batches at a time: between those waves it looks again
  // at whether the app is still in front, and what is left waits if not.
  testWidgets('the batches of a read left for the foreground are sent once '
      'the app is back', (tester) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    final relayKeys = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> roster;
    final app = await AppJourney.start(
      tester,
      channels: {
        for (var i = 1; i <= 513; i++)
          channelId(i): 'c${i.toString().padLeft(3, '0')}',
      },
      overrides: [
        channelMutesProvider.overrideWith(
          () => _Muted({for (var i = 1; i <= 513; i++) channelId(i)}),
        ),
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
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: at - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [app.relay.pubkey], at: at);
        roster = app.relay.delayQuery(readsGroupRoster);
      },
    );
    await app.settle(const Duration(seconds: 2));
    final held = [
      for (var i = 0; i < 4; i++)
        app.relay.delayQuery((filter) => filter['#g'] != null),
    ];
    roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(mentionReads(app.relay), 4);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 6));
    // The fifth batch waits.
    expect(mentionReads(app.relay), 4);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 15));
    expect(mentionReads(app.relay), greaterThan(4));
    await app.quit();
  });

  // While the relay's document is unread, whether it routes groups is not
  // known: the groups saved with the list stand (the catch-up judges with them,
  // and the saved list is not rewritten without them), and the document, read
  // at last, finds nothing gained.
  // Only a document read that says the relay routes no groups clears them.
  for (final supported in [true, false]) {
    testWidgets(
      'a launch with the groups saved and the relay’s document unread '
      'keeps them until it says ${supported ? 'they are on' : 'they are off'}',
      (tester) async {
        final relayKeys = nostr.Keys.generate();
        final avery = nostr.Keys.generate();
        final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        var document = Completer<void>()..complete();
        var routesGroups = true;
        final app = await AppJourney.start(
          tester,
          channels: {_general: 'general', _random: 'random'},
          overrides: [
            channelMutesProvider.overrideWith(() => _Muted({_random})),
            relayDocumentOverride(
              () => document.future.then(
                (_) => RelayInformation(
                  self: relayKeys.public,
                  extensions: routesGroups
                      ? const {'buzz-mentionable-groups'}
                      : const {},
                ),
              ),
            ),
          ],
          beforeLaunch: (app) {
            app.relay.seed([
              app.relay.sign(
                kind: 39000,
                author: relayKeys,
                createdAt: at - 1000,
                tags: [
                  ['d', _eng],
                  ['name', 'eng'],
                  ['t', 'group'],
                  ['t', 'mentionable'],
                  ['handle', 'eng'],
                  ['mentionable'],
                ],
              ),
            ]);
            _setRoster(app.relay, relayKeys, _eng, [
              app.relay.pubkey,
              avery.public,
            ], at: at);
          },
        );
        await app.openTab('Messages');
        await app.settle(const Duration(seconds: 5));
        await app.quit();
        Future<List<dynamic>?> saved() async {
          final prefs = await SharedPreferences.getInstance();
          final key = prefs.getKeys().firstWhere(
            (key) => key.startsWith('buzz.channel-list.v1'),
          );
          return (jsonDecode(prefs.getString(key)!)
                  as Map<String, dynamic>)['group_ids']
              as List<dynamic>?;
        }

        expect(await saved(), [_eng]);
        // A group-only post in the muted channel, and a start with no document.
        app.relay.seed([
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng standup moved',
            createdAt: at + 5,
            author: avery,
            tags: [
              ['h', _random],
              ['g', _eng],
            ],
          ),
        ]);
        document = Completer<void>();
        routesGroups = supported;
        await app.launch();
        await app.openTab('Messages');
        await app.settle(const Duration(seconds: 6));
        expect(app.badges['random'], 'Needs your attention');
        expect(await saved(), [_eng]);
        document.complete();
        await app.settle(const Duration(seconds: 8));
        expect(mentionReads(app.relay), 0);
        // On: nothing gained, and kept. Off: confirmed, and the saved list goes.
        expect(await saved(), supported ? [_eng] : isEmpty);
        await app.quit();
      },
    );
  }

  // A phone with [count] muted channels, in no group, whose first read of the
  // groups is held (until [roster] completes), and ops and eng both there to
  // be joined later.
  Future<
    ({
      AppJourney app,
      ProviderContainer container,
      Completer<void> roster,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int at,
    })
  >
  startManyMuted(WidgetTester tester, int count, {bool inEng = true}) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> roster;
    final app = await AppJourney.start(
      tester,
      channels: {
        for (var i = 1; i <= count; i++)
          channelId(i): 'c${i.toString().padLeft(3, '0')}',
      },
      overrides: [
        channelMutesProvider.overrideWith(
          () => _Muted({for (var i = 1; i <= count; i++) channelId(i)}),
        ),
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
          for (final (id, handle) in [(_eng, 'eng'), (_ops, 'ops')])
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: at - 1000,
              tags: [
                ['d', id],
                ['name', handle],
                ['t', 'group'],
                ['t', 'mentionable'],
                ['handle', handle],
                ['mentionable'],
              ],
            ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          if (inEng) app.relay.pubkey,
          avery.public,
        ], at: at);
        _setRoster(app.relay, relayKeys, _ops, [avery.public], at: at);
        roster = app.relay.delayQuery(readsGroupRoster);
      },
    );
    await app.settle(const Duration(seconds: 2));
    return (
      app: app,
      container: ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ),
      roster: roster,
      relayKeys: relayKeys,
      avery: avery,
      at: at,
    );
  }

  // A notice made now, as the relay makes one: the notices are asked for from
  // when their subscription opened, and a test that took long to set up (513
  // channels) would otherwise stamp it before that, and never hear it.
  NostrEvent groupNotice(
    FakeRelay relay,
    nostr.Keys relayKeys,
    String group,
    int kind,
    int at,
  ) => relay.sign(
    kind: kind,
    createdAt: max(at, DateTime.now().millisecondsSinceEpoch ~/ 1000),
    author: relayKeys,
    tags: [
      ['p', relay.pubkey],
      ['h', group],
      ['t', 'group'],
    ],
  );

  // A refresh of the same community in the middle of the read is not the end of
  // it: the waves answered stand, and only the rest is read, once.
  testWidgets('a refresh in the middle of a read of 513 channels’ mentions '
      'does not make it start over', (tester) async {
    final run = await startManyMuted(tester, 513);
    final app = run.app;
    final held = [
      for (var i = 0; i < 4; i++)
        app.relay.delayQuery((filter) => filter['#g'] != null),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(mentionReads(app.relay), 4);
    await resume(tester);
    await app.settle(const Duration(seconds: 1));
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 30));
    // The four answered, the fifth sent: five, not another round of them.
    expect(mentionReads(app.relay), 5);
    await app.quit();
  });

  // A channel left in the middle of a read is not asked about in the waves
  // still to go.
  testWidgets('a channel left while the mentions of a group are read in 513 '
      'channels is dropped from the waves to come', (tester) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    final run = await startManyMuted(tester, 513);
    final app = run.app;
    final left = channelId(513);
    final held = [
      for (var i = 0; i < 4; i++)
        app.relay.delayQuery((filter) => filter['#g'] != null),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(mentionReads(app.relay), 4);
    // Removed from the last channel, whose request would be the fifth.
    app.relay.stored.removeWhere(
      (event) => event.kind == 39002 && event.getTagValue('d') == left,
    );
    app.relay.seed([
      app.relay.sign(
        kind: 39002,
        author: run.relayKeys,
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
        tags: [
          ['d', left],
          ['p', run.avery.public],
        ],
      ),
    ]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 6,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', left],
        ],
      ),
    );
    // The list is read again, and no longer holds the channel; the first wave
    // is let go only then (its requests wait eight seconds).
    for (var n = 0; n < 70; n++) {
      final listed = run.container
          .read(channelsProvider)
          .value
          ?.any((channel) => channel.id == left && channel.isMember);
      if (listed == false) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 10));
    expect(
      app.relay.queries.where(
        (q) =>
            q.any((f) => f['#g'] != null && (f['#h'] as List).contains(left)),
      ),
      isEmpty,
    );
    expect(mentionReads(app.relay), 4);
    await app.quit();
  });

  // A group left in the middle of a read is not read for in the waves still to
  // go.
  testWidgets('a group left while its mentions are read in 513 channels is '
      'dropped from the waves to come', (tester) async {
    final run = await startManyMuted(tester, 513);
    final app = run.app;
    final held = [
      for (var i = 0; i < 4; i++)
        app.relay.delayQuery((filter) => filter['#g'] != null),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(mentionReads(app.relay), 4);
    // Out of eng, with the first wave still out (it answers within eight
    // seconds).
    _setRoster(app.relay, run.relayKeys, _eng, [
      run.avery.public,
    ], at: run.at + 10);
    app.relay.deliver(
      groupNotice(
        app.relay,
        run.relayKeys,
        _eng,
        EventKind.memberRemovedNotification,
        run.at + 11,
      ),
    );
    // The leave is installed before the first wave is let go (the held
    // requests wait eight seconds for their answer).
    for (var n = 0; n < 60; n++) {
      if (!run.container.read(channelGroupsProvider).containsKey(_eng)) break;
      await app.settle(const Duration(milliseconds: 100));
    }
    expect(run.container.read(channelGroupsProvider), isNot(contains(_eng)));
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 10));
    expect(mentionReads(app.relay), 4);
    await app.quit();
  });

  // Channels pending different groups are read one set after the other; the
  // app looks at whether it is in front before each set's first wave too.
  testWidgets('a set of channels read after another waits for the foreground '
      'if the app left it meanwhile', (tester) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    final run = await startManyMuted(tester, 140);
    final app = run.app;
    // Eng is read, and the request for the last channels fails: twelve
    // channels are left pending eng.
    app.relay.failQuery(
      (filter) =>
          filter['#g'] != null &&
          (filter['#h'] as List?)?.contains(channelId(140)) == true,
    );
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    final reads = mentionReads(app.relay);
    expect(reads, 2);
    // Ops is joined: twelve channels pending both (read first, as they were
    // pending first), 128 pending ops alone. The first set's request is held,
    // and the app goes to the background.
    final held = app.relay.delayQuery(
      (filter) =>
          filter['#g'] != null &&
          (filter['#g'] as List).contains(_ops) &&
          (filter['#g'] as List).contains(_eng),
    );
    _setRoster(app.relay, run.relayKeys, _ops, [
      app.relay.pubkey,
      run.avery.public,
    ], at: run.at + 10);
    app.relay.deliver(
      groupNotice(
        app.relay,
        run.relayKeys,
        _ops,
        EventKind.memberAddedNotification,
        run.at + 11,
      ),
    );
    await app.settle(const Duration(seconds: 2));
    expect(mentionReads(app.relay), reads + 1);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    held.complete();
    await app.settle(const Duration(seconds: 6));
    // The second set waits.
    expect(mentionReads(app.relay), reads + 1);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 15));
    expect(mentionReads(app.relay), greaterThan(reads + 1));
    await app.quit();
  });

  for (final (muted, live) in [(false, false), (true, false), (true, true)]) {
    testWidgets('a ${muted ? 'muted ' : ''}channel whose '
        '${live ? 'live' : 'latest'} message '
        'mentions the phone’s group shows it once a slow read of the groups '
        'answers, with no new list read', (tester) async {
      // A first launch reads the channels; while the app is closed a message
      // mentions eng.
      final first = await startWithSlowGroups(
        tester,
        overrides: [
          if (muted) channelMutesProvider.overrideWith(() => _Muted({_random})),
        ],
      );
      first.slowRoster.complete();
      await first.app.settle(const Duration(seconds: 3));
      final app = first.app;
      await app.quit();
      await forgetSavedGroups();
      NostrEvent standup() => app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: first.clock + 20,
        author: first.avery,
        tags: [
          ['h', _random],
          ['g', _eng],
        ],
      );
      // Posted while the app is closed, or live while the groups are read.
      if (!live) app.relay.seed([standup()]);
      // On this launch the first read of the phone's groups is the slow one.
      bool readsRosters(Map<String, dynamic> filter) =>
          (filter['kinds'] as List?)?.contains(39002) == true &&
          (filter['#t'] as List?)?.contains('group') == true;
      final slowRoster = app.relay.delayQuery(readsRosters);
      final before = app.relay.queries.length;
      await app.launch();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      await app.openTab('Messages');
      for (var i = 0; i < 150; i++) {
        final held = [
          for (final query in app.relay.queries.skip(before)) ...query,
        ].any(readsRosters);
        if (held) break;
        await app.settle(const Duration(milliseconds: 100));
      }
      await app.settle(const Duration(milliseconds: 500));
      String? random() => app.badges.entries
          .where((entry) => entry.key.startsWith('random'))
          .map((entry) => entry.value)
          .firstOrNull;
      // The channel list's own roster reads: those without the group opt-in.
      int listReads() =>
          [for (final query in app.relay.queries.skip(before)) ...query]
              .where(
                (f) =>
                    (f['kinds'] as List?)?.contains(39002) == true &&
                    f['#p'] != null &&
                    f['#t'] == null,
              )
              .length;
      // Live, before the groups are known: the post is not judged yet.
      if (live) {
        app.relay.deliver(standup());
        await app.settle(const Duration(milliseconds: 500));
      }
      expect(container.read(channelGroupsProvider), isEmpty);
      // The unread catch-up does not wait for the groups: judged without
      // them, the post is ordinary unread, and a muted channel counts none.
      expect(random(), muted ? isNull : 'Unread');
      final reads = listReads();
      slowRoster.complete();
      await app.settle(const Duration(seconds: 1));
      expect(container.read(channelGroupsProvider), isNotEmpty);
      expect(random(), 'Needs your attention');
      expect(listReads(), reads);
      await app.quit();
    });
  }
}

/// A reader who has muted [muted] channels.
class _Muted extends ChannelMutesNotifier {
  _Muted(this.muted);
  final Set<String> muted;

  @override
  ChannelMutesState build() => ChannelMutesState(
    isReady: true,
    store: ChannelMuteStore(
      channels: {
        for (final id in muted)
          id: const ChannelMuteEntry(muted: true, updatedAt: 1),
      },
    ),
  );
}
