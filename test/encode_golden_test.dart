// Block E encode golden.
//
// Characterizes the pure "model -> bytes" encode primitives migrated into the
// codec, and asserts an encode -> decode roundtrip is lossless through the
// codec's own parser. This is the behavior anchor for Stage 4 so the main
// project can be rewired onto the codec in Stage 5 with zero drift.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_character_card_codec/src/decode/decode_utils.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';
import 'package:test/test.dart';
import 'package:uuid/data.dart';
import 'package:uuid/rng.dart';
import 'package:uuid/uuid.dart';

Uuid _seededUuid(int seed) =>
    Uuid(goptions: GlobalOptions(MathRNG(seed: seed)));

final Clock _frozenClock = FrozenClock(DateTime.utc(2024, 1, 1));

CharacterDraft _draft({
  Map<String, dynamic>? embeddedWorldBookJson,
  String? avatarPath,
}) {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return CharacterDraft(
    id: 'char-e',
    name: 'Encode Golden',
    description: 'A character used to characterize encode output.',
    personality: 'methodical',
    scenario: 'lab',
    firstMessage: 'hello',
    groupOnlyGreetings: const ['Hello everyone.'],
    loreConditions: const {
      'visit': LoreConditionDefinition(label: 'Visit the harbor'),
    },
    createdAt: ts,
    modifiedAt: ts,
    embeddedWorldBookJson: embeddedWorldBookJson,
    avatarPath: avatarPath,
  );
}

void main() {
  group('Block E encode golden', () {
    const service = CardExportService();

    test('exportCharacterJson embeds character_book under data', () {
      final book = WorldBookDraft.empty(id: 'wb-e', now: DateTime.utc(2026));
      final withBook =
          jsonDecode(
                service.exportCharacterJson(_draft(), embeddedWorldBook: book),
              )
              as Map<String, dynamic>;
      final data = withBook['data'] as Map<String, dynamic>;
      expect(data.containsKey('character_book'), isTrue);

      final withoutBook =
          jsonDecode(service.exportCharacterJson(_draft()))
              as Map<String, dynamic>;
      final dataNoBook =
          (withoutBook['data'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
      expect(dataNoBook.containsKey('character_book'), isFalse);
    });

    test('exportCharacterPng -> decode roundtrip is lossless', () async {
      // No avatar path -> placeholder PNG is generated, chara chunk embedded.
      final draft = _draft();
      final pngBytes = await service.exportCharacterPng(draft);
      expect(
        pngBytes.sublist(0, 8),
        orderedEquals(const <int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ]),
      );
      final embedded = extractPngTextChunk(pngBytes, 'chara');
      expect(embedded, isNotNull);
      final cardJson =
          jsonDecode(utf8.decode(base64Decode(embedded!)))
              as Map<String, dynamic>;
      expect(cardJson['spec'], isNotNull);

      // Full decode through the codec parser.
      final tempDir = await Directory.systemTemp.createTemp('encode_golden');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final pngPath = '${tempDir.path}/card.png';
      await File(pngPath).writeAsBytes(pngBytes);
      final parsed = await CardParseService(
        uuid: _seededUuid(701),
        clock: _frozenClock,
      ).parseCharacterFile(pngPath);
      expect(parsed.draft.name, 'Encode Golden');
      expect(parsed.draft.groupOnlyGreetings, ['Hello everyone.']);
      expect(parsed.draft.loreConditions['visit']?.label, 'Visit the harbor');
      final canonical = await CanonicalCharacterPackageParseService(
        uuid: _seededUuid(702),
        clock: _frozenClock,
      ).parse(pngPath);
      expect(canonical.character.groupOnlyGreetings, ['Hello everyone.']);
      expect(
        canonical.character.loreConditions['visit']?.label,
        'Visit the harbor',
      );
      expect(parsed.draft.description, contains('characterize encode output'));
      expect(parsed.avatarBytes, isNotNull);
    });

    test('exportCharacterCharX packs card.json + avatar entry', () async {
      final charxBytes = await service.exportCharacterCharX(_draft());
      final archive = ZipDecoder().decodeBytes(charxBytes);
      final names = archive.files.map((f) => f.name).toList();
      expect(names, contains('card.json'));
      expect(names.any((n) => n.startsWith('avatar')), isTrue);

      final cardFile = archive.files.firstWhere((f) => f.name == 'card.json');
      final cardJson =
          jsonDecode(utf8.decode(cardFile.content as List<int>))
              as Map<String, dynamic>;
      expect(cardJson['spec'], isNotNull);
    });

    test('exportWorldBookJson emits canonical draft json', () {
      final book = WorldBookDraft.empty(id: 'wb-e2', now: DateTime.utc(2026));
      final decoded =
          jsonDecode(service.exportWorldBookJson(book)) as Map<String, dynamic>;
      expect(decoded, equals(book.toCanonicalJson()));
    });

    test('resolvePreviewImage falls back to placeholder png', () {
      final resolved = service.resolvePreviewImage(const <Uint8List?>[
        null,
        null,
      ]);
      expect(resolved.extension, '.png');
      expect(
        resolved.bytes.sublist(0, 8),
        orderedEquals(const <int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ]),
      );
    });

    // Bytes that are not a decodable image are skipped rather than accepted, so a
    // damaged cover falls through to the next candidate instead of producing a
    // card whose preview cannot be rendered.
    test('resolvePreviewImage skips undecodable candidates', () {
      final placeholder = service.resolvePreviewImage(const <Uint8List?>[]);
      final resolved = service.resolvePreviewImage(<Uint8List?>[
        Uint8List.fromList(<int>[1, 2, 3]),
        Uint8List(0),
        placeholder.bytes,
      ]);
      expect(resolved.bytes, orderedEquals(placeholder.bytes));
    });

    test('preflightStarryPackage flags media with no bytes', () {
      final result = service.preflightStarryPackage(<StarryExportMedia>[
        StarryExportMedia(
          contentHash: 'a' * 64,
          mediaType: 'image/png',
          bytes: Uint8List(0),
        ),
      ]);
      expect(result.canExport, isFalse);
      expect(result.issues.single.contentHash, 'a' * 64);
      expect(
        result.issues.single.code,
        StarryExportPreflightIssueCode.unavailableContent,
      );
    });

    test('preflightStarryPackage passes media that carries bytes', () {
      final result = service.preflightStarryPackage(<StarryExportMedia>[
        StarryExportMedia(
          contentHash: 'b' * 64,
          mediaType: 'image/png',
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
        ),
      ]);
      expect(result.canExport, isTrue);
      expect(result.issues, isEmpty);
    });
  });

  // How a worldbook is attached has to survive the archive, because it is what
  // export decides `character_book` from. Round trips rather than reading the
  // archive member directly: writing the file is not the same as the decoder
  // being able to reconstruct it, and only the second one is the contract.
  group('.starry worldbook bindings round trip', () {
    const service = CardExportService();

    Future<ParsedCanonicalCharacterPackage> roundTrip(
      List<CharacterWorldbookBinding> bindings,
      List<Worldbook> worldbooks, {
      Uint8List Function(Uint8List)? rewriteArchive,
    }) async {
      final bytes = await service.exportStarryPackage(
        StarryPackageExportInput(
          character: _packageCharacter(),
          authorship: null,
          preset: _packagePreset(),
          relations: const <CharacterPresetRelation>[],
          worldbookBindings: bindings,
          worldbooks: worldbooks,
          media: const <StarryExportMedia>[],
          live2dAliasMappings: const <Live2dAliasMapping>[],
          live2dBindings: const <Live2dBinding>[],
          layeredSpriteMappings: const <LayeredSpriteMapping>[],
        ),
      );
      final tempDir = await Directory.systemTemp.createTemp('starry_wb_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final path = '${tempDir.path}/card.starry';
      await File(path).writeAsBytes(rewriteArchive?.call(bytes) ?? bytes);
      return CanonicalCharacterPackageParseService(
        uuid: _seededUuid(811),
        clock: _frozenClock,
      ).parse(path);
    }

    test(
      'older numeric UIDs decode without reinterpreting string UIDs',
      () async {
        const bookId = 'legacy-uid';
        const rawUids = [5.0, 5, '05', '5.0', 5.25];
        const expectedUids = ['5', '5', '05', '5.0', '5.25'];
        final book = _packageWorldbook(
          bookId,
          entries: [_packageEntry(worldbookId: bookId, insertionOrder: 0)],
        );
        final parsed = await roundTrip(
          [
            _binding(
              id: 'bind-legacy',
              worldbookId: bookId,
              referenceType: WorldbookBindingReferenceType.embedded,
            ),
          ],
          [book],
          rewriteArchive: (bytes) {
            final archive = ZipDecoder().decodeBytes(bytes);
            final modified = Archive();
            for (final file in archive.files) {
              if (file.name != 'worldbooks/$bookId.json') {
                modified.addFile(file);
                continue;
              }
              final data = decodeJsonObject(file.content, file.name);
              final entry = (data['entries'] as List).single as Map;
              final patched = utf8.encode(
                jsonEncode({
                  ...data,
                  'entries': [
                    for (final uid in rawUids) {...entry, 'uid': uid},
                  ],
                }),
              );
              modified.addFile(ArchiveFile(file.name, patched.length, patched));
            }
            return ZipEncoder().encodeBytes(modified);
          },
        );
        final entries = parsed.worldbooks.single.entries;
        expect(entries.map((entry) => entry.entryUid), expectedUids);
        expect(
          entries.map((entry) => entry.id),
          expectedUids.map((uid) => '$bookId:$uid'),
        );
      },
    );

    test('an embedded binding survives export and import', () async {
      final book = _packageWorldbook('wb-embedded');
      final parsed = await roundTrip(
        <CharacterWorldbookBinding>[
          _binding(
            id: 'bind-1',
            worldbookId: book.id,
            referenceType: WorldbookBindingReferenceType.embedded,
          ),
        ],
        <Worldbook>[book],
      );

      expect(parsed.worldbookBindings, hasLength(1));
      expect(parsed.character.groupOnlyGreetings, ['Package group greeting.']);
      expect(parsed.character.depthPrompt?.toJson(), {
        'text': '\n  Package depth prompt.  \n',
        'depth': 2,
        'role': 'user',
      });
      expect(
        parsed.worldbookBindings.single.referenceType,
        WorldbookBindingReferenceType.embedded,
      );
      expect(parsed.worldbookBindings.single.worldbookId, book.id);
    });

    // The distinction is the whole point: if both kinds decoded the same way,
    // re-exporting a character would either lose its own book or pack in every
    // book the owner merely linked.
    // Guards the blast radius of the embedded-character_book dialect fix.
    // That fix translates SillyTavern dialect on the *card* import path only.
    // .starry worldbook members are canonical -- this codec wrote them -- and
    // translating them would be actively wrong, because
    // 	ranslateWorldBookEntryDialect reads order as ST injection priority and
    // re-maps it onto insertion_order negated. So a positive insertion_order
    // that survives a round trip unchanged is the assertion that the fix did not
    // leak onto this path.
    test(
      'canonical insertion_order is not re-mapped on the package path',
      () async {
        final entry = _packageEntry(
          worldbookId: 'wb-canonical',
          insertionOrder: 25,
        );
        final book = _packageWorldbook(
          'wb-canonical',
          entries: <WorldbookEntry>[entry],
        );
        final parsed = await roundTrip(
          <CharacterWorldbookBinding>[
            _binding(
              id: 'bind-canonical',
              worldbookId: book.id,
              referenceType: WorldbookBindingReferenceType.embedded,
            ),
          ],
          <Worldbook>[book],
        );

        final decoded = parsed.worldbooks.single.entries.single;
        expect(decoded.insertionOrder, 25);
        // The dialect translator would also have consumed order and rewritten
        // the key lists; confirm they arrived verbatim.
        expect(decoded.keys, <String>['canon']);
        expect(decoded.enabled, isTrue);
      },
    );

    test(
      'pinned revision and qualified lore survive package round trip',
      () async {
        final book = _packageWorldbook(
          'pinned',
          entries: [
            _packageEntry(
              worldbookId: 'pinned',
              insertionOrder: 99,
              budgetPriority: 80,
            ),
          ],
        );
        final now = DateTime.utc(2026);
        final binding = CharacterWorldbookBinding(
          id: 'pin',
          characterId: 'char-pkg',
          worldbookId: book.id,
          createdAt: now,
          updatedAt: now,
          pinnedRevision: 'revision-a',
          pinnedContentDigest: worldbookContentDigest(book),
        );
        final restored = await roundTrip([binding], [book]);
        expect(restored.worldbookBindings.single.pinnedRevision, 'revision-a');
        expect(
          restored.worldbookBindings.single.matchesPinnedContent(
            restored.worldbooks.single,
          ),
          isTrue,
        );
        expect(restored.worldbooks.single.entries.single.budgetPriority, 80);
        expect(
          restored
              .worldbooks
              .single
              .entries
              .single
              .eligibility!
              .requiredConditions,
          ['visit'],
        );
        expect(
          restored
              .worldbooks
              .single
              .entries
              .single
              .unitProjections
              .single
              .unitId,
          'curfew',
        );
        expect(
          roundTrip([binding], [book.copyWith(name: 'changed')]),
          throwsFormatException,
        );
      },
    );

    test('embedded and reference bindings stay distinguishable', () async {
      final own = _packageWorldbook('wb-own');
      final linked = _packageWorldbook('wb-linked');
      final parsed = await roundTrip(
        <CharacterWorldbookBinding>[
          _binding(
            id: 'bind-own',
            worldbookId: own.id,
            referenceType: WorldbookBindingReferenceType.embedded,
          ),
          _binding(
            id: 'bind-linked',
            worldbookId: linked.id,
            referenceType: WorldbookBindingReferenceType.reference,
          ),
        ],
        <Worldbook>[own, linked],
      );

      final byId = <String, CharacterWorldbookBinding>{
        for (final binding in parsed.worldbookBindings)
          binding.worldbookId: binding,
      };
      expect(byId, hasLength(2));
      expect(
        byId[own.id]!.referenceType,
        WorldbookBindingReferenceType.embedded,
      );
      expect(
        byId[linked.id]!.referenceType,
        WorldbookBindingReferenceType.reference,
      );
    });

    test('a binding naming a book the archive lacks is rejected', () async {
      await expectLater(
        roundTrip(<CharacterWorldbookBinding>[
          _binding(
            id: 'bind-dangling',
            worldbookId: 'wb-not-packaged',
            referenceType: WorldbookBindingReferenceType.embedded,
          ),
        ], const <Worldbook>[]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('missing worldbook'),
          ),
        ),
      );
    });
  });
}

Character _packageCharacter() {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return Character(
    id: 'char-pkg',
    ownerUserId: 'owner-pkg',
    name: 'Package Golden',
    nickname: '',
    description: '',
    personality: '',
    scenario: '',
    firstMessage: '',
    alternateGreetings: const <String>[],
    groupOnlyGreetings: const ['Package group greeting.'],
    depthPrompt: const CharacterDepthPrompt(
      text: '\n  Package depth prompt.  \n',
      depth: 2,
      role: 'user',
    ),
    exampleMessages: '',
    systemPrompt: '',
    postHistoryInstructions: '',
    creatorNotes: '',
    characterVersion: '1.0',
    tags: const <String>[],
    isSystem: false,
    visibilityScope: 'private',
    createdAt: ts,
    updatedAt: ts,
  );
}

CharacterPreset _packagePreset() {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return CharacterPreset(
    id: 'preset-pkg',
    ownerUserId: 'owner-pkg',
    characterId: 'char-pkg',
    name: 'Default',
    slug: 'default',
    description: '',
    isDefault: true,
    isArchived: false,
    createdAt: ts,
    updatedAt: ts,
  );
}

Worldbook _packageWorldbook(
  String id, {
  List<WorldbookEntry> entries = const <WorldbookEntry>[],
}) {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return Worldbook(
    id: id,
    ownerUserId: 'owner-pkg',
    name: 'Book $id',
    description: '',
    scanDepth: 4,
    tokenBudget: null,
    recursiveScanning: false,
    maxRecursionDepth: 3,
    allowEntryCascade: true,
    tags: const <String>[],
    creatorNotes: '',
    extensions: const <String, dynamic>{},
    isSystem: false,
    visibilityScope: 'private',
    createdAt: ts,
    updatedAt: ts,
    entries: entries,
  );
}

WorldbookEntry _packageEntry({
  required String worldbookId,
  required int insertionOrder,
  int budgetPriority = 0,
}) {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return WorldbookEntry(
    id: '$worldbookId:1',
    worldbookId: worldbookId,
    entryUid: '1',
    comment: 'canonical entry',
    content: 'canonical body',
    keys: const <String>['canon'],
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
    insertionOrder: insertionOrder,
    budgetPriority: budgetPriority,
    eligibility: const LoreEligibility(requiredConditions: ['visit']),
    unitProjections: const [
      PromptUnitIdentity(
        assetId: 'harbor',
        revision: 'a',
        unitId: 'curfew',
        scope: 'present',
      ),
    ],
    vectorizedValue: null,
    displayIndex: 0,
    isFavorite: false,
    extensions: const <String, dynamic>{},
    createdAt: ts,
    updatedAt: ts,
  );
}

CharacterWorldbookBinding _binding({
  required String id,
  required String worldbookId,
  required WorldbookBindingReferenceType referenceType,
}) {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return CharacterWorldbookBinding(
    id: id,
    characterId: 'char-pkg',
    worldbookId: worldbookId,
    referenceType: referenceType,
    createdAt: ts,
    updatedAt: ts,
  );
}
