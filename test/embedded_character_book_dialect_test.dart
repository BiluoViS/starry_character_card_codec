// Outbound shape of an embedded `character_book`.
//
// The decode side already normalizes SillyTavern/Risu cards into the canonical
// world-book shape; this pins the reverse direction the export boundary now
// takes: `exportCharacterJson` must embed the book as the dialect external
// tools read (object-map `entries`, camelCase keys), and the codec's own
// parser must then re-decode it to the same world book.
import 'dart:convert';
import 'dart:io';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_character_card_codec/src/decode/sillytavern_worldbook_dialect.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:starry_prompt_compiler/starry_prompt_compiler.dart';
import 'package:test/test.dart';
import 'package:uuid/data.dart';
import 'package:uuid/rng.dart';
import 'package:uuid/uuid.dart';

Uuid _seededUuid(int seed) =>
    Uuid(goptions: GlobalOptions(MathRNG(seed: seed)));

final Clock _frozenClock = FrozenClock(DateTime.utc(2024, 1, 1));

CharacterDraft _cardDraft() {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return CharacterDraft(
    id: 'char-dialect',
    name: 'Dialect Export',
    description: 'card used to pin the embedded book dialect shape.',
    createdAt: ts,
    modifiedAt: ts,
  );
}

/// An entry exercising every field the dialect translator understands.
WorldInfoEntryModel _richEntry() {
  return WorldInfoEntryModel(
    uid: 'a-entry',
    comment: 'rich entry',
    content: 'rich body',
    keys: const <String>['sunset', '日落'],
    secondaryKeys: const <String>['dusk'],
    enabled: false,
    position: 'after_char',
    insertionOrder: -40,
    probability: 75,
    useProbability: false,
    selectiveLogic: 3,
    caseSensitive: true,
    matchWholeWords: true,
    constant: true,
    selective: true,
    group: 'lore',
    groupWeight: 42,
    groupOverride: 100,
    useGroup: true,
    useGroupScoring: true,
    preventRecursion: true,
    excludeRecursion: true,
    delayUntilRecursion: true,
    automationId: 'auto-x',
    addMemo: true,
    scanDepth: 7,
    characterFilter: const <String, dynamic>{
      'character': <String>['alice'],
    },
    extensions: const <String, dynamic>{
      'budgetPolicy': <String, dynamic>{'tier': 'high'},
      'activationPolicy': <String, dynamic>{'delayLevel': 3},
      'targetingPolicy': <String, dynamic>{
        'scanSources': <String>['history', 'scenario'],
      },
      'ignoreBudget': true,
      'outletName': 'sidebar',
    },
  );
}

WorldBookDraft _book() {
  final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return WorldBookDraft(
    id: 'wb-dialect',
    name: 'Embedded Lore',
    description: 'book attached to the card',
    scanDepth: 8,
    tokenBudget: 2048,
    recursiveScanning: true,
    maxRecursionDepth: 5,
    allowEntryCascade: false,
    tags: const <String>['lore'],
    creatorNotes: 'authored by test',
    entries: <WorldInfoEntryModel>[
      _richEntry(),
      WorldInfoEntryModel(
        uid: 'intro-a',
        comment: 'implicit level entry',
        content: 'intro body',
        keys: const <String>['intro'],
        delayUntilRecursion: true,
      ),
    ],
    createdAt: ts,
    modifiedAt: ts,
  );
}

void main() {
  const service = CardExportService();

  /// Exports a one-entry embedded book and returns that entry's dialect map.
  ///
  /// This is the direct outbound surface: `exportCharacterJson` runs the
  /// canonical -> SillyTavern dialect conversion on the embedded book, so the
  /// returned map is exactly what an external ST client reads.
  Map<String, dynamic> exportSingleEntry(WorldInfoEntryModel entry) {
    final ts = DateTime.utc(2026, 1, 2, 3, 4, 5);
    final book = WorldBookDraft(
      id: 'wb-positions',
      name: 'Positions',
      description: 'pin outbound ST position codes.',
      scanDepth: 8,
      tokenBudget: 2048,
      recursiveScanning: true,
      maxRecursionDepth: 5,
      allowEntryCascade: false,
      tags: const <String>['lore'],
      creatorNotes: '',
      entries: <WorldInfoEntryModel>[entry],
      createdAt: ts,
      modifiedAt: ts,
    );
    final card =
        jsonDecode(
              service.exportCharacterJson(
                _cardDraft(),
                embeddedWorldBook: book,
              ),
            )
            as Map<String, dynamic>;
    final bookMap =
        (card['data'] as Map<String, dynamic>)['character_book']
            as Map<String, dynamic>;
    final entries = bookMap['entries'] as Map<String, dynamic>;
    return entries.values.single as Map<String, dynamic>;
  }

  test('embedded map export refuses to overwrite a colliding numeric UID', () {
    final book = _book().copyWith(
      entries: [
        WorldInfoEntryModel.fromJson({'uid': 5, 'content': 'first'}),
        WorldInfoEntryModel.fromJson({'uid': 5.0, 'content': 'second'}),
      ],
    );
    expect(
      () => service.exportCharacterJson(_cardDraft(), embeddedWorldBook: book),
      throwsA(isA<SillyTavernExportException>()),
    );
  });

  test('embedded character_book emits the dialect object-map shape', () {
    final card =
        jsonDecode(
              service.exportCharacterJson(
                _cardDraft(),
                embeddedWorldBook: _book(),
              ),
            )
            as Map<String, dynamic>;
    final book =
        (card['data'] as Map<String, dynamic>)['character_book']
            as Map<String, dynamic>;

    // entries is an object map keyed by stringified uid, not a list.
    expect(book['entries'], isA<Map<String, dynamic>>());
    expect((book['entries'] as Map<String, dynamic>).keys.toList(), <String>[
      'a-entry',
      'intro-a',
    ]);

    final entry =
        (book['entries'] as Map<String, dynamic>)['a-entry']
            as Map<String, dynamic>;

    // Renamed key lists.
    expect(entry['key'], <String>['sunset', '日落']);
    expect(entry['keysecondary'], <String>['dusk']);
    expect(entry.containsKey('keys'), isFalse);
    expect(entry.containsKey('secondary_keys'), isFalse);

    // disable is the negation of enabled.
    expect(entry['disable'], isTrue);
    expect(entry.containsKey('enabled'), isFalse);

    // order is the sign-flipped injection priority, not the display order.
    expect(entry['order'], 40);
    expect(entry.containsKey('insertion_order'), isFalse);

    // position is a numeric code, not a string.
    expect(entry['position'], 1);
    expect(entry['position'], isA<int>());

    // Advanced fields are lifted back to top-level camelCase dialect fields.
    expect(entry['selectiveLogic'], 3);
    expect(entry['caseSensitive'], isTrue);
    expect(entry['matchWholeWords'], isTrue);
    expect(entry['constant'], isTrue);
    expect(entry['selective'], isTrue);
    expect(entry['group'], 'lore');
    expect(entry['groupWeight'], 42);
    expect(entry['groupOverride'], 100);
    expect(entry['useGroup'], isTrue);
    expect(entry['useGroupScoring'], isTrue);
    expect(entry['preventRecursion'], isTrue);
    expect(entry['excludeRecursion'], isTrue);
    expect(entry['automationId'], 'auto-x');
    expect(entry['addMemo'], isTrue);
    expect(entry['scanDepth'], 7);
    expect(entry['characterFilter'], <String, dynamic>{
      'character': <String>['alice'],
    });

    // The recursion gate carries its explicit level as a number.
    expect(entry['delayUntilRecursion'], 3);

    // Targeting / budget / policy fields are top-level dialect keys.
    expect(entry['weight'], 101);
    expect(entry['matchScenario'], isTrue);
    expect(entry['matchPersonaDescription'], isFalse);
    expect(entry['ignoreBudget'], isTrue);
    expect(entry['outletName'], 'sidebar');

    // The level-1 implicit entry writes `true`, not a number.
    final intro =
        (book['entries'] as Map<String, dynamic>)['intro-a']
            as Map<String, dynamic>;
    expect(intro['delayUntilRecursion'], isTrue);
  });

  test(
    'export -> codec decode round trip keeps the world book equivalent',
    () async {
      final book = _book();
      final cardJson = service.exportCharacterJson(
        _cardDraft(),
        embeddedWorldBook: book,
      );

      final dir = await Directory.systemTemp.createTemp('embedded_dialect_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final path = '${dir.path}/card.json';
      await File(path).writeAsString(cardJson);
      final parsed = await CardParseService(
        uuid: _seededUuid(4242),
        clock: _frozenClock,
      ).parseCharacterFile(path);

      expect(parsed.embeddedWorldBook, isNotNull);
      final decoded = parsed.embeddedWorldBook!;

      // Book-level fields survive the dialect round trip.
      expect(decoded.name, 'Embedded Lore');
      expect(decoded.description, 'book attached to the card');
      expect(decoded.scanDepth, 8);
      expect(decoded.tokenBudget, 2048);
      expect(decoded.recursiveScanning, isTrue);
      expect(decoded.maxRecursionDepth, 5);
      expect(decoded.allowEntryCascade, isFalse);
      expect(decoded.tags, <String>['lore']);
      expect(decoded.creatorNotes, 'authored by test');

      expect(decoded.entries, hasLength(2));
      final byUid = <String, WorldInfoEntryModel>{
        for (final entry in decoded.entries) entry.uid: entry,
      };

      final rich = byUid['a-entry']!;
      expect(rich.keys, <String>['sunset', '日落']);
      expect(rich.secondaryKeys, <String>['dusk']);
      expect(rich.content, 'rich body');
      expect(rich.comment, 'rich entry');
      expect(rich.enabled, isFalse);
      expect(rich.position, 'after_char');
      expect(rich.insertionOrder, -40);
      expect(rich.probability, 75);
      expect(rich.useProbability, isFalse);
      expect(rich.selectiveLogic, 3);
      expect(rich.caseSensitive, isTrue);
      expect(rich.matchWholeWords, isTrue);
      expect(rich.constant, isTrue);
      expect(rich.selective, isTrue);
      expect(rich.group, 'lore');
      expect(rich.groupWeight, 42);
      expect(rich.groupOverride, 100);
      expect(rich.useGroup, isTrue);
      expect(rich.useGroupScoring, isTrue);
      expect(rich.preventRecursion, isTrue);
      expect(rich.excludeRecursion, isTrue);
      expect(rich.delayUntilRecursion, isTrue);
      expect(rich.automationId, 'auto-x');
      expect(rich.addMemo, isTrue);
      expect(rich.scanDepth, 7);
      expect(rich.characterFilter, <String, dynamic>{
        'character': <String>['alice'],
      });

      final extensions = rich.extensions;
      expect(
        (extensions['budgetPolicy'] as Map<String, dynamic>)['tier'],
        'high',
      );
      expect(
        (extensions['activationPolicy'] as Map<String, dynamic>)['delayLevel'],
        3,
      );
      expect(
        (extensions['targetingPolicy'] as Map<String, dynamic>)['scanSources'],
        <String>['history', 'scenario'],
      );
      expect(extensions['ignoreBudget'], isTrue);
      expect(extensions['outletName'], 'sidebar');
      expect(extensions.containsKey('st_extra'), isFalse);

      // The implicit-level entry: gate true, no explicit level.
      final intro = byUid['intro-a']!;
      expect(intro.keys, <String>['intro']);
      expect(intro.delayUntilRecursion, isTrue);
      expect(intro.extensions.containsKey('activationPolicy'), isFalse);
    },
  );

  test('stand-alone world book export stays canonical', () {
    // The dialect conversion only touches the embedded card path; the
    // stand-alone world-book JSON keeps publishing the canonical contract.
    final book = _book();
    final decoded =
        jsonDecode(service.exportWorldBookJson(book)) as Map<String, dynamic>;
    expect(decoded, equals(book.toCanonicalJson()));
    expect(decoded['entries'], isA<List<dynamic>>());
  });

  group('outbound worldbook export emits official ST position codes', () {
    test(
      'each canonical position maps to its official world_info_position code',
      () {
        // Source: SillyTavern `public/scripts/world-info.js` world_info_position
        // enum (release branch, commit 37943ea4). The exporter must emit these
        // exact numbers, not the legacy 0..3 subset.
        const official = <String, int>{
          'before_char': 0,
          'after_char': 1,
          'before_author_note': 2, // ANTop
          'after_author_note': 3, // ANBottom
          'at_depth': 4, // atDepth
          'before_example': 5, // EMTop
          'after_example': 6, // EMBottom
          'outlet': 7,
        };

        official.forEach((position, code) {
          final entry = exportSingleEntry(
            WorldInfoEntryModel(
              uid: 'p-$code',
              content: 'body',
              keys: <String>['k'],
              position: position,
            ),
          );
          expect(
            entry['position'],
            code,
            reason: '$position must emit official ST code $code',
          );
          expect(entry['position'], isA<int>());
        });
      },
    );

    test(
      'an unrecognized position string throws SillyTavernExportException',
      () {
        // A position the domain model carried but that has no ST numeric code
        // must fail the export loudly rather than silently collapsing to code 0.
        expect(
          () => exportSingleEntry(
            WorldInfoEntryModel(
              uid: 'p-bad',
              content: 'body',
              keys: <String>['k'],
              position: 'not_a_real_st_position',
            ),
          ),
          throwsA(isA<SillyTavernExportException>()),
        );
      },
    );
  });

  group('outletName export precedence', () {
    test('extensions.outletName wins over top-level outlet_name', () {
      // The inbound decoder hoists the ST-native `outletName` into extensions;
      // the exporter writes it back out of extensions, over the domain's
      // top-level `outlet_name` projection, so a round trip preserves the value
      // SillyTavern actually authored instead of the empty domain projection.
      final entry = exportSingleEntry(
        WorldInfoEntryModel(
          uid: 'o-1',
          content: 'body',
          keys: <String>['k'],
          position: 'outlet',
          outletName: 'from-domain',
          extensions: const <String, dynamic>{'outletName': 'from-extensions'},
        ),
      );
      expect(entry['outletName'], 'from-extensions');
    });

    test('top-level outlet_name is used when extensions carries none', () {
      // With no hoisted runtime copy, the domain projection is the value.
      final entry = exportSingleEntry(
        WorldInfoEntryModel(
          uid: 'o-2',
          content: 'body',
          keys: <String>['k'],
          position: 'outlet',
          outletName: 'from-domain',
        ),
      );
      expect(entry['outletName'], 'from-domain');
    });
  });
}
