// Decode golden for the character-card + worldbook FORMAT decode surface
// (Block E). Migrated verbatim from the main project's Stage 0 characterization
// test; it pins the deterministic, clock/uuid-free behavior of the decode
// services so any drift introduced by the package extraction is caught here.
//
// Determinism strategy:
//   * UUIDs are seeded via `Uuid(goptions: GlobalOptions(MathRNG(seed: ...)))`.
//   * `DateTime.now()` is now injected via `FrozenClock`, so timestamps are
//     reproducible; we still strip timestamp keys where the surface serializes
//     them, matching the original baseline assertions.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

/// Recursively removes volatile timestamp keys so comparisons stay
/// deterministic across serialization surfaces.
dynamic _stripTimestamps(dynamic value) {
  if (value is Map) {
    final out = <String, dynamic>{};
    value.forEach((key, dynamic v) {
      if (key == 'created_at' || key == 'updated_at') return;
      out[key.toString()] = _stripTimestamps(v);
    });
    return out;
  }
  if (value is List) {
    return value.map<dynamic>(_stripTimestamps).toList();
  }
  return value;
}

/// A single legacy PNG `tEXt` chunk carrying the base64 `chara` payload, wrapped
/// in a minimal-but-valid PNG signature + IHDR + the tEXt chunk + IEND.
Uint8List _pngWithCharaChunk(Map<String, dynamic> card) {
  final payload = base64Encode(utf8.encode(jsonEncode(card)));
  final builder = BytesBuilder();
  builder.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  void writeChunk(String type, List<int> data) {
    final len = data.length;
    builder.add(<int>[
      (len >> 24) & 0xFF,
      (len >> 16) & 0xFF,
      (len >> 8) & 0xFF,
      len & 0xFF,
    ]);
    builder.add(ascii.encode(type));
    builder.add(data);
    builder.add(const <int>[
      0,
      0,
      0,
      0,
    ]); // CRC placeholder (decoder ignores it)
  }

  writeChunk('IHDR', List<int>.filled(13, 0));
  final textData = <int>[...ascii.encode('chara'), 0, ...ascii.encode(payload)];
  writeChunk('tEXt', textData);
  writeChunk('IEND', const <int>[]);
  return builder.toBytes();
}

Map<String, dynamic> _legacyV2Card() => <String, dynamic>{
  // Legacy top-level aliases (no `data` wrapper): exercises alias coalescing.
  'char_name': 'Legacy Hero',
  'char_persona': 'Brave and terse.',
  'world_scenario': 'A ruined city at dusk.',
  'char_greeting': 'Halt. Who goes there?',
  'example_dialogue': '<START>\nUser: hi\nHero: State your business.',
  'personality': 'stoic',
  'creator_notes': 'legacy import note',
  'character_version': '2.1',
  'tags': <String>['legacy', 'guard'],
};

Map<String, dynamic> _v3CardWithBook() => <String, dynamic>{
  'spec': 'chara_card_v3',
  'spec_version': '3.0',
  'data': <String, dynamic>{
    'name': 'Aria',
    'nickname': 'Ari',
    'description': 'A curious archivist.',
    'personality': 'inquisitive',
    'scenario': 'The endless library.',
    'first_mes': 'Welcome, traveler.',
    'mes_example': '<START>\nUser: hello\nAria: Books await.',
    'alternate_greetings': <String>['Oh, a visitor!', 'You again?'],
    'system_prompt': 'Stay in character.',
    'post_history_instructions': 'Never break the fourth wall.',
    'creator': 'author-42',
    'creator_notes': 'v3 note',
    'character_version': '3.4',
    'tags': <String>['library', 'lore'],
    'extensions': <String, dynamic>{
      'unknown_vendor_flag': true,
      'nested': <String, dynamic>{'keep': 'me'},
      'talkativeness': 0.8,
      'depth_prompt': <String, dynamic>{
        'prompt': 'Stay mysterious.',
        'depth': 2,
        'role': 'system',
      },
    },
    'character_book': <String, dynamic>{
      'name': 'Library Lore',
      'description': 'World facts.',
      'scan_depth': 6,
      'recursive_scanning': true,
      'extensions': <String, dynamic>{'wb_vendor': 'x'},
      'entries': <Map<String, dynamic>>[
        <String, dynamic>{
          'uid': 7,
          'comment': 'The Index',
          'content': 'Everything is catalogued.',
          'keys': <String>['index', 'catalog'],
          'secondary_keys': <String>['archive'],
          'enabled': true,
          'position': 'before_char',
          'probability': 80,
          'depth': 3,
          'group': 'core',
          'group_weight': 5,
          'prevent_recursion': true,
          'extensions': <String, dynamic>{'entry_vendor': 42},
        },
      ],
    },
  },
};

void main() {
  group('Block E decode golden - CanonicalCharacterPackageParseService', () {
    test(
      'legacy JSON: alias coalescing + seeded ids + source metadata',
      () async {
        final dir = await Directory.systemTemp.createTemp('be_golden_json_');
        final path = '${dir.path}/legacy.json';
        await File(path).writeAsString(jsonEncode(_legacyV2Card()));

        final parsed = await CanonicalCharacterPackageParseService(
          uuid: _seededUuid(101),
          clock: _frozenClock,
        ).parse(path);

        expect(parsed.normalizedCharacterJson['name'], 'Legacy Hero');
        expect(
          parsed.normalizedCharacterJson['description'],
          'Brave and terse.',
        );
        expect(
          parsed.normalizedCharacterJson['scenario'],
          'A ruined city at dusk.',
        );
        expect(
          parsed.normalizedCharacterJson['first_message'],
          'Halt. Who goes there?',
        );
        expect(
          parsed.normalizedCharacterJson['example_messages'],
          '<START>\nUser: hi\nHero: State your business.',
        );
        expect(parsed.normalizedCharacterJson['tags'], <String>[
          'legacy',
          'guard',
        ]);

        // Authorship carries the attribution relation only; creator notes and
        // character version belong to the character card body now.
        expect(
          parsed.normalizedAuthorshipJson.containsKey('creator_notes'),
          isFalse,
        );
        expect(
          parsed.normalizedAuthorshipJson.containsKey(
            'source_character_version',
          ),
          isFalse,
        );
        expect(
          parsed.normalizedCharacterJson['creator_notes'],
          'legacy import note',
        );
        expect(parsed.normalizedCharacterJson['character_version'], '2.1');
        expect(parsed.character.creatorNotes, 'legacy import note');
        expect(parsed.character.characterVersion, '2.1');
        // No talkativeness in the legacy file -> neutral default, never null.
        expect(parsed.character.talkativeness, 0.5);

        expect(parsed.worldbooks, isEmpty);
        expect(parsed.relations, isEmpty);

        expect(parsed.sourceFormat, 'json');
        expect(parsed.mediaType, 'application/json');
        expect(parsed.originalFilename, 'legacy.json');
        expect(parsed.character.name, 'Legacy Hero');

        await dir.delete(recursive: true);
      },
    );

    test(
      'v3 JSON with embedded character_book: worldbook + embedded binding',
      () async {
        final dir = await Directory.systemTemp.createTemp('be_golden_v3_');
        final path = '${dir.path}/aria.json';
        await File(path).writeAsString(jsonEncode(_v3CardWithBook()));

        final parsed = await CanonicalCharacterPackageParseService(
          uuid: _seededUuid(202),
          clock: _frozenClock,
        ).parse(path);

        expect(parsed.normalizedCharacterJson['name'], 'Aria');
        expect(parsed.normalizedCharacterJson['alternate_greetings'], <String>[
          'Oh, a visitor!',
          'You again?',
        ]);
        // v3 `data.extensions.talkativeness` / `depth_prompt` are lifted to the
        // internal first-class character fields at this codec boundary.
        expect(parsed.character.talkativeness, 0.8);
        expect(parsed.character.depthPrompt, isNotNull);
        expect(parsed.character.depthPrompt!.text, 'Stay mysterious.');
        expect(parsed.character.depthPrompt!.depth, 2);
        expect(parsed.character.creatorNotes, 'v3 note');
        expect(parsed.character.characterVersion, '3.4');

        final book =
            parsed.normalizedCharacterJson['character_book']
                as Map<String, dynamic>;
        expect((book['extensions'] as Map)['wb_vendor'], 'x');

        expect(parsed.worldbooks, hasLength(1));
        final wb = parsed.worldbooks.single;
        expect(wb.name, 'Library Lore');
        expect(wb.scanDepth, 6);
        expect(wb.recursiveScanning, isTrue);
        expect(wb.entries, hasLength(1));

        final entry = wb.entries.single;
        expect(entry.entryUid, '7');
        expect(entry.comment, 'The Index');
        expect(entry.content, 'Everything is catalogued.');
        expect(entry.keys, <String>['index', 'catalog']);
        expect(entry.secondaryKeys, <String>['archive']);
        expect(entry.probability, 80);
        expect(entry.depth, 3);
        expect(entry.groupName, 'core');
        expect(entry.groupWeight, 5);
        expect(entry.preventRecursion, isTrue);
        expect((entry.extensions)['entry_vendor'], 42);

        // The card's `character_book` is split out into a standalone worldbook,
        // so what records that it arrived *with* the card is the binding kind.
        // This replaces an assertion on a worldbook preset relation carrying
        // `settings['character_book_export']`, which stated the same fact in a
        // preset-scoped row plus a free-form settings key — and which the export
        // path could not act on for any book attached through the linking UI.
        expect(parsed.worldbookBindings, hasLength(1));
        final binding = parsed.worldbookBindings.single;
        expect(binding.worldbookId, wb.id);
        expect(binding.characterId, parsed.character.id);
        expect(binding.referenceType, WorldbookBindingReferenceType.embedded);
        expect(binding.enabled, isTrue);

        // A legacy card has no assets, Live2D model or sprite sheet, so it has
        // no preset-scoped presentation configuration at all.
        expect(parsed.relations, isEmpty);

        expect(parsed.suggestedPresetName, 'Aria Default');
        expect(parsed.suggestedPresetSlug, 'default');

        await dir.delete(recursive: true);
      },
    );

    test('PNG chara chunk: decodes card + captures avatar bytes', () async {
      final dir = await Directory.systemTemp.createTemp('be_golden_png_');
      final path = '${dir.path}/card.png';
      final bytes = _pngWithCharaChunk(_v3CardWithBook());
      await File(path).writeAsBytes(bytes);

      final parsed = await CanonicalCharacterPackageParseService(
        uuid: _seededUuid(303),
        clock: _frozenClock,
      ).parse(path);

      expect(parsed.sourceFormat, 'png');
      expect(parsed.mediaType, 'image/png');
      expect(parsed.avatarExtension, '.png');
      expect(parsed.avatarBytes, isNotNull);
      expect(parsed.avatarBytes!.length, bytes.length);
      expect(parsed.normalizedCharacterJson['name'], 'Aria');
      expect(parsed.worldbooks, hasLength(1));

      await dir.delete(recursive: true);
    });

    test('unsupported extension is rejected with FormatException', () async {
      final dir = await Directory.systemTemp.createTemp('be_golden_bad_');
      final path = '${dir.path}/card.txt';
      await File(path).writeAsString('not a card');
      // Must be awaited: the un-awaited future kept the file handle open and
      // made the temp-dir cleanup below fail on Windows (OS error 32).
      await expectLater(
        CanonicalCharacterPackageParseService().parse(path),
        throwsA(isA<FormatException>()),
      );
      await dir.delete(recursive: true);
    });
  });

  // Regression: the embedded-character_book path used to skip dialect
  // translation entirely. _worldbookFromJson reads canonical snake_case, so a
  // SillyTavern card's camelCase entry keys were dropped and replaced by
  // defaults -- the entry imported, minus its activation rules, with no error.
  // The standalone "import a worldbook" path (CardParseService) always
  // translated, so the same file behaved differently depending on which entry
  // point the user picked.
  group('Block E decode golden - embedded character_book dialect', () {
    test('camelCase entry keys survive the character-import path', () async {
      final dir = await Directory.systemTemp.createTemp('be_dialect_emb_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final path = '${dir.path}/dialect.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'spec': 'chara_card_v2',
          'spec_version': '2.0',
          'data': <String, dynamic>{
            'name': 'Dialect',
            'character_book': <String, dynamic>{
              'name': 'ST Lore',
              // SillyTavern object-map form, keyed by stringified uid.
              'entries': <String, dynamic>{
                '4': <String, dynamic>{
                  'uid': 4,
                  'content': 'lore body',
                  // Dialect spellings of the key lists.
                  'key': <String>['alpha'],
                  'keysecondary': <String>['beta'],
                  // camelCase flags that the canonical reader cannot see.
                  'selectiveLogic': 2,
                  'useProbability': false,
                  'caseSensitive': true,
                  'matchWholeWords': true,
                  'preventRecursion': true,
                  'excludeRecursion': true,
                  'automationId': 'auto-7',
                  'addMemo': true,
                  'scanDepth': 11,
                  'groupWeight': 6,
                  'groupOverride': 1,
                  'useGroup': true,
                  'useGroupScoring': true,
                  // disable is the inverse of canonical enabled.
                  'disable': true,
                },
              },
            },
          },
        }),
      );

      final parsed = await CanonicalCharacterPackageParseService(
        uuid: _seededUuid(931),
        clock: _frozenClock,
      ).parse(path);

      expect(parsed.worldbooks, hasLength(1));
      final entry = parsed.worldbooks.single.entries.single;

      expect(entry.entryUid, '4');
      expect(entry.keys, <String>['alpha']);
      expect(entry.secondaryKeys, <String>['beta']);
      expect(entry.selectiveLogic, 2);
      expect(entry.useProbability, isFalse);
      expect(entry.caseSensitive, isTrue);
      expect(entry.matchWholeWords, isTrue);
      expect(entry.preventRecursion, isTrue);
      expect(entry.excludeRecursion, isTrue);
      expect(entry.automationId, 'auto-7');
      expect(entry.addMemo, isTrue);
      expect(entry.entryScanDepth, 11);
      expect(entry.groupWeight, 6);
      expect(entry.groupOverride, 1);
      expect(entry.useGroup, isTrue);
      expect(entry.useGroupScoring, isTrue);
      // disable: true must land as enabled == false, not as the default true.
      expect(entry.enabled, isFalse);
    });

    test('SillyTavern order becomes negated insertion_order', () async {
      final dir = await Directory.systemTemp.createTemp('be_dialect_order_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final path = '${dir.path}/order.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'spec': 'chara_card_v2',
          'spec_version': '2.0',
          'data': <String, dynamic>{
            'name': 'Ordered',
            'character_book': <String, dynamic>{
              'name': 'Ordered Lore',
              'entries': <String, dynamic>{
                '1': <String, dynamic>{
                  'uid': 1,
                  'content': 'a',
                  // ST order is injection priority sorted DESCENDING; canonical
                  // insertion_order is compared ASCENDING, so it lands negated.
                  'order': 25,
                },
              },
            },
          },
        }),
      );

      final parsed = await CanonicalCharacterPackageParseService(
        uuid: _seededUuid(932),
        clock: _frozenClock,
      ).parse(path);

      expect(parsed.worldbooks.single.entries.single.insertionOrder, -25);
    });
  });

  group('Block E decode golden - CardParseService', () {
    test(
      'parseCharacterFile (JSON): canonical spec + draft + embedded book',
      () async {
        final dir = await Directory.systemTemp.createTemp('be_golden_cps_');
        final path = '${dir.path}/aria.json';
        await File(path).writeAsString(jsonEncode(_v3CardWithBook()));

        final parsed = await CardParseService(
          uuid: _seededUuid(404),
          clock: _frozenClock,
        ).parseCharacterFile(path);

        expect(parsed.canonicalJson['spec'], 'chara_card_v3');
        expect(parsed.canonicalJson['spec_version'], '3.0');
        expect(parsed.draft.name, 'Aria');
        expect(parsed.draft.nickname, 'Ari');
        expect(parsed.draft.characterVersion, '3.4');
        expect(parsed.draft.tags, <String>['library', 'lore']);
        expect(parsed.draft.alternateGreetings, <String>[
          'Oh, a visitor!',
          'You again?',
        ]);

        // `extensions` only exists at the v3 file protocol edge: the canonical
        // image keeps vendor keys verbatim, while the internal draft exposes
        // talkativeness / depth_prompt as first-class fields (no `extensions`).
        final canonicalData =
            parsed.canonicalJson['data'] as Map<String, dynamic>;
        final canonicalExtensions =
            canonicalData['extensions'] as Map<String, dynamic>;
        expect(canonicalExtensions['unknown_vendor_flag'], true);
        expect(parsed.draft.talkativeness, 0.8);
        expect(parsed.draft.depthPrompt, isNotNull);
        expect(parsed.draft.depthPrompt!.text, 'Stay mysterious.');
        expect(parsed.draft.depthPrompt!.depth, 2);
        expect(parsed.draft.depthPrompt!.role, 'system');
        expect(parsed.draft.creatorNotes, 'v3 note');

        expect(parsed.embeddedWorldBook, isNotNull);
        final book = parsed.embeddedWorldBook!;
        expect(book.name, 'Library Lore');
        expect(book.entries, hasLength(1));
        expect(book.entries.single.comment, 'The Index');

        await dir.delete(recursive: true);
      },
    );

    test(
      'parseWorldBookFile (JSON): canonical normalization + advanced fields',
      () async {
        final dir = await Directory.systemTemp.createTemp('be_golden_wb_');
        final path = '${dir.path}/book.json';
        final book = <String, dynamic>{
          'name': 'Standalone Lore',
          'description': 'A separate world book file.',
          'scan_depth': 5,
          'token_budget': 2048,
          'recursive_scanning': true,
          'extensions': <String, dynamic>{'top_vendor': 'y'},
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': 11,
              'comment': 'Prime',
              'content': 'Prime content.',
              'keys': <String>['prime'],
              'enabled': true,
              'position': 'after_char',
              'probability': 55,
              'group': 'g1',
              'group_override': 1,
              'vectorized': true,
              'extensions': <String, dynamic>{'entry_v': 9},
            },
          ],
        };
        await File(path).writeAsString(jsonEncode(book));

        final parsed = await CardParseService(
          uuid: _seededUuid(505),
          clock: _frozenClock,
        ).parseWorldBookFile(path);

        expect(parsed.canonicalJson['name'], 'Standalone Lore');
        expect(parsed.canonicalJson['scan_depth'], 5);
        expect(parsed.canonicalJson['token_budget'], 2048);
        expect(parsed.canonicalJson['recursive_scanning'], true);
        expect((parsed.canonicalJson['extensions'] as Map)['top_vendor'], 'y');

        expect(parsed.draft.entries, hasLength(1));
        final entry = parsed.draft.entries.single;
        final entryJson =
            _stripTimestamps(entry.toJson()) as Map<String, dynamic>;
        expect(entryJson['comment'], 'Prime');
        expect(entryJson['content'], 'Prime content.');

        await dir.delete(recursive: true);
      },
    );

    // Book-level scan/cascade settings and authoring metadata used to be dropped
    // on this path: neither `_normalizeWorldBookJson` nor `_worldBookFromJson`
    // read them, so a file asking for `max_recursion_depth: 7` silently ran at
    // the default 3. The gap was one-directional and therefore invisible in a
    // naive round trip test written against our own exports: `toCanonicalJson`
    // has always *written* all four, so export → import lost them without any
    // error. Assert non-default values for every field so a future regression
    // shows up as a concrete mismatch rather than an accidental agreement with
    // the defaults.
    test('parseWorldBookFile (JSON): book-level fields survive', () async {
      final dir = await Directory.systemTemp.createTemp('be_golden_wb_book_');
      final path = '${dir.path}/book.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'name': 'Cascade Lore',
          'description': 'Book-level settings.',
          'scan_depth': 6,
          'token_budget': 4096,
          'recursive_scanning': true,
          'max_recursion_depth': 7,
          'allow_entry_cascade': false,
          'tags': <String>['lore', 'cascade'],
          'creator_notes': 'Mind the recursion depth.',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{'uid': 1, 'content': 'x'},
          ],
        }),
      );

      final parsed = await CardParseService(
        uuid: _seededUuid(707),
        clock: _frozenClock,
      ).parseWorldBookFile(path);

      // The canonical image is what the draft is built from, so the keys have to
      // survive there too — dropping them mid-way is unrecoverable downstream.
      expect(parsed.canonicalJson['max_recursion_depth'], 7);
      expect(parsed.canonicalJson['allow_entry_cascade'], false);
      expect(parsed.canonicalJson['tags'], <String>['lore', 'cascade']);
      expect(
        parsed.canonicalJson['creator_notes'],
        'Mind the recursion depth.',
      );

      final draft = parsed.draft;
      expect(draft.recursiveScanning, true);
      // The one with runtime teeth: caps keyword cascading once recursive
      // scanning is on.
      expect(draft.maxRecursionDepth, 7);
      expect(draft.allowEntryCascade, false);
      expect(draft.tags, <String>['lore', 'cascade']);
      expect(draft.creatorNotes, 'Mind the recursion depth.');

      await dir.delete(recursive: true);
    });

    test('parseWorldBookFile (JSON): book-level defaults when absent', () async {
      final dir = await Directory.systemTemp.createTemp('be_golden_wb_def_');
      final path = '${dir.path}/book.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'name': 'Bare Lore',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{'uid': 1, 'content': 'x'},
          ],
        }),
      );

      final parsed = await CardParseService(
        uuid: _seededUuid(708),
        clock: _frozenClock,
      ).parseWorldBookFile(path);

      // SillyTavern exports carry none of these, which is the common case; the
      // defaults must match the `.starry` package path
      // (`canonical_character_package_parse_service.dart`) so the same book does
      // not behave differently depending on which container it arrived in.
      expect(parsed.draft.maxRecursionDepth, 3);
      expect(parsed.draft.allowEntryCascade, true);
      expect(parsed.draft.tags, isEmpty);
      expect(parsed.draft.creatorNotes, isEmpty);

      await dir.delete(recursive: true);
    });

    test(
      'parseWorldBookFile (JSON): export → import round trip is closed',
      () async {
        final dir = await Directory.systemTemp.createTemp('be_golden_wb_rt_');
        final path = '${dir.path}/book.json';
        await File(path).writeAsString(
          jsonEncode(<String, dynamic>{
            'name': 'Round Trip',
            'scan_depth': 6,
            'token_budget': 4096,
            'recursive_scanning': true,
            'max_recursion_depth': 7,
            'allow_entry_cascade': false,
            'tags': <String>['a'],
            'creator_notes': 'notes',
            'entries': <Map<String, dynamic>>[
              <String, dynamic>{'uid': 1, 'content': 'x'},
            ],
          }),
        );

        final service = CardParseService(
          uuid: _seededUuid(709),
          clock: _frozenClock,
        );
        final first = await service.parseWorldBookFile(path);

        // Re-import our own export. This is the check that would have caught the
        // gap: the writer was already complete, only the reader was short, so
        // every book lost these four fields each time it made the trip.
        final rePath = '${dir.path}/book2.json';
        await File(
          rePath,
        ).writeAsString(jsonEncode(first.draft.toCanonicalJson()));
        final second = await service.parseWorldBookFile(rePath);

        expect(second.draft.scanDepth, first.draft.scanDepth);
        expect(second.draft.tokenBudget, first.draft.tokenBudget);
        expect(second.draft.recursiveScanning, first.draft.recursiveScanning);
        expect(second.draft.maxRecursionDepth, first.draft.maxRecursionDepth);
        expect(second.draft.allowEntryCascade, first.draft.allowEntryCascade);
        expect(second.draft.tags, first.draft.tags);
        expect(second.draft.creatorNotes, first.draft.creatorNotes);

        await dir.delete(recursive: true);
      },
    );

    test('embedded character_book: book-level fields survive', () async {
      final dir = await Directory.systemTemp.createTemp('be_golden_emb_book_');
      final path = '${dir.path}/card.json';
      await File(path).writeAsString(
        jsonEncode(<String, dynamic>{
          'spec': 'chara_card_v2',
          'spec_version': '2.0',
          'data': <String, dynamic>{
            'name': 'Booked',
            'character_book': <String, dynamic>{
              'name': 'Inner Lore',
              'recursive_scanning': true,
              'max_recursion_depth': 9,
              'allow_entry_cascade': false,
              'tags': <String>['inner'],
              'creator_notes': 'embedded notes',
              'entries': <Map<String, dynamic>>[
                <String, dynamic>{'uid': 1, 'content': 'x'},
              ],
            },
          },
        }),
      );

      final parsed = await CardParseService(
        uuid: _seededUuid(710),
        clock: _frozenClock,
      ).parseCharacterFile(path);

      // Standalone books and embedded ones share `_worldBookFromJson`, so this
      // guards against a future fix that only patches the standalone entry point.
      final book = parsed.embeddedWorldBook!;
      expect(book.maxRecursionDepth, 9);
      expect(book.allowEntryCascade, false);
      expect(book.tags, <String>['inner']);
      expect(book.creatorNotes, 'embedded notes');

      await dir.delete(recursive: true);
    });
  });
}
