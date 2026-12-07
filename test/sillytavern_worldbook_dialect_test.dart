// Inbound translation tests for the SillyTavern world-book dialect.
//
// The pre-existing `decode_golden_test.dart` only ever fed `parseWorldBookFile`
// canonical-shaped input (`entries` as a list, snake_case entry keys), which is
// why the dialect gap went unnoticed. These tests exercise the real SillyTavern
// export shape: `entries` as an object map keyed by stringified uid, with
// camelCase entry keys, `disable` instead of `enabled`, and `order` carrying
// injection priority in descending semantics.
import 'dart:convert';
import 'dart:io';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';
import 'package:test/test.dart';
import 'package:uuid/data.dart';
import 'package:uuid/rng.dart';
import 'package:uuid/uuid.dart';

Uuid _seededUuid(int seed) =>
    Uuid(goptions: GlobalOptions(MathRNG(seed: seed)));

final Clock _frozenClock = FrozenClock(DateTime.utc(2024, 1, 1));

Future<ParsedWorldBookPackage> _parseBook(
  Map<String, dynamic> book, {
  int seed = 909,
}) async {
  final dir = await Directory.systemTemp.createTemp('st_dialect_');
  final path = '${dir.path}/book.json';
  await File(path).writeAsString(jsonEncode(book));
  try {
    return await CardParseService(
      uuid: _seededUuid(seed),
      clock: _frozenClock,
    ).parseWorldBookFile(path);
  } finally {
    await dir.delete(recursive: true);
  }
}

/// Minimal SillyTavern entry with the fields ST always writes.
Map<String, dynamic> _stEntry({
  required int uid,
  required List<String> key,
  String content = 'content',
  Map<String, dynamic> overrides = const <String, dynamic>{},
}) {
  return <String, dynamic>{
    'uid': uid,
    'key': key,
    'keysecondary': <String>[],
    'comment': 'entry-$uid',
    'content': content,
    'constant': false,
    'selective': true,
    'selectiveLogic': 0,
    'addMemo': true,
    'order': 100,
    'position': 0,
    'disable': false,
    'excludeRecursion': false,
    'preventRecursion': false,
    ...overrides,
  };
}

void main() {
  test(
    'browser JSON and filesystem imports use the same dialect parser',
    () async {
      final source = <String, dynamic>{
        'name': 'Uploaded lore',
        'entries': <String, dynamic>{
          '0': _stEntry(
            uid: 0,
            key: ['island'],
            overrides: {'disable': true, 'sticky': 3},
          ),
        },
      };
      final fromFile = await _parseBook(source);
      final fromBytes = CardParseService(
        uuid: _seededUuid(909),
        clock: _frozenClock,
      ).parseWorldBookJson(jsonEncode(source));
      expect(fromBytes.canonicalJson, fromFile.canonicalJson);
      expect(fromBytes.draft.toStorageJson(), fromFile.draft.toStorageJson());
      expect(fromBytes.warnings, fromFile.warnings);
      final roundTrip = CardParseService(
        uuid: _seededUuid(909),
        clock: _frozenClock,
      ).parseWorldBookJson(jsonEncode(fromBytes.canonicalJson));
      expect(roundTrip.draft.toStorageJson(), fromBytes.draft.toStorageJson());
    },
  );

  group('SillyTavern world-book dialect', () {
    test(
      'native ST export parses: object-map entries + camelCase keys',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'ST Lore',
          'entries': <String, dynamic>{
            '0': _stEntry(
              uid: 0,
              key: <String>['collapse'],
              overrides: <String, dynamic>{
                'keysecondary': <String>['cure'],
                'selectiveLogic': 3,
                'caseSensitive': true,
                'matchWholeWords': true,
                'useProbability': false,
                'excludeRecursion': true,
                'delayUntilRecursion': true,
                'automationId': 'auto-x',
                'scanDepth': 7,
                'groupWeight': 42,
                'useGroupScoring': true,
              },
            ),
          },
        });

        expect(parsed.draft.entries, hasLength(1));
        final entry = parsed.draft.entries.single;

        expect(entry.keys, <String>['collapse']);
        expect(entry.secondaryKeys, <String>['cure']);
        expect(entry.selectiveLogic, 3);
        expect(entry.caseSensitive, isTrue);
        expect(entry.matchWholeWords, isTrue);
        expect(entry.useProbability, isFalse);
        expect(entry.excludeRecursion, isTrue);
        expect(entry.delayUntilRecursion, isTrue);
        expect(entry.automationId, 'auto-x');
        expect(entry.scanDepth, 7);
        expect(entry.groupWeight, 42);
        expect(entry.useGroupScoring, isTrue);
        expect(entry.addMemo, isTrue);
      },
    );

    test('sparse unordered uids flatten in ascending uid order', () async {
      final parsed = await _parseBook(<String, dynamic>{
        'entries': <String, dynamic>{
          '5': _stEntry(uid: 5, key: <String>['e5']),
          '0': _stEntry(uid: 0, key: <String>['e0']),
          '23': _stEntry(uid: 23, key: <String>['e23']),
          '7': _stEntry(uid: 7, key: <String>['e7']),
        },
      });

      expect(parsed.draft.entries.map((entry) => entry.uid).toList(), <String>[
        '0',
        '5',
        '7',
        '23',
      ]);
    });

    test(
      'order maps to insertionOrder negated; canonical order untouched',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'order': 100},
            ),
            '2': _stEntry(
              uid: 2,
              key: <String>['b'],
              overrides: <String, dynamic>{'order': 10},
            ),
          },
        });

        final byUid = <String, WorldInfoEntryModel>{
          for (final entry in parsed.draft.entries) entry.uid: entry,
        };

        expect(byUid['1']!.insertionOrder, -100);
        expect(byUid['2']!.insertionOrder, -10);
        // Canonical `order` is display order (entryOrder) and must stay default.
        expect(byUid['1']!.order, 0);
        expect(byUid['2']!.order, 0);

        // Higher ST order must now sort first under ascending insertionOrder.
        final sorted = parsed.draft.entries.toList()
          ..sort((a, b) => a.insertionOrder.compareTo(b.insertionOrder));
        expect(sorted.first.uid, '1');
      },
    );

    test('disable inverts to enabled; absent disable stays enabled', () async {
      final parsed = await _parseBook(<String, dynamic>{
        'entries': <String, dynamic>{
          '1': _stEntry(
            uid: 1,
            key: <String>['a'],
            overrides: <String, dynamic>{'disable': true},
          ),
          '2': _stEntry(
            uid: 2,
            key: <String>['b'],
            overrides: <String, dynamic>{'disable': false},
          ),
          '3': <String, dynamic>{
            'uid': 3,
            'key': <String>['c'],
            'content': 'no disable field',
          },
        },
      });

      final byUid = <String, WorldInfoEntryModel>{
        for (final entry in parsed.draft.entries) entry.uid: entry,
      };

      expect(byUid['1']!.enabled, isFalse);
      expect(byUid['2']!.enabled, isTrue);
      expect(byUid['3']!.enabled, isTrue);
    });

    test(
      'weight maps to budgetPolicy.tier across the three-way boundary',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'weight': 101},
            ),
            '2': _stEntry(
              uid: 2,
              key: <String>['b'],
              overrides: <String, dynamic>{'weight': 100},
            ),
            '3': _stEntry(
              uid: 3,
              key: <String>['c'],
              overrides: <String, dynamic>{'weight': 99},
            ),
          },
        });

        String? tierOf(String uid) {
          final entry = parsed.draft.entries.firstWhere((e) => e.uid == uid);
          final extensions = entry.extensions;
          final budgetPolicy = extensions['budgetPolicy'];
          return budgetPolicy is Map ? budgetPolicy['tier'] as String? : null;
        }

        expect(tierOf('1'), 'high');
        expect(tierOf('2'), 'normal');
        expect(tierOf('3'), 'low');
      },
    );

    test('comma-separated key strings split into lists', () async {
      final parsed = await _parseBook(<String, dynamic>{
        'entries': <String, dynamic>{
          '1': <String, dynamic>{
            'uid': 1,
            'key': 'alpha, beta ,, gamma',
            'keysecondary': 'delta,epsilon',
            'content': 'legacy export',
          },
        },
      });

      final entry = parsed.draft.entries.single;
      expect(entry.keys, <String>['alpha', 'beta', 'gamma']);
      expect(entry.secondaryKeys, <String>['delta', 'epsilon']);
    });

    test(
      'policy-only dialect fields reach extensions for the runtime policy',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'ignoreBudget': true,
                'outletName': 'sidebar',
              },
            ),
          },
        });

        // `canonicalJson` is the full-fidelity image: it keeps dialect-only data
        // under `st_extra` per §8.4.
        final canonicalEntries =
            parsed.canonicalJson['entries'] as List<dynamic>;
        final canonicalExtensions =
            (canonicalEntries.single as Map<String, dynamic>)['extensions']
                as Map<String, dynamic>;
        expect(canonicalExtensions['ignoreBudget'], isTrue);
        expect(canonicalExtensions['outletName'], 'sidebar');

        // The draft model owns `st_extra` (it rebuilds it on serialization), so it
        // strips the raw copy but must retain every policy key the compiler reads.
        final extensions = parsed.draft.entries.single.extensions;
        expect(extensions['ignoreBudget'], isTrue);
        expect(extensions['outletName'], 'sidebar');
        expect(extensions.containsKey('st_extra'), isFalse);

        // The compiler must be able to read these back through the policy layer.
        final canonicalEntry = WorldbookEntry(
          id: 'wb:1',
          worldbookId: 'wb',
          entryUid: '1',
          comment: '',
          content: 'c',
          keys: const <String>['a'],
          secondaryKeys: const <String>[],
          enabled: true,
          position: 'before_char',
          role: 0,
          entryOrder: 0,
          depth: 0,
          probability: 100,
          useProbability: true,
          sticky: 0,
          cooldown: 0,
          delay: 0,
          selectiveLogic: 0,
          caseSensitive: false,
          matchWholeWords: false,
          constant: false,
          selective: false,
          groupName: '',
          groupWeight: 0,
          groupOverride: 0,
          useGroup: false,
          useGroupScoring: false,
          preventRecursion: false,
          excludeRecursion: false,
          delayUntilRecursion: false,
          automationId: '',
          addMemo: false,
          characterFilter: const <String, dynamic>{},
          entryScanDepth: null,
          insertionOrder: 0,
          vectorizedValue: null,
          displayIndex: 0,
          isFavorite: false,
          extensions: extensions,
          createdAt: DateTime.utc(2024, 1, 1),
          updatedAt: DateTime.utc(2024, 1, 1),
          syncState: 'synced',
          localUpdatedAt: null,
        );
        final compiled = WorldInfoEntry.fromCanonicalEntry(canonicalEntry);
        expect(compiled.ignoreBudget, isTrue);
        expect(compiled.outletName, 'sidebar');
      },
    );

    test(
      'match booleans translate to canonical targeting scanSources',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'matchPersonaDescription': false,
                'matchCharacterDescription': 1,
                'matchCharacterPersonality': 'false',
                'matchCharacterDepthPrompt': 'true',
                'matchScenario': true,
                'matchCreatorNotes': 0,
              },
            ),
          },
        });

        final extensions = parsed.draft.entries.single.extensions;
        expect((extensions['targetingPolicy'] as Map)['scanSources'], <String>[
          'history',
          'character_description',
          'character_depth_prompt',
          'scenario',
        ]);
        for (final key in <String>[
          'matchPersonaDescription',
          'matchCharacterDescription',
          'matchCharacterPersonality',
          'matchCharacterDepthPrompt',
          'matchScenario',
          'matchCreatorNotes',
        ]) {
          expect(extensions.containsKey(key), isFalse);
        }
      },
    );

    test(
      'all false match booleans preserve history as the base scan source',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'matchPersonaDescription': false,
                'matchCharacterDescription': false,
                'matchCharacterPersonality': false,
                'matchCharacterDepthPrompt': false,
                'matchScenario': false,
                'matchCreatorNotes': false,
              },
            ),
          },
        });
        expect(
          ((parsed.draft.entries.single.extensions['targetingPolicy']
              as Map)['scanSources']),
          <String>['history'],
        );
      },
    );

    test('canonical scanSources win over ST match booleans', () async {
      final parsed = await _parseBook(<String, dynamic>{
        'entries': <String, dynamic>{
          '1': _stEntry(
            uid: 1,
            key: <String>['a'],
            overrides: <String, dynamic>{
              'matchScenario': true,
              'extensions': <String, dynamic>{
                'targetingPolicy': <String, dynamic>{
                  'scanSources': <String>['creator_notes'],
                },
              },
            },
          ),
          '2': _stEntry(
            uid: 2,
            key: <String>['b'],
            overrides: <String, dynamic>{
              'matchScenario': true,
              'extensions': <String, dynamic>{
                'scanSources': <String>['persona_description'],
              },
            },
          ),
        },
      });

      final first = parsed.draft.entries.first.extensions;
      expect((first['targetingPolicy'] as Map)['scanSources'], <String>[
        'creator_notes',
      ]);
      final second = parsed.draft.entries.last.extensions;
      expect(second['scanSources'], <String>['persona_description']);
      expect(second.containsKey('targetingPolicy'), isFalse);
    });

    test(
      'absence of match booleans does not create targeting policy',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(uid: 1, key: <String>['a']),
          },
        });
        expect(
          parsed.draft.entries.single.extensions.containsKey('targetingPolicy'),
          isFalse,
        );
      },
    );

    test(
      'mixed ST order preserves canonical insertionOrder without pollution',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'order': 100,
                'insertion_order': -50,
              },
            ),
          },
        });
        final entry = parsed.draft.entries.single;
        expect(entry.insertionOrder, -50);
        expect(entry.order, 0);
        final canonical =
            (parsed.canonicalJson['entries'] as List).single
                as Map<String, dynamic>;
        expect(canonical.containsKey('order'), isFalse);
        expect(
          ((canonical['extensions'] as Map)['st_extra'] as Map)['order'],
          100,
        );
      },
    );

    test(
      'pure canonical order and insertion_order both remain unchanged',
      () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': 1,
              'keys': <String>['a'],
              'content': 'canonical',
              'order': 7,
              'insertion_order': 12,
            },
          ],
        });
        final entry = parsed.draft.entries.single;
        expect(entry.order, 7);
        expect(entry.insertionOrder, 12);
      },
    );

    test(
      'duplicate detection ignores nested keys and JSON punctuation in text',
      () async {
        final dir = await Directory.systemTemp.createTemp('st_no_false_dupe_');
        final path = '${dir.path}/book.json';
        await File(path).writeAsString(r'''
{
  "entries": {
    "0": {
      "uid": 0,
      "key": ["a"],
      "content": "punctuation: {\"0\": [1, 2]} and escaped \\\" text",
      "nested": {"0": "first", "0": "second"}
    },
    "1": {"uid": 1, "key": ["b"], "content": "ok"}
  }
}
''');
        try {
          final parsed = await CardParseService(
            uuid: _seededUuid(606),
            clock: _frozenClock,
          ).parseWorldBookFile(path);
          expect(parsed.warnings, isEmpty);
          expect(parsed.draft.entries, hasLength(2));
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );

    test('invalid JSON preserves the standard decoding failure', () async {
      final dir = await Directory.systemTemp.createTemp('st_invalid_json_');
      final path = '${dir.path}/book.json';
      await File(path).writeAsString('{"entries":{"0":}');
      try {
        await expectLater(
          CardParseService(
            uuid: _seededUuid(505),
            clock: _frozenClock,
          ).parseWorldBookFile(path),
          throwsFormatException,
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('canonical input is unaffected by the dialect fallbacks', () async {
      final parsed = await _parseBook(<String, dynamic>{
        'name': 'Canonical Book',
        'entries': <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 11,
            'comment': 'Prime',
            'content': 'Prime content.',
            'keys': <String>['prime'],
            'secondary_keys': <String>['second'],
            'enabled': true,
            'insertion_order': 55,
            'selective_logic': 2,
            'case_sensitive': true,
            'position': 'after_char',
          },
        ],
      });

      final entry = parsed.draft.entries.single;
      expect(entry.keys, <String>['prime']);
      expect(entry.secondaryKeys, <String>['second']);
      expect(entry.enabled, isTrue);
      // Not negated: canonical insertion_order passes through untouched.
      expect(entry.insertionOrder, 55);
      expect(entry.selectiveLogic, 2);
      expect(entry.caseSensitive, isTrue);
      expect(parsed.warnings, isEmpty);
    });

    test(
      'duplicate entry ids collapse in jsonDecode, before parsing runs',
      () async {
        final dir = await Directory.systemTemp.createTemp('st_dupe_');
        final path = '${dir.path}/book.json';
        // Hand-written JSON: jsonEncode cannot express duplicate keys.
        await File(path).writeAsString('''
{
  "name": "Dupes",
  "entries": {
    "0": {"uid": 0, "key": ["a"], "content": "first"},
    "0": {"uid": 0, "key": ["b"], "content": "second"},
    "1": {"uid": 1, "key": ["c"], "content": "third"}
  }
}
''');

        final parsed = await CardParseService(
          uuid: _seededUuid(707),
          clock: _frozenClock,
        ).parseWorldBookFile(path);

        // Documents the hard limit: `jsonDecode` keeps only the last value for a
        // repeated key, so the loss happens before any Starry code observes the
        // payload and cannot be detected from the decoded map alone. Two entries
        // survive and the import proceeds rather than failing.
        expect(parsed.draft.entries, hasLength(2));
        expect(
          parsed.draft.entries.map((entry) => entry.content).toList(),
          <String>['second', 'third'],
        );
        expect(parsed.warnings, hasLength(1));
        // The count is the diagnostic: it says how many copies existed, hence
        // how many entries were dropped.
        expect(parsed.warnings.single, contains('duplicate entry IDs: 0 × 2'));

        await dir.delete(recursive: true);
      },
    );

    test('duplicate scan reports each repeated id with its occurrences', () async {
      final dir = await Directory.systemTemp.createTemp('st_dupe_counts_');
      final path = '${dir.path}/book.json';
      await File(path).writeAsString('''
{
  "entries": {
    "0": {"uid": 0, "key": ["a"], "content": "first"},
    "0": {"uid": 0, "key": ["a"], "content": "second"},
    "0": {"uid": 0, "key": ["a"], "content": "third"},
    "1": {"uid": 1, "key": ["b"], "content": "unique"},
    "intro-a": {"uid": "intro-a", "key": ["c"], "content": "x"},
    "intro-a": {"uid": "intro-a", "key": ["c"], "content": "y"}
  }
}
''');
      try {
        final parsed = await CardParseService(
          uuid: _seededUuid(808),
          clock: _frozenClock,
        ).parseWorldBookFile(path);

        // Counts are the diagnostic: three copies of `0` means two entries were
        // lost, which the decoded map alone can no longer reveal. `1` occurs once
        // so it must not be reported. Order follows the file, not a hash.
        expect(parsed.warnings, hasLength(1));
        expect(
          parsed.warnings.single,
          contains('duplicate entry IDs: 0 × 3, intro-a × 2'),
        );
        expect(parsed.draft.entries, hasLength(3));
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('embedded character_book also gets dialect translation', () async {
      final dir = await Directory.systemTemp.createTemp('st_embedded_');
      final path = '${dir.path}/card.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'spec': 'chara_card_v2',
          'data': <String, dynamic>{
            'name': 'Michele',
            'description': 'desc',
            'character_book': <String, dynamic>{
              'name': 'Embedded',
              'entries': <String, dynamic>{
                '0': _stEntry(
                  uid: 0,
                  key: <String>['embedded'],
                  overrides: <String, dynamic>{'order': 80, 'disable': true},
                ),
              },
            },
          },
        }),
      );

      final parsed = await CardParseService(
        uuid: _seededUuid(808),
        clock: _frozenClock,
      ).parseCharacterFile(path);

      expect(parsed.embeddedWorldBook, isNotNull);
      final entry = parsed.embeddedWorldBook!.entries.single;
      expect(entry.keys, <String>['embedded']);
      expect(entry.insertionOrder, -80);
      expect(entry.enabled, isFalse);

      await dir.delete(recursive: true);
    });

    test('entries without a uid get stable positional identities', () async {
      // `uid` is the entry IDENTITY hosts build dedupe tokens from, and a book is
      // re-parsed whenever its mtime changes or the process restarts. A freshly
      // minted value (UUID, timestamp) would differ on every parse, so the same
      // entry would look new every turn and be injected forever. The V2
      // `character_book` spec has no `uid` field, so this is the common case, not
      // an edge case.
      final json = jsonEncode(<String, dynamic>{
        'name': 'positional uids',
        'entries': <Map<String, dynamic>>[
          <String, dynamic>{
            'keys': <String>['a'],
            'content': 'A',
          },
          <String, dynamic>{
            'keys': <String>['b'],
            'content': 'B',
          },
          <String, dynamic>{
            'keys': <String>['c'],
            'content': 'C',
          },
        ],
      });

      final first = await _parseWorldBookJson(json);
      final second = await _parseWorldBookJson(json);

      expect(
        first.map((entry) => entry.uid).toList(),
        <String>['0', '1', '2'],
        reason: 'position, so editing content cannot change identity',
      );
      expect(
        second.map((entry) => entry.uid).toList(),
        first.map((entry) => entry.uid).toList(),
        reason: 're-parsing the same file must yield the same identities',
      );
    });

    test('authored uids are preserved and never collided with', () async {
      // A file may mix authored and absent uids; assigned values must dodge the
      // ones already in use or two entries would share one dedupe token.
      final entries = await _parseWorldBookJson(
        jsonEncode(<String, dynamic>{
          'name': 'mixed uids',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': 0,
              'keys': <String>['a'],
              'content': 'A',
            },
            <String, dynamic>{
              'keys': <String>['b'],
              'content': 'B',
            },
            <String, dynamic>{
              'uid': 1,
              'keys': <String>['c'],
              'content': 'C',
            },
            <String, dynamic>{
              'keys': <String>['d'],
              'content': 'D',
            },
          ],
        }),
      );

      final uids = entries.map((entry) => entry.uid).toList();
      expect(uids.toSet(), hasLength(uids.length), reason: 'no duplicates');
      expect(uids[0], '0', reason: 'authored uid kept');
      expect(uids[2], '1', reason: 'authored uid kept');
      expect(uids[1], isNot(anyOf('0', '1')));
      expect(uids[3], isNot(anyOf('0', '1')));
    });

    test(
      'numeric UID collisions reserve identities without dropping rows',
      () async {
        final parsed = await _parseBook({
          'entries': [
            {'uid': 0.0, 'content': 'whole double'},
            {'content': 'assigned'},
            {'uid': 0, 'content': 'integer'},
            {'uid': '00', 'content': 'leading zero'},
            {'uid': '0.0', 'content': 'decimal string'},
            {'uid': 0.25, 'content': 'fraction'},
          ],
        });
        final entries = parsed.draft.entries;
        expect(entries.map((entry) => entry.uid), [
          '0',
          '1',
          '0',
          '00',
          '0.0',
          '0.25',
        ]);
        expect(entries.map((entry) => entry.content), [
          'whole double',
          'assigned',
          'integer',
          'leading zero',
          'decimal string',
          'fraction',
        ]);
        final roundTrip = await _parseWorldBookJson(
          const CardExportService().exportWorldBookJson(parsed.draft),
        );
        expect(
          roundTrip.map((entry) => entry.toJson()),
          entries.map((entry) => entry.toJson()),
        );
      },
    );

    test('the object-map key is adopted as the uid when absent', () async {
      // In SillyTavern's object form the map key *is* the uid; ignoring it and
      // assigning a position would renumber every entry.
      final entries = await _parseWorldBookJson(
        jsonEncode(<String, dynamic>{
          'name': 'map keys as uids',
          'entries': <String, dynamic>{
            '7': <String, dynamic>{
              'key': <String>['g'],
              'content': 'G',
            },
            '3': <String, dynamic>{
              'key': <String>['c'],
              'content': 'C',
            },
          },
        }),
      );

      expect(entries.map((entry) => entry.uid).toList(), <String>['3', '7']);
    });

    test('a symbolic uid survives import verbatim', () async {
      // Previously the inbound path coerced uid through `int.tryParse`, so a
      // hand-authored identity like `"intro-a"` was discarded and silently
      // replaced by a positional number — breaking both the host dedupe token
      // and the entry's database row.
      final entries = await _parseWorldBookJson(
        jsonEncode(<String, dynamic>{
          'name': 'symbolic uids',
          'entries': <String, dynamic>{
            'intro-a': <String, dynamic>{
              'key': <String>['a'],
              'content': 'A',
            },
            '2': <String, dynamic>{
              'key': <String>['b'],
              'content': 'B',
            },
          },
        }),
      );

      // Numeric uids sort ahead of symbolic ones; both keep their exact value.
      expect(entries.map((entry) => entry.uid).toList(), <String>[
        '2',
        'intro-a',
      ]);
    });

    test(
      'a symbolic uid is never overwritten by positional assignment',
      () async {
        final entries = await _parseWorldBookJson(
          jsonEncode(<String, dynamic>{
            'name': 'mixed symbolic',
            'entries': <Map<String, dynamic>>[
              <String, dynamic>{
                'uid': 'lore-intro',
                'keys': <String>['a'],
                'content': 'A',
              },
              <String, dynamic>{
                'keys': <String>['b'],
                'content': 'B',
              },
            ],
          }),
        );

        expect(entries.first.uid, 'lore-intro');
        expect(entries.last.uid, '0', reason: 'assignment still starts at 0');
      },
    );

    group('delayUntilRecursion is bool | number in SillyTavern', () {
      test('a numeric level no longer fails the whole import', () async {
        // Regression guard for a hard crash, not a cosmetic gap: reading this
        // field with `as bool?` threw `type 'int' is not a subtype of type
        // 'bool?'` the moment a book set ST's "Recursion Level", taking the
        // entire import down. Existing tests only ever fed `true`/`false`.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'delayUntilRecursion': 3},
            ),
          },
        });

        final entry = parsed.draft.entries.single;
        expect(entry.delayUntilRecursion, isTrue);
        expect(_delayLevelOf(entry), 3);
        expect(parsed.warnings, isEmpty);
      });

      test('true means level 1, which stays implicit', () async {
        // ST spells level 1 as `true`. Writing the level out as well would make
        // two encodings of one state and force consumers to normalize.
        for (final raw in <Object>[true, 1]) {
          final parsed = await _parseBook(<String, dynamic>{
            'entries': <String, dynamic>{
              '1': _stEntry(
                uid: 1,
                key: <String>['a'],
                overrides: <String, dynamic>{'delayUntilRecursion': raw},
              ),
            },
          });
          final entry = parsed.draft.entries.single;
          expect(entry.delayUntilRecursion, isTrue, reason: 'raw=$raw');
          expect(_delayLevelOf(entry), isNull, reason: 'raw=$raw');
        }
      });

      test('falsy values mean not delayed at all', () async {
        for (final raw in <Object>[false, 0]) {
          final parsed = await _parseBook(<String, dynamic>{
            'entries': <String, dynamic>{
              '1': _stEntry(
                uid: 1,
                key: <String>['a'],
                overrides: <String, dynamic>{'delayUntilRecursion': raw},
              ),
            },
          });
          final entry = parsed.draft.entries.single;
          expect(entry.delayUntilRecursion, isFalse, reason: 'raw=$raw');
          expect(_delayLevelOf(entry), isNull, reason: 'raw=$raw');
        }
      });

      test('an absent field leaves the entry undelayed', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(uid: 1, key: <String>['a']),
          },
        });
        final entry = parsed.draft.entries.single;
        expect(entry.delayUntilRecursion, isFalse);
        expect(entry.extensions.containsKey('activationPolicy'), isFalse);
      });

      test('a negative level is delayed at the earliest level', () async {
        // JavaScript truthiness: only `0` is falsy, so ST keeps a negative and
        // sorts it ahead of every real level — it unlocks in the first recursion
        // pass. The implicit level 1 reproduces that without storing nonsense.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'delayUntilRecursion': -2},
            ),
          },
        });
        final entry = parsed.draft.entries.single;
        expect(entry.delayUntilRecursion, isTrue);
        expect(_delayLevelOf(entry), isNull);
      });

      test('a numeric string carries the level too', () async {
        // ST's level input is a text field, so exports can carry a string.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'delayUntilRecursion': '2'},
            ),
          },
        });
        final entry = parsed.draft.entries.single;
        expect(entry.delayUntilRecursion, isTrue);
        expect(_delayLevelOf(entry), 2);
      });

      test('unreadable values warn instead of throwing', () async {
        for (final raw in <Object>[
          'soon',
          <String, dynamic>{'a': 1},
          <int>[1, 2],
        ]) {
          final parsed = await _parseBook(<String, dynamic>{
            'entries': <String, dynamic>{
              '1': _stEntry(
                uid: 1,
                key: <String>['a'],
                overrides: <String, dynamic>{'delayUntilRecursion': raw},
              ),
            },
          });
          final entry = parsed.draft.entries.single;
          expect(entry.delayUntilRecursion, isFalse, reason: 'raw=$raw');
          expect(_delayLevelOf(entry), isNull, reason: 'raw=$raw');
          expect(parsed.warnings, hasLength(1), reason: 'raw=$raw');
          expect(
            parsed.warnings.single,
            contains('delayUntilRecursion'),
            reason: 'raw=$raw',
          );
        }
      });

      test('canonical delay_until_recursion wins over the dialect', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'delay_until_recursion': false,
                'delayUntilRecursion': 5,
              },
            ),
            '2': _stEntry(
              uid: 2,
              key: <String>['b'],
              overrides: <String, dynamic>{
                'delay_until_recursion': true,
                'delayUntilRecursion': 5,
              },
            ),
          },
        });

        final byUid = <String, WorldInfoEntryModel>{
          for (final entry in parsed.draft.entries) entry.uid: entry,
        };
        // Canonical says "not delayed", so no level may be attached: a level
        // without a gate would be meaningless.
        expect(byUid['1']!.delayUntilRecursion, isFalse);
        expect(_delayLevelOf(byUid['1']!), isNull);
        expect(byUid['2']!.delayUntilRecursion, isTrue);
        expect(_delayLevelOf(byUid['2']!), 5);
      });

      test('a hand-authored canonical delayLevel is left alone', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': 1,
              'keys': <String>['a'],
              'content': 'canonical',
              'delay_until_recursion': true,
              'extensions': <String, dynamic>{
                'activationPolicy': <String, dynamic>{'delayLevel': 9},
              },
            },
          ],
        });
        final entry = parsed.draft.entries.single;
        expect(entry.delayUntilRecursion, isTrue);
        expect(_delayLevelOf(entry), 9);
      });

      test('recursionLevel is honored only as a legacy fallback', () async {
        // ST has no such field — it is the *name of the UI input* whose value is
        // written back onto `delayUntilRecursion`. Third-party editors sometimes
        // emit it separately, so accept it, but never above the real flag, and
        // never parked in `st_extra` where the policy layer cannot see it.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'delayUntilRecursion': true,
                'recursionLevel': 4,
              },
            ),
            '2': _stEntry(
              uid: 2,
              key: <String>['b'],
              overrides: <String, dynamic>{
                'delayUntilRecursion': 7,
                'recursionLevel': 4,
              },
            ),
            '3': _stEntry(
              uid: 3,
              key: <String>['c'],
              overrides: <String, dynamic>{
                'delayUntilRecursion': false,
                'recursionLevel': 4,
              },
            ),
          },
        });

        final byUid = <String, WorldInfoEntryModel>{
          for (final entry in parsed.draft.entries) entry.uid: entry,
        };
        expect(_delayLevelOf(byUid['1']!), 4, reason: 'adopted when no level');
        expect(_delayLevelOf(byUid['2']!), 7, reason: 'the real flag wins');
        expect(
          _delayLevelOf(byUid['3']!),
          isNull,
          reason: 'an undelayed entry has no level',
        );

        final canonical = parsed.canonicalJson['entries'] as List<dynamic>;
        for (final raw in canonical) {
          final entry = raw as Map<String, dynamic>;
          expect(entry.containsKey('recursionLevel'), isFalse);
          final extensions = entry['extensions'];
          final stExtra = extensions is Map ? extensions['st_extra'] : null;
          expect(
            stExtra is Map ? stExtra.containsKey('recursionLevel') : false,
            isFalse,
            reason: 'st_extra is invisible to fromEntryExtensions',
          );
        }
      });

      test('the level survives into the compiler runtime policy', () async {
        // The whole point of routing through `activationPolicy`: the compiler has
        // to be able to read it back. `st_extra` would have been dead data.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{'delayUntilRecursion': 3},
            ),
          },
        });
        final model = parsed.draft.entries.single;
        final policy = WorldInfoRuntimePolicy.fromEntryExtensions(
          model.extensions,
        );
        expect(policy.activation.delayLevel, 3);
      });
    });

    group('recursion flags tolerate foreign numeric shapes', () {
      test('numeric prevent/exclude flags do not fail the import', () async {
        // Same `as bool?` hazard as the delay flag: ST writes booleans here, but
        // third-party editors emit 0/1, which used to throw.
        final parsed = await _parseBook(<String, dynamic>{
          'entries': <String, dynamic>{
            '1': _stEntry(
              uid: 1,
              key: <String>['a'],
              overrides: <String, dynamic>{
                'preventRecursion': 1,
                'excludeRecursion': 0,
              },
            ),
          },
        });
        final entry = parsed.draft.entries.single;
        expect(entry.preventRecursion, isTrue);
        expect(entry.excludeRecursion, isFalse);
      });
    });

    group('broad single-character CJK keys are reported, not repaired', () {
      test('a one-character CJK key warns and names the entry', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Broad',
          'entries': <String, dynamic>{
            '4': _stEntry(
              uid: 4,
              key: <String>['风切台', '塔'],
              overrides: <String, dynamic>{'comment': '世界存续的根基'},
            ),
          },
        });

        expect(parsed.warnings, hasLength(1));
        final warning = parsed.warnings.single;
        expect(warning, contains('"塔"'));
        expect(warning, contains('4'));
        expect(warning, contains('世界存续的根基'));
        // Framed as advice: an author must not read this as a failed import.
        expect(warning, startsWith('Note:'));
        expect(warning, contains('matchWholeWords'));
      });

      test('the warning changes nothing about the parsed entry', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Untouched',
          'entries': <String, dynamic>{
            '0': _stEntry(uid: 0, key: <String>['塔', '风切台']),
          },
        });

        expect(parsed.warnings, hasLength(1));
        final entry = parsed.draft.entries.single;
        expect(entry.keys, <String>['塔', '风切台']);
        expect(entry.matchWholeWords, isFalse);
        expect(parsed.draft.entries, hasLength(1));
      });

      test('multi-character and Latin keys stay silent', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Quiet',
          'entries': <String, dynamic>{
            // 队长 produced no measured false hits, so warning on two-character
            // keys would be noise; Latin keys have real word boundaries.
            '0': _stEntry(uid: 0, key: <String>['队长', 'Nobunaga', 'a', '1']),
          },
        });

        expect(parsed.warnings, isEmpty);
      });

      test('every broad key on an entry is reported', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Several',
          'entries': <String, dynamic>{
            '0': _stEntry(uid: 0, key: <String>['塔', '信', '菲']),
          },
        });

        expect(parsed.warnings, hasLength(3));
        expect(parsed.warnings.any((w) => w.contains('"塔"')), isTrue);
        expect(parsed.warnings.any((w) => w.contains('"信"')), isTrue);
        expect(parsed.warnings.any((w) => w.contains('"菲"')), isTrue);
      });

      test('secondary keys are checked too', () async {
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Secondary',
          'entries': <String, dynamic>{
            '0': _stEntry(
              uid: 0,
              key: <String>['风切台'],
              overrides: <String, dynamic>{
                'keysecondary': <String>['塔'],
              },
            ),
          },
        });

        expect(parsed.warnings, hasLength(1));
        expect(parsed.warnings.single, contains('"塔"'));
      });

      test('canonical input is not second-guessed', () async {
        // No ST dialect marker anywhere, so this book is already Starry-shaped
        // and its keys are not ours to comment on.
        final parsed = await _parseBook(<String, dynamic>{
          'name': 'Canonical',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': '0',
              'keys': <String>['塔'],
              'content': 'lore',
              'enabled': true,
            },
          ],
        });

        expect(parsed.warnings, isEmpty);
        expect(parsed.draft.entries.single.keys, <String>['塔']);
      });
    });
  });
}

/// Reads the recursion level out of the canonical activation policy.
int? _delayLevelOf(WorldInfoEntryModel entry) {
  final policy = entry.extensions['activationPolicy'];
  if (policy is! Map) return null;
  final level = policy['delayLevel'];
  return level is int ? level : null;
}

/// Parses a stand-alone world-book JSON string through the real service.
Future<List<WorldInfoEntryModel>> _parseWorldBookJson(String json) async {
  final dir = await Directory.systemTemp.createTemp('starry_uid_test_');
  try {
    final path = '${dir.path}/book.json';
    await File(path).writeAsString(json);
    final parsed = await CardParseService(
      uuid: _seededUuid(909),
      clock: _frozenClock,
    ).parseWorldBookFile(path);
    return parsed.draft.entries;
  } finally {
    await dir.delete(recursive: true);
  }
}
