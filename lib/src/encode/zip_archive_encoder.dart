import 'dart:typed_data';

import 'package:archive/archive.dart';

Uint8List encodeZipArchive(Archive archive) =>
    ZipEncoder().encodeBytes(archive, output: _ZipOutputStream());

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
