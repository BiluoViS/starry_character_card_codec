import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';

/// Single contract source for the `.starry` character package format.
///
/// Both the decoder and the encoder must agree on these manifest values and
/// archive layout paths; centralizing them here eliminates the drift risk of
/// duplicating the literals on each side.

/// Manifest `package_type` discriminator for a self-contained character package.
const String kStarryCharacterPackageType = 'starry_character';

/// V1 exchange format, including multi-file skills and character bindings.
const int kStarryCharacterPackageVersion = 1;
const String kStarrySkillPackageType = 'starry_skill';
const String kStarryCollectionPackageType = 'starry_collection';

/// The complete character manifest contract shared by readers and writers.
class StarryCharacterManifest {
  const StarryCharacterManifest({
    required this.characterId,
    required this.presetId,
    required this.assetIds,
    required this.assetBlobPaths,
    this.live2dAliasMappingIds = const [],
    this.live2dBindingIds = const [],
    this.layeredSpriteMappingIds = const [],
    this.skills,
    this.assetAttributions,
    this.acquisitionOrigins,
  });

  factory StarryCharacterManifest.fromJson(Map<String, dynamic> json) {
    if (json['package_type'] != kStarryCharacterPackageType ||
        json['package_version'] != kStarryCharacterPackageVersion ||
        json['package_version'] is! int) {
      throw const FormatException('Invalid .starry package manifest');
    }
    final character = _manifestObject(json['character']);
    final assets = _manifestObject(json['assets']);
    final mappings = json['mappings'] == null
        ? const <String, dynamic>{}
        : _manifestObject(json['mappings']);
    String identity(String key) {
      final value = character[key];
      if (value is! String || value.trim().isEmpty) {
        throw const FormatException(
          'Invalid .starry package manifest character reference',
        );
      }
      return value;
    }

    if (!assets.containsKey('asset_ids') ||
        !assets.containsKey('asset_blob_paths')) {
      throw const FormatException(
        'Invalid .starry package manifest assets section',
      );
    }
    return StarryCharacterManifest(
      characterId: identity('character_id'),
      presetId: identity('preset_id'),
      assetIds: _manifestIds(assets['asset_ids']),
      assetBlobPaths: _manifestPaths(assets['asset_blob_paths']),
      live2dAliasMappingIds: _manifestIds(mappings['live2d_alias_mapping_ids']),
      live2dBindingIds: _manifestIds(mappings['live2d_binding_ids']),
      layeredSpriteMappingIds: _manifestIds(
        mappings['layered_sprite_mapping_ids'],
      ),
      skills: json['skills'],
      assetAttributions: json['asset_attributions'],
      acquisitionOrigins: json['acquisition_origins'],
    );
  }

  final String characterId;
  final String presetId;
  final List<String> assetIds;
  final Map<String, String> assetBlobPaths;
  final List<String> live2dAliasMappingIds;
  final List<String> live2dBindingIds;
  final List<String> layeredSpriteMappingIds;
  final Object? skills;
  final Object? assetAttributions;
  final Object? acquisitionOrigins;

  Map<String, dynamic> toJson() => {
    'package_type': kStarryCharacterPackageType,
    'package_version': kStarryCharacterPackageVersion,
    'character': {'character_id': characterId, 'preset_id': presetId},
    'assets': {'asset_ids': assetIds, 'asset_blob_paths': assetBlobPaths},
    'mappings': {
      'live2d_alias_mapping_ids': live2dAliasMappingIds,
      'live2d_binding_ids': live2dBindingIds,
      'layered_sprite_mapping_ids': layeredSpriteMappingIds,
    },
    'skills': skills,
    'asset_attributions': assetAttributions,
    'acquisition_origins': acquisitionOrigins,
  };

  void validateReferences({
    required String actualCharacterId,
    required String actualPresetId,
    required List<PackagedMedia> media,
    required Iterable<String> aliasMappingIds,
    required Iterable<String> bindingIds,
    required Iterable<String> spriteMappingIds,
  }) {
    validateManifestCharacterIds(
      manifestCharacterId: characterId,
      manifestPresetId: presetId,
      characterId: actualCharacterId,
      presetId: actualPresetId,
    );
    validateManifestMedia(
      manifestContentHashes: assetIds,
      manifestBlobPaths: assetBlobPaths,
      packagedMedia: media,
    );
    validateManifestMappingIds(
      label: 'live2d_alias_mapping_ids',
      manifestIds: live2dAliasMappingIds,
      actualIds: aliasMappingIds,
    );
    validateManifestMappingIds(
      label: 'live2d_binding_ids',
      manifestIds: live2dBindingIds,
      actualIds: bindingIds,
    );
    validateManifestMappingIds(
      label: 'layered_sprite_mapping_ids',
      manifestIds: layeredSpriteMappingIds,
      actualIds: spriteMappingIds,
    );
  }
}

Map<String, dynamic> _manifestObject(Object? value) {
  if (value is! Map) throw const FormatException('Invalid manifest object');
  return Map<String, dynamic>.from(value);
}

List<String> _manifestIds(Object? value) {
  if (value == null) return const [];
  if (value is! List || value.any((id) => id is! String || id.trim().isEmpty)) {
    throw const FormatException('Invalid manifest id list');
  }
  final ids = List<String>.from(value);
  if (ids.toSet().length != ids.length) {
    throw const FormatException('Duplicate manifest id');
  }
  return ids;
}

Map<String, String> _manifestPaths(Object? value) {
  if (value is! Map ||
      value.entries.any(
        (entry) =>
            entry.key is! String ||
            entry.value is! String ||
            (entry.key as String).trim().isEmpty ||
            (entry.value as String).trim().isEmpty,
      )) {
    throw const FormatException('Invalid manifest path map');
  }
  return Map<String, String>.from(value);
}

Map<String, Map<String, Object?>> readStarryAssetAttributions(
  Object? value, {
  required Set<String> resourceIds,
}) {
  if (value == null) return const {};
  if (value is! Map || value.length > 4096) {
    throw const FormatException('Invalid package asset attributions');
  }
  final result = <String, Map<String, Object?>>{};
  for (final entry in value.entries) {
    if (entry.key is! String ||
        !resourceIds.contains(entry.key) ||
        entry.value is! Map) {
      throw const FormatException('Invalid package asset attribution');
    }
    result[entry.key as String] = AssetPublicationAuthor.fromJson(
      Map<String, dynamic>.from(entry.value as Map),
    ).toJson();
  }
  return result;
}

/// Source claims travel outside editable content. Hosts retain them separately;
/// the server verifies the owning working row before inheriting its permissions.
Map<String, Map<String, Object?>> readStarryAcquisitionOrigins(
  Object? value, {
  required Set<String> resourceIds,
}) {
  if (value == null) return const {};
  if (value is! Map || value.length > 4096) {
    throw const FormatException('Invalid package acquisition origins');
  }
  final result = <String, Map<String, Object?>>{};
  for (final entry in value.entries) {
    final origin = entry.value;
    if (entry.key is! String ||
        !resourceIds.contains(entry.key) ||
        origin is! Map ||
        origin.length != 3 ||
        origin['owner_user_id'] is! String ||
        (origin['owner_user_id'] as String).isEmpty ||
        origin['resource_type'] is! String ||
        (origin['resource_type'] as String).isEmpty ||
        origin['resource_id'] is! String ||
        (origin['resource_id'] as String).isEmpty) {
      throw const FormatException('Invalid package acquisition origin');
    }
    result[entry.key as String] = Map<String, Object?>.from(origin);
  }
  return result;
}

// Archive member paths / prefixes (POSIX-normalized, forward slashes).
const String kStarryManifestPath = 'manifest.json';
const String kStarryCharacterJsonPath = 'character/character.json';
const String kStarryAuthorshipJsonPath = 'character/authorship.json';
const String kStarryPresetJsonPath = 'preset/preset.json';
const String kStarryRelationsJsonPath = 'preset/relations.json';

/// Character-scoped worldbook attachments.
///
/// Under `character/` rather than `preset/`: a binding attaches a book to the
/// character, so it applies to every preset of it. Filing it beside the preset's
/// relations would misstate its scope.
const String kStarryWorldbookBindingsJsonPath =
    'character/worldbook_bindings.json';
const String kStarrySkillBindingsJsonPath = 'character/skill_bindings.json';
const String kStarrySkillsPrefix = 'skills/';
const String kStarryWorldbooksPrefix = 'worldbooks/';
const String kStarryAssetsPrefix = 'assets/';
const String kStarryAssetBlobsPrefix = 'asset_blobs/';
const String kStarryLive2dAliasMappingsPrefix =
    'mappings/live2d_alias_mappings/';
const String kStarryLive2dBindingsPrefix = 'mappings/live2d_bindings/';
const String kStarryLayeredSpriteMappingsPrefix =
    'mappings/layered_sprite_mappings/';

/// A single media blob physically packaged inside a `.starry` archive.
///
/// Shared contract type: the decoder produces these when reading
/// `asset_blobs/<contentHash>/...`, the schema validator cross-checks them
/// against the manifest, and the encoder writes them back out.
///
/// Keyed by content hash rather than by an asset row id. The id was local to
/// whichever installation exported the package, so it could not survive the trip
/// -- while the hash is derived from the bytes and therefore means the same thing
/// on both sides, and doubles as the integrity check.
class PackagedMedia {
  const PackagedMedia({
    required this.contentHash,
    required this.mediaType,
    required this.archivePath,
    required this.fileName,
    required this.bytes,
    this.originalFilename,
  });

  final String contentHash;
  final String mediaType;
  final String archivePath;
  final String fileName;
  final Uint8List bytes;
  final String? originalFilename;
}

/// Asserts the manifest's declared id set for a mapping category matches the
/// ids actually packaged.
void validateManifestMappingIds({
  required String label,
  required Iterable<String> manifestIds,
  required Iterable<String> actualIds,
}) {
  final manifestSet = manifestIds.toSet();
  final actualSet = actualIds.toSet();
  if (manifestSet.length != manifestIds.length ||
      actualSet.length != actualIds.length ||
      manifestSet.length != actualSet.length ||
      manifestSet.difference(actualSet).isNotEmpty ||
      actualSet.difference(manifestSet).isNotEmpty) {
    throw FormatException('Manifest $label does not match packaged mappings');
  }
}

/// Asserts the manifest character/preset ids match the packaged payload ids.
void validateManifestCharacterIds({
  required String manifestCharacterId,
  required String manifestPresetId,
  required String characterId,
  required String presetId,
}) {
  if (manifestCharacterId.trim() != characterId.trim()) {
    throw const FormatException(
      'Manifest character_id does not match character payload id',
    );
  }
  if (manifestPresetId.trim() != presetId.trim()) {
    throw const FormatException(
      'Manifest preset_id does not match preset payload id',
    );
  }
}

/// Asserts the manifest media section matches the packaged blobs exactly, and
/// that every blob's bytes hash to the address it was filed under.
void validateManifestMedia({
  required Iterable<String> manifestContentHashes,
  required Map<String, String> manifestBlobPaths,
  required List<PackagedMedia> packagedMedia,
}) {
  if (manifestContentHashes.isEmpty && packagedMedia.isNotEmpty) {
    throw const FormatException(
      'Self-contained .starry package is missing manifest assets section',
    );
  }
  final manifestSet = manifestContentHashes.toSet();
  final packagedSet = packagedMedia.map((item) => item.contentHash).toSet();
  if (manifestSet.length != packagedSet.length ||
      manifestSet.difference(packagedSet).isNotEmpty ||
      packagedSet.difference(manifestSet).isNotEmpty) {
    throw const FormatException(
      'Manifest asset_ids do not match packaged media',
    );
  }
  final actualBlobPathMap = <String, String>{
    for (final media in packagedMedia) media.contentHash: media.archivePath,
  };
  if (actualBlobPathMap.length != manifestBlobPaths.length) {
    throw const FormatException(
      'Manifest asset_blob_paths do not match packaged media',
    );
  }
  for (final entry in manifestBlobPaths.entries) {
    if (actualBlobPathMap[entry.key] != entry.value) {
      throw const FormatException(
        'Manifest asset_blob_paths do not match packaged media',
      );
    }
  }
  // The address is derived from the bytes, so it can be checked rather than
  // trusted. A descriptor's `sha256` field was only ever a claim.
  for (final media in packagedMedia) {
    final actual = sha256.convert(media.bytes).toString();
    if (actual != media.contentHash) {
      throw FormatException(
        'Packaged media bytes do not hash to their address: '
        '${media.contentHash}',
      );
    }
  }
}

/// Validates referential integrity across a decoded `.starry` package graph:
/// preset relations and worldbook bindings must point at existing targets, and
/// Live2D / layered-sprite mappings must point at existing alias mappings and
/// assets.
void validateStarryPackageGraph({
  required List<CharacterPresetRelation> relations,
  required List<CharacterWorldbookBinding> worldbookBindings,
  required List<Worldbook> worldbooks,
  required List<PackagedMedia> packagedMedia,
  required List<Live2dAliasMapping> live2dAliasMappings,
  required List<Live2dBinding> live2dBindings,
  required List<LayeredSpriteMapping> layeredSpriteMappings,
  String? characterId,
  List<SkillAsset> skills = const [],
  List<CharacterSkillBinding> skillBindings = const [],
}) {
  // Three values, all preset-scoped presentation configuration. `worldbook` is
  // absent because a worldbook is attached to the character, not configured per
  // preset; it arrives through [worldbookBindings].
  const validTargetTypes = <String>{
    'asset',
    'live2d_binding',
    'layered_sprite_mapping',
  };
  final worldbookIds = worldbooks.map((item) => item.id).toSet();
  final assetIds = packagedMedia.map((item) => item.contentHash).toSet();
  final live2dAliasMappingIds = live2dAliasMappings
      .map((item) => item.id)
      .toSet();
  final live2dBindingIds = live2dBindings.map((item) => item.id).toSet();
  final layeredSpriteMappingIds = layeredSpriteMappings
      .map((item) => item.id)
      .toSet();

  for (final relation in relations) {
    if (!validTargetTypes.contains(relation.targetType)) {
      throw FormatException(
        'Invalid preset relation target_type: ${relation.targetType}',
      );
    }
    final exists = switch (relation.targetType) {
      'asset' => assetIds.contains(relation.targetId),
      'live2d_binding' => live2dBindingIds.contains(relation.targetId),
      'layered_sprite_mapping' => layeredSpriteMappingIds.contains(
        relation.targetId,
      ),
      _ => false,
    };
    if (!exists) {
      throw FormatException(
        'Preset relation points to missing ${relation.targetType}: ${relation.targetId}',
      );
    }
  }

  // A binding naming a book the archive does not contain would make the package
  // claim content it lacks, which is the failure the relation check above has
  // always guarded against for assets.
  for (final binding in worldbookBindings) {
    if (characterId != null && binding.characterId != characterId) {
      throw const FormatException(
        'Worldbook binding belongs to another character',
      );
    }
    if (!worldbookIds.contains(binding.worldbookId)) {
      throw FormatException(
        'Worldbook binding points to missing worldbook: ${binding.worldbookId}',
      );
    }
    final book = worldbooks.firstWhere(
      (book) => book.id == binding.worldbookId,
    );
    if (!binding.matchesPinnedContent(book)) {
      throw const FormatException('Pinned worldbook content does not match');
    }
  }

  final skillIds = skills.map((skill) => skill.id).toSet();
  for (final hash in {
    for (final skill in skills)
      if (skill.coverContentHash case final hash?) hash,
    for (final binding in skillBindings)
      if (binding.skillSnapshot.coverContentHash case final hash?) hash,
  }) {
    if (!assetIds.contains(hash)) {
      throw const FormatException('Skill cover is not packaged');
    }
  }
  if (skillIds.length != skills.length) {
    throw const FormatException('Duplicate packaged skill id');
  }
  final bindingIds = <String>{};
  final boundSkills = <String>{};
  for (final binding in skillBindings) {
    if (characterId != null && binding.characterId != characterId) {
      throw const FormatException('Skill binding belongs to another character');
    }
    if (!skillIds.contains(binding.skillId)) {
      throw const FormatException('Skill binding points to missing skill');
    }
    if (!bindingIds.add(binding.id) || !boundSkills.add(binding.skillId)) {
      throw const FormatException('Duplicate character skill binding');
    }
  }

  for (final binding in live2dBindings) {
    if (!live2dAliasMappingIds.contains(binding.aliasMappingId)) {
      throw FormatException(
        'Live2D binding points to missing alias mapping: ${binding.aliasMappingId}',
      );
    }
    if (!assetIds.contains(binding.bundleAssetId)) {
      throw FormatException(
        'Live2D binding points to missing asset: ${binding.bundleAssetId}',
      );
    }
  }

  for (final mapping in layeredSpriteMappings) {
    if (!assetIds.contains(mapping.bundleAssetId)) {
      throw FormatException(
        'Layered sprite mapping points to missing asset: ${mapping.bundleAssetId}',
      );
    }
  }
}
