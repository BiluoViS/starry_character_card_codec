import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

void main() {
  test('both character readers retain the embedded book diagnostic', () async {
    final directory = await Directory.systemTemp.createTemp('card-warnings-');
    addTearDown(() => directory.delete(recursive: true));
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'spec': 'chara_card_v3',
          'data': {
            'name': 'Diagnostics',
            'character_book': {
              'entries': {
                'intro': {
                  'key': ['intro'],
                  'content': 'Still importable',
                  'delayUntilRecursion': 'unreadable',
                },
              },
            },
          },
        }),
      ),
    );
    final file = File('${directory.path}/card.json');
    await file.writeAsBytes(bytes);
    final draft = await CardParseService().parseCharacterFile(file.path);
    final canonical = CanonicalCharacterPackageParseService().parseBytes(
      bytes,
      originalFilename: 'card.json',
    );
    expect(draft.warnings, hasLength(1));
    expect(canonical.warnings, draft.warnings);
    expect(canonical.warnings.single, contains('delayUntilRecursion'));
    expect(draft.embeddedWorldBook!.entries.single.content, 'Still importable');
    expect(
      canonical.worldbooks.single.entries.single.content,
      'Still importable',
    );
    expect(
      canonical.worldbooks.single.entries.single.delayUntilRecursion,
      isFalse,
    );
    expect(() => canonical.warnings.add('changed'), throwsUnsupportedError);
  });
}
