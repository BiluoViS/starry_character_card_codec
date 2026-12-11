import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

void main() {
  PromptBlock read(Map<String, dynamic> json) => readLegacyPromptBlock(
    json: json,
    id: 'block-9',
    promptProfileId: 'profile-9',
  ).block;

  Map<String, dynamic> historical() => {
    'kind': 'authorNote',
    'name': 'Author note',
    'enabled': false,
    'content': '  stay in character\n',
    'role': 'system',
    'placementPolicy': {
      'anchor': 'absolute',
      'injectionPosition': 1,
      'depth': 4,
    },
    'activationPolicy': {
      'generationTriggers': ['normal', 'continue'],
    },
    'priorityPolicy': {'sortOrder': 7, 'injectionOrder': 3},
    'protectionPolicy': {'locked': true, 'forbidOverride': true},
    'provenance': {
      'source': 'imported',
      'identifier': 'author-note',
      'extension': true,
    },
  };

  test('all fifteen historical kinds retain their canonical meaning', () {
    const kinds = [
      'systemPrompt',
      'persona',
      'characterDescription',
      'characterPersonality',
      'characterScenario',
      'exampleMessages',
      'worldInfo',
      'worldInfoAfter',
      'authorNote',
      'postHistoryInstructions',
      'nsfw',
      'chatHistory',
      'enhanceDefinitions',
      'marker',
      'custom',
    ];
    for (final kind in kinds) {
      final block = read({'kind': kind});
      expect(block.kind, 'core:$kind');
      expect(block.isCoreKind, isTrue);
      expect(block.kindName, kind);
      expect(block.isMarker, kind == 'marker');
    }
  });

  test('unknown bare kind is custom and preserves the original kind', () {
    final block = read({'kind': 'somethingNobodyDefined'});
    expect(block.kind, 'core:custom');
    expect(block.extensions['legacy_v1'], {'kind': 'somethingNobodyDefined'});
    expect(read({'kind': 'vendorx:thing'}).kind, 'vendorx:thing');
    expect(read({'kind': '  '}).kind, 'core:custom');
  });

  test('placement inputs survive without resolving an insertion position', () {
    for (final anchor in [
      'relative',
      'absolute',
      'history',
      'authorNote',
      '  AuthorNote  ',
      'MyOutlet',
      'chat_history',
    ]) {
      final block = read({
        'placementPolicy': {
          'anchor': anchor,
          'injectionPosition': -1,
          'depth': 4,
        },
        'priorityPolicy': {'sortOrder': 7, 'injectionOrder': 42},
      });
      expect(block.placement.anchor, anchor);
      expect(block.placement.injectionPosition, -1);
      expect(block.placement.depth, 4);
      expect(block.priority.sortOrder, 7);
      expect(block.priority.injectionOrder, 42);
      expect(block.placement.toJson().containsKey('injectionOrder'), isFalse);
    }
  });

  test('absent placement and order do not fabricate policy inputs', () {
    final block = read({});
    expect(block.placement.anchor, isNull);
    expect(block.placement.injectionPosition, isNull);
    expect(block.placement.depth, isNull);
    expect(block.priority.injectionOrder, isNull);
    expect(block.priority.sortOrder, 0);
    expect(block.extensions, isEmpty);
  });

  test('absolute depth fixture retains its supplied input shape', () {
    final block = read({
      'placementPolicy': {'anchor': 'absolute', 'depth': 1},
    });
    expect(block.placement.anchor, 'absolute');
    expect(block.placement.depth, 1);
    expect(block.placement.injectionPosition, isNull);
  });

  test('all policy fields and verbatim body survive canonical rewriting', () {
    final block = read(historical());
    expect(block.id, 'block-9');
    expect(block.promptProfileId, 'profile-9');
    expect(block.kind, 'core:authorNote');
    expect(block.name, 'Author note');
    expect(block.enabled, isFalse);
    expect(block.content, '  stay in character\n');
    expect(block.role, 'system');
    expect(block.placement.anchor, 'absolute');
    expect(block.placement.injectionPosition, 1);
    expect(block.placement.depth, 4);
    expect(block.activation.generationTriggers, ['normal', 'continue']);
    expect(block.priority.sortOrder, 7);
    expect(block.priority.injectionOrder, 3);
    expect(block.protection.locked, isTrue);
    expect(block.protection.forbidOverride, isTrue);
    expect(block.provenance.source, 'imported');
    expect(block.provenance.identifier, 'author-note');
    expect(block.provenance.extension, isTrue);
    expect(block.toJson()['schemaVersion'], 2);
    expect(PromptBlock.fromJson(block.toJson()).toJson(), block.toJson());
    for (final key in [
      'placementPolicy',
      'activationPolicy',
      'priorityPolicy',
      'protectionPolicy',
      'isMarker',
    ]) {
      expect(block.toJson().containsKey(key), isFalse);
    }
  });

  test('historical aliases retain depth triggers order and override', () {
    final block = read({
      'placementPolicy': {'injectionDepth': 9},
      'activationPolicy': {
        'injectionTrigger': [' chat ', '', 'continue'],
      },
      'priorityPolicy': {'order': '7', 'injectionOrder': 3.0},
      'protectionPolicy': {'forbid_overrides': true},
    });
    expect(block.placement.depth, 9);
    expect(block.activation.generationTriggers, ['chat', 'continue']);
    expect(block.priority.sortOrder, 7);
    expect(block.priority.injectionOrder, 3);
    expect(block.protection.forbidOverride, isTrue);
  });

  test(
    'unknown top-level and policy data survives current JSON round trip',
    () {
      final input = historical()
        ..['someForkOnlyField'] = {'nested': 1}
        ..['anotherOddity'] = 'kept';
      (input['placementPolicy'] as Map)['vendor'] = {'outlet': true};
      final block = read(input);
      expect(block.extensions['legacy_v1'], {
        'someForkOnlyField': {'nested': 1},
        'anotherOddity': 'kept',
        'placementPolicy': {
          'vendor': {'outlet': true},
        },
      });
      expect(PromptBlock.fromJson(block.toJson()).extensions, block.extensions);
      expect(read(historical()).extensions, isEmpty);
    },
  );

  test('stale marker mirror is discarded and kind remains authoritative', () {
    final block = read({'kind': 'custom', 'isMarker': true});
    expect(block.isMarker, isFalse);
    expect(block.extensions, isEmpty);
    expect(block.toJson().containsKey('isMarker'), isFalse);
  });

  test('conflicting placement mirror is diagnosed and retained as input', () {
    final result = readLegacyPromptBlock(
      json: {
        'placementPolicy': {'injectionOrder': 99},
        'priorityPolicy': {'injectionOrder': 3},
      },
      id: 'block',
    );
    expect(result.block.priority.injectionOrder, 3);
    expect(result.warnings, ['legacy_placement_order_conflict']);
    expect(result.block.extensions['legacy_v1'], {
      'placementPolicy': {'injectionOrder': 99},
    });
    expect(
      PromptBlock.fromJson(
        result.block.toJson(),
      ).extensions['migration_warnings'],
      result.warnings,
    );
  });

  test('malformed policies and nonintegral inputs fail before rewriting', () {
    for (final input in <Map<String, dynamic>>[
      {'placementPolicy': 7},
      {
        'priorityPolicy': {'injectionOrder': 1.5},
      },
      {
        'placementPolicy': {'depth': 'bad'},
      },
      {
        'activationPolicy': {'generationTriggers': 'chat'},
      },
    ]) {
      expect(() => read(input), throwsFormatException);
    }
  });
}
