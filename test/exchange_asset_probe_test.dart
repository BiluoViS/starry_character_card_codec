import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:starry_character_card_codec/src/decode/bounded_exchange_input.dart'
    show ExchangeArchive, boundedExchangeJson;
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

Uint8List _json(Object? value) => utf8.encode(jsonEncode(value));
const _role = {
  'spec': 'chara_card_v3',
  'data': {'name': 'Demo'},
};
Uint8List _zip(Map<String, Uint8List> members) {
  final archive = Archive();
  for (final e in members.entries) {
    archive.addFile(ArchiveFile.bytes(e.key, e.value));
  }
  return encodeZipArchive(archive);
}

void main() {
  test(
    'repetitive export round trips but excessive external compression fails',
    () {
      final data = Uint8List(1100000)..[42] = 13;
      final archive = Archive()..addFile(ArchiveFile.bytes('sample.bin', data));
      final external = ZipEncoder().encodeBytes(archive);
      expect(() => ExchangeArchive.open(external), throwsFormatException);
      final safe = ExchangeArchive.open(encodeZipArchive(archive));
      expect(safe.files['sample.bin']!.content, orderedEquals(data));
    },
  );
  test(
    'separately valid NFC and NFD filenames cannot name two distinct members',
    () {
      final data = utf8.encode('An ordinary note');
      expect(
        ExchangeArchive.open(_zip({'café.txt': data})).files,
        contains('café.txt'),
      );
      expect(
        ExchangeArchive.open(_zip({'cafe\u0301.txt': data})).files,
        contains('cafe\u0301.txt'),
      );
      expect(
        () => ExchangeArchive.open(
          _zip({'café.txt': data, 'cafe\u0301.txt': data}),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'weak standalone PNG and untyped JSON stop at limited local metadata',
    () async {
      final pixels = img.Image(width: 300, height: 230, numChannels: 3);
      final png = img.encodePng(pixels, level: 0);
      expect(png.length, greaterThan(100000));
      Future<(bool, int)> preflight(Uint8List b) async {
        var total = 0;
        final yes = await mayContainExchangeAsset(b.length, (a, z) async {
          total += z - a;
          return Uint8List.sublistView(b, a, z);
        });
        return (yes, total);
      }

      final noImage = await preflight(png);
      expect(noImage.$1, isFalse);
      expect(noImage.$2, lessThan(1024));
      final note = _json({'note': 'x' * 180000});
      final noJson = await preflight(note);
      expect(noJson.$1, isFalse);
      expect(noJson.$2, lessThan(66000));
      pixels.textData = {'chara': base64Encode(_json(_role))};
      expect((await preflight(img.encodePng(pixels, level: 0))).$1, isTrue);
      expect((await preflight(_zip({'card.json': _json(_role)}))).$1, isTrue);
      expect(
        (await preflight(_zip({'SKILL.md': utf8.encode('Not a package')}))).$1,
        isFalse,
      );
    },
  );
  test(
    'only typed external cards and recognizable standalone books are suggested',
    () {
      for (final spec in ['chara_card_v2', 'chara_card_v3']) {
        expect(probeExchangeAsset(_json({..._role, 'spec': spec})), (
          kind: ExchangeAssetKind.character,
          container: ExchangeContainer.characterJson,
        ));
      }
      final entry = {
        'content': 'An example',
        'keys': ['town'],
      };
      for (final entries in [
        [entry],
        {'0': entry},
      ]) {
        expect(probeExchangeAsset(_json({'entries': entries})), (
          kind: ExchangeAssetKind.worldbook,
          container: ExchangeContainer.worldbookJson,
        ));
      }
      for (final value in [
        {'name': 'Likely not a character'},
        {
          'entries': [
            {'note': 'ordinary'},
          ],
        },
        <String, Object?>{},
        {'entries': <Object?>[]},
      ]) {
        expect(probeExchangeAsset(_json(value)), isNull);
      }
      expect(probeExchangeAsset(utf8.encode('# SKILL.md\nExample')), isNull);
    },
  );
  test(
    'a generic archive and standalone skill folder do not prompt; CharX does',
    () {
      expect(
        probeExchangeAsset(_zip({'SKILL.md': utf8.encode('# Example')})),
        isNull,
      );
      expect(
        probeExchangeAsset(
          _zip({
            'card.json': _json({'note': 'ordinary'}),
          }),
        ),
        isNull,
      );
      expect(probeExchangeAsset(_zip({'card.json': _json(_role)})), (
        kind: ExchangeAssetKind.character,
        container: ExchangeContainer.charx,
      ));
    },
  );
  test(
    'unknown native version and ambiguous positive identities are refused',
    () {
      expect(
        () => probeExchangeAsset(
          _zip({
            'manifest.json': _json({
              'package_type': 'starry_skill',
              'package_version': 99,
            }),
          }),
        ),
        throwsFormatException,
      );
      expect(
        () => probeExchangeAsset(
          _json({
            ..._role,
            'entries': [
              {'content': 'a', 'keys': <String>[]},
            ],
          }),
        ),
        throwsFormatException,
      );
    },
  );
  test('normal JSON boundaries use actual UTF-8 and structural limits', () {
    const limits = ExchangeLimits(maxStringBytes: 4, maxDepth: 2, maxNodes: 4);
    expect(boundedExchangeJson(_json({'x': '猫'}), limits: limits), {'x': '猫'});
    expect(
      () => boundedExchangeJson(_json({'x': '猫猫'}), limits: limits),
      throwsFormatException,
    );
    expect(
      () => boundedExchangeJson(
        _json([
          [
            [1],
          ],
        ]),
        limits: limits,
      ),
      throwsFormatException,
    );
    expect(
      () => boundedExchangeJson(_json([1, 2, 3, 4]), limits: limits),
      throwsFormatException,
    );
  });
  test(
    'nested imports share depth, member and byte budgets; blobs do not expand implicitly',
    () {
      final leaf = _zip({'note.txt': utf8.encode('hello')});
      final inner = _zip({'leaf.zip': leaf});
      final outer = _zip({'inner.zip': inner});
      final level1 = ExchangeArchive.open(outer);
      final level2 = level1.openNested('inner.zip');
      expect(identical(level2, level1.openNested('inner.zip')), isTrue);
      expect(() => level2.openNested('leaf.zip'), throwsFormatException);
      expect(
        () => ExchangeArchive.open(
          outer,
          limits: const ExchangeLimits(maxEntries: 1),
        ).openNested('inner.zip'),
        throwsFormatException,
      );
      expect(
        () => ExchangeArchive.open(
          outer,
          limits: ExchangeLimits(maxExpandedBytes: inner.length),
        ).openNested('inner.zip'),
        throwsFormatException,
      );
    },
  );
}
