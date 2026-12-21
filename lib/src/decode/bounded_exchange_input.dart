import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

/// The shared format-reader limits. Host transport, draft and media policies
/// can impose stricter limits; relaxing any layer does not widen the others.
class ExchangeLimits {
  const ExchangeLimits({
    this.maxInputBytes = 100 * 1024 * 1024,
    this.maxEntries = 4096,
    this.maxExpandedBytes = 256 * 1024 * 1024,
    this.maxExpansionRatio = 100,
    this.maxArchiveDepth = 2,
    this.maxDepth = 64,
    this.maxNodes = 200000,
    this.maxStringBytes = 8 * 1024 * 1024,
    this.maxDecodedBase64Bytes = 6 * 1024 * 1024,
  });
  final int maxInputBytes, maxEntries, maxExpandedBytes, maxExpansionRatio;
  final int maxArchiveDepth,
      maxDepth,
      maxNodes,
      maxStringBytes,
      maxDecodedBase64Bytes;
  void source(int bytes) {
    if (bytes > maxInputBytes) {
      throw const FormatException('Exchange input exceeds its byte budget');
    }
  }
}

Uint8List boundedExchangeBase64(
  String encoded, {
  ExchangeLimits limits = const ExchangeLimits(),
}) {
  final cap = math.min(limits.maxInputBytes, limits.maxDecodedBase64Bytes);
  if (encoded.length > limits.maxStringBytes ||
      encoded.length > ((cap + 2) ~/ 3) * 4) {
    throw const FormatException('Encoded asset exceeds its byte budget');
  }
  final bytes = base64Decode(encoded);
  if (bytes.length > cap) {
    throw const FormatException('Decoded asset exceeds its byte budget');
  }
  return bytes;
}

/// Bound structure before ordinary UTF-8/JSON decoding allocates the object
/// tree. The standard decoder still owns syntax and Unicode validation.
Object? boundedExchangeJson(
  List<int> bytes, {
  ExchangeLimits limits = const ExchangeLimits(),
}) {
  limits.source(bytes.length);
  var depth = 0, nodes = 0, stringStart = -1;
  var escaped = false, inAtom = false;
  for (var i = 0; i < bytes.length; i++) {
    final c = bytes[i];
    if (stringStart >= 0) {
      if (i - stringStart - 1 > limits.maxStringBytes) {
        throw const FormatException('JSON string exceeds its byte budget');
      }
      if (escaped) {
        escaped = false;
        continue;
      }
      if (c == 92) {
        escaped = true;
        continue;
      }
      if (c == 34) stringStart = -1;
      continue;
    }
    if (c == 34) {
      stringStart = i;
      nodes++;
      inAtom = false;
    } else if (c == 123 || c == 91) {
      depth++;
      nodes++;
      inAtom = false;
    } else if (c == 125 || c == 93) {
      depth--;
      inAtom = false;
    } else if (c == 44 || c == 58 || c <= 32) {
      inAtom = false;
    } else if (!inAtom) {
      nodes++;
      inAtom = true;
    }
    if (depth < 0 || depth > limits.maxDepth || nodes > limits.maxNodes) {
      throw const FormatException('JSON structure exceeds its budget');
    }
  }
  if (stringStart >= 0 || depth != 0) {
    throw const FormatException('Incomplete JSON structure');
  }
  return jsonDecode(utf8.decode(bytes));
}

/// Count actual central directory records without constructing per-entry
/// objects. ZIP64 is accepted if its real offsets/sizes fit this local budget;
/// a declared record count is not an allocation allowance.
void _preflightDirectory(Uint8List bytes, ExchangeLimits limits) {
  limits.source(bytes.length);
  final data = ByteData.sublistView(bytes);
  int u16(int n) => data.getUint16(n, Endian.little);
  int u32(int n) => data.getUint32(n, Endian.little);
  int small64(int n) {
    if (u32(n + 4) != 0) {
      throw const FormatException('ZIP64 exceeds the exchange budget');
    }
    return u32(n);
  }

  var end = -1;
  for (var i = bytes.length - 22; i >= math.max(0, bytes.length - 65557); i--) {
    if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == bytes.length) {
      end = i;
      break;
    }
  }
  if (end < 0) throw const FormatException('Missing ZIP directory');
  if (u16(end + 4) != 0 || u16(end + 6) != 0) {
    throw const FormatException('Split archive not supported');
  }
  var count = u16(end + 10), size = u32(end + 12), start = u32(end + 16);
  var boundary = end;
  if (count == 0xffff || size == 0xffffffff || start == 0xffffffff) {
    final locator = end - 20;
    if (locator < 0 ||
        u32(locator) != 0x07064b50 ||
        u32(locator + 4) != 0 ||
        u32(locator + 16) != 1) {
      throw const FormatException('Invalid ZIP64 locator');
    }
    final z = small64(locator + 8);
    if (z > locator - 56 ||
        u32(z) != 0x06064b50 ||
        u32(z + 16) != 0 ||
        u32(z + 20) != 0) {
      throw const FormatException('Invalid ZIP64 record');
    }
    count = small64(z + 32);
    size = small64(z + 40);
    start = small64(z + 48);
    boundary = z;
    if (small64(z + 24) != count) {
      throw const FormatException('Split archive not supported');
    }
  } else if (u16(end + 8) != count) {
    throw const FormatException('Split archive not supported');
  }
  if (count > limits.maxEntries ||
      start > boundary ||
      size > boundary - start) {
    throw const FormatException('Archive directory exceeds its budget');
  }
  final last = start + size;
  var found = 0, next = start;
  while (next < last) {
    if (next + 46 > last || u32(next) != 0x02014b50 || ++found > count) {
      throw const FormatException('Invalid archive directory entries');
    }
    final names = u16(next + 28),
        extra = u16(next + 30),
        comment = u16(next + 32);
    if (names == 0 || names > 4096) {
      throw const FormatException('Invalid archive member name length');
    }
    next += 46 + names + extra + comment;
  }
  if (next != last || found != count) {
    throw const FormatException('Inconsistent archive directory');
  }
}

Map<String, ArchiveFile> boundedExchangeArchive(
  Uint8List bytes, {
  ExchangeLimits limits = const ExchangeLimits(),
}) => ExchangeArchive.open(bytes, limits: limits).files;

/// All nested opens share one allowance. Ordinary media and foreign ZIPs are
/// opaque; a caller must explicitly choose a member to open as a package.
final class ExchangeArchive {
  ExchangeArchive._(this.files, this._budget, this._depth);
  factory ExchangeArchive.open(
    Uint8List input, {
    ExchangeLimits limits = const ExchangeLimits(),
  }) => _openArchive(input, _ArchiveBudget(limits), 1);
  final Map<String, ArchiveFile> files;
  final _ArchiveBudget _budget;
  final int _depth;
  final _children = <String, ExchangeArchive>{};
  ExchangeArchive openNested(String path) {
    final cached = _children[path];
    if (cached != null) return cached;
    if (_depth >= _budget.limits.maxArchiveDepth) {
      throw const FormatException(
        'Nested exchange archive exceeds its depth budget',
      );
    }
    final member = files[path];
    if (member == null) {
      throw const FormatException('Missing nested archive');
    }
    _budget.limits.source(member.size);
    return _children[path] = _openArchive(member.content, _budget, _depth + 1);
  }
}

final class _ArchiveBudget {
  _ArchiveBudget(this.limits);
  final ExchangeLimits limits;
  int entries = 0, expanded = 0;
}

ExchangeArchive _openArchive(
  Uint8List bytes,
  _ArchiveBudget budget,
  int depth,
) {
  final limits = budget.limits;
  if (depth > limits.maxArchiveDepth) {
    throw const FormatException('Exchange archive depth limit');
  }
  _preflightDirectory(bytes, limits);
  final directory = ZipDirectory();
  try {
    directory.read(InputMemoryStream(bytes));
  } on RangeError {
    throw const FormatException('Truncated archive');
  }
  final files = <String, ArchiveFile>{}, names = <String>{};
  final directories = <String, String>{}, leafNames = <String>{};
  if (directory.fileHeaders.length > limits.maxEntries - budget.entries) {
    throw const FormatException('Combined archive entry limit');
  }
  var expanded = 0;
  for (final h in directory.fileHeaders) {
    final zip = h.file;
    if (zip == null ||
        h.filename != zip.filename ||
        h.diskNumberStart != 0 ||
        h.generalPurposeBitFlag & 1 != 0 ||
        h.compressionMethod != 0 && h.compressionMethod != 8 ||
        (h.externalFileAttributes >> 16) & 0xf000 == 0xa000) {
      throw const FormatException('Unsupported archive member');
    }
    final isDirectory = h.filename.endsWith('/');
    final name = validateSkillPath(
      isDirectory ? h.filename.substring(0, h.filename.length - 1) : h.filename,
    );
    String key(String text) => unicode.nfc(unicode.nfc(text).toLowerCase());
    final identity = key(name);
    if (!names.add(identity)) {
      throw const FormatException('Duplicate exchange archive member');
    }
    final segments = name.split('/');
    var directoryPath = '';
    for (var n = 0; n < segments.length - (isDirectory ? 0 : 1); n++) {
      directoryPath = n == 0 ? segments[n] : '$directoryPath/${segments[n]}';
      final component = key(directoryPath);
      final prior = directories.putIfAbsent(component, () => directoryPath);
      if (prior != directoryPath || leafNames.contains(component)) {
        throw const FormatException('Ambiguous archive directory');
      }
    }
    if (!isDirectory) {
      if (directories.containsKey(identity)) {
        throw const FormatException('Conflicting archive path types');
      }
      leafNames.add(identity);
    }
    final size = h.uncompressedSize, compressed = h.compressedSize;
    if (size < 0 ||
        compressed < 0 ||
        size != zip.uncompressedSize ||
        compressed != zip.compressedSize ||
        size > limits.maxExpandedBytes - budget.expanded - expanded ||
        size > compressed * limits.maxExpansionRatio ||
        isDirectory && size != 0) {
      throw const FormatException('Archive expansion exceeds its budget');
    }
    expanded += size;
    if (!isDirectory) {
      files[name] = ArchiveFile.file(
        name,
        size,
        _EntryContent(zip, size, h.crc32),
      );
    }
  }
  budget.entries += directory.fileHeaders.length;
  budget.expanded += expanded;
  return ExchangeArchive._(Map.unmodifiable(files), budget, depth);
}

class _EntryContent extends FileContent {
  _EntryContent(this.entry, this.length, this.crc);
  final ZipFile entry;
  @override
  final int length;
  final int crc;
  @override
  InputStream getStream({bool decompress = true}) {
    final out = OutputMemoryStream(size: math.max(1, length));
    // The maintained archive package's decompress(OutputStream) enforces the
    // admitted uncompressed length during decoding, not only afterwards.
    entry.decompress(out);
    final actual = out.getBytes();
    if (actual.length != length || getCrc32(actual) != crc) {
      throw const FormatException('Incomplete exchange archive member');
    }
    return InputMemoryStream(actual);
  }

  @override
  void write(OutputStream output) => output.writeStream(getStream());
  @override
  void closeSync() {}
  @override
  Future<void> close() async {}
}
