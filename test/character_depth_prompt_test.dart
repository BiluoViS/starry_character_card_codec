import 'dart:convert';
import 'dart:io';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

void main() {
  late File file;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('depth_prompt_');
    addTearDown(() => dir.delete(recursive: true));
    file = File('${dir.path}/card.json');
  });

  const body = '\n  中文 {{char}}\n    second line  \n';
  const defaults = {'text': body, 'depth': 4, 'role': 'system'};
  const custom = {'text': body, 'depth': 2, 'role': 'assistant'};
  final cases = <(String, Object?, Object?, Map<String, Object>?)>[
    (
      'SillyTavern extension object with precedence',
      {'prompt': body, 'depth': 2, 'role': 'assistant'},
      {'text': 'different local prompt'},
      custom,
    ),
    (
      'Starry object with compatible depth and role spellings',
      null,
      {'text': body, 'depth': '2', 'role': ' Assistant '},
      custom,
    ),
    ('legacy string keeps the entire body', null, body, defaults),
    ('extension object uses defaults', {'prompt': body}, null, defaults),
    ('blank object does not fall through', {'prompt': '  \n'}, body, null),
    ('blank legacy string is absent', null, '  \n\t', null),
    ('missing prompt is absent', null, null, null),
    ('malformed value is not prompt text', null, [body], null),
    ('malformed object body is not prompt text', {'prompt': true}, null, null),
  ];

  for (final (name, extension, local, expected) in cases) {
    test('draft and canonical cards agree: $name', () async {
      await file.writeAsString(
        jsonEncode({
          'spec': 'chara_card_v3',
          'spec_version': '3.0',
          'data': {
            'name': 'Aria',
            if (local != null) 'depth_prompt': local,
            if (extension != null) 'extensions': {'depth_prompt': extension},
          },
        }),
      );
      final draftParser = CardParseService();
      final canonicalParser = CanonicalCharacterPackageParseService();
      final draft = (await draftParser.parseCharacterFile(file.path)).draft;
      final canonical = await canonicalParser.parse(file.path);
      expect(draft.depthPrompt?.toJson(), expected);
      expect(canonical.character.depthPrompt?.toJson(), expected);

      await file.writeAsString(
        const CardExportService().exportCharacterJson(draft),
      );
      final draftRoundTrip = await draftParser.parseCharacterFile(file.path);
      final canonicalRoundTrip = await canonicalParser.parse(file.path);
      expect(draftRoundTrip.draft.depthPrompt?.toJson(), expected);
      expect(canonicalRoundTrip.character.depthPrompt?.toJson(), expected);
    });
  }
}
