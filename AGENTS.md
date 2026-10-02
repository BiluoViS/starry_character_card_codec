# AGENTS.md — starry_character_card_codec

角色卡与世界书的格式编解码层。负责 **字节 ↔ 领域模型** 的双向转换,覆盖
PNG chara chunk、CharX、JSON,以及自包含的 `.starry` 包格式。

**宿主无关**:无 Flutter、无 Riverpod、无数据库。持久化、事务、ID 重映射、
资产写盘留在宿主用例里。

## 1. 架构边界

- **`schema/` 是 `.starry` 包契约的主真源**,`decode/` 与 `encode/` 共享它。
  改格式先改 schema,不要在两侧各写一份字段列表。
  **一处已知例外**:manifest 的 10 个键名不在 `schema/`,两侧各写一份;
  各 JSON 正文 encode 走 `toJson()`,decode 却是手写读取器
  (`:460-462` 的注释自承在 "re-implement field reading")。
  **给实体加字段会出现写侧自动带上、读侧静默丢失**——改 manifest 或实体字段时
  务必两侧都看。
- **不做持久化副作用**:解码产出模型,编码消费模型;落盘、建索引、分配 ID
  都是宿主的事。
- 依赖方向:`starry_domain_entities` + `starry_prompt_compiler` → 本包。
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

**两条主解码路径都做 SillyTavern 方言转换**,不要以为内嵌路径跳过了归一化 ——
`card_parse_service.dart` 的 `_normalizeWorldBookJson` 对两者调用同一套
`normalizeWorldBookEntries`,**条目级翻译结果相同**
(见 `card_parse_service.dart:264-268` 的注释)。

已知的三处差异,都不是"丢字段":

1. **诊断信息**:`warnings` 是可选参数,内嵌路径不传,因为
   `ParsedCharacterPackage` 还没有 warnings 字段。丢的是翻译过程的告警。
   要补的话是给返回类型加诊断通道,不是改翻译逻辑。
2. **空 entries 短路**:内嵌路径对空 `entries` 额外返回 `null`(`:115-119`)。
3. **第三条路径**:`_translateEmbeddedWorldbookDialect`(`:638-654`)书级字段
   原样透传,容错落在下游裸 `as int?` 上,与 `_pickInt` 不等价。

`talkativeness` 已收敛到 `starry_domain_entities` 的单一公开纯函数
`parseTalkativeness`,两条解析路径(`card_parse_service` 与
`canonical_character_package_parse_service`)都改调它,不再各自重复实现。
`depth_prompt` 仍在两条路径里分别处理 —— 这是现在唯一仍在的重复,清理前先
逐项确认两条路径行为一致(包括错误分支),不一致就先对齐再合并。

## 3. 可清理项

- `decode_utils.dart` 的六个符号(`extractPngTextChunk`、`decodeJsonObject`、
  `mapOrNull`、`coerceBoolOrNull`、`looksLikeImage`、`extensionFromFileName`)
  已从公共 barrel 移除导出(跨七仓确认无包外调用方)。它们仍为 `src/decode/`
  内跨文件共享,故不加前导下划线(Dart library 私有会破坏包内跨文件引用);
  测试经 `package:.../src/decode/decode_utils.dart` 直接导入。
  (注意:`position` 解析在整条链路上有四套互不等价的实现,
  详见 `starry_domain_entities/AGENTS.md` 第 2 节——动它之前先读那一节。)

## 4. 验证

```powershell
dart analyze
dart test
dart format --set-exit-if-changed .
```

三条当前全绿(无 issue、66 用例全过、10 文件 0 changed；前提是本仓的 format 改动已提交)。
CI 不检查本包格式(详见 `starry_prompt_compiler/AGENTS.md` 第 4 节),
提交前自己跑。

**格式相关改动必须有往返测试**:`decode(encode(x)) == x`。字节格式的缺陷
很难靠 review 发现,只能靠往返断言。

改动影响上层时回 `starry_injection_service` 和主工程验证。

## 5. 约定

- 格式是对外契约。改字段、改默认值、改容错行为都要在交付说明里写清:
  旧文件还能不能读、新文件旧版本能不能读。
- 不写墓碑注释,不为假想未来预埋兼容分支;**已确认的真实外部格式兼容除外**,
  保留时写清依赖谁、为什么、什么条件下可以删。
- 不在工作区根目录 `D:\Starry-1.07` 下创建任何文件,规则见根目录 `AGENTS.md`。
