/// Pure-Dart codec for Starry character cards and world books.
///
/// This package converts import/export bytes to and from the domain data models
/// defined in `starry_domain_entities`. It performs no persistence, no database
/// access and no ID remapping; all such orchestration stays in the host app.
///
/// Modules:
/// * `schema` — the single source of truth for the `.starry` package contract
///   (constants, manifest validation) shared by decode and encode.
/// * `decode` — parsers turning PNG/CharX/JSON/`.starry` bytes into models.
/// * `encode` — writers turning models/drafts into PNG/CharX/JSON/`.starry`
///   bytes, reusing the same schema contract.
library;

export 'src/decode/canonical_character_package_parse_service.dart';
export 'src/decode/card_parse_service.dart';
export 'src/decode/bounded_exchange_input.dart' show ExchangeLimits;
export 'src/decode/exchange_asset_probe.dart';
export 'src/decode/exchange_probe_prefix.dart';
export 'src/decode/legacy_prompt_preset.dart';
export 'src/decode/sillytavern_worldbook_dialect.dart'
    show normalizeExternalWorldInfoPosition;
export 'src/encode/card_export_service.dart';
export 'src/encode/zip_archive_encoder.dart' show encodeZipArchive;
export 'src/schema/starry_package_schema.dart';
export 'src/schema/starry_skill_archive.dart' show StarrySkillPackageCodec;
export 'src/schema/starry_collection_archive.dart';
