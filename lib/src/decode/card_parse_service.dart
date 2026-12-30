import 'dart:convert';
import 'bounded_exchange_file.dart';
import 'bounded_exchange_input.dart';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:uuid/uuid.dart';

import 'character_depth_prompt.dart';
import 'decode_utils.dart';
import 'external_character_normalization.dart';
import 'sillytavern_worldbook_dialect.dart';

/// Result of parsing a character import file into a draft-oriented model.
class ParsedCharacterPackage {
  const ParsedCharacterPackage({
    required this.draft,
    required this.canonicalJson,
    this.embeddedWorldBook,
    this.avatarBytes,
    this.avatarExtension,
    this.warnings = const <String>[],
  });

  final CharacterDraft draft;
  final Map<String, dynamic> canonicalJson;
  final WorldBookDraft? embeddedWorldBook;
  final Uint8List? avatarBytes;
  final String? avatarExtension;
  final List<String> warnings;
}

/// Result of parsing a stand-alone world book import file.
class ParsedWorldBookPackage {
  const ParsedWorldBookPackage({
    required this.draft,
    required this.canonicalJson,
    this.warnings = const <String>[],
  });

  final WorldBookDraft draft;
  final Map<String, dynamic> canonicalJson;

  /// Non-fatal import diagnostics, e.g. entries lost to duplicate JSON keys.
  final List<String> warnings;
}

/// Decodes character-card and world-book import files into draft models.
///
/// This is a pure "bytes -> data model" transformer: it performs no persistence,
/// no transactions and no ID remapping. All non-determinism ([DateTime.now] and
/// UUID generation) is injected so callers can pin behavior in tests.
class CardParseService {
  CardParseService({Uuid? uuid, DateTime Function()? clock})
    : _uuid = uuid ?? const Uuid(),
      _clock = clock ?? DateTime.now;

  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<ParsedCharacterPackage> parseCharacterFile(String filePath) async {
    final normalizedPath = filePath.trim();
    if (normalizedPath.isEmpty) {
      throw ArgumentError('filePath must not be empty');
    }

    final lowerPath = normalizedPath.toLowerCase();
    late final Map<String, dynamic> rawJson;
    Uint8List? avatarBytes;
    String? avatarExtension;

    if (lowerPath.endsWith('.png')) {
      final bytes = await readBoundedExchangeFile(normalizedPath);
      final encoded = extractPngTextChunk(bytes, 'chara');
      if (encoded == null || encoded.isEmpty) {
        throw const FormatException('No character data found in PNG');
      }
      rawJson = decodeJsonObject(
        boundedExchangeBase64(encoded),
        'PNG character',
      );
      avatarBytes = bytes;
      avatarExtension = '.png';
    } else if (lowerPath.endsWith('.charx')) {
      final bytes = await readBoundedExchangeFile(normalizedPath);
      final archive = boundedExchangeArchive(bytes).values;
      ArchiveFile? cardFile;
      ArchiveFile? avatarFile;
      for (final file in archive) {
        if (file.isFile && file.name == 'card.json') {
          cardFile = file;
        } else if (file.isFile && looksLikeImage(file.name)) {
          avatarFile ??= file;
        }
      }
      if (cardFile == null) {
        throw const FormatException('No card.json found in CharX archive');
      }
      rawJson = decodeJsonObject(cardFile.content, 'CharX card.json');
      if (avatarFile != null) {
        avatarBytes = Uint8List.fromList(avatarFile.content as List<int>);
        avatarExtension = extensionFromFileName(avatarFile.name);
      }
    } else if (lowerPath.endsWith('.json')) {
      rawJson = decodeJsonObject(
        await readBoundedExchangeFile(normalizedPath),
        'JSON card',
      );
    } else {
      throw FormatException('Unsupported character import format: $filePath');
    }

    // This is the new local working-copy time, not an inferred source author date.
    final now = _clock();
    final characterId = _uuid.v4();
    final warnings = <String>[];
    final canonicalJson = _normalizeCharacterJson(rawJson, warnings: warnings);
    final canonicalData =
        mapOrNull(canonicalJson['data']) ?? const <String, dynamic>{};
    final embeddedWorldBookJson = mapOrNull(canonicalData['character_book']);
    final embeddedWorldBook = embeddedWorldBookJson == null
        ? null
        : _worldBookFromJson(embeddedWorldBookJson, id: _uuid.v4(), now: now);

    final draft = CharacterDraft(
      id: characterId,
      name: _readString(canonicalJson, ['data', 'name']),
      nickname: _readString(canonicalJson, ['data', 'nickname']),
      description: _readString(canonicalJson, ['data', 'description']),
      personality: _readString(canonicalJson, ['data', 'personality']),
      scenario: _readString(canonicalJson, ['data', 'scenario']),
      firstMessage: _readString(canonicalJson, ['data', 'first_mes']),
      exampleMessages: _readString(canonicalJson, ['data', 'mes_example']),
      alternateGreetings: _readList(canonicalJson, [
        'data',
        'alternate_greetings',
      ]),
      systemPrompt: _readString(canonicalJson, ['data', 'system_prompt']),
      groupOnlyGreetings: _readList(canonicalJson, [
        'data',
        'group_only_greetings',
      ]),
      historyInstructions: _readString(canonicalJson, [
        'data',
        'post_history_instructions',
      ]),
      depthPrompt: readCharacterDepthPrompt(canonicalData['depth_prompt']),
      talkativeness: parseTalkativeness(canonicalData['talkativeness']),
      loreConditions: parseLoreConditions(canonicalData['lore_conditions']),
      creatorNotes: _readString(canonicalJson, ['data', 'creator_notes']),
      tags: _readList(canonicalJson, ['data', 'tags']),
      creatorUserId: _readString(canonicalJson, ['data', 'creator_user_id']),
      author: _readAuthor(canonicalData),
      characterVersion:
          _readString(canonicalJson, ['data', 'character_version']).isEmpty
          ? '1.0'
          : _readString(canonicalJson, ['data', 'character_version']),
      embeddedWorldBookJson: embeddedWorldBookJson,
      createdAt: now,
      modifiedAt: now,
    );

    return ParsedCharacterPackage(
      draft: draft,
      canonicalJson: canonicalJson,
      embeddedWorldBook: embeddedWorldBook,
      avatarBytes: avatarBytes,
      avatarExtension: avatarExtension,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  Future<ParsedWorldBookPackage> parseWorldBookFile(String filePath) async {
    final normalizedPath = filePath.trim();
    if (!normalizedPath.toLowerCase().endsWith('.json')) {
      throw const FormatException('Only JSON world books are supported');
    }
    final rawJson = utf8.decode(await readBoundedExchangeFile(normalizedPath));
    return parseWorldBookJson(rawJson);
  }

  /// Parses uploaded or browser-picked JSON without a filesystem dependency.
  ParsedWorldBookPackage parseWorldBookJson(String rawJson) {
    const ExchangeLimits().source(rawJson.length);
    final jsonMap = decodeJsonObject(utf8.encode(rawJson), 'worldbook');
    final duplicateEntryKeys = findDuplicateWorldBookEntryKeys(rawJson);
    // This is the new local working-copy time, not an inferred source author date.
    final now = _clock();
    final warnings = <String>[
      if (duplicateEntryKeys.isNotEmpty)
        'World book contains duplicate entry IDs: '
            '${duplicateEntryKeys.join(', ')}. JSON keeps only the last value '
            'for each duplicate ID, so earlier ones were lost; check the source '
            'file.',
    ];
    final canonical = _normalizeWorldBookJson(jsonMap, warnings: warnings);
    final draft = _worldBookFromJson(canonical, id: _uuid.v4(), now: now);
    return ParsedWorldBookPackage(
      draft: draft,
      canonicalJson: canonical,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  AssetPublicationAuthor? _readAuthor(Map<String, dynamic> data) {
    final attribution = mapOrNull(
      data['extensions'],
    )?['starry_asset_attribution'];
    if (attribution != null) {
      return AssetPublicationAuthor.fromJson(
        Map<String, dynamic>.from(attribution as Map),
      );
    }
    final name = _pickString(data, ['creator']);
    if (name == null) return null;
    return AssetPublicationAuthor(
      kind: 'external',
      id: '',
      name: name,
      avatar: '',
      delegated: false,
    );
  }

  Map<String, dynamic> _normalizeCharacterJson(
    Map<String, dynamic> json, {
    required List<String> warnings,
  }) {
    return normalizeExternalCharacter(json, warnings: warnings);
  }

  /// Normalizes a world-book payload into Starry's canonical shape.
  ///
  /// Accepts both canonical input (`entries` list, snake_case keys) and
  /// SillyTavern exports (`entries` object map, camelCase keys). Dialect keys are
  /// read only as fallbacks, so canonical input is unaffected.
  ///
  /// Both standalone and embedded imports retain non-fatal diagnostics.
  Map<String, dynamic> _normalizeWorldBookJson(
    Map<String, dynamic> json, {
    List<String>? warnings,
  }) {
    return normalizeExternalWorldbook(json, warnings: warnings);
  }

  WorldBookDraft _worldBookFromJson(
    Map<String, dynamic> json, {
    required String id,
    required DateTime now,
  }) {
    return WorldBookDraft.fromCanonicalJson(
      json,
      id: id,
      createdAt: now,
      modifiedAt: now,
    ).copyWith(
      author: mapOrNull(json['extensions'])?['starry_asset_attribution'] == null
          ? null
          : AssetPublicationAuthor.fromJson(
              Map<String, dynamic>.from(
                mapOrNull(json['extensions'])!['starry_asset_attribution']
                    as Map,
              ),
            ),
      extensions: {...?mapOrNull(json['extensions'])}
        ..remove('starry_asset_attribution'),
    );
  }

  String? _pickString(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      final value = json[key];
      if (value == null) continue;
      final normalized = value.toString().trim();
      if (normalized.isNotEmpty) {
        return normalized;
      }
    }
    return null;
  }

  String _readString(Map<String, dynamic> json, List<String> path) {
    Object? current = json;
    for (final segment in path) {
      if (current is! Map) return '';
      current = current[segment];
    }
    return current?.toString() ?? '';
  }

  List<String> _readList(Map<String, dynamic> json, List<String> path) {
    Object? current = json;
    for (final segment in path) {
      if (current is! Map) return const <String>[];
      current = current[segment];
    }
    if (current is! List) return const <String>[];
    return List<String>.from(current);
  }
}
