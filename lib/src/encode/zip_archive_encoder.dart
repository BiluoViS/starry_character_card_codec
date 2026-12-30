import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../decode/bounded_exchange_input.dart' show ExchangeLimits;

Uint8List encodeZipArchive(Archive archive) {
  Uint8List encode() =>
      ZipEncoder().encodeBytes(archive, output: _ZipOutputStream());
  final bytes = encode();
  // Store highly repetitive entries verbatim so exported packages satisfy
  // the same per-entry expansion limit as untrusted imports.
  final directory = ZipDirectory()..read(InputMemoryStream(bytes));
  final store = {
    for (final h in directory.fileHeaders)
      if (h.uncompressedSize >
          h.compressedSize * const ExchangeLimits().maxExpansionRatio)
        h.filename,
  };
  if (store.isEmpty) return bytes;
  final original = {
    for (final entry in archive)
      if (store.contains(entry.name)) entry: entry.compression,
  };
  try {
    for (final entry in original.keys) {
      entry.compression = CompressionType.none;
    }
    return encode();
  } finally {
    for (final entry in original.entries) {
      entry.key.compression = entry.value;
    }
  }
}

/// ZIP words are little endian, including after a raw compressor changes the
/// output stream's byte order while writing file contents on the web.
class _ZipOutputStream extends OutputMemoryStream {
  @override
  void writeUint16(int value) {
    byteOrder = ByteOrder.littleEndian;
    super.writeUint16(value);
  }

  @override
  void writeUint32(int value) {
    byteOrder = ByteOrder.littleEndian;
    super.writeUint32(value);
  }

  @override
  void writeUint64(int value) {
    byteOrder = ByteOrder.littleEndian;
    super.writeUint64(value);
  }
}
