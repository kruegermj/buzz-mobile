part of '../compose_bar.dart';

/// What an add attempt left undone: who is still a non-member, and why.
@immutable
class _NonMemberAddOutcome {
  final List<String> notAdded;
  final List<String> errors;

  const _NonMemberAddOutcome({required this.notAdded, required this.errors});

  static const empty = _NonMemberAddOutcome(notAdded: [], errors: []);
}

/// Adds mentioned non-members to the channel before a send.
///
/// Agents are added silently with the `bot` role; humans are only passed here
/// after they have been explicitly invited from the mention prompt.
///
/// A rejection is reported, never thrown: the send is fire-and-forget, so an
/// escaping error would drop the message with nothing shown. [StateError] still
/// propagates — a community switch must cancel the whole send.
Future<_NonMemberAddOutcome> _addMentionedNonMembers(
  ChannelActions channelActions, {
  required String channelId,
  required List<String> agentPubkeys,
  required List<String> humanPubkeys,
  required bool canAddMembers,
}) async {
  final pending = [
    if (agentPubkeys.isNotEmpty) (agentPubkeys, 'bot'),
    if (humanPubkeys.isNotEmpty) (humanPubkeys, 'member'),
  ];
  if (pending.isEmpty) return _NonMemberAddOutcome.empty;

  // A non-member cannot add anyone to a private channel: skip the doomed
  // kind:9000 rather than trading it for a relay rejection.
  if (!canAddMembers) {
    return _NonMemberAddOutcome(
      notAdded: [for (final (pubkeys, _) in pending) ...pubkeys],
      errors: const [privateChannelAddDeniedMessage],
    );
  }

  final notAdded = <String>[];
  final errors = <String>[];
  for (final (pubkeys, role) in pending) {
    try {
      await channelActions.addMembers(
        channelId: channelId,
        pubkeys: pubkeys,
        role: role,
      );
    } on StateError {
      rethrow;
    } catch (error) {
      notAdded.addAll(
        error is AddMembersException ? error.failures.keys : pubkeys,
      );
      errors.add(_composeSendErrorMessage(error));
    }
  }
  return _NonMemberAddOutcome(notAdded: notAdded, errors: errors);
}

/// Mentioned identities that aren't in the channel yet, plus whether the sender
/// is allowed to add them at all.
@immutable
class _NonMemberMentionScan {
  final String channelId;

  /// Mentioned people and agents outside the channel, in draft order.
  final List<MentionCandidate> outside;
  final bool canAddMembers;

  /// Whether the destination is a DM. Nobody can be added to a DM, so its
  /// outside people are sent as references without a prompt.
  final bool isDm;

  /// The send's mentions as of the end of the scan, with any group the
  /// relay stopped offering meanwhile kept as text ([_withCurrentGroups]).
  final List<MentionCandidate> mentions;

  /// Each mentioned group with members outside the channel, and who they
  /// are. The group's `g` tag still goes out; inviting adds them.
  final List<({String id, String label, List<String> pubkeys})> groupsOutside;

  /// Each picked group's members, by group id, as read for the reach check
  /// ([checkReach]).
  final Map<String, Set<String>> groupMembers;

  /// The sender, whom the relay leaves out when it expands a group to its
  /// members: the sender counts toward the limit only when named directly.
  final String? sender;

  const _NonMemberMentionScan({
    required this.mentions,
    required this.sender,
    required this.channelId,
    required this.outside,
    required this.canAddMembers,
    required this.isDm,
    this.groupsOutside = const [],
    this.groupMembers = const {},
  });

  /// Throws [MentionTagException] when the people [outgoing] notifies, its
  /// direct recipients and the members of its groups, are too many. Run
  /// after the outside choice: someone sent as a reference notifies no one.
  void checkReach(_OutgoingMentions outgoing) => checkMentionReach(
    outgoing.pubkeys,
    [for (final id in outgoing.groupIds) groupMembers[id] ?? const {}],
    sender: sender,
  );

  bool get anyOutside => outside.isNotEmpty || groupsOutside.isNotEmpty;

  /// Who the prompt names: each person or agent, then each group by how
  /// many of its members are outside.
  List<String> get promptNames => [
    for (final candidate in outside) candidate.label,
    for (final group in groupsOutside)
      group.pubkeys.length == 1
          ? '1 member of ${group.label}'
          : '${group.pubkeys.length} members of ${group.label}',
  ];
}

/// A mentioned group whose members can't be read offline.
class _GroupReachUnknown implements Exception {
  final String handle;
  const _GroupReachUnknown(this.handle);
}

/// Why the members check before a send failed: too many people mentioned,
/// a group whose members can't be read offline, or a roster that could not
/// be read.
String _scanFailureMessage(Object error) => switch (error) {
  MentionTagException() => 'Not sent. $error.',
  _GroupReachUnknown(:final handle) => 'Not sent. Connect to mention @$handle.',
  _ => 'Not sent. Couldn’t check members.',
};

/// Resolves which mentioned identities are non-members, and whether this
/// identity may add them (see [Channel.canAddMembers]). A DM's participant set
/// is fixed at creation, so nobody outside it can be added.
Future<_NonMemberMentionScan> _scanNonMemberMentions(
  WidgetRef ref, {
  required String channelId,
  required List<MentionCandidate> selectedMentions,
  required String? currentPubkey,
  List<ChannelMember>? draftMembers,
  bool queuesOffline = false,
}) async {
  // A group's `g` tag reaches its members; those outside the channel are
  // asked about below, and every member counts toward the recipient limit
  // once the outside choice is made ([_NonMemberMentionScan.checkReach]).
  final requested = selectedMentions;
  // The relay refuses more than 32 distinct groups in one event: said before
  // anything is read or anyone is asked about.
  checkMentionedGroups([for (final m in requested) ?m.groupId]);
  // The relay refuses a group it turned off since the picker read it: the
  // ones the viewer is not in are read once more before anything is decided.
  await refreshOutsideGroups(ref.read, [
    for (final candidate in selectedMentions) ?candidate.groupId,
  ]);
  selectedMentions = _withCurrentGroups(ref.read, selectedMentions);
  final groupPicks = [
    for (final candidate in selectedMentions)
      if (candidate.isGroup) candidate,
  ];
  // A group pick kept as text (see [_restoredGroupCandidates]) is no one.
  selectedMentions = [
    for (final candidate in selectedMentions)
      if (groupIdOfMentionKey(candidate.pubkey) == null) candidate,
  ];
  // Rosters in parallel. Offline, a group whose roster this phone never read
  // reads as empty; its reach can't be checked, so the send waits for a
  // connection rather than queueing a message that may reach too many.
  // Held while they load: nothing else watches a group's roster, and one
  // with no listener can be disposed before its read is answered.
  final holds = [
    for (final group in groupPicks)
      ref.listenManual(channelMembersProvider(group.groupId!), (_, _) {}),
  ];
  final List<Set<String>> rosters;
  try {
    rosters = await Future.wait([
      for (final group in groupPicks)
        ref
            .read(channelMembersProvider(group.groupId!).future)
            .then(
              (members) => {
                for (final member in members) member.pubkey.toLowerCase(),
              },
            ),
    ]);
  } finally {
    for (final hold in holds) {
      hold.close();
    }
  }
  for (final (i, group) in groupPicks.indexed) {
    if (rosters[i].isEmpty &&
        ref.read(relaySessionProvider).status != SessionStatus.connected) {
      throw _GroupReachUnknown(group.label);
    }
  }
  final groupMembers = {
    for (final (i, group) in groupPicks.indexed) group.groupId!: rosters[i],
  };
  // Checked again after the reads: a group turned off meanwhile sends as
  // text.
  final mentions = _withCurrentGroups(ref.read, requested);
  if (draftMembers != null) {
    return _NonMemberMentionScan(
      mentions: mentions,
      sender: currentPubkey,
      channelId: channelId,
      outside: selectedMentions
          .where(
            (candidate) => !draftMembers.any(
              (member) => member.pubkey == candidate.pubkey,
            ),
          )
          .toList(),
      canAddMembers: false,
      isDm: true,
      groupMembers: groupMembers,
    );
  }

  final none = _NonMemberMentionScan(
    mentions: mentions,
    sender: currentPubkey,
    channelId: channelId,
    outside: const [],
    canAddMembers: true,
    isDm: false,
    groupMembers: groupMembers,
  );
  if (selectedMentions.isEmpty && groupPicks.isEmpty) return none;

  // A DM opened ahead of a reloading list is found without waiting for it.
  final channel =
      ref.read(channelsProvider.notifier).channelById(channelId) ??
      (await ref.read(
        channelsProvider.future,
      )).firstWhere((candidate) => candidate.id == channelId);

  // A DM decides who is inside it the way its send does: by current
  // membership, or by the channel metadata when membership is unavailable.
  // A channel needs its membership; a failure here reaches the send, which
  // reports it and keeps the draft.
  List<ChannelMember> members;
  if (channel.isDm) {
    try {
      members = await ref.read(channelMembersProvider(channelId).future);
    } catch (_) {
      members = const [];
    }
  } else {
    members = await ref.read(channelMembersProvider(channelId).future);
    // Offline without a saved roster, nobody is known to be outside. The
    // queued send checks membership when it is delivered.
    if (queuesOffline &&
        members.isEmpty &&
        ref.read(relaySessionProvider).status != SessionStatus.connected) {
      return none;
    }
  }
  final memberPubkeys = {
    if (channel.isDm)
      for (final pubkey in dmParticipantPubkeys(channel, members))
        pubkey.toLowerCase()
    else
      for (final member in members) member.pubkey.toLowerCase(),
  };
  String? selfRole;
  if (currentPubkey != null) {
    final self = currentPubkey.toLowerCase();
    for (final member in members) {
      if (member.pubkey.toLowerCase() == self) {
        selfRole = member.role;
        break;
      }
    }
  }

  final outside = <MentionCandidate>[];
  final seen = <String>{};
  for (final candidate in selectedMentions) {
    final pubkey = candidate.pubkey.toLowerCase();
    if (memberPubkeys.contains(pubkey) || !seen.add(pubkey)) continue;
    outside.add(candidate);
  }
  // A group's members outside the channel, each asked about once, never the
  // sender or someone already named on their own.
  final self = currentPubkey?.toLowerCase();
  final groupsOutside = <({String id, String label, List<String> pubkeys})>[];
  // Only groups still sent as groups: one turned off during the reads is
  // text, and nobody is invited for it.
  final stillGroups = {for (final m in mentions) ?m.groupId};
  for (final (i, group) in groupPicks.indexed) {
    if (!stillGroups.contains(group.groupId)) continue;
    final missing = [
      for (final pubkey in rosters[i])
        if (!memberPubkeys.contains(pubkey) && pubkey != self)
          if (seen.add(pubkey)) pubkey,
    ];
    if (missing.isNotEmpty) {
      groupsOutside.add((
        id: group.groupId!,
        label: '@${group.label}',
        pubkeys: missing,
      ));
    }
  }

  return _NonMemberMentionScan(
    mentions: mentions,
    sender: currentPubkey,
    channelId: channelId,
    outside: outside,
    canAddMembers: channel.canAddMembers(selfRole),
    isDm: channel.isDm,
    groupsOutside: groupsOutside,
    groupMembers: groupMembers,
  );
}

/// Reads a provider: a widget's `ref.read`, or a container's `read`, which
/// outlives the widget while a send waits on an upload.
typedef _Read = T Function<T>(ProviderListenable<T> provider);

/// The mentionable groups a restored draft's group picks still name, so
/// the send revalidates them as it does people. While the relay's document
/// or the group list is still being read (or never was, offline since
/// launch), a saved pick stands as saved. Once both are read, a pick for a
/// group the relay no longer offers, or for a relay without group mentions,
/// is kept as plain `@handle` text and sends no `g` tag.
List<MentionCandidate> _restoredGroupCandidates(
  _Read read,
  List<_ComposerMention> mentions,
) {
  if (!mentions.any((m) => m.candidate.requiresRevalidation)) return const [];
  final groups = read(mentionableGroupsProvider);
  final settled = _groupMentionsSettled(read);
  return [
    for (final m in mentions)
      if (m.candidate.requiresRevalidation)
        if (groupIdOfMentionKey(m.candidate.pubkey) case final id?)
          if (groups.value?[id] case final group?)
            MentionCandidate.group(group)
          else
            MentionCandidate(
              pubkey: m.candidate.pubkey,
              displayName: m.candidate.displayName,
              // Unsettled: sent as saved. Settled: text only.
              groupId: settled ? null : id,
            ),
  ];
}

/// Whether the relay's document and, when it routes group mentions, the
/// group list have been read, so a group missing from them is known gone.
bool _groupMentionsSettled(_Read read) {
  final relay = read(mentionableGroupsRelayProvider);
  final groups = read(mentionableGroupsProvider);
  return relay.hasValue &&
      !relay.isLoading &&
      (relay.value == null || (groups.hasValue && !groups.isLoading));
}

/// The ids among [ids] of groups the relay no longer offers, once that is
/// known (see [_groupMentionsSettled]).
Set<String> _vanishedGroups(_Read read, Iterable<String> ids) {
  if (ids.isEmpty || !_groupMentionsSettled(read)) return const {};
  final groups = read(mentionableGroupsProvider).value ?? const {};
  return {
    for (final id in ids)
      if (!groups.containsKey(id)) id,
  };
}

/// [mentions] with each group pick the relay no longer offers kept as
/// plain `@handle` text, as a restored pick is (see
/// [_restoredGroupCandidates]): a group turned off while its chip sat in
/// the composer sends no `g` tag.
List<MentionCandidate> _withCurrentGroups(
  _Read read,
  List<MentionCandidate> mentions,
) {
  final gone = _vanishedGroups(read, [for (final m in mentions) ?m.groupId]);
  if (gone.isEmpty) return mentions;
  return [
    for (final m in mentions)
      if (gone.contains(m.groupId))
        MentionCandidate(pubkey: m.pubkey, displayName: m.displayName)
      else
        m,
  ];
}

/// The p-tags and `mention` reference tags an outgoing message should carry.
///
/// Anyone who ends up *not* added is demoted from a p-tag to a reference tag so
/// their name still renders without notifying a non-member — mirrors desktop's
/// `mergeOutgoingTagsWithReferenceMentions`.
class _OutgoingMentions {
  List<String> pubkeys;
  final List<List<String>> referenceTags = [];
  List<MentionCandidate> _invited = const [];
  // Who inviting adds for each group, by group id.
  Map<String, List<String>> _invitedGroupMembers = const {};

  /// A picked group is no one's key: it is sent as its `g` tag, beside the
  /// references, and counted with the recipients when the send writes them.
  _OutgoingMentions(List<MentionCandidate> selectedMentions)
    : pubkeys = <String>{
        for (final candidate in selectedMentions)
          if (groupIdOfMentionKey(candidate.pubkey) == null)
            candidate.pubkey.toLowerCase(),
      }.toList() {
    referenceTags.addAll([
      for (final id in <String>{
        for (final candidate in selectedMentions) ?candidate.groupId,
      })
        ['g', id],
    ]);
  }

  /// The groups sent as `g` tags.
  Iterable<String> get groupIds => [
    for (final tag in referenceTags)
      if (tag[0] == 'g') tag[1],
  ];

  void demote(Iterable<String> demoted) {
    final excluded = {for (final pubkey in demoted) pubkey.toLowerCase()};
    if (excluded.isEmpty) return;
    pubkeys = [
      for (final pubkey in pubkeys)
        if (!excluded.contains(pubkey)) pubkey,
    ];
    referenceTags.addAll([
      for (final pubkey in excluded) ['mention', pubkey],
    ]);
  }

  /// Applies the mention prompt's outcome: invite everyone outside, or send
  /// with them as references. Agents and people are treated the same. A
  /// group's members outside are invited too, or left out: its `g` tag goes
  /// either way and adds no reference per member.
  void resolveOutsideChoice(
    _NonMemberMentionChoice choice,
    _NonMemberMentionScan scan,
  ) {
    switch (choice) {
      case _NonMemberMentionChoice.invite:
        _invited = scan.outside;
        _invitedGroupMembers = {
          for (final group in scan.groupsOutside) group.id: group.pubkeys,
        };
      case _NonMemberMentionChoice.sendWithoutInviting:
        demote([for (final candidate in scan.outside) candidate.pubkey]);
    }
  }

  /// Drops each group the relay stopped offering since the scan, as a send
  /// that waited on a prompt or an upload may find: its `g` tag goes, and so
  /// do the people invited only for it, so nobody is added for a mention the
  /// relay would refuse. Run right before the first add. Every group tied to
  /// an invite, the viewer's own included, is read afresh from the relay's
  /// writer pool for it: a cache can be stale, and a replica can lag. When
  /// that read fails the send stops with the draft kept, rather than invite
  /// people for a `g` tag the relay may refuse.
  Future<void> dropVanishedGroups(_Read read) async {
    final invited = _invitedGroupMembers.keys.toSet();
    final live = await readMentionableNow(read, invited);
    if (live == null) throw StateError('Couldn’t check members.');
    final gone = {
      ..._vanishedGroups(read, groupIds),
      ...invited.difference(live),
    };
    if (gone.isEmpty) return;
    referenceTags.removeWhere((tag) => tag[0] == 'g' && gone.contains(tag[1]));
    _invitedGroupMembers = {
      for (final entry in _invitedGroupMembers.entries)
        if (!gone.contains(entry.key)) entry.key: entry.value,
    };
  }

  /// Adds the scanned non-members, demoting and reporting whatever didn't land.
  Future<void> addNonMembers(
    ChannelActions channelActions, {
    required _NonMemberMentionScan scan,
    required ScaffoldMessengerState? messenger,
  }) async {
    final outcome = await _addMentionedNonMembers(
      channelActions,
      channelId: scan.channelId,
      agentPubkeys: [
        for (final candidate in _invited)
          if (candidate.isAgent) candidate.pubkey.toLowerCase(),
      ],
      humanPubkeys: [
        for (final candidate in _invited)
          if (!candidate.isAgent) candidate.pubkey.toLowerCase(),
        for (final members in _invitedGroupMembers.values) ...members,
      ],
      canAddMembers: scan.canAddMembers,
    );
    final groupMembers = {
      for (final members in _invitedGroupMembers.values) ...members,
    };
    demote([
      for (final pubkey in outcome.notAdded)
        if (!groupMembers.contains(pubkey)) pubkey,
    ]);
    if (outcome.errors.isNotEmpty) {
      messenger?.showFeedbackSnackBar(
        SnackBar(content: Text(outcome.errors.join(' '))),
        kind: ToastKind.error,
      );
    }
  }
}

/// Checks who a send mentions and asks about those outside the channel:
/// scans the mentions, prompts "Invite" / "Do nothing" for anyone outside
/// (portable mention rules, section 7), and checks how many people the
/// message reaches once that choice is made. Null when the send stops, the
/// reason shown or the prompt dismissed: nothing was sent and the draft is
/// untouched. A DM sends outside people as references without asking, since
/// nobody can be added to one.
Future<({_NonMemberMentionScan scan, _OutgoingMentions outgoing})?>
_scanAndChooseMentions(
  BuildContext context,
  WidgetRef ref, {
  required String channelId,
  required List<MentionCandidate> selectedMentions,
  required String? currentPubkey,
  required List<ChannelMember>? draftMembers,
  required bool queuesOffline,
  required VoidCallback retrySend,
}) async {
  final _NonMemberMentionScan scan;
  try {
    scan = await _scanNonMemberMentions(
      ref,
      channelId: channelId,
      selectedMentions: selectedMentions,
      currentPubkey: currentPubkey,
      draftMembers: draftMembers,
      queuesOffline: queuesOffline,
    );
  } catch (error) {
    if (context.mounted) {
      showBuzzToast(
        context,
        _scanFailureMessage(error),
        kind: ToastKind.error,
        // A failed roster read is worth another try; a mention limit is not.
        onRetry: error is MentionTagException ? null : retrySend,
      );
    }
    return null;
  }
  final outgoing = _OutgoingMentions(scan.mentions);
  if (scan.anyOutside && scan.isDm) {
    outgoing.resolveOutsideChoice(
      _NonMemberMentionChoice.sendWithoutInviting,
      scan,
    );
  } else if (scan.anyOutside) {
    if (!context.mounted) return null;
    final choice = await _promptNonMemberMention(
      context,
      names: scan.promptNames,
      canInvite: scan.canAddMembers,
    );
    if (choice == null) return null; // Dismissed.
    outgoing.resolveOutsideChoice(choice, scan);
  }
  try {
    scan.checkReach(outgoing);
  } on MentionTagException catch (error) {
    if (context.mounted) {
      showBuzzToast(context, _scanFailureMessage(error), kind: ToastKind.error);
    }
    return null;
  }
  return (scan: scan, outgoing: outgoing);
}
