# AGENTS.md — starry_character_card_codec

角色卡与世界书的格式编解码层。负责 **字节 ↔ 领域模型** 的双向转换,覆盖
PNG chara chunk、CharX、JSON,以及自包含的 `.starry` 包格式。

**宿主无关**:无 Flutter、无 Riverpod、无数据库。持久化、事务、ID 重映射、
资产写盘留在宿主用例里。

## 1. 架构边界

- **`schema/` 是 `.starry` 包契约的主真源**,`decode/` 与 `encode/` 共享它。
  改格式先改 schema,不要在两侧各写一份字段列表。
  `StarryCharacterManifest` 统一字符包清单的读取、写入与引用集合验证。
  Character 与 Worldbook 规范正文使用 entities 的读取器；修改资产字段时，
  同步覆盖其 `fromJson`、`toJson` 和字段往返测试。
- **不做持久化副作用**:解码产出模型,编码消费模型;落盘、建索引、分配 ID
  都是宿主的事。
- 依赖方向:`starry_domain_entities` → 本包；不依赖 Dart 编译器。
  反向依赖禁止。

## 2. 内嵌世界书:归一化是设计,不是缺陷

角色卡里的 `character_book` 会被**转成 Starry 自己的世界书格式**,原始的内嵌
形态不保留。这是有意的设计取舍:导入后世界书作为独立实体被管理,再靠
`WorldbookBindingReferenceType.embedded` 标记记住"它是随卡一起来的"
(`canonical_character_package_parse_service.dart:50-57`、`:220` 写入)。

**导出时据此还原的逻辑不在本包**,而在前端
`starry/lib/features/import/data/services/card_export_service.dart:166-184`
的 `_characterBookWorldbook`。本包的 `exportCharacterJson`
(`encode/card_export_service.dart:167-177`)只被动接收调用方给的书 ——
往返闭环跨了两个仓,不要以为在 codec 内部就能读全。

两类角色解析器共用 `normalizeExternalCharacter` 与
`normalizeExternalWorldbook`。内嵌书与独立书共用条目翻译和 warnings，
空内嵌书也作为已提供的资产保留。显式空正文及有意义的空白不被根对象
的 V1 字段覆盖或裁去；字段缺省才应用别名。

外部 ST 数字位置、历史别名及大小写空白变体在文件边界归一化。
`.starry` 使用规范资产读取器，位置只接受八种精确拼写；不能再次执行
ST `order` 的方向转换。数字 ID、vectorized 原始形状、outlet 和未知
扩展通过实体转换保全，不把 UUID 行 ID 当成外部数字 ID。

`talkativeness` 已收敛到 `starry_domain_entities` 的单一公开纯函数
`parseTalkativeness`,两条解析路径(`card_parse_service` 与
`canonical_character_package_parse_service`)都改调它,不再各自重复实现。
`depth_prompt` 的文件解码共用 `readCharacterDepthPrompt`：接受 SillyTavern
扩展的 `prompt` 对象、Starry 的 `text` 对象和旧卡的纯字符串；只用 trim 判空，
不裁正文。SillyTavern 1.13.4 写卡时也保留正文，运行时才裁去首尾空白。

## 3. 可清理项

- `decode_utils.dart` 的六个符号(`extractPngTextChunk`、`decodeJsonObject`、
  `mapOrNull`、`coerceBoolOrNull`、`looksLikeImage`、`extensionFromFileName`)
  已从公共 barrel 移除导出(跨七仓确认无包外调用方)。它们仍为 `src/decode/`
  内跨文件共享,故不加前导下划线(Dart library 私有会破坏包内跨文件引用);
  测试经 `package:.../src/decode/decode_utils.dart` 直接导入。
  规范位置规则见 `starry_domain_entities/AGENTS.md` 第 2 节。

## 4. 验证

```powershell
dart analyze
dart test
dart format --set-exit-if-changed .
```

验证以当前命令结果为准。GitHub Actions 已停用；本地完成格式检查。

**格式相关改动必须有往返测试**:`decode(encode(x)) == x`。字节格式的缺陷
很难靠 review 发现,只能靠往返断言。

改动影响上层时回 `starry_injection_service` 和主工程验证。

## 5. 约定

- 格式是对外契约。改字段、改默认值、改容错行为都要在交付说明里写清:
  旧文件还能不能读、新文件旧版本能不能读。
- 不写墓碑注释,不为假想未来预埋兼容分支;**已确认的真实外部格式兼容除外**,
  保留时写清依赖谁、为什么、什么条件下可以删。
- 临时产物放系统临时目录，正式交付遵守工作区 `AGENTS.md`。
