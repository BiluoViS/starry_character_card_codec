import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';

/// Single contract source for the `.starry` character package format.
///
/// Both the decoder and the encoder must agree on these manifest values and
/// archive layout paths; centralizing them here eliminates the drift risk of
/// duplicating the literals on each side.

/// Manifest `package_type` discriminator for a self-contained character package.
const String kStarryCharacterPackageType = 'starry_character';

/// Manifest `package_version` for the content-addressed self-contained layout.
///
/// Bumped from 1 when media stopped being described by an `AssetDescriptor` (a
/// row from one installation's storage table, complete with local paths and
/// bucket names) and became addressed by the hash of its own bytes. No
/// compatibility path exists for version 1 because no `.starry` file was ever
/// distributed.
const int kStarryCharacterPackageVersion = 2;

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
