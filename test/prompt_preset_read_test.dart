import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026);
  test(
    'historical empty preset stays empty and unknown section data survives',
    () {
      final empty = readPromptPreset(
        json: {'sections': <Object?>[]},
        id: 'preset',
        now: now,
      );
      expect(empty.preset.blocks, isEmpty);
      final result = readPromptPreset(
        json: {
          'config': {
            'sections': [
              {
                'type': 'futureKind',
                'name': 'Same',
                'order': 1,
                'content': '  content\n',
                'vendor': {'x': 1},
              },
              {
                'type': 'custom',
                'name': 'Same',
                'order': 0,
                'content': 'second',
              },
            ],
          },
        },
        id: 'preset',
        now: now,
      );
      expect(result.preset.blocks.map((block) => block.name), ['Same', 'Same']);
      expect(
        result.preset.blocks.map((block) => block.id).toSet(),
        hasLength(2),
      );
      expect(result.preset.blocks.first.content, 'second');
      final unknown = result.preset.blocks.last;
      expect(unknown.content, '  content\n');
      expect(unknown.kind, 'core:custom');
      expect(unknown.extensions['legacy_v1'], {
        'kind': 'futureKind',
        'vendor': {'x': 1},
      });
    },
  );
  test('canonical preset retains open kind, all strategies and extensions', () {
    const block = PromptBlock(
      id: 'template',
      kind: 'vendor:kind',
      name: 'Custom',
      content: 'text',
      enabled: false,
      role: 'assistant',
      placement: PromptBlockPlacement(anchor: 'absolute', depth: 4),
      activation: PromptBlockActivation(generationTriggers: ['normal']),
      priority: PromptBlockPriority(sortOrder: 2, injectionOrder: 8),
      protection: PromptBlockProtection(locked: true, forbidOverride: true),
      provenance: PromptBlockProvenance(identifier: 'vendor-id'),
      extensions: {
        'vendor': {'flag': true},
      },
    );
    final result = readPromptPreset(
      json: {
        'format': 'starry_prompt_preset',
        'version': 2,
        'blocks': [block.toJson()],
      },
      id: 'preset',
      now: now,
    );
    expect(
      result.preset.blocks.single.toJson(),
      block.copyWith(id: 'import:0').toJson(),
    );
    expect(result.warnings, isEmpty);
  });
  test(
    'historical empty content remains available for character overrides',
    () {
      final result = readPromptPreset(
        json: {
          'sections': [
            {'type': 'systemPrompt', 'name': 'System', 'content': ''},
            {'type': 'postHistoryInstructions', 'name': 'Post History'},
            {'type': 'nsfw', 'name': 'NSFW', 'content': '  explicit\n'},
          ],
        },
        id: 'preset',
        now: now,
      );
      expect(result.preset.blocks.map((block) => block.content), [
        '',
        '',
        '  explicit\n',
      ]);
    },
  );
  test(
    'invalid body and future format never become an empty or default preset',
    () {
      for (final input in <Map<String, dynamic>>[
        {},
        {
          'sections': [7],
        },
        {'format': 'starry_prompt_preset', 'version': 3, 'blocks': <Object?>[]},
        {
          'sections': [
            {'order': 'bad'},
          ],
        },
      ]) {
        expect(
          () => readPromptPreset(json: input, id: 'preset', now: now),
          throwsFormatException,
        );
      }
    },
  );
}
