import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:uuid/uuid.dart';

import '../schema/starry_package_schema.dart';
import '../schema/starry_skill_archive.dart';
import 'character_depth_prompt.dart';
import 'decode_utils.dart';
import 'external_character_normalization.dart';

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
    this.warnings = const <String>[],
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
  final List<String> warnings;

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
/// are injected (time callback and [Uuid]) for deterministic imports.
class CanonicalCharacterPackageParseService {
  CanonicalCharacterPackageParseService({
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _uuid = uuid ?? const Uuid(),
       _clock = clock ?? DateTime.now;

  final Uuid _uuid;
  final DateTime Function() _clock;

  /// External cards may omit their embedded book at the caller's request.
  /// Self-contained .starry packages always decode their complete contents.
  Future<ParsedCanonicalCharacterPackage> parse(
    String filePath, {
    bool includeEmbeddedWorldbook = true,
  }) async {
    final file = File(filePath);
    final bytes = await file.readAsBytes();
    return parseBytes(
      bytes,
      originalFilename: file.uri.pathSegments.last,
      includeEmbeddedWorldbook: includeEmbeddedWorldbook,
    );
  }

  ParsedCanonicalCharacterPackage parseBytes(
    Uint8List bytes, {
    required String originalFilename,
    bool includeEmbeddedWorldbook = true,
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

    final now = _clock();
    final characterId = _uuid.v4();
    final warnings = <String>[];
    final characterJson = _normalizeLegacyCharacterJson(
      rawJson,
      warnings: warnings,
      includeEmbeddedWorldbook: includeEmbeddedWorldbook,
    );
    final authorshipJson = _normalizeLegacyAuthorshipJson(rawJson);
    final embeddedWorldbookJson = mapOrNull(characterJson['character_book']);
    final embeddedAttribution = mapOrNull(
      embeddedWorldbookJson?['extensions'],
    )?['starry_asset_attribution'];
    final worldbooks = embeddedWorldbookJson == null
        ? const <Worldbook>[]
        : <Worldbook>[
            _worldbookFromJson(
              embeddedWorldbookJson,
              id: _uuid.v4(),
              ownerUserId: 'local',
              now: now,
              external: true,
            ),
          ];

    final character = Character.fromJson(
      {
        ...characterJson,
        'depth_prompt': readCharacterDepthPrompt(
          characterJson['depth_prompt'],
        )?.toJson(),
        'talkativeness': parseTalkativeness(characterJson['talkativeness']),
        'character_version': _readCharacterVersionValue(characterJson),
      },
      id: characterId,
      ownerUserId: 'local',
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
      warnings: List<String>.unmodifiable(warnings),
      avatarBytes: avatarBytes,
      avatarExtension: avatarExtension,
    );
  }

  ParsedCanonicalCharacterPackage _parseStarryArchive(
    Uint8List bytes, {
    required String originalFilename,
  }) {
    final files = indexStarryArchive(bytes);
    final manifest = StarryCharacterManifest.fromJson(
      _readRequiredJson(files, kStarryManifestPath),
    );
    final skills = readStarrySkills(files, manifest.skills);
    final skillBindings =
        _readRequiredListJson(files, kStarrySkillBindingsJsonPath)
            .map((raw) {
              if (raw is! Map<String, dynamic>) {
                throw const FormatException('Invalid packaged skill binding');
              }
              return CharacterSkillBinding.fromJson(raw);
            })
            .toList(growable: false);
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
    final presetId = (presetJson['id'] ?? manifest.presetId).toString().trim();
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
            now: _clock(),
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
            now: _clock(),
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
            now: _clock(),
          ),
        )
        .toList(growable: false);

    final now = _clock();
    final character = Character.fromJson(
      {
        ...characterJson,
        'depth_prompt': readCharacterDepthPrompt(
          characterJson['depth_prompt'],
        )?.toJson(),
        'talkativeness': parseTalkativeness(characterJson['talkativeness']),
        'character_version': _readCharacterVersionValue(characterJson),
      },
      id: (characterJson['id'] ?? manifest.characterId).toString(),
      ownerUserId: (characterJson['owner_user_id'] ?? 'local').toString(),
      createdAt: now,
      updatedAt: now,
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
    manifest.validateReferences(
      actualCharacterId: character.id,
      actualPresetId: presetId,
      media: packagedMedia,
      aliasMappingIds: live2dAliasMappings.map((item) => item.id),
      bindingIds: live2dBindings.map((item) => item.id),
      spriteMappingIds: layeredSpriteMappings.map((item) => item.id),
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
        manifest.assetAttributions,
        resourceIds: {
          character.id,
          presetId,
          ...worldbooks.map((item) => item.id),
          ...skills.map((item) => item.id),
        },
      ),
      acquisitionOrigins: readStarryAcquisitionOrigins(
        manifest.acquisitionOrigins,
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
        'manifest': manifest.toJson(),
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
    Map<String, dynamic> json, {
    required List<String> warnings,
    required bool includeEmbeddedWorldbook,
  }) {
    final source =
        normalizeExternalCharacter(
              json,
              warnings: warnings,
              includeEmbeddedWorldbook: includeEmbeddedWorldbook,
            )['data']
            as Map<String, dynamic>;
    return <String, dynamic>{
      ...source,
      'first_message': source['first_mes'],
      'example_messages': source['mes_example'],
    };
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

  Worldbook _worldbookFromJson(
    Map<String, dynamic> json, {
    required String id,
    required String ownerUserId,
    required DateTime now,
    bool external = false,
  }) {
    final content = <String, dynamic>{
      ...json,
      'extensions': {...?mapOrNull(json['extensions'])}
        ..remove('starry_asset_attribution'),
    };
    if (external) {
      return canonicalWorldbookFromDraft(
        WorldBookDraft.fromCanonicalJson(
          content,
          id: id,
          createdAt: now,
          modifiedAt: now,
        ),
        ownerUserId: ownerUserId,
        updatedAt: now,
        localUpdatedAt: now,
        entryId: (uid) => '$id:$uid',
      );
    }
    return Worldbook.fromJson(
      content,
      id: id,
      ownerUserId: ownerUserId,
      createdAt: now,
      updatedAt: now,
      entryId: (uid) => '$id:$uid',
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

  String _readCharacterVersionValue(Map<String, dynamic> json) {
    final raw = (json['character_version'] ?? '').toString().trim();
    return raw.isEmpty ? '1.0' : raw;
  }
}
