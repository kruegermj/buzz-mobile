import 'dart:async';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../channels/channel.dart';
import '../channels/channel_management_provider.dart';
import '../channels/channel_mutes/channel_mutes_provider.dart';
import '../channels/channels_provider.dart';
import '../channels/mentions/mentionable_groups_provider.dart';
import '../../shared/agents/is_quiet_agent_message.dart';
import 'dm_resurface.dart';
import '../../shared/activity/feed_item.dart';
import 'inbox_item.dart';

part 'activity_inbox_providers.dart';

/// The event kinds the feed reads as a mention when they address the viewer.
const feedMentionKinds = {9, 40002, 1, 45001, 45003};

typedef DmResurfaceAction = Future<String> Function(List<String> pubkeys);

final dmResurfaceActionProvider = Provider<DmResurfaceAction>(
  (ref) => (pubkeys) async {
    final channel = await ref
        .read(channelActionsProvider)
        .openDm(pubkeys: pubkeys);
    return channel.id;
  },
);

/// Builds the Activity inbox feed over the relay websocket.
///
/// Sources mirror desktop's Home inbox (`useHomeFeedQuery` + `get_feed`):
/// - mentions of me on user-visible channel kinds (also yields thread
///   replies, which the thread filter classifies from NIP-10 tags)
/// - workflow approvals / needs-action events addressed to me
/// - agent job lifecycle events addressed to me (kinds 43001-43006)
/// - recent DM messages from others (desktop surfaces DMs through p-tags;
///   mobile queries DM channels directly so untagged DM sends still appear)
class ActivityNotifier extends AsyncNotifier<HomeFeedResponse> {
  static const _addressedKinds = [
    1,
    9,
    40002,
    43001,
    43002,
    43003,
    43004,
    43005,
    43006,
    45001,
    45003,
    46010,
    46011,
    46012,
  ];

  void Function()? _unsubscribeAddressed;
  // The group ids the addressed subscription was opened for, and which open
  // owns it: a change in the groups replaces only this one subscription.
  String? _addressedGroupsKey;
  int _addressedToken = 0;
  final List<void Function()> _unsubscribeDms = [];
  final List<void Function()> _unsubscribeHiddenDms = [];
  Timer? _liveRefreshTimer;
  Future<void>? _refreshInFlight;
  int? _refreshGeneration;
  bool _refreshQueued = false;
  int _subscriptionGeneration = 0;
  // Per-hidden-channel resurface coalescing. Presence of a key means an attempt
  // is in flight; the entry records the owning subscription generation and
  // whether a follower event arrived while it was running, so a failed reopen
  // re-runs instead of dropping the follower. The entry is generation-owned so
  // a follower on a rebuilt subscription starts its own attempt instead of
  // coalescing into a suspended old-generation attempt that will never resume.
  final Map<String, _PendingResurface> _pendingDmResurfaceRetry = {};
  String? _dmResurfaceScope;

  @override
  Future<HomeFeedResponse> build() async {
    ref.watch(relayConfigProvider);
    final currentPubkey = ref.watch(myPubkeyProvider)?.toLowerCase();
    // A changed DM list refreshes this account's feed. Never turn a
    // pending account reload into a refresh of the previous account.
    void refreshFeed() => ref.invalidateSelf(asReload: state.asData == null);

    // Read again once per new connection, for what it missed and for live
    // subscriptions. The socket states on the way there (disconnected,
    // reconnecting) would each download the whole feed again.
    ref.listen(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.connected,
      ),
      (_, connected) {
        if (connected) refreshFeed();
      },
    );
    final sessionState = ref.read(relaySessionProvider);
    // React to the DM channel set (loading → data, membership changes) so a
    // cold start where channels resolve after the first fetch still surfaces
    // DMs without a manual refresh.
    ref.listen(channelsProvider.select(_dmChannelKey), (_, _) => refreshFeed());

    final generation = ++_subscriptionGeneration;
    // The viewer's mentionable groups are followed beside its own address
    // (`#p`): in the same live subscription and the same feed read. A change
    // in them opens that one subscription anew, and the feed is read again;
    // so does the relay's live-mentions descriptor (NIP-LM), which arrives
    // after setup.
    ref.listen(myMentionableGroupsProvider, (_, _) {
      if (generation != _subscriptionGeneration) return;
      unawaited(_resubscribeAddressed(generation));
      _scheduleLiveRefresh(generation);
    });
    ref.listen(liveGroupMentionsProvider, (_, _) {
      if (generation != _subscriptionGeneration) return;
      unawaited(_resubscribeAddressed(generation));
    });
    final currentScope =
        '${ref.read(relayConfigProvider).baseUrl}\u0000$currentPubkey';
    if (_dmResurfaceScope != currentScope) {
      _dmResurfaceScope = currentScope;
      _pendingDmResurfaceRetry.clear();
    }
    _clearLiveSubscriptions();
    ref.onDispose(() {
      _subscriptionGeneration += 1;
      _clearLiveSubscriptions();
    });

    final response = await _fetch();
    if (sessionState.status == SessionStatus.connected &&
        generation == _subscriptionGeneration) {
      unawaited(_subscribeLive(generation));
    }
    return response;
  }

  Future<void> _subscribeLive(int generation) async {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null || generation != _subscriptionGeneration) return;

    final session = ref.read(relaySessionProvider.notifier);
    final since = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5;
    try {
      if (!await _subscribeOrdinarySources(session, generation, myPk, since)) {
        return;
      }
    } catch (error) {
      if (generation != _subscriptionGeneration) return;
      debugPrint('[ActivityNotifier] live subscription failed: $error');
    }
  }

  /// The addressed live subscription (`#p`, and `#g` of the viewer's groups)
  /// and the direct-message ones. False when a newer generation superseded
  /// this one.
  Future<bool> _subscribeOrdinarySources(
    RelaySessionNotifier session,
    int generation,
    String myPk,
    int since,
  ) async {
    final groupIds = _liveGroupIds();
    _addressedGroupsKey = groupIds.join(',');
    final unsubscribeAddressed = await session.subscribe(
      _addressedFilter(myPk, since, groupIds),
      (event) => _handleAddressedLiveEvent(event, generation),
    );
    if (generation != _subscriptionGeneration) {
      unsubscribeAddressed();
      return false;
    }
    _unsubscribeAddressed = unsubscribeAddressed;
    // The groups changed while it was opening.
    unawaited(_resubscribeAddressed(generation));

    final channels =
        ref.read(channelsProvider).asData?.value ?? const <Channel>[];
    final dmChannelIds = [
      for (final channel in channels)
        if (channel.isDm && channel.isMember) channel.id,
    ];
    // The relay rejects a REQ whose explicit `#h` values exceed
    // [kMaxExplicitChannelValues]. A single over-cap visible-DM REQ would be
    // rejected and, hitting the outer catch, abort the whole live setup —
    // including the hidden batches below — so more than that many visible DMs
    // used to silently disable resurfacing. Batch it under the same cap so no
    // single REQ can be rejected for size and a per-batch rejection stays
    // isolated to that batch.
    final visibleUnsubscribers = await _subscribeChannelBatches(
      session,
      generation,
      channelIds: dmChannelIds,
      kinds: const [9],
      since: since,
      onEvent: (_) => _scheduleLiveRefresh(generation),
    );
    if (visibleUnsubscribers == null) return false;
    _unsubscribeDms.addAll(visibleUnsubscribers);

    // Resurface trigger: hidden DMs are dropped from the visible-DM sub above,
    // so subscribe to them separately. Channel messages carry a channel_id and
    // the relay only fans channel-scoped events to channel-scoped subs, so an
    // `#h` filter (never `#p`, which the relay treats as global) is required.
    // Hiding never drops membership, so `#h` authorization holds. The hidden
    // set is batched under the same cap and owned by this generation, so an
    // over-limit hidden set no longer silently disables resurfacing.
    // Muted hidden DMs stay subscribed: a relay that sends no visibility
    // snapshot for a new message resurfaces them only from here, and the
    // handler acts on a muted one only for an event the unread rule admits.
    final hiddenDmIds = ref
        .read(channelsProvider.notifier)
        .hiddenDmIds
        .toList();
    final hiddenUnsubscribers = await _subscribeChannelBatches(
      session,
      generation,
      channelIds: hiddenDmIds,
      kinds: EventKind.channelMessageEventKinds,
      since: since,
      onEvent: (event) => _handleHiddenDmLiveEvent(event, generation),
    );
    if (hiddenUnsubscribers == null) return false;
    _unsubscribeHiddenDms.addAll(hiddenUnsubscribers);
    return true;
  }

  /// The group ids the addressed subscription follows live (NIP-LM): none
  /// where the relay does not, and no more than it allows in the one REQ.
  /// The feed's reads cover the rest.
  List<String> _liveGroupIds() {
    final live = ref.read(liveGroupMentionsProvider);
    if (live == null) return const [];
    final ids = ref.read(myMentionableGroupsProvider).keys.toList()..sort();
    return ids.take(live.maxGroups * live.maxSubscriptions).toList();
  }

  /// The addressed filter: mentions of the viewer by key, and, in the same
  /// REQ, mentions of its groups from every channel (filters of one REQ
  /// are alternatives), in chunks of the group ids the relay allows in one.
  NostrFilter _addressedFilter(String myPk, int since, List<String> groupIds) {
    final addressed = NostrFilter(
      kinds: _addressedKinds,
      tags: {
        '#p': [myPk],
      },
      since: since,
      limit: 100,
    );
    if (groupIds.isEmpty) return addressed;
    final perFilter = ref.read(liveGroupMentionsProvider)!.maxGroups;
    return NostrFilterSet([
      addressed,
      for (var start = 0; start < groupIds.length; start += perFilter)
        NostrFilter(
          kinds: groupMentionKinds,
          tags: {
            '#g': groupIds.sublist(
              start,
              min(start + perFilter, groupIds.length),
            ),
            '#t': const [liveMentionsMarker],
          },
          since: since,
          limit: 100,
        ),
    ]);
  }

  /// Opens the addressed subscription anew for a changed set of groups, once
  /// live setup has opened it (until then setup reads the current set
  /// itself). Replays from just before, as at setup; the feed read that
  /// follows the change covers the rest. The old subscription closes only
  /// once the new one is up.
  Future<void> _resubscribeAddressed(int generation) async {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null || _unsubscribeAddressed == null) return;
    final groupIds = _liveGroupIds();
    final key = groupIds.join(',');
    if (key == _addressedGroupsKey) return;
    final token = ++_addressedToken;
    final since = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5;
    try {
      final next = await ref
          .read(relaySessionProvider.notifier)
          .subscribe(
            _addressedFilter(myPk, since, groupIds),
            (event) => _handleAddressedLiveEvent(event, generation),
          );
      if (generation != _subscriptionGeneration || token != _addressedToken) {
        next();
        return;
      }
      final previous = _unsubscribeAddressed;
      _unsubscribeAddressed = next;
      _addressedGroupsKey = key;
      previous?.call();
    } catch (error) {
      if (generation != _subscriptionGeneration) return;
      debugPrint('[ActivityNotifier] addressed subscription refused: $error');
    }
  }

  /// Subscribes to a channel-scoped live feed split into batches that never
  /// exceed [kMaxExplicitChannelValues] explicit `#h` values, since the relay
  /// rejects a REQ that does. Each batch is its own subscription owned by
  /// [generation]. The generation is checked before every `subscribe` and
  /// immediately after each await, so teardown mid-setup disposes everything
  /// this call already opened and stops issuing REQs. A single batch's
  /// rejection is isolated so later batches still register.
  ///
  /// Returns the accumulated unsubscribers for the caller to retain, or `null`
  /// if a newer generation superseded this call — in which case it has already
  /// torn down everything it opened and the caller must return without
  /// publishing into a field the successor already cleared.
  Future<List<void Function()>?> _subscribeChannelBatches(
    RelaySessionNotifier session,
    int generation, {
    required List<String> channelIds,
    required List<int> kinds,
    required int since,
    required void Function(NostrEvent) onEvent,
  }) async {
    final unsubscribers = <void Function()>[];
    for (
      var start = 0;
      start < channelIds.length;
      start += kMaxExplicitChannelValues
    ) {
      // Never open a batch REQ for a superseded generation: check before each
      // subscribe so teardown mid-setup stops issuing new REQs, and tear down
      // everything this call already opened.
      if (generation != _subscriptionGeneration) {
        for (final unsubscribe in unsubscribers) {
          unsubscribe();
        }
        return null;
      }
      final end = start + kMaxExplicitChannelValues < channelIds.length
          ? start + kMaxExplicitChannelValues
          : channelIds.length;
      final batch = channelIds.sublist(start, end);
      try {
        final unsubscribe = await session.subscribe(
          NostrFilter(
            kinds: kinds,
            tags: {'#h': batch},
            since: since,
            limit: 100,
          ),
          onEvent,
        );
        // A newer generation may have superseded us while this batch's REQ was
        // in flight. Dispose the just-resolved subscription plus every batch
        // this call already opened, and stop without initiating another REQ.
        if (generation != _subscriptionGeneration) {
          unsubscribe();
          for (final accumulated in unsubscribers) {
            accumulated();
          }
          return null;
        }
        unsubscribers.add(unsubscribe);
      } catch (error) {
        // Superseded while this batch's REQ was rejected: tear down what we
        // opened and stop rather than initiating another REQ.
        if (generation != _subscriptionGeneration) {
          for (final accumulated in unsubscribers) {
            accumulated();
          }
          return null;
        }
        // One batch's REQ was rejected; keep subscribing the rest so a
        // partially-rejected set still covers every other batch.
        debugPrint(
          '[ActivityNotifier] channel batch subscription failed: $error',
        );
      }
    }
    // A newer generation may have superseded us after the final batch settled;
    // tear down every batch this call opened so none leak past the generation
    // that owns them.
    if (generation != _subscriptionGeneration) {
      for (final unsubscribe in unsubscribers) {
        unsubscribe();
      }
      return null;
    }
    return unsubscribers;
  }

  void _handleAddressedLiveEvent(NostrEvent event, int generation) {
    _scheduleLiveRefresh(generation);
  }

  void _handleHiddenDmLiveEvent(NostrEvent event, int generation) {
    if (generation != _subscriptionGeneration) return;
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null || !isIncomingChannelMessageFromOther(event, myPk)) return;
    final channelId = event.channelId;
    // Only a mute quiets a hidden DM: any message in an unmuted one
    // resurfaces it, as on main. Hidden DMs are off the channel list, so the
    // rule is told this one is a DM.
    if (channelId != null &&
        mutedChannelIdsOf(ref.read(channelMutesProvider)).contains(channelId) &&
        !ref
            .read(channelsProvider.notifier)
            .admitsUnread(event, channelId, isDm: true)) {
      return;
    }
    _scheduleLiveRefresh(generation);
    if (!ref.read(channelsProvider.notifier).hasLoaded) {
      unawaited(
        _resurfaceAfterChannelDiscovery(event, myPk, _dmResurfaceScope),
      );
      return;
    }
    unawaited(_resurfaceHiddenDm(event, myPk, generation));
  }

  Future<void> _resurfaceAfterChannelDiscovery(
    NostrEvent event,
    String myPk,
    String? expectedScope,
  ) async {
    try {
      await ref.read(channelsProvider.future);
    } catch (error) {
      if (expectedScope == _dmResurfaceScope) {
        debugPrint(
          '[ActivityNotifier] channel discovery failed before DM resurface: $error',
        );
      }
      return;
    }
    if (expectedScope != _dmResurfaceScope) return;
    await _resurfaceHiddenDm(event, myPk, _subscriptionGeneration);
  }

  Future<void> _resurfaceHiddenDm(
    NostrEvent event,
    String myPk,
    int generation,
  ) async {
    final channelId = event.channelId;
    if (channelId == null || generation != _subscriptionGeneration) return;
    final channelsNotifier = ref.read(channelsProvider.notifier);
    if (!channelsNotifier.hasLoaded ||
        !channelsNotifier.hiddenDmIds.contains(channelId)) {
      return;
    }
    // Coalesce per channel within a generation: a concurrent follower for the
    // same DM marks the in-flight attempt for retry rather than being dropped,
    // so a failed reopen re-runs instead of leaving the row hidden. A follower
    // whose attempt was started by a superseded generation does not coalesce —
    // that attempt can never resume, so this generation starts a fresh one.
    final existing = _pendingDmResurfaceRetry[channelId];
    if (existing != null && existing.generation == generation) {
      existing.retry = true;
      return;
    }
    final pending = _PendingResurface(generation);
    _pendingDmResurfaceRetry[channelId] = pending;

    try {
      do {
        pending.retry = false;
        try {
          final members = await ref.read(
            channelMembersProvider(channelId).future,
          );
          if (generation != _subscriptionGeneration) return;
          final peers = dmPeerPubkeysFromMembers(
            members.map((member) => member.pubkey),
            myPk,
          );
          if (peers.isEmpty) return;
          final openedChannelId = await ref.read(dmResurfaceActionProvider)(
            peers.toList(),
          );
          if (generation != _subscriptionGeneration) return;
          if (openedChannelId != channelId) {
            throw StateError('Relay reopened a different DM conversation.');
          }
          return;
        } catch (error) {
          if (generation == _subscriptionGeneration) {
            debugPrint(
              '[ActivityNotifier] failed to resurface hidden DM $channelId: $error',
            );
          }
        }
      } while (pending.retry && generation == _subscriptionGeneration);
    } finally {
      // Only clear the entry if it is still the one this attempt installed; a
      // newer generation may have replaced it, and stomping that entry would
      // let its follower be dropped.
      if (identical(_pendingDmResurfaceRetry[channelId], pending)) {
        _pendingDmResurfaceRetry.remove(channelId);
      }
    }
  }

  void _scheduleLiveRefresh(int generation) {
    if (generation != _subscriptionGeneration) return;
    _liveRefreshTimer?.cancel();
    _liveRefreshTimer = Timer(
      const Duration(milliseconds: 50),
      () => unawaited(_queueRefresh(generation)),
    );
  }

  Future<void> _queueRefresh(int generation) {
    if (generation != _subscriptionGeneration) return Future.value();
    _refreshQueued = true;
    final inFlight = _refreshInFlight;
    if (_refreshGeneration == generation && inFlight != null) {
      return inFlight;
    }

    _refreshGeneration = generation;
    final future = _drainRefreshQueue(generation);
    _refreshInFlight = future;
    return future;
  }

  Future<void> _drainRefreshQueue(int generation) async {
    try {
      do {
        _refreshQueued = false;
        try {
          final next = await _fetch();
          if (generation != _subscriptionGeneration) return;
          state = AsyncData(next);
        } catch (error) {
          if (generation != _subscriptionGeneration) return;
          debugPrint(
            '[ActivityNotifier] inbox refresh failed; retaining feed: $error',
          );
        }
      } while (_refreshQueued && generation == _subscriptionGeneration);
    } finally {
      if (_refreshGeneration == generation) {
        _refreshInFlight = null;
        _refreshGeneration = null;
        _refreshQueued = false;
      }
    }
  }

  void _clearLiveSubscriptions() {
    _liveRefreshTimer?.cancel();
    _liveRefreshTimer = null;
    _addressedToken++;
    _refreshInFlight = null;
    _refreshGeneration = null;
    _refreshQueued = false;
    _unsubscribeAddressed?.call();
    _unsubscribeAddressed = null;
    for (final unsubscribe in _unsubscribeDms) {
      unsubscribe();
    }
    _unsubscribeDms.clear();
    for (final unsubscribe in _unsubscribeHiddenDms) {
      unsubscribe();
    }
    _unsubscribeHiddenDms.clear();
  }

  /// Stable identity for the muted set.
  static String _mutedKey(ChannelMutesState mutes) =>
      (mutedChannelIdsOf(mutes).toList()..sort()).join(',');

  /// Stable identity for the joined DM channel set: null while channels are
  /// loading, otherwise the sorted member-DM ids. Keeps unrelated channel
  /// updates from refetching the feed.
  static String? _dmChannelKey(AsyncValue<List<Channel>> channels) {
    final value = channels.asData?.value;
    if (value == null) return null;
    final ids = [
      for (final channel in value)
        if (channel.isDm && channel.isMember) channel.id,
    ]..sort();
    return ids.join(',');
  }

  Future<HomeFeedResponse> _fetch() async {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null) {
      return HomeFeedResponse(
        mentions: const [],
        needsAction: const [],
        activity: const [],
        agentActivity: const [],
      );
    }

    final session = ref.read(relaySessionProvider.notifier);

    // DM channels come from the channel list; while it is still loading the
    // DM source is skipped, and build() rebuilds when it resolves (see the
    // channelsProvider listener above).
    // Muted DMs are read too, so a mute or unmute costs no request; their
    // ordinary traffic is quieted where it is read (see [inboxItemsProvider]).
    final dmChannelIds = [
      for (final channel
          in ref.read(channelsProvider).asData?.value ?? const <Channel>[])
        if (channel.isDm && channel.isMember) channel.id,
    ];

    // Mentions of the viewer's mentionable groups (`#g`) are another of the
    // feed's sources, from the earliest time it joined one when every join
    // time is known.
    final groups = ref.read(myMentionableGroupsProvider);
    final joinedAt = groups.values.toList();
    final groupFilter = groups.isEmpty
        ? null
        : NostrFilter(
            kinds: groupMentionKinds,
            tags: {'#g': groups.keys.toList()..sort()},
            since: joinedAt.contains(null)
                ? null
                : joinedAt.whereType<int>().reduce(min),
            limit: 50,
          );

    final filters = <NostrFilter>[
      // Mentions of me on user-visible channel content.
      NostrFilter(
        kinds: const [9, 40002, 1, 45001, 45003],
        tags: {
          '#p': [myPk],
        },
        limit: 50,
      ),
      // Workflow approvals addressed to me.
      NostrFilter(
        kinds: const [46010, 46011, 46012],
        tags: {
          '#p': [myPk],
        },
        limit: 20,
      ),
      // Agent job lifecycle events addressed to me.
      NostrFilter(
        kinds: const [43001, 43002, 43003, 43004, 43005, 43006],
        tags: {
          '#p': [myPk],
        },
        limit: 20,
      ),
      // Recent DM traffic (filtered to other senders below).
      if (dmChannelIds.isNotEmpty)
        NostrFilter(kinds: const [9], tags: {'#h': dmChannelIds}, limit: 30),
      ?groupFilter,
    ];

    // The HTTP bridge keeps each NIP-01 filter's independent limit while
    // executing the batch with bounded server-side concurrency. One request
    // here replaces the four simultaneous websocket history subscriptions that
    // otherwise compete with channel and preference startup sync.
    // Quiet agent messages (`audience: agents`) are coordination between
    // agents and never become Activity items, even when they tag the reader.
    // Taken before any read, so a read is never credited to a newer
    // subscription than the one it started under.
    final generation = _subscriptionGeneration;
    final fetched = await _queryWithWebSocketFallback(
      session,
      filters,
      generation,
    );
    final refill = await _refillPastQuiet(
      session,
      filters,
      fetched.events,
      generation,
      counts: (event) =>
          !isQuietAgentMessage(event.tags) && !_beforeJoin(event, myPk, groups),
    );
    final events = [
      for (final event in fetched.events)
        if (!isQuietAgentMessage(event.tags)) event,
      ...refill.events,
    ];

    bool isFromOther(NostrEvent e) =>
        e.pubkey.toLowerCase() != myPk.toLowerCase();
    // A group mention reaches the viewer from when it joined the group.
    bool isAddressedToMe(NostrEvent event) => tagsAddress(
      event.tags,
      myPk,
      groups: groups,
      createdAt: event.createdAt,
    );

    const needsActionKinds = {46010, 46011, 46012};
    const agentActivityKinds = {43001, 43002, 43003, 43004, 43005, 43006};
    final dmChannelIdSet = dmChannelIds.toSet();

    // Dedupe across sources by event id, keeping the higher-priority
    // category (needs_action > mention > agent_activity > activity).
    final byId = <String, FeedItem>{};
    void add(Iterable<NostrEvent> events, String category) {
      for (final event in events) {
        final existing = byId[event.id];
        if (existing != null &&
            categoryPriority(existing.category) <= categoryPriority(category)) {
          continue;
        }
        byId[event.id] = _feedItem(event, category: category);
      }
    }

    add(
      events.where(
        (event) =>
            needsActionKinds.contains(event.kind) && isAddressedToMe(event),
      ),
      'needs_action',
    );
    add(
      events.where(
        (event) =>
            feedMentionKinds.contains(event.kind) &&
            isAddressedToMe(event) &&
            isFromOther(event),
      ),
      'mention',
    );
    add(
      events.where(
        (event) =>
            agentActivityKinds.contains(event.kind) && isAddressedToMe(event),
      ),
      'agent_activity',
    );
    add(
      events.where(
        (event) =>
            event.kind == 9 &&
            dmChannelIdSet.contains(event.channelId) &&
            isFromOther(event),
      ),
      'activity',
    );

    final items = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return HomeFeedResponse(
      mentions: [
        for (final i in items)
          if (i.category == 'mention') i,
      ],
      needsAction: [
        for (final i in items)
          if (i.category == 'needs_action') i,
      ],
      activity: [
        for (final i in items)
          if (i.category == 'activity') i,
      ],
      agentActivity: [
        for (final i in items)
          if (i.category == 'agent_activity') i,
      ],
      complete: fetched.complete && refill.complete,
    );
  }

  /// A group mention from before the viewer joined the group: it names a
  /// group of the viewer's and does not address it (see [tagsAddress]).
  static bool _beforeJoin(
    NostrEvent event,
    String myPk,
    GroupMentionScope groups,
  ) =>
      readGroupMentionTags(event.tags).any(groups.containsKey) &&
      !tagsAddress(
        event.tags,
        myPk,
        groups: groups,
        createdAt: event.createdAt,
      );

  /// Quiet agent messages still count against each filter's relay limit, so a
  /// window full of them can hide older items. For each filter, rebuilds its
  /// own window from the batched result (the bridge concatenates every
  /// filter's newest `limit` matches), then pages past a window that lost
  /// items to the quiet filter, a few pages at most, refilling only up to the
  /// original limit. Returns the non-quiet events found on those pages, and
  /// whether every page read succeeded. Only an event that [counts] (by
  /// default, one that isn't quiet) fills the window and is returned.
  Future<({List<NostrEvent> events, bool complete})> _refillPastQuiet(
    RelaySessionNotifier session,
    List<NostrFilter> filters,
    List<NostrEvent> fetched,
    int generation, {
    bool Function(NostrEvent event)? counts,
  }) async {
    bool counted(NostrEvent event) =>
        counts?.call(event) ?? !isQuietAgentMessage(event.tags);
    const maxPages = 3;
    final found = <NostrEvent>[];
    var complete = true;
    for (final filter in filters) {
      final seen = <String>{};
      // Only the retained window is marked seen: matches past the cap came
      // from overlapping sources and may still belong on a later page.
      List<NostrEvent> window(Iterable<NostrEvent> events) {
        final ids = <String>{};
        final kept = _relayOrder([
          for (final event in events)
            if (_matchesFilter(filter, event) &&
                !seen.contains(event.id) &&
                ids.add(event.id))
              event,
        ]).take(filter.limit).toList();
        seen.addAll(kept.map((event) => event.id));
        return kept;
      }

      var page = window(fetched);
      var visible = page.where(counted).length;
      for (var i = 0; i < maxPages; i++) {
        if (page.length < filter.limit || visible >= filter.limit) break;
        // The relay's composite cursor, so events sharing the boundary
        // second are not skipped.
        final last = page.last;
        final next = await _queryWithWebSocketFallback(session, [
          NostrFilter(
            kinds: filter.kinds,
            tags: filter.tags,
            limit: filter.limit,
            since: filter.since,
            until: last.createdAt,
            extensions: {'before_id': last.id},
          ),
        ], generation);
        complete = complete && next.complete;
        page = window(next.events);
        final kept = page.where(counted).take(filter.limit - visible).toList();
        found.addAll(kept);
        visible += kept.length;
      }
    }
    return (events: found, complete: complete);
  }

  /// Newest first, ties by ascending id: the relay's history order.
  static List<NostrEvent> _relayOrder(List<NostrEvent> events) =>
      events..sort((a, b) {
        final time = b.createdAt.compareTo(a.createdAt);
        return time != 0 ? time : a.id.compareTo(b.id);
      });

  static bool _matchesFilter(NostrFilter filter, NostrEvent event) {
    if (!filter.kinds.contains(event.kind)) return false;
    for (final MapEntry(:key, :value) in filter.tags.entries) {
      final name = key.startsWith('#') ? key.substring(1) : key;
      if (!event.tags.any(
        (tag) => tag.length > 1 && tag[0] == name && value.contains(tag[1]),
      )) {
        return false;
      }
    }
    return true;
  }

  /// The events for [filters], and whether every filter was read. A filter
  /// whose HTTP and websocket reads both fail contributes no events.
  Future<({List<NostrEvent> events, bool complete})>
  _queryWithWebSocketFallback(
    RelaySessionNotifier session,
    List<NostrFilter> filters,
    int generation,
  ) async {
    // The session notifier survives community changes. A refill or fallback
    // must never submit the old member and DM filters to its new relay.
    const retired = (events: <NostrEvent>[], complete: false);
    if (generation != _subscriptionGeneration) return retired;
    try {
      return (events: await session.queryRelay(filters), complete: true);
    } catch (error) {
      if (generation != _subscriptionGeneration) return retired;
      debugPrint(
        '[ActivityNotifier] batched history query failed; '
        'using bounded websocket fallback: $error',
      );
    }

    const fallbackConcurrency = 4;
    final events = <NostrEvent>[];
    var complete = true;
    for (var start = 0; start < filters.length; start += fallbackConcurrency) {
      if (generation != _subscriptionGeneration) return retired;
      final end = start + fallbackConcurrency < filters.length
          ? start + fallbackConcurrency
          : filters.length;
      final results = await Future.wait(
        filters.sublist(start, end).map((filter) async {
          try {
            return await session.fetchHistory(filter);
          } catch (_) {
            complete = false;
            return const <NostrEvent>[];
          }
        }),
      );
      for (final result in results) {
        events.addAll(result);
      }
    }
    return (events: events, complete: complete);
  }

  FeedItem _feedItem(NostrEvent event, {required String category}) {
    return FeedItem(
      id: event.id,
      kind: event.kind,
      pubkey: event.pubkey,
      content: event.content,
      createdAt: event.createdAt,
      channelId: event.channelId,
      channelName: '',
      tags: event.tags,
      category: category,
    );
  }

  Future<void> refresh() async {
    await _queueRefresh(_subscriptionGeneration);
  }
}

/// A generation-owned, in-flight hidden-DM resurface attempt. `generation` ties
/// the entry to the subscription that started it so a follower on a rebuilt
/// subscription never coalesces into a suspended attempt that will never
/// resume; `retry` records that a follower arrived mid-attempt.
class _PendingResurface {
  _PendingResurface(this.generation);

  final int generation;
  bool retry = false;
}

final activityProvider =
    AsyncNotifierProvider<ActivityNotifier, HomeFeedResponse>(
      ActivityNotifier.new,
    );
