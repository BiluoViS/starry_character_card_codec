import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';
import 'package:uuid/uuid.dart';

import '../schema/starry_package_schema.dart';
import '../schema/starry_skill_archive.dart';
import 'decode_utils.dart';
import 'sillytavern_worldbook_dialect.dart';

class ParsedCanonicalCharacterPackage {
  const ParsedCanonicalCharacterPackage({
    required this.presetId,
    required this.character,
    required this.authorship,
    required this.worldbooks,
    required this.worldbookBindings,
    required this.packagedMedia,
    required this.live2dAliasMappings,
    required this.live2dBindings,
    required this.layeredSpriteMappings,
    required this.suggestedPresetName,
    required this.suggestedPresetSlug,
    required this.suggestedPresetDescription,
    required this.relations,
    required this.sourceFormat,
    required this.mediaType,
    required this.size,
    required this.originalFilename,
    required this.subjectSha256,
    required this.normalizedCharacterJson,
    required this.normalizedAuthorshipJson,
    required this.normalizedWorldbooksJson,
    required this.normalizedAssetsJson,
    required this.normalizedMappingsJson,
    this.avatarBytes,
    this.avatarExtension,
    this.skills = const [],
    this.skillBindings = const [],
    this.acquisitionOrigins = const {},
    this.assetAttributions = const {},
  });

  final String presetId;
  final Character character;
  final CharacterAuthorship? authorship;
  final List<Worldbook> worldbooks;

  /// How each decoded worldbook is attached to the character.
  ///
  /// For a SillyTavern card this is the card's own `character_book`, which the
  /// importer splits out into a standalone worldbook — so it arrives as an
  /// `embedded` binding, recording that the book came *with* the card rather than
  /// having been linked to it. Without that mark, re-exporting the card would
  /// silently drop its `character_book`.
  final List<CharacterWorldbookBinding> worldbookBindings;
  final List<SkillAsset> skills;
  final List<CharacterSkillBinding> skillBindings;
  final Map<String, Map<String, Object?>> acquisitionOrigins;
  final Map<String, Map<String, Object?>> assetAttributions;

  /// Media physically present in the archive, addressed by content hash.
  ///
  /// Replaces the former `assets` + `packagedAssetPayloads` pair. Those were two
  /// views of the same media -- a descriptor row and the bytes it pointed at --
  /// which had to be cross-checked for agreement on every read. One list keyed by
  /// the hash of the bytes cannot disagree with itself.
  final List<PackagedMedia> packagedMedia;
  final List<Live2dAliasMapping> live2dAliasMappings;
  final List<Live2dBinding> live2dBindings;
  final List<LayeredSpriteMapping> layeredSpriteMappings;
  final String suggestedPresetName;
  final String suggestedPresetSlug;
  final String suggestedPresetDescription;

  /// Preset-scoped presentation configuration. Never carries worldbooks.
  final List<CharacterPresetRelation> relations;

  final String sourceFormat;
  final String mediaType;
  final int size;
  final String originalFilename;
  final String subjectSha256;
  final Map<String, dynamic> normalizedCharacterJson;
  final Map<String, dynamic> normalizedAuthorshipJson;
  final List<Map<String, dynamic>> normalizedWorldbooksJson;
  final List<Map<String, dynamic>> normalizedAssetsJson;
  final Map<String, dynamic> normalizedMappingsJson;
  final Uint8List? avatarBytes;
  final String? avatarExtension;
}

/// Decodes a character package (`.starry` / `.png` / `.charx` / `.json`) into a
/// canonical, DB-ready [ParsedCanonicalCharacterPackage].
///
/// This is a pure "bytes -> data model" transform: it performs no persistence,
/// no ID remapping against existing rows, and no asset writes. Time and identity
/// are injected ([Clock], [Uuid]) so callers/tests get deterministic output.
class CanonicalCharacterPackageParseService {
  CanonicalCharacterPackageParseService({Uuid? uuid, Clock? clock})
    : _uuid = uuid ?? const Uuid(),
      _clock = clock ?? const SystemClock();

  final Uuid _uuid;
  final Clock _clock;

  Future<ParsedCanonicalCharacterPackage> parse(String filePath) async {
    final file = File(filePath);
    final bytes = await file.readAsBytes();
    return parseBytes(bytes, originalFilename: file.uri.pathSegments.last);
  }

  ParsedCanonicalCharacterPackage parseBytes(
    Uint8List bytes, {
    required String originalFilename,
  }) {
    final filePath = originalFilename;
    final lowerPath = filePath.toLowerCase();
    if (lowerPath.endsWith('.starry')) {
      return _parseStarryArchive(bytes, originalFilename: originalFilename);
    }

    Map<String, dynamic> rawJson;
    Uint8List? avatarBytes;
    String? avatarExtension;
    if (lowerPath.endsWith('.png')) {
      final encoded = extractPngTextChunk(bytes, 'chara');
      if (encoded == null || encoded.isEmpty) {
        throw const FormatException('No character data found in PNG');
      }
      rawJson = decodeJsonObject(base64Decode(encoded), 'PNG chara chunk');
      avatarBytes = bytes;
      avatarExtension = '.png';
    } else if (lowerPath.endsWith('.charx')) {
      final archive = ZipDecoder().decodeBytes(bytes);
      ArchiveFile? cardFile;
      ArchiveFile? avatarFile;
      for (final file in archive) {
        if (!file.isFile) continue;
        if (file.name == 'card.json') {
          cardFile = file;
        } else if (looksLikeImage(file.name) && avatarFile == null) {
          avatarFile = file;
        }
      }
      if (cardFile == null) {
        throw const FormatException('No card.json found in CharX archive');
      }
      rawJson = decodeJsonObject(
        cardFile.content as List<int>,
        'CharX card.json',
      );
      if (avatarFile != null) {
        avatarBytes = Uint8List.fromList(avatarFile.content as List<int>);
        avatarExtension = extensionFromFileName(avatarFile.name);
      }
    } else if (lowerPath.endsWith('.json')) {
      rawJson = decodeJsonObject(bytes, 'JSON card');
    } else {
      throw FormatException('Unsupported import format: $filePath');
    }

    final now = _clock.now();
    final characterId = _uuid.v4();
    final characterJson = _normalizeLegacyCharacterJson(rawJson);
    final authorshipJson = _normalizeLegacyAuthorshipJson(rawJson);
    final embeddedWorldbookJson = mapOrNull(characterJson['character_book']);
    final embeddedAttribution = mapOrNull(
      embeddedWorldbookJson?['extensions'],
    )?['starry_asset_attribution'];
    final worldbooks = embeddedWorldbookJson == null
        ? const <Worldbook>[]
        : <Worldbook>[
            _worldbookFromJson(
              _translateEmbeddedWorldbookDialect(embeddedWorldbookJson),
              id: _uuid.v4(),
              ownerUserId: 'local',
              now: now,
            ),
          ];

    final character = Character(
      id: characterId,
      ownerUserId: 'local',
      name: (characterJson['name'] ?? '').toString(),
      nickname: (characterJson['nickname'] ?? '').toString(),
      description: (characterJson['description'] ?? '').toString(),
      personality: (characterJson['personality'] ?? '').toString(),
      scenario: (characterJson['scenario'] ?? '').toString(),
      firstMessage: (characterJson['first_message'] ?? '').toString(),
      alternateGreetings:
          (characterJson['alternate_greetings'] as List<dynamic>? ?? const [])
              .map((item) => item.toString())
              .toList(growable: false),
      exampleMessages: (characterJson['example_messages'] ?? '').toString(),
      groupOnlyGreetings:
          (characterJson['group_only_greetings'] as List<dynamic>? ?? const [])
              .map((item) => item.toString())
              .toList(growable: false),
      systemPrompt: (characterJson['system_prompt'] ?? '').toString(),
      postHistoryInstructions:
          (characterJson['post_history_instructions'] ?? '').toString(),
      depthPrompt: _readDepthPromptValue(characterJson['depth_prompt']),
      talkativeness: parseTalkativeness(characterJson['talkativeness']),
      creatorNotes: (characterJson['creator_notes'] ?? '').toString(),
      characterVersion: _readCharacterVersionValue(characterJson),
      loreConditions: parseLoreConditions(characterJson['lore_conditions']),
      tags: (characterJson['tags'] as List<dynamic>? ?? const [])
          .map((item) => item.toString())
          .toList(growable: false),
      isSystem: false,
      visibilityScope: 'private',
      createdAt: now,
      updatedAt: now,
    );
    final authorship = _isEmptyAuthorship(authorshipJson)
        ? null
        : CharacterAuthorship(
            id: _uuid.v4(),
            characterId: characterId,
            creatorUserId: (authorshipJson['creator_user_id'] ?? '').toString(),
            createdAt: now,
            updatedAt: now,
          );
    // A SillyTavern card's `character_book` is split out into a standalone
    // worldbook, so what records that it came *with* the card is the binding's
    // `embedded` kind. Previously this produced a worldbook relation carrying
    // `settings['character_book_export']`, which put the same fact in a
    // preset-scoped row and in a free-form settings key.
    final worldbookBindings = worldbooks
        .map(
          (worldbook) => CharacterWorldbookBinding(
            id: _uuid.v4(),
            characterId: characterId,
            worldbookId: worldbook.id,
            referenceType: WorldbookBindingReferenceType.embedded,
            createdAt: now,
            updatedAt: now,
          ),
        )
        .toList(growable: false);
    return ParsedCanonicalCharacterPackage(
      presetId: characterId,
      character: character,
      authorship: authorship,
      worldbooks: worldbooks,
      worldbookBindings: worldbookBindings,
      packagedMedia: const <PackagedMedia>[],
      live2dAliasMappings: const <Live2dAliasMapping>[],
      live2dBindings: const <Live2dBinding>[],
      layeredSpriteMappings: const <LayeredSpriteMapping>[],
      suggestedPresetName: character.name.isEmpty
          ? 'Default'
          : '${character.name} Default',
      suggestedPresetSlug: 'default',
      suggestedPresetDescription: '',
      // A legacy card carries no preset-scoped presentation configuration: it has
      // no assets, no Live2D model and no sprite sheet to order.
      relations: const <CharacterPresetRelation>[],
      assetAttributions: readStarryAssetAttributions(
        embeddedAttribution == null
            ? null
            : {worldbooks.single.id: embeddedAttribution},
        resourceIds: worldbooks.map((book) => book.id).toSet(),
      ),
      sourceFormat: lowerPath.endsWith('.charx')
          ? 'charx'
          : lowerPath.endsWith('.png')
          ? 'png'
          : 'json',
      mediaType: lowerPath.endsWith('.charx')
          ? 'application/zip'
          : lowerPath.endsWith('.png')
          ? 'image/png'
          : 'application/json',
      size: bytes.length,
      originalFilename: originalFilename,
      subjectSha256: sha256.convert(bytes).toString(),
      normalizedCharacterJson: characterJson,
      normalizedAuthorshipJson: authorshipJson,
      normalizedWorldbooksJson: worldbooks
          .map((item) => item.toJson())
          .toList(),
      normalizedAssetsJson: const <Map<String, dynamic>>[],
      normalizedMappingsJson: const <String, dynamic>{},
      avatarBytes: avatarBytes,
      avatarExtension: avatarExtension,
    );
  }

  ParsedCanonicalCharacterPackage _parseStarryArchive(
    Uint8List bytes, {
    required String originalFilename,
  }) {
    final files = indexStarryArchive(bytes);
    final manifest = _readRequiredJson(files, kStarryManifestPath);
    if (manifest['package_type'] != kStarryCharacterPackageType ||
        manifest['package_version'] is! int ||
        manifest['package_version'] != kStarryCharacterPackageVersion) {
      throw const FormatException('Invalid .starry package manifest');
    }
    final skills = readStarrySkills(files, manifest['skills']);
    final skillBindings =
        _readRequiredListJson(files, kStarrySkillBindingsJsonPath)
            .map((raw) {
              if (raw is! Map<String, dynamic>) {
                throw const FormatException('Invalid packaged skill binding');
              }
              return CharacterSkillBinding.fromJson(raw);
            })
            .toList(growable: false);
    final manifestCharacter =
        mapOrNull(manifest['character']) ?? const <String, dynamic>{};
    final manifestAssets = mapOrNull(manifest['assets']);
    if (manifestAssets == null ||
        !manifestAssets.containsKey('asset_ids') ||
        !manifestAssets.containsKey('asset_blob_paths')) {
      throw const FormatException(
        'Invalid .starry package manifest assets section',
      );
    }
    if ((manifestCharacter['character_id'] ?? '').toString().trim().isEmpty ||
        (manifestCharacter['preset_id'] ?? '').toString().trim().isEmpty) {
      throw const FormatException(
        'Invalid .starry package manifest character reference',
      );
    }
    final manifestMappings =
        mapOrNull(manifest['mappings']) ?? const <String, dynamic>{};
    final characterJson = _readRequiredJson(files, kStarryCharacterJsonPath);
    final authorshipJson = _readOptionalJson(files, kStarryAuthorshipJsonPath);
    final presetJson = _readRequiredJson(files, kStarryPresetJsonPath);
    final relationList = _readRequiredListJson(files, kStarryRelationsJsonPath)
        .whereType<Map<dynamic, dynamic>>()
        .map((item) => item.cast<String, dynamic>())
        .toList(growable: false);
    final worldbookBindingList =
        _readRequiredListJson(files, kStarryWorldbookBindingsJsonPath)
            .whereType<Map<dynamic, dynamic>>()
            .map((item) => item.cast<String, dynamic>())
            .toList(growable: false);
    final presetId = (presetJson['id'] ?? manifestCharacter['preset_id'] ?? '')
        .toString()
        .trim();
    if (presetId.isEmpty) {
      throw const FormatException('Invalid .starry package preset id');
    }
    final live2dAliasMappings = files.keys
        .where(
          (path) =>
              path.startsWith(kStarryLive2dAliasMappingsPrefix) &&
              path.endsWith('.json'),
        )
        .map(
          (path) => _live2dAliasMappingFromJson(
            _readRequiredJson(files, path),
            now: _clock.now(),
          ),
        )
        .toList(growable: false);
    final live2dBindings = files.keys
        .where(
          (path) =>
              path.startsWith(kStarryLive2dBindingsPrefix) &&
              path.endsWith('.json'),
        )
        .map(
          (path) => _live2dBindingFromJson(
            _readRequiredJson(files, path),
            now: _clock.now(),
          ),
        )
        .toList(growable: false);
    final layeredSpriteMappings = files.keys
        .where(
          (path) =>
              path.startsWith(kStarryLayeredSpriteMappingsPrefix) &&
              path.endsWith('.json'),
        )
        .map(
          (path) => _layeredSpriteMappingFromJson(
            _readRequiredJson(files, path),
            now: _clock.now(),
          ),
        )
        .toList(growable: false);

    final now = _clock.now();
    final character = Character(
      id:
          (characterJson['id'] ??
                  manifestCharacter['character_id'] ??
                  _uuid.v4())
              .toString(),
      ownerUserId: (characterJson['owner_user_id'] ?? 'local').toString(),
      name: (characterJson['name'] ?? '').toString(),
      nickname: (characterJson['nickname'] ?? '').toString(),
      description: (characterJson['description'] ?? '').toString(),
      personality: (characterJson['personality'] ?? '').toString(),
      scenario: (characterJson['scenario'] ?? '').toString(),
      firstMessage: (characterJson['first_message'] ?? '').toString(),
      alternateGreetings:
          (characterJson['alternate_greetings'] as List<dynamic>? ?? const [])
              .map((item) => item.toString())
              .toList(growable: false),
      exampleMessages: (characterJson['example_messages'] ?? '').toString(),
      groupOnlyGreetings:
          (characterJson['group_only_greetings'] as List<dynamic>? ?? const [])
              .map((item) => item.toString())
              .toList(growable: false),
      systemPrompt: (characterJson['system_prompt'] ?? '').toString(),
      postHistoryInstructions:
          (characterJson['post_history_instructions'] ?? '').toString(),
      depthPrompt: _readDepthPromptValue(characterJson['depth_prompt']),
      talkativeness: parseTalkativeness(characterJson['talkativeness']),
      creatorNotes: (characterJson['creator_notes'] ?? '').toString(),
      characterVersion: _readCharacterVersionValue(characterJson),
      loreConditions: parseLoreConditions(characterJson['lore_conditions']),
      tags: (characterJson['tags'] as List<dynamic>? ?? const [])
          .map((item) => item.toString())
          .toList(growable: false),
      isSystem: characterJson['is_system'] as bool? ?? false,
      visibilityScope: (characterJson['visibility_scope'] ?? 'private')
          .toString(),
      createdAt:
          DateTime.tryParse((characterJson['created_at'] ?? '').toString()) ??
          now,
      updatedAt:
          DateTime.tryParse((characterJson['updated_at'] ?? '').toString()) ??
          now,
    );
    final authorship =
        authorshipJson == null || _isEmptyAuthorship(authorshipJson)
        ? null
        : CharacterAuthorship(
            id: (authorshipJson['id'] ?? _uuid.v4()).toString(),
            characterId: character.id,
            creatorUserId: (authorshipJson['creator_user_id'] ?? '').toString(),
            createdAt:
                DateTime.tryParse(
                  (authorshipJson['created_at'] ?? '').toString(),
                ) ??
                now,
            updatedAt:
                DateTime.tryParse(
                  (authorshipJson['updated_at'] ?? '').toString(),
                ) ??
                now,
          );
    final worldbooks = files.keys
        .where(
          (path) =>
              path.startsWith(kStarryWorldbooksPrefix) &&
              path.endsWith('.json'),
        )
        .map(
          (path) => _worldbookFromJson(
            _readRequiredJson(files, path),
            id: path.split('/').last.replaceAll('.json', ''),
            ownerUserId: 'local',
            now: now,
          ),
        )
        .toList(growable: false);
    final packagedMedia = _readPackagedMedia(files);
    final relations = relationList
        .map(
          (json) => CharacterPresetRelation(
            id: (json['id'] ?? _uuid.v4()).toString(),
            presetId: '',
            targetType: (json['target_type'] ?? '').toString(),
            targetId: (json['target_id'] ?? '').toString(),
            role: (json['role'] ?? '').toString(),
            profile: (json['profile'] ?? 'default').toString(),
            enabled: json['enabled'] as bool? ?? true,
            sortOrder: json['sort_order'] as int? ?? 0,
            isPrimary: json['is_primary'] as bool? ?? false,
            exportIncluded: json['export_included'] as bool? ?? true,
            settings:
                (json['settings'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
            annotations:
                (json['annotations'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
            createdAt:
                DateTime.tryParse((json['created_at'] ?? '').toString()) ?? now,
            updatedAt:
                DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? now,
          ),
        )
        .toList(growable: false);
    // Parsed through the shared entity so the package and storage agree on the
    // wire shape by construction. Unlike the relation list above, this does not
    // re-implement field reading with local `??` fallbacks.
    final worldbookBindings = worldbookBindingList
        .map(CharacterWorldbookBinding.fromJson)
        .toList(growable: false);
    validateManifestCharacterIds(
      manifestCharacterId: manifestCharacter['character_id']?.toString() ?? '',
      manifestPresetId: manifestCharacter['preset_id']?.toString() ?? '',
      characterId: character.id,
      presetId: presetId,
    );
    validateManifestMedia(
      manifestContentHashes: _readStringList(manifestAssets['asset_ids']),
      manifestBlobPaths: _readStringMap(manifestAssets['asset_blob_paths']),
      packagedMedia: packagedMedia,
    );
    validateManifestMappingIds(
      label: 'live2d_alias_mapping_ids',
      manifestIds: _readStringList(
        manifestMappings['live2d_alias_mapping_ids'],
      ),
      actualIds: live2dAliasMappings.map((item) => item.id),
    );
    validateManifestMappingIds(
      label: 'live2d_binding_ids',
      manifestIds: _readStringList(manifestMappings['live2d_binding_ids']),
      actualIds: live2dBindings.map((item) => item.id),
    );
    validateManifestMappingIds(
      label: 'layered_sprite_mapping_ids',
      manifestIds: _readStringList(
        manifestMappings['layered_sprite_mapping_ids'],
      ),
      actualIds: layeredSpriteMappings.map((item) => item.id),
    );
    validateStarryPackageGraph(
      characterId: character.id,
      skills: skills,
      skillBindings: skillBindings,
      relations: relations,
      worldbookBindings: worldbookBindings,
      worldbooks: worldbooks,
      packagedMedia: packagedMedia,
      live2dAliasMappings: live2dAliasMappings,
      live2dBindings: live2dBindings,
      layeredSpriteMappings: layeredSpriteMappings,
    );

    return ParsedCanonicalCharacterPackage(
      presetId: presetId,
      character: character,
      authorship: authorship,
      worldbooks: worldbooks,
      worldbookBindings: worldbookBindings,
      skills: skills,
      skillBindings: skillBindings,
      packagedMedia: packagedMedia,
      live2dAliasMappings: live2dAliasMappings,
      live2dBindings: live2dBindings,
      layeredSpriteMappings: layeredSpriteMappings,
      suggestedPresetName: (presetJson['name'] ?? 'Default').toString(),
      suggestedPresetSlug: (presetJson['slug'] ?? 'default').toString(),
      suggestedPresetDescription: (presetJson['description'] ?? '').toString(),
      relations: relations,
      sourceFormat: 'starry',
      assetAttributions: readStarryAssetAttributions(
        manifest['asset_attributions'],
        resourceIds: {
          character.id,
          presetId,
          ...worldbooks.map((item) => item.id),
          ...skills.map((item) => item.id),
        },
      ),
      acquisitionOrigins: readStarryAcquisitionOrigins(
        manifest['acquisition_origins'],
        resourceIds: {
          character.id,
          presetId,
          if (authorship != null) authorship.id,
          ...relations.map((item) => item.id),
          ...worldbookBindings.map((item) => item.id),
          ...skillBindings.map((item) => item.id),
          ...skills.map((item) => item.id),
          ...worldbooks.map((item) => item.id),
          ...live2dAliasMappings.map((item) => item.id),
          ...live2dBindings.map((item) => item.id),
          ...layeredSpriteMappings.map((item) => item.id),
        },
      ),
      mediaType: 'application/zip',
      size: bytes.length,
      originalFilename: originalFilename,
      subjectSha256: sha256.convert(bytes).toString(),
      normalizedCharacterJson: characterJson,
      normalizedAuthorshipJson: authorshipJson ?? const <String, dynamic>{},
      normalizedWorldbooksJson: worldbooks
          .map((item) => item.toJson())
          .toList(),
      normalizedAssetsJson: packagedMedia
          .map(
            (media) => <String, dynamic>{
              'content_hash': media.contentHash,
              'media_type': media.mediaType,
              'size': media.bytes.length,
              if (media.originalFilename != null)
                'original_filename': media.originalFilename,
            },
          )
          .toList(),
      normalizedMappingsJson: <String, dynamic>{
        'manifest': manifest,
        'relations': relationList,
        'worldbook_bindings': worldbookBindingList,
        'skills': skills.map((skill) => skill.toJson()).toList(),
        'skill_bindings': skillBindings
            .map((binding) => binding.toJson())
            .toList(),
        'live2d_alias_mappings': live2dAliasMappings
            .map((item) => item.toJson())
            .toList(),
        'live2d_bindings': live2dBindings.map((item) => item.toJson()).toList(),
        'layered_sprite_mappings': layeredSpriteMappings
            .map((item) => item.toJson())
            .toList(),
      },
    );
  }

  Map<String, dynamic> _normalizeLegacyCharacterJson(
    Map<String, dynamic> json,
  ) {
    final source = mapOrNull(json['data']) ?? json;
    // v2/v3 file protocol edge: `talkativeness` / `depth_prompt` live under
    // `data.extensions` in the file, while Starry keeps them as first-class
    // character fields. Normalize to the internal wording right here so no
    // downstream layer ever sees `extensions`.
    final extensions =
        mapOrNull(source['extensions']) ?? const <String, dynamic>{};
    return <String, dynamic>{
      'name': _aliased(source, 'name'),
      'nickname': (source['nickname'] ?? '').toString(),
      'description': _aliased(source, 'description'),
      'personality': (source['personality'] ?? '').toString(),
      'scenario': _aliased(source, 'scenario'),
      'first_message': _aliased(source, 'first_mes'),
      'alternate_greetings':
          (source['alternate_greetings'] as List<dynamic>? ?? const []),
      'group_only_greetings':
          (source['group_only_greetings'] as List<dynamic>? ?? const []),
      'example_messages': _aliased(source, 'mes_example'),
      'system_prompt': (source['system_prompt'] ?? '').toString(),
      'post_history_instructions': (source['post_history_instructions'] ?? '')
          .toString(),
      'depth_prompt': extensions['depth_prompt'] ?? source['depth_prompt'],
      'talkativeness': extensions['talkativeness'] ?? source['talkativeness'],
      'creator_notes': (source['creator_notes'] ?? '').toString(),
      'character_version': (source['character_version'] ?? '').toString(),
      if (source.containsKey('lore_conditions'))
        'lore_conditions': source['lore_conditions'],
      'tags': (source['tags'] as List<dynamic>? ?? const []),
      if (mapOrNull(source['character_book']) != null)
        'character_book': mapOrNull(source['character_book']),
    };
  }

  /// Reads a canonical field from `data`, accepting its legacy V1 spelling.
  ///
  /// Unlike the card parser this deliberately does NOT fall back to the
  /// top-level object: a `.starry` package and a v2/v3 card both carry these
  /// fields under `data`, and widening the search here would let a stray
  /// top-level key outrank the real one. The alias vocabulary is shared via
  /// [kV1CharacterFieldAliases] so both parsers accept the same spellings.
  String _aliased(Map<String, dynamic> source, String canonicalKey) {
    final alias = kV1CharacterFieldAliases[canonicalKey];
    final value =
        source[canonicalKey] ?? (alias == null ? null : source[alias]);
    return (value ?? '').toString();
  }

  Map<String, dynamic> _normalizeLegacyAuthorshipJson(
    Map<String, dynamic> json,
  ) {
    final source = mapOrNull(json['data']) ?? json;
    return <String, dynamic>{
      'creator_user_id': (source['creator_user_id'] ?? '').toString(),
      'creator_name': (source['creator'] ?? '').toString(),
      if (mapOrNull(source['extensions'])?['starry_asset_attribution']
          case final Object attribution)
        'asset_attribution': AssetPublicationAuthor.fromJson(
          Map<String, dynamic>.from(attribution as Map),
        ).toJson(),
    };
  }

  /// Brings an embedded `character_book` into canonical shape before
  /// [_worldbookFromJson] reads it.
  ///
  /// Only the character-card path needs this. A card that arrives as PNG, CharX
  /// or bare JSON is a foreign document: its `entries` may be an object map
  /// keyed by uid, and its entry keys may be camelCase (`selectiveLogic`,
  /// `useProbability`, `preventRecursion`, ...). [_worldbookFromJson] reads
  /// canonical snake_case only, so without this step every dialect-only key was
  /// dropped and silently replaced by its default -- the entry still imported,
  /// just stripped of its activation rules.
  ///
  /// When `entries` arrived in SillyTavern's object-map form the same gap was
  /// not silent at all: [_worldbookFromJson] casts `entries` to a list, so the
  /// import failed outright with a cast error. Normalizing here covers both
  /// shapes.
  ///
  /// Deliberately NOT applied to the `.starry` package path, whose world-book
  /// files this codec wrote itself and are canonical already. That is not merely
  /// redundant there but wrong: [translateWorldBookEntryDialect] treats `order`
  /// as SillyTavern injection priority and re-maps it onto `insertion_order`
  /// negated, so running it over canonical input would invert an ordering that
  /// was correct.
  ///
  /// Translation diagnostics are dropped rather than surfaced:
  /// [ParsedCanonicalCharacterPackage] has no warnings channel, and widening a
  /// public type is out of scope for a correctness fix.
  Map<String, dynamic> _translateEmbeddedWorldbookDialect(
    Map<String, dynamic> json,
  ) {
    final rawEntries = json['entries'];
    final normalized = normalizeWorldBookEntries(rawEntries);
    return <String, dynamic>{
      ...json,
      'entries': normalized.entries
          .map(
            (entry) => translateWorldBookEntryDialect(
              entry,
              sourceEntriesWereMap: rawEntries is Map,
            ),
          )
          .toList(growable: false),
    };
  }

  Worldbook _worldbookFromJson(
    Map<String, dynamic> json, {
    required String id,
    required String ownerUserId,
    required DateTime now,
  }) {
    final rawEntries = (json['entries'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<dynamic, dynamic>>()
        .toList(growable: false);
    final entries = rawEntries
        .asMap()
        .entries
        .map((entry) {
          final data = entry.value.cast<String, dynamic>();
          return WorldbookEntry(
            id: '$id:${data['uid'] ?? entry.key}',
            worldbookId: id,
            entryUid: '${data['uid'] ?? entry.key}',
            comment: (data['comment'] ?? '').toString(),
            content: (data['content'] ?? '').toString(),
            keys: (data['keys'] as List<dynamic>? ?? const [])
                .map((item) => item.toString())
                .toList(growable: false),
            secondaryKeys:
                (data['secondary_keys'] as List<dynamic>? ?? const [])
                    .map((item) => item.toString())
                    .toList(growable: false),
            enabled: data['enabled'] as bool? ?? true,
            position: WorldInfoEntryModel.fromJson({
              'position': data['position'],
            }).position,
            role: data['role'] as int? ?? 0,
            entryOrder: data['order'] as int? ?? 0,
            depth: data['depth'] as int? ?? 0,
            probability: data['probability'] as int? ?? 100,
            useProbability: data['use_probability'] as bool? ?? true,
            sticky: data['sticky'] as int? ?? 0,
            cooldown: data['cooldown'] as int? ?? 0,
            delay: data['delay'] as int? ?? 0,
            selectiveLogic: data['selective_logic'] as int? ?? 0,
            caseSensitive: data['case_sensitive'] as bool? ?? false,
            matchWholeWords: data['match_whole_words'] as bool? ?? false,
            constant: data['constant'] as bool? ?? false,
            selective: data['selective'] as bool? ?? false,
            groupName: (data['group'] ?? '').toString(),
            groupWeight: data['group_weight'] as int? ?? 0,
            groupOverride: data['group_override'] as int? ?? 0,
            useGroup: data['use_group'] as bool? ?? false,
            useGroupScoring: data['use_group_scoring'] as bool? ?? false,
            preventRecursion:
                coerceBoolOrNull(data['prevent_recursion']) ?? false,
            excludeRecursion:
                coerceBoolOrNull(data['exclude_recursion']) ?? false,
            // A numeric value here is SillyTavern's recursion *level*; it
            // coerces to the boolean gate while the level itself travels in
            // `extensions.activationPolicy.delayLevel`.
            delayUntilRecursion:
                coerceBoolOrNull(data['delay_until_recursion']) ?? false,
            automationId: (data['automation_id'] ?? '').toString(),
            addMemo: data['add_memo'] as bool? ?? false,
            characterFilter:
                (data['character_filter'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
            entryScanDepth: data['scan_depth'] as int?,
            insertionOrder: data['insertion_order'] as int? ?? entry.key,
            budgetPriority: data['budget_priority'] as int? ?? 0,
            eligibility: data.containsKey('eligibility')
                ? LoreEligibility.fromJson(data['eligibility'])
                : null,
            unitProjections: parseUnitIdentities(data['unit_projections']),
            vectorizedValue: data['vectorized']?.toString(),
            displayIndex: data['display_index'] as int? ?? 0,
            isFavorite: data['is_favorite'] as bool? ?? false,
            extensions:
                (data['extensions'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
            createdAt: now,
            updatedAt: now,
          );
        })
        .toList(growable: false);
    return Worldbook(
      id: id,
      ownerUserId: ownerUserId,
      name: (json['name'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      scanDepth: json['scan_depth'] as int? ?? 4,
      tokenBudget: json['token_budget'] as int?,
      recursiveScanning: json['recursive_scanning'] as bool? ?? false,
      maxRecursionDepth: json['max_recursion_depth'] as int? ?? 3,
      allowEntryCascade: json['allow_entry_cascade'] as bool? ?? true,
      tags: (json['tags'] as List<dynamic>? ?? const [])
          .map((item) => item.toString())
          .toList(growable: false),
      creatorNotes: (json['creator_notes'] ?? '').toString(),
      extensions: {...?(json['extensions'] as Map?)?.cast<String, dynamic>()}
        ..remove('starry_asset_attribution'),
      isSystem: false,
      visibilityScope: 'private',
      createdAt: now,
      updatedAt: now,
      entries: entries,
    );
  }

  /// Reads `asset_blobs/<contentHash>/<file>` together with its
  /// `assets/<contentHash>.json` sidecar.
  ///
  /// Both are keyed by the same hash, so a missing sidecar or a stray blob is a
  /// structural error rather than something to reconcile: the archive would be
  /// claiming media it does not carry, or carrying media it does not describe.
  List<PackagedMedia> _readPackagedMedia(Map<String, ArchiveFile> files) {
    final blobsByHash = <String, List<ArchiveFile>>{};
    for (final entry in files.entries) {
      final normalizedPath = entry.key.replaceAll('\\', '/');
      if (!normalizedPath.startsWith(kStarryAssetBlobsPrefix)) continue;
      final parts = p.posix.split(normalizedPath);
      if (parts.length < 3) continue;
      final contentHash = parts[1].trim();
      if (contentHash.isEmpty) continue;
      blobsByHash
          .putIfAbsent(contentHash, () => <ArchiveFile>[])
          .add(entry.value);
    }

    final sidecarsByHash = <String, Map<String, dynamic>>{};
    for (final path in files.keys) {
      final normalizedPath = path.replaceAll('\\', '/');
      if (!normalizedPath.startsWith(kStarryAssetsPrefix)) continue;
      if (!normalizedPath.endsWith('.json')) continue;
      final contentHash = p.posix
          .basename(normalizedPath)
          .replaceAll('.json', '')
          .trim();
      if (contentHash.isEmpty) continue;
      sidecarsByHash[contentHash] = _readRequiredJson(files, path);
    }

    final blobHashes = blobsByHash.keys.toSet();
    final sidecarHashes = sidecarsByHash.keys.toSet();
    if (blobHashes.length != sidecarHashes.length ||
        blobHashes.difference(sidecarHashes).isNotEmpty ||
        sidecarHashes.difference(blobHashes).isNotEmpty) {
      throw const FormatException(
        'Packaged asset blobs do not match packaged media descriptors',
      );
    }

    final ordered = blobHashes.toList()..sort();
    return ordered
        .map((contentHash) {
          final blobFiles = blobsByHash[contentHash]!;
          if (blobFiles.length > 1) {
            throw FormatException(
              'Multiple asset payloads found for media: $contentHash',
            );
          }
          final blobFile = blobFiles.single;
          final blobPath = blobFile.name.replaceAll('\\', '/');
          final sidecar = sidecarsByHash[contentHash]!;
          final declaredHash = (sidecar['content_hash'] ?? '')
              .toString()
              .trim();
          if (declaredHash.isNotEmpty && declaredHash != contentHash) {
            throw FormatException(
              'Media sidecar content_hash does not match its blob directory: '
              '$contentHash',
            );
          }
          final originalFilename = sidecar['original_filename']
              ?.toString()
              .trim();
          return PackagedMedia(
            contentHash: contentHash,
            mediaType: (sidecar['media_type'] ?? '').toString(),
            archivePath: blobPath,
            fileName: p.posix.basename(blobPath),
            bytes: Uint8List.fromList(blobFile.content as List<int>),
            originalFilename: (originalFilename?.isEmpty ?? true)
                ? null
                : originalFilename,
          );
        })
        .toList(growable: false);
  }

  Live2dAliasMapping _live2dAliasMappingFromJson(
    Map<String, dynamic> json, {
    required DateTime now,
  }) {
    return Live2dAliasMapping(
      id: (json['id'] ?? _uuid.v4()).toString(),
      ownerUserId: (json['owner_user_id'] ?? 'local').toString(),
      version: json['version'] as int? ?? 1,
      motions:
          (json['motions'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      expressions:
          (json['expressions'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      isSystem: json['is_system'] as bool? ?? false,
      visibilityScope: (json['visibility_scope'] ?? 'private').toString(),
      createdAt:
          DateTime.tryParse((json['created_at'] ?? '').toString()) ?? now,
      updatedAt:
          DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? now,
    );
  }

  Live2dBinding _live2dBindingFromJson(
    Map<String, dynamic> json, {
    required DateTime now,
  }) {
    return Live2dBinding(
      id: (json['id'] ?? _uuid.v4()).toString(),
      ownerUserId: (json['owner_user_id'] ?? 'local').toString(),
      aliasMappingId: (json['alias_mapping_id'] ?? '').toString(),
      bundleAssetId: (json['bundle_asset_id'] ?? '').toString(),
      version: json['version'] as int? ?? 1,
      modelJsonPath: (json['model_json_path'] ?? '').toString(),
      visible: json['visible'] as bool? ?? true,
      layoutX: _doubleValue(json['layout_x']),
      layoutY: _doubleValue(json['layout_y']),
      layoutCenterX: _doubleValue(json['layout_center_x']),
      layoutCenterY: _doubleValue(json['layout_center_y']),
      layoutWidth: _nullableDoubleValue(json['layout_width']),
      layoutHeight: _nullableDoubleValue(json['layout_height']),
      layoutScale: _doubleValue(json['layout_scale'], fallback: 1),
      startupMotionAlias: json['startup_motion_alias']?.toString(),
      startupExpressionAlias: json['startup_expression_alias']?.toString(),
      idleMotionAlias: json['idle_motion_alias']?.toString(),
      isSystem: json['is_system'] as bool? ?? false,
      visibilityScope: (json['visibility_scope'] ?? 'private').toString(),
      createdAt:
          DateTime.tryParse((json['created_at'] ?? '').toString()) ?? now,
      updatedAt:
          DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? now,
    );
  }

  LayeredSpriteMapping _layeredSpriteMappingFromJson(
    Map<String, dynamic> json, {
    required DateTime now,
  }) {
    return LayeredSpriteMapping(
      id: (json['id'] ?? _uuid.v4()).toString(),
      ownerUserId: (json['owner_user_id'] ?? 'local').toString(),
      bundleAssetId: (json['bundle_asset_id'] ?? '').toString(),
      version: json['version'] as int? ?? 1,
      mode: (json['mode'] ?? '').toString(),
      base:
          (json['base'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      slots:
          (json['slots'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      presets:
          (json['presets'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      defaults:
          (json['defaults'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      layerOrder: json['layer_order'] as List<dynamic>? ?? const <dynamic>[],
      isSystem: json['is_system'] as bool? ?? false,
      visibilityScope: (json['visibility_scope'] ?? 'private').toString(),
      createdAt:
          DateTime.tryParse((json['created_at'] ?? '').toString()) ?? now,
      updatedAt:
          DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? now,
    );
  }

  Map<String, dynamic> _readRequiredJson(
    Map<String, ArchiveFile> files,
    String path,
  ) {
    final file = files[path];
    if (file == null) {
      throw FormatException('Missing required package member: $path');
    }
    final decoded = jsonDecode(utf8.decode(file.content as List<int>));
    if (decoded is Map<String, dynamic>) return decoded;
    throw FormatException('Invalid JSON payload at $path');
  }

  List<dynamic> _readRequiredListJson(
    Map<String, ArchiveFile> files,
    String path,
  ) {
    final file = files[path];
    if (file == null) {
      throw FormatException('Missing required package member: $path');
    }
    final decoded = jsonDecode(utf8.decode(file.content as List<int>));
    if (decoded is List<dynamic>) return decoded;
    if (decoded is List) return decoded.cast<dynamic>();
    throw FormatException('Invalid JSON array payload at $path');
  }

  Map<String, dynamic>? _readOptionalJson(
    Map<String, ArchiveFile> files,
    String path,
  ) {
    final file = files[path];
    if (file == null) return null;
    final decoded = jsonDecode(utf8.decode(file.content as List<int>));
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
    return null;
  }

  List<String> _readStringList(Object? value) {
    if (value is List<dynamic>) {
      return value
          .map((item) => item.toString())
          .where((item) => item.trim().isNotEmpty)
          .toList(growable: false);
    }
    if (value is List) {
      return value
          .cast<dynamic>()
          .map((item) => item.toString())
          .where((item) => item.trim().isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  Map<String, String> _readStringMap(Object? value) {
    if (value is! Map) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in value.entries) {
      final key = entry.key.toString().trim();
      final mappedValue = entry.value?.toString().trim() ?? '';
      if (key.isEmpty || mappedValue.isEmpty) continue;
      result[key] = mappedValue;
    }
    return result;
  }

  double _doubleValue(Object? value, {double fallback = 0}) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? fallback;
  }

  double? _nullableDoubleValue(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString());
  }

  bool _isEmptyAuthorship(Map<String, dynamic> json) {
    // Authorship carries provenance only; creator notes / character version are
    // part of the character card body now (see character-manifest contract).
    return (json['creator_user_id'] ?? '').toString().trim().isEmpty;
  }

  /// Reads a depth prompt from the Starry internal object shape
  /// (`{text, depth, role}`) or the v3 file wording (`{prompt, depth, role}`).
  CharacterDepthPrompt? _readDepthPromptValue(dynamic raw) {
    final json = mapOrNull(raw);
    if (json != null) {
      final prompt = CharacterDepthPrompt.fromJson(json);
      return prompt.text.trim().isEmpty ? null : prompt;
    }
    final text = (raw ?? '').toString();
    if (text.trim().isEmpty) return null;
    return CharacterDepthPrompt(text: text);
  }

  String _readCharacterVersionValue(Map<String, dynamic> json) {
    final raw = (json['character_version'] ?? '').toString().trim();
    return raw.isEmpty ? '1.0' : raw;
  }
}
