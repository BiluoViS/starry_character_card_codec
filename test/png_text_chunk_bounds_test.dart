import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:starry_character_card_codec/src/decode/decode_utils.dart';
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

const _signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

List<int> _chunk(String type, List<int> payload, {int? declaredLength}) {
  final length = declaredLength ?? payload.length;
  return [
    (length >> 24) & 0xff,
    (length >> 16) & 0xff,
    (length >> 8) & 0xff,
    length & 0xff,
    ...ascii.encode(type),
    ...payload,
    0,
    0,
    0,
    0,
  ];
}

Uint8List _png(List<int> chunks) =>
    Uint8List.fromList([..._signature, ...chunks]);

List<int> _text(String value) =>
    _chunk('tEXt', ascii.encode('chara\x00$value'));

void main() {
  group('PNG text chunk bounds', () {
    test('short input and no matching chunks retain null semantics', () {
      for (var length = 0; length <= _signature.length; length++) {
        expect(
          extractPngTextChunk(
            Uint8List.fromList(_signature.sublist(0, length)),
            'chara',
          ),
          isNull,
        );
      }
      expect(extractPngTextChunk(_png(_chunk('IEND', [])), 'chara'), isNull);
    });

    test('every truncated chunk header fails with FormatException', () {
      final chunk = _text('value');
      for (var length = 1; length < 8; length++) {
        expect(
          () => extractPngTextChunk(_png(chunk.sublist(0, length)), 'chara'),
          throwsFormatException,
          reason: '$length header bytes',
        );
      }
    });

    test('every truncated text payload or CRC fails with FormatException', () {
      final chunk = _text('value');
      for (var length = 8; length < chunk.length; length++) {
        expect(
          () => extractPngTextChunk(_png(chunk.sublist(0, length)), 'chara'),
          throwsFormatException,
          reason: '$length of ${chunk.length} chunk bytes',
        );
      }
    });

    test('forged lengths are bounded for text and non-text chunks', () {
      for (final type in ['tEXt', 'IDAT']) {
        for (final length in [100, 0x7fffffff, 0x80000000, 0xffffffff]) {
          expect(
            () => extractPngTextChunk(
              _png(
                _chunk(
                  type,
                  ascii.encode('chara\x00value'),
                  declaredLength: length,
                ),
              ),
              'chara',
            ),
            throwsFormatException,
          );
        }
      }
    });

    test('zero length chunks still require all CRC storage bytes', () {
      final chunk = _chunk('IEND', []);
      for (var length = 8; length < chunk.length; length++) {
        expect(
          () => extractPngTextChunk(_png(chunk.sublist(0, length)), 'chara'),
          throwsFormatException,
        );
      }
    });

    test('missing NUL and empty values keep existing no-match semantics', () {
      for (final payload in [
        <int>[],
        ascii.encode('chara'),
        ascii.encode('charaVALUE'),
        ascii.encode('chara\x00'),
      ]) {
        expect(
          extractPngTextChunk(_png(_chunk('tEXt', payload)), 'chara'),
          isNull,
        );
        expect(
          extractPngTextChunk(
            _png([..._text('first'), ..._chunk('tEXt', payload)]),
            'chara',
          ),
          'first',
        );
      }
    });

    test('one match accepts the historical placeholder CRC', () {
      final last = _text('last');
      last.setRange(last.length - 4, last.length, [0xde, 0xad, 0xbe, 0xef]);
      expect(
        extractPngTextChunk(
          _png([
            ..._chunk('tEXt', ascii.encode('other\x00ignored')),
            ...last,
            ..._chunk('IEND', []),
          ]),
          'chara',
        ),
        'last',
      );
    });

    test('two competing character payloads have no implicit winner', () {
      expect(
        () => extractPngTextChunk(
          _png([..._text('first'), ..._text('last')]),
          'chara',
        ),
        throwsFormatException,
      );
    });

    test('a match does not hide a later truncated chunk', () {
      expect(
        () => extractPngTextChunk(_png([..._text('value'), 0]), 'chara'),
        throwsFormatException,
      );
    });

    test('both parser APIs surface controlled format failures', () async {
      final bytes = _png(
        _chunk('tEXt', ascii.encode('chara'), declaredLength: 100),
      );
      expect(
        () => CanonicalCharacterPackageParseService().parseBytes(
          bytes,
          originalFilename: 'card.png',
        ),
        throwsFormatException,
      );
      final temp = await Directory.systemTemp.createTemp('codec_png_bounds_');
      addTearDown(() => temp.delete(recursive: true));
      final file = File('${temp.path}/card.png');
      await file.writeAsBytes(bytes);
      await expectLater(
        CardParseService().parseCharacterFile(file.path),
        throwsFormatException,
      );
    });
  });
}
