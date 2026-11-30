<p align="center">
  <img src=".github/assets/starry-logo.png" alt="Starry 标志" width="120" height="120">
</p>
<h1 align="center">Starry Character Card Codec</h1>
<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

用于导入和导出角色卡与世界书的 Dart 库。支持 PNG、JSON、CharX 和 `.starry` 角色包，以及 SillyTavern 世界书 JSON。

## 快速开始

使用 Dart 3.9.2 或更新版本。克隆本仓库。依赖固定到 `pubspec.yaml` 中记录的 Git 提交。

将本仓库添加为 Dart 项目的 Git 依赖，固定到已发布提交后，通过公共入口使用 `CardParseService` 和 `CardExportService`：

```dart
import 'package:starry_character_card_codec/starry_character_card_codec.dart';
```

`encodeZipArchive` 在 Dart 和 Web 上写出标准 ZIP，供资源包与工作区导出共同使用。

本地联调时，将依赖仓库克隆到同级目录，把 [`pubspec_overrides.yaml.example`](pubspec_overrides.yaml.example) 复制为 `pubspec_overrides.yaml`，再运行 `dart pub get`。覆盖文件不会提交到 Git。

发布依赖变更时，按 compiler → entities → codec 的顺序发布，并将下游 Git ref 更新到已发布的依赖提交。

## 许可证

[Apache 2.0](LICENSE)
