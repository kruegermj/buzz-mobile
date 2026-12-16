part of 'activity_provider.dart';

/// A group mention from before the viewer joined the group: it names a
/// group of the viewer's and does not address it (see [tagsAddress]).
bool _beforeJoin(NostrEvent event, String myPk, GroupMentionScope groups) =>
    readGroupMentionTags(event.tags).any(groups.containsKey) &&
    !tagsAddress(event.tags, myPk, groups: groups, createdAt: event.createdAt);

/// Newest first, ties by ascending id: the relay's history order.
List<NostrEvent> _relayOrder(List<NostrEvent> events) => events
  ..sort((a, b) {
    final time = b.createdAt.compareTo(a.createdAt);
    return time != 0 ? time : a.id.compareTo(b.id);
  });

bool _matchesFilter(NostrFilter filter, int kind, List<List<String>> tags) {
  if (!filter.kinds.contains(kind)) return false;
  for (final MapEntry(:key, :value) in filter.tags.entries) {
    final name = key.startsWith('#') ? key.substring(1) : key;
    if (!tags.any(
      (tag) => tag.length > 1 && tag[0] == name && value.contains(tag[1]),
    )) {
      return false;
    }
  }
  return true;
}

/// The feed's history reads, in the notifier's own generation.
extension _ActivityHistoryReads on ActivityNotifier {
  /// Quiet agent messages still count against each filter's relay limit, so a
  /// window full of them can hide older items. For each filter, rebuilds its
  /// own window from the batched result (the bridge concatenates every
  /// filter's newest `limit` matches), then pages past a window that lost
  /// items to the quiet filter, a few pages at most, refilling only up to the
  /// original limit. Returns the non-quiet events found on those pages, and
  /// whether every page read succeeded. Only an event that [counts] for the
  /// filter (by default, one that isn't quiet) fills its window and is returned.
  ///
  /// A filter in [unread] was not read at all: its window is the newest of
  /// [previous] (the events of the feed shown) that it matches and that
  /// [counts] for it, and nothing is paged. A page that fails to read leaves what is older than the page
  /// before it unresolved: [previous] fills it, within what is left of the
  /// filter's window. Both go through the same windows and [counts] as a read.
  Future<({List<NostrEvent> events, bool complete, List<NostrFilter> failed})>
  _refillPastQuiet(
    RelaySessionNotifier session,
    List<NostrFilter> filters,
    List<NostrEvent> fetched,
    int generation, {
    bool Function(NostrFilter filter, NostrEvent event)? counts,
    List<NostrFilter> unread = const [],
    List<NostrEvent> previous = const [],
  }) async {
    bool counted(NostrFilter filter, NostrEvent event) =>
        counts?.call(filter, event) ?? !isQuietAgentMessage(event.tags);
    const maxPages = 3;
    final found = <NostrEvent>[];
    final failed = <NostrFilter>[];
    var complete = true;
    for (final filter in filters) {
      if (unread.contains(filter)) {
        // One entry per event, those that count first: the newest of them
        // fill the window, as on a read.
        final ids = <String>{};
        found.addAll(
          _relayOrder([
            for (final event in previous)
              if (_matchesFilter(filter, event.kind, event.tags) &&
                  counted(filter, event) &&
                  ids.add(event.id))
                event,
          ]).take(filter.limit),
        );
        continue;
      }
      final seen = <String>{};
      // Only the retained window is marked seen: matches past the cap came
      // from overlapping sources and may still belong on a later page.
      List<NostrEvent> window(Iterable<NostrEvent> events) {
        final ids = <String>{};
        final kept = _relayOrder([
          for (final event in events)
            if (_matchesFilter(filter, event.kind, event.tags) &&
                !seen.contains(event.id) &&
                ids.add(event.id))
              event,
        ]).take(filter.limit).toList();
        seen.addAll(kept.map((event) => event.id));
        return kept;
      }

      var page = window(fetched);
      var visible = page.where((event) => counted(filter, event)).length;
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
        if (!next.complete) {
          failed.add(filter);
          // Older than the page that could not be read, as the relay orders.
          final olderIds = <String>{};
          final older = _relayOrder([
            for (final event in previous)
              if (_matchesFilter(filter, event.kind, event.tags) &&
                  !seen.contains(event.id) &&
                  olderIds.add(event.id) &&
                  (event.createdAt < last.createdAt ||
                      (event.createdAt == last.createdAt &&
                          event.id.compareTo(last.id) > 0)) &&
                  counted(filter, event))
                event,
          ]).take(filter.limit - visible).toList();
          found.addAll(older);
          break;
        }
        page = window(next.events);
        final kept = page
            .where((event) => counted(filter, event))
            .take(filter.limit - visible)
            .toList();
        found.addAll(kept);
        visible += kept.length;
      }
    }
    return (events: found, complete: complete, failed: failed);
  }

  /// The events for [filters], and whether every filter was read. A filter
  /// whose HTTP and websocket reads both fail contributes no events.
  Future<({List<NostrEvent> events, bool complete, List<NostrFilter> failed})>
  _queryWithWebSocketFallback(
    RelaySessionNotifier session,
    List<NostrFilter> filters,
    int generation,
  ) async {
    // The session notifier survives community changes. A refill or fallback
    // must never submit the old member and DM filters to its new relay.
    const retired = (
      events: <NostrEvent>[],
      complete: false,
      failed: <NostrFilter>[],
    );
    if (generation != _subscriptionGeneration) return retired;
    try {
      return (
        events: await session.queryRelay(filters),
        complete: true,
        failed: const <NostrFilter>[],
      );
    } catch (error) {
      if (generation != _subscriptionGeneration) return retired;
      debugPrint(
        '[ActivityNotifier] batched history query failed; '
        'using bounded websocket fallback: $error',
      );
    }

    const fallbackConcurrency = 4;
    final events = <NostrEvent>[];
    final failed = <NostrFilter>[];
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
            failed.add(filter);
            return const <NostrEvent>[];
          }
        }),
      );
      for (final result in results) {
        events.addAll(result);
      }
    }
    return (events: events, complete: complete, failed: failed);
  }
}
