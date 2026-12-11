import 'dart:convert';

import 'package:starry_domain_entities/starry_domain_entities.dart';

import 'decode_utils.dart';

/// Inbound translation for SillyTavern world-book dialects.
///
/// Starry's canonical world-book shape is an `entries` **list** whose entry keys
/// are snake_case (`keys`, `secondary_keys`, `insertion_order`, `enabled`, ...).
/// SillyTavern exports a different shape: `entries` is an **object map** keyed by
/// stringified uid, and entry keys are camelCase (`key`, `keysecondary`, `order`,
/// `disable`, ...).
///
/// This module performs the "dialect -> canonical concept" translation mandated by
/// `docs/prompt_session_field_mapping_matrix.md` §8.1. It never renames canonical
/// fields to match SillyTavern (§8.3, §1): every SillyTavern key is read only as a
/// *fallback* when the canonical key is absent, so canonical input passes through
/// byte-for-byte unchanged.

/// Result of normalizing a world-book `entries` collection.
class NormalizedWorldBookEntries {
  const NormalizedWorldBookEntries({required this.entries});

  /// Canonical entry list, deterministically ordered.
  final List<Map<String, dynamic>> entries;
}

/// Normalizes `entries` from either canonical list form or SillyTavern object-map
/// form into a deterministically ordered canonical list.
///
/// Object-map form is flattened and sorted by numeric uid so downstream ordering
/// is stable: `prompt_execution_planner` derives `sourceOrder` from the entry
/// index, so relying on JSON literal order would let a mere reformat of the
/// source file change injection order. SillyTavern uids are sparse and unordered
/// (e.g. `0, 1, 5, 7, 23`), which makes literal order especially unreliable.
/// Ordering stays *numeric* rather than lexicographic, so `"5"` still precedes
/// `"23"`; uids that are not numbers sort after the numeric ones, in file order.
///
/// Entries with no `uid` are assigned their position in the normalized list.
/// This is not cosmetic: `uid` is the entry's IDENTITY — hosts build dedupe
/// tokens (`"<book>:<uid>"`) from it. The assignment must therefore be a pure
/// function of the file, because a book is re-parsed whenever its mtime changes
/// or the process restarts: a freshly minted value (a UUID, a timestamp) would
/// differ on every parse, so the entry would look new every turn and be injected
/// forever. Character cards' embedded `character_book` entries are exactly this
/// case: the V2 spec has no `uid` field.
///
/// Throws [FormatException] only when `entries` is neither a list nor a map.
NormalizedWorldBookEntries normalizeWorldBookEntries(Object? rawEntries) {
  if (rawEntries is List) {
    final entries = rawEntries
        .whereType<Map<dynamic, dynamic>>()
        .map(Map<String, dynamic>.from)
        .toList();
    return NormalizedWorldBookEntries(entries: _withStableUids(entries));
  }

  if (rawEntries is Map) {
    final indexed = <_IndexedEntry>[];
    var fallbackIndex = 0;
    for (final pair in rawEntries.entries) {
      final entry = mapOrNull(pair.value);
      if (entry == null) {
        fallbackIndex++;
        continue;
      }
      final normalized = Map<String, dynamic>.from(entry);
      // The map key IS the uid in SillyTavern's object form, so adopt it before
      // falling back to position. Adopted verbatim: a symbolic key such as
      // `"intro-a"` is as valid an identity as `"5"`.
      if (parseWorldInfoEntryUid(normalized['uid']) == null) {
        final fromKey = parseWorldInfoEntryUid(pair.key);
        if (fromKey != null) normalized['uid'] = fromKey;
      }
      indexed.add(
        _IndexedEntry(
          entry: normalized,
          sortKey: _entrySortKey(entry, pair.key),
          tieBreaker: fallbackIndex++,
        ),
      );
    }
    indexed.sort(_compareIndexedEntries);
    return NormalizedWorldBookEntries(
      entries: _withStableUids(
        indexed.map((item) => item.entry).toList(growable: false),
      ),
    );
  }

  throw const FormatException('World book JSON must contain entries');
}

/// Fills in a positional `uid` for entries that carry none.
///
/// Runs after ordering so the assigned value is stable for a given file, and
/// skips any entry that already carries a uid — an authored identity is never
/// overwritten, whether numeric (`"5"`) or symbolic (`"intro-a"`). Position is
/// used rather than a hash of the content so that editing an entry's text does
/// not change its identity, which would otherwise silently re-inject it once.
List<Map<String, dynamic>> _withStableUids(List<Map<String, dynamic>> entries) {
  final used = <String>{};
  for (final entry in entries) {
    final uid = parseWorldInfoEntryUid(entry['uid']);
    if (uid != null) {
      entry['uid'] = uid;
      used.add(uid);
    }
  }

  var next = 0;
  for (final entry in entries) {
    if (parseWorldInfoEntryUid(entry['uid']) != null) continue;
    while (used.contains(next.toString())) {
      next++;
    }
    final assigned = next.toString();
    entry['uid'] = assigned;
    used.add(assigned);
    next++;
  }
  return entries;
}

/// Translates a single world-book entry from SillyTavern dialect into canonical
/// keys, leaving already-canonical keys untouched.
///
/// Non-fatal translation diagnostics are appended to [warnings] when supplied;
/// nothing here throws on a malformed field value, because one unreadable flag
/// must not cost the caller an entire book.
Map<String, dynamic> translateWorldBookEntryDialect(
  Map<String, dynamic> source, {
  bool sourceEntriesWereMap = false,
  List<String>? warnings,
}) {
  final entry = Map<String, dynamic>.from(source);
  entry['position'] = normalizeExternalWorldInfoPosition(source['position']);
  final isSillyTavernDialect =
      sourceEntriesWereMap || _hasSillyTavernEntryKey(source);

  // --- Key lists: SillyTavern uses `key` / `keysecondary`. Older exports store
  // them as comma-separated strings rather than arrays.
  _fallbackKeyList(entry, canonical: 'keys', dialect: 'key');
  _fallbackKeyList(entry, canonical: 'secondary_keys', dialect: 'keysecondary');

  if (isSillyTavernDialect) {
    _warnOnBroadCjkKeys(entry, warnings: warnings);
  }

  // --- Plain renames (camelCase -> snake_case).
  for (final rename in _plainRenames.entries) {
    _fallback(entry, canonical: rename.value, dialect: rename.key);
  }

  // --- `disable` is the inverse of canonical `enabled`.
  if (!entry.containsKey('enabled') && source.containsKey('disable')) {
    final disabled = _coerceBool(source['disable']);
    if (disabled != null) {
      entry['enabled'] = !disabled;
    }
  }
  entry.remove('disable');

  // --- `order` is a cross-mapping *and* a direction flip.
  //
  // SillyTavern's `order` is injection priority, sorted DESCENDING (higher wins).
  // Canonical `order` is a different concept (display/arrangement order, exposed
  // as `entryOrder`, never read by the compiler); injection priority lives in
  // `insertion_order`, and both Starry sorters compare it ASCENDING. So the value
  // must land on `insertion_order` negated. For mixed input, canonical
  // `insertion_order` wins and the source ST value is preserved under st_extra,
  // never allowed to leak into canonical display order.
  Object? shadowedStOrder;
  if (isSillyTavernDialect && source.containsKey('order')) {
    final order = _coerceInt(source['order']);
    if (!entry.containsKey('insertion_order') && order != null) {
      entry['insertion_order'] = -order;
    } else if (entry.containsKey('insertion_order')) {
      shadowedStOrder = source['order'];
    }
    entry.remove('order');
  }

  // --- Fields with no canonical home go into `extensions`, where
  // `WorldInfoRuntimePolicy.fromEntryExtensions` can reach them (§8.4).
  final extensions = Map<String, dynamic>.from(
    mapOrNull(entry['extensions']) ?? const <String, dynamic>{},
  );

  // `weight` is SillyTavern's budget-allocation priority (default 100). Starry
  // expresses the same concept as a tier enum, so translate rather than carry the
  // raw number (§8.1). Routed through `budgetPolicy` because that is the sub-map
  // `fromEntryExtensions` reads -- `st_extra` belongs to a different layer
  // (domain-level `WorldInfoEntryModel` round-tripping) and would be dead data.
  final weight = _coerceInt(source['weight']);
  if (weight != null) {
    final budgetPolicy = Map<String, dynamic>.from(
      mapOrNull(extensions['budgetPolicy']) ?? const <String, dynamic>{},
    );
    budgetPolicy.putIfAbsent('tier', () => _budgetTierForWeight(weight));
    extensions['budgetPolicy'] = budgetPolicy;
  }
  entry.remove('weight');

  // SillyTavern's six `match*` booleans mean "scan this additional source".
  // Translate them into Starry's canonical targeting policy instead of teaching
  // the compiler to understand ST field names. Explicit canonical scanSources
  // (nested or legacy top-level) always wins.
  _translateScanSources(source, extensions);
  for (final field in _scanSourceFields.keys) {
    entry.remove(field);
  }

  // `delayUntilRecursion` is typed `bool | number` in SillyTavern: the number is
  // the recursion *level* at which the entry unlocks, and `true` means level 1.
  // Canonical keeps a plain `bool` gate and carries the level in
  // `activationPolicy.delayLevel` -- the same shape-preserving move as
  // `weight -> budgetPolicy.tier` above (§8.1). Deliberately NOT `st_extra`:
  // `fromEntryExtensions` reads only the four policy sub-maps, so a level parked
  // there would be dead data the compiler never sees (§8.4).
  _translateDelayUntilRecursion(
    source,
    entry,
    extensions,
    isSillyTavernDialect: isSillyTavernDialect,
    warnings: warnings,
  );

  // Runtime-policy fields `fromEntryExtensions` already understands at the
  // `extensions` top level.
  for (final key in _policyPassthroughKeys) {
    if (source.containsKey(key)) {
      extensions.putIfAbsent(key, () => source[key]);
      entry.remove(key);
    }
  }

  // Dialect fields with no consumer anywhere: preserve meaning instead of
  // dropping it (§8.4), without pretending they are canonical truth (§8.3).
  final stExtra = Map<String, dynamic>.from(
    mapOrNull(extensions['st_extra']) ?? const <String, dynamic>{},
  );
  if (shadowedStOrder != null) {
    stExtra.putIfAbsent('order', () => shadowedStOrder);
  }
  if (stExtra.isNotEmpty) {
    extensions['st_extra'] = stExtra;
  }

  if (extensions.isNotEmpty) {
    entry['extensions'] = extensions;
  }

  return entry;
}

/// The file boundary accepts ST numeric positions and historical spellings.
String normalizeExternalWorldInfoPosition(Object? raw) {
  if (raw == null) return canonicalWorldInfoPosition(null);
  if (raw is int) {
    const positions = [
      'before_char',
      'after_char',
      'before_author_note',
      'after_author_note',
      'at_depth',
      'before_example',
      'after_example',
      'outlet',
    ];
    if (raw >= 0 && raw < positions.length) return positions[raw];
  }
  if (raw is String) {
    final spelling = raw.trim().toLowerCase();
    const aliases = {
      'before': 'before_char',
      'beforechardefs': 'before_char',
      'after': 'after_char',
      'afterchardefs': 'after_char',
      'antop': 'before_author_note',
      'anbottom': 'after_author_note',
      'atdepth': 'at_depth',
      'emtop': 'before_example',
      'embottom': 'after_example',
    };
    return canonicalWorldInfoPosition(aliases[spelling] ?? spelling);
  }
  throw InvalidWorldInfoPositionException(rawValue: raw);
}

/// A normalized book is shared by draft and canonical character import.
Map<String, dynamic> normalizeExternalWorldbook(
  Map<String, dynamic> json, {
  required List<String>? warnings,
}) {
  final rawEntries = json['entries'];
  final normalized = normalizeWorldBookEntries(rawEntries);
  int? integer(Object? value) {
    if (value is int) return value;
    if (value is double) {
      if (!value.isFinite || value != value.truncateToDouble()) return null;
      final result = value.toInt();
      return result.toDouble() == value ? result : null;
    }
    return int.tryParse('$value');
  }

  return {
    'name': (json['name'] ?? '').toString(),
    'description': (json['description'] ?? '').toString(),
    'scan_depth': integer(json['scan_depth']) ?? 4,
    'token_budget': integer(json['token_budget']),
    'recursive_scanning': coerceBoolOrNull(json['recursive_scanning']) ?? false,
    'max_recursion_depth': integer(json['max_recursion_depth']) ?? 3,
    'allow_entry_cascade':
        coerceBoolOrNull(json['allow_entry_cascade']) ?? true,
    'tags': (json['tags'] as List? ?? const [])
        .map((item) => item.toString())
        .toList(),
    'creator_notes': (json['creator_notes'] ?? '').toString(),
    'extensions': mapOrNull(json['extensions']) ?? const <String, dynamic>{},
    'entries': [
      for (final entry in normalized.entries)
        translateWorldBookEntryDialect(
          entry,
          sourceEntriesWereMap: rawEntries is Map,
          warnings: warnings,
        ),
    ],
  };
}

/// SillyTavern entry keys that map onto canonical keys by name alone.
const Map<String, String> _plainRenames = <String, String>{
  'selectiveLogic': 'selective_logic',
  'useProbability': 'use_probability',
  'caseSensitive': 'case_sensitive',
  'matchWholeWords': 'match_whole_words',
  'groupWeight': 'group_weight',
  'groupOverride': 'group_override',
  'useGroup': 'use_group',
  'useGroupScoring': 'use_group_scoring',
  'preventRecursion': 'prevent_recursion',
  'excludeRecursion': 'exclude_recursion',
  'automationId': 'automation_id',
  'addMemo': 'add_memo',
  'scanDepth': 'scan_depth',
  'characterFilter': 'character_filter',
};

/// Keys `WorldInfoRuntimePolicy.fromEntryExtensions` reads from the `extensions`
/// top level under their SillyTavern names.
///
/// `recursionLevel` is deliberately not here, and not parked under
/// `st_extra` either: SillyTavern has no such field. It is the *name of the
/// UI input* for the recursion level, whose value is written back onto
/// `delayUntilRecursion` (see [_translateDelayUntilRecursion]). Stashing a
/// level in `st_extra` would hide it from `fromEntryExtensions`, which
/// reads only the four policy sub-maps.
const List<String> _policyPassthroughKeys = <String>[
  'ignoreBudget',
  'outletName',
  'triggers',
  'scanSources',
];

const Map<String, String> _scanSourceFields = <String, String>{
  'matchPersonaDescription': 'persona_description',
  'matchCharacterDescription': 'character_description',
  'matchCharacterPersonality': 'character_personality',
  'matchCharacterDepthPrompt': 'character_depth_prompt',
  'matchScenario': 'scenario',
  'matchCreatorNotes': 'creator_notes',
};

/// Translates SillyTavern's `bool | number` delay flag into the canonical
/// boolean gate plus an optional `activationPolicy.delayLevel`.
///
/// Invariant established here — this is the only writer, so it is the only place
/// that can guarantee it: `delayLevel != null` implies
/// `delay_until_recursion == true`. The compiler still refuses to trust it and
/// gates on the boolean, because a level without a gate is meaningless.
///
/// Level 1 is left implicit. SillyTavern's own `true` means level 1, so writing
/// it out would make two spellings of one state and force every consumer to
/// normalize.
void _translateDelayUntilRecursion(
  Map<String, dynamic> source,
  Map<String, dynamic> entry,
  Map<String, dynamic> extensions, {
  required bool isSillyTavernDialect,
  List<String>? warnings,
}) {
  final canonicalPresent = entry.containsKey('delay_until_recursion');
  final rawDelay = source['delayUntilRecursion'];
  final hasDialectDelay = source.containsKey('delayUntilRecursion');
  entry.remove('delayUntilRecursion');
  // Consumed here, so it must not linger for the st_extra sweep to re-add.
  final rawLegacyLevel = source['recursionLevel'];
  entry.remove('recursionLevel');

  if (!hasDialectDelay) {
    // No dialect field: canonical input (or a book that simply never set it)
    // passes through untouched, including any hand-authored delayLevel.
    return;
  }

  final level = _coerceDelayLevel(rawDelay);
  final gate = level != null || _coerceBool(rawDelay) == true;

  if (!canonicalPresent) {
    entry['delay_until_recursion'] = gate;
  }
  // Canonical wins on mixed input, so re-read the effective gate before deciding
  // whether a level may be attached.
  final effectiveGate = _coerceBool(entry['delay_until_recursion']) ?? gate;

  if (hasDialectDelay && !gate && rawDelay != null && level == null) {
    if (_coerceBool(rawDelay) == null) {
      warnings?.add(
        'World book entry has an unreadable "delayUntilRecursion" value '
        '(${_describeValue(rawDelay)}); treated as not delayed.',
      );
    }
  }

  // A third-party editor may emit the UI field name as a separate key. Honor it
  // only when the entry is delayed and the flag itself carried no level, so the
  // authoritative dialect value always wins.
  var effectiveLevel = level;
  if (effectiveLevel == null && effectiveGate && rawLegacyLevel != null) {
    final legacy = _coerceDelayLevel(rawLegacyLevel);
    if (legacy != null) {
      effectiveLevel = legacy;
    } else {
      warnings?.add(
        'World book entry has an unreadable "recursionLevel" value '
        '(${_describeValue(rawLegacyLevel)}); the entry stays delayed at the '
        'default level.',
      );
    }
  } else if (effectiveLevel != null &&
      rawLegacyLevel != null &&
      _coerceDelayLevel(rawLegacyLevel) != effectiveLevel) {
    warnings?.add(
      'World book entry declares both "delayUntilRecursion" and '
      '"recursionLevel"; using $effectiveLevel from "delayUntilRecursion".',
    );
  }

  if (!effectiveGate || effectiveLevel == null || effectiveLevel <= 1) {
    return;
  }
  final activationPolicy = Map<String, dynamic>.from(
    mapOrNull(extensions['activationPolicy']) ?? const <String, dynamic>{},
  );
  activationPolicy.putIfAbsent('delayLevel', () => effectiveLevel);
  extensions['activationPolicy'] = activationPolicy;
}

/// Reads a recursion level, accepting only values that name a real level.
///
/// Returns `null` for everything that is not a usable level number, leaving the
/// boolean gate to carry the meaning:
///
///  * `true` — SillyTavern's own spelling of level 1, which stays implicit;
///  * `false` / `0` — not delayed at all (JavaScript's falsy branch);
///  * negatives — delayed, but no valid level. SillyTavern would keep such a
///    value and sort it ahead of every real level, i.e. it unlocks in the first
///    recursion pass; falling back to the implicit level 1 reproduces exactly
///    that, so the observable behavior matches without storing a nonsense level.
int? _coerceDelayLevel(Object? value) {
  if (value is bool) return null;
  final parsed = _coerceInt(value);
  if (parsed == null || parsed < 1) return null;
  return parsed;
}

String _describeValue(Object? value) {
  if (value is String) return '"$value"';
  if (value is Map) return 'an object';
  if (value is List) return 'an array';
  return value.toString();
}

bool _hasSillyTavernEntryKey(Map<String, dynamic> source) {
  return source.containsKey('key') ||
      source.containsKey('keysecondary') ||
      source.containsKey('disable') ||
      source.containsKey('selectiveLogic');
}

/// Flags one-character CJK keys, which fire inside longer words.
///
/// Chinese is written without spaces, so a key like 「塔」 matches wherever that
/// character appears — including inside 「塔罗牌」 (tarot), which has nothing to do
/// with the entry. Measured on one bundled worldbook fixture set, three entries recall
/// on unrelated small talk this way.
///
/// Only the author knows whether that is wrong: 「塔」 may legitimately be how
/// users refer to the tower. So this reports rather than repairs, and it does not
/// touch `matchWholeWords` — measured, enabling that flag silences the false hits
/// but also stops the *same entry's* multi-character keys (「风切台」, 「屏障」)
/// from matching mid-sentence, because the CJK branch effectively demands
/// punctuation or a string boundary on both sides. Every remedy here is a
/// trade-off the author has to pick.
///
/// Threshold is exactly one character. Two-character keys (「队长」) produced no
/// false hits in the measured set, so warning on them would be noise.
void _warnOnBroadCjkKeys(Map<String, dynamic> entry, {List<String>? warnings}) {
  if (warnings == null) return;
  final label = _entryLabel(entry);
  for (final field in const <String>['keys', 'secondary_keys']) {
    final value = entry[field];
    if (value is! List) continue;
    for (final raw in value) {
      if (raw is! String) continue;
      final key = raw.trim();
      if (key.runes.length != 1) continue;
      if (!_isCjkRune(key.runes.first)) continue;
      warnings.add(
        'Note: world book entry $label has the single-character key "$key", '
        'which also matches inside longer words (e.g. a key of 「塔」 matches '
        '「塔罗牌」). Consider a more specific key. Enabling "matchWholeWords" '
        'would narrow it, but that setting applies to the whole entry and would '
        'also stop this entry\'s longer keys from matching mid-sentence.',
      );
    }
  }
}

/// Identifies an entry in a diagnostic: its uid, plus its comment when it has one.
String _entryLabel(Map<String, dynamic> entry) {
  final uid = parseWorldInfoEntryUid(entry['uid']);
  final comment = entry['comment'];
  final title = comment is String && comment.trim().isNotEmpty
      ? ' ("${comment.trim()}")'
      : '';
  return uid == null ? 'with no uid$title' : '$uid$title';
}

/// True when [rune] is written without word separators, so a substring match can
/// land inside a longer word.
///
/// Same ranges the compiler's recall tokenizer treats as CJK, for one definition
/// of "needs boundary care" across the two packages.
bool _isCjkRune(int rune) {
  return (rune >= 0x4E00 && rune <= 0x9FFF) || // CJK Unified Ideographs
      (rune >= 0x3400 && rune <= 0x4DBF) || // Ext A
      (rune >= 0xF900 && rune <= 0xFAFF) || // Compatibility Ideographs
      (rune >= 0x3040 && rune <= 0x30FF) || // Hiragana + Katakana
      (rune >= 0x20000 && rune <= 0x2A6DF); // Ext B
}

void _translateScanSources(
  Map<String, dynamic> source,
  Map<String, dynamic> extensions,
) {
  final hasDialectField = _scanSourceFields.keys.any(source.containsKey);
  for (final field in _scanSourceFields.keys) {
    extensions.remove(field);
  }
  if (!hasDialectField) return;

  final targetingPolicy = Map<String, dynamic>.from(
    mapOrNull(extensions['targetingPolicy']) ?? const <String, dynamic>{},
  );
  if (targetingPolicy.containsKey('scanSources') ||
      extensions.containsKey('scanSources')) {
    if (targetingPolicy.isNotEmpty) {
      extensions['targetingPolicy'] = targetingPolicy;
    }
    return;
  }

  final scanSources = <String>['history'];
  for (final mapping in _scanSourceFields.entries) {
    if (_coerceBool(source[mapping.key]) == true &&
        !scanSources.contains(mapping.value)) {
      scanSources.add(mapping.value);
    }
  }
  targetingPolicy['scanSources'] = scanSources;
  extensions['targetingPolicy'] = targetingPolicy;
}

/// How many times one duplicated `entries` key occurs in the source file.
///
/// The count matters for diagnostics: `jsonDecode` keeps only the last value, so
/// a key seen three times means two entries were lost, not one. The decoded map
/// can no longer tell anyone that, which is why it is captured here.
class DuplicateWorldBookEntryKey {
  const DuplicateWorldBookEntryKey({required this.key, required this.count});

  /// The repeated key, exactly as written in the file.
  final String key;

  /// Total occurrences of [key] (always >= 2).
  final int count;

  /// Rendered for import warnings, e.g. `0 × 2`.
  @override
  String toString() => '$key × $count';
}

/// Returns duplicated direct-child keys of the root `entries` object, with their
/// occurrence counts, in first-seen order.
///
/// This scans JSON structure before `jsonDecode`, because the standard decoder
/// necessarily overwrites duplicate object keys. It understands strings,
/// escapes, arrays and nested objects; malformed JSON is deliberately ignored
/// here and left to the subsequent standard decoder to report.
List<DuplicateWorldBookEntryKey> findDuplicateWorldBookEntryKeys(
  String source,
) {
  try {
    return _DuplicateEntryKeyScanner(source).scan();
  } on FormatException {
    return const <DuplicateWorldBookEntryKey>[];
  }
}

class _DuplicateEntryKeyScanner {
  _DuplicateEntryKeyScanner(this.source);

  final String source;
  int offset = 0;

  List<DuplicateWorldBookEntryKey> scan() {
    _skipWhitespace();
    _expect('{');
    final counts = <String, int>{};
    _skipWhitespace();
    if (_take('}')) return const <DuplicateWorldBookEntryKey>[];

    while (true) {
      final key = _readString();
      _skipWhitespace();
      _expect(':');
      _skipWhitespace();
      if (key == 'entries' && _peek() == '{') {
        _scanEntriesObject(counts);
      } else {
        _skipValue();
      }
      _skipWhitespace();
      if (_take('}')) break;
      _expect(',');
      _skipWhitespace();
    }

    // Insertion-ordered map, so the report follows the file rather than a hash.
    return <DuplicateWorldBookEntryKey>[
      for (final entry in counts.entries)
        if (entry.value > 1)
          DuplicateWorldBookEntryKey(key: entry.key, count: entry.value),
    ];
  }

  void _scanEntriesObject(Map<String, int> counts) {
    _expect('{');
    _skipWhitespace();
    if (_take('}')) return;
    while (true) {
      final key = _readString();
      counts.update(key, (value) => value + 1, ifAbsent: () => 1);
      _skipWhitespace();
      _expect(':');
      _skipWhitespace();
      _skipValue();
      _skipWhitespace();
      if (_take('}')) break;
      _expect(',');
      _skipWhitespace();
    }
  }

  void _skipValue() {
    _skipWhitespace();
    final char = _peek();
    if (char == '"') {
      _readString();
      return;
    }
    if (char == '{') {
      _expect('{');
      _skipWhitespace();
      if (_take('}')) return;
      while (true) {
        _readString();
        _skipWhitespace();
        _expect(':');
        _skipValue();
        _skipWhitespace();
        if (_take('}')) return;
        _expect(',');
        _skipWhitespace();
      }
    }
    if (char == '[') {
      _expect('[');
      _skipWhitespace();
      if (_take(']')) return;
      while (true) {
        _skipValue();
        _skipWhitespace();
        if (_take(']')) return;
        _expect(',');
        _skipWhitespace();
      }
    }
    final start = offset;
    while (offset < source.length && !',]}'.contains(source[offset])) {
      offset++;
    }
    if (source.substring(start, offset).trim().isEmpty) {
      throw const FormatException('Expected JSON value');
    }
  }

  String _readString() {
    _skipWhitespace();
    if (_peek() != '"') throw const FormatException('Expected JSON string');
    final start = offset;
    offset++;
    var escaped = false;
    while (offset < source.length) {
      final char = source[offset++];
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == '"') {
        return _decodeJsonString(source.substring(start, offset));
      }
    }
    throw const FormatException('Unterminated JSON string');
  }

  String _decodeJsonString(String literal) {
    return jsonDecode(literal) as String;
  }

  void _skipWhitespace() {
    while (offset < source.length &&
        (source[offset] == ' ' ||
            source[offset] == '\n' ||
            source[offset] == '\r' ||
            source[offset] == '\t')) {
      offset++;
    }
  }

  String _peek() {
    if (offset >= source.length) throw const FormatException('Unexpected EOF');
    return source[offset];
  }

  bool _take(String char) {
    if (offset < source.length && source[offset] == char) {
      offset++;
      return true;
    }
    return false;
  }

  void _expect(String char) {
    _skipWhitespace();
    if (!_take(char)) throw FormatException('Expected $char');
  }
}

/// SillyTavern's default `weight` is 100; treat that as the neutral tier.
String _budgetTierForWeight(int weight) {
  if (weight > 100) return 'high';
  if (weight < 100) return 'low';
  return 'normal';
}

/// Outbound translation: renders a canonical world-book map as the
/// SillyTavern/Risu `character_book` shape (object-map `entries` keyed by
/// stringified uid, camelCase entry keys).
///
/// This is the exact inverse of [normalizeWorldBookEntries] +
/// [translateWorldBookEntryDialect], and every mapping below is read off the
/// inbound rules there rather than invented:
///
///  * `entries` list -> object map keyed by the entry's `uid` (inverse of the
///    map branch of [normalizeWorldBookEntries], where the map key is the uid).
///    A duplicate UID cannot be represented without losing an entry, so export
///    throws [SillyTavernExportException].
///  * `keys` / `secondary_keys` -> `key` / `keysecondary` (inverse of
///    [_fallbackKeyList]).
///  * `disable` = `!enabled` (inverse of the decoder's `enabled = !disable`).
///  * `order` = `-insertion_order`: the decoder maps SillyTavern's descending
///    injection priority onto the canonical ascending `insertion_order` with a
///    sign flip, so the flip is undone here. It is a sign inversion, not a
///    boolean negation; the canonical display `order` has no SillyTavern home
///    and is deliberately dropped.
///  * `position` string -> the 0..7 code SillyTavern writes
///    (before=0, after=1, ANTop=2, ANBottom=3, atDepth=4,
///    EMTop=5, EMBottom=6, outlet=7). Unknown positions throw
///    [SillyTavernExportException].
///  * The advanced fields the model packs into `extensions.st_extra`, and the
///    runtime-policy sub-maps (`budgetPolicy`, `activationPolicy`,
///    `targetingPolicy`), are lifted back to the top-level camelCase fields the
///    decoder reads as fallbacks.
///
/// Book-level keys are passed through unchanged: `name` / `description` /
/// `scan_depth` / `token_budget` / `recursive_scanning` are already SillyTavern
/// names, and the extra Starry book-level keys (`max_recursion_depth`,
/// `allow_entry_cascade`, `tags`, `creator_notes`) have no external home --
/// ignoring unknown keys is how SillyTavern tolerates them, and keeping them
/// here lets this codec's own decoder read them back on re-import.
Map<String, dynamic> canonicalWorldBookToSillyTavernDialect(
  Map<String, dynamic> canonical,
) {
  final rawEntries = canonical['entries'];
  final List<dynamic> entries = rawEntries is List
      ? rawEntries
      : const <dynamic>[];
  final dialectEntries = <String, dynamic>{};
  var fallbackIndex = 0;
  for (final entry in entries) {
    final raw = mapOrNull(entry);
    if (raw == null) continue;
    final uid = parseWorldInfoEntryUid(raw['uid']) ?? fallbackIndex.toString();
    fallbackIndex++;
    if (dialectEntries.containsKey(uid)) {
      throw SillyTavernExportException(
        message: 'Duplicate worldbook entry UID cannot be exported as a map.',
      );
    }
    dialectEntries[uid] = _dialectEntryFromCanonical(raw, uid: uid);
  }
  return <String, dynamic>{...canonical, 'entries': dialectEntries};
}

/// Position spellings mapped to the SillyTavern numeric code.
///
/// Source: SillyTavern official `world_info_position` enum,
/// public/scripts/world-info.js (commit 37943ea4, release branch).
///   0=before_char, 1=after_char,
///   2=before_author_note (ANTop), 3=after_author_note (ANBottom),
///   4=at_depth, 5=before_example (EMTop), 6=after_example (EMBottom),
///   7=outlet.
const Map<String, int> _dialectPositionCodes = <String, int>{
  'before_char': 0,
  'after_char': 1,
  'before_author_note': 2,
  'after_author_note': 3,
  'at_depth': 4,
  'before_example': 5,
  'after_example': 6,
  'outlet': 7,
};

/// Thrown when an entry identity or position cannot be represented in ST.
final class SillyTavernExportException implements Exception {
  SillyTavernExportException({required this.message});
  final String message;
  @override
  String toString() => 'SillyTavernExportException: $message';
}

int _dialectPositionCode(Object? position) {
  if (position is int) {
    return position;
  }
  final text = position?.toString().trim().toLowerCase();
  if (text == null) return 0;
  final code = _dialectPositionCodes[text];
  if (code != null) return code;
  throw SillyTavernExportException(
    message: 'Unknown worldbook position "$text" has no ST numeric code.',
  );
}

/// Reads one advanced field from either spelling: the model packs it into
/// `extensions.st_extra`, while the decoder's own canonical output writes it at
/// the entry top level. Both are canonical; prefer the direct key.
Object? _advancedValue(
  Map<String, dynamic> entry,
  Map<String, dynamic> stExtra,
  String key,
) {
  final direct = entry[key];
  if (direct != null) return direct;
  return stExtra[key];
}

Map<String, dynamic> _dialectEntryFromCanonical(
  Map<String, dynamic> entry, {
  required String uid,
}) {
  final extensions =
      mapOrNull(entry['extensions']) ?? const <String, dynamic>{};
  final stExtra =
      mapOrNull(extensions['st_extra']) ?? const <String, dynamic>{};

  List<String> keyList(Object? value) => (value as List? ?? const [])
      .map((item) => item.toString())
      .toList(growable: false);

  final out = <String, dynamic>{
    'uid': uid,
    'key': keyList(entry['keys']),
    'keysecondary': keyList(entry['secondary_keys']),
    'comment': (entry['comment'] ?? '').toString(),
    'content': (entry['content'] ?? '').toString(),
    'constant': _coerceBool(_advancedValue(entry, stExtra, 'constant')) == true,
    'selective':
        _coerceBool(_advancedValue(entry, stExtra, 'selective')) == true,
    'selectiveLogic':
        _coerceInt(_advancedValue(entry, stExtra, 'selective_logic')) ?? 0,
    'addMemo': _coerceBool(_advancedValue(entry, stExtra, 'add_memo')) == true,
    // Inverse of the decoder's sign flip: see [canonicalWorldBookToSillyTavernDialect].
    'order': -(_coerceInt(entry['insertion_order']) ?? 0),
    'position': _dialectPositionCode(entry['position']),
    'disable': _coerceBool(entry['enabled']) != true,
    'role': _coerceInt(entry['role']) ?? 0,
    'depth': _coerceInt(entry['depth']) ?? 0,
    'outletName': (entry['outlet_name'] ?? '').toString(),
    'probability': _coerceInt(entry['probability']) ?? 100,
    'useProbability': _coerceBool(entry['use_probability']) != false,
    'sticky': _coerceInt(entry['sticky']) ?? 0,
    'cooldown': _coerceInt(entry['cooldown']) ?? 0,
    'delay': _coerceInt(entry['delay']) ?? 0,
    'group': (_advancedValue(entry, stExtra, 'group') ?? '').toString(),
    'groupOverride':
        _coerceInt(_advancedValue(entry, stExtra, 'group_override')) ?? 0,
    'groupWeight':
        _coerceInt(_advancedValue(entry, stExtra, 'group_weight')) ?? 0,
    'useGroup':
        _coerceBool(_advancedValue(entry, stExtra, 'use_group')) == true,
    'useGroupScoring':
        _coerceBool(_advancedValue(entry, stExtra, 'use_group_scoring')) ==
        true,
    'caseSensitive':
        _coerceBool(_advancedValue(entry, stExtra, 'case_sensitive')) == true,
    'matchWholeWords':
        _coerceBool(_advancedValue(entry, stExtra, 'match_whole_words')) ==
        true,
    'automationId': (_advancedValue(entry, stExtra, 'automation_id') ?? '')
        .toString(),
    'preventRecursion':
        _coerceBool(_advancedValue(entry, stExtra, 'prevent_recursion')) ==
        true,
    'excludeRecursion':
        _coerceBool(_advancedValue(entry, stExtra, 'exclude_recursion')) ==
        true,
  };

  // Entry-level scan depth: emit only when actually set, so the decoder leaves
  // the canonical entry unset rather than writing it back as an explicit null.
  final entryScanDepth = _coerceInt(
    _advancedValue(entry, stExtra, 'scan_depth'),
  );
  if (entryScanDepth != null) {
    out['scanDepth'] = entryScanDepth;
  }

  // `character_filter` (canonical name) -> `characterFilter` (dialect name).
  final characterFilter = mapOrNull(entry['character_filter']);
  if (characterFilter != null && characterFilter.isNotEmpty) {
    out['characterFilter'] = characterFilter;
  }

  // delayUntilRecursion is bool | number: the boolean gate plus the level the
  // inbound translator split out. Not delayed -> omit the field (the decoder
  // treats absence as undelayed); level 1 stays implicit (`true`); a larger
  // level is written as the number. The model serializes the gate inside
  // `extensions.st_extra`, so read through the same advanced-field lookup.
  if (_coerceBool(_advancedValue(entry, stExtra, 'delay_until_recursion')) ==
      true) {
    final activationPolicy =
        mapOrNull(extensions['activationPolicy']) ?? const <String, dynamic>{};
    final level = _coerceInt(activationPolicy['delayLevel']);
    out['delayUntilRecursion'] = (level != null && level > 1) ? level : true;
  }

  // `weight` is only written when the book actually carries a budget tier:
  // emitting the default 100 would synthesize a `budgetPolicy.tier` on every
  // entry that never had one. The three-way boundary is the decoder's own
  // (`_budgetTierForWeight`), so 101/99 are just values on the right side.
  final budgetPolicy =
      mapOrNull(extensions['budgetPolicy']) ?? const <String, dynamic>{};
  final tier = budgetPolicy['tier'];
  if (tier == 'high') {
    out['weight'] = 101;
  } else if (tier == 'low') {
    out['weight'] = 99;
  } else if (tier is String && tier.isNotEmpty) {
    out['weight'] = 100;
  }

  // Targeting: the six `match*` booleans are re-synthesized from the canonical
  // scan source list, and only when such a list exists at all -- the decoder
  // creates no targeting policy when no dialect flag is present, so an entry
  // that never targeted anything must not gain one here.
  final targetingPolicy =
      mapOrNull(extensions['targetingPolicy']) ?? const <String, dynamic>{};
  final scanSources = targetingPolicy['scanSources'];
  if (scanSources is List) {
    for (final mapping in _scanSourceFields.entries) {
      out[mapping.key] = scanSources.contains(mapping.value);
    }
  }

  // Runtime-policy keys the decoder hoists from the entry top level into
  // extensions: write them back where SillyTavern reads them.
  for (final key in _policyPassthroughKeys) {
    if (extensions.containsKey(key)) {
      out[key] = extensions[key];
    }
  }

  return out;
}

void _fallback(
  Map<String, dynamic> entry, {
  required String canonical,
  required String dialect,
}) {
  if (entry.containsKey(canonical)) return;
  if (!entry.containsKey(dialect)) return;
  entry[canonical] = entry[dialect];
  entry.remove(dialect);
}

void _fallbackKeyList(
  Map<String, dynamic> entry, {
  required String canonical,
  required String dialect,
}) {
  if (entry.containsKey(canonical)) {
    entry[canonical] = _coerceKeyList(entry[canonical]);
    return;
  }
  if (!entry.containsKey(dialect)) return;
  entry[canonical] = _coerceKeyList(entry[dialect]);
  entry.remove(dialect);
}

/// Accepts either an array or a comma-separated string (legacy ST exports).
List<String> _coerceKeyList(Object? value) {
  if (value is List) {
    return value
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
  if (value is String) {
    return value
        .split(',')
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
  return const <String>[];
}

int? _coerceInt(Object? value) {
  if (value is int) return value;
  if (value is double) return value.round();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool? _coerceBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
  }
  return null;
}

/// Sort key for object-map entries: prefer the entry's own `uid`, fall back to
/// the map key.
///
/// Numeric uids compare as numbers (so `"5"` precedes `"23"`); symbolic uids have
/// no numeric key and sort after all numeric ones, ordered among themselves by
/// their string value, with file order as the final tie-breaker.
_EntrySortKey _entrySortKey(Map<String, dynamic> entry, Object? mapKey) {
  final uid =
      parseWorldInfoEntryUid(entry['uid']) ?? parseWorldInfoEntryUid(mapKey);
  if (uid == null) return const _EntrySortKey(numeric: null, text: null);
  return _EntrySortKey(numeric: int.tryParse(uid), text: uid);
}

int _compareIndexedEntries(_IndexedEntry a, _IndexedEntry b) {
  final aKey = a.sortKey;
  final bKey = b.sortKey;

  // Entries with no identity at all go last; they are about to be assigned a
  // positional uid, and their relative order must stay the file's.
  final aHas = aKey.text != null;
  final bHas = bKey.text != null;
  if (aHas != bHas) return aHas ? -1 : 1;

  if (aHas && bHas) {
    final aNum = aKey.numeric;
    final bNum = bKey.numeric;
    if (aNum != null && bNum != null) {
      final compare = aNum.compareTo(bNum);
      if (compare != 0) return compare;
    } else if (aNum != null) {
      return -1;
    } else if (bNum != null) {
      return 1;
    } else {
      final compare = aKey.text!.compareTo(bKey.text!);
      if (compare != 0) return compare;
    }
  }

  return a.tieBreaker.compareTo(b.tieBreaker);
}

/// Ordering key for one entry: the numeric reading of its uid when it has one,
/// plus the raw text so symbolic uids stay deterministically ordered.
class _EntrySortKey {
  const _EntrySortKey({required this.numeric, required this.text});

  final int? numeric;
  final String? text;
}

class _IndexedEntry {
  const _IndexedEntry({
    required this.entry,
    required this.sortKey,
    required this.tieBreaker,
  });

  final Map<String, dynamic> entry;
  final _EntrySortKey sortKey;
  final int tieBreaker;
}
