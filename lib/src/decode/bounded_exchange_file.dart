import 'dart:io';
import 'dart:typed_data';
import 'bounded_exchange_input.dart';

/// Native explicit-file adapter. No unbounded readAsBytes/readAsString. Once
/// admitted, every parser consumes the same fixed content as byte-based input.
Future<Uint8List> readBoundedExchangeFile(
  String path, {
  ExchangeLimits limits = const ExchangeLimits(),
}) async {
  final file = await File(path).open();
  try {
    final length = await file.length();
    limits.source(length);
    final bytes = Uint8List(length);
    var at = 0;
    while (at < length) {
      final n = await file.readInto(
        bytes,
        at,
        (at + 256 * 1024).clamp(at, length),
      );
      if (n == 0) {
        throw const FormatException('Exchange file changed during intake');
      }
      at += n;
    }
    if (await file.length() != length) {
      throw const FormatException('Exchange file changed during intake');
    }
    return bytes;
  } finally {
    await file.close();
  }
}
