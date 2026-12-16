import 'package:buzz/features/channels/mentions/mention_candidates_provider.dart';
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:flutter_test/flutter_test.dart';

NostrEvent _meta(List<List<String>> tags) => NostrEvent(
  id: 'e' * 64,
  pubkey: 'r' * 64,
  createdAt: 1,
  kind: 39000,
  tags: tags,
  content: '',
  sig: 's' * 128,
);

const _engId = 'abcdef01-2222-4222-8222-abcdefabcdef';

void main() {
  test(
    'a group is mentionable only with the flag, a handle and no archive',
    () {
      final base = [
        ['d', _engId],
        ['t', 'group'],
        ['name', 'Engineering'],
        ['handle', 'eng'],
      ];
      for (final (tags, expected) in [
        (
          [
            ...base,
            ['mentionable'],
          ],
          const MentionableGroup(
            id: _engId,
            handle: 'eng',
            name: 'Engineering',
          ),
        ),
        // Off by default: no flag, no group.
        (base, null),
        // Only channels of type group.
        (
          [
            for (final tag in base)
              if (tag[0] != 't') tag,
            ['t', 'stream'],
            ['mentionable'],
          ],
          null,
        ),
        // The relay's query label after the type is fine; an older channel
        // whose first `t` is only that label is not a group.
        (
          [
            ...base,
            ['t', 'mentionable'],
            ['mentionable'],
          ],
          const MentionableGroup(
            id: _engId,
            handle: 'eng',
            name: 'Engineering',
          ),
        ),
        (
          [
            ['t', 'mentionable'],
            ...base,
            ['mentionable'],
          ],
          null,
        ),
        (
          [
            ...base,
            ['mentionable'],
            ['archived', 'true'],
          ],
          null,
        ),
        // A handle outside lowercase [a-z0-9-]{1,64} is not one.
        for (final handle in ['Eng', 'e ng', '', 'a' * 65])
          (
            [
              for (final tag in base)
                if (tag[0] != 'handle') tag,
              ['handle', handle],
              ['mentionable'],
            ],
            null,
          ),
        // The relay takes a group id only as a lowercase hyphenated UUID:
        // another spelling of one, or no UUID at all, is no group.
        for (final id in [
          _engId.toUpperCase(),
          '${_engId.substring(0, 35)}F',
          _engId.replaceAll('-', ''),
          'g-eng',
          '',
        ])
          (
            [
              for (final tag in base)
                if (tag[0] != 'd') tag,
              ['d', id],
              ['mentionable'],
            ],
            null,
          ),
      ]) {
        expect(
          mentionableGroupFromEvent(_meta(tags)),
          expected,
          reason: '$tags',
        );
      }
    },
  );

  test('the mentionable marker is a label everywhere but on a mentionable '
      'group', () {
    for (final (tags, labels) in [
      (
        [
          ['d', 'g-eng'],
          ['t', 'group'],
          ['t', 'mentionable'],
          ['t', 'design'],
          ['mentionable'],
        ],
        ['design'],
      ),
      // A group that isn't mentionable, or any other channel, keeps it.
      (
        [
          ['d', 'g-eng'],
          ['t', 'group'],
          ['t', 'mentionable'],
        ],
        ['mentionable'],
      ),
      (
        [
          ['d', 'c'],
          ['t', 'stream'],
          ['t', 'mentionable'],
          ['mentionable'],
        ],
        ['mentionable'],
      ),
    ]) {
      expect(
        ChannelData.fromEvent(_meta(tags)).labels,
        labels,
        reason: '$tags',
      );
    }
  });

  test('a handle two groups share names neither', () {
    const eng = MentionableGroup(id: '1', handle: 'eng', name: 'Engineering');
    const old = MentionableGroup(id: '2', handle: 'eng', name: 'eng');
    const ops = MentionableGroup(id: '3', handle: 'ops', name: 'Ops');
    expect(mentionableGroupsById([eng, old, ops]), {'3': ops});
  });

  test('the picker offers groups by handle or a word of their name', () {
    const groups = [
      MentionableGroup(id: '1', handle: 'eng', name: 'Engineering'),
      MentionableGroup(id: '2', handle: 'eng-leads', name: 'Eng leads'),
      MentionableGroup(id: '3', handle: 'design', name: 'Product Design'),
    ];
    List<String> handles(String query) => [
      for (final candidate in mentionableGroupCandidates(groups, query))
        candidate.label,
    ];
    expect(handles(''), ['design', 'eng', 'eng-leads']);
    expect(handles('eng'), ['eng', 'eng-leads']);
    expect(handles('ENG-L'), ['eng-leads']);
    expect(handles('prod'), ['design']);
    expect(handles('desi'), ['design']);
    expect(handles('ops'), isEmpty);
    final pick = mentionableGroupCandidates(groups, 'eng').first;
    expect(pick.isGroup, isTrue);
    expect(pick.groupId, '1');
    expect(groupIdOfMentionKey(pick.pubkey), '1');
    expect(isMentionKey(pick.pubkey), isFalse);
  });

  test('live group mentions read the relay\'s live_mentions limits', () {
    final info = RelayInformation.fromJson({
      'supported_extensions': ['buzz-live-mentions', 'buzz-mentionable-groups'],
      'live_mentions': {
        'kinds': [9, 40003, 40007, 46010],
        'max_g_values': 32,
        'max_subscriptions_per_connection': 4,
      },
    });
    expect(info.liveMentionsMaxGroups, 32);
    expect(info.liveMentionsMaxSubscriptions, 4);
    // Absent or bad limits are no limits advertised.
    final bare = RelayInformation.fromJson({
      'live_mentions': {'max_g_values': 0},
    });
    expect(bare.liveMentionsMaxGroups, isNull);
  });
}
