import 'dart:convert';
import 'dart:typed_data';

/// Shared, side-effect-free decode helpers used by both the canonical package
/// parser and the draft-oriented card parser. Extracting them here removes the
/// byte-for-byte duplication that previously lived in each service.

/// Extracts the value of the PNG `tEXt` chunk whose keyword equals [keyword].
///
/// Returns the last matching chunk value, or `null` when no such chunk exists.
/// CRC bytes are intentionally ignored (character cards in the wild frequently
/// carry placeholder CRCs).
String? extractPngTextChunk(Uint8List bytes, String keyword) {
  if (bytes.length < 8) return null;
  var offset = 8;
  String? matchedValue;
  while (offset < bytes.length - 8) {
    final length =
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    offset += 4;
    final type = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    offset += 4;
    if (type == 'tEXt') {
      final dataStart = offset;
      final dataEnd = offset + length;
      var keywordEnd = dataStart;
      while (keywordEnd < dataEnd && bytes[keywordEnd] != 0) {
        keywordEnd++;
      }
      final chunkKeyword = String.fromCharCodes(
        bytes.sublist(dataStart, keywordEnd),
      );
      if (chunkKeyword == keyword && keywordEnd + 1 < dataEnd) {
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
  final decoded = jsonDecode(utf8.decode(utf8Bytes));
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
