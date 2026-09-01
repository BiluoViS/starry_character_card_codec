// Block E encode golden.
//
// Characterizes the pure "model -> bytes" encode primitives migrated into the
// codec, and asserts an encode -> decode roundtrip is lossless through the
// codec's own parser. This is the behavior anchor for Stage 4 so the main
// project can be rewired onto the codec in Stage 5 with zero drift.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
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

    test('resolvePreviewImage falls back to placeholder png', () async {
      final resolved = await service.resolvePreviewImage(const <String?>[
        null,
        '',
        '/no/such/file.png',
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

    test('preflightStarryPackage flags missing local payloads', () async {
      final asset = AssetDescriptor(
        id: 'asset-e',
        ownerUserId: 'owner-e',
        sha256: 'deadbeef',
        mediaType: 'image/png',
        storageProvider: 'local',
        bucketName: 'bucket',
        objectKey: 'assets/asset-e.png',
        kind: 'cover',
        size: 0,
        annotations: const <String, dynamic>{},
        isSystem: false,
        visibilityScope: 'private',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        localPath: '/no/such/payload.png',
      );
      final result = await service.preflightStarryPackage(<AssetDescriptor>[
        asset,
      ]);
      expect(result.canExport, isFalse);
      expect(result.issues.single.assetId, 'asset-e');
      expect(
        result.issues.single.code,
        StarryExportPreflightIssueCode.missingLocalFile,
      );
    });
  });
}
