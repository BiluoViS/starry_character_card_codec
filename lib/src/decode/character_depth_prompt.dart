import 'package:starry_domain_entities/starry_domain_entities.dart';

import 'decode_utils.dart';

/// Reads the Starry `text` object, SillyTavern `prompt` object, or a legacy
/// bare string. Whitespace determines whether there is a prompt, but is not
/// removed from its body.
CharacterDepthPrompt? readCharacterDepthPrompt(Object? raw) {
  final json = mapOrNull(raw);
  if (json != null) {
    final text = json['text'] ?? json['prompt'];
    if (text is! String || text.trim().isEmpty) return null;
    return CharacterDepthPrompt.fromJson(json);
  }
  if (raw is! String || raw.trim().isEmpty) return null;
  return CharacterDepthPrompt(text: raw);
}
