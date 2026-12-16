import 'dart:collection';

import '../../../shared/read_state/read_state_format.dart';
import '../../../shared/relay/nostr_models.dart';

class ObservedUnreadEvent {
  final String id;
  final int createdAt;
  final String? rootId;
  final bool highPriority;
  final bool countsTowardBadge;

  /// `activity:<channel>` reads this event (see `readByChannelCatchUp`).
  final bool channelCatchUp;

  /// Whether this event adds the channel's attention dot rather than only
  /// bolding it.
  bool get attention => countsTowardBadge;

  /// The event itself when Activity lists it: a DM message, a mention, or a
  /// thread reply that earns attention. Retained in the same bounded registry
  /// as its unread evidence, so eviction and deletion agree.
  final NostrEvent? activityEvent;

  /// Non-quiet message available to the Home recap.
  final NostrEvent? recapEvent;

  const ObservedUnreadEvent({
    required this.id,
    required this.createdAt,
    required this.rootId,
    required this.highPriority,
    required this.countsTowardBadge,
    this.channelCatchUp = false,
    this.activityEvent,
    this.recapEvent,
  });
}

/// Per-channel change stamps for the observed unread registry. Every add,
/// eviction, deletion or clear of a channel's events must [touch] it, so
/// readers can reuse work derived from an unchanged channel.
class ObservedUnreadRevisions {
  int _next = 0;
  int _floor = 0;
  final Map<String, int> _byChannel = {};

  /// Values worked out from a channel's events, dropped whenever those
  /// events change or are cleared, so nothing outlives its evidence.
  final Map<String, Object> derived = {};

  /// Changes whenever [channelId]'s observed events may have changed.
  int of(String channelId) => _byChannel[channelId] ?? _floor;

  void touch(String channelId) {
    _byChannel[channelId] = ++_next;
    derived.remove(channelId);
  }

  void touchAll() {
    _byChannel.clear();
    derived.clear();
    _floor = ++_next;
  }
}

/// Observed unread events by channel, with the stamp that says when a
/// channel's events last changed. Only a view carrying stamps may be
/// memoized against; a plain map is always read in full.
class ObservedUnreadSnapshot
    extends MapBase<String, Map<String, ObservedUnreadEvent>> {
  ObservedUnreadSnapshot(
    this._events,
    this.revisionOf, {
    Map<String, ObservedUnreadEvent> Function(
      String channelId,
      Map<String, ObservedUnreadEvent> events,
    )?
    admit,
  }) : _admit = admit;

  final Map<String, Map<String, ObservedUnreadEvent>> _events;
  final Map<String, ObservedUnreadEvent> Function(
    String channelId,
    Map<String, ObservedUnreadEvent> events,
  )?
  _admit;
  final _admitted = <String, Map<String, ObservedUnreadEvent>>{};

  /// See [ObservedUnreadRevisions.of].
  final int Function(String channelId) revisionOf;

  /// A channel's events, filtered only when read, so a memoized reader that
  /// skips a channel costs nothing for it.
  @override
  Map<String, ObservedUnreadEvent>? operator [](Object? key) {
    if (key is! String) return null;
    final events = _events[key];
    if (events == null) return null;
    return _admitted[key] ??= UnmodifiableMapView(
      _admit?.call(key, events) ?? events,
    );
  }

  @override
  Iterable<String> get keys => _events.keys;

  @override
  bool containsKey(Object? key) => _events.containsKey(key);

  @override
  void operator []=(String key, Map<String, ObservedUnreadEvent> value) =>
      throw UnsupportedError('Observed unread events are read-only.');

  @override
  void clear() =>
      throw UnsupportedError('Observed unread events are read-only.');

  @override
  Map<String, ObservedUnreadEvent>? remove(Object? key) =>
      throw UnsupportedError('Observed unread events are read-only.');
}

ObservedUnreadEvent makeObservedUnreadEvent({
  required String id,
  required int createdAt,
  required String? rootId,
  required bool highPriority,
  required String? channelType,
  required bool isThreadedReply,
  bool isBroadcast = false,
  NostrEvent? activityEvent,
  NostrEvent? recapEvent,
}) {
  final isDm = channelType == 'dm';
  return ObservedUnreadEvent(
    id: id,
    createdAt: createdAt,
    rootId: rootId,
    highPriority: highPriority,
    countsTowardBadge: isDm || isThreadedReply || highPriority,
    channelCatchUp: readByChannelCatchUp(
      isDm: isDm,
      // A broadcast is read only by its own mark, like any reply, even when
      // it counts as ordinary unread.
      isReply: isThreadedReply || isBroadcast,
      highPriority: highPriority,
    ),
    activityEvent: activityEvent,
    recapEvent: recapEvent,
  );
}

bool recordObservedUnreadEvent(
  Map<String, Map<String, ObservedUnreadEvent>> eventsByChannel,
  String channelId,
  ObservedUnreadEvent event,
  int limit, {
  bool replace = false,
}) {
  final eventsById = eventsByChannel.putIfAbsent(channelId, () => {});
  final kept = eventsById[event.id];
  if (kept != null) {
    // An event already kept is never dropped. With [replace] it is kept as
    // judged again, when that changes whether it earns attention.
    if (!replace || kept.highPriority == event.highPriority) return false;
    eventsById[event.id] = event;
    return true;
  }

  eventsById[event.id] = event;
  if (eventsById.length <= limit) return true;

  String? oldestId;
  int? oldestCreatedAt;
  for (final event in eventsById.values) {
    if (oldestCreatedAt == null || event.createdAt < oldestCreatedAt) {
      oldestCreatedAt = event.createdAt;
      oldestId = event.id;
    }
  }
  if (oldestId != null) {
    eventsById.remove(oldestId);
  }
  return true;
}

/// The newest marker that reads `event` in `channelId`. `markerOf` looks up
/// a read-state context by key.
int? observedUnreadEventReadAt(
  ObservedUnreadEvent event,
  String channelId,
  int? Function(String contextId) markerOf,
) {
  final rootId = event.rootId;
  return maxReadAt([
    markerOf(channelId),
    markerOf(msgContextKey(event.id)),
    if (rootId != null) ...[
      markerOf(threadContextKey(rootId)),
      markerOf(threadActivityContextKey(rootId)),
    ],
    if (event.channelCatchUp) markerOf(activityContextKey(channelId)),
  ]);
}
