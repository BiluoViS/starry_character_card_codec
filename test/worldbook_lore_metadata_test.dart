import 'dart:convert';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

void main() {
  test('portable card excludes lore requiring a Starry eligibility check', () {
    final draft = CardParseService()
        .parseWorldBookJson(
          jsonEncode({
            'name': 'Harbor',
            'entries': [
              {
                'uid': 'public',
                'content': 'Pier opens at dawn.',
                'keys': ['pier'],
              },
              {
                'uid': 'locked',
                'content': 'Hidden entrance.',
                'keys': ['entrance'],
                'enabled': true,
                'eligibility': {
                  'required_conditions': ['visit'],
                },
              },
            ],
          }),
        )
        .draft;
    final time = DateTime.utc(2026);
    final card = CharacterDraft(
      id: 'guide',
      name: 'Guide',
      createdAt: time,
      modifiedAt: time,
    );
    final exported = const CardExportService().exportCharacterJson(
      card,
      embeddedWorldBook: draft,
    );
    expect(exported, contains('Pier opens at dawn.'));
    expect(exported, isNot(contains('Hidden entrance.')));
    expect(
      const CardExportService().exportWorldBookJson(draft),
      contains('Hidden entrance.'),
    );
  });

  test(
    'worldbook import and canonical export retain runtime qualification',
    () {
      final source = {
        'name': 'Harbor',
        'entries': [
          {
            'uid': 'curfew',
            'content': 'Harbor closes at dusk.',
            'keys': ['harbor'],
            'budget_priority': 80,
            'eligibility': {
              'required_conditions': ['visit'],
              'min_stage': 'visited',
              'speaker_scope': ['guide'],
            },
            'unit_projections': [
              {
                'asset_id': 'harbor',
                'revision': 'revision-a',
                'unit_id': 'curfew',
                'scope': 'present',
              },
            ],
          },
        ],
      };
      final parser = CardParseService();
      final draft = parser.parseWorldBookJson(jsonEncode(source)).draft;
      final restored = parser
          .parseWorldBookJson(jsonEncode(draft.toCanonicalJson()))
          .draft;
      final entry = restored.entries.single;
      expect(entry.budgetPriority, 80);
      expect(entry.eligibility!.requiredConditions, ['visit']);
      expect(entry.unitProjections.single.scope, 'present');
      expect(restored.toCanonicalJson(), draft.toCanonicalJson());
    },
  );
}
