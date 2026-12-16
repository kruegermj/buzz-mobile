import 'dart:convert';
import 'dart:io';

import 'package:buzz/shared/mentions/mention_rules.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/mentions/name_match.dart';
import 'package:flutter_test/flutter_test.dart';

// Portable fixtures, copied unchanged from buzz-app
// src/bundled/mentions/mention-rules.fixtures.json (mention rules v4).
// Every case runs; none is skipped.
final Map<String, dynamic> _fixtures =
    jsonDecode(
          File(
            'test/shared/mentions/mention-rules.fixtures.json',
          ).readAsStringSync(),
        )
        as Map<String, dynamic>;

List<Map<String, dynamic>> _cases(String section) => [
  for (final item in _fixtures[section] as List) item as Map<String, dynamic>,
];

List<Map<String, dynamic>> _tagCases(String section) => [
  for (final item in (_fixtures['tags'] as Map)[section] as List)
    item as Map<String, dynamic>,
];

MentionChoice _choice(Map<String, dynamic> json) {
  final name = json['name'] as String;
  return MentionChoice(
    pubkey: json['pubkey'] as String,
    name: name,
    label: json['label'] as String? ?? name,
    aliases: [
      for (final alias in json['aliases'] as List? ?? [name]) alias as String,
    ],
    member: json['member'] as bool,
    agent: json['agent'] as bool? ?? false,
    owned: json['owned'] as bool? ?? false,
    managed: json['managed'] as bool? ?? false,
    elsewhere: json['elsewhere'] as String?,
  );
}

List<MentionChoice> _choices(Map<String, dynamic> fixture) => [
  for (final choice in fixture['choices'] as List)
    _choice(choice as Map<String, dynamic>),
];

void main() {
  test('reads mention fixtures version 4', () {
    expect(_fixtures['version'], 4);
    final sections = ['matching', 'ranking', 'space', 'query', 'admission'];
    for (final section in sections) {
      expect(_cases(section), isNotEmpty, reason: section);
    }
    expect(_tagCases('write'), isNotEmpty);
    expect(_tagCases('read'), isNotEmpty);
    // Every fixture section above has a group below that runs each case.
    expect(_fixtures.keys.where((key) => !key.startsWith(r'$')).toSet(), {
      ...sections,
      'version',
      'tags',
    });
  });

  group('matching fixtures', () {
    for (final fixture in _cases('matching')) {
      test(fixture['name'], () {
        expect(
          nameMatchTier(fixture['label'] as String, fixture['query'] as String),
          fixture['expected'],
        );
      });
    }
  });

  group('tag writer fixtures', () {
    for (final fixture in _tagCases('write')) {
      test(fixture['name'], () {
        List<String> keys(String field) => [
          for (final key in fixture[field] as List) key as String,
        ];
        final expected = fixture['expected'] as Map;
        // The sender is a member in addition to `members`.
        final members = {...keys('members'), 'f' * 64};
        Object? written() {
          try {
            return {
              'tags': writeMentionTags(
                recipients: keys('recipients'),
                references: keys('references'),
                members: members,
              ),
            };
          } on MentionTagException catch (error) {
            return {
              'error': switch (error.error) {
                MentionTagError.notMember => 'not_member',
                MentionTagError.invalid => 'invalid',
                MentionTagError.tooMany => 'too_many',
                // Not in the portable fixtures, which have no groups.
                MentionTagError.tooManyGroups => 'too_many_groups',
              },
            };
          }
        }

        expect(written(), expected);
      });
    }
  });

  group('tag reader fixtures', () {
    for (final fixture in _tagCases('read')) {
      test(fixture['name'], () {
        final read = readMentionTags([
          for (final tag in fixture['tags'] as List)
            [for (final field in tag as List) field as String],
        ]);
        expect({
          'mentions': read.mentions,
          'references': read.references,
        }, fixture['expected']);
      });
    }
  });

  group('ranking fixtures', () {
    for (final fixture in _cases('ranking')) {
      test(fixture['name'], () {
        final history = {
          for (final entry in (fixture['history'] as Map? ?? const {}).entries)
            entry.key as String: entry.value as int,
        };
        final presence = fixture['presence'] as Map? ?? const {};
        final ranked = rankMentions(
          _choices(fixture),
          fixture['query'] as String,
          history: history,
          presence: (key) => presence[key] as String? ?? 'unknown',
        );
        expect([for (final c in ranked) c.pubkey], fixture['expected']);
      });
    }
  });

  group('Space fixtures', () {
    for (final fixture in _cases('space')) {
      test(fixture['name'], () {
        expect(
          exactMention(_choices(fixture), fixture['query'] as String),
          fixture['expected'],
        );
      });
    }
  });

  group('query syntax fixtures', () {
    for (final fixture in _cases('query')) {
      test(fixture['name'], () {
        final query = findMentionQuery(
          fixture['text'] as String,
          fixture['caret'] as int,
        );
        final expected = fixture['expected'] as Map?;
        expect(
          query == null
              ? null
              : {'start': query.start, 'end': query.end, 'query': query.query},
          expected,
        );
      });
    }
  });

  group('multi-word admission fixtures', () {
    for (final fixture in _cases('admission')) {
      test(fixture['name'], () {
        expect(
          matchesMentionQuery(fixture['query'] as String, [
            for (final name in fixture['names'] as List) name as String,
          ]),
          fixture['expected'],
        );
      });
    }
  });

  test('a workflow owner attribution does not address its owner', () {
    final me = 'a' * 64;
    for (final (tags, addressed) in [
      (
        [
          ['p', me],
        ],
        true,
      ),
      (
        [
          ['p', me.toUpperCase()],
        ],
        true,
      ),
      (
        [
          ['p', me, '', 'owner'],
          ['buzz:workflow', 'true'],
        ],
        false,
      ),
      (
        [
          ['p', me, '', 'owner'],
          ['buzz:workflow', 'true'],
          ['p', me],
        ],
        true,
      ),
      // Without the workflow marker the fourth field means something else,
      // such as a NIP-29 roster role.
      (
        [
          ['p', me, '', 'owner'],
        ],
        true,
      ),
      (
        [
          ['p', 'b' * 64],
        ],
        false,
      ),
      // The marker counts wherever it sits, and for a key in either case.
      (
        [
          ['buzz:workflow', 'true'],
          ['p', me.toUpperCase(), '', 'owner'],
        ],
        false,
      ),
      (
        [
          ['p', me],
          ['buzz:workflow', 'true'],
          ['p', me, '', 'owner'],
        ],
        true,
      ),
      // Someone else addressed beside the owner's attribution.
      (
        [
          ['p', 'b' * 64],
          ['p', me, '', 'owner'],
          ['buzz:workflow', 'true'],
        ],
        false,
      ),
      // Only a fourth field of `owner` is an attribution.
      (
        [
          ['p', me, '', 'member'],
          ['buzz:workflow', 'true'],
        ],
        true,
      ),
      (
        [
          ['p', me, 'wss://relay.example.org'],
          ['buzz:workflow', 'true'],
        ],
        true,
      ),
      // Only the exact two-field marker makes a workflow message.
      for (final marker in [
        ['buzz:workflow', 'false'],
        ['buzz:workflow', 'true', 'extra'],
        ['buzz:workflow'],
      ])
        (
          [
            ['p', me, '', 'owner'],
            marker,
          ],
          true,
        ),
      (
        [
          ['p'],
          <String>[],
          ['buzz:workflow', 'true'],
        ],
        false,
      ),
      (<List<String>>[], false),
    ]) {
      expect(tagsAddress(tags, me), addressed, reason: '$tags');
    }
  });

  test(
    'a group mention addresses the members of that group from when they joined',
    () {
      final me = 'a' * 64;
      const groups = <String, int?>{'g-eng': 100, 'g-ops': null};
      for (final (tags, createdAt, addressed) in [
        (
          [
            ['g', 'g-eng'],
          ],
          150,
          true,
        ),
        // Written at the moment the viewer joined.
        (
          [
            ['g', 'g-eng'],
          ],
          100,
          true,
        ),
        // Written before the viewer joined: like `p`, not addressed.
        (
          [
            ['g', 'g-eng'],
          ],
          99,
          false,
        ),
        // ...unless the viewer is tagged by key too.
        (
          [
            ['g', 'g-eng'],
            ['p', me],
          ],
          99,
          true,
        ),
        // No known join time: every mention counts.
        (
          [
            ['g', 'g-ops'],
          ],
          1,
          true,
        ),
        // A group the viewer is not in, or not mentionable.
        (
          [
            ['g', 'g-other'],
          ],
          150,
          false,
        ),
        (
          [
            ['g'],
          ],
          150,
          false,
        ),
      ]) {
        expect(
          tagsAddress(tags, me, groups: groups, createdAt: createdAt),
          addressed,
          reason: '$tags at $createdAt',
        );
      }
      // Without the viewer's groups a `g` tag addresses no one.
      expect(
        tagsAddress([
          ['g', 'g-eng'],
        ], me),
        isFalse,
      );
    },
  );

  test(
    'group mentions write one g tag each and count the people they reach',
    () {
      final sender = 'a' * 64;
      final bob = 'b' * 64;
      Set<String> people(int n, String prefix) => {
        for (var i = 0; i < n; i++)
          '$prefix${i.toRadixString(16).padLeft(62, '0')}',
      };
      expect(
        writeMentionTags(
          recipients: [bob],
          references: const [],
          members: {sender, bob},
          groups: ['g-eng', 'g-eng', 'g-ops'],
        ),
        [
          ['p', bob],
          ['g', 'g-eng'],
          ['g', 'g-ops'],
        ],
      );
      // The relay expands a group for push without its sender, so a group
      // holding the sender and 32 others reaches 32 people...
      checkMentionReach(const [], [
        {...people(32, 'cc'), sender},
      ], sender: sender);
      // ...Bob, who is in the group too, counts once: 30 others, Bob and
      // the sender are 31 people...
      checkMentionReach(
        [bob],
        [
          {...people(30, 'cc'), bob, sender},
        ],
        sender: sender,
      );
      final tooMany = throwsA(
        isA<MentionTagException>().having(
          (e) => e.error,
          'error',
          MentionTagError.tooMany,
        ),
      );
      // ...and 33 others are one too many, with or without the sender.
      expect(
        () => checkMentionReach(const [], [
          {...people(33, 'cc'), sender},
        ], sender: sender),
        tooMany,
      );
      // The sender counts when named directly: 32 others and the sender.
      expect(
        () => checkMentionReach([sender], [people(32, 'cc')], sender: sender),
        tooMany,
      );
      // Two groups whose union passes 32 people.
      expect(
        () => checkMentionReach(const [], [
          people(20, 'cc'),
          people(13, 'dd'),
        ], sender: sender),
        tooMany,
      );
      // The relay refuses a 33rd distinct group before anything is read.
      checkMentionedGroups([for (var i = 0; i < 32; i++) 'g-$i', 'g-0']);
      expect(
        () => checkMentionedGroups([for (var i = 0; i < 33; i++) 'g-$i']),
        throwsA(
          isA<MentionTagException>().having(
            (e) => e.error,
            'error',
            MentionTagError.tooManyGroups,
          ),
        ),
      );
      expect(
        readGroupMentionTags([
          ['g', 'g-1'],
          ['p', bob],
          ['g', 'g-1'],
          ['g', ''],
          ['g', 'g-2'],
        ]),
        ['g-1', 'g-2'],
      );
    },
  );

  test('order does not depend on input order', () {
    // Review case: owned Zed, unowned Alpha, human Mary.
    const zed = MentionChoice(
      pubkey: 'a',
      name: 'Zed',
      label: 'Zed',
      aliases: ['Zed'],
      member: true,
      agent: true,
      owned: true,
    );
    const alpha = MentionChoice(
      pubkey: 'b',
      name: 'Alpha',
      label: 'Alpha',
      aliases: ['Alpha'],
      member: true,
      agent: true,
    );
    const mary = MentionChoice(
      pubkey: 'c',
      name: 'Mary',
      label: 'Mary',
      aliases: ['Mary'],
      member: true,
    );
    for (final rows in [
      [zed, alpha, mary],
      [zed, mary, alpha],
      [alpha, zed, mary],
      [alpha, mary, zed],
      [mary, zed, alpha],
      [mary, alpha, zed],
    ]) {
      expect(rankMentions(rows, ''), [zed, alpha, mary]);
    }
  });
}
