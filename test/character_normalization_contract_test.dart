import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:test/test.dart';

void main() {
  test(
    'independent and embedded book readers preserve whole-number doubles',
    () async {
      final book = {
        'name': 'book',
        'scan_depth': 8.0,
        'token_budget': 512.0,
        'max_recursion_depth': 8.0,
        'entries': [
          {'uid': 'first', 'insertion_order': 10, 'content': 'first'},
          {'uid': 'second', 'insertion_order': 0, 'content': 'second'},
        ],
      };
      final parsed = CardParseService().parseWorldBookJson(jsonEncode(book));
      expect(parsed.draft.scanDepth, 8);
      expect(parsed.draft.tokenBudget, 512);
      expect(parsed.draft.maxRecursionDepth, 8);
      expect(parsed.draft.entries.last.insertionOrder, 0);
      final bytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'data': {'name': 'character', 'character_book': book},
          }),
        ),
      );
      final canonical = CanonicalCharacterPackageParseService().parseBytes(
        bytes,
        originalFilename: 'character.json',
      );
      final asset = canonical.worldbooks.single;
      expect(asset.scanDepth, 8);
      expect(asset.tokenBudget, 512);
      expect(asset.maxRecursionDepth, 8);
      expect(asset.entries.last.insertionOrder, 0);
      final directory = await Directory.systemTemp.createTemp('starry-double-');
      try {
        final file = File('${directory.path}/character.json');
        await file.writeAsBytes(bytes);
        final draft = await CardParseService().parseCharacterFile(file.path);
        expect(draft.embeddedWorldBook!.scanDepth, 8);
        expect(draft.embeddedWorldBook!.tokenBudget, 512);
        expect(draft.embeddedWorldBook!.maxRecursionDepth, 8);
        expect(draft.embeddedWorldBook!.entries.last.insertionOrder, 0);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'both file readers preserve whitespace and authoritative empty data fields',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'char_name': 'root name',
            'char_persona': 'root description',
            'example_dialogue': '  root example\n',
            'data': {
              'name': '',
              'description': '',
              'first_mes': '  greeting\n',
              'personality': '\tcurious  ',
              'alternate_greetings': ['  alternate\n', ''],
              'character_book': {
                'name': '  book  ',
                'entries': [
                  {
                    'uid': 'x',
                    'position': 4,
                    'content': '  lore\n',
                    'order': 120,
                    'key': ['place'],
                  },
                ],
              },
            },
          }),
        ),
      );
      final directory = await Directory.systemTemp.createTemp(
        'starry-normalization-',
      );
      try {
        final path = '${directory.path}/character.json';
        await File(path).writeAsBytes(bytes);
        final draft = await CardParseService().parseCharacterFile(path);
        final canonical = CanonicalCharacterPackageParseService().parseBytes(
          bytes,
          originalFilename: 'character.json',
        );
        expect(canonical.character.name, '');
        expect(canonical.character.description, '');
        expect(canonical.character.firstMessage, '  greeting\n');
        expect(canonical.character.personality, '\tcurious  ');
        expect(draft.draft.name, canonical.character.name);
        expect(draft.draft.description, canonical.character.description);
        expect(draft.draft.firstMessage, canonical.character.firstMessage);
        expect(
          draft.draft.alternateGreetings,
          canonical.character.alternateGreetings,
        );
        final entry = canonical.worldbooks.single.entries.single;
        final model = draft.embeddedWorldBook!.entries.single;
        expect(entry.content, model.content);
        expect(entry.insertionOrder, -120);
        expect(model.insertionOrder, entry.insertionOrder);
        expect(model.position, entry.position);
        expect(draft.warnings, canonical.warnings);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
