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
  /// are: the group's own, not those named directly. Someone in two groups is
  /// listed under both, and invited once. The group's `g` tag still goes out.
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

/// The relay's document has not been read, so whether it routes group
/// mentions is not known. Reported as any failed check of members.
class _GroupSupportUnknown implements Exception {
  const _GroupSupportUnknown();
}

/// Retry for a send that waits on the relay's document: the document is read
/// again at once (or the read already out is joined), then the send is, if the
/// draft is still the one that failed ([applies], checked at the tap and again
/// when the read is back): a send reads the editor afresh, so a draft written
/// since would go out unsubmitted.
Future<void> _readRelayDocumentThen(
  BuildContext context,
  WidgetRef ref,
  VoidCallback send,
  bool Function() applies,
) async {
  if (!applies()) return;
  try {
    await ref.read(verifiedProfilesProvider.notifier).refreshRelayDocument();
  } catch (error) {
    debugPrint('[CommunityGroups] relay document read failed: $error');
  }
  if (context.mounted && applies()) send();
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
  // Whether the relay routes group mentions at all is not known until its
  // document is read (or if it never could be): a `g` tag sent before that
  // may be one the relay was turned off for. The send fails as any other,
  // keeping the draft, and Retry sends it once the document is read.
  if (requested.any((m) => m.groupId != null) &&
      !_groupSupportKnown(ref.read)) {
    throw const _GroupSupportUnknown();
  }
  // The relay rejects an event whose `g` tag names a group turned off since
  // the picker (or the channel list) read it: every group the send names is
  // read once more before the prompt, which shows who inviting adds, and one
  // the relay no longer offers goes as text. A refused send is then just a
  // failed one: sending again reads the groups again.
  final verdicts = await readNamedGroups(ref.read, [
    for (final candidate in selectedMentions) ?candidate.groupId,
  ]);
  selectedMentions = _withCurrentGroups(ref.read, selectedMentions, verdicts);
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
  final mentions = _withCurrentGroups(ref.read, requested, verdicts);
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
  // A group's own members outside the channel, never the sender or someone
  // already named on their own.
  final self = currentPubkey?.toLowerCase();
  final named = {...seen};
  final groupsOutside = <({String id, String label, List<String> pubkeys})>[];
  // Only groups still sent as groups: one turned off during the reads is
  // text, and nobody is invited for it.
  final stillGroups = {for (final m in mentions) ?m.groupId};
  for (final (i, group) in groupPicks.indexed) {
    if (!stillGroups.contains(group.groupId)) continue;
    final missing = [
      for (final pubkey in rosters[i])
        if (!memberPubkeys.contains(pubkey) &&
            pubkey != self &&
            !named.contains(pubkey))
          pubkey,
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
/// the send revalidates them as it does people. A pick for a group the groups
/// known list keeps that group's details; any other keeps its saved id. None
/// is dropped here: the send reads every group it names before judging it
/// ([_withCurrentGroups]), and falls back to the groups known only when that
/// read was unavailable.
List<MentionCandidate> _restoredGroupCandidates(
  _Read read,
  List<_ComposerMention> mentions,
) {
  if (!mentions.any((m) => m.candidate.requiresRevalidation)) return const [];
  final groups = read(mentionableGroupsProvider);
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
              // Kept whatever is known: the send reads the group before it
              // is judged (see [_withCurrentGroups]).
              groupId: id,
            ),
  ];
}

/// Whether the relay's document has been read, so that it is known whether it
/// routes group mentions.
bool _groupSupportKnown(_Read read) {
  final relay = read(mentionableGroupsRelayProvider);
  return relay.hasValue && !relay.isLoading;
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

/// [mentions] with each group pick the relay no longer offers kept as plain
/// `@handle` text, as a restored pick is (see [_restoredGroupCandidates]): a
/// group turned off while its chip sat in the composer sends no `g` tag. A
/// group the read for this send checked is judged by its [verdicts]; only the
/// rest are judged from the groups known (see [_vanishedGroups]).
List<MentionCandidate> _withCurrentGroups(
  _Read read,
  List<MentionCandidate> mentions,
  Map<String, bool> verdicts,
) {
  final unchecked = [
    for (final m in mentions)
      if (m.groupId case final id? when !verdicts.containsKey(id)) id,
  ];
  final gone = {
    for (final MapEntry(:key, :value) in verdicts.entries)
      if (!value) key,
    ..._vanishedGroups(read, unchecked),
  };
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

  /// Applies the mention prompt's outcome: invite everyone the prompt showed,
  /// or send with them as references. Agents and people are treated the same.
  /// A group's members outside are invited too, or left out: its `g` tag goes
  /// either way and adds no reference per member. Whoever was confirmed is
  /// invited as shown, even if a group was turned off since. The relay then
  /// rejects the event for that `g` tag: the send fails as any other, the
  /// draft comes back, and the people confirmed stay added. The next send
  /// reads the groups again and sends those turned off as text.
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
      // Each person once, however many of the groups (or mentions) name them.
      humanPubkeys: {
        for (final candidate in _invited)
          if (!candidate.isAgent) candidate.pubkey.toLowerCase(),
        for (final members in _invitedGroupMembers.values) ...members,
      }.toList(),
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
  required int Function() draftRevision,
  required int submittedRevision,
}) async {
  // Whether the draft is still the one this send was made of. A check that
  // outlived its draft says nothing of it: no prompt, no toast, and a Retry it
  // offered sends nothing for another draft.
  bool applies() => draftRevision() == submittedRevision;
  void retryIfApplies(VoidCallback retry) {
    if (applies()) retry();
  }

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
    if (context.mounted && applies()) {
      showBuzzToast(
        context,
        _scanFailureMessage(error),
        kind: ToastKind.error,
        // A failed roster read is worth another try; a mention limit is not.
        onRetry: error is MentionTagException
            ? null
            : error is _GroupSupportUnknown
            ? () => unawaited(
                _readRelayDocumentThen(context, ref, retrySend, applies),
              )
            : () => retryIfApplies(retrySend),
      );
    }
    return null;
  }
  if (!context.mounted || !applies()) return null;
  final outgoing = _OutgoingMentions(scan.mentions);
  if (scan.anyOutside && scan.isDm) {
    outgoing.resolveOutsideChoice(
      _NonMemberMentionChoice.sendWithoutInviting,
      scan,
    );
  } else if (scan.anyOutside) {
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
    if (context.mounted && applies()) {
      showBuzzToast(context, _scanFailureMessage(error), kind: ToastKind.error);
    }
    return null;
  }
  return (scan: scan, outgoing: outgoing);
}
