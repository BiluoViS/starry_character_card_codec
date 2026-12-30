import 'dart:typed_data';
import '../schema/starry_package_schema.dart';
import 'bounded_exchange_input.dart';
import 'decode_utils.dart';

enum ExchangeAssetKind { character, worldbook, skill, collection }

enum ExchangeContainer {
  starry,
  charx,
  characterPng,
  characterJson,
  worldbookJson,
}

/// A suggestion for preview, never consent to import or activate. A successful
/// preflight is NOT a substitute for decoding the complete package on confirm.
typedef ExchangeSuggestion = ({
  ExchangeAssetKind kind,
  ExchangeContainer container,
});

/// Inspect bytes, not the suffix or client-provided MIME. Explicit import
/// still supports the existing broader dialects, SKILL.md and skill folders;
/// generic JSON, Markdown, ZIP and ordinary images never raise global prompts.
ExchangeSuggestion? probeExchangeAsset(
  Uint8List bytes, {
  ExchangeLimits limits = const ExchangeLimits(),
}) {
  limits.source(bytes.length);
  if (bytes.isEmpty) return null;
  bool starts(List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var n = 0; n < prefix.length; n++) {
      if (bytes[n] != prefix[n]) return false;
    }
    return true;
  }

  if (starts(const [137, 80, 78, 71, 13, 10, 26, 10])) {
    final value = extractPngTextChunk(bytes, 'chara');
    if (value == null) return null;
    if (value.length > limits.maxStringBytes) {
      throw const FormatException('PNG character metadata exceeds its budget');
    }
    final o = boundedExchangeJson(
      boundedExchangeBase64(value, limits: limits),
      limits: limits,
    );
    if (!_character(o)) {
      throw const FormatException('Unrecognized PNG character metadata');
    }
    return (
      kind: ExchangeAssetKind.character,
      container: ExchangeContainer.characterPng,
    );
  }
  if (starts(const [80, 75, 3, 4]) || starts(const [80, 75, 5, 6])) {
    final members = boundedExchangeArchive(bytes, limits: limits);
    final manifest = members[kStarryManifestPath], card = members['card.json'];
    Map<String, dynamic> object(List<int> b) {
      final value = boundedExchangeJson(b, limits: limits);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Invalid exchange metadata');
      }
      return value;
    }

    if (manifest != null) {
      final m = object(manifest.content);
      final type = m['package_type'];
      if (type == kStarryCharacterPackageType ||
          type == kStarrySkillPackageType ||
          type == kStarryCollectionPackageType) {
        if (card != null) {
          throw const FormatException('Conflicting package identities');
        }
        if (m['package_version'] is! int ||
            m['package_version'] != kStarryCharacterPackageVersion) {
          throw const FormatException('Unsupported Starry package version');
        }
        ExchangeAssetKind kind;
        switch (type) {
          case kStarryCharacterPackageType:
            StarryCharacterManifest.fromJson(m);
            if (!members.containsKey(kStarryCharacterJsonPath) ||
                !members.containsKey(kStarryPresetJsonPath)) {
              throw const FormatException('Incomplete character package');
            }
            kind = ExchangeAssetKind.character;
          case kStarrySkillPackageType:
            final id = m['root_skill_id'], section = m['skills'];
            if (id is! String ||
                id.trim().isEmpty ||
                section is! Map ||
                section['skill_ids'] is! List ||
                section['skill_paths'] is! Map) {
              throw const FormatException('Incomplete skill manifest');
            }
            final ids = section['skill_ids'] as List,
                paths = section['skill_paths'] as Map;
            if (ids.length != 1 ||
                ids.single != id ||
                paths[id] is! String ||
                !members.containsKey(paths[id])) {
              throw const FormatException('Incomplete skill package');
            }
            kind = ExchangeAssetKind.skill;
          default:
            if (m['root_collection_id'] is! String ||
                (m['root_collection_id'] as String).trim().isEmpty ||
                m['resources'] is! List ||
                m['media'] is! List ||
                !members.containsKey('collection/collection.json') ||
                !members.containsKey('collection/items.json')) {
              throw const FormatException('Incomplete collection package');
            }
            kind = ExchangeAssetKind.collection;
        }
        return (kind: kind, container: ExchangeContainer.starry);
      }
    }
    if (card != null && _character(object(card.content))) {
      return (
        kind: ExchangeAssetKind.character,
        container: ExchangeContainer.charx,
      );
    }
    return null;
  }
  var n = 0;
  if (starts(const [0xef, 0xbb, 0xbf])) n = 3;
  while (n < bytes.length &&
      (bytes[n] == 9 || bytes[n] == 10 || bytes[n] == 13 || bytes[n] == 32)) {
    n++;
  }
  if (n == bytes.length || bytes[n] != 123) return null;
  final value = boundedExchangeJson(bytes, limits: limits);
  if (value is! Map<String, dynamic>) return null;
  final character = _character(value), worldbook = _worldbook(value);
  if (character && worldbook) {
    throw const FormatException('Ambiguous exchange document');
  }
  if (character) {
    return (
      kind: ExchangeAssetKind.character,
      container: ExchangeContainer.characterJson,
    );
  }
  if (worldbook) {
    return (
      kind: ExchangeAssetKind.worldbook,
      container: ExchangeContainer.worldbookJson,
    );
  }
  return null;
}

bool _character(Object? data) {
  if (data is! Map ||
      !(const {'chara_card_v2', 'chara_card_v3'}).contains(data['spec'])) {
    return false;
  }
  final content = data['data'];
  return content is Map &&
      content['name'] is String &&
      (content['name'] as String).trim().isNotEmpty;
}

bool _worldbook(Map<String, dynamic> json) {
  final entries = json['entries'];
  final items = entries is List
      ? entries
      : entries is Map
      ? entries.values
      : null;
  if (items == null || items.isEmpty) return false;
  // Both supported families carry text plus an explicit key array. An
  // arbitrary list called "entries" is not a global file association.
  return items.every(
    (e) =>
        e is Map &&
        e['content'] is String &&
        (e['keys'] is List || e['key'] is List || e['keys_primary'] is List),
  );
}
