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
  final List<void Function()> _unsubscribeGroupMentions = [];
  // Whether live setup has reached the group subscriptions, and which call
  // owns them: a change in the groups replaces only these.
  bool _groupMentionsOpen = false;
  int _groupMentionsToken = 0;
  // The group-mention source is read on its own and never holds the feed: it
  // merges when it lands, or when the groups change, from the stored inputs
  // (the rest of the feed) without reading anything else again. The token
  // names the current read; its result is for the groups it was made for.
  int _groupReadToken = 0;
  ({String key, ({List<NostrEvent> events, bool complete})? result})?
  _groupRead;
  _FeedInputs? _feedInputs;
  final Set<String> _groupLiveIds = {};
  bool _groupMergeDirty = false;
  final List<void Function()> _unsubscribeDms = [];
  final List<void Function()> _unsubscribeHiddenDms = [];
  Timer? _liveRefreshTimer;
  Timer? _groupRefreshTimer;
  Timer? _groupRecovery;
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
    _feedInputs = null;
    _groupRead = null;
    _groupLiveIds.clear();
    _groupMergeDirty = false;
    // Mentions of the viewer's mentionable groups are read beside its own.
    // A change in the groups reads only those again, and opens the group
    // subscriptions anew: the rest of the feed, and the DM and addressed
    // subscriptions, never go down for it. The relay's live-mentions
    // descriptor, read after setup, opens (or stops) the subscriptions the
    // same way.
    ref.listen(myMentionableGroupsProvider, (_, _) {
      if (generation != _subscriptionGeneration) return;
      unawaited(_syncGroupMentions(generation));
      unawaited(_resubscribeGroupMentions(generation));
    });
    ref.listen(liveGroupMentionsProvider, (_, _) {
      if (generation != _subscriptionGeneration) return;
      unawaited(_resubscribeGroupMentions(generation));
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
    // A group read that landed before the feed was published merges now.
    if (_groupMergeDirty) {
      Future(() {
        if (generation == _subscriptionGeneration) _mergeGroupMentions();
      });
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
    // Group mentions are set up on their own: a source above that was
    // refused costs only itself, never the live group mentions or the
    // periodic read that backs them.
    _groupMentionsOpen = true;
    try {
      await _openGroupMentions(session, generation, since);
    } catch (error) {
      if (generation == _subscriptionGeneration) {
        debugPrint('[ActivityNotifier] group mentions failed: $error');
      }
    }
  }

  /// The addressed (`#p`) and direct-message live subscriptions. False when a
  /// newer generation superseded this one.
  Future<bool> _subscribeOrdinarySources(
    RelaySessionNotifier session,
    int generation,
    String myPk,
    int since,
  ) async {
    final unsubscribeAddressed = await session.subscribe(
      NostrFilter(
        kinds: _addressedKinds,
        tags: {
          '#p': [myPk],
        },
        since: since,
        limit: 100,
      ),
      (event) => _handleAddressedLiveEvent(event, generation),
    );
    if (generation != _subscriptionGeneration) {
      unsubscribeAddressed();
      return false;
    }
    _unsubscribeAddressed = unsubscribeAddressed;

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

  /// Opens the live subscriptions for group mentions (`g`) of the viewer's
  /// mentionable groups, from every channel (NIP-LM). Only a relay that
  /// follows group mentions live gets them, in chunks of the group ids it
  /// allows per subscription and no more subscriptions than it allows;
  /// elsewhere the feed's reads still find them. The relay can drop a live
  /// mention without saying so, which the feed's reads on each connection,
  /// resume and group change make good.
  Future<void> _openGroupMentions(
    RelaySessionNotifier session,
    int generation,
    int since,
  ) async {
    final live = ref.read(liveGroupMentionsProvider);
    final groupIds = ref.read(myMentionableGroupsProvider).keys.toList()
      ..sort();
    if (live == null) return;
    final token = _groupMentionsToken;
    // A retired subscription sends no further REQ, refused or not.
    bool retired() =>
        generation != _subscriptionGeneration || token != _groupMentionsToken;
    // NIP-LM: the relay can drop a live mention without saying so, and a
    // subscription can be down or refused, so the group mentions are also
    // read again now and then, and nothing else is: only while the app is
    // in the foreground and connected. It also covers groups past the
    // subscription cap.
    if (groupIds.isNotEmpty && !retired()) {
      _groupRecovery = Timer.periodic(groupMentionsRecoveryInterval, (_) {
        if (generation == _subscriptionGeneration &&
            ref.read(appForegroundProvider) &&
            ref.read(relaySessionProvider).status == SessionStatus.connected) {
          unawaited(_syncGroupMentions(generation, quiet: true));
        }
      });
    }
    for (
      var start = 0;
      start < groupIds.length &&
          _unsubscribeGroupMentions.length < live.maxSubscriptions;
      start += live.maxGroups
    ) {
      if (retired()) return;
      try {
        final unsubscribeGroups = await session.subscribe(
          NostrFilter(
            kinds: groupMentionKinds,
            tags: {
              '#g': groupIds.sublist(
                start,
                min(start + live.maxGroups, groupIds.length),
              ),
              '#t': const [liveMentionsMarker],
            },
            since: since,
            limit: 100,
          ),
          (event) => _handleGroupLiveEvent(event, generation),
        );
        if (retired()) {
          unsubscribeGroups();
          return;
        }
        _unsubscribeGroupMentions.add(unsubscribeGroups);
      } catch (error) {
        if (retired()) return;
        debugPrint('[ActivityNotifier] group mentions refused: $error');
      }
    }
  }

  /// Opens the group-mention subscriptions again for a changed set of
  /// groups, once live setup has reached them (until then it reads the
  /// current set itself). Replays from just before, as at setup; the feed
  /// read that follows the change covers the rest.
  Future<void> _resubscribeGroupMentions(int generation) async {
    if (!_groupMentionsOpen) return;
    _groupMentionsToken++;
    _stopGroupMentions();
    final since = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5;
    await _openGroupMentions(
      ref.read(relaySessionProvider.notifier),
      generation,
      since,
    );
  }

  void _stopGroupMentions() {
    _groupRecovery?.cancel();
    _groupRecovery = null;
    for (final unsubscribe in _unsubscribeGroupMentions) {
      unsubscribe();
    }
    _unsubscribeGroupMentions.clear();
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

  /// A live group mention, or a replay after the groups changed, re-reads
  /// only the group mentions, unless the read already holds it (or, while one
  /// is under way, until it lands without it).
  void _handleGroupLiveEvent(NostrEvent event, int generation) {
    if (generation != _subscriptionGeneration) return;
    final read = _groupRead;
    if (read == null) {
      _groupLiveIds.add(event.id);
      return;
    }
    if (read.result?.events.any((e) => e.id == event.id) ?? false) return;
    _groupRefreshTimer?.cancel();
    _groupRefreshTimer = Timer(const Duration(milliseconds: 50), () {
      if (generation == _subscriptionGeneration) {
        unawaited(_syncGroupMentions(generation));
      }
    });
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
    _groupRefreshTimer?.cancel();
    _groupMentionsOpen = false;
    _groupMentionsToken++;
    _refreshInFlight = null;
    _refreshGeneration = null;
    _refreshQueued = false;
    _unsubscribeAddressed?.call();
    _unsubscribeAddressed = null;
    _stopGroupMentions();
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
    // Read beside the rest, and on its own, so a relay that refuses `#g`
    // costs only group mentions, never the rest of the feed; and not waited
    // for, so a slow one costs the feed nothing. It merges when it lands.
    unawaited(_syncGroupMentions(generation));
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
    );
    final inputs = (
      myPk: myPk,
      dmChannelIds: dmChannelIds,
      events: [
        for (final event in fetched.events)
          if (!isQuietAgentMessage(event.tags)) event,
        ...refill.events,
      ],
      complete: fetched.complete && refill.complete,
    );
    // A read a rebuild has retired never replaces the newer feed's inputs.
    if (generation == _subscriptionGeneration) {
      _feedInputs = inputs;
      // Built with whatever group read has landed, so none is waiting.
      _groupMergeDirty = false;
    }
    return _assembleFeed(inputs);
  }

  /// Reads the group-mention source for the viewer's current groups, on its
  /// own, and merges it into the feed once it lands. A read the groups have
  /// moved on from is dropped, and a newer one made in its place.
  ///
  /// A [quiet] read is a re-read of the same groups: what was read stays
  /// until it lands, and one that fails changes nothing.
  Future<void> _syncGroupMentions(int generation, {bool quiet = false}) async {
    final groups = ref.read(myMentionableGroupsProvider);
    final key = _groupKeyOf(groups);
    final token = ++_groupReadToken;
    if (!quiet) _groupRead = null;
    final result = await _fetchGroupMentions(
      ref.read(relaySessionProvider.notifier),
      groups,
      generation,
    );
    if (generation != _subscriptionGeneration || token != _groupReadToken) {
      return;
    }
    if (quiet && result == null) return;
    _groupRead = (key: key, result: result);
    final held = {for (final e in result?.events ?? <NostrEvent>[]) e.id};
    final missed = _groupLiveIds.any((id) => !held.contains(id));
    _groupLiveIds.clear();
    _mergeGroupMentions();
    if (missed) unawaited(_syncGroupMentions(generation));
  }

  static String _groupKeyOf(GroupMentionScope groups) =>
      (groups.keys.toList()..sort()).join(',');

  /// Rebuilds the published feed with the group mentions read for the
  /// current groups, when that changes it. Before the feed is published, the
  /// merge waits for it.
  void _mergeGroupMentions() {
    if (!ref.mounted) return;
    final inputs = _feedInputs;
    if (inputs == null || !state.hasValue) {
      _groupMergeDirty = true;
      return;
    }
    _groupMergeDirty = false;
    final read = _groupRead;
    if (read == null ||
        read.key != _groupKeyOf(ref.read(myMentionableGroupsProvider))) {
      return;
    }
    final next = _assembleFeed(inputs);
    final current = state.value;
    if (current != null && _sameFeed(current, next)) return;
    state = AsyncData(next);
  }

  static bool _sameFeed(HomeFeedResponse a, HomeFeedResponse b) {
    bool same(List<FeedItem> x, List<FeedItem> y) =>
        x.length == y.length &&
        [for (final i in x) i.id].join(',') ==
            [for (final i in y) i.id].join(',');
    return a.complete == b.complete &&
        same(a.mentions, b.mentions) &&
        same(a.needsAction, b.needsAction) &&
        same(a.activity, b.activity) &&
        same(a.agentActivity, b.agentActivity);
  }

  /// The feed for [inputs] and the group mentions read so far for the
  /// viewer's current groups. A group read still under way adds nothing and
  /// holds nothing up: the mentions already shown stay, and the feed is as
  /// complete as the rest of it. A failed one keeps them too, and the feed
  /// reads as incomplete, never as having none.
  HomeFeedResponse _assembleFeed(_FeedInputs inputs) {
    final myPk = inputs.myPk;
    final groups = ref.read(myMentionableGroupsProvider);
    final read = _groupRead;
    final groupsRead = read != null && read.key == _groupKeyOf(groups);
    final groupMentions = groupsRead ? read.result : null;
    final events = [...inputs.events, ...?groupMentions?.events];

    bool isFromOther(NostrEvent e) =>
        e.pubkey.toLowerCase() != myPk.toLowerCase();
    bool isAddressedToMe(NostrEvent event) => tagsAddress(
      event.tags,
      myPk,
      groups: groups,
      createdAt: event.createdAt,
    );

    const needsActionKinds = {46010, 46011, 46012};
    const agentActivityKinds = {43001, 43002, 43003, 43004, 43005, 43006};
    final dmChannelIdSet = inputs.dmChannelIds.toSet();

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

    // Until a group read lands (or when it failed), the group mentions
    // already shown stay.
    if (groupMentions == null) {
      for (final item in state.value?.mentions ?? const <FeedItem>[]) {
        // Only mentions of groups the viewer is still in, which also leaves
        // out another community's: group ids are its channels.
        if (!readGroupMentionTags(item.tags).any(groups.containsKey)) continue;
        byId.putIfAbsent(item.id, () => item);
      }
    }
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
      complete:
          inputs.complete &&
          (!groupsRead || (groupMentions?.complete ?? false)),
    );
  }

  /// Mentions of the viewer's mentionable [groups] (`#g`), from the earliest
  /// time it joined one when every join time is known, refilled past quiet
  /// agent messages like the `#p` source. Null when the read fails.
  Future<({List<NostrEvent> events, bool complete})?> _fetchGroupMentions(
    RelaySessionNotifier session,
    GroupMentionScope groups,
    int generation,
  ) async {
    if (groups.isEmpty) return (events: const <NostrEvent>[], complete: true);
    final joinedAt = groups.values.toList();
    // A mention from before the viewer joined its group is dropped when the
    // feed is built, so it doesn't count toward the window either.
    final myPk = ref.read(myPubkeyProvider);
    bool counts(NostrEvent event) =>
        !isQuietAgentMessage(event.tags) &&
        (myPk == null ||
            tagsAddress(
              event.tags,
              myPk,
              groups: groups,
              createdAt: event.createdAt,
            ));
    final filter = NostrFilter(
      kinds: groupMentionKinds,
      tags: {'#g': groups.keys.toList()..sort()},
      since: joinedAt.contains(null)
          ? null
          : joinedAt.whereType<int>().reduce(min),
      limit: 50,
    );
    try {
      final fetched = await session.fetchHistory(filter);
      final refill = await _refillPastQuiet(
        session,
        [filter],
        fetched,
        generation,
        counts: counts,
      );
      return (
        events: [
          for (final event in fetched)
            if (counts(event)) event,
          ...refill.events,
        ],
        complete: refill.complete,
      );
    } catch (error) {
      debugPrint('[ActivityNotifier] group mentions failed: $error');
      return null;
    }
  }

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

/// How often Activity reads group mentions again while it follows them live
/// (NIP-LM's periodic read for mentions the relay dropped without a CLOSED).
@visibleForTesting
const groupMentionsRecoveryInterval = Duration(minutes: 5);

final activityProvider =
    AsyncNotifierProvider<ActivityNotifier, HomeFeedResponse>(
      ActivityNotifier.new,
    );

/// What the feed is built from apart from the group mentions: the events its
/// ordinary sources read, the DM channels it covers, and whether every one
/// of those reads completed.
typedef _FeedInputs = ({
  String myPk,
  List<String> dmChannelIds,
  List<NostrEvent> events,
  bool complete,
});
