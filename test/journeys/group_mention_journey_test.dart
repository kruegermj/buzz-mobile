import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;

import 'package:buzz/app.dart';
import 'package:clock/clock.dart' as fake_time;
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/features/home/catch_up_feed.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/thread_follows/thread_follows_provider.dart';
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
// A direct message the phone mutes.
const _dmChat = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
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

// The root of a thread the phone has unfollowed (an event id, as a reply's tag
// names one).
const _unfollowedRoot =
    'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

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

/// What the unread state holds of [channel]: attention, ordinary unread or
/// nothing. A row shows more (Activity's own read of a group's mentions gives
/// it a target of its own).
String? _unreadOf(WidgetTester tester, String channel) {
  final events =
      ProviderScope.containerOf(tester.element(find.byType(App)), listen: false)
          .read(channelsProvider.notifier)
          .observedUnreadEventsByChannel[channel]
          ?.values;
  if (events == null || events.isEmpty) return null;
  return events.any((event) => event.attention)
      ? 'Needs your attention'
      : 'Unread';
}

/// The writer's reads of the posts that name a gained group, one filter per
/// channel (the unread catch-up's reads and Activity's name no group and no
/// channel together).
Iterable<Map<dynamic, dynamic>> _gainReads(FakeRelay relay) => [
  for (final query in relay.queries)
    for (final f in query)
      if (f['#g'] != null && f['#h'] != null && f['consistency'] == 'strong') f,
];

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
          // An open channel the phone is not in, whose group mention reaches
          // Activity before the directory is loaded.
          app.relay.sign(
            kind: 39000,
            createdAt: launchedAt - 1000,
            tags: [
              ['d', _launch],
              ['name', 'launch'],
            ],
          ),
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

    // A group mention in a channel the phone isn't in reaches Activity. The
    // journey's own clock is behind the time its pumps have passed: a message
    // is as new as the live subscriptions' replay, which starts from that.
    clock = max(clock, fake_time.clock.now().millisecondsSinceEpoch ~/ 1000);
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
    await app.tapText('All Activity');
    app.expectSees(['the beta ships friday']);
    // Tapping it, before Browse has loaded the directory, opens the channel
    // from its own metadata, not "Conversation not found here".
    await tester.tap(
      find.textContaining('the beta ships friday', findRichText: true).first,
    );
    await app.settle(const Duration(seconds: 1));
    expect(
      app.sees('Conversation not found here'),
      isFalse,
      reason: app.screen.join(' | '),
    );
    expect(app.sees('All Activity'), isFalse, reason: app.screen.join(' | '));
    expect(app.sees('the beta ships friday'), isTrue);
    await app.back();
    await app.settle();
    app.expectSees(['All Activity']);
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
    // The relay takes a marked filter only alone in its REQ: the groups' are
    // REQs of their own, and the phone's own mentions are the unmarked `#p`
    // REQ, as without groups.
    bool marked(Map<dynamic, dynamic> f) =>
        (f['#t'] as List?)?.contains('buzz:mentions') ?? false;
    final liveReqs = [
      for (final req in app.relay.reqs) req.skip(2).whereType<Map>().toList(),
    ];
    expect(
      liveReqs.where((filters) => filters.any(marked)),
      everyElement(hasLength(1)),
    );
    expect(
      liveReqs.any(
        (filters) =>
            filters.length == 1 &&
            filters.single['#p'] != null &&
            !marked(filters.single) &&
            filters.single['#g'] == null,
      ),
      isTrue,
    );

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

    // The Inbox's Summary and its All Activity list say a group the phone is
    // in was mentioned, not the phone itself.
    await app.openTab('Activity');
    app.expectSees(["mentioned a group you're in"]);
    expect(app.sees('mentioned you'), isFalse);
    await app.tapText('All Activity');
    app.expectSees(["Mentioned a group you're in"]);

    // Activity's groups' REQs are opened anew when its groups change, and only
    // they: the subscription for the phone's own mentions and its
    // direct-message channels' stay up.
    bool addressed(Map<dynamic, dynamic> f) =>
        f['#p'] != null && (f['kinds'] as List).contains(46010);
    bool markedGroups(Map<dynamic, dynamic> f) =>
        f['#g'] != null &&
        ((f['#t'] as List?)?.contains('buzz:mentions') ?? false);
    int groupReqs() => app.relay.reqs
        .where((req) => req.skip(2).whereType<Map>().any(markedGroups))
        .length;
    // Activity's groups changing reads its feed again, the group mentions
    // with it in the same batch, and the phone's groups never read as empty
    // while the connection drops and returns: one more read, with the group
    // mentions in it, for a set that did not change.
    int fullReads() => app.relay.queries
        .where(
          (query) => query.any(
            (f) =>
                (f['#p'] as List?)?.contains(app.relay.pubkey) == true &&
                (f['kinds'] as List).contains(45003),
          ),
        )
        .length;
    int groupReads() => app.relay.queries
        .where((query) => query.any((f) => f['#g'] != null))
        .length;
    int openAddressed() =>
        app.relay.liveFilters.where((filters) => filters.any(addressed)).length;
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
    final groupReqsBefore = groupReqs();
    final closesBefore = app.relay.closes.length;
    _setRoster(app.relay, relayKeys, _design, [avery.public], at: ++clock);
    app.relay.deliver(
      notice(app.relay, _design, EventKind.memberRemovedNotification),
    );
    await app.settle(_listReads);
    // The groups' REQ was opened anew, with the groups that are left, and the
    // old one closed; the addressed one was left alone.
    expect(
      app.relay.reqs
          .where((req) => req.skip(2).whereType<Map>().any(addressed))
          .length,
      addressedReqs,
    );
    expect(groupReqs(), groupReqsBefore + 1);
    expect(openAddressed(), 1);
    expect(fullReads(), fullBefore + 1);
    expect(groupReads(), groupsBefore + 1);
    expect(app.relay.closes.length, greaterThan(closesBefore));
    final liveGroupIds = [
      for (final filters in app.relay.liveFilters)
        for (final filter in filters)
          if (filter['#g'] != null) ...filter['#g'] as List,
    ];
    expect(liveGroupIds, [_eng]);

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

    // A group REQ is open, so NIP-LM's periodic read runs: a quiet stretch in
    // the foreground costs one feed read per interval, and none in the
    // background.
    final fullQuiet = fullReads();
    for (var i = 0; i < 3; i++) {
      await app.settle(
        groupMentionsRecoveryInterval + const Duration(seconds: 10),
      );
    }
    expect(fullReads(), fullQuiet + 3);
    await background();
    await app.settle(const Duration(minutes: 11));
    expect(fullReads(), fullQuiet + 3);
    resume();
    await app.settle(_listReads);

    final fullConnected = fullReads();
    final groupsConnected = groupReads();
    app.relay.drop();
    await app.settle(_listReads);
    // One read for the connection, and one more if the replay of a mention
    // already read asks for it, as it does for the phone's own.
    expect(fullReads() - fullConnected, inInclusiveRange(1, 2));
    expect(groupReads() - groupsConnected, fullReads() - fullConnected);
    expect(openAddressed(), 1);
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
    // that counted while it was in the group no longer does. Eng's mentions
    // before the phone's latest join count no more either.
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
    // The Inbox's Summary says the phone itself was mentioned.
    await app.openTab('Activity');
    await app.settle(_listReads);
    await app.tapText('Updates');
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
    bool metadataOfGroups(Map<dynamic, dynamic> f) =>
        (f['kinds'] as List?)?.contains(39000) == true &&
        ((f['#d'] as List?) ?? const []).any(ids.contains);
    // The first read of the groups' metadata (from the writer, which an
    // edit follow's registration asks for) is held, to see what is open then.
    late final Completer<void> metadataHeld;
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
        metadataHeld = app.relay.delayQuery(metadataOfGroups);
      },
    );
    await app.openTab('Messages');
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
    for (var i = 0; i < 50; i++) {
      if ([
        for (final query in app.relay.queries) ...query,
      ].any(metadataOfGroups)) {
        break;
      }
      await app.settle(const Duration(milliseconds: 100));
    }
    // Every batch of edit subscriptions is open before the metadata is read,
    // so an edit made after that read is not missed.
    expect(editReqs(0).map((chunk) => chunk.length).toList()..sort(), [
      60,
      128,
      128,
      128,
      128,
      128,
    ]);
    metadataHeld.complete();
    await app.settle(_listReads);

    // Ten groups drop the phone, which re-chunks the rest; the new chunks'
    // REQs are slow to be admitted. Before the first is, 135 more drop it:
    // the phone is left in five. The older read has nothing more to open.
    final from = app.relay.reqs.length;
    final held = app.relay.holdReq(
      (filter) =>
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
    final metadataHold = app.relay.holdReq(readsAddedBack);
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
    final slowFollow = app.relay.holdReq(editsOfLate);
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
        await app.tapText('All Activity');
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
    void Function(AppJourney app, nostr.Keys avery)? alsoBeforeLaunch,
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
        alsoBeforeLaunch?.call(app, avery);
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

  // The Inbox's first read starts while the phone's groups are unknown, and
  // answers after a newer read, begun once the groups install, has found a
  // post that mentions eng alone in a channel the phone is not in. The older
  // answer is the older read: it must not replace what the newer one found.
  for (final reconnect in [false, true]) {
    testWidgets('a slow first read of Activity does not erase a group mention '
        'that a read begun after the groups installed has found'
        '${reconnect ? ', across a reconnect' : ''}', (tester) async {
      late final Completer<void> firstRead;
      final run = await startWithSlowGroups(
        tester,
        alsoBeforeLaunch: (app, avery) {
          app.relay.seed([
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: '@eng demo is at four',
              createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 100,
              author: avery,
              tags: [
                ['h', _launch],
                ['g', _eng],
              ],
            ),
          ]);
          firstRead = app.relay.delayQuery(
            (filter) =>
                (filter['kinds'] as List?)?.contains(40002) == true &&
                filter['#p'] != null,
          );
        },
      );
      final app = run.app;
      bool shows() =>
          run.container
              .read(activityProvider)
              .value
              ?.mentions
              .any((item) => item.content.contains('demo is at four')) ??
          false;
      expect(run.container.read(channelGroupsProvider), isEmpty);
      // The groups install; the read that follows finds the post.
      run.slowRoster.complete();
      await app.settle(const Duration(seconds: 3));
      expect(
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
        'eng',
      );
      expect(shows(), isTrue);
      if (reconnect) {
        app.relay.drop();
        await app.settle(const Duration(seconds: 10));
        expect(app.relay.sockets.length, greaterThan(1), reason: 'reconnected');
        expect(shows(), isTrue);
      }
      // The first read answers, from before the groups: it has no such post.
      firstRead.complete();
      await app.settle(const Duration(seconds: 2));
      expect(shows(), isTrue);
      await app.quit();
    });
  }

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
          app.relay.failQuery(readsOwnGroups);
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

  // The channels a catch-up reads, by the history reads asking for them.
  int channelHistoryReads(FakeRelay relay) => [
    for (final query in relay.queries)
      for (final filter in query)
        if (filter['#h'] != null &&
            (filter['kinds'] as List?)?.contains(EventKind.streamMessage) ==
                true)
          filter,
  ].length;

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

  // A relay document that lands after the channel list reads the groups alone:
  // the channel list is not read again.
  testWidgets('a relay document that lands after the channel list reads the '
      'groups only, and recovers what was skipped', (tester) async {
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
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 4));
    expect(_unreadOf(tester, _random), isNull);
    final lists = _listRosterQueries(app.relay);
    document.complete();
    await app.settle(const Duration(seconds: 12));
    // The muted channel's post was skipped without the group: the gain is read
    // from the writer, for that channel alone.
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_random},
    );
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
        // The community's list of mentionable groups (no `#d`) never answers:
        // the read times out, and nothing reads it again to overwrite what a
        // lookup puts in the cache.
        app.relay.holdReq(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39000) == true &&
              (filter['#t'] as List?)?.contains('mentionable') == true &&
              filter['#d'] == null,
        );
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    // The held read has timed out (a request waits eight seconds).
    await app.settle(const Duration(seconds: 10));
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

  // A lookup of one group installs while the full read of the community's
  // groups is out, and the full read then answers with the very same groups:
  // that answer is still the list becoming known, so a restored pick of a group
  // turned off, whose own lookup fails, goes out as text, with no Invite.
  testWidgets('a full community read that answers the groups a lookup already '
      'installed settles the list: a turned-off group is sent as text', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    late final Completer<void> fullRead;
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
          // Eng is on; ops is off (not mentionable).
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
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
            tags: [
              ['d', _ops],
              ['name', 'ops'],
              ['t', 'group'],
              ['handle', 'ops'],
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
        // The community's list of mentionable groups (no `#d`) is held.
        fullRead = app.relay.holdReq(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39000) == true &&
              (filter['#t'] as List?)?.contains('mentionable') == true &&
              filter['#d'] == null,
        );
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
    await app.settle(const Duration(milliseconds: 500));
    // Sent while the full read is out: the lookup of eng installs it.
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 500));
    expect(container.read(communityGroupsSettledProvider), isFalse);
    // The full read answers with the groups already held.
    fullRead.complete();
    await app.settle(const Duration(seconds: 1));
    expect(container.read(communityGroupsSettledProvider), isTrue);
    await app.tapText('Do nothing');
    await app.settle(const Duration(seconds: 2));
    expect(app.sent(EventKind.streamMessage), hasLength(1));
    // A restored draft naming ops, off, whose lookup fails.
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
    // No Invite: the group is known to be off, so the text goes as text.
    expect(app.sees('is not in this conversation'), isFalse);
    final last = app.sent(EventKind.streamMessage).last;
    expect(last.content, '@ops hello');
    expect(last.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(app.relay.published.where((e) => e.kind == 9000), isEmpty);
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
  // away the attention it earned (and in a muted channel, the unread). A
  // mention counts only from when the phone joined, so joining again does not
  // bring back one made before: only the ones made since count.
  for (final muted in [false, true]) {
    testWidgets('a ${muted ? 'muted ' : ''}channel’s mention of a group '
        'loses its attention when the phone leaves the group, and a mention '
        'from before it rejoined does not get it back', (tester) async {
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
      expect(app.badges['random'], muted ? isNull : 'Unread');
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng standup moved again',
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
  }

  // The Inbox's Summary keeps what it showed of a channel until that
  // channel's unread state changes. A muted DM is always high priority, so
  // leaving the group changes what counts of its message without changing the
  // kept entry: the card must still go, and a message after the rejoin brings
  // it back.
  testWidgets(
    'a muted DM’s group-mention card leaves the Inbox’s Summary when '
    'the phone leaves the group, and returns with a message after it rejoins',
    (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general'},
        overrides: [
          channelMutesProvider.overrideWith(() => _Muted({_dmChat})),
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
          final members = [
            ['p', app.relay.pubkey],
            ['p', avery.public],
          ];
          app.relay.seed([
            app.relay.sign(
              kind: 39000,
              tags: [
                ['d', _dmChat],
                ['t', 'dm'],
                ['name', 'Private chat'],
                ['private'],
                ...members,
              ],
            ),
            app.relay.sign(
              kind: 39002,
              tags: [
                ['d', _dmChat],
                ...members,
              ],
            ),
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
            ['h', _dmChat],
            ['g', _eng],
          ],
        ),
      );
      await app.settle();
      // The Summary is open and showing the card before anything changes.
      await app.openTab('Activity');
      await app.tapText('Updates');
      Future<void> until(bool Function() condition) async {
        for (var i = 0; i < 40 && !condition(); i++) {
          await app.settle(const Duration(milliseconds: 250));
        }
      }

      bool card() => app.sees('standup moved');
      await until(card);
      expect(card(), isTrue, reason: app.screen.join(' | '));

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
      expect(card(), isFalse, reason: app.screen.join(' | '));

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
      // The join time moved past the message, so it no longer addresses the
      // phone; a message after the rejoin does.
      expect(card(), isFalse, reason: app.screen.join(' | '));
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng standup moved again',
          createdAt: ++clock,
          author: avery,
          tags: [
            ['h', _dmChat],
            ['g', _eng],
          ],
        ),
      );
      await app.settle();
      await until(card);
      expect(card(), isTrue, reason: app.screen.join(' | '));
      await app.quit();
    },
  );

  // The join time is part of what a group mention addresses, so a join time
  // that moves with the group set unchanged judges the kept mentions again:
  // the phone leaves and rejoins while offline.
  for (final muted in [false, true]) {
    testWidgets('a ${muted ? 'muted ' : ''}channel’s mention of a group is '
        'judged again when the phone’s join time moves', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final joined = clock - 500;
      late final FakeRelay relay;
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
          relay = app.relay;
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
              kind: EventKind.memberAddedNotification,
              createdAt: joined,
              author: relayKeys,
              tags: [
                ['p', app.relay.pubkey],
                ['h', _eng],
                ['t', 'group'],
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
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      expect(container.read(myMentionableGroupsProvider)[_eng], joined);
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

      // Out and back in while the connection is down: no notice comes live,
      // and the group is the same. Its mention is from before the new join.
      final left = ++clock;
      final rejoined = ++clock;
      for (final (kind, at) in [
        (EventKind.memberRemovedNotification, left),
        (EventKind.memberAddedNotification, rejoined),
      ]) {
        relay.seed([
          relay.sign(
            kind: kind,
            createdAt: at,
            author: relayKeys,
            tags: [
              ['p', relay.pubkey],
              ['h', _eng],
              ['t', 'group'],
            ],
          ),
        ]);
      }
      app.relay.drop();
      await app.settle(_listReads);
      expect(container.read(myMentionableGroupsProvider)[_eng], rejoined);
      expect(app.badges['random'], muted ? isNull : 'Unread');
      await app.quit();
    });
  }

  // The groups install on the retry of a failed read; the muted post skipped
  // before them is then read from the writer.
  testWidgets('a failed read of the phone’s groups succeeds on retry, and the '
      'muted post skipped meanwhile is recovered', (tester) async {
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
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: launchedAt);
        // The roster read fails beside the list, and again on its retry.
        for (var i = 0; i < 2; i++) {
          app.relay.failQuery(readsGroupRoster);
        }
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    // The retry reads the groups.
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 20));
    expect(container.read(channelGroupsProvider)[_eng]?.group?.handle, 'eng');
    expect(_unreadOf(tester, _random), 'Needs your attention');
    await app.quit();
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

  // A restart judges with the groups saved: so do the Inbox's Summary card and
  // its All Activity list (and Mentions filter), not only Messages, whether the
  // roster is read yet or not.
  testWidgets('a restart shows a top-level group-only post as a mention in the '
      'Inbox while the roster is held, and after', (tester) async {
    final first = await startWithSlowGroups(tester);
    first.slowRoster.complete();
    await first.app.settle(const Duration(seconds: 3));
    final app = first.app;
    await app.quit();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: at + 10,
        author: first.avery,
        tags: [
          ['h', _random],
          ['g', _eng],
        ],
      ),
    ]);
    final slowRoster = app.relay.delayQuery(readsGroupRoster);
    await app.launch();
    // Pumps until [condition] holds, up to twenty seconds.
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 200 && !condition(); i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
    }

    int rosterQueries() => [
      for (final query in app.relay.queries) ...query,
    ].where(readsGroupRoster).length;
    await until(() => rosterQueries() > 0);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    final asked = rosterQueries();
    // A held request waits eight seconds for its answer, so each step below
    // pumps in short steps, only until what it waits for is there.
    Future<void> tapTab(String name) async {
      await tester.tap(find.bySemanticsLabel(RegExp('^$name(,|\$)')).last);
      await app.settle(const Duration(milliseconds: 300));
    }

    Future<void> pumpUntilSeen([String text = 'standup moved']) async {
      for (var i = 0; i < 20 && !app.sees(text); i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapSegment(String label) async {
      // Its page may be coming in under the header still.
      await app.settle(const Duration(milliseconds: 300));
      await tester.tap(find.text(label).first);
      await app.settle(const Duration(milliseconds: 300));
    }

    Future<void> expectShown(String where) async {
      await tapTab('Activity');
      // The Inbox's Summary: a card that says a group was mentioned.
      await tapSegment('Updates');
      await pumpUntilSeen();
      expect(
        app.sees('standup moved') &&
            app.sees("mentioned a group you're in, in"),
        isTrue,
        reason: 'Summary, $where: ${app.screen.join(' | ')}',
      );
      // All Activity, and its Mentions filter.
      await tapSegment('All Activity');
      await pumpUntilSeen("Mentioned a group you're in");
      expect(
        app.sees('standup moved') && app.sees("Mentioned a group you're in"),
        isTrue,
        reason: 'All Activity, $where: ${app.screen.join(' | ')}',
      );
      // Tapping the segment again opens the filters, once its page has come in.
      await app.settle(const Duration(seconds: 1));
      await tapSegment('All Activity');
      for (var i = 0; i < 20 && find.text('Threads').evaluate().isEmpty; i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byKey(const ValueKey('activity-choice-Mentions')));
      await app.settle(const Duration(milliseconds: 300));
      // The sheet stays up while a choice is made: dismissed by its scrim.
      await tester.tapAt(const Offset(20, 60));
      await app.settle(const Duration(milliseconds: 500));
      await pumpUntilSeen();
      expect(
        app.sees('standup moved') && app.sees("Mentioned a group you're in"),
        isTrue,
        reason: 'Mentions, $where: ${app.screen.join(' | ')}',
      );
    }

    await expectShown('with the roster held');
    // Still held: no group has been read, and nothing asked for them again.
    expect(container.read(channelGroupsProvider), isEmpty);
    expect(rosterQueries(), asked);
    slowRoster.complete();
    await until(() => container.read(channelGroupsProvider).containsKey(_eng));
    expect(container.read(channelGroupsProvider), contains(_eng));
    await expectShown('once the roster is read');
    await app.quit();
  });

  // From not knowing the phone's groups to knowing it is in none is a change
  // worth saving: the next launch then knows them.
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
        // On: nothing gained, and kept. Off: confirmed, and the saved list goes.
        expect(await saved(), supported ? [_eng] : isEmpty);
        await app.quit();
      },
    );
  }

  startFollowingGroups(
    WidgetTester tester, {
    void Function(AppJourney app)? beforeLaunch,
    List<(String, String)> groups = const [(_eng, 'eng'), (_design, 'design')],
    int maxGroups = 32,
    bool mentionable = true,
    void Function(AppJourney app, nostr.Keys relayKeys, nostr.Keys avery)?
    alsoBeforeLaunch,
  }) async {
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
              extensions: const {
                'buzz-mentionable-groups',
                'buzz-live-mentions',
              },
              liveMentionsMaxGroups: maxGroups,
              liveMentionsMaxSubscriptions: 4,
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        beforeLaunch?.call(app);
        alsoBeforeLaunch?.call(app, relayKeys, avery);
        for (final (id, name) in groups) {
          app.relay.seed([
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
              tags: [
                ['d', id],
                ['name', name],
                ['t', 'group'],
                if (mentionable) ['t', 'mentionable'],
                ['handle', name],
                if (mentionable) ['mentionable'],
              ],
            ),
            app.relay.sign(
              kind: EventKind.memberAddedNotification,
              createdAt: clock - 500,
              author: relayKeys,
              tags: [
                ['p', app.relay.pubkey],
                ['h', id],
                ['t', 'group'],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, id, [
            app.relay.pubkey,
            avery.public,
          ], at: clock - 400);
        }
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    return (
      app: app,
      container: container,
      relayKeys: relayKeys,
      avery: avery,
      clock: clock,
    );
  }

  bool markedReq(Map<dynamic, dynamic> f) =>
      (f['#t'] as List?)?.contains('buzz:mentions') ?? false;

  // The ids of the groups each open marked REQ names.
  List<List<String>> openGroupReqs(FakeRelay relay) => [
    for (final filters in relay.liveFilters)
      for (final f in filters)
        if (markedReq(f) && f['#g'] != null) (f['#g'] as List).cast<String>(),
  ];

  int addressedReqCount(FakeRelay relay) => relay.reqs
      .where(
        (req) => req
            .skip(2)
            .whereType<Map>()
            .any(
              (f) =>
                  f['#p'] != null &&
                  !markedReq(f) &&
                  f['#g'] == null &&
                  (f['kinds'] as List?)?.contains(46010) == true,
            ),
      )
      .length;

  NostrEvent pMention(FakeRelay relay, nostr.Keys avery, String text, int at) =>
      relay.sign(
        kind: EventKind.streamMessage,
        content: text,
        createdAt: at,
        author: avery,
        tags: [
          ['h', _general],
          ['p', relay.pubkey],
        ],
      );

  // A message that is DM activity on its own stays, whatever group it names:
  // only the group-mention source leaves out the mentions from before a join.
  testWidgets('an older direct message that names a group from before the '
      'join still shows, under a window of quiet agent messages', (
    tester,
  ) async {
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        final members = [
          ['p', app.relay.pubkey],
          ['p', avery.public],
        ];
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            tags: [
              ['d', _dmChat],
              ['t', 'dm'],
              ['name', 'Private chat'],
              ['private'],
              ...members,
            ],
          ),
          app.relay.sign(
            kind: 39002,
            tags: [
              ['d', _dmChat],
              ...members,
            ],
          ),
          // From before the phone joined eng (clock - 500).
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'the older human message',
            createdAt: clock - 800,
            author: avery,
            tags: [
              ['h', _dmChat],
              ['g', _eng],
            ],
          ),
          // The newest window of the DM source is all quiet agent messages.
          for (var i = 0; i < 31; i++)
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: 'agent chatter $i',
              createdAt: clock - 300 + i,
              author: avery,
              tags: [
                ['h', _dmChat],
                ['audience', 'agents'],
              ],
            ),
        ]);
      },
    );
    final app = run.app;
    await app.settle(const Duration(seconds: 3));
    final feed = run.container.read(activityProvider).value!;
    expect(
      feed.activity.map((item) => item.content),
      contains('the older human message'),
    );
    await app.quit();
  });

  // An admin turns mentions on for a group the phone is already in: no
  // notice goes with it, and a replica may still show the group as off.
  for (final failOnce in [false, true]) {
    testWidgets('a group an admin turns mentionable, while a replica still '
        'shows it off, installs as mentionable'
        '${failOnce ? ', though the first read of its metadata fails' : ''}', (
      tester,
    ) async {
      final run = await startFollowingGroups(
        tester,
        groups: const [(_eng, 'eng')],
        mentionable: false,
      );
      final app = run.app;
      await app.settle(_listReads);
      expect(run.container.read(channelGroupsProvider), contains(_eng));
      expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
      var clock = run.clock + 10;
      final turnedOn = app.relay.sign(
        kind: 39000,
        author: run.relayKeys,
        createdAt: ++clock,
        tags: [
          ['d', _eng],
          ['name', 'eng'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['handle', 'eng'],
          ['mentionable'],
        ],
      );
      app.relay.seed([turnedOn]);
      app.relay.lagReplicas([turnedOn]);
      if (failOnce) {
        app.relay.failQuery(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39000) == true &&
              filter['#d'] != null &&
              filter['consistency'] == 'strong',
        );
      }
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.nip29EditMetadata,
          author: run.avery,
          content: 'mentionable=true',
          tags: [
            ['h', _eng],
          ],
        ),
      );
      await app.settle(_listReads);
      expect(
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
        'eng',
      );
      // A channel refresh before the replica has caught up reads the old
      // version again: it must not take the group back to off.
      await run.container.read(channelsProvider.notifier).refresh();
      await app.settle(_listReads);
      expect(
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
        'eng',
        reason: 'the older version replaced the edit',
      );
      // Once the replica has it too, nothing changes.
      app.relay.catchUpReplicas();
      await run.container.read(channelsProvider.notifier).refresh();
      await app.settle(_listReads);
      expect(
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
        'eng',
      );
      await app.quit();
    });
  }

  // The follow of a group's edits is replayed on a new connection, and the
  // relay may admit it after the refresh that connection brings has read the
  // group's metadata. An admin turning mentions on in between is in neither
  // the read nor the stream, which starts at registration.
  testWidgets('a group turned mentionable between the reconnect refresh and '
      'the relay admitting the edit follow starts receiving mentions', (
    tester,
  ) async {
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
      mentionable: false,
    );
    final app = run.app;
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    // The relay is slow to admit the replayed follow of edits.
    final admit = app.relay.holdReq(
      (filter) =>
          (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
          true,
    );
    app.relay.drop();
    await app.settle(_listReads);
    // The refresh of the new connection has read the groups: eng is off.
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    // An admin turns mentions on; the follow is not admitted yet.
    app.relay.seed([
      app.relay.sign(
        kind: 39000,
        author: run.relayKeys,
        createdAt: run.clock + 10,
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
    await app.settle(const Duration(seconds: 1));
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    admit.complete();
    await app.settle(_listReads);
    expect(
      run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
      'eng',
    );
    await app.quit();
  });

  bool readsAddedNotices(Map<String, dynamic> filter) =>
      (filter['kinds'] as List?)?.contains(EventKind.memberAddedNotification) ==
      true;

  // The reads of a group's metadata and of its join times run together. A
  // refresh that starts while they are out retires them; the one that answers
  // first must not leave the other's retirement without a listener.
  for (final metadataFirst in [false, true]) {
    testWidgets('a refresh that retires a group read while its metadata and a '
        'join-time page are out reports no uncaught error, '
        '${metadataFirst ? 'the metadata' : 'the page'} answering first', (
      tester,
    ) async {
      late final Completer<void> metadata;
      late final Completer<void> page;
      final run = await startFollowingGroups(
        tester,
        groups: const [(_eng, 'eng')],
        beforeLaunch: (app) {
          metadata = app.relay.holdReq(
            (filter) =>
                (filter['kinds'] as List?)?.contains(39000) == true &&
                filter['authors'] != null &&
                filter['#d'] != null,
          );
          page = app.relay.delayQuery(readsAddedNotices);
        },
      );
      final app = run.app;
      await app.settle(const Duration(seconds: 1));
      // Another refresh starts, and the first read is retired.
      unawaited(run.container.read(channelsProvider.notifier).refresh());
      // The new refresh has begun its own read of the join times: the first
      // is retired by now.
      int pageReads() => [
        for (final query in app.relay.queries) ...query,
      ].where(readsAddedNotices).length;
      for (var i = 0; i < 60 && pageReads() < 2; i++) {
        await app.settle(const Duration(milliseconds: 100));
      }
      expect(pageReads(), greaterThan(1));
      for (final held in metadataFirst ? [metadata, page] : [page, metadata]) {
        held.complete();
        await app.settle(const Duration(seconds: 1));
      }
      await app.settle(const Duration(seconds: 3));
      expect(
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
        'eng',
      );
      await app.quit();
    });
  }

  // The feed read on the periodic tick fails (the batch, then the `#p`
  // history it falls back to): what it could not read stays as it was, and a
  // later read that succeeds still removes what is gone.
  testWidgets('a periodic read of Activity whose `#p` history fails keeps the '
      'direct mention it showed, until a read that succeeds drops it', (
    tester,
  ) async {
    final avery = nostr.Keys.generate();
    late final NostrEvent ping;
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        ping = app.relay.sign(
          kind: EventKind.streamMessage,
          content: 'direct ping from launch',
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60,
          author: avery,
          tags: [
            ['h', _launch],
            ['p', app.relay.pubkey],
          ],
        );
        app.relay.seed([ping]);
      },
    );
    final app = run.app;
    await app.settle(_listReads);
    bool shows() =>
        run.container
            .read(activityProvider)
            .value
            ?.mentions
            .any((item) => item.id == ping.id) ??
        false;
    expect(shows(), isTrue);
    bool readsPings(Map<String, dynamic> filter) =>
        (filter['kinds'] as List?)?.contains(40002) == true &&
        filter['#p'] != null &&
        filter['limit'] == 50;
    app.relay.failQuery(readsPings);
    app.relay.refuseReq(readsPings, 'error: unavailable');
    await app.settle(
      groupMentionsRecoveryInterval + const Duration(seconds: 10),
    );
    final feed = run.container.read(activityProvider).value!;
    expect(
      feed.complete,
      isFalse,
      reason: 'the refresh is reported incomplete',
    );
    expect(shows(), isTrue);
    // The next read succeeds, and the message is gone from the relay.
    app.relay.stored.remove(ping);
    await app.settle(
      groupMentionsRecoveryInterval + const Duration(seconds: 10),
    );
    expect(run.container.read(activityProvider).value!.complete, isTrue);
    expect(shows(), isFalse);
    await app.quit();
  });

  // A rebuilt feed reads the groups' mentions again, and a full window of
  // posts that do not all count sends it paging, slowly. The live
  // subscriptions open when the history read ends; what arrives while it runs
  // must come from their replay, which starts where the read did.
  testWidgets('a direct mention that arrives while the history read of a '
      'rebuilt feed is paging is not missed', (tester) async {
    // One group to a REQ: the second group's REQ opens after the first's.
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
      maxGroups: 1,
      alsoBeforeLaunch: (app, relayKeys, avery) {
        final now = fake_time.clock.now().millisecondsSinceEpoch ~/ 1000;
        // A second group, joined after its posts below were made.
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: now - 1000,
            tags: [
              ['d', _design],
              ['name', 'design'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'design'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: EventKind.memberAddedNotification,
            createdAt: now - 100,
            author: relayKeys,
            tags: [
              ['p', app.relay.pubkey],
              ['h', _design],
              ['t', 'group'],
            ],
          ),
          // Forty-nine posts that count, and one from before the join of
          // design: a full window of fifty, of which forty-nine count.
          for (var i = 0; i < 49; i++)
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: 'eng post $i',
              createdAt: now - 400 + i,
              author: avery,
              tags: [
                ['h', _launch],
                ['g', _eng],
              ],
            ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'early design post',
            createdAt: now - 300,
            author: avery,
            tags: [
              ['h', _launch],
              ['g', _design],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _design, [
          app.relay.pubkey,
          avery.public,
        ], at: now - 100);
      },
    );
    final app = run.app;
    await app.settle(_listReads);
    bool pagesGroups(Map<String, dynamic> filter) =>
        filter['#g'] != null &&
        filter['until'] != null &&
        (filter['#t'] as List?)?.contains('buzz:mentions') != true;
    final reqsBefore = app.relay.reqs.length;
    final paging = app.relay.delayQuery(pagesGroups);
    // The relay is slow to admit the first group's REQ of the rebuilt feed,
    // so the second's opens well after the read began.
    final slowFirst = app.relay.holdReq(
      (filter) =>
          (filter['#t'] as List?)?.contains('buzz:mentions') == true &&
          (filter['#g'] as List?)?.contains(_eng) == true,
    );
    // A new direct message changes the DM list, and the feed is read again.
    final members = [
      ['p', app.relay.pubkey],
      ['p', run.avery.public],
    ];
    app.relay.seed([
      app.relay.sign(
        kind: 39000,
        tags: [
          ['d', _dmChat],
          ['t', 'dm'],
          ['name', 'Private chat'],
          ['private'],
          ...members,
        ],
      ),
      app.relay.sign(
        kind: 39002,
        tags: [
          ['d', _dmChat],
          ...members,
        ],
      ),
    ]);
    await run.container.read(channelsProvider.notifier).refresh();
    await app.settle(const Duration(seconds: 1));
    // While the paging read is out, a teammate mentions the phone.
    final ping = app.relay.sign(
      kind: EventKind.streamMessage,
      content: 'ping during the read',
      createdAt: fake_time.clock.now().millisecondsSinceEpoch ~/ 1000,
      author: run.avery,
      tags: [
        ['h', _launch],
        ['p', app.relay.pubkey],
      ],
    );
    app.relay.deliver(ping);
    final designPing = app.relay.sign(
      kind: EventKind.streamMessage,
      content: '@design ping during the read',
      createdAt: fake_time.clock.now().millisecondsSinceEpoch ~/ 1000,
      author: run.avery,
      tags: [
        ['h', _launch],
        ['g', _design],
      ],
    );
    app.relay.deliver(designPing);
    // The read has been paging for longer than the replay window by now.
    await app.settle(const Duration(seconds: 6));
    paging.complete();
    slowFirst.complete();
    await app.settle(const Duration(seconds: 3));
    final shown = {
      for (final item in run.container.read(activityProvider).value!.mentions)
        item.id,
    };
    expect(shown, contains(ping.id));
    expect(shown, contains(designPing.id), reason: 'the second group REQ');
    // Every group REQ of the rebuilt feed replays from before its read began,
    // the second one too, which opened after the first was admitted.
    final replays = [
      for (final req in app.relay.reqs.skip(reqsBefore))
        for (final filter in req.skip(2).whereType<Map>())
          if (markedReq(filter) && filter['#g'] != null) filter['since'] as int,
    ];
    expect(replays, hasLength(2));
    expect(replays, everyElement(lessThanOrEqualTo(designPing.createdAt)));
    await app.quit();
  });

  // A group the phone joins gets its own follow of edits. While the relay is
  // slow to admit it, another refresh reads the group's metadata (the first
  // read is retired), an admin turns mentions on, and the follow is admitted
  // within its first half second: the edit is in neither read nor stream.
  testWidgets('a group turned mentionable after an overlapping refresh read '
      'it, before the relay admits its first edit follow, starts receiving '
      'mentions', (tester) async {
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
      alsoBeforeLaunch: (app, relayKeys, avery) {
        final now = fake_time.clock.now().millisecondsSinceEpoch ~/ 1000;
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: now - 1000,
            tags: [
              ['d', _design],
              ['name', 'design'],
              ['t', 'group'],
              ['handle', 'design'],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _design, [avery.public], at: now);
      },
    );
    final app = run.app;
    await app.settle(_listReads);
    final admit = app.relay.holdReq(
      (filter) =>
          (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
              true &&
          (filter['#h'] as List?)?.contains(_design) == true,
    );
    // The phone joins design; its follow is held.
    final now = fake_time.clock.now().millisecondsSinceEpoch ~/ 1000;
    _setRoster(app.relay, run.relayKeys, _design, [
      app.relay.pubkey,
      run.avery.public,
    ], at: now + 1);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: now + 2,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _design],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(milliseconds: 100));
    // Another refresh reads the metadata, and the first read is retired.
    unawaited(run.container.read(channelsProvider.notifier).refresh());
    await app.settle(const Duration(milliseconds: 100));
    expect(run.container.read(channelGroupsProvider)[_design]?.group, isNull);
    // An admin turns mentions on, and the follow is admitted.
    app.relay.seed([
      app.relay.sign(
        kind: 39000,
        author: run.relayKeys,
        createdAt: now + 20,
        tags: [
          ['d', _design],
          ['name', 'design'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['handle', 'design'],
          ['mentionable'],
        ],
      ),
    ]);
    admit.complete();
    await app.settle(_listReads);
    expect(
      run.container.read(channelGroupsProvider)[_design]?.group?.handle,
      'design',
    );
    await app.quit();
  });

  // The follow of a group's edits registers while a refresh is reading the
  // rosters, after a metadata read of the reconnect has found the group off
  // and an admin has turned it on, with a replica still showing it off. The
  // registration is what says there may be an edit no read has seen.
  testWidgets('a group turned mentionable before its edit follow registers '
      'during a later refresh’s roster read, with a replica still showing it '
      'off, starts receiving mentions', (tester) async {
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
      mentionable: false,
    );
    final app = run.app;
    await app.settle(_listReads);
    final admit = app.relay.holdReq(
      (filter) =>
          (filter['kinds'] as List?)?.contains(EventKind.nip29EditMetadata) ==
          true,
    );
    app.relay.drop();
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    // Another refresh, its roster read held.
    final rosters = app.relay.delayQuery(readsGroupRoster);
    unawaited(run.container.read(channelsProvider.notifier).refresh());
    await app.settle(const Duration(milliseconds: 200));
    // An admin turns mentions on: the writer has it, a replica does not.
    final turnedOn = app.relay.sign(
      kind: 39000,
      author: run.relayKeys,
      createdAt: run.clock + 10,
      tags: [
        ['d', _eng],
        ['name', 'eng'],
        ['t', 'group'],
        ['t', 'mentionable'],
        ['handle', 'eng'],
        ['mentionable'],
      ],
    );
    app.relay.seed([turnedOn]);
    app.relay.lagReplicas([turnedOn]);
    admit.complete();
    await app.settle(const Duration(milliseconds: 200));
    rosters.complete();
    await app.settle(_listReads);
    expect(
      run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
      'eng',
    );
    await app.quit();
  });

  // A replica that lacks the record of a group held as enabled is not the
  // relay saying it has none: only the writer can take the group away.
  testWidgets('a replica missing the metadata of an enabled group does not '
      'turn it off, and the writer still can', (tester) async {
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
    );
    final app = run.app;
    await app.settle(_listReads);
    String? handle() =>
        run.container.read(channelGroupsProvider)[_eng]?.group?.handle;
    expect(handle(), 'eng');
    // The record is on the writer, and not yet on the replica.
    final record = app.relay.stored.lastWhere(
      (event) => event.kind == 39000 && event.getTagValue('d') == _eng,
    );
    app.relay.lagReplicas([record]);
    await run.container.read(channelsProvider.notifier).refresh();
    await app.settle(const Duration(seconds: 30));
    expect(handle(), 'eng');
    // The writer has none either: the group is off.
    app.relay.stored.remove(record);
    await run.container.read(channelsProvider.notifier).refresh();
    await app.settle(const Duration(seconds: 30));
    expect(run.container.read(channelGroupsProvider), contains(_eng));
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    await app.quit();
  });

  // The relay answered, and has no metadata for a group the phone is in: it
  // is off, as it always was, not held at the version last read.
  testWidgets('a group the relay’s answer lacks goes off', (tester) async {
    final run = await startFollowingGroups(
      tester,
      groups: const [(_eng, 'eng')],
    );
    final app = run.app;
    await app.settle(_listReads);
    expect(
      run.container.read(channelGroupsProvider)[_eng]?.group?.handle,
      'eng',
    );
    app.relay.stored.removeWhere(
      (event) => event.kind == 39000 && event.getTagValue('d') == _eng,
    );
    await run.container.read(channelsProvider.notifier).refresh();
    await app.settle(_listReads);
    expect(run.container.read(channelGroupsProvider), contains(_eng));
    expect(run.container.read(channelGroupsProvider)[_eng]?.group, isNull);
    await app.quit();
  });

  testWidgets('a refused subscription for the phone’s mentions leaves its '
      'groups’ alone', (tester) async {
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        // Activity's live subscription for mentions of the phone is refused,
        // each time it is asked for.
        for (var i = 0; i < 8; i++) {
          app.relay.refuseReq(
            (filter) =>
                filter['#p'] != null &&
                !markedReq(filter) &&
                (filter['kinds'] as List?)?.contains(46010) == true,
            'restricted: not available',
          );
        }
      },
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(_listReads);
    expect(
      app.relay.liveFilters.any(
        (filters) => filters.any(
          (f) =>
              f['#p'] != null &&
              !markedReq(f) &&
              (f['kinds'] as List?)?.contains(46010) == true,
        ),
      ),
      isFalse,
      reason: 'the subscription for the phone’s mentions was refused',
    );
    // The groups' REQ is its own: it stands, and a group mention arrives live.
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng retro at four',
        createdAt: run.clock + 10,
        author: run.avery,
        tags: [
          ['h', _launch],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    await app.tapText('All Activity');
    expect(app.sees('retro at four'), isTrue);
    await app.quit();
  });

  // The relay closes a group REQ when the phone is no longer in every group
  // it names. The phone's own mentions, in their own REQ, keep arriving.
  testWidgets('a group REQ the relay closes after a removal reads the groups '
      'again and opens for the groups that are left, while the phone’s own '
      'mentions keep arriving', (tester) async {
    final run = await startFollowingGroups(tester);
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(_listReads);
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    final addressedBefore = addressedReqCount(app.relay);
    int strongRosters() => [for (final query in app.relay.queries) ...query]
        .where(
          (f) =>
              (f['kinds'] as List?)?.contains(39002) == true &&
              (f['#t'] as List?)?.contains('group') == true &&
              f['consistency'] == 'strong',
        )
        .length;
    final strongBefore = strongRosters();
    final listsBefore = _listRosterQueries(app.relay);
    // The phone left design; no notice reached it. The relay closes the REQ.
    _setRoster(app.relay, run.relayKeys, _design, [
      run.avery.public,
    ], at: run.clock);
    app.relay.closeLive(
      (f) => markedReq(f) && f['#g'] != null,
      liveMentionNotInGroup,
    );
    await app.settle(const Duration(seconds: 3));
    // Its groups were read again, from the writer and the groups only, and the
    // REQ opened for what is left.
    expect(strongRosters(), greaterThan(strongBefore));
    expect(_listRosterQueries(app.relay), listsBefore);
    expect(run.container.read(myMentionableGroupsProvider).keys, [_eng]);
    expect(openGroupReqs(app.relay), [
      [_eng],
    ]);
    // The phone's own REQ was never touched, and still delivers.
    expect(addressedReqCount(app.relay), addressedBefore);
    app.relay.deliver(
      pMention(app.relay, run.avery, 'ping for you', run.clock + 5),
    );
    await app.settle();
    expect(app.sees('ping for you'), isTrue);
    await app.quit();
  });

  // A refusal that leaves the groups as they were is tried again on the
  // backoff, and the phone's own REQ is not.
  testWidgets('a refused group REQ is opened again on the backoff, and the '
      'phone’s own REQ is not', (tester) async {
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        // The groups are read again after a refusal, which may ask for the
        // REQ at once; what is refused after that waits for the backoff.
        for (var i = 0; i < 3; i++) {
          app.relay.refuseReq(
            (f) => markedReq(f) && f['#g'] != null,
            liveMentionNotInGroup,
          );
        }
      },
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(const Duration(seconds: 2));
    // Nothing is left behind by the refusal; the phone's own REQ is up.
    expect(openGroupReqs(app.relay), isEmpty);
    int attempts() => app.relay.reqs
        .where((req) => req.skip(2).whereType<Map>().any(markedReq))
        .length;
    final attemptsSoon = attempts();
    expect(addressedReqCount(app.relay), 1);
    app.relay.deliver(
      pMention(app.relay, run.avery, 'ping for you', run.clock + 5),
    );
    await app.settle();
    expect(app.sees('ping for you'), isTrue);
    await app.settle(const Duration(minutes: 3));
    expect(attempts(), greaterThan(attemptsSoon));
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    expect(addressedReqCount(app.relay), 1);
    await app.quit();
  });

  // The relay closes a group REQ with the groups as they were: nothing of it
  // is kept, and it is opened again on the backoff.
  testWidgets('a group REQ the relay closes with the groups unchanged is '
      'opened again on the backoff', (tester) async {
    final run = await startFollowingGroups(tester);
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(_listReads);
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    app.relay.closeLive(
      (f) => markedReq(f) && f['#g'] != null,
      liveMentionNotInGroup,
    );
    await app.settle(const Duration(seconds: 1));
    expect(openGroupReqs(app.relay), isEmpty);
    await app.settle(const Duration(minutes: 1));
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    await app.quit();
  });

  int markedAttempts(FakeRelay relay) => relay.reqs
      .where((req) => req.skip(2).whereType<Map>().any(markedReq))
      .length;

  int strongGroupRosters(FakeRelay relay) =>
      [for (final query in relay.queries) ...query]
          .where(
            (f) =>
                (f['kinds'] as List?)?.contains(39002) == true &&
                (f['#t'] as List?)?.contains('group') == true &&
                f['consistency'] == 'strong',
          )
          .length;

  // The relay's refusals say what a retry can do. A connection at its cap of
  // such REQs frees up, so the REQ is tried again on the backoff, and the
  // groups are not read again: the viewer is still in them.
  testWidgets('a group REQ refused for the relay’s cap is opened again on the '
      'backoff, without reading the groups', (tester) async {
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        // Refused until the backoff has had to run.
        for (var i = 0; i < 3; i++) {
          app.relay.refuseReq(
            (f) => markedReq(f) && f['#g'] != null,
            liveMentionTooManySubscriptions,
          );
        }
      },
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(const Duration(seconds: 2));
    expect(openGroupReqs(app.relay), isEmpty);
    // Nothing read the groups again: only a notice reads them from the writer.
    expect(strongGroupRosters(app.relay), 0);
    await app.settle(const Duration(minutes: 3));
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    expect(strongGroupRosters(app.relay), 0);
    await app.quit();
  });

  // A REQ the relay refuses for a rule it breaks, or does not serve, is
  // refused again unchanged: it is not read for or tried again until its group
  // ids change.
  testWidgets('a group REQ refused for good waits for its group ids to change', (
    tester,
  ) async {
    final run = await startFollowingGroups(
      tester,
      beforeLaunch: (app) {
        app.relay.refuseReq(
          (f) => markedReq(f) && f['#g'] != null,
          liveMentionNotOnlyFilter,
        );
      },
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(const Duration(seconds: 2));
    expect(openGroupReqs(app.relay), isEmpty);
    final attempts = markedAttempts(app.relay);
    // Nothing read the groups again: only a notice reads them from the writer.
    expect(strongGroupRosters(app.relay), 0);
    await app.settle(const Duration(minutes: 5));
    expect(markedAttempts(app.relay), attempts);
    expect(strongGroupRosters(app.relay), 0);
    // Its group ids change: the phone leaves design.
    _setRoster(app.relay, run.relayKeys, _design, [
      run.avery.public,
    ], at: run.clock);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: run.clock,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _design],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 3));
    expect(openGroupReqs(app.relay), [
      [_eng],
    ]);
    await app.quit();
  });

  // A denial that stays (the relay blocks the viewer, or wants it to
  // authenticate) is not retried on a timer: the same REQ would be refused
  // again. It waits for its group ids to change.
  for (final reason in [
    'blocked: not allowed to read here',
    'auth-required: authenticate to follow mentions',
  ]) {
    testWidgets(
      'a group REQ the relay denies with "${reason.split(':').first}" '
      'is not opened again on a timer',
      (tester) async {
        late final void Function() lift;
        final run = await startFollowingGroups(
          tester,
          beforeLaunch: (app) {
            lift = app.relay.refuseReqs(
              (f) => markedReq(f) && f['#g'] != null,
              reason,
            );
          },
        );
        final app = run.app;
        await app.openTab('Activity');
        await app.settle(const Duration(seconds: 2));
        expect(openGroupReqs(app.relay), isEmpty);
        final attempts = markedAttempts(app.relay);
        expect(attempts, greaterThan(0));
        await app.settle(const Duration(minutes: 5));
        expect(markedAttempts(app.relay), attempts);
        // A new direct message changes the DM list, and the feed is read
        // again: the same socket and groups, so the chunk stays parked.
        final members = [
          ['p', app.relay.pubkey],
          ['p', run.avery.public],
        ];
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            tags: [
              ['d', _dmChat],
              ['t', 'dm'],
              ['name', 'Private chat'],
              ['private'],
              ...members,
            ],
          ),
          app.relay.sign(
            kind: 39002,
            tags: [
              ['d', _dmChat],
              ...members,
            ],
          ),
        ]);
        await run.container.read(channelsProvider.notifier).refresh();
        await app.settle(const Duration(seconds: 3));
        expect(
          run.container
              .read(channelsProvider)
              .value
              ?.any((channel) => channel.id == _dmChat),
          isTrue,
          reason: 'the DM list changed',
        );
        expect(markedAttempts(app.relay), attempts);
        // A new connection may be let in: it asks once more.
        app.relay.drop();
        await app.settle(const Duration(seconds: 10));
        final reconnected = markedAttempts(app.relay);
        expect(reconnected, greaterThan(attempts));
        await app.settle(const Duration(minutes: 5));
        expect(markedAttempts(app.relay), reconnected);
        // The denial is lifted and its group ids change: it opens again.
        lift();
        _setRoster(app.relay, run.relayKeys, _design, [
          run.avery.public,
        ], at: run.clock);
        app.relay.deliver(
          app.relay.sign(
            kind: EventKind.memberRemovedNotification,
            createdAt: run.clock,
            author: run.relayKeys,
            tags: [
              ['p', app.relay.pubkey],
              ['h', _design],
              ['t', 'group'],
            ],
          ),
        );
        await app.settle(const Duration(seconds: 3));
        expect(openGroupReqs(app.relay), [
          [_eng],
        ]);
        await app.quit();
      },
    );
  }

  // Each of the relay's close reasons maps to what the client does about it.
  // The fake relay closes a marked REQ for these reasons as the relay does, so
  // the tests below meet them as they come.

  // A REQ that names more groups than a filter may (the relay's cap is 32, a
  // descriptor that says more is wrong) is refused for good.
  testWidgets(
    'a group REQ over the relay’s #g cap is refused for good, with no '
    'read of the groups and no retry',
    (tester) async {
      final ids = [for (var i = 0; i < 40; i++) _bulkGroup(i)]..sort();
      final run = await startFollowingGroups(
        tester,
        groups: [for (final id in ids) (id, 'g${id.substring(30)}')],
        maxGroups: 40,
      );
      final app = run.app;
      await app.openTab('Activity');
      await app.settle(const Duration(seconds: 2));
      expect(openGroupReqs(app.relay), isEmpty);
      final attempts = markedAttempts(app.relay);
      expect(attempts, greaterThan(0));
      await app.settle(const Duration(minutes: 5));
      expect(markedAttempts(app.relay), attempts);
      expect(strongGroupRosters(app.relay), 0);
      await app.quit();
    },
  );

  // A connection at the relay's own cap refuses another REQ: it waits for the
  // backoff, and the groups are not read, for the phone is still in them.
  testWidgets('a group REQ over the connection’s cap waits for the backoff '
      'without reading the groups', (tester) async {
    final ids = [for (var i = 0; i < 8; i++) _bulkGroup(i)]..sort();
    final run = await startFollowingGroups(
      tester,
      groups: [for (final id in ids) (id, 'g${id.substring(30)}')],
      maxGroups: 2,
      beforeLaunch: (app) => app.relay.liveMentionSubscriptionLimit = 2,
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(const Duration(seconds: 2));
    expect(openGroupReqs(app.relay), hasLength(2));
    final attempts = markedAttempts(app.relay);
    await app.settle(const Duration(minutes: 3));
    expect(openGroupReqs(app.relay), hasLength(2));
    expect(markedAttempts(app.relay), greaterThan(attempts));
    expect(strongGroupRosters(app.relay), 0);
    await app.quit();
  });

  // The phone left a group on the writer without a notice reaching it: the
  // REQ the session replays on reconnecting is refused for it, as the relay
  // does, and the groups are read again from the writer.
  testWidgets('a group REQ replayed after the phone left a group is refused '
      'for it, and opens for the groups that are left', (tester) async {
    final run = await startFollowingGroups(tester);
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(_listReads);
    expect(openGroupReqs(app.relay), [
      [_eng, _design],
    ]);
    // The replicas still list the phone in design; the writer does not.
    NostrEvent rosterOf(String id) => app.relay.stored.lastWhere(
      (e) => e.kind == 39002 && e.getTagValue('d') == id,
    );
    final listing = rosterOf(_design);
    _setRoster(app.relay, run.relayKeys, _design, [
      run.avery.public,
    ], at: run.clock);
    app.relay.lagReplicas([rosterOf(_design)]);
    app.relay.staleOnReplicas([listing]);
    app.relay.drop();
    await app.settle(const Duration(seconds: 30));
    expect(strongGroupRosters(app.relay), greaterThan(0));
    expect(openGroupReqs(app.relay), [
      [_eng],
    ]);
    await app.quit();
  });

  // A read of the groups a newer refresh retires sends no more requests: the
  // join times are read a page at a time, and the page after the one that was
  // out is not asked for.
  testWidgets('a read of the join times that a refresh retired asks for no '
      'further page', (tester) async {
    final run = await startFollowingGroups(tester);
    final app = run.app;
    await app.settle(_listReads);
    bool firstJoinPage(Map<String, dynamic> f) =>
        (f['kinds'] as List?)?.contains(EventKind.memberAddedNotification) ==
            true &&
        f['consistency'] == 'strong';
    int laterPages() => [
      for (final query in app.relay.queries)
        for (final f in query)
          if (firstJoinPage(f) && f['until'] != null) f,
    ].length;
    final before = laterPages();
    final held = app.relay.delayQuery(
      (f) => firstJoinPage(f) && f['until'] == null,
    );
    // A notice reads the groups again, and its join-time read is held.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: run.clock,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _eng],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 1));
    // A refresh begins and retires it; the held page then answers.
    unawaited(run.container.read(channelsProvider.notifier).refresh());
    await app.settle(const Duration(seconds: 1));
    held.complete();
    await app.settle(const Duration(seconds: 5));
    // The refresh's own read asked for its second page, and only it.
    expect(laterPages() - before, 1);
    await app.quit();
  });

  // The relay holds four marked REQs per connection, and a group leaving
  // moves every chunk after it: the REQs that are replaced open one at a time,
  // each after one that is no longer wanted closes when all four are open.
  testWidgets('a group leaving while every group REQ is open replaces the REQs '
      'within the relay’s cap', (tester) async {
    final ids = [for (var i = 0; i < 8; i++) _bulkGroup(i)]..sort();
    final run = await startFollowingGroups(
      tester,
      groups: [for (final id in ids) (id, 'g${id.substring(30)}')],
      maxGroups: 2,
    );
    final app = run.app;
    await app.openTab('Activity');
    await app.settle(_listReads);
    expect(openGroupReqs(app.relay), [
      for (var i = 0; i < 8; i += 2) ids.sublist(i, i + 2),
    ]);
    // The phone leaves the first group: every chunk after it shifts.
    _setRoster(app.relay, run.relayKeys, ids.first, [
      run.avery.public,
    ], at: run.clock);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.memberRemovedNotification,
        createdAt: run.clock,
        author: run.relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', ids.first],
          ['t', 'group'],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 3));
    final rest = ids.sublist(1);
    expect(openGroupReqs(app.relay), [
      for (var i = 0; i < rest.length; i += 2)
        rest.sublist(i, min(i + 2, rest.length)),
    ]);
    // None was refused for the relay's cap, so none waited for the backoff.
    expect(app.relay.closes.length, greaterThanOrEqualTo(4));
    await app.quit();
  });

  // The groups a gain is read for. A phone in eng, whose list is saved with
  // eng's id (and with [channels], [muted] of them muted) and then closed. The
  // relay still holds ops, which the phone is not yet in.
  Future<({AppJourney app, nostr.Keys relayKeys, nostr.Keys avery})>
  firstLaunchInEng(
    WidgetTester tester, {
    Map<String, String> channels = const {
      _general: 'general',
      _random: 'random',
    },
    Set<String> muted = const {},
    Set<String> unfollowed = const {},
    void Function(AppJourney app)? beforeLaunch,
  }) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: channels,
      overrides: [
        if (muted.isNotEmpty)
          channelMutesProvider.overrideWith(() => _Muted(muted)),
        if (unfollowed.isNotEmpty)
          threadFollowsProvider.overrideWith(() => _Unfollowed(unfollowed)),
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
        for (final (id, handle) in [(_eng, 'eng'), (_ops, 'ops')]) {
          app.relay.seed([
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
        }
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: at - 900);
        _setRoster(app.relay, relayKeys, _ops, [avery.public], at: at - 900);
        beforeLaunch?.call(app);
      },
    );
    await app.openTab('Messages');
    await app.settle(_listReads);
    // The list is saved with the groups it was read with.
    final prefs = await SharedPreferences.getInstance();
    final saved = [
      for (final key in prefs.getKeys().where(
        (key) => key.startsWith('buzz.channel-list.v1'),
      ))
        (jsonDecode(prefs.getString(key)!)
            as Map<String, dynamic>)['group_ids'],
    ];
    expect(saved, [
      [_eng],
    ]);
    await app.quit();
    return (app: app, relayKeys: relayKeys, avery: avery);
  }

  // While the phone is closed it joins ops. The relay's roster and the join
  // notice are stamped [joinedAt].
  void joinOpsOffline(
    AppJourney app,
    nostr.Keys relayKeys,
    nostr.Keys avery,
    int joinedAt,
  ) {
    _setRoster(app.relay, relayKeys, _ops, [
      app.relay.pubkey,
      avery.public,
    ], at: joinedAt);
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: joinedAt,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', _ops],
          ['t', 'group'],
        ],
      ),
    ]);
  }

  // A reply naming ops, in a thread the phone has unfollowed: only a group
  // makes it a mention.
  NostrEvent opsReply(
    FakeRelay relay,
    nostr.Keys avery,
    String channel,
    int at,
  ) => relay.sign(
    kind: EventKind.streamMessage,
    content: '@ops can you sign off?',
    createdAt: at,
    author: avery,
    tags: [
      ['h', channel],
      ['e', _unfollowedRoot, '', 'root'],
      ['e', _unfollowedRoot, '', 'reply'],
      ['g', _ops],
    ],
  );

  // A plain post after the reply: the latest message of a channel is counted
  // as unread whatever it names, so the reply is no longer the latest.
  NostrEvent plainPost(
    FakeRelay relay,
    nostr.Keys avery,
    String channel,
    int at,
  ) => relay.sign(
    kind: EventKind.streamMessage,
    content: 'see you at standup',
    createdAt: at,
    author: avery,
    tags: [
      ['h', channel],
    ],
  );

  // Relaunches the phone with its groups' roster read held, so the unread
  // catch-up runs first, then lets the read go.
  Future<void> relaunchHoldingGroups(
    AppJourney app,
    Future<void> Function() whileHeld, {
    Future<void> Function()? justAfter,
  }) async {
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
    await app.settle(const Duration(seconds: 2));
    await whileHeld();
    release.complete();
    if (justAfter != null) {
      // Before any later catch-up: what the groups judged by themselves.
      await justAfter();
    }
    await app.settle(const Duration(seconds: 8));
  }

  // A group joined while the app was closed makes a mention of a reply the
  // catch-up dropped for want of it. The catch-up kept the reply, so the gain
  // judges it again and reads nothing from the writer.
  testWidgets('a group joined while the app was closed recovers a reply from '
      'what the catch-up fetched, with no read of the writer', (tester) async {
    final run = await firstLaunchInEng(tester, unfollowed: {_unfollowedRoot});
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    joinOpsOffline(app, run.relayKeys, run.avery, now - 20);
    app.relay.seed([
      opsReply(app.relay, run.avery, _random, now - 10),
      plainPost(app.relay, run.avery, _random, now - 5),
    ]);
    await relaunchHoldingGroups(
      app,
      () async {
        // Judged with the saved groups, the reply is not the phone's: only the
        // plain post after it counts, as ordinary unread.
        expect(_unreadOf(tester, _random), 'Unread');
      },
      justAfter: () async {
        // The moment the groups are in, the reply the catch-up kept is judged.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        );
        for (var i = 0; i < 100; i++) {
          if (container.read(channelGroupsProvider).containsKey(_ops)) break;
          await app.settle(const Duration(milliseconds: 50));
        }
        expect(container.read(channelGroupsProvider), contains(_ops));
        expect(_unreadOf(tester, _random), 'Needs your attention');
      },
    );
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(_gainReads(app.relay), isEmpty);
    await app.quit();
  });

  // The saved list names the groups the phone was in: the same groups read
  // again are no gain, and nothing is read for them.
  testWidgets('a launch whose groups are those saved reads no mentions', (
    tester,
  ) async {
    final run = await firstLaunchInEng(tester);
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: now - 10,
        author: run.avery,
        tags: [
          ['h', _random],
          ['g', _eng],
        ],
      ),
    ]);
    await relaunchHoldingGroups(app, () async {});
    expect(_gainReads(app.relay), isEmpty);
    expect(
      [
        for (final query in app.relay.queries) ...query,
      ].where((f) => f['#g'] != null && f['#h'] != null),
      isEmpty,
    );
    await app.quit();
  });

  // A gain is read in the channels the fresh membership list holds, not the
  // list saved with the groups: channels left while the app was closed are not
  // asked about, and one joined meanwhile is.
  testWidgets('a gain read asks only about the channels the fresh list '
      'confirms', (tester) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    const joinedLater = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    final channels = {
      for (var i = 1; i <= 130; i++)
        channelId(i): 'c${i.toString().padLeft(3, '0')}',
    };
    final ids = channels.keys.toList();
    final run = await firstLaunchInEng(
      tester,
      channels: channels,
      muted: {...ids, joinedLater},
      beforeLaunch: (app) {
        // A channel the phone is not in yet.
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            tags: [
              ['d', joinedLater],
              ['name', 'later'],
              ['t', 'stream'],
              ['public'],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            tags: [
              ['d', joinedLater],
              ['p', nostr.Keys.generate().public],
            ],
          ),
        ]);
      },
    );
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Offline, the phone leaves 128 channels and joins one, and joins ops.
    final left = ids.sublist(2);
    app.relay.stored.removeWhere(
      (event) =>
          event.kind == 39002 &&
          (left.contains(event.getTagValue('d')) ||
              event.getTagValue('d') == joinedLater),
    );
    app.relay.seed([
      app.relay.sign(
        kind: 39002,
        tags: [
          ['d', joinedLater],
          ['p', app.relay.pubkey],
        ],
      ),
    ]);
    joinOpsOffline(app, run.relayKeys, run.avery, now - 20);
    // The membership list is the slow read: the groups install before it.
    bool readsMemberships(Map<String, dynamic> f) =>
        (f['kinds'] as List?)?.contains(39002) == true &&
        f['#p'] != null &&
        f['#t'] == null;
    final listRead = app.relay.delayQuery(readsMemberships);
    await app.launch();
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 2));
    // Held until the list lands: nothing was asked about from the saved one.
    expect(_gainReads(app.relay), isEmpty);
    listRead.complete();
    await app.settle(const Duration(seconds: 10));
    final asked = {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)};
    expect(asked, {ids[0], ids[1], joinedLater});
    expect(asked.intersection(left.toSet()), isEmpty);
    await app.quit();
  });

  // A catch-up that fetched the post leaves nothing for the writer: the post
  // was kept, and the groups, once read, judge it again.
  testWidgets('a cold start whose catch-up already fetched the post reads '
      'nothing from the writer', (tester) async {
    final run = await startWithSlowGroups(
      tester,
      overrides: [
        threadFollowsProvider.overrideWith(
          () => _Unfollowed({_unfollowedRoot}),
        ),
      ],
    );
    run.slowRoster.complete();
    await run.app.settle(const Duration(seconds: 3));
    final app = run.app;
    await app.quit();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng can you sign off?',
        createdAt: now - 10,
        author: run.avery,
        tags: [
          ['h', _random],
          ['e', _unfollowedRoot, '', 'root'],
          ['e', _unfollowedRoot, '', 'reply'],
          ['g', _eng],
        ],
      ),
      plainPost(app.relay, run.avery, _random, now - 5),
    ]);
    await forgetSavedGroups();
    await relaunchHoldingGroups(app, () async {
      expect(_unreadOf(tester, _random), 'Unread');
    });
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(_gainReads(app.relay), isEmpty);
    await app.quit();
  });

  // A muted channel counts none of the posts the catch-up fetched, and a
  // live post it skipped leaves its window open: it is read from the writer,
  // and an unmuted channel of the same phone is not.
  testWidgets('a muted channel is read from the writer for a gained group, an '
      'unmuted one is not', (tester) async {
    final run = await firstLaunchInEng(tester, muted: {_random});
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    joinOpsOffline(app, run.relayKeys, run.avery, now - 20);
    app.relay.seed([
      opsReply(app.relay, run.avery, _random, now - 10),
      opsReply(app.relay, run.avery, _general, now - 9),
      plainPost(app.relay, run.avery, _general, now - 5),
    ]);
    await relaunchHoldingGroups(app, () async {
      expect(_unreadOf(tester, _random), isNull);
      expect(_unreadOf(tester, _general), 'Unread');
    });
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(_unreadOf(tester, _general), 'Needs your attention');
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_random},
    );
    await app.quit();
  });

  // A channel whose catch-up failed has not been fetched: it is read from the
  // writer, as a muted one is.
  testWidgets('a channel whose catch-up failed is read from the writer for a '
      'gained group', (tester) async {
    final run = await firstLaunchInEng(tester);
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    joinOpsOffline(app, run.relayKeys, run.avery, now - 20);
    app.relay.seed([
      opsReply(app.relay, run.avery, _random, now - 10),
      opsReply(app.relay, run.avery, _general, now - 9),
      plainPost(app.relay, run.avery, _general, now - 5),
      plainPost(app.relay, run.avery, _random, now - 5),
    ]);
    // The catch-up's request fails, and so does random's fallback read.
    bool catchUpOfRandom(Map<String, dynamic> f) =>
        f['#g'] == null &&
        f['limit'] == 1000 &&
        (f['#h'] as List?)?.contains(_random) == true &&
        (f['kinds'] as List?)?.contains(9) == true &&
        f['consistency'] != 'strong';
    for (var i = 0; i < 3; i++) {
      app.relay.failQuery(catchUpOfRandom);
    }
    for (var i = 0; i < 6; i++) {
      app.relay.refuseReq(catchUpOfRandom, 'error: unavailable');
    }
    await relaunchHoldingGroups(app, () async {});
    expect(_unreadOf(tester, _general), 'Needs your attention');
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_random},
    );
    expect(_unreadOf(tester, _random), 'Needs your attention');
    await app.quit();
  });

  // The requests of the gain read, one per run of up to 128 channels.
  int gainRequests(FakeRelay relay) => relay.queries
      .where(
        (query) => query.any(
          (f) =>
              f['#g'] != null &&
              f['#h'] != null &&
              f['consistency'] == 'strong',
        ),
      )
      .length;
  bool readsGainPosts(Map<String, dynamic> f) =>
      f['#g'] != null && f['#h'] != null && f['consistency'] == 'strong';

  // A phone with [count] muted channels, in no group, whose first read of the
  // groups is held (until [roster] completes), and eng and ops both there to
  // be joined: a gain reads every muted channel from the writer.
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
  startManyMuted(WidgetTester tester, int count) async {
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
          app.relay.pubkey,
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

  // The read of the join times fails once, after the groups were installed
  // with the new one: the retry completes the read, and the gain is still the
  // new group's, not already judged with.
  testWidgets('a join whose join-time read fails once is still a gain when '
      'the retry succeeds', (tester) async {
    final run = await firstLaunchInEng(tester, muted: {_random});
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    joinOpsOffline(app, run.relayKeys, run.avery, now - 20);
    app.relay.seed([opsReply(app.relay, run.avery, _random, now - 10)]);
    app.relay.failQuery(
      (f) =>
          (f['kinds'] as List?)?.contains(EventKind.memberAddedNotification) ==
              true &&
          f['consistency'] == 'strong',
    );
    await relaunchHoldingGroups(app, () async {
      expect(_unreadOf(tester, _random), isNull);
    });
    // The retry comes after a backoff.
    await app.settle(const Duration(seconds: 40));
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_random},
    );
    await app.quit();
  });

  // The catch-up keeps the newest 50 rejected posts that name a group of a
  // channel. A channel whose kept posts overflowed is not covered by what was
  // kept: the oldest, naming the gained group, is read from the writer.
  testWidgets('a channel whose kept posts overflowed is read from the writer '
      'for a gained group', (tester) async {
    final run = await firstLaunchInEng(tester, unfollowed: {_unfollowedRoot});
    final app = run.app;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    joinOpsOffline(app, run.relayKeys, run.avery, now - 200);
    NostrEvent reply(String group, int at) => app.relay.sign(
      kind: EventKind.streamMessage,
      content: '@$group please',
      createdAt: at,
      author: run.avery,
      tags: [
        ['h', _random],
        ['e', _unfollowedRoot, '', 'root'],
        ['e', _unfollowedRoot, '', 'reply'],
        ['g', group],
      ],
    );
    app.relay.seed([
      // The oldest names ops; fifty newer ones name a group the phone is not
      // in. All are rejected (the thread is unfollowed), and fifty are kept.
      reply(_ops, now - 150),
      for (var i = 0; i < 50; i++) reply(_staff, now - 100 + i),
      plainPost(app.relay, run.avery, _random, now - 5),
    ]);
    await relaunchHoldingGroups(app, () async {
      expect(_unreadOf(tester, _random), 'Unread');
    });
    expect(_unreadOf(tester, _random), 'Needs your attention');
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_random},
    );
    await app.quit();
  });

  // A refresh whose catch-up timed out fetched nothing: the windows an older
  // catch-up left do not stand for it, and an unmuted channel is read from the
  // writer for a gain.
  testWidgets('a gain after a refresh whose catch-up timed out reads the '
      'channels from the writer', (tester) async {
    final run = await firstLaunchInEng(tester);
    final app = run.app;
    await app.launch();
    await app.openTab('Messages');
    await app.settle(_listReads);
    // The next catch-ups (and their retries) time out as a whole.
    for (var i = 0; i < 6; i++) {
      app.relay.failQuery(
        (f) =>
            f['#g'] == null &&
            f['limit'] == 1000 &&
            (f['#h'] as List?)?.isNotEmpty == true &&
            f['consistency'] != 'strong',
        body: '{"error":"query timed out"}',
      );
    }
    await resume(tester);
    await app.settle(const Duration(seconds: 10));
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _setRoster(app.relay, run.relayKeys, _ops, [
      app.relay.pubkey,
      run.avery.public,
    ], at: now);
    app.relay.deliver(
      groupNotice(
        app.relay,
        run.relayKeys,
        _ops,
        EventKind.memberAddedNotification,
        now,
      ),
    );
    await app.settle(const Duration(seconds: 10));
    expect(
      {for (final f in _gainReads(app.relay)) ...(f['#h'] as List)},
      {_general, _random},
    );
    await app.quit();
  });

  // The app in the background reads nothing: the gain read waits for the
  // foreground.
  testWidgets('a group gained while the app is in the background is read for '
      'once it is back', (tester) async {
    final run = await startManyMuted(tester, 3);
    final app = run.app;
    final first = '00000000-0000-4000-8000-000000000001';
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng standup moved',
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
        author: run.avery,
        tags: [
          ['h', first],
          ['g', _eng],
        ],
      ),
    ]);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    run.roster.complete();
    await app.settle(const Duration(seconds: 20));
    expect(gainRequests(app.relay), 0);
    expect(_unreadOf(tester, first), isNull);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 10));
    expect(_unreadOf(tester, first), 'Needs your attention');
    await app.quit();
  });

  // A refresh of the same community in the middle of the read is not the end of
  // it: the waves answered stand, and only the rest is read, once.
  testWidgets('a refresh in the middle of a read of 513 channels’ mentions '
      'does not make it start over', (tester) async {
    final run = await startManyMuted(tester, 513);
    final app = run.app;
    final held = [
      for (var i = 0; i < 4; i++) app.relay.delayQuery(readsGainPosts),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(gainRequests(app.relay), 4);
    await resume(tester);
    await app.settle(const Duration(seconds: 1));
    for (final request in held) {
      request.complete();
    }
    await app.settle(const Duration(seconds: 30));
    // The four answered, the fifth sent: five, not another round of them.
    expect(gainRequests(app.relay), 5);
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
      for (var i = 0; i < 4; i++) app.relay.delayQuery(readsGainPosts),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(gainRequests(app.relay), 4);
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
            q.any((f) => readsGainPosts(f) && (f['#h'] as List).contains(left)),
      ),
      isEmpty,
    );
    expect(gainRequests(app.relay), 4);
    await app.quit();
  });

  // A group left in the middle of a read is not read for in the waves still to
  // go.
  testWidgets('a group left while its mentions are read in 513 channels is '
      'dropped from the waves to come', (tester) async {
    final run = await startManyMuted(tester, 513);
    final app = run.app;
    final held = [
      for (var i = 0; i < 4; i++) app.relay.delayQuery(readsGainPosts),
    ];
    run.roster.complete();
    await app.settle(const Duration(seconds: 1));
    expect(gainRequests(app.relay), 4);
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
    expect(gainRequests(app.relay), 4);
    await app.quit();
  });

  for (final (muted, live) in [(false, false), (true, false), (true, true)]) {
    // An unmuted channel keeps the post and judges it again when the groups
    // arrive. A muted one dropped it before them: it is read from the writer.
    testWidgets('a ${muted ? 'muted ' : ''}channel whose '
        '${live ? 'live' : 'latest'} message '
        'mentions the phone’s group shows it once '
        'a slow read of the groups answers, with no new list read', (
      tester,
    ) async {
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
      String? random() => _unreadOf(tester, _random);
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
      // A muted channel is read from the writer, an unmuted one is not.
      expect(_gainReads(app.relay), muted ? isNotEmpty : isEmpty);
      expect(listReads(), reads);
      await app.quit();
    });
  }
}

String _bulkGroup(int i) =>
    '77777777-7777-4777-8777-${i.toRadixString(16).padLeft(12, '0')}';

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

/// A reader who has unfollowed the threads rooted at [roots].
class _Unfollowed extends ThreadFollowsNotifier {
  _Unfollowed(this.roots);
  final Set<String> roots;

  @override
  ThreadFollowsState build() =>
      ThreadFollowsState(unfollowedRootIds: roots, incomplete: false);
}
