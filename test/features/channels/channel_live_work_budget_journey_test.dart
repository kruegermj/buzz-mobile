import 'dart:convert';

import 'package:buzz/app.dart';
import 'package:buzz/features/activity/activity_provider.dart'
    show activityProvider, groupMentionsRecoveryInterval;
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/features/channels/channel_messages_provider.dart';
import 'package:buzz/features/channels/message_content.dart';
import 'package:buzz/features/channels/message_content/linked_message_author.dart';
import 'package:buzz/features/channels/channel_timeline_projection.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/compose_bar.dart';
import 'package:buzz/features/channels/text_outbox_provider.dart';
import 'package:buzz/features/channels/text_outbox_rows.dart';
import 'package:buzz/features/channels/thread_detail_page.dart';
import 'package:buzz/features/channels/thread_replies_provider.dart';
import 'package:buzz/features/channels/timeline_message.dart';
import 'package:buzz/features/home/catch_up_feed.dart';
import 'package:buzz/shared/identity_names/identity_names.dart';
import 'package:buzz/shared/identity_names/identity_names_provider.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:buzz/shared/relay/relay_author_provider.dart';

import '../../helpers/fake_relay.dart';
import '../../helpers/relay_document.dart';
import '../../journeys/app_journey.dart';

const _channelId = '11111111-2222-4333-8444-555555555555';
const _otherChannelId = '22222222-3333-4444-8555-666666666666';

final _channel = Channel(
  id: _channelId,
  name: 'general',
  channelType: 'stream',
  visibility: 'open',
  description: 'General discussion',
  createdBy: 'abc123',
  createdAt: DateTime(2025),
  memberCount: 5,
  isMember: true,
);

typedef _BurstCase = ({
  String name,
  List<NostrEvent> Function() buildEvents,
  int maxTimelinePublishes,
  int minChannelsPublishes,
  int? maxChannelsPublishes,
  int maxComposeBuilds,
  bool expectUnchangedTimelineIdentity,
  bool expectUntouchedRowReuse,
  void Function(WidgetTester tester)? verifyVisible,
});

void main() {
  testWidgets('group mentions: live messages cost nothing, and a join or leave '
      'costs one channel list read', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    const general = '11111111-1111-4111-8111-111111111111';
    const eng = '22222222-2222-4222-8222-222222222222';
    final joined = [
      for (var i = 0; i < 5; i++) '3333333$i-3333-4333-8333-333333333333',
    ];
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    NostrEvent metadata(FakeRelay relay, String id) => relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: clock - 100,
      tags: [
        ['d', id],
        ['name', 'g${id.substring(7, 8)}'],
        ['t', 'group'],
        ['t', 'mentionable'],
        ['handle', 'g${id.substring(7, 8)}'],
        ['mentionable'],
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
    // Replaces [id]'s roster, as the relay does when its members change.
    void setRoster(FakeRelay relay, String id, List<String> members) {
      relay.stored.removeWhere(
        (event) => event.kind == 39002 && event.getTagValue('d') == id,
      );
      relay.seed([
        relay.sign(
          kind: 39002,
          author: relayKeys,
          createdAt: ++clock,
          tags: [
            ['d', id],
            ['t', 'group'],
            for (final member in members) ['p', member],
          ],
        ),
      ]);
    }

    final app = await AppJourney.start(
      tester,
      channels: {general: 'general'},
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
          metadata(app.relay, eng),
          for (final id in joined) metadata(app.relay, id),
          notice(
            app.relay,
            eng,
            EventKind.memberAddedNotification,
            at: clock - 500,
          ),
        ]);
        setRoster(app.relay, eng, [app.relay.pubkey]);
        for (final id in joined) {
          setRoster(app.relay, id, [avery.public]);
        }
      },
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 12));

    Iterable<Map<dynamic, dynamic>> queries() => [
      for (final query in app.relay.queries) ...query,
    ];
    Iterable<Map<dynamic, dynamic>> filters() => [
      for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
    ];
    bool has(Map<dynamic, dynamic> filter, String key, Object value) =>
        (filter[key] as List?)?.contains(value) ?? false;
    // The channel list's own roster read, and its parallel read of the
    // groups, which opts in with the group type.
    int listReads() => queries()
        .where((f) => has(f, 'kinds', 39002) && f['#p'] != null)
        .where((f) => f['#t'] == null)
        .length;
    int groupRosterReads() => queries()
        .where((f) => has(f, 'kinds', 39002) && has(f, '#t', 'group'))
        .length;
    // A group's metadata is read by REQ from a replica, and by query from the
    // writer after a notice.
    bool readsMetadata(Map<dynamic, dynamic> f) =>
        has(f, 'kinds', 39000) &&
        f['#d'] != null &&
        has(f, 'authors', relayKeys.public);
    int metadataReads() =>
        filters().where(readsMetadata).length +
        queries().where(readsMetadata).length;
    // Roster reads from the writer (the metadata read after a notice is strong
    // too).
    int strongReads() => queries()
        .where((f) => f['consistency'] == 'strong' && !has(f, 'kinds', 39000))
        .length;
    // History reads of the viewer's join and leave notices, from the writer
    // pool (one query per kind, counted by the join kind's first page): the
    // live notice subscription asks for none (`limit: 0`).
    int joinTimeReads() => queries()
        .where(
          (f) =>
              has(f, 'kinds', EventKind.memberAddedNotification) &&
              has(f, '#t', 'group') &&
              f['consistency'] == 'strong' &&
              f['until'] == null,
        )
        .length;
    bool editsOf(Map<dynamic, dynamic> f) =>
        (f['kinds'] as List?)?.length == 1 &&
        has(f, 'kinds', EventKind.nip29EditMetadata);
    int editSubscriptions() => app.relay.reqs
        .where((req) => req.skip(2).whereType<Map>().any(editsOf))
        .length;
    int openEditSubscriptions() =>
        app.relay.liveFilters.where((filters) => filters.any(editsOf)).length;
    // The writer pool reads nothing but rosters after a notice and the join
    // times: every other read goes to a replica.
    int strongRosterReads() => queries()
        .where((f) => has(f, 'kinds', 39002) && f['consistency'] == 'strong')
        .length;
    int strongNoticeReads() => queries()
        .where(
          (f) =>
              (has(f, 'kinds', EventKind.memberAddedNotification) ||
                  has(f, 'kinds', EventKind.memberRemovedNotification)) &&
              f['consistency'] == 'strong',
        )
        .length;
    void expectOnlyRostersAndNoticesAreStrong() =>
        expect(strongReads(), strongRosterReads() + strongNoticeReads());
    // A roster read is a page and the empty page after it: two queries.
    const read = 2;
    // A cold start on a relay with the flag reads the channel list once, and
    // the groups beside it, once: the group notices open from the start of
    // that read, so a change between the two is replayed by the subscription
    // and no second read is needed.
    expect(listReads(), read);
    expect(groupRosterReads(), read);
    expect(metadataReads(), 1);
    // The rosters come from a replica; only the join times, which say what a
    // roster cannot, come from the writer, once. The groups' edits are
    // followed by one subscription.
    expect(joinTimeReads(), 1);
    expect(strongRosterReads(), 0);
    expectOnlyRostersAndNoticesAreStrong();
    expect(openEditSubscriptions(), 1);
    final atStart = (
      list: listReads(),
      rosters: groupRosterReads(),
      edits: editSubscriptions(),
    );

    // A burst of live group mentions: no group work at all.
    for (var i = 0; i < 20; i++) {
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng update $i',
          createdAt: ++clock,
          author: avery,
          tags: [
            ['h', general],
            ['g', eng],
          ],
        ),
      );
    }
    await app.settle(const Duration(seconds: 12));
    expect(listReads(), atStart.list);
    expect(groupRosterReads(), atStart.rosters);
    expect(metadataReads(), 1);
    expect(joinTimeReads(), 1);
    expect(editSubscriptions(), atStart.edits);

    // Five groups joined and left one after another: each notice costs one
    // group read (a roster read from the writer, which a replica may not
    // have caught up with, one metadata read and one read of join times) and
    // no channel list read. No subscription outlives the membership: the edit
    // follow is one subscription, replaced as the set of ids changes.
    var notices = 0;
    for (final id in joined) {
      setRoster(app.relay, id, [app.relay.pubkey, avery.public]);
      app.relay.deliver(
        notice(app.relay, id, EventKind.memberAddedNotification),
      );
      notices++;
      await app.settle(const Duration(seconds: 12));
      expect(openEditSubscriptions(), 1);
      setRoster(app.relay, id, [avery.public]);
      app.relay.deliver(
        notice(app.relay, id, EventKind.memberRemovedNotification),
      );
      notices++;
      await app.settle(const Duration(seconds: 12));
      expect(openEditSubscriptions(), 1);
    }
    expect(listReads(), atStart.list);
    expect(groupRosterReads(), atStart.rosters + notices * read);
    expect(joinTimeReads(), 1 + notices);
    expect(strongRosterReads(), notices * read);
    expectOnlyRostersAndNoticesAreStrong();
    expect(metadataReads(), 1 + notices);
    // Every edit subscription that is not the open one was closed.
    final editReqIds = [
      for (final req in app.relay.reqs)
        if (req.skip(2).whereType<Map>().any(editsOf)) req[1] as String,
    ];
    expect(
      editReqIds.where((id) => !app.relay.closes.contains(id)),
      hasLength(1),
    );
    // A resume reads the list again with no notice: the groups are read with
    // it, from a replica, and their join times are not: the groups are the
    // same.
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle();
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await app.settle(const Duration(seconds: 12));
    expect(listReads(), atStart.list + read);
    expect(groupRosterReads(), atStart.rosters + (notices + 1) * read);
    expect(metadataReads(), 1 + notices + 1);
    expect(joinTimeReads(), 1 + notices);
    expect(strongRosterReads(), notices * read);
    expectOnlyRostersAndNoticesAreStrong();
    expect(openEditSubscriptions(), 1);

    // A reconnect, with the phone in a group, reads the list once and the
    // groups with it, the roster from a replica: a notice proves the writer
    // has something a replica may not, a reconnect proves nothing of the
    // kind. The notices so far are old by now: the notices are asked for only
    // from when they were last live, so a leave and a rejoin in the gap come
    // back as notices, which read the join times (see the journeys). With
    // none, the join times stand.
    app.relay.stored.removeWhere(
      (event) =>
          event.kind == EventKind.memberAddedNotification ||
          event.kind == EventKind.memberRemovedNotification,
    );
    final before = (
      lists: listReads(),
      rosters: groupRosterReads(),
      times: joinTimeReads(),
      metadata: metadataReads(),
      strongRosters: strongRosterReads(),
    );
    app.relay.drop();
    await app.settle(const Duration(seconds: 12));
    expect(listReads() - before.lists, read);
    expect(groupRosterReads() - before.rosters, read);
    expect(metadataReads() - before.metadata, 1);
    expect(joinTimeReads() - before.times, 0);
    expect(strongRosterReads() - before.strongRosters, 0);
    expectOnlyRostersAndNoticesAreStrong();
    expect(openEditSubscriptions(), 1);
    final afterReconnect = (
      rosters: groupRosterReads(),
      times: joinTimeReads(),
      metadata: metadataReads(),
    );

    // Nothing runs on a timer: a long quiet stretch adds no group read.
    await app.settle(const Duration(minutes: 11));
    expect(groupRosterReads(), afterReconnect.rosters);
    expect(metadataReads(), afterReconnect.metadata);
    expect(joinTimeReads(), afterReconnect.times);

    // Leaving the last group: the notice reads the (now empty) roster from
    // the writer, and with no group there is no metadata and no join time to
    // read.
    setRoster(app.relay, eng, [avery.public]);
    final listsBeforeLeave = listReads();
    final metadataBeforeLeave = metadataReads();
    final timesBeforeLeave = joinTimeReads();
    final strongRostersBeforeLeave = strongRosterReads();
    app.relay.deliver(
      notice(app.relay, eng, EventKind.memberRemovedNotification),
    );
    await app.settle(const Duration(seconds: 12));
    expect(listReads(), listsBeforeLeave);
    expect(metadataReads(), metadataBeforeLeave);
    expect(joinTimeReads(), timesBeforeLeave);
    // The empty roster is one empty page.
    expect(strongRosterReads() - strongRostersBeforeLeave, 1);
    await app.quit();
  });

  // What a gained group costs the writer: one filter for each muted channel
  // (or one whose catch-up could not cover it) that the fresh membership list
  // confirms, in as few requests as the relay allows, and nothing for a launch
  // whose groups are those saved, however many channels the saved list holds.
  testWidgets('group mentions: a gain costs the writer one filter per muted '
      'channel the fresh list confirms, and nothing is read otherwise', (
    tester,
  ) async {
    String channelId(int i) =>
        '00000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}';
    const eng = '22222222-2222-4222-8222-222222222222';
    const ops = '88888888-8888-4888-8888-888888888888';
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final channels = {
      for (var i = 1; i <= 130; i++)
        channelId(i): 'c${i.toString().padLeft(3, '0')}',
    };
    final ids = channels.keys.toList();
    void setRoster(FakeRelay relay, String id, List<String> members) {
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

    final app = await AppJourney.start(
      tester,
      channels: channels,
      overrides: [
        channelMutesProvider.overrideWith(() => _Muted(ids.toSet())),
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
        for (final (id, handle) in [(eng, 'eng'), (ops, 'ops')]) {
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
        setRoster(app.relay, eng, [app.relay.pubkey, avery.public]);
        setRoster(app.relay, ops, [avery.public]);
      },
    );
    await app.openTab('Messages');
    await app.settle(const Duration(seconds: 12));
    await app.quit();

    // The writer's reads for the posts that name a gained group (a request is
    // a run of channel filters), by a launch, read before it is closed.
    Future<List<List<Map<dynamic, dynamic>>>> relaunch({
      bool slowList = false,
    }) async {
      // With [slowList] the groups install before the channel list lands.
      final list = slowList
          ? app.relay.delayQuery(
              (f) =>
                  (f['kinds'] as List?)?.contains(39002) == true &&
                  f['#p'] != null &&
                  f['#t'] == null,
            )
          : null;
      await app.launch();
      await app.openTab('Messages');
      await app.settle(Duration(seconds: slowList ? 2 : 12));
      if (list != null) {
        list.complete();
        await app.settle(const Duration(seconds: 12));
      }
      final requests = [
        for (final query in app.relay.queries)
          if (query.any(
            (f) =>
                f['#g'] != null &&
                f['#h'] != null &&
                f['consistency'] == 'strong',
          ))
            query,
      ];
      await app.quit();
      return requests;
    }

    // Unchanged groups: saved with the list, read again, no gain.
    expect(await relaunch(), isEmpty);

    // While the app is closed it leaves 128 channels and joins ops.
    for (final id in ids.sublist(2)) {
      app.relay.stored.removeWhere(
        (event) => event.kind == 39002 && event.getTagValue('d') == id,
      );
    }
    setRoster(app.relay, ops, [app.relay.pubkey, avery.public]);
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.memberAddedNotification,
        createdAt: at,
        author: relayKeys,
        tags: [
          ['p', app.relay.pubkey],
          ['h', ops],
          ['t', 'group'],
        ],
      ),
    ]);
    // One request, one filter for each of the two channels it is still in.
    final requests = await relaunch(slowList: true);
    expect(requests, hasLength(1));
    expect(
      {for (final f in requests.single) ...(f['#h'] as List)},
      {ids[0], ids[1]},
    );
    expect(requests.single, hasLength(2));

    // The groups are saved now: the same launch again reads nothing more.
    expect(await relaunch(), isEmpty);
  });

  // NIP-LM's periodic read: while a marked group REQ is open, Activity reads
  // its feed once per interval, and only then.
  for (final (live, refused) in [(true, false), (false, false), (true, true)]) {
    testWidgets(
      'group mentions: quiet time costs ${live ? 'one feed read per '
                'interval while the relay follows groups live${refused ? ', its REQ refused' : ''}' : 'no read where it does not'}',
      (tester) async {
        final relayKeys = nostr.Keys.generate();
        const general = '11111111-1111-4111-8111-111111111111';
        const eng = '22222222-2222-4222-8222-222222222222';
        final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final app = await AppJourney.start(
          tester,
          channels: {general: 'general'},
          overrides: [
            relayDocumentOverride(
              () => Future.value(
                RelayInformation(
                  self: relayKeys.public,
                  extensions: {
                    'buzz-mentionable-groups',
                    if (live) 'buzz-live-mentions',
                  },
                  liveMentionsMaxGroups: live ? 32 : null,
                  liveMentionsMaxSubscriptions: live ? 4 : null,
                ),
              ),
            ),
          ],
          beforeLaunch: (app) {
            // Refused for good: the REQ is not opened, nor tried again.
            if (refused) {
              app.relay.refuseReq(
                (f) =>
                    f['#g'] != null &&
                    ((f['#t'] as List?)?.contains('buzz:mentions') ?? false),
                liveMentionNotEnabled,
              );
            }
            app.relay.seed([
              app.relay.sign(
                kind: 39000,
                author: relayKeys,
                createdAt: clock - 100,
                tags: [
                  ['d', eng],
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
                createdAt: clock - 50,
                tags: [
                  ['d', eng],
                  ['t', 'group'],
                  ['p', app.relay.pubkey],
                ],
              ),
            ]);
          },
        );
        await app.openTab('Activity');
        await app.settle(const Duration(seconds: 12));
        // One read of Activity's feed: a batch of queries with the phone's
        // address and its groups'.
        int feedReads() => app.relay.queries
            .where(
              (query) => query.any(
                (f) => f['#g'] != null && f['#t'] == null && f['#p'] == null,
              ),
            )
            .length;
        bool open(Map<dynamic, dynamic> f) =>
            (f['#t'] as List?)?.contains('buzz:mentions') ?? false;
        expect(
          app.relay.liveFilters.any((filters) => filters.any(open)),
          live && !refused,
          reason: 'a marked REQ is open only where the relay follows groups',
        );
        final before = feedReads();
        expect(before, greaterThan(0));
        final container = ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        );
        var published = 0;
        final listener = container.listen(
          activityProvider,
          (_, _) => published++,
        );
        addTearDown(listener.close);
        Future<void> interval() => app.settle(
          groupMentionsRecoveryInterval + const Duration(seconds: 10),
        );
        for (var i = 0; i < 3; i++) {
          await interval();
        }
        expect(feedReads() - before, live ? 3 : 0);
        // The feed did not change, so nothing was published.
        expect(published, 0);
        // A mention the relay never delivered is found by the next read, and
        // published once.
        app.relay.seed([
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: '@eng missed in flight',
            createdAt: clock + 10,
            author: nostr.Keys.generate(),
            tags: [
              ['h', '66666666-6666-4666-8666-666666666666'],
              ['g', eng],
            ],
          ),
        ]);
        await interval();
        await app.tapText('All Activity');
        expect(app.sees('missed in flight'), live);
        expect(published, live ? 1 : 0);
        await app.quit();
      },
    );
  }

  testWidgets(
    'loaded links and batched misses keep their bylines across scroll and reconnect',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final relay = FakeRelay();
      final alice = nostr.Keys('a' * 64);
      NostrEvent message(String channel, String content) => relay.sign(
        kind: EventKind.streamMessage,
        content: content,
        author: alice,
        tags: [
          ['h', channel],
        ],
      );
      final loaded = message(_channelId, 'already loaded');
      final first = message(_otherChannelId, 'first');
      final second = message(_otherChannelId, 'second');
      relay.seed([loaded, first, second]);
      final retries = _AuthorRetries(
        linkedMessageAuthorProvider((
          channelId: _otherChannelId,
          messageId: first.id,
        )),
      );
      final visible = ValueNotifier(false);
      addTearDown(visible.dispose);
      String url(NostrEvent event) =>
          'buzz://message?channel=${event.channelId}&id=${event.id}';
      await tester.pumpWidget(
        ProviderScope(
          observers: [retries],
          overrides: [
            ...relay.overrides,
            channelsProvider.overrideWith(() => _LinkChannels()),
            identityNameSourcesProvider.overrideWithValue(
              IdentityNameSources(verifiedNames: {alice.public: 'Alex'}),
            ),
            appLifecycleProvider.overrideWith(_Resumed.new),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: visible,
                builder: (_, show, _) => show
                    ? Column(
                        children: [
                          MessageContent(content: url(loaded)),
                          MessageContent(content: url(first)),
                          MessageContent(
                            content: '${url(first)} and ${url(second)}',
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold)),
      );
      final timeline = channelMessagesProvider(_channelId);
      final sub = container.listen(timeline, (_, _) {});
      addTearDown(sub.close);
      await tester.pumpAndSettle();
      expect(
        container.read(timeline).requireValue.map((e) => e.id),
        contains(loaded.id),
      );
      // Queue the visible links behind an outstanding read, then rename
      // their channel while their own author requests are still pending.
      final held = relay.holdQuery();
      final blocker = container.listen(
        linkedMessageAuthorProvider((
          channelId: _otherChannelId,
          messageId: 'ef' * 32,
        )),
        (_, _) {},
      );
      addTearDown(blocker.close);
      await tester.pump();
      final queryOffset = relay.queries.length;
      final reqOffset = relay.reqs.length;
      visible.value = true;
      await tester.pumpAndSettle();
      expect(find.text('#random'), findsNWidgets(3));
      final beforeRename = retries.disposals;
      (container.read(channelsProvider.notifier) as _LinkChannels).rename();
      await tester.pumpAndSettle();
      expect(find.text('#renamed'), findsNWidgets(3));
      expect(
        relay.queries
            .skip(queryOffset)
            .expand((batch) => batch)
            .where((filter) => filter.containsKey('ids')),
        isEmpty,
      );
      held.complete();
      // A retry that withdraws its own request never resolves. Give the
      // real resolver a bounded number of frames to publish both authors.
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump();
      }
      void expectBylines() {
        expect(
          find.semantics.byLabel('Open message: Alex in #general'),
          findsOne,
        );
        expect(
          find.semantics.byLabel('Open message: Alex in #renamed'),
          findsNWidgets(3),
        );
      }

      expectBylines();
      expect(retries.disposals - beforeRename, lessThanOrEqualTo(3));
      visible.value = false;
      await tester.pumpAndSettle();
      visible.value = true;
      await tester.pumpAndSettle();
      expectBylines();
      relay.drop();
      await tester.pump();
      expectBylines();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expectBylines();

      final filters = [
        ...relay.queries.skip(queryOffset).expand((batch) => batch),
        ...relay.reqs
            .skip(reqOffset)
            .expand((req) => req.skip(2).cast<Map<String, dynamic>>()),
      ];
      final targetReads = filters.where((filter) {
        final ids = filter['ids'] as List?;
        return ids != null &&
            ids.any({loaded.id, first.id, second.id}.contains);
      });
      expect(targetReads, hasLength(1));
      expect(targetReads.single['ids'], unorderedEquals([first.id, second.id]));
      expect(
        filters.where(
          (filter) =>
              ((filter['kinds'] as List?)?.contains(39002) ?? false) &&
              ((filter['#d'] as List?)?.contains(_otherChannelId) ?? false),
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'slow link reads discard offscreen work and yield to sends after a refusal',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final relay = FakeRelay();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...relay.overrides,
            appLifecycleProvider.overrideWith(_Resumed.new),
          ],
          child: const SizedBox(),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SizedBox)),
      );
      container.read(relaySessionProvider);
      await tester.pumpAndSettle();
      String id(int n) => n.toRadixString(16).padLeft(64, '0');
      // Each provider subscription is shared by all mounted links to its target.
      // Closing it is the last occurrence leaving the viewport.
      ProviderSubscription<AsyncValue<String?>> mount(int n) =>
          container.listen(
            linkedMessageAuthorProvider((
              channelId: _otherChannelId,
              messageId: id(n),
            )),
            (_, _) {},
          );
      List<List<dynamic>> readIds() => [
        for (final batch in relay.queries)
          for (final filter in batch)
            if (filter['ids'] case final List ids) ids,
      ];

      final slow = relay.holdQuery();
      final first = mount(0);
      await tester.pump();
      expect(readIds(), [
        [id(0)],
      ]);
      final queued = {for (var n = 1; n <= 90; n++) n: mount(n)};
      final duplicate = mount(88);
      queued[88]!.close();
      first.close();
      for (var n = 20; n <= 80; n++) {
        queued[n]!.close();
      }
      // The last link can leave and return in the same frame, before its
      // provider disposes. Retry the withdrawn target exactly once.
      final event = relay.sign(
        kind: EventKind.streamMessage,
        tags: [
          ['h', _otherChannelId],
        ],
      );
      relay.seed([event]);
      final target = linkedMessageAuthorProvider((
        channelId: _otherChannelId,
        messageId: event.id,
      ));
      container.listen(target, (_, _) {}).close();
      final resumed = container.listen(target, (_, _) {});
      // A link that leaves again before that retry runs stays withdrawn.
      mount(92).close();
      mount(92).close();
      await tester.pump();
      slow.complete();
      await tester.pumpAndSettle();
      // IDs 1–19 are still mounted, but a saturated queue preferred the newest
      // viewport. IDs 20–80 left before the outstanding read finished.
      expect(readIds(), [
        [id(0)],
        [for (var n = 81; n <= 90; n++) id(n), event.id],
      ]);
      expect(resumed.read().requireValue, event.pubkey);
      resumed.close();
      duplicate.close();
      for (final sub in queued.values) {
        sub.close();
      }

      final refused = relay.holdQuery();
      relay.failQuery(
        (filter) => (filter['ids'] as List?)?.contains(id(100)) == true,
        body: '{"error":"rate-limited: retry in 2s"}',
      );
      final limited = mount(100);
      await tester.pump();
      final waiting = mount(101);
      refused.complete();
      await tester.pumpAndSettle();
      final another = mount(102);
      await tester.pumpAndSettle();
      expect(readIds().skip(2), [
        [id(100)],
      ]);
      final message = relay.sign(
        kind: EventKind.streamMessage,
        content: 'hello',
        tags: [
          ['h', _channelId],
        ],
      );
      final send = relay.session.publish(message);
      await tester.pump();
      expect(relay.published.any((event) => event.id == message.id), isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect((await send).id, message.id);
      expect(readIds().skip(2), [
        [id(100)],
      ]);
      limited.close();
      waiting.close();
      another.close();
    },
  );

  testWidgets('live burst work budgets hold across messages, replies/summaries, '
      'reactions, edits, deletes, and duplicates', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final relay = FakeRelay();
    final alice = nostr.Keys('a' * 64);
    final bob = nostr.Keys('b' * 64);
    const baseTime = 1700000000;

    NostrEvent post(
      String text,
      int createdAt, {
      String channelId = _channelId,
      nostr.Keys? author,
      List<List<String>> extraTags = const [],
    }) => relay.sign(
      kind: EventKind.streamMessageV2,
      content: text,
      createdAt: createdAt,
      author: author ?? alice,
      tags: [
        ['h', channelId],
        ...extraTags,
      ],
    );

    NostrEvent summary({
      required String rootId,
      required int count,
      required int createdAt,
    }) => NostrEvent(
      id: 'summary-$rootId-$count-$createdAt',
      pubkey: 'relay',
      createdAt: createdAt,
      kind: EventKind.channelThreadSummary,
      tags: [
        ['h', _channelId],
        ['e', rootId],
      ],
      content: jsonEncode({
        'reply_count': count,
        'descendant_count': count,
        'last_reply_at': createdAt,
        'participants': [bob.public],
      }),
      sig: 'sig',
    );

    final membership = relay.sign(
      kind: 39002,
      createdAt: baseTime,
      tags: [
        ['d', _channelId],
        ['p', relay.pubkey],
        ['p', alice.public],
        ['p', bob.public],
      ],
    );
    NostrEvent streamMetadata(
      String name,
      int createdAt, {
      bool archived = false,
    }) => relay.sign(
      kind: 39000,
      createdAt: createdAt,
      author: alice,
      tags: [
        ['d', _channelId],
        ['name', name],
        ['t', 'stream'],
        ['public'],
        if (archived) ['archived', 'true'],
      ],
    );

    final otherMembership = relay.sign(
      kind: 39002,
      createdAt: baseTime,
      tags: [
        ['d', _otherChannelId],
        ['p', relay.pubkey],
        ['p', alice.public],
      ],
    );
    final otherMetadata = relay.sign(
      kind: 39000,
      createdAt: baseTime,
      tags: [
        ['d', _otherChannelId],
        ['name', 'random'],
        ['t', 'stream'],
        ['public'],
      ],
    );

    final deleteTargets = [
      for (var i = 0; i < 6; i++) post('delete-me-$i', baseTime + 1 + i),
    ];
    final editTarget = post('original body', baseTime + 20, author: alice);
    final untouchedRoot = post('untouched sibling', baseTime + 25, author: bob);
    final threadRoot = post('thread root', baseTime + 30, author: alice);
    final initialSummary = summary(
      rootId: threadRoot.id,
      count: 1,
      createdAt: baseTime + 31,
    );

    relay.seed([
      membership,
      streamMetadata('general', baseTime),
      otherMembership,
      otherMetadata,
      ...deleteTargets,
      editTarget,
      untouchedRoot,
      threadRoot,
      initialSummary,
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_Resumed.new),
          textOutboxSupportedProvider.overrideWithValue(true),
          textOutboxScopeProvider.overrideWithValue((
            communityId: 'test-community',
            pubkey: relay.pubkey,
          )),
          textOutboxDirectoryProvider.overrideWith((_) async => null),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ChannelDetailPage(channel: _channel),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('thread root'), findsOneWidget);
    expect(find.text('1 reply'), findsOneWidget);
    expect(find.text('untouched sibling'), findsOneWidget);
    expect(find.byType(TextOutboxRows), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChannelDetailPage)),
    );
    // Ensure channelsProvider is settled and both live subscriptions are open.
    await container.read(channelsProvider.future);
    await container.read(channelsProvider.notifier).waitForUnreadCatchUp();
    await tester.pumpAndSettle();

    // Derive live burst timestamps strictly from established REQ `since`
    // values (no wall-clock reads) and verify both expected live subscriptions
    // are active before any burst runs.
    final liveFilters = relay.reqs
        .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
        .where((filter) => filter['since'] is int)
        .toList();
    bool coversChannel(Map<String, dynamic> filter, String channelId) {
      final channels = filter['#h'];
      return channels is List && channels.contains(channelId);
    }

    expect(
      liveFilters.where((filter) => coversChannel(filter, _channelId)),
      isNotEmpty,
      reason: 'active channel live REQ must be established before bursts',
    );
    expect(
      liveFilters.where((filter) => coversChannel(filter, _otherChannelId)),
      isNotEmpty,
      reason: 'other-channel live REQ must be established before bursts',
    );
    var liveTs =
        liveFilters
            .map((filter) => filter['since'] as int)
            .reduce((maxTs, ts) => ts > maxTs ? ts : maxTs) +
        10;

    var openerDeletionChanges = 0;
    final openerDeletion = container.listen(
      catchUpParentDeletedProvider((
        channelId: _channelId,
        messageId: 'untouched-opener',
      )),
      (_, _) => openerDeletionChanges++,
    );
    addTearDown(openerDeletion.close);
    var previewIndexBuilds = 0;
    final preview = container.listen(
      channelThreadPreviewSnapshotProvider(_channelId),
      (_, _) => previewIndexBuilds++,
    );
    addTearDown(preview.close);
    var timelinePublishes = 0;
    var channelsPublishes = 0;
    var composeBuilds = 0;
    var headerBuilds = 0;
    var messageListBuilds = 0;
    var channelPageBuilds = 0;
    var timelineBuilds = 0;

    final timelineSub = container.listen(
      channelMessagesProvider(_channelId),
      (_, _) => timelinePublishes++,
    );
    final channelsSub = container.listen(
      channelsProvider,
      (_, _) => channelsPublishes++,
    );
    addTearDown(() {
      timelineSub.close();
      channelsSub.close();
    });

    final previousRebuildHook = debugOnRebuildDirtyWidget;
    addTearDown(() => debugOnRebuildDirtyWidget = previousRebuildHook);
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is ComposeBar) {
        composeBuilds++;
      }
      if (element.widget is FrostedAppBar) {
        headerBuilds++;
      }
      if (element.widget.key == const ValueKey('channel-message-list')) {
        messageListBuilds++;
      }
      final widgetType = element.widget.runtimeType.toString();
      if (widgetType == '_ResolvedChannelDetailPage') channelPageBuilds++;
      if (widgetType == '_MessageList') timelineBuilds++;
      previousRebuildHook?.call(element, builtOnce);
    };

    final burstMessages = <NostrEvent>[];
    late int otherLastTs;
    final cases = <_BurstCase>[
      (
        name: 'reactions burst',
        buildEvents: () {
          final events = [
            for (var i = 0; i < 10; i++)
              relay.sign(
                kind: EventKind.reaction,
                content: '+',
                createdAt: liveTs + i,
                author: i.isEven ? alice : bob,
                tags: [
                  ['h', _channelId],
                  ['e', threadRoot.id],
                ],
              ),
          ];
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 1,
        minChannelsPublishes: 0,
        maxChannelsPublishes: 0,
        maxComposeBuilds: 1,
        expectUnchangedTimelineIdentity: false,
        expectUntouchedRowReuse: true,
        verifyVisible: null,
      ),
      (
        name: 'edits burst',
        buildEvents: () {
          final events = [
            for (var i = 0; i < 8; i++)
              relay.sign(
                kind: EventKind.streamMessageEdit,
                content: 'edited-body-$i',
                createdAt: liveTs + i,
                author: alice,
                tags: [
                  ['h', _channelId],
                  ['e', editTarget.id],
                ],
              ),
          ];
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 1,
        minChannelsPublishes: 0,
        maxChannelsPublishes: 0,
        maxComposeBuilds: 2,
        expectUnchangedTimelineIdentity: false,
        expectUntouchedRowReuse: true,
        verifyVisible: (_) {
          expect(find.textContaining('edited-body-7'), findsOneWidget);
        },
      ),
      (
        name: 'replies plus 39005 summaries burst',
        buildEvents: () {
          final events = <NostrEvent>[];
          for (var i = 0; i < 8; i++) {
            final ts = liveTs + i;
            events.add(
              post(
                'thread-reply-$i',
                ts,
                author: bob,
                extraTags: [
                  ['e', threadRoot.id, '', 'root'],
                  ['e', threadRoot.id, '', 'reply'],
                ],
              ),
            );
            events.add(
              summary(rootId: threadRoot.id, count: 2 + i, createdAt: ts),
            );
          }
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 1,
        minChannelsPublishes: 0,
        maxChannelsPublishes: null,
        maxComposeBuilds: 1,
        expectUnchangedTimelineIdentity: false,
        expectUntouchedRowReuse: true,
        verifyVisible: (_) {
          expect(find.text('9 replies'), findsOneWidget);
        },
      ),
      (
        name:
            'summary-only 39005 burst keeps timeline identity and redraws footer',
        buildEvents: () {
          final events = [
            for (var i = 0; i < 5; i++)
              summary(
                rootId: threadRoot.id,
                count: 10 + i,
                createdAt: liveTs + i,
              ),
          ];
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 0,
        minChannelsPublishes: 0,
        maxChannelsPublishes: 0,
        maxComposeBuilds: 1,
        expectUnchangedTimelineIdentity: true,
        expectUntouchedRowReuse: true,
        verifyVisible: (_) {
          expect(find.text('9 replies'), findsNothing);
          expect(find.text('14 replies'), findsOneWidget);
        },
      ),
      (
        name: 'deletes burst',
        buildEvents: () {
          final events = [
            for (var i = 0; i < deleteTargets.length; i++)
              relay.sign(
                kind: EventKind.deletion,
                content: '',
                createdAt: liveTs + i,
                author: alice,
                tags: [
                  ['h', _channelId],
                  ['e', deleteTargets[i].id],
                ],
              ),
          ];
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 1,
        minChannelsPublishes: 0,
        maxChannelsPublishes: null,
        maxComposeBuilds: 1,
        expectUnchangedTimelineIdentity: false,
        expectUntouchedRowReuse: true,
        verifyVisible: (_) {
          for (final target in deleteTargets) {
            expect(find.text(target.content), findsNothing);
          }
        },
      ),
      (
        name: 'messages burst from another user',
        buildEvents: () {
          burstMessages
            ..clear()
            ..addAll([
              for (var i = 0; i < 12; i++)
                post('live-msg-$i', liveTs + i, author: alice),
            ]);
          liveTs += 20;
          return burstMessages;
        },
        maxTimelinePublishes: 1,
        minChannelsPublishes: 1,
        maxChannelsPublishes: null,
        maxComposeBuilds: 1,
        expectUnchangedTimelineIdentity: false,
        expectUntouchedRowReuse: true,
        verifyVisible: (_) {
          expect(find.text('live-msg-11'), findsOneWidget);
          expect(
            (headerBuilds, composeBuilds, messageListBuilds),
            (0, 0, 1),
            reason: 'a live flush builds the list once with no chrome builds',
          );
        },
      ),
      (
        name: 'messages burst in another channel does not rebuild composer',
        buildEvents: () {
          final events = [
            for (var i = 0; i < 8; i++)
              post(
                'other-channel-msg-$i',
                liveTs + i,
                channelId: _otherChannelId,
                author: alice,
              ),
          ];
          otherLastTs = liveTs + 7;
          liveTs += 20;
          return events;
        },
        maxTimelinePublishes: 0,
        minChannelsPublishes: 1,
        maxChannelsPublishes: null,
        maxComposeBuilds: 0,
        expectUnchangedTimelineIdentity: true,
        expectUntouchedRowReuse: false,
        verifyVisible: (_) {
          final otherChannel = container
              .read(channelsProvider)
              .value!
              .firstWhere((channel) => channel.id == _otherChannelId);
          expect(
            otherChannel.lastMessageAt,
            DateTime.fromMillisecondsSinceEpoch(
              otherLastTs * 1000,
              isUtc: true,
            ),
            reason:
                'other-channel burst must advance lastMessageAt before '
                'asserting zero composer rebuilds',
          );
          expect(
            container
                .read(channelsProvider.notifier)
                .activityFor(_otherChannelId)
                .at,
            isNotNull,
            reason:
                'other-channel burst must advance channel activity before '
                'asserting zero composer rebuilds',
          );
        },
      ),
      (
        name: 'duplicate message re-delivery burst',
        buildEvents: () => List<NostrEvent>.of(burstMessages.take(8)),
        maxTimelinePublishes: 0,
        minChannelsPublishes: 0,
        maxChannelsPublishes: 0,
        maxComposeBuilds: 0,
        expectUnchangedTimelineIdentity: true,
        expectUntouchedRowReuse: false,
        verifyVisible: null,
      ),
    ];

    final projectionProvider = channelTimelineProjectionProvider((
      channelId: _channelId,
      personal: false,
      allowPreview: false,
    ));
    final untouchedKey = ValueKey('channel-message-send-${untouchedRoot.id}');

    for (final scenario in cases) {
      // Settle any pending reading-dwell timers from the prior scenario
      // before resetting counters for this burst.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      final eventsBefore = container
          .read(channelMessagesProvider(_channelId))
          .value!;
      final projectionEventsBefore = container
          .read(projectionProvider)
          .messages
          .value;
      final untouchedWidgetBefore = scenario.expectUntouchedRowReuse
          ? tester.widget(find.byKey(untouchedKey))
          : null;

      openerDeletionChanges = 0;
      previewIndexBuilds = 0;
      timelinePublishes = 0;
      channelsPublishes = 0;
      composeBuilds = 0;
      headerBuilds = 0;
      messageListBuilds = 0;

      for (final event in scenario.buildEvents()) {
        relay.deliver(event);
      }
      // Drive the real 16ms RelaySessionNotifier buffer flush explicitly,
      // then pump microtasks and frames deterministically.
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();
      await tester.pump();

      expect(
        timelinePublishes,
        lessThanOrEqualTo(scenario.maxTimelinePublishes),
        reason: '${scenario.name}: timeline publishes per flush',
      );
      expect(
        openerDeletionChanges,
        0,
        reason: 'Unrelated bursts preserve the opener state',
      );
      expect(
        previewIndexBuilds,
        lessThanOrEqualTo(scenario.maxTimelinePublishes),
        reason: '${scenario.name}: preview index rebuilds per flush',
      );
      expect(
        preview.read().events.keys,
        orderedEquals(
          container
              .read(channelMessagesProvider(_channelId))
              .value!
              .map((e) => e.id),
        ),
        reason: '${scenario.name}: preview indexes the published timeline',
      );
      if (scenario.minChannelsPublishes > 0) {
        expect(
          channelsPublishes,
          greaterThanOrEqualTo(scenario.minChannelsPublishes),
          reason: '${scenario.name}: channelsProvider must observe delivery',
        );
      }
      if (scenario.maxChannelsPublishes != null) {
        expect(
          channelsPublishes,
          lessThanOrEqualTo(scenario.maxChannelsPublishes!),
          reason: '${scenario.name}: channelsProvider publishes',
        );
      }
      expect(
        composeBuilds,
        lessThanOrEqualTo(scenario.maxComposeBuilds),
        reason: '${scenario.name}: ComposeBar rebuilds',
      );
      if (scenario.expectUnchangedTimelineIdentity) {
        expect(
          identical(
            container.read(channelMessagesProvider(_channelId)).value,
            eventsBefore,
          ),
          isTrue,
          reason: '${scenario.name}: channelMessagesProvider list identity',
        );
        expect(
          identical(
            container.read(projectionProvider).messages.value,
            projectionEventsBefore,
          ),
          isTrue,
          reason: '${scenario.name}: projection events identity',
        );
      }
      if (scenario.expectUntouchedRowReuse) {
        expect(
          identical(
            tester.widget(find.byKey(untouchedKey)),
            untouchedWidgetBefore,
          ),
          isTrue,
          reason: '${scenario.name}: untouched row widget reuse',
        );
      }
      scenario.verifyVisible?.call(tester);
    }

    // A published read timestamp does not dirty the conversation layout.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    headerBuilds = composeBuilds = messageListBuilds = 0;
    final readAt = container
        .read(readStateProvider)
        .effectiveTimestamp(_channelId);
    final nextReadAt = (readAt ?? liveTs) + 1;
    container
        .read(readStateProvider.notifier)
        .markContextRead(_channelId, nextReadAt);
    await tester.pump();
    expect(
      container.read(readStateProvider).effectiveTimestamp(_channelId),
      nextReadAt,
    );
    expect(
      (headerBuilds, composeBuilds, messageListBuilds),
      (0, 0, 0),
      reason: 'an ordinary channel read advances without rebuilding the page',
    );

    // Composer growth rebuilds must not recompute main timeline entries or
    // membership grouping.
    var mainEntryBuilds = 0;
    var membershipGroupBuilds = 0;
    final prevEntriesHook = debugOnBuildMainTimelineEntries;
    final prevGroupHook = debugOnGroupMembershipEntries;
    addTearDown(() {
      debugOnBuildMainTimelineEntries = prevEntriesHook;
      debugOnGroupMembershipEntries = prevGroupHook;
    });
    debugOnBuildMainTimelineEntries = () {
      mainEntryBuilds++;
      prevEntriesHook?.call();
    };
    debugOnGroupMembershipEntries = () {
      membershipGroupBuilds++;
      prevGroupHook?.call();
    };

    await tester.tap(find.text('Message'));
    await tester.pumpAndSettle();
    final editor = find.byType(TextField);
    await tester.enterText(editor, 'one');
    await tester.pumpAndSettle();
    double bottomPadding() => tester
        .widget<ScrollablePositionedList>(
          find.byKey(const ValueKey('channel-message-list')),
        )
        .padding!
        .bottom;
    final initialBottomPadding = bottomPadding();
    channelPageBuilds = timelineBuilds = 0;
    await tester.enterText(editor, 'one\ntwo\nthree\nfour');
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(bottomPadding(), greaterThan(initialBottomPadding));
    expect(
      (channelPageBuilds, timelineBuilds),
      (0, 0),
      reason: 'composer growth must leave the channel page and timeline clean',
    );
    expect(
      mainEntryBuilds,
      0,
      reason: 'composer growth must not re-run buildMainTimelineEntries',
    );
    expect(
      membershipGroupBuilds,
      0,
      reason: 'composer growth must not re-run groupMembershipTimelineEntries',
    );

    // Tapping a cached row's thread footer reads the latest timeline snapshot
    // at tap time and opens the thread; live replies then fold directly into
    // the open thread with zero additional relay queries and one publication
    // per burst (zero for a replay).
    await tester.tap(find.text('14 replies'));
    await tester.pumpAndSettle();
    expect(find.byType(ThreadDetailPage), findsOneWidget);

    final threadArgs = ThreadRepliesArgs(
      channelId: _channelId,
      rootId: threadRoot.id,
    );
    var liveReplyPublications = 0;
    final liveReplySub = container.listen(
      threadLiveRepliesProvider(threadArgs),
      (_, _) => liveReplyPublications++,
    );
    addTearDown(liveReplySub.close);

    final queriesBeforeOpenThreadBurst = relay.queries.length;
    final reqsBeforeOpenThreadBurst = relay.reqs.length;
    final openThreadBurstReplies = [
      for (var i = 0; i < 6; i++)
        post(
          'open-thread-reply-$i',
          liveTs + i,
          author: bob,
          extraTags: [
            ['e', threadRoot.id, '', 'root'],
            ['e', threadRoot.id, '', 'reply'],
          ],
        ),
    ];
    for (final reply in openThreadBurstReplies) {
      relay.deliver(reply);
    }
    liveTs += 20;
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();

    expect(find.text('open-thread-reply-5'), findsOneWidget);
    expect(
      liveReplyPublications,
      1,
      reason:
          'six-reply live burst must publish threadLiveRepliesProvider once',
    );

    // Replaying the same six replies (as freshly deserialized copies, matching
    // WebSocket replay) must not republish threadLiveRepliesProvider or query.
    for (final reply in openThreadBurstReplies) {
      relay.deliver(NostrEvent.fromJson(reply.toJson()));
    }
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(
      liveReplyPublications,
      1,
      reason:
          'replaying folded replies must not republish threadLiveRepliesProvider',
    );
    expect(
      relay.queries.length,
      queriesBeforeOpenThreadBurst,
      reason: 'live replies in an open thread must not re-query the relay',
    );
    final extraThreadReqs = relay.reqs
        .sublist(reqsBeforeOpenThreadBurst)
        .where(
          (req) => req
              .skip(2)
              .any(
                (f) =>
                    f is! Map ||
                    f['kinds'] is! List ||
                    (f['kinds'] as List).length != 1 ||
                    (f['kinds'] as List).first != EventKind.profile,
              ),
        );
    expect(
      extraThreadReqs,
      isEmpty,
      reason: 'live replies in an open thread must not open new thread REQs',
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    final header = find.byKey(const ValueKey('channel-header-name'));
    final composer = find.byType(ComposeBar);
    expect(tester.widget<Text>(header).data, 'general');
    expect(composer, findsOneWidget);

    Future<void> refreshChannelMetadata({bool archived = false}) async {
      relay.stored.removeWhere(
        (event) => event.kind == 39000 && event.getTagValue('d') == _channelId,
      );
      relay.seed([streamMetadata('renamed', liveTs++, archived: archived)]);
      await container.read(channelsProvider.notifier).refresh();
      await tester.pumpAndSettle();
    }

    await refreshChannelMetadata();
    expect(tester.widget<Text>(header).data, 'renamed');
    expect(tester.widget<ComposeBar>(composer).channelName, 'renamed');

    await refreshChannelMetadata(archived: true);
    expect(tester.widget<Text>(header).data, 'renamed');
    expect(composer, findsNothing);
    expect(
      find.text('This conversation is archived and read-only on mobile.'),
      findsOneWidget,
    );

    // With no composer, arrivals must not scan the timeline for the viewer's
    // latest message, which only feeds the composer's agent prefill.
    final ownMessageChecks = debugLatestOwnMessageChecks;
    relay.deliver(post('arrival while read-only', liveTs++, author: bob));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(find.text('arrival while read-only'), findsOneWidget);
    expect(debugLatestOwnMessageChecks, ownMessageChecks);
  });

  testWidgets('long scroll reuses LRU-cached rows past 400 and huddle end '
      'updates its card without rebuilding untouched siblings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final relay = FakeRelay();
    final alice = nostr.Keys('a' * 64);
    final bob = nostr.Keys('b' * 64);
    const baseTime = 1700000000;
    const historyCount = 460;

    final membership = relay.sign(
      kind: 39002,
      createdAt: baseTime,
      tags: [
        ['d', _channelId],
        ['p', relay.pubkey],
        ['p', alice.public],
        ['p', bob.public],
      ],
    );
    final metadata = relay.sign(
      kind: 39000,
      createdAt: baseTime,
      tags: [
        ['d', _channelId],
        ['name', 'general'],
        ['t', 'stream'],
        ['public'],
      ],
    );

    final history = <NostrEvent>[
      for (var i = 0; i < historyCount; i++)
        relay.sign(
          kind: EventKind.streamMessageV2,
          content: 'history-row-$i',
          createdAt: baseTime + 10 + i * 2,
          author: i.isEven ? alice : bob,
          tags: [
            ['h', _channelId],
          ],
        ),
    ];
    const huddleRoomId = '11111111-1111-4111-8111-111111111111';
    final huddleStart = relay.sign(
      kind: EventKind.huddleStarted,
      content: jsonEncode({
        'ephemeral_channel_id': huddleRoomId,
        'channel_name': 'general',
      }),
      createdAt: baseTime + 10 + historyCount * 2,
      author: alice,
      tags: [
        ['h', _channelId],
      ],
    );
    final untouchedSibling = relay.sign(
      kind: EventKind.streamMessageV2,
      content: 'sibling-after-huddle',
      createdAt: baseTime + 12 + historyCount * 2,
      author: bob,
      tags: [
        ['h', _channelId],
      ],
    );

    relay.seed([
      membership,
      metadata,
      ...history,
      huddleStart,
      untouchedSibling,
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_Resumed.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ChannelDetailPage(channel: _channel),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChannelDetailPage)),
    );
    final notifier = container.read(
      channelMessagesProvider(_channelId).notifier,
    );
    while ((container.read(channelMessagesProvider(_channelId)).value?.length ??
            0) <
        historyCount + 2) {
      expect(await notifier.fetchOlder(), isTrue);
    }
    await tester.pumpAndSettle();

    // A live huddleEnded event updates the huddle start card via huddleEndedAt
    // while leaving an untouched sibling row widget identical.
    final siblingKey = ValueKey('channel-message-send-${untouchedSibling.id}');
    final siblingBefore = tester.widget(find.byKey(siblingKey));
    final huddleBefore = tester.widget(
      find.byKey(ValueKey('channel-message-send-${huddleStart.id}')),
    );

    final liveFilters = relay.reqs
        .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
        .where((filter) => filter['since'] is int);
    final liveTs =
        liveFilters
            .map((filter) => filter['since'] as int)
            .reduce((a, b) => a > b ? a : b) +
        10;
    relay.deliver(
      relay.sign(
        kind: EventKind.huddleEnded,
        content: jsonEncode({'ephemeral_channel_id': huddleRoomId}),
        createdAt: liveTs,
        author: alice,
        tags: [
          ['h', _channelId],
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();

    expect(
      identical(tester.widget(find.byKey(siblingKey)), siblingBefore),
      isTrue,
      reason: 'live huddleEnded must not rebuild untouched sibling rows',
    );
    expect(
      identical(
        tester.widget(
          find.byKey(ValueKey('channel-message-send-${huddleStart.id}')),
        ),
        huddleBefore,
      ),
      isFalse,
      reason: 'live huddleEnded must refresh its huddle start card',
    );

    // Scroll up past 400 unique rows, capturing midpoint rows around ~250 rows
    // deep, then scroll past 420+ rows (which wiped the 400-row cache before
    // LRU), and return to the midpoint to verify cached row reuse.
    final list = find.byKey(const ValueKey('channel-message-list'));
    final viewport = find.descendant(
      of: list,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(viewport.first).position;

    Map<Key, Widget> mountedRows() => {
      for (final element in find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> &&
            key.value.startsWith('channel-message-send-');
      }).evaluate())
        element.widget.key!: element.widget,
    };

    final seenKeys = <Key>{};
    void recordSeen() => seenKeys.addAll(mountedRows().keys);
    recordSeen();

    Future<void> scrollStep(double targetOffset) async {
      position.jumpTo(targetOffset.clamp(0.0, position.maxScrollExtent));
      await tester.pump();
      recordSeen();
    }

    // 1. Scroll up past capacity (400) to ~450 unique rows, capturing a probe
    // window around ~75 rows deep (still in cache at 450, right at the front
    // of FIFO's eviction queue) and a midpoint window around ~250 rows deep.
    late double nearProbeOffset;
    late Map<Key, Widget> nearProbeRows;
    var capturedNearProbe = false;
    late double midProbeOffset;
    late Map<Key, Widget> midProbeRows;
    var capturedMidProbe = false;
    while (seenKeys.length < 450 &&
        position.pixels < position.maxScrollExtent - 1) {
      await scrollStep(position.pixels + 500);
      if (!capturedNearProbe && seenKeys.length >= 75) {
        nearProbeOffset = position.pixels;
        nearProbeRows = mountedRows();
        capturedNearProbe = true;
      }
      if (!capturedMidProbe && seenKeys.length >= 250) {
        midProbeOffset = position.pixels;
        midProbeRows = mountedRows();
        capturedMidProbe = true;
      }
    }
    expect(
      capturedNearProbe && capturedMidProbe,
      isTrue,
      reason: 'must capture near (~75) and midpoint (~250) rows outbound',
    );
    expect(
      seenKeys.length,
      greaterThan(440),
      reason: 'outbound scroll must exceed 400 by >40 rows',
    );

    // 2. Scroll back to midpoint (~250): catches wipe-at-400.
    while (position.pixels > midProbeOffset + 1) {
      final next = (position.pixels - 500).clamp(
        midProbeOffset,
        position.pixels,
      );
      position.jumpTo(next);
      await tester.pump();
    }
    final midReturnRows = mountedRows();
    final midRevisited = midProbeRows.keys
        .where(midReturnRows.containsKey)
        .toList();
    expect(
      midRevisited.length,
      greaterThanOrEqualTo(5),
      reason: 'return scroll must revisit the midpoint rows',
    );
    final midReused = midRevisited
        .where((key) => identical(midProbeRows[key], midReturnRows[key]))
        .length;
    expect(
      midReused,
      greaterThanOrEqualTo((midRevisited.length * 3) ~/ 4),
      reason:
          'LRU row cache must reuse midpoint rows after scrolling past 400 '
          '(reused $midReused/${midRevisited.length})',
    );

    // 3. Continue scrolling down through nearProbeOffset (~75) all the way to
    // offset 0. Passing nearProbeOffset refreshes those rows to the MRU end in
    // LRU while FIFO leaves them next to evict; reaching offset 0 re-inserts
    // the ~50 previously-evicted newest rows, which evicts nearProbeRows under
    // FIFO but evicts the distant ~400+ rows under LRU.
    while (position.pixels > 1) {
      final next = (position.pixels - 500).clamp(0.0, position.pixels);
      position.jumpTo(next);
      await tester.pump();
    }

    // 4. Scroll slightly back up to nearProbeOffset (~75): LRU retains the
    // rows refreshed in step 3, whereas FIFO evicted them at offset 0.
    while (position.pixels < nearProbeOffset - 1) {
      final next = (position.pixels + 500).clamp(
        position.pixels,
        nearProbeOffset,
      );
      position.jumpTo(next);
      await tester.pump();
    }
    final nearReturnRows = mountedRows();
    final nearRevisited = nearProbeRows.keys
        .where(nearReturnRows.containsKey)
        .toList();
    expect(
      nearRevisited.length,
      greaterThanOrEqualTo(5),
      reason: 'return to nearProbeOffset must revisit the ~75-deep rows',
    );
    final nearReused = nearRevisited
        .where((key) => identical(nearProbeRows[key], nearReturnRows[key]))
        .length;
    expect(
      nearReused,
      greaterThanOrEqualTo((nearRevisited.length * 3) ~/ 4),
      reason:
          'LRU recency refresh must retain ~75-deep rows across the offset-0 '
          'eviction boundary where FIFO evicts them '
          '(reused $nearReused/${nearRevisited.length})',
    );
  });

  testWidgets(
    'stable row keys keep existing row elements mounted on live arrivals',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final relay = FakeRelay();
      final alice = nostr.Keys('a' * 64);
      final bob = nostr.Keys('b' * 64);
      const baseTime = 1700000000;

      NostrEvent post(String text, int createdAt, nostr.Keys author) =>
          relay.sign(
            kind: EventKind.streamMessageV2,
            content: text,
            createdAt: createdAt,
            author: author,
            tags: [
              ['h', _channelId],
            ],
          );

      final seeded = [
        for (var i = 0; i < 45; i++)
          post('seed message $i', baseTime + i * 400, i.isEven ? alice : bob),
      ];
      relay.seed([
        relay.sign(
          kind: 39002,
          createdAt: baseTime,
          tags: [
            ['d', _channelId],
            ['p', relay.pubkey],
            ['p', alice.public],
            ['p', bob.public],
          ],
        ),
        relay.sign(
          kind: 39000,
          createdAt: baseTime,
          tags: [
            ['d', _channelId],
            ['name', 'general'],
            ['t', 'stream'],
            ['public'],
          ],
        ),
        ...seeded,
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
            appLifecycleProvider.overrideWith(_Resumed.new),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: ChannelDetailPage(channel: _channel),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChannelDetailPage)),
      );
      await container.read(channelsProvider.future);
      await container.read(channelsProvider.notifier).waitForUnreadCatchUp();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      final liveTs =
          relay.reqs
              .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
              .where((filter) => filter['since'] is int)
              .map((filter) => filter['since'] as int)
              .reduce((a, b) => a > b ? a : b) +
          10;

      final tracked = List<NostrEvent>.of(seeded);
      Map<String, (Element, Widget)> builtRows() {
        final rows = <String, (Element, Widget)>{};
        for (final event in tracked) {
          final elements = find
              .byKey(
                ValueKey('channel-message-send-${event.id}'),
                skipOffstage: false,
              )
              .evaluate()
              .toList();
          if (elements.isEmpty) continue;
          rows[event.id] = (elements.single, elements.single.widget);
        }
        return rows;
      }

      // Default 2-viewport pre-build mounts the visible window plus offscreen
      // cache rows; stable keys keep those surviving elements mounted on arrival.
      final initialBuilt = builtRows();
      expect(
        initialBuilt.length,
        greaterThanOrEqualTo(20),
        reason:
            'default 2-viewport pre-build should mount the full cached window '
            'before measuring element reuse; got ${initialBuilt.length}',
      );
      expect(
        initialBuilt.containsKey(seeded.last.id),
        isTrue,
        reason: 'newest seeded row must be mounted at rest',
      );

      // Single live arrivals: only the row crossing out of the center sliver
      // may remount (<= 1); every other surviving row keeps its Element.
      for (var round = 0; round < 3; round++) {
        final before = builtRows();
        final incoming = post('live message $round', liveTs + round, alice);
        tracked.add(incoming);

        relay.deliver(incoming);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump();
        await tester.pump();

        final after = builtRows();
        expect(
          after.containsKey(incoming.id),
          isTrue,
          reason:
              'round $round: delivered message ${incoming.id} must mount in '
              'the message list',
        );
        expect(
          find.text('live message $round'),
          findsOneWidget,
          reason: 'round $round: delivered message text must render on screen',
        );
        var survivors = 0;
        var sameElement = 0;
        var sameWidget = 0;
        var remounted = 0;
        for (final entry in before.entries) {
          final now = after[entry.key];
          if (now == null) continue;
          survivors++;
          if (identical(now.$1, entry.value.$1)) {
            sameElement++;
          } else {
            remounted++;
          }
          if (identical(now.$2, entry.value.$2)) {
            sameWidget++;
          }
        }
        final dropped = before.length - survivors;

        expect(
          survivors,
          greaterThanOrEqualTo(15),
          reason:
              'round $round: cached window must stay populated across live '
              'arrival (survivors=$survivors, before=${before.length}, '
              'dropped=$dropped, remounted=$remounted)',
        );
        expect(
          remounted,
          lessThanOrEqualTo(1),
          reason:
              'round $round: at most the center-sliver row may remount on a '
              'live arrival (remounted=$remounted, sameElement=$sameElement, '
              'survivors=$survivors, before=${before.length}, '
              'dropped=$dropped)',
        );
        expect(
          sameElement,
          greaterThanOrEqualTo(survivors - 1),
          reason:
              'round $round: surviving rows must reuse their existing Element '
              '(sameElement=$sameElement, survivors=$survivors, '
              'before=${before.length}, dropped=$dropped, '
              'remounted=$remounted)',
        );
        expect(
          sameWidget,
          greaterThanOrEqualTo(survivors - 2),
          reason:
              'round $round: untouched rows must keep cached Widget identity '
              '(sameWidget=$sameWidget, survivors=$survivors, '
              'before=${before.length}, dropped=$dropped, '
              'remounted=$remounted)',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      }
    },
  );
}

class _Resumed extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}

// Recomputing the queued provider disposes its previous state. Count only
// the target under test, through the point where its author reaches the UI.
final class _AuthorRetries extends ProviderObserver {
  _AuthorRetries(this.target);
  final Object target;
  int disposals = 0;

  @override
  void didDisposeProvider(ProviderObserverContext context) {
    if (context.provider == target) disposals++;
  }
}

class _LinkChannels extends ChannelsNotifier {
  void rename() {
    state = AsyncData([
      for (final channel in state.requireValue)
        channel.id == _otherChannelId
            ? channel.copyWith(name: 'renamed')
            : channel,
    ]);
  }

  @override
  Future<List<Channel>> build() async => [
    _channel,
    Channel(
      id: _otherChannelId,
      name: 'random',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'creator',
      createdAt: DateTime(2025),
      memberCount: 1,
    ),
  ];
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
