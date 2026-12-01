import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';

import '../decode/sillytavern_worldbook_dialect.dart';
import '../schema/starry_package_schema.dart';
import '../schema/starry_skill_archive.dart';
import 'zip_archive_encoder.dart';

/// Reason a `.starry` self-contained package cannot be exported.
enum StarryExportPreflightIssueCode {
  /// The package references media whose bytes are not in hand.
  ///
  /// The only way a `.starry` export can be blocked now. Media is addressed by
  /// content, so it is either materialized — in which case the caller holds the
  /// bytes — or it is not. The three former codes all described states of a
  /// filesystem path (`empty`, `missing`, `unreadable`), and a content address is
  /// precisely what a path is not.
  unavailableContent,
}

/// A single blocking issue discovered while preflighting a `.starry` export.
class StarryExportPreflightIssue {
  const StarryExportPreflightIssue({
    required this.contentHash,
    required this.code,
  });

  /// Address of the media that cannot be packaged.
  final String contentHash;
  final StarryExportPreflightIssueCode code;

  String describe() {
    switch (code) {
      case StarryExportPreflightIssueCode.unavailableContent:
        return '$contentHash: bytes are not available locally';
    }
  }
}

/// Aggregate preflight verdict for a `.starry` export.
class StarryExportPreflightResult {
  const StarryExportPreflightResult({required this.issues});

  final List<StarryExportPreflightIssue> issues;

  bool get canExport => issues.isEmpty;
}

/// Thrown when a `.starry` export is attempted with unresolved payloads.
class StarryExportPreflightException implements Exception {
  const StarryExportPreflightException(this.issues);

  final List<StarryExportPreflightIssue> issues;

  String get message {
    if (issues.isEmpty) {
      return 'Cannot export .starry package';
    }
    final details = issues.map((item) => item.describe()).join('; ');
    return 'Cannot export self-contained .starry package. Unavailable payloads: $details. Download resources locally and retry.';
  }

  @override
  String toString() => message;
}

/// Media packaged into a `.starry` archive, addressed by its content.
///
/// Replaces `AssetDescriptor` on the export boundary. The descriptor carried
/// storage-location fields — `ownerUserId`, `bucketName`, `objectKey`,
/// `localPath`, `syncState` — that describe where a row lived in one particular
/// installation, none of which belong in an exchange format: they are meaningless
/// to whoever opens the archive, and re-importing them would resurrect another
/// device's storage layout.
///
/// Bytes are held rather than fetched, so an instance is proof the media exists.
/// A path-shaped input could always name a file that had since been moved, which
/// is what made "export claims media it cannot produce" reachable.
class StarryExportMedia {
  const StarryExportMedia({
    required this.contentHash,
    required this.mediaType,
    required this.bytes,
    this.originalFilename,
  });

  /// sha256 of [bytes]. Also the id relations use to reference this media, so the
  /// archive needs no separate asset-id space.
  final String contentHash;

  /// MIME type, empty when unknown. Only used to choose a file extension.
  final String mediaType;

  final Uint8List bytes;

  /// Filename to prefer inside the archive, when the source had a meaningful one.
  final String? originalFilename;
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
    required this.media,
    required this.live2dAliasMappings,
    required this.live2dBindings,
    required this.layeredSpriteMappings,
    this.skills = const [],
    this.skillBindings = const [],
    this.acquisitionOrigins = const {},
    this.assetAttributions = const {},
  });

  final Character character;
  final CharacterAuthorship? authorship;
  final CharacterPreset preset;

  /// Preset-scoped presentation configuration: media, Live2D, sprite sheets.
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

  /// Media reachable from [relations] and from the Live2D / sprite bundles.
  final List<StarryExportMedia> media;

  final List<Live2dAliasMapping> live2dAliasMappings;
  final List<Live2dBinding> live2dBindings;
  final List<LayeredSpriteMapping> layeredSpriteMappings;
  final List<SkillAsset> skills;
  final List<CharacterSkillBinding> skillBindings;
  final Map<String, Map<String, Object?>> acquisitionOrigins;
  final Map<String, Map<String, Object?>> assetAttributions;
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
        embeddedWorldBook == null
            ? null
            : _worldbookExchangeJson(
                embeddedWorldBook.copyWith(
                  entries: embeddedWorldBook.entries.where((entry) {
                    final gate = entry.eligibility;
                    return gate == null ||
                        (gate.requiredConditions.isEmpty &&
                            gate.minStage == 'default' &&
                            gate.speakerScope.contains('*'));
                  }).toList(),
                ),
              ),
      ),
    );
  }

  Future<Uint8List> exportCharacterPng(
    CharacterDraft draft, {
    WorldBookDraft? embeddedWorldBook,
    List<Uint8List?> previewCandidates = const <Uint8List?>[],
  }) {
    return exportCardPng(
      exportCharacterJson(draft, embeddedWorldBook: embeddedWorldBook),
      previewCandidates,
    );
  }

  Future<Uint8List> exportCharacterCharX(
    CharacterDraft draft, {
    WorldBookDraft? embeddedWorldBook,
    List<Uint8List?> previewCandidates = const <Uint8List?>[],
  }) {
    return exportCardCharX(
      exportCharacterJson(draft, embeddedWorldBook: embeddedWorldBook),
      previewCandidates,
    );
  }

  String exportWorldBookJson(WorldBookDraft draft) {
    return const JsonEncoder.withIndent(
      '  ',
    ).convert(_worldbookExchangeJson(draft));
  }

  Map<String, dynamic> _worldbookExchangeJson(WorldBookDraft draft) {
    final json = draft.toCanonicalJson();
    if (draft.author != null) {
      json['extensions'] = {
        ...Map<String, dynamic>.from(json['extensions'] as Map),
        'starry_asset_attribution': draft.author!.toJson(),
      };
    }
    return json;
  }

  /// Embeds [cardJson] as a `chara` PNG `tEXt` chunk on the first usable preview
  /// image among [previewCandidates] (generated placeholder otherwise).
  Future<Uint8List> exportCardPng(
    String cardJson,
    List<Uint8List?> previewCandidates,
  ) async {
    final preview = resolvePreviewImage(previewCandidates);
    final imageBytes = _ensurePngBytes(preview.bytes);
    final encoded = base64Encode(utf8.encode(cardJson));
    return _embedPngTextChunk(imageBytes, 'chara', encoded);
  }

  /// Packages [cardJson] plus the resolved preview image into a CharX zip.
  Future<Uint8List> exportCardCharX(
    String cardJson,
    List<Uint8List?> previewCandidates,
  ) async {
    final archive = Archive();
    final jsonBytes = utf8.encode(cardJson);
    archive.addFile(ArchiveFile('card.json', jsonBytes.length, jsonBytes));
    final preview = resolvePreviewImage(previewCandidates);
    archive.addFile(
      ArchiveFile(
        'avatar${preview.extension}',
        preview.bytes.length,
        preview.bytes,
      ),
    );
    return encodeZipArchive(archive);
  }

  // .starry is a self-contained exchange package: every referenced payload has to
  // be present in the archive, so the caller must arrive holding the bytes.
  Future<Uint8List> exportStarryPackage(StarryPackageExportInput input) async {
    final preflight = preflightStarryPackage(input.media);
    if (!preflight.canExport) {
      throw StarryExportPreflightException(preflight.issues);
    }

    final archive = Archive();
    validateStarryPackageGraph(
      characterId: input.character.id,
      relations: input.relations,
      worldbookBindings: input.worldbookBindings,
      worldbooks: input.worldbooks,
      packagedMedia: [
        for (final media in input.media)
          PackagedMedia(
            contentHash: media.contentHash,
            mediaType: media.mediaType,
            archivePath: '',
            fileName: '',
            bytes: media.bytes,
          ),
      ],
      live2dAliasMappings: input.live2dAliasMappings,
      live2dBindings: input.live2dBindings,
      layeredSpriteMappings: input.layeredSpriteMappings,
      skills: input.skills,
      skillBindings: input.skillBindings,
    );
    final assetBlobPaths = <String, String>{};
    final manifest = <String, dynamic>{
      'package_type': kStarryCharacterPackageType,
      'package_version': kStarryCharacterPackageVersion,
      'skills': writeStarrySkills(archive, input.skills),
      'asset_attributions': readStarryAssetAttributions(
        input.assetAttributions,
        resourceIds: {
          input.character.id,
          input.preset.id,
          ...input.worldbooks.map((item) => item.id),
          ...input.skills.map((item) => item.id),
        },
      ),
      'acquisition_origins': readStarryAcquisitionOrigins(
        input.acquisitionOrigins,
        resourceIds: {
          input.character.id,
          input.preset.id,
          if (input.authorship != null) input.authorship!.id,
          ...input.relations.map((item) => item.id),
          ...input.worldbookBindings.map((item) => item.id),
          ...input.skillBindings.map((item) => item.id),
          ...input.skills.map((item) => item.id),
          ...input.worldbooks.map((item) => item.id),
          ...input.live2dAliasMappings.map((item) => item.id),
          ...input.live2dBindings.map((item) => item.id),
          ...input.layeredSpriteMappings.map((item) => item.id),
        },
      ),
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
        'asset_ids': input.media
            .map((item) => item.contentHash)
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
      kStarrySkillBindingsJsonPath,
      input.skillBindings.map((item) => item.toJson()).toList(growable: false),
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
    for (final media in input.media) {
      _addJsonFile(
        archive,
        '$kStarryAssetsPrefix${media.contentHash}.json',
        _mediaManifestJson(media),
      );
      assetBlobPaths[media.contentHash] = _addMediaPayloadFile(archive, media);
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
    return encodeZipArchive(archive);
  }

  /// Verifies every referenced payload actually carries bytes.
  ///
  /// Synchronous, and no longer touches the filesystem: the caller resolved the
  /// media before constructing it, so the only thing left to check is whether any
  /// of it came back empty.
  StarryExportPreflightResult preflightStarryPackage(
    List<StarryExportMedia> media,
  ) {
    final issues = <StarryExportPreflightIssue>[];
    for (final item in media) {
      if (item.bytes.isEmpty) {
        issues.add(
          StarryExportPreflightIssue(
            contentHash: item.contentHash,
            code: StarryExportPreflightIssueCode.unavailableContent,
          ),
        );
      }
    }
    return StarryExportPreflightResult(issues: issues);
  }

  /// First decodable image among [candidates], or a generated placeholder.
  ///
  /// Bytes rather than paths, and therefore synchronous. A candidate that is not
  /// a decodable image is skipped rather than accepted, so an unreadable cover
  /// falls through to the next slot instead of producing a corrupt card preview.
  ResolvedPreviewImage resolvePreviewImage(List<Uint8List?> candidates) {
    for (final candidate in candidates) {
      if (candidate == null || candidate.isEmpty) continue;
      if (_looksLikePng(candidate)) {
        return ResolvedPreviewImage(bytes: candidate, extension: '.png');
      }
      if (_tryDecodeImage(candidate) != null) {
        return ResolvedPreviewImage(
          bytes: candidate,
          extension: _extensionFromImageBytes(candidate),
        );
      }
    }
    return ResolvedPreviewImage(
      bytes: _createPlaceholderPng(),
      extension: '.png',
    );
  }

  /// Decodes [bytes] as an image, treating a throw as "not an image".
  ///
  /// `img.decodeImage` does not confine itself to returning null on junk input:
  /// its format probes read headers eagerly, so a few stray bytes surface as a
  /// `RangeError` from the PSD probe rather than as a null result. Callers here
  /// are asking a yes/no question about untrusted bytes, and an exception is one
  /// of the ways the answer is "no".
  img.Image? _tryDecodeImage(Uint8List bytes) {
    try {
      return img.decodeImage(bytes);
    } on Object {
      return null;
    }
  }

  Map<String, dynamic> _embedCharacterBook(
    Map<String, dynamic> canonicalJson,
    Map<String, dynamic>? characterBookJson,
  ) {
    if (characterBookJson == null || characterBookJson.isEmpty) {
      return canonicalJson;
    }
    final data =
        Map<String, dynamic>.from(
            (canonicalJson['data'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
          )
          ..['character_book'] = canonicalWorldBookToSillyTavernDialect(
            characterBookJson,
          );
    return <String, dynamic>{...canonicalJson, 'data': data};
  }

  void _addJsonFile(Archive archive, String path, Object jsonValue) {
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(jsonValue),
    );
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  /// The per-media sidecar written next to its blob.
  ///
  /// Deliberately small. The old sidecar was a full `AssetDescriptor`, which
  /// exported one installation's storage coordinates; what an importer needs is
  /// the address to verify the bytes against and the type to interpret them.
  Map<String, dynamic> _mediaManifestJson(StarryExportMedia media) {
    return <String, dynamic>{
      'content_hash': media.contentHash,
      'media_type': media.mediaType,
      'size': media.bytes.length,
      if (media.originalFilename?.trim().isNotEmpty ?? false)
        'original_filename': media.originalFilename!.trim(),
    };
  }

  String _addMediaPayloadFile(Archive archive, StarryExportMedia media) {
    final fileName = _mediaPayloadFileName(media);
    final archivePath =
        '$kStarryAssetBlobsPrefix${media.contentHash}/$fileName';
    archive.addFile(ArchiveFile(archivePath, media.bytes.length, media.bytes));
    return archivePath;
  }

  String _mediaPayloadFileName(StarryExportMedia media) {
    final candidate = media.originalFilename?.trim() ?? '';
    final safe = candidate
        .replaceAll('\\', '_')
        .replaceAll('/', '_')
        .replaceAll(':', '_');
    if (safe.isNotEmpty) return safe;
    return 'payload${_extensionForMediaType(media)}';
  }

  /// Extension for a payload with no filename of its own.
  ///
  /// Declared media type first, falling back to sniffing the bytes: the type is
  /// what the producer recorded, and the bytes are what is actually there.
  String _extensionForMediaType(StarryExportMedia media) {
    switch (media.mediaType.trim().toLowerCase()) {
      case 'image/png':
        return '.png';
      case 'image/jpeg':
      case 'image/jpg':
        return '.jpg';
      case 'image/webp':
        return '.webp';
      case 'application/zip':
        return '.zip';
    }
    return _extensionFromImageBytes(media.bytes);
  }

  Uint8List _ensurePngBytes(Uint8List bytes) {
    if (_looksLikePng(bytes)) return bytes;
    final decoded = _tryDecodeImage(bytes);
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

  /// Extension implied by the bytes themselves.
  ///
  /// Replaces the old `_extensionFromPath`: with no path to inspect, the magic
  /// numbers are the only honest source, and they cannot disagree with the
  /// content the way a filename extension can.
  String _extensionFromImageBytes(Uint8List bytes) {
    if (_looksLikePng(bytes)) return '.png';
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return '.jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return '.webp';
    }
    if (bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
      return '.zip';
    }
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
