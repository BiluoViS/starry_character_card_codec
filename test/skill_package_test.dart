import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

SkillAsset _skill() => SkillAsset(
  id: 'lawine-skill',
  displayName: '拉薇演绎',
  summary: '判断与行动',
  scope: SkillScope.characterBound,
  eagerPaths: ['references/core.md'],
  files: [
    SkillFile.text(
      'SKILL.md',
      '---\nname: lawine\ndescription: 角色演绎\ncustom: retain\n---\n\n读取 references/core.md。\n',
    ),
    SkillFile.text('references/core.md', '公开边界与行动规则。\n'),
    SkillFile.text('references/examples.md', '可选示例。\n'),
    SkillFile(
      path: 'assets/sample.bin',
      bytes: Uint8List.fromList([0, 255, 3]),
    ),
  ],
);

CharacterSkillBinding _binding({String characterId = 'character'}) =>
    CharacterSkillBinding(
      id: 'binding',
      characterId: characterId,
      skillId: 'lawine-skill',
      skillSnapshot: _skill(),
      enabled: false,
      activation: SkillActivation.onDemand,
      required: true,
      sortOrder: 7,
      purpose: '关系边界',
    );

Future<Uint8List> _characterPackage({List<CharacterSkillBinding>? bindings}) {
  final now = DateTime.utc(2026);
  return const CardExportService().exportStarryPackage(
    StarryPackageExportInput(
      character: Character(
        id: 'character',
        ownerUserId: 'local',
        name: '拉薇',
        nickname: '',
        description: '',
        personality: '',
        scenario: '',
        firstMessage: '',
        alternateGreetings: const [],
        exampleMessages: '',
        systemPrompt: '',
        postHistoryInstructions: '',
        creatorNotes: '',
        characterVersion: '1.1.1-rechecked',
        tags: const [],
        isSystem: false,
        visibilityScope: 'private',
        createdAt: now,
        updatedAt: now,
      ),
      authorship: null,
      preset: CharacterPreset(
        id: 'preset',
        ownerUserId: 'local',
        characterId: 'character',
        name: '默认',
        slug: 'default',
        description: '',
        isDefault: true,
        isArchived: false,
        createdAt: now,
        updatedAt: now,
      ),
      relations: const [],
      worldbookBindings: const [],
      worldbooks: const [],
      media: const [],
      live2dAliasMappings: const [],
      live2dBindings: const [],
      layeredSpriteMappings: const [],
      skills: [_skill()],
      skillBindings: bindings ?? [_binding()],
    ),
  );
}

Uint8List _rewrite(
  Uint8List bytes, {
  Map<String, List<int>> replace = const {},
  Set<String> remove = const {},
}) {
  final archive = Archive();
  for (final file in ZipDecoder().decodeBytes(bytes)) {
    if (remove.contains(file.name) || replace.containsKey(file.name)) continue;
    archive.addFile(file);
  }
  for (final entry in replace.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Map<String, dynamic> _manifest(Uint8List bytes) =>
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

void main() {
  test(
    'directory import preserves hosted and conditional metadata through package',
    () {
      const codec = StarrySkillPackageCodec();
      final archive = Archive();
      final contents = {
        'role/SKILL.md':
            '---\nname: role\ndescription: Role\n'
            'eager_paths: ["core.md"]\nhosted_eager_paths: []\n'
            'conditional_paths: {"ready":{"requires_condition":"ready","files":["branch.md"]}}\n'
            '---\nRole',
        'role/core.md': 'CORE',
        'role/branch.md': 'BRANCH',
      };
      for (final entry in contents.entries) {
        final bytes = utf8.encode(entry.value);
        archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
      }
      final skill = codec.importFile(
        Uint8List.fromList(ZipEncoder().encode(archive)),
        fileName: 'role.zip',
        id: 'role',
      );
      expect(skill.hostedEagerPaths, isEmpty);
      expect(skill.conditionalPaths['ready']!.files, ['branch.md']);
      expect(codec.decode(codec.encode(skill)).toJson(), skill.toJson());
    },
  );
  test(
    'standalone cover is self-contained and rejects missing or corrupt bytes',
    () {
      const codec = StarrySkillPackageCodec();
      final bytes = Uint8List.fromList([10, 20, 30]);
      final hash = sha256.convert(bytes).toString();
      final skill = _skill().copyWith(coverContentHash: DraftField.set(hash));
      final package = codec.encode(
        skill,
        media: [
          PackagedMedia(
            contentHash: hash,
            mediaType: 'image/webp',
            archivePath: 'asset_blobs/$hash/content',
            fileName: 'content',
            bytes: bytes,
          ),
        ],
      );
      expect(codec.decode(package).toJson(), skill.toJson());
      expect(codec.packagedMedia(package).single.bytes, bytes);
      expect(() => codec.encode(skill), throwsFormatException);
      expect(
        () => codec.decode(
          _rewrite(package, remove: {'asset_blobs/$hash/content'}),
        ),
        throwsFormatException,
      );
      expect(
        () => codec.decode(
          _rewrite(
            package,
            replace: {
              'asset_blobs/$hash/content': [1, 2, 3],
            },
          ),
        ),
        throwsFormatException,
      );
    },
  );
  test('standard single-directory Skill zip keeps reference bytes', () {
    final archive = Archive();
    for (final file in _skill().files) {
      archive.addFile(
        ArchiveFile('role/${file.path}', file.bytes.length, file.bytes),
      );
    }
    final decoded = const StarrySkillPackageCodec().importFile(
      Uint8List.fromList(ZipEncoder().encode(archive)),
      fileName: 'role.zip',
      id: 'imported',
    );
    expect(decoded.id, 'imported');
    expect(decoded.displayName, 'lawine');
    expect(decoded.file('assets/sample.bin')!.bytes, [0, 255, 3]);
    expect(decoded.file('references/core.md')!.readText(), '公开边界与行动规则。\n');
    expect(decoded.eagerPaths, isEmpty);
  });
  const codec = StarrySkillPackageCodec();
  final parser = CanonicalCharacterPackageParseService();
  ParsedCanonicalCharacterPackage parse(Uint8List bytes) =>
      parser.parseBytes(bytes, originalFilename: 'character.starry');

  test(
    'standalone skill preserves original document, references and binary',
    () {
      final skill = _skill();
      final decoded = codec.decode(codec.encode(skill));
      expect(decoded.toJson(), skill.toJson());
      expect(decoded.instructionText(), contains('公开边界'));
      expect(decoded.instructionText(), isNot(contains('可选示例')));
    },
  );

  test('standalone Skill retains a separate acquisition claim', () {
    final origins = {
      'lawine-skill': <String, Object?>{
        'owner_user_id': 'account',
        'resource_type': 'skill',
        'resource_id': 'working-id',
      },
    };
    final bytes = codec.encode(_skill(), acquisitionOrigins: origins);
    expect(probeExchangeAsset(bytes), (
      kind: ExchangeAssetKind.skill,
      container: ExchangeContainer.starry,
    ));
    expect(codec.acquisitionOrigins(bytes), origins);
    expect(codec.decode(bytes).toJson(), _skill().toJson());
    expect(
      () => codec.encode(
        _skill(),
        acquisitionOrigins: {'missing': origins.values.single},
      ),
      throwsFormatException,
    );
  });

  test('standalone Skill keeps author outside editable content', () {
    final authors = {
      _skill().id: <String, Object?>{
        'kind': 'external',
        'id': '',
        'name': 'Original writer',
        'avatar': '',
        'delegated': false,
      },
    };
    final bytes = codec.encode(_skill(), assetAttributions: authors);
    expect(codec.assetAttributions(bytes), authors);
    expect(codec.decode(bytes).toJson(), _skill().toJson());
    expect(
      () => codec.encode(
        _skill(),
        assetAttributions: {'unrelated': authors.values.single},
      ),
      throwsFormatException,
    );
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
    manifest['asset_attributions'] = {'unrelated': authors.values.single};
    expect(
      () => codec.decode(
        _rewrite(
          bytes,
          replace: {kStarryManifestPath: utf8.encode(jsonEncode(manifest))},
        ),
      ),
      throwsFormatException,
    );
    expect(codec.assetAttributions(codec.encode(_skill())), isEmpty);
  });

  test(
    'V1 character roundtrip preserves author version, Skill and disabled binding',
    () async {
      final bytes = await _characterPackage();
      final decoded = parse(bytes);
      expect(probeExchangeAsset(bytes), (
        kind: ExchangeAssetKind.character,
        container: ExchangeContainer.starry,
      ));
      expect(_manifest(bytes)['package_version'], 1);
      expect(decoded.character.characterVersion, '1.1.1-rechecked');
      expect(decoded.skills.single.toJson(), _skill().toJson());
      expect(decoded.skillBindings.single.toJson(), _binding().toJson());
      final zip = ZipDecoder().decodeBytes(bytes);
      expect(
        zip.files.map((file) => file.name),
        contains('skills/lawine-skill/SKILL.md'),
      );
    },
  );

  test(
    'V1 character package rejects missing Skill inventory or binding file',
    () async {
      final bytes = await _characterPackage(bindings: []);
      final archive = ZipDecoder().decodeBytes(bytes);
      final manifest = _manifest(bytes);
      manifest.remove('skills');
      final old = _rewrite(
        bytes,
        remove: {
          kStarrySkillBindingsJsonPath,
          ...archive.files
              .where((file) => file.name.startsWith('skills/'))
              .map((file) => file.name),
        },
        replace: {'manifest.json': utf8.encode(jsonEncode(manifest))},
      );
      expect(() => parse(old), throwsFormatException);
      expect(
        () => parse(_rewrite(bytes, remove: {kStarrySkillBindingsJsonPath})),
        throwsFormatException,
      );
      expect(
        () => parse(
          _rewrite(
            bytes,
            replace: {'manifest.json': utf8.encode(jsonEncode(manifest))},
          ),
        ),
        throwsFormatException,
      );
    },
  );

  test('character and standalone Skill accept only integer V1', () async {
    for (final bytes in [await _characterPackage(), codec.encode(_skill())]) {
      final manifest = _manifest(bytes);
      expect(manifest['package_version'], 1);
      for (final version in [null, 0, 2, 3, '1', 1.0, 1.5]) {
        manifest['package_version'] = version;
        final invalid = _rewrite(
          bytes,
          replace: {kStarryManifestPath: utf8.encode(jsonEncode(manifest))},
        );
        expect(
          () => manifest['package_type'] == kStarryCharacterPackageType
              ? parse(invalid)
              : codec.decode(invalid),
          throwsFormatException,
          reason: 'package_version=$version',
        );
      }
    }
  });

  test('tampering, missing and unlisted Skill files are rejected', () {
    final bytes = codec.encode(_skill());
    expect(
      () => codec.decode(
        _rewrite(
          bytes,
          replace: {
            'skills/lawine-skill/references/core.md': utf8.encode('changed'),
          },
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => codec.decode(
        _rewrite(bytes, remove: {'skills/lawine-skill/references/core.md'}),
      ),
      throwsFormatException,
    );
    expect(
      () => codec.decode(
        _rewrite(
          bytes,
          replace: {'skills/lawine-skill/unlisted.md': utf8.encode('unlisted')},
        ),
      ),
      throwsFormatException,
    );
  });

  test('traversal and case-folded duplicate archive members are rejected', () {
    final bytes = codec.encode(_skill());
    for (final path in ['../escape', 'skills\\escape', 'MANIFEST.JSON']) {
      expect(
        () => codec.decode(_rewrite(bytes, replace: {path: utf8.encode('{}')})),
        throwsFormatException,
        reason: path,
      );
    }
  });

  test('binding cannot name another character or absent Skill', () async {
    await expectLater(
      _characterPackage(bindings: [_binding(characterId: 'other')]),
      throwsFormatException,
    );
    await expectLater(
      _characterPackage(bindings: [_binding().copyWith(skillId: 'missing')]),
      throwsFormatException,
    );
    await expectLater(
      _characterPackage(
        bindings: [
          _binding(),
          _binding().copyWith(id: 'duplicate'),
        ],
      ),
      throwsFormatException,
    );
  });

  test('reserved metadata path and duplicate skill ids cannot be exported', () {
    expect(
      () => codec.encode(
        _skill().copyWith(
          files: [..._skill().files, SkillFile.text('skill.json', '{}')],
        ),
      ),
      throwsFormatException,
    );
  });
}
