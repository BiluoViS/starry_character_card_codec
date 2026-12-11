import 'package:starry_domain_entities/starry_domain_entities.dart';

final class PromptPresetRead {
  const PromptPresetRead(this.preset, this.warnings);
  final PromptManagerPreset preset;
  final List<String> warnings;
}

/// Reads portable canonical presets and historical sections at the file boundary.
PromptPresetRead readPromptPreset({
  required Map<String, dynamic> json,
  required String id,
  required DateTime now,
}) {
  final canonical =
      json['format'] == 'starry_prompt_preset' && json['version'] == 2 ||
      json.containsKey('blocks');
  if (canonical && json['version'] != null && json['version'] != 2) {
    throw const FormatException('Unsupported prompt preset version');
  }
  final raw = canonical
      ? json['blocks']
      : json['sections'] ?? (json['config'] as Map?)?['sections'];
  if (raw is! List || raw.any((item) => item is! Map)) {
    throw const FormatException('Prompt preset body must be a list of objects');
  }
  final warnings = <String>[];
  final blocks = <PromptBlock>[
    for (final (index, item) in raw.indexed)
      (() {
        final data = Map<String, dynamic>.from(item as Map);
        if (canonical) {
          return PromptBlock.fromJson(data).copyWith(id: 'import:$index');
        }
        final converted = readLegacyPromptSection(
          json: data,
          id: 'import:$index',
        );
        warnings.addAll(converted.warnings);
        return converted.block;
      })(),
  ]..sort((a, b) => a.priority.sortOrder.compareTo(b.priority.sortOrder));
  return PromptPresetRead(
    PromptManagerPreset(
      id: id,
      name: json['name'] as String? ?? 'Imported Preset',
      description: json['description'] as String?,
      blocks: List.unmodifiable(blocks),
      createdAt: json['createdAt'] == null
          ? now
          : DateTime.parse(json['createdAt'] as String),
      updatedAt: now,
    ),
    List.unmodifiable(warnings),
  );
}

/// Diagnostics and canonical data from a historical block or preset section.
final class LegacyPromptBlockRead {
  const LegacyPromptBlockRead(this.block, this.warnings);

  final PromptBlock block;
  final List<String> warnings;
}

/// Reads historical JSON directly into the current asset model.
///
/// Identity is supplied by the host; this adapter never allocates resource IDs.
LegacyPromptBlockRead readLegacyPromptBlock({
  required Map<String, dynamic> json,
  required String id,
  String? promptProfileId,
}) {
  final placement = _map(json['placementPolicy']);
  final activation = _map(json['activationPolicy']);
  final priority = _map(json['priorityPolicy']);
  final protection = _map(json['protectionPolicy']);
  final provenance = _map(json['provenance']);
  final kind = (json['kind'] ?? 'custom').toString();
  final normalizedKind = normalizePromptBlockKind(kind);
  final legacy = <String, dynamic>{
    for (final entry in json.entries)
      if (!_blockKeys.contains(entry.key)) entry.key: entry.value,
    if (normalizedKind != 'core:$kind' && normalizedKind != kind) 'kind': kind,
  };
  final warnings = <String>[];
  final mirroredOrder = _integer(placement['injectionOrder']);
  final order = _integer(priority['injectionOrder']);
  if (placement.containsKey('injectionOrder')) {
    legacy['placementPolicy'] = {'injectionOrder': placement['injectionOrder']};
    if (mirroredOrder != order) {
      warnings.add('legacy_placement_order_conflict');
    }
  }
  void preservePolicy(String name, Map<String, dynamic> raw, Set<String> keys) {
    final unknown = {
      for (final entry in raw.entries)
        if (!keys.contains(entry.key)) entry.key: entry.value,
    };
    if (unknown.isNotEmpty) {
      legacy[name] = {..._map(legacy[name]), ...unknown};
    }
  }

  preservePolicy('placementPolicy', placement, {
    'anchor',
    'injectionPosition',
    'depth',
    'injectionDepth',
    'injectionOrder',
  });
  preservePolicy('activationPolicy', activation, {
    'generationTriggers',
    'injectionTrigger',
  });
  preservePolicy('priorityPolicy', priority, {
    'sortOrder',
    'order',
    'injectionOrder',
  });
  preservePolicy('protectionPolicy', protection, {
    'locked',
    'forbidOverride',
    'forbid_overrides',
  });
  preservePolicy('provenance', provenance, {
    'source',
    'identifier',
    'extension',
  });
  final diagnostics = List<String>.unmodifiable(warnings);
  return LegacyPromptBlockRead(
    PromptBlock(
      id: id,
      promptProfileId: promptProfileId,
      kind: normalizedKind,
      name: (json['name'] ?? '').toString(),
      enabled: json['enabled'] != false,
      content: (json['content'] ?? '').toString(),
      role: _text(json['role']),
      placement: PromptBlockPlacement(
        anchor: placement['anchor']?.toString(),
        injectionPosition: _integer(placement['injectionPosition']),
        depth: _integer(placement['depth'] ?? placement['injectionDepth']),
      ),
      activation: PromptBlockActivation(
        generationTriggers: _strings(
          activation['generationTriggers'] ?? activation['injectionTrigger'],
        ),
      ),
      priority: PromptBlockPriority(
        sortOrder: _integer(priority['sortOrder'] ?? priority['order']) ?? 0,
        injectionOrder: order,
      ),
      protection: PromptBlockProtection(
        locked: protection['locked'] == true,
        forbidOverride:
            protection['forbidOverride'] == true ||
            protection['forbid_overrides'] == true,
      ),
      provenance: PromptBlockProvenance(
        source: (provenance['source'] ?? 'local').toString(),
        identifier: _text(provenance['identifier']),
        extension: provenance['extension'] == true,
      ),
      extensions: {
        if (legacy.isNotEmpty) 'legacy_v1': legacy,
        if (diagnostics.isNotEmpty) 'migration_warnings': diagnostics,
      },
    ),
    diagnostics,
  );
}

/// Historical editor sections are input only, never a new persisted model.
LegacyPromptBlockRead readLegacyPromptSection({
  required Map<String, dynamic> json,
  required String id,
  String? promptProfileId,
}) {
  final order = _integer(json['order']) ?? 0;
  final raw = <String, dynamic>{
    'kind': json['type'],
    'name': json['name'],
    'enabled': json['enabled'],
    'content': json['content'],
    'role': json['role'],
    'placementPolicy': {
      'anchor': json['injectionPosition'] == 1 ? 'absolute' : 'relative',
      'injectionPosition': json['injectionPosition'],
      'depth': json['injectionDepth'],
    },
    'priorityPolicy': {'sortOrder': order, 'injectionOrder': order},
    'provenance': {'identifier': json['identifier']},
    for (final entry in json.entries)
      if (!_sectionKeys.contains(entry.key)) entry.key: entry.value,
  };
  return readLegacyPromptBlock(
    json: raw,
    id: id,
    promptProfileId: promptProfileId,
  );
}

const _blockKeys = {
  'id',
  'promptProfileId',
  'kind',
  'name',
  'enabled',
  'content',
  'role',
  'placementPolicy',
  'activationPolicy',
  'priorityPolicy',
  'protectionPolicy',
  'provenance',
  'isMarker',
};
const _sectionKeys = {
  'type',
  'name',
  'enabled',
  'content',
  'order',
  'role',
  'identifier',
  'injectionPosition',
  'injectionDepth',
};

Map<String, dynamic> _map(Object? value) {
  if (value == null) return {};
  if (value is Map) return Map<String, dynamic>.from(value);
  throw const FormatException('Prompt policy must be an object');
}

String? _text(Object? value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

int? _integer(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null) return parsed;
  }
  throw const FormatException('Prompt order or depth must be an integer');
}

List<String> _strings(Object? value) {
  if (value == null) return const [];
  if (value is! List) {
    throw const FormatException('Prompt triggers must be a list');
  }
  return value
      .map((item) => item.toString().trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}
