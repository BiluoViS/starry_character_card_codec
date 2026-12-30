import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';

import '../encode/zip_archive_encoder.dart';
import '../decode/bounded_exchange_input.dart';
import 'starry_package_schema.dart';
import 'starry_skill_archive.dart';

/// A collection carries the host's canonical payloads, together with every
/// reachable resource and content blob. The host validates typed graph edges
/// and remaps identities before committing; this layer checks the byte contract.
class StarryCollectionPackage {
  const StarryCollectionPackage({
    required this.collection,
    required this.items,
    required this.resources,
    this.media = const [],
    this.acquisitionOrigins = const {},
    this.assetAttributions = const {},
    this.worldbookRevisions = const {},
  });

  final AssetCollection collection;
  final List<AssetCollectionItem> items;
  final List<StarryCollectionResource> resources;
  final List<PackagedMedia> media;
  final Map<String, Map<String, Object?>> acquisitionOrigins;
  final Map<String, Map<String, Object?>> assetAttributions;

  /// Immutable bodies indexed by the packaged fixed binding's resource ID.
  final Map<String, Map<String, dynamic>> worldbookRevisions;
}

class StarryCollectionResource {
  const StarryCollectionResource({
    required this.id,
    required this.resourceType,
    required this.data,
  });
  final String id;
  final String resourceType;
  final Map<String, dynamic> data;
}

class StarryCollectionPackageCodec {
  const StarryCollectionPackageCodec();

  void _validate(StarryCollectionPackage package) {
    if (package.collection.name.trim().isEmpty ||
        package.items.length > 128 ||
        package.resources.length > 4096) {
      throw const FormatException('Invalid collection package');
    }
    final resources = <String, StarryCollectionResource>{};
    for (final resource in package.resources) {
      validateSkillPath(resource.id);
      if (resource.id.contains('/') ||
          resource.data['id'] != resource.id ||
          resource.resourceType == 'collection' ||
          resource.resourceType == 'collection_item' ||
          resources.containsKey(resource.id)) {
        throw const FormatException('Invalid collection resource identity');
      }
      resources[resource.id] = resource;
    }
    final ids = <String>{package.collection.id};
    final targets = <String>{};
    for (final item in package.items) {
      final target = resources[item.targetId];
      if (item.collectionId != package.collection.id ||
          !ids.add(item.id) ||
          !targets.add(item.targetId ?? '') ||
          target == null ||
          target.resourceType != item.targetType) {
        throw const FormatException('Collection member is not packaged');
      }
    }
    if (resources.keys.any(ids.contains)) {
      throw const FormatException('Collection identity collision');
    }
    for (final entry in package.worldbookRevisions.entries) {
      final body = entry.value;
      final entries = body['entries'];
      if (resources[entry.key]?.resourceType != 'character_worldbook_binding' ||
          body['worldbook'] is! Map<String, dynamic> ||
          entries is! List ||
          entries.any((entry) => entry is! Map<String, dynamic>)) {
        throw const FormatException('Invalid collection revision body');
      }
    }
  }

  static String _revisionPath(String bindingId) =>
      'worldbook_revisions/$bindingId.json';

  Uint8List encode(StarryCollectionPackage package) {
    _validate(package);
    final archive = Archive();
    void json(String path, Object value) {
      final bytes = utf8.encode(jsonEncode(value));
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    json('collection/collection.json', package.collection.toJson());
    json('collection/items.json', {
      'items': package.items.map((item) => item.toJson()).toList(),
    });
    final inventory = <Map<String, dynamic>>[];
    final skills = <SkillAsset>[];
    for (final resource in package.resources) {
      if (resource.resourceType == 'skill') {
        skills.add(SkillAsset.fromJson(resource.data));
        continue;
      }
      final path = 'resources/${resource.id}.json';
      final bytes = utf8.encode(jsonEncode(resource.data));
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
      inventory.add({
        'id': resource.id,
        'resource_type': resource.resourceType,
        'path': path,
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
    }
    final revisions = <Map<String, dynamic>>[];
    for (final entry in package.worldbookRevisions.entries) {
      final path = _revisionPath(entry.key);
      final bytes = utf8.encode(jsonEncode(entry.value));
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
      revisions.add({
        'binding_id': entry.key,
        'path': path,
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
    }
    final media = <Map<String, dynamic>>[];
    final hashes = <String>{};
    for (final blob in package.media) {
      if (sha256.convert(blob.bytes).toString() != blob.contentHash ||
          !hashes.add(blob.contentHash)) {
        throw const FormatException('Invalid collection media');
      }
      final path = 'asset_blobs/${blob.contentHash}/content';
      archive.addFile(ArchiveFile(path, blob.bytes.length, blob.bytes));
      media.add({
        'path': path,
        'sha256': blob.contentHash,
        'size': blob.bytes.length,
        'media_type': blob.mediaType,
      });
    }
    json(kStarryManifestPath, {
      'package_type': kStarryCollectionPackageType,
      'package_version': kStarryCharacterPackageVersion,
      'root_collection_id': package.collection.id,
      'resources': inventory,
      if (revisions.isNotEmpty) 'worldbook_revisions': revisions,
      'skills': writeStarrySkills(archive, skills),
      'media': media,
      'acquisition_origins': readStarryAcquisitionOrigins(
        package.acquisitionOrigins,
        resourceIds: {
          package.collection.id,
          ...package.items.map((item) => item.id),
          ...package.resources.map((item) => item.id),
        },
      ),
      'asset_attributions': readStarryAssetAttributions(
        package.assetAttributions,
        resourceIds: {
          package.collection.id,
          ...package.items.map((item) => item.id),
          ...package.resources.map((item) => item.id),
        },
      ),
    });
    return encodeZipArchive(archive);
  }

  StarryCollectionPackage decode(Uint8List bytes) {
    final files = indexStarryArchive(bytes);
    final manifest = readStarryJson(files, kStarryManifestPath);
    if (manifest['package_type'] != kStarryCollectionPackageType ||
        manifest['package_version'] is! int ||
        manifest['package_version'] != kStarryCharacterPackageVersion ||
        manifest['resources'] is! List ||
        manifest['media'] is! List) {
      throw const FormatException('Invalid collection manifest');
    }
    final consumed = <String>{
      kStarryManifestPath,
      'collection/collection.json',
      'collection/items.json',
    };
    Uint8List content(Map<dynamic, dynamic> raw, String expectedPath) {
      final path = raw['path'];
      final file = files[path];
      if (path is! String ||
          path != expectedPath ||
          file == null ||
          !consumed.add(path)) {
        throw const FormatException('Invalid collection inventory path');
      }
      final data = Uint8List.fromList(file.content as List<int>);
      if (raw['size'] != data.length ||
          raw['sha256'] != sha256.convert(data).toString()) {
        throw const FormatException('Collection integrity check failed');
      }
      return data;
    }

    final resources = <StarryCollectionResource>[];
    for (final raw in manifest['resources'] as List) {
      if (raw is! Map ||
          raw['id'] is! String ||
          raw['resource_type'] is! String) {
        throw const FormatException('Invalid collection inventory');
      }
      final decoded = boundedExchangeJson(
        content(raw, 'resources/${raw['id']}.json'),
      );
      if (decoded is! Map<String, dynamic> || raw['resource_type'] == 'skill') {
        throw const FormatException('Invalid collection payload');
      }
      resources.add(
        StarryCollectionResource(
          id: raw['id'] as String,
          resourceType: raw['resource_type'] as String,
          data: decoded,
        ),
      );
    }
    for (final skill in readStarrySkills(files, manifest['skills'])) {
      resources.add(
        StarryCollectionResource(
          id: skill.id,
          resourceType: 'skill',
          data: skill.toJson(),
        ),
      );
    }
    final revisions = <String, Map<String, dynamic>>{};
    if (manifest.containsKey('worldbook_revisions')) {
      final inventory = manifest['worldbook_revisions'];
      if (inventory is! List || inventory.length > resources.length) {
        throw const FormatException('Invalid collection revision inventory');
      }
      for (final raw in inventory) {
        if (raw is! Map || raw['binding_id'] is! String) {
          throw const FormatException('Invalid collection revision inventory');
        }
        final id = raw['binding_id'] as String;
        final decoded = boundedExchangeJson(content(raw, _revisionPath(id)));
        if (decoded is! Map<String, dynamic> || revisions.containsKey(id)) {
          throw const FormatException('Invalid collection revision payload');
        }
        revisions[id] = decoded;
      }
    }
    final media = <PackagedMedia>[];
    for (final raw in manifest['media'] as List) {
      if (raw is! Map ||
          raw['sha256'] is! String ||
          raw['media_type'] is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw['sha256'] as String)) {
        throw const FormatException('Invalid collection media inventory');
      }
      final hash = raw['sha256'] as String;
      final path = 'asset_blobs/$hash/content';
      media.add(
        PackagedMedia(
          contentHash: hash,
          mediaType: raw['media_type'] as String,
          archivePath: path,
          fileName: 'content',
          bytes: content(raw, path),
        ),
      );
    }
    if (files.keys.any(
      (path) =>
          !consumed.contains(path) && !path.startsWith(kStarrySkillsPrefix),
    )) {
      throw const FormatException('Unlisted collection archive file');
    }
    final collection = AssetCollection.fromJson(
      readStarryJson(files, 'collection/collection.json'),
    );
    final rawItems = readStarryJson(files, 'collection/items.json')['items'];
    if (rawItems is! List ||
        rawItems.any((item) => item is! Map<String, dynamic>) ||
        collection.id != manifest['root_collection_id']) {
      throw const FormatException('Invalid collection root');
    }
    final package = StarryCollectionPackage(
      collection: collection,
      items: rawItems
          .cast<Map<String, dynamic>>()
          .map(AssetCollectionItem.fromJson)
          .toList(),
      resources: resources,
      media: media,
      worldbookRevisions: revisions,
      acquisitionOrigins: readStarryAcquisitionOrigins(
        manifest['acquisition_origins'],
        resourceIds: {
          collection.id,
          ...resources.map((item) => item.id),
          ...rawItems.cast<Map<String, dynamic>>().map(
            (item) => item['id'] as String,
          ),
        },
      ),
      assetAttributions: readStarryAssetAttributions(
        manifest['asset_attributions'],
        resourceIds: {
          collection.id,
          ...resources.map((item) => item.id),
          ...rawItems.cast<Map<String, dynamic>>().map(
            (item) => item['id'] as String,
          ),
        },
      ),
    );
    _validate(package);
    return package;
  }
}
