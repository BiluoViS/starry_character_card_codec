import 'decode_utils.dart';
import 'sillytavern_worldbook_dialect.dart';

/// File-only character normalization. A present data field, including empty
/// text, wins over top-level V1 fields. Authored whitespace is preserved.
Map<String, dynamic> normalizeExternalCharacter(
  Map<String, dynamic> root, {
  required List<String> warnings,
  bool includeEmbeddedWorldbook = true,
}) {
  final source = mapOrNull(root['data']) ?? root;
  Object? aliased(String key) {
    final alias = kV1CharacterFieldAliases[key];
    return source[key] ??
        (alias == null ? null : source[alias]) ??
        root[key] ??
        (alias == null ? null : root[alias]);
  }

  String text(String key) => (source[key] ?? '').toString();
  List<String> strings(String key) => (source[key] as List? ?? const [])
      .map((item) => item.toString())
      .toList();
  final extensions =
      mapOrNull(source['extensions']) ?? const <String, dynamic>{};
  final embedded = includeEmbeddedWorldbook
      ? mapOrNull(source['character_book'])
      : null;
  return {
    'spec': 'chara_card_v3',
    'spec_version': '3.0',
    'data': <String, dynamic>{
      'name': (aliased('name') ?? '').toString(),
      'nickname': text('nickname'),
      'description': (aliased('description') ?? '').toString(),
      'personality': text('personality'),
      'scenario': (aliased('scenario') ?? '').toString(),
      'first_mes': (aliased('first_mes') ?? '').toString(),
      'mes_example': (aliased('mes_example') ?? '').toString(),
      'alternate_greetings': strings('alternate_greetings'),
      'group_only_greetings': strings('group_only_greetings'),
      'system_prompt': text('system_prompt'),
      'post_history_instructions': text('post_history_instructions'),
      'creator_notes': text('creator_notes'),
      'tags': strings('tags'),
      'creator_user_id': text('creator_user_id'),
      'creator': text('creator'),
      'character_version':
          source['character_version'] == null ||
              text('character_version').trim().isEmpty
          ? '1.0'
          : text('character_version'),
      'extensions': extensions,
      if (extensions['depth_prompt'] ?? source['depth_prompt']
          case final Object value)
        'depth_prompt': value,
      if (extensions['talkativeness'] ?? source['talkativeness']
          case final Object value)
        'talkativeness': value,
      if (source.containsKey('lore_conditions'))
        'lore_conditions': source['lore_conditions'],
      if (embedded != null)
        'character_book': normalizeExternalWorldbook(
          embedded,
          warnings: warnings,
        ),
    },
  };
}
