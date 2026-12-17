part of 'catch_up_page_test.dart';

class _HomeSnapshotWrites extends HomeFeedSnapshotStorage {
  _HomeSnapshotWrites(super.root, this.io, {this.beforeLoad});

  final Zone io;
  final Future<void>? beforeLoad;
  Future<void> written = Future.value();

  @override
  Future<void> load(HomeFeedSnapshotToken token) => io.run(() async {
    if (beforeLoad case final pending?) await pending;
    await super.load(token);
  });

  @override
  Future<void> write(
    HomeFeedSnapshotToken token,
    List<HomeFeedSnapshotCard> cards,
  ) => written = io.run(() => super.write(token, cards));

  @override
  Future<void> prune(HomeFeedSnapshotToken token, Set<String> targets) =>
      written = io.run(() => super.prune(token, targets));
}

/// The relay's own key, which signs member lists.
final _relayKey = testRelayKey;

class _ReactionRelay extends RelaySessionNotifier with TestRelaySigner {
  _ReactionRelay({
    this.serveThreadWindow = false,
    this.initialStatus = SessionStatus.connected,
  });
  final bool serveThreadWindow;
  final SessionStatus initialStatus;
  Future<List<NostrEvent>>? activityResponse;
  bool failAgentHistory = false;
  Future<int>? nextDescendantCount;
  Future<List<NostrEvent>>? parentResponse;

  void setStatus(SessionStatus status, {int reconnectAttempt = 0}) =>
      state = SessionState(status: status, reconnectAttempt: reconnectAttempt);
  final parentEvents = <NostrEvent>[];
  final auxHistory = <NostrEvent>[];
  final parents = <NostrFilter>[];
  final queries = <List<NostrFilter>>[];
  final observers = <void Function(NostrEvent)>[];
  void Function() observe(void Function(NostrEvent) listener) {
    observers.add(listener);
    return () => observers.remove(listener);
  }

  @override
  SessionState build() => SessionState(status: initialStatus);

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => () {};

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    queries.add(filters);
    if (activityResponse != null &&
        filters.any((f) => f.kinds.contains(46010))) {
      return activityResponse!;
    }
    final filter = filters.first;
    if (serveThreadWindow &&
        filter.extensions['include_summaries'] == true &&
        filter.tags['#h']?.single == 'mobile' &&
        filter.until == 50 &&
        filter.extensions['before_id'] == '${root.substring(0, 63)}a') {
      NostrEvent row(
        String id,
        int kind,
        List<List<String>> tags,
        String content,
      ) => NostrEvent(
        id: id,
        pubkey: author,
        createdAt: 50,
        kind: kind,
        tags: tags,
        content: content,
        sig: '',
      );
      final total = await nextDescendantCount ?? 5;
      return [
        row(root, EventKind.streamMessage, const [
          ['h', 'mobile'],
        ], 'Opener'),
        row(
          'summary',
          EventKind.channelThreadSummary,
          const [
            ['e', root],
          ],
          '{"reply_count":2,"descendant_count":$total,"last_reply_at":100,"participants":[]}',
        ),
        row('bounds', EventKind.channelWindowBounds, [
          ['d', 'mobile:50:${filter.extensions['before_id']}'],
        ], '{"has_more":false,"next_cursor":null}'),
      ];
    }
    return [
      for (final event in auxHistory)
        if (filter.kinds.contains(event.kind) &&
            (filter.tags['#h']?.contains(event.channelId) ?? false) &&
            (filter.tags['#e']?.any(
                  (id) => event.tags.any(
                    (tag) => tag.length > 1 && tag[0] == 'e' && tag[1] == id,
                  ),
                ) ??
                false))
          event,
    ];
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (failAgentHistory && filter.kinds.contains(43001)) {
      throw StateError('Agent history unavailable');
    }
    parents.add(filter);
    return await parentResponse ?? parentEvents;
  }

  void deliver(String channel, NostrEvent event) {
    for (final observer in observers) {
      observer(event);
    }
  }
}

class _SnapshotDeletionRelay extends _ReactionRelay {
  void Function(NostrEvent)? deliverChannelEvent;

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    if (filter.kinds.contains(EventKind.deletion) &&
        filter.tags['#h']?.contains('mobile') == true) {
      deliverChannelEvent = onEvent;
    }
    return () {};
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [for (final filter in filters) ...await fetchHistory(filter)];

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    for (final id in ['mobile', 'Walkthrough prep'])
      for (final kind in [39000, 39002])
        if (filter.kinds.contains(kind))
          _signedByRelayIfRoster(
            NostrEvent(
              id: '$kind:$id',
              pubkey: kind == 39002 ? _relayKey : author,
              kind: kind,
              createdAt: 1,
              tags: [
                ['d', id],
                if (kind == 39000) ...[
                  ['name', id],
                  ['t', 'stream'],
                  ['private'],
                ] else
                  ['p', root],
              ],
              content: '',
              sig: '',
            ),
          ),
  ];
}

/// A member list as the relay signs it, which the app verifies; other kinds
/// pass through.
NostrEvent _signedByRelayIfRoster(NostrEvent event) =>
    event.kind == 39002 ? signedBy(testRelayKeys, event) : event;

class _Reactions extends Fake implements ChannelActions {
  String? target;
  String? channel;
  @override
  Future<void> addReaction(
    String eventId,
    String emoji, {
    required String channelId,
    required String targetAuthor,
  }) async {
    target = eventId;
    channel = channelId;
  }
}

class _Channels extends ChannelsNotifier {
  @override
  Future<void> waitForUnreadCatchUp() async {}

  @override
  Set<String> hiddenDmIds = const {};

  @override
  bool hasCompleteUnreadWindow(String id) => completeWindow;
  _Channels({
    this.extraChannel = false,
    this.forum = false,
    this.includeDm = false,
    this.groupDm = false,
    this.completeWindow = true,
  });
  final bool includeDm, groupDm, completeWindow;
  final bool extraChannel;
  final bool forum;
  ObservedUnreadEvent? incoming;
  void deliver(ObservedUnreadEvent event) {
    _revision++;
    incoming = event;
    state = AsyncData([...state.requireValue]);
  }

  List<String> get names => [
    'mobile',
    'Walkthrough prep',
    if (extraChannel) 'design',
    if (includeDm) 'DM',
  ];

  @override
  Future<List<Channel>> build() async => [
    for (final name in names)
      Channel(
        id: name,
        name: name,
        channelType: name == 'DM'
            ? 'dm'
            : forum && name == 'mobile'
            ? 'forum'
            : 'stream',
        participantPubkeys: name == 'DM'
            ? [root, author, if (groupDm) 'other']
            : [],
        visibility: 'private',
        description: '',
        createdBy: author,
        createdAt: DateTime(2026),
        memberCount: 2,
        isMember: true,
        labels: name == 'Walkthrough prep' ? ['buzz.solo'] : [],
      ),
  ];

  ObservedUnreadEvent _addressed(String id) {
    final event = NostrEvent(
      id: id,
      pubkey: author,
      createdAt: 99,
      kind: 9,
      tags: [
        ['h', 'mobile'],
        ['e', root, '', 'reply'],
      ],
      content: id,
      sig: '',
    );
    return ObservedUnreadEvent(
      id: id,
      createdAt: event.createdAt,
      rootId: root,
      highPriority: true,
      countsTowardBadge: true,
      activityEvent: event,
      recapEvent: event,
    );
  }

  int _revision = 0;
  int dmWindowReads = 0;
  int soloWindowReads = 0;
  void reload() => state = const AsyncLoading<List<Channel>>();
  void loaded(List<Channel> channels) => state = AsyncData(channels);
  @override
  Map<String, Map<String, ObservedUnreadEvent>>
  get observedUnreadEventsByChannel => ObservedUnreadSnapshot(
    _records,
    (_) => _revision,
    admit: (id, events) {
      if (id == 'DM') dmWindowReads++;
      if (id == 'Walkthrough prep') soloWindowReads++;
      return events;
    },
  );

  Map<String, Map<String, ObservedUnreadEvent>> get _records => {
    for (final name in names)
      name: {
        if (name == 'mobile')
          for (final id in ['mention', 'reply']) id: _addressed(id),
        if (incoming != null &&
            name == (incoming!.recapEvent?.channelId ?? 'Walkthrough prep'))
          incoming!.id: incoming!,
        if (name == 'design' || name == 'Walkthrough prep' || name == 'DM')
          'earlier': ObservedUnreadEvent(
            id: 'earlier',
            createdAt: 90,
            rootId: null,
            highPriority: false,
            countsTowardBadge: false,
            channelCatchUp: name != 'DM',
            recapEvent: NostrEvent(
              id: 'earlier',
              pubkey: name == 'DM' && !groupDm ? author : 'other',
              createdAt: 90,
              kind: 9,
              tags: [
                ['h', name],
              ],
              content: 'Earlier $name message',
              sig: '',
            ),
          ),
        name: ObservedUnreadEvent(
          id: name,
          createdAt: 100,
          rootId: null,
          highPriority: false,
          countsTowardBadge: false,
          channelCatchUp: name != 'DM',
          recapEvent: NostrEvent(
            id: name,
            pubkey: author,
            createdAt: 100,
            kind: 9,
            tags: [
              ['h', name],
              if (name == 'design') ['p', author],
            ],
            content: 'Update in $name',
            sig: '',
          ),
        ),
      },
  };
}

class _Reads extends ReadStateNotifier {
  _Reads({this.initial});
  final ReadStateState? initial;

  @override
  ReadStateState build() =>
      initial ??
      const ReadStateState(
        isReady: true,
        pubkey: 'reader',
        contexts: {},
        version: 0,
      );

  void apply(ReadStateState next) => state = next;

  @override
  void markMessagesRead(Map<String, int> messages) {
    for (final mark in messages.entries) {
      markContextRead('msg:${mark.key}', mark.value, explicit: true);
    }
  }

  @override
  void markContextRead(
    String contextId,
    int unixTimestamp, {
    bool clearForcedMessages = false,
    bool explicit = false,
    bool fromReadingDwell = false,
  }) {
    state = state.copyWithContext(contextId, unixTimestamp);
  }
}

class _LoadedTimeline extends ChannelMessagesNotifier {
  _LoadedTimeline(super.channelId, this.events);
  final List<NostrEvent> events;
  @override
  AsyncValue<List<NostrEvent>> build() {
    ref.watch(relaySessionProvider.select((session) => session.status));
    ref.onResume(() => resumes++);
    return AsyncData(events);
  }

  int resumes = 0;

  /// Delivers history late, as a relay does after the chat opens.
  void deliver(List<NostrEvent> events) => state = AsyncData(events);
}
