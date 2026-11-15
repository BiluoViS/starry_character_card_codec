import 'dart:convert';
import 'dart:typed_data';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

void main() {
  test('CC creator is retained as署名 without inventing a Starry user id', () {
    final parsed = CanonicalCharacterPackageParseService().parseBytes(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'spec': 'chara_card_v2',
            'spec_version': '2.0',
            'data': {
              'name': 'Character',
              'creator': '原作者',
              'description': 'Description',
            },
          }),
        ),
      ),
      originalFilename: 'character.json',
    );
    expect(parsed.normalizedAuthorshipJson['creator_name'], '原作者');
    expect(parsed.authorship, isNull);
  });
}
