import 'dart:typed_data';

import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';

/// Single contract source for the `.starry` character package format.
///
/// Both the decoder and the encoder must agree on these manifest values and
/// archive layout paths; centralizing them here eliminates the drift risk of
/// duplicating the literals on each side.

/// Manifest `package_type` discriminator for a self-contained character package.
const String kStarryCharacterPackageType = 'starry_character';

/// Manifest `package_version` for the v1 self-contained layout.
const int kStarryCharacterPackageVersion = 1;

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
const String kStarryWorldbooksPrefix = 'worldbooks/';
const String kStarryAssetsPrefix = 'assets/';
const String kStarryAssetBlobsPrefix = 'asset_blobs/';
const String kStarryLive2dAliasMappingsPrefix =
    'mappings/live2d_alias_mappings/';
const String kStarryLive2dBindingsPrefix = 'mappings/live2d_bindings/';
const String kStarryLayeredSpriteMappingsPrefix =
    'mappings/layered_sprite_mappings/';

/// A single asset blob physically packaged inside a `.starry` archive.
///
/// Shared contract type: the decoder produces these when reading
/// `asset_blobs/<assetId>/...`, the schema validator cross-checks them against
/// the manifest, and the encoder writes them back out.
class PackagedAssetPayload {
  const PackagedAssetPayload({
    required this.assetId,
    required this.archivePath,
    required this.fileName,
    required this.bytes,
  });

  final String assetId;
  final String archivePath;
  final String fileName;
  final Uint8List bytes;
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
  if (manifestSet.length != actualSet.length ||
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

/// Asserts the manifest asset section matches the packaged asset descriptors
/// and blob payloads exactly.
void validateManifestAssets({
  required Iterable<String> manifestAssetIds,
  required Map<String, String> manifestAssetBlobPaths,
  required List<AssetDescriptor> assets,
  required List<PackagedAssetPayload> packagedAssetPayloads,
}) {
  if (manifestAssetIds.isEmpty && assets.isNotEmpty) {
    throw const FormatException(
      'Self-contained .starry package is missing manifest assets section',
    );
  }
  final assetIds = assets.map((item) => item.id).toSet();
  final manifestAssetIdSet = manifestAssetIds.toSet();
  final payloadIds = packagedAssetPayloads.map((item) => item.assetId).toSet();
  if (assetIds.length != manifestAssetIdSet.length ||
      assetIds.difference(manifestAssetIdSet).isNotEmpty ||
      manifestAssetIdSet.difference(assetIds).isNotEmpty) {
    throw const FormatException(
      'Manifest asset_ids do not match packaged assets',
    );
  }
  if (assetIds.length != payloadIds.length ||
      assetIds.difference(payloadIds).isNotEmpty ||
      payloadIds.difference(assetIds).isNotEmpty) {
    throw const FormatException(
      'Packaged asset payload set does not match packaged asset descriptors',
    );
  }
  final actualBlobPathMap = <String, String>{
    for (final payload in packagedAssetPayloads)
      payload.assetId: payload.archivePath,
  };
  if (actualBlobPathMap.length != manifestAssetBlobPaths.length) {
    throw const FormatException(
      'Manifest asset_blob_paths do not match packaged asset payloads',
    );
  }
  for (final entry in manifestAssetBlobPaths.entries) {
    if (actualBlobPathMap[entry.key] != entry.value) {
      throw const FormatException(
        'Manifest asset_blob_paths do not match packaged asset payloads',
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
  required List<AssetDescriptor> assets,
  required List<Live2dAliasMapping> live2dAliasMappings,
  required List<Live2dBinding> live2dBindings,
  required List<LayeredSpriteMapping> layeredSpriteMappings,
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
  final assetIds = assets.map((item) => item.id).toSet();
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
    if (!worldbookIds.contains(binding.worldbookId)) {
      throw FormatException(
        'Worldbook binding points to missing worldbook: ${binding.worldbookId}',
      );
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
