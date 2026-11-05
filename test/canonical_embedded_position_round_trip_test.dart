import 'dart:io';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

void main() {
  test(
    'canonical package import normalizes all exported ST positions',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'starry-position-roundtrip-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final character = CharacterDraft.empty(
        id: 'character-position',
      ).copyWith(name: 'Position round trip');
      final book = WorldBookDraft.empty(id: 'worldbook-position').copyWith(
        entries: [
          for (final position in kWorldInfoPositions)
            WorldInfoEntryModel(
              uid: position,
              position: position,
              keys: [position],
              content: 'Lore at $position',
            ),
        ],
      );
      const codec = CardExportService();
      final file = File('${directory.path}/card.json');
      await file.writeAsString(
        codec.exportCharacterJson(character, embeddedWorldBook: book),
      );
      final first = await CanonicalCharacterPackageParseService().parse(
        file.path,
      );
      final entries = first.worldbooks.single.entries;
      expect(
        entries.map((entry) => entry.position),
        unorderedEquals(kWorldInfoPositions),
      );
      for (final entry in entries) {
        expect(entry.position, entry.entryUid);
      }
      final reopened = book.copyWith(
        entries: [
          for (final entry in entries)
            WorldInfoEntryModel.fromJson({
              'uid': entry.entryUid,
              'position': entry.position,
              'keys': entry.keys,
              'content': entry.content,
            }),
        ],
      );
      await file.writeAsString(
        codec.exportCharacterJson(character, embeddedWorldBook: reopened),
      );
      final second = await CanonicalCharacterPackageParseService().parse(
        file.path,
      );
      expect(
        second.worldbooks.single.entries.map((entry) => entry.position),
        unorderedEquals(kWorldInfoPositions),
      );
      expect(
        {
          for (final entry in second.worldbooks.single.entries)
            entry.entryUid: entry.content,
        },
        {for (final entry in entries) entry.entryUid: entry.content},
      );
    },
  );
}
