<p align="center">
  <img src=".github/assets/starry-logo.png" alt="Starry 标志" width="120" height="120">
</p>
<h1 align="center">Starry Character Card Codec</h1>
<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

用于导入和导出角色卡与世界书的 Dart 库。支持 PNG、JSON、CharX 和 `.starry` 角色包，以及 SillyTavern 世界书 JSON。

## 快速开始

使用 Dart 3.9.2 或更新版本。将本仓库与 [Starry Domain Entities](https://github.com/allenvissong-source/starry_domain_entities)、[Starry Prompt Compiler](https://github.com/allenvissong-source/starry_prompt_compiler) 克隆到同一父目录，保留仓库名。在本仓库运行 `dart pub get`。

将本仓库添加为 Dart 项目的本地依赖后，通过公共入口使用 `CardParseService` 和 `CardExportService`：

```dart
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
```

## 许可证

[Apache 2.0](LICENSE)
