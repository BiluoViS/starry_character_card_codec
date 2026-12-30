import 'dart:typed_data';

import 'bounded_exchange_input.dart';

/// Shared, side-effect-free decode helpers used by both the canonical package
/// parser and the draft-oriented card parser.

/// Extracts the value of the PNG `tEXt` chunk whose keyword equals [keyword].
///
/// Returns the unique nonempty value, or `null` when no such chunk exists.
/// Multiple nonempty matches have no safe implicit winner.
/// Throws [FormatException] when a chunk's header, payload or CRC storage is
/// truncated. CRC values are intentionally ignored (character cards in the wild
/// frequently carry placeholder CRCs).
String? extractPngTextChunk(Uint8List bytes, String keyword) {
  if (bytes.length < 8) return null;
  var offset = 8;
  String? matchedValue;
  while (offset < bytes.length) {
    if (bytes.length - offset < 8) {
      throw const FormatException('Truncated PNG chunk header');
    }
    final length =
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    offset += 4;
    final type = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    offset += 4;
    if (bytes.length - offset < 4 || length > bytes.length - offset - 4) {
      throw const FormatException('Truncated PNG chunk payload or CRC');
    }
    if (type == 'tEXt') {
      final dataStart = offset;
      final dataEnd = offset + length;
      final keywordEnd = dataStart + keyword.length;
      var matches = keywordEnd + 1 < dataEnd && bytes[keywordEnd] == 0;
      for (var n = 0; matches && n < keyword.length; n++) {
        matches = bytes[dataStart + n] == keyword.codeUnitAt(n);
      }
      if (matches) {
        if (matchedValue != null) {
          throw const FormatException('Ambiguous PNG character metadata');
        }
        if (dataEnd - keywordEnd - 1 > const ExchangeLimits().maxStringBytes) {
          throw const FormatException('PNG metadata exceeds its byte budget');
        }
        matchedValue = String.fromCharCodes(
          bytes.sublist(keywordEnd + 1, dataEnd),
        );
      }
    }
    offset += length + 4;
  }
  return matchedValue;
}

/// Decodes [utf8Bytes] as a JSON object, throwing [FormatException] with a
/// [context] label when the payload is not a JSON object.
Map<String, dynamic> decodeJsonObject(List<int> utf8Bytes, String context) {
  final decoded = boundedExchangeJson(utf8Bytes);
  if (decoded is Map<String, dynamic>) return decoded;
  if (decoded is Map) return decoded.cast<String, dynamic>();
  throw FormatException('Invalid JSON object in $context');
}

/// Coerces [value] to a `Map<String, dynamic>` or returns `null`.
Map<String, dynamic>? mapOrNull(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return null;
}

/// Reads a boolean that a foreign dialect may have written as a number.
///
/// Returns `null` when the value is absent or unrecognizable, so callers keep
/// their own default rather than silently flipping to `false`.
///
/// A plain `as bool?` cast is unsafe on imported world books: SillyTavern types
/// `delayUntilRecursion` as `bool | number`, using a number to carry the
/// recursion level. A book with "Recursion Level" set therefore arrives with an
/// `int`, and the cast throws `type 'int' is not a subtype of type 'bool?'`,
/// failing the entire import. The sibling recursion flags read through here too,
/// since third-party editors emit the same numeric shape for them.
bool? coerceBoolOrNull(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    switch (value.trim().toLowerCase()) {
      case 'true':
      case '1':
        return true;
      case 'false':
      case '0':
        return false;
    }
  }
  return null;
}

/// Whether [name] looks like a supported avatar image by extension.
bool looksLikeImage(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.png') ||
      lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.webp');
}

/// Normalizes an avatar file name to a canonical image extension.
String extensionFromFileName(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.jpg')) return '.jpg';
  if (lower.endsWith('.jpeg')) return '.jpeg';
  if (lower.endsWith('.webp')) return '.webp';
  return '.png';
}

/// Legacy V1 character-card field aliases, mapped canonical -> V1 spelling.
///
/// Both decode services share this alias vocabulary.
///
/// Consumers differ in shape on purpose and are NOT unified here: the card
/// parser also falls back to the top-level object (V1 files keep these fields
/// outside `data`) and writes V2 key names, while the canonical parser reads
/// `data` only and renames to Starry's internal wording (`first_message`,
/// `example_messages`). Only the alias vocabulary is shared.
const Map<String, String> kV1CharacterFieldAliases = <String, String>{
  'name': 'char_name',
  'description': 'char_persona',
  'scenario': 'world_scenario',
  'first_mes': 'char_greeting',
  'mes_example': 'example_dialogue',
};
