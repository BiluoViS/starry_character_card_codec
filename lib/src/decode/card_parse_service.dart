import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';
import 'package:uuid/uuid.dart';

import 'decode_utils.dart';

/// Result of parsing a character import file into a draft-oriented model.
class ParsedCharacterPackage {
  const ParsedCharacterPackage({
    required this.draft,
    required this.canonicalJson,
    this.embeddedWorldBook,
    this.avatarBytes,
    this.avatarExtension,
  });

  final CharacterDraft draft;
  final Map<String, dynamic> canonicalJson;
  final WorldBookDraft? embeddedWorldBook;
  final Uint8List? avatarBytes;
  final String? avatarExtension;
}

/// Result of parsing a stand-alone world book import file.
class ParsedWorldBookPackage {
  const ParsedWorldBookPackage({
    required this.draft,
    required this.canonicalJson,
  });

  final WorldBookDraft draft;
  final Map<String, dynamic> canonicalJson;
}

/// Decodes character-card and world-book import files into draft models.
///
/// This is a pure "bytes -> data model" transformer: it performs no persistence,
/// no transactions and no ID remapping. All non-determinism ([DateTime.now] and
/// UUID generation) is injected so callers can pin behavior in tests.
class CardParseService {
  CardParseService({Uuid? uuid, Clock? clock})
    : _uuid = uuid ?? const Uuid(),
      _clock = clock ?? const SystemClock();

  final Uuid _uuid;
  final Clock _clock;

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
      final bytes = await File(normalizedPath).readAsBytes();
      final encoded = extractPngTextChunk(bytes, 'chara');
      if (encoded == null || encoded.isEmpty) {
        throw const FormatException('No character data found in PNG');
      }
      final decoded = utf8.decode(base64Decode(encoded));
      rawJson = jsonDecode(decoded) as Map<String, dynamic>;
      avatarBytes = bytes;
      avatarExtension = '.png';
    } else if (lowerPath.endsWith('.charx')) {
      final bytes = await File(normalizedPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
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
      rawJson =
          jsonDecode(utf8.decode(cardFile.content as List<int>))
              as Map<String, dynamic>;
      if (avatarFile != null) {
        avatarBytes = Uint8List.fromList(avatarFile.content as List<int>);
        avatarExtension = extensionFromFileName(avatarFile.name);
      }
    } else if (lowerPath.endsWith('.json')) {
      rawJson =
          jsonDecode(await File(normalizedPath).readAsString())
              as Map<String, dynamic>;
    } else {
      throw FormatException('Unsupported character import format: $filePath');
    }

    final now = _clock.now();
    final characterId = _uuid.v4();
    final canonicalJson = _normalizeCharacterJson(rawJson);
    final canonicalData =
        mapOrNull(canonicalJson['data']) ?? const <String, dynamic>{};
    final embeddedWorldBookJson = mapOrNull(canonicalData['character_book']);
    final embeddedWorldBook =
        embeddedWorldBookJson == null ||
            (embeddedWorldBookJson['entries'] as List?)?.isEmpty != false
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
      historyInstructions: _readString(canonicalJson, [
        'data',
        'post_history_instructions',
      ]),
      depthPrompt: _readDepthPrompt(canonicalData['depth_prompt']),
      talkativeness: _readTalkativeness(canonicalData['talkativeness']),
      creatorNotes: _readString(canonicalJson, ['data', 'creator_notes']),
      creatorNotesMultilingual: mapOrNull(
        canonicalData['creator_notes_multilingual'],
      ),
      tags: _readList(canonicalJson, ['data', 'tags']),
      creatorUserId: _readString(canonicalJson, ['data', 'creator']),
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
    );
  }

  Future<ParsedWorldBookPackage> parseWorldBookFile(String filePath) async {
    final normalizedPath = filePath.trim();
    if (!normalizedPath.toLowerCase().endsWith('.json')) {
      throw const FormatException('Only JSON world books are supported');
    }
    final jsonMap =
        jsonDecode(await File(normalizedPath).readAsString())
            as Map<String, dynamic>;
    final now = _clock.now();
    final canonical = _normalizeWorldBookJson(jsonMap);
    final draft = _worldBookFromJson(canonical, id: _uuid.v4(), now: now);
    return ParsedWorldBookPackage(draft: draft, canonicalJson: canonical);
  }

  CharacterDepthPrompt? _readDepthPrompt(dynamic raw) {
    if (raw is Map) {
      final json = raw.cast<String, dynamic>();
      final text = (json['text'] ?? json['prompt'] ?? '').toString().trim();
      if (text.isEmpty) return null;
      return CharacterDepthPrompt.fromJson(json);
    }
    final text = (raw ?? '').toString().trim();
    if (text.isEmpty) return null;
    return CharacterDepthPrompt(text: text);
  }

  /// v3 stores `talkativeness` as a 0.0 - 1.0 number under `data.extensions`.
  /// Anything missing or out of range collapses to the neutral default.
  double _readTalkativeness(dynamic raw) {
    final parsed = raw is num
        ? raw.toDouble()
        : double.tryParse(raw?.toString() ?? '');
    if (parsed == null || parsed.isNaN) return 0.5;
    return parsed.clamp(0.0, 1.0).toDouble();
  }

  Map<String, dynamic> _normalizeCharacterJson(Map<String, dynamic> json) {
    final data = <String, dynamic>{};
    final source = json['data'] is Map<String, dynamic>
        ? (json['data'] as Map<String, dynamic>)
        : json;

    data['name'] =
        _pickString(source, ['name', 'char_name']) ??
        _pickString(json, ['name', 'char_name']) ??
        '';
    data['nickname'] = _pickString(source, ['nickname']) ?? '';
    data['description'] =
        _pickString(source, ['description', 'char_persona']) ??
        _pickString(json, ['description', 'char_persona']) ??
        '';
    data['personality'] = _pickString(source, ['personality']) ?? '';
    data['scenario'] =
        _pickString(source, ['scenario', 'world_scenario']) ??
        _pickString(json, ['scenario', 'world_scenario']) ??
        '';
    data['first_mes'] =
        _pickString(source, ['first_mes', 'char_greeting']) ??
        _pickString(json, ['first_mes', 'char_greeting']) ??
        '';
    data['mes_example'] =
        _pickString(source, ['mes_example', 'example_dialogue']) ??
        _pickString(json, ['mes_example', 'example_dialogue']) ??
        '';
    data['alternate_greetings'] =
        _pickList(source['alternate_greetings']) ?? const <String>[];
    data['system_prompt'] = _pickString(source, ['system_prompt']) ?? '';
    data['post_history_instructions'] =
        _pickString(source, ['post_history_instructions']) ?? '';
    data['creator_notes'] = _pickString(source, ['creator_notes']) ?? '';
    final creatorNotesMultilingual = mapOrNull(
      source['creator_notes_multilingual'],
    );
    if (creatorNotesMultilingual != null) {
      data['creator_notes_multilingual'] = creatorNotesMultilingual;
    }
    data['tags'] = _pickList(source['tags']) ?? const <String>[];
    data['creator'] = _pickString(source, ['creator']) ?? '';
    data['character_version'] =
        _pickString(source, ['character_version']) ?? '1.0';
    // `data.extensions` stays on the canonical v3 image (it *is* the file
    // protocol), but Starry's internal model no longer keeps a free-form bag:
    // the two extension keys we own are hoisted to first-class canonical keys
    // here so the draft can read them without touching `extensions`.
    // Unknown third-party extension keys are intentionally not preserved into
    // the internal model (docs/character-manifest-contract-plan.md §2.1).
    final extensions =
        mapOrNull(source['extensions']) ?? const <String, dynamic>{};
    data['extensions'] = extensions;
    final rawDepthPrompt = extensions['depth_prompt'] ?? source['depth_prompt'];
    if (rawDepthPrompt != null) {
      data['depth_prompt'] = rawDepthPrompt;
    }
    final rawTalkativeness =
        extensions['talkativeness'] ?? source['talkativeness'];
    if (rawTalkativeness != null) {
      data['talkativeness'] = rawTalkativeness;
    }
    final characterBook = mapOrNull(source['character_book']);
    if (characterBook != null) {
      data['character_book'] = _normalizeWorldBookJson(characterBook);
    }

    return {'spec': 'chara_card_v3', 'spec_version': '3.0', 'data': data};
  }

  Map<String, dynamic> _normalizeWorldBookJson(Map<String, dynamic> json) {
    if (json['entries'] is! List) {
      throw const FormatException('World book JSON must contain entries');
    }
    return {
      'name': _pickString(json, ['name']) ?? '',
      'description': _pickString(json, ['description']) ?? '',
      'scan_depth': _pickInt(json['scan_depth']) ?? 4,
      'token_budget': _pickInt(json['token_budget']),
      'recursive_scanning': _pickBool(json['recursive_scanning']) ?? false,
      'extensions': mapOrNull(json['extensions']) ?? const <String, dynamic>{},
      'entries': (json['entries'] as List<dynamic>)
          .whereType<Map<dynamic, dynamic>>()
          .map(Map<String, dynamic>.from)
          .toList(),
    };
  }

  WorldBookDraft _worldBookFromJson(
    Map<String, dynamic> json, {
    required String id,
    required DateTime now,
  }) {
    final entries = (json['entries'] as List<dynamic>? ?? const [])
        .whereType<Map<dynamic, dynamic>>()
        .map(
          (entry) =>
              WorldInfoEntryModel.fromJson(entry.cast<String, dynamic>()),
        )
        .toList();
    return WorldBookDraft(
      id: id,
      name: _pickString(json, ['name']) ?? '',
      description: _pickString(json, ['description']) ?? '',
      scanDepth: _pickInt(json['scan_depth']) ?? 4,
      tokenBudget: _pickInt(json['token_budget']),
      recursiveScanning: _pickBool(json['recursive_scanning']) ?? false,
      extensions: mapOrNull(json['extensions']) ?? const <String, dynamic>{},
      entries: entries,
      createdAt: now,
      modifiedAt: now,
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

  int? _pickInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is double) return value.round();
    return int.tryParse(value.toString());
  }

  bool? _pickBool(Object? value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final normalized = value.toString().trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
    return null;
  }

  List<String>? _pickList(Object? value) {
    if (value is List) {
      return value
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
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
    return current
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
}
