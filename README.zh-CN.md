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

`StarrySkillPackageCodec` 导入 Skill 目录并在 `.starry` 往返中保留宿主装载元数据。Forge 路径声明在 `SKILL.md` frontmatter 中使用单行 JSON 数组或对象。

CCv3 `group_only_greetings` 在角色卡及 `.starry` 导入导出中独立保留，不与备用开场白混用。

JSON、PNG 和 CharX 角色卡的 `creator_user_id` 保存声明的账号身份，`creator` 仅是署名，不作为账号 ID。署名优先读取结构化的 `extensions.starry_asset_attribution`。只有署名的卡片仍可读取并往返，不臆造账号身份；这些字段是文件元数据，不是账号归属证明。

PNG 文本提取对截断的 chunk 头、正文和 CRC 存储区抛出 `FormatException`。仍接受占位 CRC 值；缺少关键词分隔符或值为空的文本 chunk 不匹配。

`.starry` 包保留条件定义、条目资格、投射身份和固定世界书正文。通用角色卡仅内嵌无需 Starry 资格检查的条目；独立世界书导出保留全部条目。

本地联调时，将依赖仓库克隆到同级目录，把 [`pubspec_overrides.yaml.example`](pubspec_overrides.yaml.example) 复制为 `pubspec_overrides.yaml`，再运行 `dart pub get`。覆盖文件不会提交到 Git。

发布依赖变更时，按 compiler → entities → codec 的顺序发布，并将下游 Git ref 更新到已发布的依赖提交。

## 许可证

[Apache 2.0](LICENSE)
