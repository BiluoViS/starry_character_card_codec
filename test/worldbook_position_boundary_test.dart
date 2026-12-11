import 'package:starry_character_card_codec/src/decode/sillytavern_worldbook_dialect.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

void main() {
  const positions = [
    'before_char',
    'after_char',
    'before_author_note',
    'after_author_note',
    'at_depth',
    'before_example',
    'after_example',
    'outlet',
  ];
  for (var code = 0; code < positions.length; code++) {
    test('external ST code $code normalizes before canonical reading', () {
      final entry = translateWorldBookEntryDialect({
        'uid': 'x',
        'position': code,
      });
      expect(WorldInfoEntryModel.fromJson(entry).position, positions[code]);
    });
  }
  const aliases = {
    'before': 'before_char',
    'beforechardefs': 'before_char',
    'after': 'after_char',
    'afterchardefs': 'after_char',
    'antop': 'before_author_note',
    'anbottom': 'after_author_note',
    'atdepth': 'at_depth',
    'emtop': 'before_example',
    'embottom': 'after_example',
    '  AFTER_CHAR ': 'after_char',
    '\tAntop\n': 'before_author_note',
  };
  for (final entry in aliases.entries) {
    test('external alias ${entry.key} normalizes at the boundary', () {
      expect(normalizeExternalWorldInfoPosition(entry.key), entry.value);
    });
  }
  for (final value in <Object>[-1, 8, 2.0, true, 'missing', <Object>[]]) {
    test('invalid external position $value is rejected', () {
      expect(
        () => normalizeExternalWorldInfoPosition(value),
        throwsA(isA<InvalidWorldInfoPositionException>()),
      );
    });
  }
}
