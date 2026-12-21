import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'bounded_exchange_input.dart';

/// Returns permission to continue *local* preflight, never a package kind or
/// permission to publish. A weak generic file must not cause a full-file read.
Future<bool> mayContainExchangeAsset(
  int length,
  Future<Uint8List> Function(int start, int end) read, {
  ExchangeLimits limits = const ExchangeLimits(),
}) async {
  limits.source(length);
  if (length < 2) return false;
  Future<Uint8List> slice(int start, int size) async {
    if (start < 0 || size < 0 || size > 65557 || start > length - size) {
      throw const FormatException('Truncated exchange metadata');
    }
    final b = await read(start, start + size);
    if (b.length != size) {
      throw const FormatException('Incomplete exchange read');
    }
    return b;
  }

  final head = await slice(0, math.min(length, 32));
  bool starts(List<int> pre) {
    if (head.length < pre.length) return false;
    for (var i = 0; i < pre.length; i++) {
      if (head[i] != pre[i]) return false;
    }
    return true;
  }

  if (starts(const [137, 80, 78, 71, 13, 10, 26, 10])) {
    var at = 8;
    for (var chunks = 0; at < length && chunks < 65536; chunks++) {
      final h = ByteData.sublistView(await slice(at, 8)),
          size = h.getUint32(0),
          type = h.getUint32(4);
      if (size > length - at - 12) {
        throw const FormatException('Truncated PNG metadata');
      }
      if (type == 0x74455874 && size > 6) {
        final keyword = await slice(at + 8, 6);
        if (latin1.decode(keyword) == 'chara\u0000') return true;
      }
      if (type == 0x49454e44) return false;
      at += 12 + size;
    }
    if (at < length) {
      throw const FormatException(
        'PNG chunk count exceeds local preflight budget',
      );
    }
    return false;
  }
  if (starts(const [80, 75, 3, 4]) || starts(const [80, 75, 5, 6])) {
    final tail = await slice(
      math.max(0, length - 65557),
      math.min(length, 65557),
    );
    final data = ByteData.sublistView(tail);
    for (var i = tail.length - 22; i >= 0; i--) {
      if (data.getUint32(i, Endian.little) != 0x06054b50 ||
          i + 22 + data.getUint16(i + 20, Endian.little) != tail.length) {
        continue;
      }
      var count = data.getUint16(i + 10, Endian.little),
          offset = data.getUint32(i + 16, Endian.little);
      final end = length - tail.length + i;
      if (count == 65535 ||
          offset == 0xffffffff ||
          data.getUint32(i + 12, Endian.little) == 0xffffffff) {
        final loc = ByteData.sublistView(await slice(end - 20, 20));
        if (loc.getUint32(0, Endian.little) != 0x07064b50 ||
            loc.getUint32(12, Endian.little) != 0) {
          throw const FormatException('Invalid ZIP64 metadata');
        }
        final z = ByteData.sublistView(
          await slice(loc.getUint32(8, Endian.little), 56),
        );
        if (z.getUint32(0, Endian.little) != 0x06064b50 ||
            z.getUint32(36, Endian.little) != 0 ||
            z.getUint32(52, Endian.little) != 0) {
          throw const FormatException('Unsupported ZIP64 budget');
        }
        count = z.getUint32(32, Endian.little);
        offset = z.getUint32(48, Endian.little);
      }
      if (count > limits.maxEntries) {
        throw const FormatException('Archive entry budget exceeded');
      }
      // Read the central directory only. For small files the buffered tail is
      // already the entire directory; no second I/O is needed in that case.
      Future<Uint8List> directory(int pos, int size) {
        if (pos >= length - tail.length && pos <= length - size) {
          return Future.value(
            Uint8List.sublistView(
              tail,
              pos - (length - tail.length),
              pos - (length - tail.length) + size,
            ),
          );
        }
        return slice(pos, size);
      }

      for (var n = 0; n < count; n++) {
        final h = ByteData.sublistView(await directory(offset, 46));
        if (h.getUint32(0, Endian.little) != 0x02014b50) {
          throw const FormatException('Invalid ZIP directory');
        }
        final name = h.getUint16(28, Endian.little),
            ext = h.getUint16(30, Endian.little),
            comment = h.getUint16(32, Endian.little);
        if (name == 0 ||
            name > 4096 ||
            offset + 46 + name + ext + comment > end) {
          throw const FormatException('Invalid ZIP member');
        }
        if (name == 9 || name == 13) {
          final path = latin1.decode(await directory(offset + 46, name));
          if (path == 'card.json' || path == 'manifest.json') return true;
        }
        offset += 46 + name + ext + comment;
      }
      return false;
    }
    throw const FormatException('Missing ZIP directory');
  }
  // Only a distinctive typed card or a populated worldbook shape merits the
  // full JSON parse. Large/nonstandard exports still have an explicit import.
  var at = starts(const [0xef, 0xbb, 0xbf]) ? 3 : 0;
  while (at < head.length && [9, 10, 13, 32].contains(head[at])) {
    at++;
  }
  if (at < head.length && head[at] != 123) return false;
  final prefix = utf8.decode(
    await slice(0, math.min(length, 65536)),
    allowMalformed: true,
  );
  if (!prefix.trimLeft().startsWith('{')) return false;
  return RegExp(r'"spec"\s*:\s*"chara_card_v[23]"').hasMatch(prefix) ||
      (RegExp(r'"entries"\s*:\s*[\[{]').hasMatch(prefix) &&
          RegExp(r'"content"\s*:').hasMatch(prefix) &&
          RegExp(r'"(key|keys|keys_primary)"\s*:\s*\[').hasMatch(prefix));
}
