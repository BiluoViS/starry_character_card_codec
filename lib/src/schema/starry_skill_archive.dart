import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';

import '../encode/zip_archive_encoder.dart';
import 'starry_package_schema.dart';

/// Index without normalizing away traversal or overwriting duplicate members.
Map<String, ArchiveFile> indexStarryArchive(Uint8List bytes) {
  final files = <String, ArchiveFile>{};
  final names = <String>{};
  for (final file in ZipDecoder().decodeBytes(bytes)) {
    final path = file.isFile
        ? file.name
        : file.name.replaceFirst(RegExp(r'/$'), '');
    validateSkillPath(path);
    if (!names.add(path.toLowerCase())) {
      throw const FormatException('Duplicate .starry archive member');
    }
    if (file.isFile) files[path] = file;
  }
  return files;
}

Map<String, dynamic> readStarryJson(
  Map<String, ArchiveFile> files,
  String path,
) {
  final file = files[path];
  if (file == null) throw FormatException('Missing .starry file: $path');
  final json = jsonDecode(utf8.decode(file.content as List<int>));
  if (json is! Map<String, dynamic>) {
    throw FormatException('Expected JSON object: $path');
  }
  return json;
}

String starrySkillDirectory(String id) {
  validateSkillPath(id);
  if (id.contains('/')) {
    throw const FormatException('Invalid packaged skill id');
  }
  return '$kStarrySkillsPrefix$id/';
}

/// Writes real files and a metadata sidecar with an exact hash/size inventory.
Map<String, dynamic> writeStarrySkills(
  Archive archive,
  List<SkillAsset> skills,
) {
  final ids = <String>{};
  final paths = <String, String>{};
  for (final skill in skills) {
    if (!ids.add(skill.id.toLowerCase())) {
      throw const FormatException('Duplicate packaged skill id');
    }
    skill.validateForUse();
    final directory = starrySkillDirectory(skill.id);
    final metadataPath = '${directory}skill.json';
    paths[skill.id] = metadataPath;
    final inventory = <Map<String, dynamic>>[];
    for (final file in skill.files) {
      if (file.path.toLowerCase() == 'skill.json') {
        throw const FormatException(
          'skill.json is reserved for package metadata',
        );
      }
      final archivePath = '$directory${file.path}';
      archive.addFile(ArchiveFile(archivePath, file.bytes.length, file.bytes));
      inventory.add({
        'path': file.path,
        'media_type': file.mediaType,
        'size': file.bytes.length,
        'sha256': sha256.convert(file.bytes).toString(),
      });
    }
    final metadata = skill.toJson()..['files'] = inventory;
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(metadata),
    );
    archive.addFile(ArchiveFile(metadataPath, bytes.length, bytes));
  }
  return {
    'skill_ids': skills.map((skill) => skill.id).toList(),
    'skill_paths': paths,
  };
}

List<SkillAsset> readStarrySkills(
  Map<String, ArchiveFile> files,
  Object? manifestSection,
) {
  if (manifestSection is! Map) {
    throw const FormatException('Missing .starry skills section');
  }
  final rawIds = manifestSection['skill_ids'];
  final rawPaths = manifestSection['skill_paths'];
  if (rawIds is! List ||
      rawIds.any((id) => id is! String) ||
      rawPaths is! Map ||
      rawPaths.keys.any((id) => id is! String) ||
      rawPaths.values.any((path) => path is! String)) {
    throw const FormatException('Invalid .starry skills manifest');
  }
  final ids = rawIds.cast<String>();
  if (ids.map((id) => id.toLowerCase()).toSet().length != ids.length ||
      rawPaths.length != ids.length ||
      ids.any((id) => !rawPaths.containsKey(id))) {
    throw const FormatException('Inconsistent .starry skills manifest');
  }
  final consumed = <String>{};
  final skills = <SkillAsset>[];
  for (final id in ids) {
    final directory = starrySkillDirectory(id);
    final metadataPath = '${directory}skill.json';
    if (rawPaths[id] != metadataPath) {
      throw const FormatException('Invalid packaged skill metadata path');
    }
    final metadata = readStarryJson(files, metadataPath);
    consumed.add(metadataPath);
    if (metadata['id'] != id || metadata['files'] is! List) {
      throw const FormatException('Skill metadata does not match manifest');
    }
    final decodedFiles = <SkillFile>[];
    for (final raw in metadata['files'] as List) {
      if (raw is! Map || raw['path'] is! String) {
        throw const FormatException('Invalid packaged skill inventory');
      }
      final path = validateSkillPath(raw['path'] as String);
      if (path.toLowerCase() == 'skill.json') {
        throw const FormatException('Reserved packaged skill path');
      }
      final archivePath = '$directory$path';
      final file = files[archivePath];
      if (file == null || !consumed.add(archivePath)) {
        throw const FormatException('Missing or duplicate packaged skill file');
      }
      final bytes = Uint8List.fromList(file.content as List<int>);
      if (raw['size'] is! int ||
          raw['size'] != bytes.length ||
          raw['sha256'] != sha256.convert(bytes).toString() ||
          raw['media_type'] is! String) {
        throw const FormatException('Packaged skill integrity check failed');
      }
      decodedFiles.add(
        SkillFile(
          path: path,
          bytes: bytes,
          mediaType: raw['media_type'] as String,
        ),
      );
    }
    final skill = SkillAsset.fromJson({
      ...metadata,
      'files': decodedFiles.map((file) => file.toJson()).toList(),
    });
    skill.validateForUse();
    skills.add(skill);
  }
  if (files.keys.any(
    (path) => path.startsWith(kStarrySkillsPrefix) && !consumed.contains(path),
  )) {
    throw const FormatException('Unlisted packaged skill file');
  }
  return skills;
}

/// Standalone skill packages use the same inventory as character packages.
class StarrySkillPackageCodec {
  const StarrySkillPackageCodec();

  /// Standard SKILL.md or a zip containing one Skill directory. A .starry
  /// manifest takes the strict self-contained decoder path.
  SkillAsset importFile(
    Uint8List bytes, {
    required String fileName,
    required String id,
  }) {
    if (fileName.toLowerCase().endsWith('.md')) {
      final entry = SkillFile(
        path: 'SKILL.md',
        bytes: bytes,
        mediaType: 'text/markdown',
      );
      final skill = SkillAsset(
        id: id,
        displayName: '',
        summary: '',
        files: [entry],
      );
      skill.validateForUse();
      return skill.copyWith(
        displayName: skill.document!.name,
        summary: skill.document!.description,
      );
    }
    final files = indexStarryArchive(bytes);
    if (files.containsKey(kStarryManifestPath)) {
      final skill = decode(bytes);
      return SkillAsset.fromJson({
        ...skill.toJson(),
        'id': id,
        'annotations': {...skill.annotations}..remove('selection_id'),
      });
    }
    final entrypoints = files.keys
        .where((path) => path == 'SKILL.md' || path.endsWith('/SKILL.md'))
        .toList();
    if (entrypoints.length != 1) {
      throw const FormatException('Choose a zip containing one Skill');
    }
    final root = entrypoints.single.substring(
      0,
      entrypoints.single.length - 'SKILL.md'.length,
    );
    if (files.keys.any((path) => !path.startsWith(root))) {
      throw const FormatException('Files outside the Skill directory');
    }
    if (files.keys.any(
      (path) => path.substring(root.length).toLowerCase() == 'skill.json',
    )) {
      throw const FormatException(
        'skill.json is reserved for package metadata',
      );
    }
    final skill = SkillAsset(
      id: id,
      displayName: '',
      summary: '',
      files: [
        for (final entry in files.entries)
          SkillFile(
            path: entry.key.substring(root.length),
            bytes: Uint8List.fromList(entry.value.content as List<int>),
          ),
      ],
    );
    skill.validateForUse();
    return skill.copyWith(
      displayName: skill.document!.name,
      summary: skill.document!.description,
    );
  }

  Map<String, Map<String, Object?>> acquisitionOrigins(Uint8List bytes) {
    final files = indexStarryArchive(bytes);
    if (!files.containsKey(kStarryManifestPath)) return const {};
    final skill = decode(bytes);
    return readStarryAcquisitionOrigins(
      readStarryJson(files, kStarryManifestPath)['acquisition_origins'],
      resourceIds: {skill.id},
    );
  }

  Map<String, Map<String, Object?>> assetAttributions(Uint8List bytes) {
    final files = indexStarryArchive(bytes);
    if (!files.containsKey(kStarryManifestPath)) return const {};
    final skill = decode(bytes);
    return readStarryAssetAttributions(
      readStarryJson(files, kStarryManifestPath)['asset_attributions'],
      resourceIds: {skill.id},
    );
  }

  Uint8List encode(
    SkillAsset skill, {
    Map<String, Map<String, Object?>> acquisitionOrigins = const {},
    Map<String, Map<String, Object?>> assetAttributions = const {},
    List<PackagedMedia> media = const [],
  }) {
    final archive = Archive();
    final hashes = <String>{};
    final inventory = <Map<String, Object?>>[];
    for (final blob in media) {
      if (blob.contentHash != skill.coverContentHash ||
          sha256.convert(blob.bytes).toString() != blob.contentHash ||
          !hashes.add(blob.contentHash)) {
        throw const FormatException('Invalid Skill cover blob');
      }
      final path = 'asset_blobs/${blob.contentHash}/content';
      archive.addFile(ArchiveFile(path, blob.bytes.length, blob.bytes));
      inventory.add({
        'path': path,
        'sha256': blob.contentHash,
        'size': blob.bytes.length,
        'media_type': blob.mediaType,
      });
    }
    if (skill.coverContentHash != null &&
        !hashes.contains(skill.coverContentHash)) {
      throw const FormatException('Missing Skill cover blob');
    }
    final manifest = {
      'package_type': kStarrySkillPackageType,
      'package_version': kStarryCharacterPackageVersion,
      'root_skill_id': skill.id,
      'skills': writeStarrySkills(archive, [skill]),
      'media': inventory,
      'acquisition_origins': readStarryAcquisitionOrigins(
        acquisitionOrigins,
        resourceIds: {skill.id},
      ),
      'asset_attributions': readStarryAssetAttributions(
        assetAttributions,
        resourceIds: {skill.id},
      ),
    };
    final bytes = utf8.encode(jsonEncode(manifest));
    archive.addFile(ArchiveFile(kStarryManifestPath, bytes.length, bytes));
    return encodeZipArchive(archive);
  }

  SkillAsset decode(Uint8List bytes) {
    final files = indexStarryArchive(bytes);
    final manifest = readStarryJson(files, kStarryManifestPath);
    if (manifest['package_type'] != kStarrySkillPackageType ||
        manifest['package_version'] is! int ||
        manifest['package_version'] != kStarryCharacterPackageVersion) {
      throw const FormatException('Invalid skill package manifest');
    }
    final skills = readStarrySkills(files, manifest['skills']);
    if (skills.length != 1 || skills.single.id != manifest['root_skill_id']) {
      throw const FormatException('Invalid skill package root');
    }
    readStarryAcquisitionOrigins(
      manifest['acquisition_origins'],
      resourceIds: {skills.single.id},
    );
    readStarryAssetAttributions(
      manifest['asset_attributions'],
      resourceIds: {skills.single.id},
    );
    _readMedia(files, manifest, skills.single);
    return skills.single;
  }

  /// Standard Markdown/directory imports have no CAS inventory. Self-contained
  /// packages are checked before the host admits the already-compressed bytes.
  List<PackagedMedia> packagedMedia(Uint8List bytes) {
    final files = indexStarryArchive(bytes);
    if (!files.containsKey(kStarryManifestPath)) return const [];
    final skill = decode(bytes);
    return _readMedia(files, readStarryJson(files, kStarryManifestPath), skill);
  }

  List<PackagedMedia> _readMedia(
    Map<String, ArchiveFile> files,
    Map<String, dynamic> manifest,
    SkillAsset skill,
  ) {
    final rawMedia = manifest['media'] ?? const <Object?>[];
    if (rawMedia is! List) {
      throw const FormatException('Invalid Skill media inventory');
    }
    final media = <PackagedMedia>[];
    final consumed = <String>{kStarryManifestPath};
    final hashes = <String>{};
    for (final raw in rawMedia) {
      if (raw is! Map ||
          raw['sha256'] != skill.coverContentHash ||
          raw['sha256'] is! String ||
          raw['media_type'] is! String ||
          raw['size'] is! int ||
          !hashes.add(raw['sha256'] as String)) {
        throw const FormatException('Invalid Skill cover inventory');
      }
      final hash = raw['sha256'] as String;
      final path = 'asset_blobs/$hash/content';
      final file = files[path];
      if (raw['path'] != path || file == null || !consumed.add(path)) {
        throw const FormatException('Missing Skill cover file');
      }
      final bytes = Uint8List.fromList(file.content as List<int>);
      if (bytes.length != raw['size'] ||
          sha256.convert(bytes).toString() != hash) {
        throw const FormatException('Skill cover integrity check failed');
      }
      media.add(
        PackagedMedia(
          contentHash: hash,
          mediaType: raw['media_type'] as String,
          archivePath: path,
          fileName: 'content',
          bytes: bytes,
        ),
      );
    }
    if ((skill.coverContentHash != null &&
            !hashes.contains(skill.coverContentHash)) ||
        files.keys.any(
          (path) =>
              !path.startsWith(kStarrySkillsPrefix) && !consumed.contains(path),
        )) {
      throw const FormatException('Incomplete Skill media inventory');
    }
    return media;
  }
}
