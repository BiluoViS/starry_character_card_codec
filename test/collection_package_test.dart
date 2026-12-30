import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

StarryCollectionPackage _package() {
  final skill = SkillAsset(
    id: 'skill',
    displayName: 'Role',
    summary: 'Act',
    files: [
      SkillFile.text(
        'SKILL.md',
        '---\nname: role\ndescription: Act\n---\n\nAct.',
      ),
      SkillFile(
        path: 'assets/reference.bin',
        bytes: Uint8List.fromList([0, 255, 10]),
      ),
    ],
  );
  return StarryCollectionPackage(
    collection: AssetCollection(id: 'set', name: 'Set'),
    items: [
      AssetCollectionItem(
        id: 'member',
        collectionId: 'set',
        targetType: 'skill',
        targetId: skill.id,
        group: 'Roleplay',
        note: 'Start here',
      ),
    ],
    resources: [
      StarryCollectionResource(
        id: skill.id,
        resourceType: 'skill',
        data: skill.toJson(),
      ),
    ],
  );
}

void main() {
  const codec = StarryCollectionPackageCodec();
  test('collection round trip preserves membership and real Skill files', () {
    final original = _package();
    final bytes = codec.encode(original);
    final manifest =
        jsonDecode(
              utf8.decode(
                ZipDecoder()
                        .decodeBytes(bytes)
                        .files
                        .firstWhere((file) => file.name == kStarryManifestPath)
                        .content
                    as List<int>,
              ),
            )
            as Map<String, dynamic>;
    expect(probeExchangeAsset(bytes), (
      kind: ExchangeAssetKind.collection,
      container: ExchangeContainer.starry,
    ));
    expect(manifest['package_version'], 1);
    expect(manifest.containsKey('worldbook_revisions'), isFalse);
    final decoded = codec.decode(bytes);
    expect(decoded.worldbookRevisions, isEmpty);
    expect(decoded.collection.toJson(), original.collection.toJson());
    expect(decoded.items.single.toJson(), original.items.single.toJson());
    expect(decoded.resources.single.data, original.resources.single.data);
  });
  test('V1 revision body is inventoried and verified', () {
    final original = _package();
    final revision = {
      'worldbook': {'id': 'book', 'name': 'Historical'},
      'entries': <Map<String, dynamic>>[],
    };
    final bytes = codec.encode(
      StarryCollectionPackage(
        collection: original.collection,
        items: original.items,
        resources: [
          ...original.resources,
          const StarryCollectionResource(
            id: 'pin',
            resourceType: 'character_worldbook_binding',
            data: {'id': 'pin', 'worldbook_id': 'book'},
          ),
        ],
        worldbookRevisions: {'pin': revision},
      ),
    );
    expect(codec.decode(bytes).worldbookRevisions, {'pin': revision});
    const path = 'worldbook_revisions/pin.json';
    final changed = Archive();
    for (final file in ZipDecoder().decodeBytes(bytes)) {
      if (file.name != path) changed.addFile(file);
    }
    final tampered = utf8.encode(
      jsonEncode({
        ...revision,
        'worldbook': {'id': 'book', 'name': 'Unexpected'},
      }),
    );
    changed.addFile(ArchiveFile(path, tampered.length, tampered));
    expect(
      () => codec.decode(Uint8List.fromList(ZipEncoder().encode(changed))),
      throwsFormatException,
    );
  });
  test('collection accepts only integer V1', () {
    final files = ZipDecoder().decodeBytes(codec.encode(_package())).files;
    final manifest =
        jsonDecode(
              utf8.decode(
                files
                        .firstWhere((file) => file.name == kStarryManifestPath)
                        .content
                    as List<int>,
              ),
            )
            as Map<String, dynamic>;
    for (final version in [null, 0, 2, 3, '1', 1.0, 1.5]) {
      manifest['package_version'] = version;
      final archive = Archive();
      for (final file in files) {
        if (file.name != kStarryManifestPath) archive.addFile(file);
      }
      final bytes = utf8.encode(jsonEncode(manifest));
      archive.addFile(ArchiveFile(kStarryManifestPath, bytes.length, bytes));
      expect(
        () => codec.decode(Uint8List.fromList(ZipEncoder().encode(archive))),
        throwsFormatException,
        reason: 'package_version=$version',
      );
    }
  });
  test('collection retains distinct authors for its root and members', () {
    final original = _package();
    final authors = {
      for (final id in ['set', 'skill'])
        id: <String, Object?>{
          'kind': 'external',
          'id': '',
          'name': '$id original writer',
          'avatar': '',
          'delegated': false,
        },
    };
    final decoded = codec.decode(
      codec.encode(
        StarryCollectionPackage(
          collection: original.collection,
          items: original.items,
          resources: original.resources,
          assetAttributions: authors,
        ),
      ),
    );
    expect(decoded.assetAttributions, authors);
    expect(decoded.collection.toJson(), original.collection.toJson());
    expect(decoded.resources.single.data, original.resources.single.data);
  });
  test('missing member prevents export', () {
    final original = _package();
    expect(
      () => codec.encode(
        StarryCollectionPackage(
          collection: original.collection,
          items: original.items,
          resources: [],
        ),
      ),
      throwsFormatException,
    );
  });
  test('unlisted file and tampered Skill bytes are rejected', () {
    for (final path in ['extra.md', 'skills/skill/SKILL.md']) {
      final archive = ZipDecoder().decodeBytes(codec.encode(_package()));
      final changed = Archive();
      for (final file in archive) {
        if (file.name != path) changed.addFile(file);
      }
      final bytes = utf8.encode('tampered');
      changed.addFile(ArchiveFile(path, bytes.length, bytes));
      expect(
        () => codec.decode(Uint8List.fromList(ZipEncoder().encode(changed))),
        throwsFormatException,
      );
    }
  });
}
