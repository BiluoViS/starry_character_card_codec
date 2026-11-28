<p align="center">
  <img src=".github/assets/starry-logo.png" alt="Starry logo" width="120" height="120">
</p>
<h1 align="center">Starry Character Card Codec</h1>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

A Dart library for importing and exporting character cards and worldbooks. It supports PNG, JSON, CharX, and `.starry` character packages, as well as SillyTavern worldbook JSON.

## Quick start

Use Dart 3.9.2 or later. Clone this repository, [Starry Domain Entities](https://github.com/allenvissong-source/starry_domain_entities), and [Starry Prompt Compiler](https://github.com/allenvissong-source/starry_prompt_compiler) into the same parent directory, keeping their repository names. Run `dart pub get` in this repository.

Add this package as a local dependency in your Dart project, then import `CardParseService` and `CardExportService` from its public library:

```dart
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
```

## License

[Apache 2.0](LICENSE)
