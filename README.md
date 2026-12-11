<p align="center">
  <img src=".github/assets/starry-logo.png" alt="Starry logo" width="120" height="120">
</p>
<h1 align="center">Starry Character Card Codec</h1>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

A Dart library for importing and exporting character cards and worldbooks. It supports PNG, JSON, CharX, and `.starry` character packages, as well as SillyTavern worldbook JSON.

## Quick start

Use Dart 3.9.2 or later. Clone this repository and `starry_domain_entities`
alongside it, then run `dart pub get`. The local dependency uses the sibling
path declared in `pubspec.yaml`; this codec does not depend on the compiler.

Add this package as a Git dependency pinned to a published commit in your Dart project, then import `CardParseService` and `CardExportService` from its public library:

```dart
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
```

`encodeZipArchive` writes standard ZIP archives on Dart and Web and is shared by package and workspace exports.

`StarrySkillPackageCodec` imports Skill directories and preserves hosted loading metadata through `.starry` round trips. Forge path declarations use single-line JSON arrays or objects in `SKILL.md` frontmatter.

CCv3 `group_only_greetings` is preserved through card and `.starry` imports and exports as a separate list from alternate greetings.

In JSON, PNG and CharX cards, `creator_user_id` carries the declared account identity; `creator` is a display credit, not an account ID. Structured `extensions.starry_asset_attribution` takes precedence for attribution. Cards with only a display credit remain readable and round-trip without inventing an identity. These fields are file metadata, not proof of account ownership.

PNG text extraction rejects truncated chunk headers, payloads and CRC storage with `FormatException`. Placeholder CRC values remain accepted; text chunks without a keyword separator or with an empty value do not match.

`.starry` packages preserve lore conditions, entry qualification, projections and pinned worldbook content. Portable character cards include only embedded entries that require no Starry eligibility checks; standalone worldbook exports retain all entries.

Publish entities before the codec. Git distribution manifests must replace
local paths with real published commits; local verification does not update
those release references. Parser clocks are injectable `DateTime Function()`
callbacks, independent from the Dart execution engine.

## License

[Apache 2.0](LICENSE)
