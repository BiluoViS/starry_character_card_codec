import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

Uint8List _card(Object media) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'name': 'Synthetic card',
      'character_book': {
        'name': 'Synthetic book',
        'entries': <Object>[],
        'extensions': {'starry_media': media},
      },
    }),
  ),
);

Uint8List _container(String format, Uint8List card) {
  if (format == 'json') return card;
  final archive = Archive()
    ..addFile(ArchiveFile('card.json', card.length, card));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  final parser = CanonicalCharacterPackageParseService();
  for (final format in ['json', 'charx']) {
    test('$format excludes an unselected malformed embedded book', () {
      final bytes = _container(format, _card('opaque-invalid-media'));
      final parsed = parser.parseBytes(
        bytes,
        originalFilename: 'synthetic.$format',
        includeEmbeddedWorldbook: false,
      );
      expect(parsed.character.name, 'Synthetic card');
      expect(parsed.worldbooks, isEmpty);
      expect(parsed.worldbookBindings, isEmpty);
      expect(parsed.normalizedWorldbooksJson, isEmpty);
      expect(parsed.normalizedCharacterJson, isNot(contains('character_book')));
      expect(parsed.assetAttributions, isEmpty);
      expect(
        () => parser.parseBytes(bytes, originalFilename: 'synthetic.$format'),
        throwsFormatException,
      );
    });

    test('$format selection preserves the normal included-book path', () {
      final bytes = _container(format, _card({'vendor': 'keep'}));
      final included = parser.parseBytes(
        bytes,
        originalFilename: 'synthetic.$format',
      );
      expect(included.worldbooks.single.name, 'Synthetic book');
      expect(
        included.worldbooks.single.extensions[WorldBookDraft.mediaExtensionKey],
        {'vendor': 'keep'},
      );
      expect(
        included.worldbookBindings.single.referenceType,
        WorldbookBindingReferenceType.embedded,
      );
      final excluded = parser.parseBytes(
        bytes,
        originalFilename: 'synthetic.$format',
        includeEmbeddedWorldbook: false,
      );
      expect(excluded.character.name, included.character.name);
      expect(excluded.subjectSha256, included.subjectSha256);
      expect(excluded.worldbooks, isEmpty);
      expect(excluded.worldbookBindings, isEmpty);
    });
  }

  test(
    'file entry forwards the selection with the original bytes untouched',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'starry-embedded-selection-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/synthetic.json');
      final bytes = _card('opaque-invalid-media');
      await file.writeAsBytes(bytes);
      final skipped = await parser.parse(
        file.path,
        includeEmbeddedWorldbook: false,
      );
      expect(skipped.character.name, 'Synthetic card');
      expect(skipped.worldbooks, isEmpty);
      await expectLater(parser.parse(file.path), throwsFormatException);
      expect(await file.readAsBytes(), bytes);
    },
  );

  test(
    'a self-contained .starry package still includes its own book',
    () async {
      final included = parser.parseBytes(
        _card({'vendor': 'keep'}),
        originalFilename: 'synthetic.json',
      );
      final now = DateTime.utc(2026);
      final bytes = await const CardExportService().exportStarryPackage(
        StarryPackageExportInput(
          character: included.character,
          authorship: included.authorship,
          preset: CharacterPreset(
            id: 'preset',
            ownerUserId: 'local',
            characterId: included.character.id,
            name: 'Default',
            slug: 'default',
            description: '',
            isDefault: true,
            isArchived: false,
            createdAt: now,
            updatedAt: now,
          ),
          relations: const [],
          worldbookBindings: included.worldbookBindings,
          worldbooks: included.worldbooks,
          media: const [],
          live2dAliasMappings: const [],
          live2dBindings: const [],
          layeredSpriteMappings: const [],
        ),
      );
      final mandatory = parser.parseBytes(
        bytes,
        originalFilename: 'synthetic.starry',
        includeEmbeddedWorldbook: false,
      );
      expect(mandatory.worldbooks.single.name, 'Synthetic book');
      expect(
        mandatory.worldbookBindings.single.referenceType,
        WorldbookBindingReferenceType.embedded,
      );
    },
  );
}
