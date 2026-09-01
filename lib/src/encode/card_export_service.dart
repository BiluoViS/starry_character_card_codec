import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';

import '../schema/starry_package_schema.dart';

/// Reason a `.starry` self-contained package cannot be exported.
enum StarryExportPreflightIssueCode {
  missingLocalPath,
  missingLocalFile,
  unreadableLocalFile,
}

/// A single blocking issue discovered while preflighting a `.starry` export.
class StarryExportPreflightIssue {
  const StarryExportPreflightIssue({
    required this.assetId,
    required this.assetKind,
    required this.code,
    this.localPath,
  });

  final String assetId;
  final String assetKind;
  final StarryExportPreflightIssueCode code;
  final String? localPath;

  String describe() {
    switch (code) {
      case StarryExportPreflightIssueCode.missingLocalPath:
        return '$assetId ($assetKind): localPath is empty';
      case StarryExportPreflightIssueCode.missingLocalFile:
        return '$assetId ($assetKind): file is missing at ${localPath ?? '<unknown>'}';
      case StarryExportPreflightIssueCode.unreadableLocalFile:
        return '$assetId ($assetKind): file is not readable at ${localPath ?? '<unknown>'}';
    }
  }
}

/// Aggregate preflight verdict for a `.starry` export.
class StarryExportPreflightResult {
  const StarryExportPreflightResult({required this.issues});

  final List<StarryExportPreflightIssue> issues;

  bool get canExport => issues.isEmpty;
}

/// Thrown when a `.starry` export is attempted with unresolved local payloads.
class StarryExportPreflightException implements Exception {
  const StarryExportPreflightException(this.issues);

  final List<StarryExportPreflightIssue> issues;

  String get message {
    if (issues.isEmpty) {
      return 'Cannot export .starry package';
    }
    final details = issues.map((item) => item.describe()).join('; ');
    return 'Cannot export self-contained .starry package. Missing local payloads: $details. Download resources locally and retry.';
  }

  @override
  String toString() => message;
}

/// Fully-decomposed input for building a self-contained `.starry` archive.
///
/// The host resolves a preset graph into these entity lists (via its own
/// adapters); the codec only turns them into bytes. This mirrors the decode
/// side's [ParsedCanonicalCharacterPackage] and keeps the codec free of any
/// host-specific graph type.
class StarryPackageExportInput {
  const StarryPackageExportInput({
    required this.character,
    required this.authorship,
    required this.preset,
    required this.relations,
    required this.worldbookBindings,
    required this.worldbooks,
    required this.assets,
    required this.live2dAliasMappings,
    required this.live2dBindings,
    required this.layeredSpriteMappings,
  });

  final Character character;
  final CharacterAuthorship? authorship;
  final CharacterPreset preset;

  /// Preset-scoped presentation configuration: assets, Live2D, sprite sheets.
  ///
  /// Worldbooks are not in here — they arrive via [worldbookBindings], which is
  /// scoped to the character rather than to one of its presets.
  final List<CharacterPresetRelation> relations;

  /// Character-scoped worldbook attachments, each carrying how it is attached.
  ///
  /// Required rather than optional: a package that lists worldbooks but not the
  /// reason they are there cannot be re-imported faithfully, and defaulting the
  /// list to empty would silently drop every attachment.
  final List<CharacterWorldbookBinding> worldbookBindings;

  final List<Worldbook> worldbooks;
  final List<AssetDescriptor> assets;
  final List<Live2dAliasMapping> live2dAliasMappings;
  final List<Live2dBinding> live2dBindings;
  final List<LayeredSpriteMapping> layeredSpriteMappings;
}

/// A preview image resolved to raw bytes plus its canonical extension.
class ResolvedPreviewImage {
  const ResolvedPreviewImage({required this.bytes, required this.extension});

  final Uint8List bytes;
  final String extension;
}

/// Encodes character cards / world books / presets into the supported exchange
/// byte formats (JSON, PNG `chara` chunk, CharX zip, self-contained `.starry`).
///
/// Pure "data model -> bytes": no persistence, no DB access, no graph fetching.
/// The host resolves its preset graph into drafts / entity lists and calls the
/// primitives here. All `.starry` manifest values and archive paths come from
/// the shared [schema] module, so decode and encode never drift.
class CardExportService {
  const CardExportService();

  String exportCharacterJson(
    CharacterDraft draft, {
    WorldBookDraft? embeddedWorldBook,
  }) {
    return const JsonEncoder.withIndent('  ').convert(
      _embedCharacterBook(
        draft.toCanonicalJson(),
        embeddedWorldBook?.toCanonicalJson(),
      ),
    );
  }

  Future<Uint8List> exportCharacterPng(
    CharacterDraft draft, {
    WorldBookDraft? embeddedWorldBook,
  }) {
    return exportCardPng(
      exportCharacterJson(draft, embeddedWorldBook: embeddedWorldBook),
      _characterPreviewCandidatePaths(draft),
    );
  }

  Future<Uint8List> exportCharacterCharX(
    CharacterDraft draft, {
    WorldBookDraft? embeddedWorldBook,
  }) {
    return exportCardCharX(
      exportCharacterJson(draft, embeddedWorldBook: embeddedWorldBook),
      _characterPreviewCandidatePaths(draft),
    );
  }

  String exportWorldBookJson(WorldBookDraft draft) {
    return const JsonEncoder.withIndent('  ').convert(draft.toCanonicalJson());
  }

  /// Embeds [cardJson] as a `chara` PNG `tEXt` chunk on the first readable
  /// preview image found among [previewCandidatePaths] (placeholder otherwise).
  Future<Uint8List> exportCardPng(
    String cardJson,
    List<String?> previewCandidatePaths,
  ) async {
    final preview = await resolvePreviewImage(previewCandidatePaths);
    final imageBytes = _ensurePngBytes(preview.bytes);
    final encoded = base64Encode(utf8.encode(cardJson));
    return _embedPngTextChunk(imageBytes, 'chara', encoded);
  }

  /// Packages [cardJson] plus the resolved preview image into a CharX zip.
  Future<Uint8List> exportCardCharX(
    String cardJson,
    List<String?> previewCandidatePaths,
  ) async {
    final archive = Archive();
    final jsonBytes = utf8.encode(cardJson);
    archive.addFile(ArchiveFile('card.json', jsonBytes.length, jsonBytes));
    final preview = await resolvePreviewImage(previewCandidatePaths);
    archive.addFile(
      ArchiveFile(
        'avatar${preview.extension}',
        preview.bytes.length,
        preview.bytes,
      ),
    );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  // .starry is a self-contained exchange package. Every referenced asset must
  // have a readable local payload before export can succeed.
  Future<Uint8List> exportStarryPackage(StarryPackageExportInput input) async {
    final preflight = await preflightStarryPackage(input.assets);
    if (!preflight.canExport) {
      throw StarryExportPreflightException(preflight.issues);
    }

    final archive = Archive();
    final assetBlobPaths = <String, String>{};
    final manifest = <String, dynamic>{
      'package_type': kStarryCharacterPackageType,
      'package_version': kStarryCharacterPackageVersion,
      'character': <String, dynamic>{
        'character_id': input.character.id,
        'preset_id': input.preset.id,
      },
      'mappings': <String, dynamic>{
        'live2d_alias_mapping_ids': input.live2dAliasMappings
            .map((item) => item.id)
            .toList(growable: false),
        'live2d_binding_ids': input.live2dBindings
            .map((item) => item.id)
            .toList(growable: false),
        'layered_sprite_mapping_ids': input.layeredSpriteMappings
            .map((item) => item.id)
            .toList(growable: false),
      },
      'assets': <String, dynamic>{
        'asset_ids': input.assets
            .map((item) => item.id)
            .toList(growable: false),
        'asset_blob_paths': assetBlobPaths,
      },
    };
    _addJsonFile(archive, kStarryCharacterJsonPath, input.character.toJson());
    if (input.authorship != null) {
      _addJsonFile(
        archive,
        kStarryAuthorshipJsonPath,
        input.authorship!.toJson(),
      );
    }
    _addJsonFile(archive, kStarryPresetJsonPath, input.preset.toJson());
    _addJsonFile(
      archive,
      kStarryRelationsJsonPath,
      input.relations.map((item) => item.toJson()).toList(growable: false),
    );
    _addJsonFile(
      archive,
      kStarryWorldbookBindingsJsonPath,
      input.worldbookBindings
          .map((item) => item.toJson())
          .toList(growable: false),
    );
    for (final worldbook in input.worldbooks) {
      _addJsonFile(
        archive,
        '$kStarryWorldbooksPrefix${worldbook.id}.json',
        worldbook.toJson(),
      );
    }
    for (final asset in input.assets) {
      _addJsonFile(
        archive,
        '$kStarryAssetsPrefix${asset.id}.json',
        asset.toJson(),
      );
      assetBlobPaths[asset.id] = await _addAssetPayloadFile(archive, asset);
    }
    for (final mapping in input.live2dAliasMappings) {
      _addJsonFile(
        archive,
        '$kStarryLive2dAliasMappingsPrefix${mapping.id}.json',
        mapping.toJson(),
      );
    }
    for (final binding in input.live2dBindings) {
      _addJsonFile(
        archive,
        '$kStarryLive2dBindingsPrefix${binding.id}.json',
        binding.toJson(),
      );
    }
    for (final mapping in input.layeredSpriteMappings) {
      _addJsonFile(
        archive,
        '$kStarryLayeredSpriteMappingsPrefix${mapping.id}.json',
        mapping.toJson(),
      );
    }
    _addJsonFile(archive, kStarryManifestPath, manifest);
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Future<StarryExportPreflightResult> preflightStarryPackage(
    List<AssetDescriptor> assets,
  ) async {
    final issues = <StarryExportPreflightIssue>[];
    for (final asset in assets) {
      final localPath = asset.localPath?.trim() ?? '';
      if (localPath.isEmpty) {
        issues.add(
          StarryExportPreflightIssue(
            assetId: asset.id,
            assetKind: asset.kind,
            code: StarryExportPreflightIssueCode.missingLocalPath,
          ),
        );
        continue;
      }
      final file = File(localPath);
      if (!await file.exists()) {
        issues.add(
          StarryExportPreflightIssue(
            assetId: asset.id,
            assetKind: asset.kind,
            localPath: localPath,
            code: StarryExportPreflightIssueCode.missingLocalFile,
          ),
        );
        continue;
      }
      try {
        await file.openRead(0, 1).drain<void>();
      } on FileSystemException {
        issues.add(
          StarryExportPreflightIssue(
            assetId: asset.id,
            assetKind: asset.kind,
            localPath: localPath,
            code: StarryExportPreflightIssueCode.unreadableLocalFile,
          ),
        );
      }
    }
    return StarryExportPreflightResult(issues: issues);
  }

  /// Reads the first existing file among [candidatePaths] into a preview image,
  /// falling back to a generated placeholder PNG when none is readable.
  Future<ResolvedPreviewImage> resolvePreviewImage(
    List<String?> candidatePaths,
  ) async {
    for (final candidate in candidatePaths) {
      final path = candidate?.trim() ?? '';
      if (path.isEmpty) continue;
      final file = File(path);
      if (await file.exists()) {
        return ResolvedPreviewImage(
          bytes: await file.readAsBytes(),
          extension: _extensionFromPath(path),
        );
      }
    }
    return ResolvedPreviewImage(
      bytes: _createPlaceholderPng(),
      extension: '.png',
    );
  }

  List<String?> _characterPreviewCandidatePaths(CharacterDraft draft) {
    return <String?>[
      draft.avatarPath,
      draft.coverPath,
      draft.illustrationPath,
      draft.backgroundPath,
    ];
  }

  Map<String, dynamic> _embedCharacterBook(
    Map<String, dynamic> canonicalJson,
    Map<String, dynamic>? characterBookJson,
  ) {
    if (characterBookJson == null || characterBookJson.isEmpty) {
      return canonicalJson;
    }
    final data = Map<String, dynamic>.from(
      (canonicalJson['data'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
    )..['character_book'] = Map<String, dynamic>.from(characterBookJson);
    return <String, dynamic>{...canonicalJson, 'data': data};
  }

  void _addJsonFile(Archive archive, String path, Object jsonValue) {
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(jsonValue),
    );
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  Future<String> _addAssetPayloadFile(
    Archive archive,
    AssetDescriptor asset,
  ) async {
    final localPath = asset.localPath?.trim() ?? '';
    if (localPath.isEmpty) {
      throw StarryExportPreflightException(<StarryExportPreflightIssue>[
        StarryExportPreflightIssue(
          assetId: asset.id,
          assetKind: asset.kind,
          code: StarryExportPreflightIssueCode.missingLocalPath,
        ),
      ]);
    }
    final file = File(localPath);
    if (!await file.exists()) {
      throw StarryExportPreflightException(<StarryExportPreflightIssue>[
        StarryExportPreflightIssue(
          assetId: asset.id,
          assetKind: asset.kind,
          localPath: localPath,
          code: StarryExportPreflightIssueCode.missingLocalFile,
        ),
      ]);
    }
    final fileName = _assetPayloadFileName(asset, file.path);
    final archivePath = '$kStarryAssetBlobsPrefix${asset.id}/$fileName';
    late final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException {
      throw StarryExportPreflightException(<StarryExportPreflightIssue>[
        StarryExportPreflightIssue(
          assetId: asset.id,
          assetKind: asset.kind,
          localPath: localPath,
          code: StarryExportPreflightIssueCode.unreadableLocalFile,
        ),
      ]);
    }
    archive.addFile(ArchiveFile(archivePath, bytes.length, bytes));
    return archivePath;
  }

  String _assetPayloadFileName(AssetDescriptor asset, String localPath) {
    final candidate = (asset.originalFilename?.trim().isNotEmpty ?? false)
        ? asset.originalFilename!.trim()
        : p.basename(localPath);
    final safe = candidate
        .replaceAll('\\', '_')
        .replaceAll('/', '_')
        .replaceAll(':', '_');
    return safe.isEmpty ? 'payload${_extensionFromPath(localPath)}' : safe;
  }

  Uint8List _ensurePngBytes(Uint8List bytes) {
    if (_looksLikePng(bytes)) return bytes;
    final decoded = img.decodeImage(bytes);
    return decoded == null
        ? _createPlaceholderPng()
        : Uint8List.fromList(img.encodePng(decoded));
  }

  bool _looksLikePng(Uint8List bytes) {
    if (bytes.length < 8) return false;
    const signature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    for (var i = 0; i < signature.length; i++) {
      if (bytes[i] != signature[i]) return false;
    }
    return true;
  }

  String _extensionFromPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg')) return '.jpg';
    if (lower.endsWith('.jpeg')) return '.jpeg';
    if (lower.endsWith('.webp')) return '.webp';
    return '.png';
  }

  Uint8List _embedPngTextChunk(Uint8List bytes, String keyword, String value) {
    if (!_looksLikePng(bytes)) return bytes;
    final output = BytesBuilder(copy: false)..add(bytes.sublist(0, 8));
    var offset = 8;
    while (offset <= bytes.length - 12) {
      final chunkStart = offset;
      final length = _readChunkLength(bytes, offset);
      final chunkDataEnd = offset + 8 + length;
      final chunkEnd = chunkDataEnd + 4;
      if (chunkEnd > bytes.length) return bytes;
      final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
      if (type == 'tEXt' &&
          _matchesPngTextChunkKeyword(
            bytes: bytes,
            dataStart: offset + 8,
            dataEnd: chunkDataEnd,
            keyword: keyword,
          )) {
        offset = chunkEnd;
        continue;
      }
      if (type == 'IEND') {
        output
          ..add(_buildPngTextChunk(keyword, value))
          ..add(bytes.sublist(chunkStart, chunkEnd));
        return output.toBytes();
      }
      output.add(bytes.sublist(chunkStart, chunkEnd));
      offset = chunkEnd;
    }
    return bytes;
  }

  bool _matchesPngTextChunkKeyword({
    required Uint8List bytes,
    required int dataStart,
    required int dataEnd,
    required String keyword,
  }) {
    var keywordEnd = dataStart;
    while (keywordEnd < dataEnd && bytes[keywordEnd] != 0) {
      keywordEnd += 1;
    }
    if (keywordEnd >= dataEnd) return false;
    final chunkKeyword = String.fromCharCodes(
      bytes.sublist(dataStart, keywordEnd),
    );
    return chunkKeyword == keyword;
  }

  int _readChunkLength(Uint8List bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  Uint8List _buildPngTextChunk(String keyword, String value) {
    final keywordBytes = utf8.encode(keyword);
    final valueBytes = utf8.encode(value);
    final chunkData = [...keywordBytes, 0, ...valueBytes];
    final chunkType = utf8.encode('tEXt');
    final crc = _calculateCrc32(
      Uint8List.fromList([...chunkType, ...chunkData]),
    );
    final chunkLength = chunkData.length;
    return Uint8List.fromList([
      (chunkLength >> 24) & 0xFF,
      (chunkLength >> 16) & 0xFF,
      (chunkLength >> 8) & 0xFF,
      chunkLength & 0xFF,
      ...chunkType,
      ...chunkData,
      (crc >> 24) & 0xFF,
      (crc >> 16) & 0xFF,
      (crc >> 8) & 0xFF,
      crc & 0xFF,
    ]);
  }

  int _calculateCrc32(Uint8List data) {
    var crc = 0xffffffff;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        final mask = -(crc & 1);
        crc = (crc >> 1) ^ (0xedb88320 & mask);
      }
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }

  Uint8List _createPlaceholderPng() {
    final image = img.Image(width: 8, height: 8);
    img.fill(image, color: img.ColorRgb8(225, 225, 225));
    return Uint8List.fromList(img.encodePng(image));
  }
}
