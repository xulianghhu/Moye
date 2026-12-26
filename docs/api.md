# Rust 接口与桥协议 v1

墨叶 `1.7.0`（构建 22）开发版（未发布）与 `1.6.2`（构建 21）正式版均使用 **ABI 1**。标注「开发版」的请求和字段需配套的开发版桥。产品版本、桥协议、[书稿格式](#可编辑书稿开发版)和[成书保版](#成书保版)中的 PDF 格式标记相互独立；旧创建者标识里的 `1.6` 不是本版产品号。

入口：[共享类型](../engine/crates/moye-model/src/lib.rs) · [会话](../engine/crates/moye-layout/src/lib.rs) · [C 头文件](../engine/crates/moye-bridge/include/moye.h)。从仓库根目录运行 `cargo build --manifest-path engine/Cargo.toml --release --locked -p moye-bridge`。库名 `moye_bridge`，桌面及 Android 使用对应目标的 `.dll`、`.dylib` 或 `.so`；iOS 链接对应架构的静态库并保留三个导出符号。宿主负责平台构建和装载，Rust 不依赖 Flutter。

## Rust

`moye_model::Document { title: String, author: String, blocks: Vec<Block> }` 按阅读顺序存储，一段一块，不含 CR/LF、空段或纯空白段。`Block { text: String, kind: BlockKind, level: u8 }`：`paragraph`（默认）、`heading`（须指定 1–6 级）、`verse`（诗）、`lyric`（词）、`note`（注释段）；非标题 `level` 为 0。行内夹注保留原括号。导入端可用 `Block::paragraph(text)`、`Block::heading(level, text)`。

`moye_layout::LayoutSession::new(document, options) -> Result<LayoutSession, LayoutError>` 消费文档，`document()` 借用当前排印稿，`options()` 返回当前参数。`page(index) -> Option<Page>`、`locate(SourcePosition) -> Result<usize, LayoutError>` 和 `reconfigure(LayoutOptions) -> Result<(), LayoutError>` 均需可变借用。`pages()` 从第 0 页起逐页返回 `Page`，无需先计算总页数，导出不要做全书 `collect`。`progress()` 和 `locate_if_ready(SourcePosition) -> Result<Option<usize>, LayoutError>` 不触发排版；后者对有效但尚未排到的位置返回 `None`，非法字节位置仍报错。文档和页面类型均在 `moye-model`。

Rust 排印、成书和导出内部的坐标统一对应 `document()`。`source_document()` 借用已应用删改、未作文字处理的原稿；`source_position`、`source_range` 将当前排印稿的点、区间换成原稿坐标，`locate_source` 按原稿坐标定位。**桥已完成这层映射**，Dart 不需要也不应反推。`LayoutOptions` 新字段默认关闭，Rust 结构体字面量可用 `..Default::default()` 补齐。

`LayoutSession::new_with_copyright_ranges(document, options, chapter_flow, ranges)` 接收 `Vec<Range<usize>>`：每个独立版权页或章节对应导入完成后 `document.blocks` 的一个零基半开范围。须升序、非空、不交叠且不越界，相邻单元不合并，否则报 `InvalidCopyrightRanges`。`skipped_copyright_units()` 只统计当前实际隐藏的独立单元。未提供范围的构造器不推断正文内容。

文件导入后用 `LayoutSession::new_imported_with_notes(input.document, options, chapter_flow, input.copyright_ranges, input.s2t_applied, input.note_anchors)`。`ImportResult.note_anchors` 是按原稿位置升序、不重叠的 `Vec<NoteAnchor>`。`source` 含完整括号；同一对的 `pair` 相同，仅在本书中有效，不能当作印出的数字或数组下标；`definition` 区分释文。`pair:None` 表示该处为未确认的链接，不参与文字猜配。原 `new_imported` 等价于传空数组，仅保留文字配对。`open_file` 和 CLI 自动传递，不增加桥字段。

`ImportResult.s2t_applied` 表示导入的文字已经过简转繁，不是对繁简字形的猜测。不接收此参数的构造器按未转换的原稿处理。`session.s2t_applied()` 返回当前排印稿的状态，供文字 EPUB 写出。此状态不属于 `Document` 或 `LayoutOptions`，不能通过桥请求指定。

[会话编辑](../engine/crates/moye-layout/src/edit.rs)：`remove(index: usize, column: Option<u16>)`、`remove_columns(start: (usize, u16), end: (usize, u16))`、`remove_pages(ranges: impl IntoIterator<Item = RangeInclusive<usize>>)`、`undo()`、`restore()` 均返回 `Result<(), LayoutError>`。选栏端点为 `(正文页号, 从右起栏号)`。`can_undo()`、`can_restore()` 分别表示可撤销最近一批、可恢复打开时的全部正文。

## C / Dart FFI

启动检查 `moye_abi_version() == 1`。`moye_request(const uint8_t *data, size_t length)` 借用一段 UTF-8 JSON，长度是字节数，不含结尾 NUL。它同步返回新分配的 NUL 结尾 UTF-8 JSON，读取后在 `finally` 里调用一次 `moye_free(response)`，不得用调用端分配器释放；输入仍由调用端管理。Dart 原生签名对应 `Uint32 Function()`、`Pointer<Utf8> Function(Pointer<Uint8>, Size)`、`Void Function(Pointer<Utf8>)`。在后台 isolate 串行驱动同一会话，不能逐字调用。

请求与响应字段用 `snake_case`，索引从 0 开始；以下 `1` 为示例，须使用 `open` 实际返回的 `session`。成功响应为 `{"ok":true,"result":{...}}`。

macOS 附加入口 `int32_t moye_scan_pdf_pages(const uint8_t *data, size_t length)` 只为显式[古籍 OCR](../app/README.md#古籍-ocr)核验只读 PDF 快照。借用完整字节至调用返回，不创建会话，不读取文字层；正数为物理页数，`-1` 拒绝墨叶成书，`-2` 为过大或结构过于复杂，`0` 为受限、损坏或核验失败。缺少入口不得继续绘制，系统解码器须使用同一快照并复核页数和复制权限。已有 JSON 调用、ABI 版本和其他端导出符号不变。

| 请求 | `result` 字段 |
| --- | --- |
| `{"op":"open","document":{"title":"示例","author":"","blocks":[{"kind":"heading","level":1,"text":"卷一"},{"text":"山川（舊注）如畫。"}]},"options":{}}` | `session` 整数句柄、`outline`（`{block,level,title}` 数组）、`progress` |
| `{"op":"open_file","path":"/books/江南小記.txt","options":{}}` | `open` 的结果，加 `title`、`author`、`warnings`（字符串数组），不回传全书正文 |
| `{"op":"save_manuscript","session":1,"path":"/books/校本.moye","book":{}}` | 开发版：[保存书稿](#可编辑书稿开发版)，成功返回 `path`；不覆盖任何已有文件 |
| `{"op":"open_manuscript","path":"/books/校本.moye"}` | 开发版：同 `open_file` 的普通稿结果，另返 `manuscript:{options,book,editor}`，不套用宿主当前设置 |
| `{"op":"export","session":1,"format":"pdf","path":"/books/新书.pdf","fonts_dir":"/fonts"}` | `path`、实际 `pages`、`warnings`（字符串数组）；`format` 可选 `pdf`、`epub` 或 `html`，带 `book` 时另有 `body_pages` |
| `{"op":"export_start","session":1,"format":"pdf","path":"/books/新书.pdf","fonts_dir":"/fonts","book":{}}` | 与 `export` 同参；只返回本次写出的 `job`，见[单本进度与停止](#单本进度与停止) |
| `{"op":"export_poll","session":1,"job":2}` | `job,done` 和进度字段；成功终态带 `output`，取消或失败走标准错误响应 |
| `{"op":"export_cancel","session":1,"job":2}` | `accepted` 表示是否接受停止请求，仍须轮询收尾 |
| `{"op":"page","session":1,"index":0}` | `page`（超过书尾为 `null`）、`progress`、`note_pairs`（全书对数）、`note_links`（本页注号热区） |
| `{"op":"book_page","session":1,"part":"body","index":0,"book":{}}` | [成书分部预览](#成书分部预览)：`part`、`page`、`progress`、`cover`、`decorations`、`links`、`verso`、`automatic_slip`、`note_pairs`、`note_links`；[按需目录](#按需目录)另有 `pending_links` |
| `{"op":"locate","session":1,"source":{"block":1,"byte":3}}` | `index` 所在页、`progress`；目录跳转用条目的 `block`、`byte`（省略时为 0） |
| `{"op":"locate_retained","session":1,"source":{"block":1,"byte":3}}` | 换参、就地校改及撤销后恢复阅读位置，返回 `index`、实际保留的原稿 `source:{block,byte}`、`progress` |
| `{"op":"sample_pages","session":1,"current":0}` | [正文样页](#正文样页)：`samples`、`checked_pages`、不变的正文 `progress` |
| `{"op":"configure","session":1,"options":{"columns":10,"font_size":30}}` | `progress`；接排会话改变智能或句读时另有 `outline`；切换[文字处理](#文字处理)时更新书目和目录。完整替换参数，校验失败保留旧状态 |
| `{"op":"set_name","session":1,"range":{"block":1,"start":0,"end":6},"enabled":true}` | `progress` 不变；给原稿中指定的字素加专名线，`false` 取消。仅正文会话，重取当前页即可 |
| `{"op":"replace","session":1,"range":{"block":1,"start":0,"end":6},"expected":"元積","text":"元稹"}` | 仅替换指定原稿区间，成功后返回更新的书目、目录、进度及编辑标志 |
| `{"op":"mark_name","session":1,"range":{"block":1,"start":0,"end":6},"expected":"元稹","enabled":true}` | 可撤销的专名线操作，`false` 去线；返回与 `replace` 相同的结构 |
| `{"op":"remove","session":1,"index":0,"column":2}` | 删除首页右数第 3 栏，省略 `column` 删整页；下列编辑均返回 `open_file` 的字段及 `can_undo`、`can_restore` |
| `{"op":"remove_columns","session":1,"start":{"index":1,"column":2},"end":{"index":0,"column":3}}` | 反选示例：从首页右数第 4 栏到第 2 页右数第 3 栏，含两端；同一端点只删一栏 |
| `{"op":"remove_pages","session":1,"ranges":[{"start":0,"end":0},{"start":2,"end":2},{"start":4,"end":7}]}` | 按修改前的正文页码一次删除 `1,3,5-8`，范围含首尾 |
| `{"op":"undo","session":1}` | 撤销最近的改字、标线或最近一批删除；以返回的 `can_undo`、`can_restore` 判断后续操作 |
| `{"op":"restore","session":1}` | 恢复本会话打开时的全部正文，两个标志均为 `false` |
| `{"op":"progress","session":1}` | `progress` |
| `{"op":"close","session":1}` | `{}`；关闭后句柄失效 |

`title`、`author` 省略时为空字符串；`options` 在打开时可省略。`LayoutOptions` 省略字段取默认值：`{"columns":11,"font_size":29.5,"punctuation":"original","half_rail":false,"smart":true,"traditional":false,"omit_copyright":false}`。栏数 1–16，字号 12–36 pt，两者乘积不超过 451；句读可选 `original` 或 `vermilion`。`smart` 控制启发式识别，不改变显式段类型。

`punctuation` 还可选 `plain`（正文白文）。`top_margin`、`bottom_margin` 指正文排字区距纸边的整数 pt，范围 50–100，均默认 65；`single_frame` 和 `hide_fishtails` 默认 `false`。框线与鱼尾用于目录和正文，目录的天头地脚、页码和热区沿用固定坐标。模板名只属于工作台，桥接层接收展开后的选项。

开发版[刻本行格](user-guide.md#刻本行格与版口)兼容增加 `grid_rows`（默认 0 关闭，开启取 10–46）、`black_mouth`、`side_double`（均默认 `false`）。例如 `{"columns":10,"grid_rows":20,"punctuation":"plain","black_mouth":true,"side_double":true}`。`side_double` 与 `single_frame` 同时为真时报 `invalid_options`，均为假时仍为四周双边。三项均随书稿的 `options` 保存，早期开发稿缺省时按上述默认值恢复，保留原 `single_frame`。`LayoutSession::grid_pitch()` 返回普通正文格距（pt），未定格或目录会话返回 `None`。不改 `Page`、`Glyph` 或 ABI 版本。

上述为桥接层省略参数时的行为。工作台会显式传入[用户排版设置](../app/README.md#快速开始)；其初始句读、版心、文字处理和封面配色与空对象不同。

`export` 和 `export_start` 的格式只有 `pdf`、`epub`、`html`。[单页 PNG 和选页长图](architecture.md#工作台书页图片)由 Flutter 取整页后绘制或拼接，不传 `format:"png"`。保存目录图时使用精确目标，不传 `defer_targets:true`。

`open` 和 `open_file` 可在请求**顶层**传 `chapter_flow:true`，例如 `{"op":"open_file","path":"/books/選集.txt","chapter_flow":true}`。对应 Rust `LayoutSession::new_with_chapter_flow(document, options, true)`。同级篇目接排和朱色书名线不依赖 `smart`，同时开启 `smart` 才启用卷篇、诗词题署、注评与校本书签，详见[排版规范](typography.md)。省略或传 `false` 与 `LayoutSession::new` 一致，保留原始标题、一级标题强制另页和原有书名号显示。该策略不属于 `options`，换参、编辑、撤销、恢复与导出均沿用打开时的选择。

`progress` 为 `{"ready_pages":0,"total_pages":null}`，`null` 表示未排到末页，不是 0。错误示例 `{"ok":false,"error":{"code":"invalid_source","message":"…"}}`；另有 `invalid_request`、`invalid_document`、`invalid_options`、`unknown_session`、`internal`，不可把失败当作空页。

## 可编辑书稿（开发版）

`{"op":"open_preview","session":1}` 在内存中复制当前稿，返回独立普通稿句柄和原有书目、分层信息。副本保留校改后的原字、图文定位、评点和显隐选择，只与来源共享不可变图片资源；不复制撤销栈、原书访问授权或已排页界。详细排版仅在该会话试排，取消或应用后 `close`，不经临时文件。保版稿拒绝此操作。

仅开发版提供，沿用 ABI 1。工作台将 `.moye` 交给 `open_manuscript`，不经过导入器或 `open_file`，不重读来源文件。`save_manuscript` 必须传入本稿的 `book`，`options` 和 `chapter_flow` 取自同一个正文会话；保版返回 `read_only_edition`，在途生成期间拒绝访问。保存不消耗当前撤销栈。重开建立新句柄，尚无撤销或恢复记录。

仅手编和 OCR 入队稿在保存请求顶层附 `editor:{"text":"# 卷一\n甲乙","suspect_columns":[{"block":1,"start":0,"end":3}],"collation_notes":"校记"}`。`text` 是未转换的全文编辑框，含换行和标题前缀，须与现稿逐段相符。疑栏与校记可缺省；疑栏是有序不重叠的原稿 UTF-8 半开区间。重开时 `manuscript.editor` 另有原字 `title`、`author`、`headings`（每项 `[块号,层级,前缀长度]`，前缀仅含 ASCII `#`、空格及制表符）。普通重排稿 `editor:null`，不把正文传回宿主。

文件头为 ASCII `MOYE-MANUSCRIPT 1 <crc32>\n`，紧接 UTF-8 JSON，`crc32` 是对原始 JSON 字节计算的八位小写十六进制校验码，仅用于发现损坏。载荷限 128 MiB、30 万段，含 `document`、`source_s2t`、`chapter_flow`、`copyright_ranges`、`note_anchors`、`names`（有线字素的原稿 `SourcePosition` 数组）、`options`、`book` 和可选编辑数据 `editor`。独立格式版本与产品版本无关；拒绝未知版本及不能解释的顶层字段，不能忽略新字段后再写回。错误包括 `unsupported_manuscript`、`invalid_manuscript`、`manuscript_limit`、`manuscript_io` 和 `already_exists`。

开发版书稿另存 `flow:{"starts":[[{"block":0,"byte":3},"lower"]],"paragraphs":[[1,{"layer":"gloss","keep_next":false}]],"canon_only":false}`。起点为原稿字素首字节，段规则为原稿块号，两表严格升序且不存默认项；旧稿缺 `flow` 时自动排版、经注疏合读。`load_flow_settings` 在注册新句柄前校验，不写入撤销记录。只看经文时文件仍含完整的注疏原字。

`flow_choice` 与 `set_flow` 同 `replace` 传 `session,range,expected`；前者返回 `choice,heading`，后者传 `choice:{"start":"lower","paragraph":{"layer":"canon","keep_next":false}}`。`start` 为 `auto/column/lower/page/leaf`，`layer` 为 `auto/canon/gloss/commentary`。`set_canon_only` 传 `session,enabled`，只切换阅读和导出视图，不入撤销。两种修改同 `replace` 回包；有手工注疏或只看经文时，开稿与修改回包均附 `reading:{canon_only,hidden_blocks}`，宿主删除时须保留隐藏段。空背的 `reserved_source` 指向后续正文，定位跳过空面。

## 文字处理

```json
{"op":"configure","session":1,"options":{"traditional":true,"columns":10,"font_size":30}}
```

`open`、`open_file`、`configure` 均接受 `options.traditional`。开启后离线按段简转繁，正文、夹注、自动书名作者、题签、版心、目录和导出同源；`book.title`、`book.author` 等手填覆盖照录。关闭直接使用保留的原稿，不作反向转换。原件、句读选项和撤销记录不因转换而改变。词组、专名和多义字仍须校对。不能逐字对应时返回 `source_mismatch`，不提交改动。

`open_file` 与 CLI 的 `--traditional` 对[核验通过的已转换文字 EPUB](architecture.md#编辑与定位)不再查词，开启时提示「未重复转换」。书目、标题、正文和夹注都以成品中的文字为准，原文锚点指向**该书中**的 UTF-8 字节。换参、删改、撤销、关闭转换再导出均保留已转换状态。只写正文和带 `book` 的文字 EPUB 遵循同一规则，不含转换前的原稿或删除记录。

普通 EPUB、自出保留原字的文字版和无标记的旧开发稿仍按开关处理。标记与书目或页面不符时另有警告。已转过的旧稿请关闭简转繁，或从转换前的原稿重新导出；字形本身无法区分「原稿本来如此」与「已转过一次」。

`open_file` 保留导入器在最终原稿上标明的独立版权页或章节，`options.omit_copyright:true` 才跳过这些单元。仅有版权标题、年份或引述「未经许可不得翻印」的考据文字不构成独立版权页，声明和序文混排时也保留。手编稿 `open` 和没有识别范围的文档不删字。可与 `traditional` 组合；过滤生效时 `warnings` 增加跳过的单元数。过滤掉唯一的章节标题时，目录改列书名并提示。跨隐藏块删页或删栏保留被过滤单元，关闭过滤可再次看到它们。打开、切换或删除将导致可见正文为空时返回 `would_empty_document`，不改变原会话。

开启处理的手稿 `open` 和处理开关改变的 `configure` 另返 `title`、`author`、`warnings`、`outline`，应用须一起替换旧值；未返回时沿用当前值。`configure` 不消耗 `can_undo`、`can_restore`，不重开文件。换参前记住正文原稿锚点；成功后丢弃旧页、目录页局部偏移、选区及热区，调用 `locate_retained` 再取页，按返回的 `source` 更新锚点。Rust `LayoutSession::locate_retained` 对仍可见的位置不作改动；被隐藏时返回后续第一个可见块首，无后续才取最后一个可见块首，不回退整书首页。印刷目录可按可印 `outline` 的原稿 `{block,byte}` 重找条目。删除、撤销或恢复后不能沿用旧锚点。

目录和注号跳转仍用严格的 `locate`，对隐藏块内的有效位置报 `hidden_source`。两种定位都对越界块、越界或非 UTF-8 字符边界的字节报 `invalid_source`，不猜测位置。

## 页面与定位

`Page {index,width,height,glyphs}` 的 `glyphs` 按原文阅读顺序排列。`Glyph` 中 `text` 是排印稿的完整字素簇，正文 `source:{block,start,end}` 为当前删改后**原稿**块内 UTF-8 **字节**半开区间，非 Dart UTF-16 下标；跳转传 `source:{block,byte:start}`。`byte` 必须小于块的字节长度且在字符边界上。字形、注号两端、朱印原文位置、书签和待排目标均用原稿坐标；例如 `㓆` 转为 `𠗣` 后仍占原稿的 3 字节，不是 4 字节。

`column` 为从右起栏号，`x` 是字框水平中心，`y` 为顶边，`advance` 为纵向步进，`font_size` 为字号，均以左上为原点、向右向下为正、单位 pt。`kind` 为排版后的段类型，`lane` 为 `main`、`gloss_right` 或 `gloss_left`。不要通过文本长度重新求位置或对 `glyphs` 排序。预览与导出都使用这些坐标。

`wood`（ABI 1 新增布尔值）表示优先使用 `InkWood` 字库，`vermilion` 只决定是否标朱。标题正文、题注和普通正文即便出现同一符号，所用字库也可能不同，绘制端不要按段类型或字符重新推断。`wave` 标书名或篇题波浪线；`name_line`（可选，缺省 `false`）标专名直线；`hidden` 不显示，但须保留文字层和原文位置。

`options.title_wave` 默认为 `false`。`LayoutSession::set_name(SourceRange, bool)` 和 `set_name` 请求采用当前删改后**原稿**单块内非空 UTF-8 半开区间；两端须为完整字素边界。加线只接受字母、汉字等文字和间隔号 `·`、`・`，分段标记由宿主分开提交。无效位置报 `invalid_source`，不完整字素或无效内容报 `invalid_name`，保版拒绝 `read_only_edition`。线条不占步进，不进入 `Document`、目录和书签，按原稿位置随校改和恢复移动，换参不丢失。重新导入原件后须重新标记；开发版可另存书稿后再打开。

`upright`（可选，缺省 `false`）表示使用预制字形的原方向，不再顺时针旋转 90°。横排注号中采用竖排字形制备的括号使用此标志，按字面宽度居中、基线为 `y + font_size / 2`。不改变源字、注号热区和跳转协议。

### 正文样页

普通稿可在首屏后单独请求 `sample_pages`。例如《江南小記》单栏排印，当前在正文首页时，`result` 为：

```json
{"samples":[{"kind":"gloss","index":2,"source":{"block":2,"byte":36}}],"checked_pages":8,"progress":{"ready_pages":1,"total_pages":null}}
```

只查**开篇前 8 页和已经排到的正文**，不足 8 页查到书尾。`checked_pages` 是从正文首页起检查过的页数，不是已排页数或总页数。查询不推进 `progress`，不解析[待排目录](#按需目录)的目标。翻到远页后可再查；空数组只表示检查范围内没有可跳转的样页。

按 `notes`（校本注释层或显式注释段）、`gloss`（夹注左右行）、`poetry`（诗或词主行）的顺序，各取首个可见、非空白字素。题序、说明、集评等其他小字层不是注释；题内小字和横排注号不是夹注。不同类别可以同页，各有自己的锚点。`current` 只用于排除当前零基正文页，不会为它取页；命中时省略该类，不顺延。非正文时可省略此字段，不传 `null`。

Rust `LayoutSession::sample_pages()` 返回 `SamplePages`，各类为 `Option<SamplePage>`，含正文 `index` 和排印稿 `source`。桥排除当前页并换回**原稿** UTF-8 坐标。点击时保存原分部与阅读位置，按 `index` 取 `page` 或 `book_page` 的 `body`，用 `source` 定位字素。换参、删改、撤销或恢复后重新查询。样页不增加输出页；旧请求和响应不变。

### 校本导航与朱印

`LayoutSession::outline()` 是 `open`、`open_file`、编辑和相关换参返回的显示目录。条目在原有 `{block,level,title}` 上可多出 `byte`（默认 0）、`bookmark_only`（默认 false）。例如 `{"block":4,"level":3,"title":"注釋","byte":14,"bookmark_only":true}` 指向块内第一条释文，供导航但不印入目录。同一栏可有多个标题，题签、署名及配对注号会影响显示题名；不要用题名查找原文。`Document::outline()` 仍只读原始标题。换参响应没有 `outline` 时沿用当前列表。

`LayoutSession::stamps(&Page) -> Vec<Stamp>` 对应 `page` 和 `book_page` 的 `result.stamps`（无朱印时省略）。每项 `{x,y,width,height,stroke_width,glyphs}` 表示朱色矩形边框及框内已定位的字，坐标为平移后的左上角 pt。只在正文注评开头绘制，非原文，不纳入复制、选择、删改或文字层。`page.glyphs` 仍按输入逐字素给出，包括隐藏的卷篇编号、书名号及分阕空白。文稿导出的 PDF、EPUB 和 HTML 中的朱印为轮廓，文件导航保留同一段内的不同书签，按排印稿和拼版后的实际字位跳转；文件内部标识不作原稿锚点使用。

### 注号往返

`LayoutSession::note_pairs(&self) -> usize` 和 `note_links(&self, page: &Page) -> Vec<moye_model::NoteLink>` 对应 `page` 响应在 `result` 下新增的两个字段。`smart:false` 时为 `0`、`[]`。无注号页和书尾以外的页返回空数组；`open` 和编辑响应不增加字段。

`NoteLink { source: SourceRange, target: SourcePosition, definition: bool, x, y, width, height }`：`source` 包含本端注号及括号，`definition:true` 表示本端是释文；`target:{block,byte}` 指向另一端号首。矩形左上角与宽高均为 pt。使用本会话当前正文页取热区，半版拼版应先平移页副本再取热区。注号原字素已经横向紧排、标朱，不要再画一遍。相同编号不代表同一对。

显示时不求目标页。点击时调用 `locate(target)`，在目标页按块号与字节起点找到对端，**同页也可定位**。正文和完整成书写出均带双向链接：PDF 指向对端的物理页与热区左上角，文字版 EPUB 和 HTML 指向该页内按块号、字节起点生成的唯一锚点。换参或编辑后重新取页，不能沿用旧热区。

### 成书分部预览

```json
{"op":"book_page","session":1,"part":"cover","index":0,"book":{"scheme":"indigo","title":"選讀校本","author":""}}
```

`book_page` 的 `book` 省略等于 `{}`；`export` **只有传入对象**才写完整书。两者应传相同的整份选项，不能传 `null` 或数组，不继承上一次的字段。默认 `{"cover":true,"scheme":"pine","rgb":null,"title":null,"author":null,"face":"kai"}`：

- `cover:false` 不出封面，仍有印刷目录。`scheme` 可用 `gold`、`pine`、`indigo`、`sandalwood`、`celadon`、`paper`、`cinnabar`；`rgb` 可用整数 0–16777215（`0xRRGGBB`）自定底色，优先于色版，配白签。
- 开发版[纹理书衣与素纸](user-guide.md#纹理书衣与素纸)：`scheme` 另可选 `cangqing`、`yuebai`、`jiangyun`、`zhuye`。仅使用纹理时，普通稿或保版新签的 `cover.texture` 返回对应名称。`{"op":"cover_texture","scheme":"cangqing"}` 无需会话，返回 `jpeg_base64`（825 × 1167 RGB JPEG；纯色款返回 `null`）。整幅铺底后再画签框和字，不叠画装订。自定义 `rgb` 优先。新书衣在 PDF 中只归封面资源字典所有，JPEG 字节接在封面内容流后计入 `MoyeCover`，不计入正文校验。`book.paper` 另可选 `suzhu`、`yanqing`、`bailuo`、`zhusu`，仍经 `paper_texture` 取图。`.moye` 只存选项，不存纹理字节。
- `title`、`author` 只改封面题签，省略或 `null` 恢复自动值；空标题走自动，空署名隐藏。每项至多 4096 UTF-8 字节，不含控制字符。无效类型、未知字段返回 `invalid_request`；非法颜色范围或题签文本返回 `invalid_options`。
- `automatic_slip.title` 与新排目录、正文和线装折口的书名共用[主书名提取](user-guide.md#自动题签与版心书名)，按当前排印文字去括注及明确分隔的副题。此处理不写回书目、章节或手填题签。
- `face` 对应 `moye_export::BodyFace`，只切换封面以外的汉字字面（含目录、版心），不改变页号或字素坐标。`book_page` 不传字库文件，宿主按请求所选字面绘制；题签和非汉字仍用默认字库，`wood` 优先。小写取值和 `.ttf` 文件名分别为 `kai` → `InkLeaf`、`ming` → `InkColumnOne`、`wenkai` → `InkCloudTC`、`zhuque` → `InkVermilion`、`serif` → `InkSerifTC`、`hei` → `InkHarborSans`。
- 仅工作台读取旧偏好时将 `iansui` 迁移为 `wenkai`、`sung` 和 `genryu` 迁移为 `serif`、`huninn` 迁移为 `hei`。显式指定这些旧值或其他未知字面时，桥返回 `invalid_request`，CLI 返回退出码 `2`。这与有效字面缺字时的补排不同。
- 可选 `book.paper` 对应 `moye_export::BodyPaper`：`none`（缺省，无背景）、`xuan`（玉版宣）、`bamboo`（竹纸）、`aged`（旧藏本）、`qingshan`（青山笺）、`sajin`（洒金笺）、`xuetao`（薛涛笺）、`songhua`（松花笺）。旧纸样名 `celadon`、`hemp` 分别按 `qingshan`、`sajin` 读取，输出新名称。封面 `scheme` 独立，`celadon` 仍为青瓷。普通稿的 `contents`（总目、分目及续页）与 `body` 共用此选项，有纸纹时在 `book_page` 结果中返回同名 `paper`；不传位图，不改变字形、分页或链接。封面和原页保版不返回此字段。未知取值报 `invalid_request`。
- `{"op":"paper_texture","paper":"bamboo"}` 无需会话，返回 `{"jpeg_base64":"…"}`，为该款 825 × 1167 RGB JPEG。`none` 返回 `jpeg_base64:null`。宿主按款缓存，铺满整页后再绘制版框、字迹和装饰。保版原页不叠加纸样。
- `part` 为 `cover`、`contents`、`body` 之一。每一部的 `index`、`page.index`、`progress` 均在该部内从 0 计页，越界 `page:null`；无封面时该部共 0 页。`progress` 操作始终查正文。点击 `links` 中的 `{x,y,width,height,part,index}` 按目标分部重新取页，矩形为左上角 pt。
- `automatic_slip:{title,author}` 为未覆盖的自动题签；`cover` 只在封面有值，含实际 `title,author`、不透明 RGB 整数 `rgb,paper,ink`（底、签、墨）及签框 `x,y,width,height,stroke_width`（pt）。新签固定在 `(54,56)`，宽 95、高 472 pt；短题在签纸上部疏排，七字起恢复常规间距，长题在框内缩字、换列。署名靠下，空间不足时先收紧题名的额外间隔。先画底和签框，再按 `page.glyphs` 给出的字位绘制，不重算间距。非封面先画版框，再画 `page.glyphs` 和 `decorations`（目录页码和版心字形）。半版从目录开始计奇偶，`verso:true` 版心在右；直接用已平移坐标，不要二次移位。
- 正文的 `decorations` 依次含自动书名、篇名、可选的朱色体裁或小节名、叶码。[半版题记](typography.md#成书版心)取正面，`links` 仍按本页返回。朱色层名不是栏内 `stamps`，不另生成书签或样页；不要用装饰字的 `source` 查原文。
- `note_pairs` 为全书配对数，只有 `part:"body"` 的当前页会有 `note_links`，热区也已平移。只有正文 `page.glyphs` 的原文位置可供编辑、`locate`；封面、目录和装饰字不计入正文。换参数、编辑或改变 `book` 后重新取页。

### 按需目录

```json
{"op":"book_page","session":1,"part":"contents","index":0,"book":{},"defer_targets":true}
```

交互预览用请求**顶层**的 `defer_targets:true`，对应 `plan.preview(&mut session, BookPart::Contents, index, true)`。目录翻页不推进正文，`progress` 只表示目录进度。印刷目录取 `LayoutSession::outline()` 的显示题名、层级和原文位置，跳过 `bookmark_only`；无可印标题时以书名指向正文开头。不要把目录块号当作正文块号或完整书签列表的下标。

已排正文栏的页码和热区仍在 `decorations`、`links`。其余栏目显示「待排」，在 `pending_links` 中给出 `{x,y,width,height,target:{block,byte}}`，不虚构页号。折栏标题每栏可点，仅末栏显示页码或「待排」。正文尚未排首页时，所有标题均待排。点击才把 `target` 作为 `locate` 的 `source`，用返回的 `index` 取 `part:"body"`；回到目录重新取页即可显示新页码。无待排项时数组为空，换参或编辑后须丢弃旧热区。

省略开关或传 `false` 时，仍按 `plan.page` 精确定位该目录页的所有标题，可能排到书尾。只有按需目录响应含 `pending_links`。开关不属于 `book`，不能传给 `export`；成书写出始终使用精确页码和链接。

### 新稿总目与分目

同时满足以下条件才分卷：开启 `smart`，有诗词或至少一对可靠注号，**可印**条目数大于 `2 × columns`，首条是一级标题，一级标题数为 2 至 `columns - 1`，且每个卷名能以总目字号排入一栏。卷名过长时改用可续栏的普通目录。默认 11 栏时，22 题仍为普通目录，23 题才可能分卷。改变栏数、智能开关或正文后须重新取页，不要在宿主用固定阈值推断。

总目和各卷分目共用 `part:"contents"`，从 0 连续计页。第 0 页的 `links` 中有指向非零 `contents` 页的链接，即为总目。按引擎给出的矩形分别命中：

- 有子目的卷名上框立即跳到本卷分目第一页，**不等正文排好**。同栏下框的朱色页码跳正文；未排时只有下框进入 `pending_links`。无子目的卷不另占分目，整栏直达正文。分目各栏也通往正文。
- 正文版心上框回目录首页，下框回本页末处对应条目的目录页（无分目时可为首页）。目录版心回首页。分部页号不包含封面。

目录 `page.glyphs[].source.block` 为 0 时表示「目錄」，其余为过滤 `bookmark_only` 后的**一基可印序号**。同一卷名在总目与分目沿用同一序号；独卷未列分目时保留序号空缺，重名不去重。换版找回位置须区分总目和分目，并按可印条目对应的原稿位置重找，不要按题名、旧页码或旧目录字节偏移匹配。

## 会话内编辑

所有页号和栏号均从 0 开始，按请求时的正文版面解释，不计封面或目录。`remove_columns` 按页号、右起栏号排序两端，允许反选、跨页；端点要有可见的非空白字。范围内包括隐藏字和双行夹注的完整原文。`remove_pages` 接受非空范围数组，各段 `start <= end`，段间可乱序、相邻或重叠，按并集处理。整批先定位、再删除，不按删除后的新页号逐次取页。

`LayoutSession::replace(range, expected, text)`、`mark_name(range, expected, enabled)` 使用当前可见原稿单块内的 UTF-8 半开区间和完整字素边界。`book_page` 的 `proof:true` 返回按字形序号索引的可选 `originals`，缺项使用该字形的 `text`；按原顺序拼出 `expected`，与当前原稿不符报 `stale_selection`。变长改字不改段类型和层级。选文和新文各最多 128 个字素，空白替换、换行、控制字符、未改变文字、会拆分或黏连字素的边界报 `invalid_correction`。触及导入链接注号报 `protected_marker`；变长时混合标线和未标线文字报 `partial_name`。只读成书拒绝这两种请求。

`open` / `open_file` 不返回编辑标志，初值均为假。成功后 `can_undo` 表示有待撤销操作；如下一步撤销的是校改，另有 `undo_correction:{range,original}`，`range` 为修改后原稿区间，`original` 为改前文字，标线时为 `null`。手编稿据此同步逆向改动。改字和 `mark_name` 可逐次撤销，兼容请求 `set_name` 不入历史；删除仍只可撤销最近一批，撤销后可继续撤销该批之前的校改，直到更早一次删除。`restore` 还原全部校改及删除。`configure` 和 `export` 保留记录；`undo` 和 `restore` 不回退排版参数，不读写磁盘原件。关闭会话后记录丢弃。

编辑不换 `session`，保留 `title`、`author`、导入时的 `warnings`，返回更新的 `outline`、重置后的 `progress` 和两个编辑标志。客户端须丢弃旧页、选区和原文锚点，重新请求页面；若原末页已不存在，改取新末页。

页越界为 `invalid_page`，空栏或栏越界为 `invalid_column`；空范围数组、逆序页段、错误字段或显式 `column:null` 为 `invalid_request`。删空全书为 `would_empty_document`，无可撤销或恢复的内容分别为 `nothing_to_undo`、`nothing_to_restore`。任一处错误均不改变正文、页进度或编辑记录。

### 朱墨评点（开发版）

精简预览中，正文 `book_page` 请求带 `proof:true` 时，若有可安全校对的隐藏句读，另返 `proof_stops`（`page.glyphs` 的零基序号数组）。排版库在映射到原稿坐标前，按实际排字规则识别白文和朱点夹注中隐藏的普通句读，不包括成对的结构符号、词段分隔或注号。改字和评点可跨过这些标点，`range` 和 `expected` 仍取含标点的原稿；省略此数组时不放开任何隐藏符号。注号热区、夹注分行与字形是否隐藏分别判断。

新增请求仍用 ABI 1，仅限可重排正文。`annotations_at` 收 `session,range,expected`（同 `mark_name`），返回 `items`：相交的字旁标记、眉批及同篇总评。`annotate` 示例：

```json
{"op":"annotate","session":1,"expected":"聽雨","annotation":{"range":{"block":1,"start":0,"end":6},"kind":"brow","ink":"vermilion","text":"三番聽雨，寫盡一生"},"remove":false}
```

`ink` 为 `vermilion` 或 `black`。`circle`、`dot`、`sideline` 共用一层，不传 `text`；`brow`、`summary` 各自独立，须为非空单行批语，分别至多 32、64 个字素。选中已有记录内的字可修改整条，`remove:true` 移除该层；下一步撤销评点时 `undo_correction` 带 `annotation:true,original:null`。`LayoutSession::annotations()` 与 `load_annotations(Vec<moye_model::Annotation>)` 仅存取原稿锚定记录，加载在初始会话校验字素边界和同层冲突，不写历史。

`show_annotations` 收 `session,visible`，只返回 `progress`，不改页界和历史。已有评点的正文页附 `annotations_visible`，本页有显示内容时另附 `annotations:{marks,glyphs}`。`marks` 按 `shape,ink,x,y,rx,ry` 给出字旁符号、颜色、中心和半径，`glyphs` 为独立批语字形，`source` 已是原稿范围。均为拼版后 pt 坐标，不并入 `page.glyphs` 或命中。隐藏时所有成书不写入这一层；带评点的 HTML 可在浏览器另行切换。

`.moye` 不保存页坐标；`annotations` 保存全稿原字定位的记录数组，`annotations_hidden` 保存是否隐藏，旧稿分别默认为空和 `false`。显示评点但隐藏注疏时，注疏上的评点（包括总评）不显示、不进入成品，也不对应到相邻的经文。切回合读后仍可编辑。

### 原文对照（开发版）

`{"op":"opening_text","session":1,"anchors":[{"block":2,"byte":0}]}` 按需返回 `paragraphs:[{block,opening_block,text,changed,before,after}]`。`anchors` 是当前正文页各段首个原稿字位（零基段号、段内 UTF-8 字节），按段号严格升序，至多 1024 段。`block` 对应当前稿，`opening_block` 是本次打开时的段号；`changed` 比较该段编辑前后的完整原字，不计简转繁或句读。单段超过 8192 字节时仅取锚点附近的 UTF-8 节选，`before`、`after` 标明前后是否省略。单次原文总量超过 512 KiB 报 `comparison_limit`，非法或不可见的锚点分别报 `invalid_source`、`hidden_source`。

`LayoutSession::opening_paragraph` 借用未变段，按需对涉及的段逆用删栏、改字记录，不消费撤销栈、不分页、不访问磁盘。已整段删去的内容没有当前锚点。基准是本次导入提取或打开书稿时的文字，不增加书稿、普通成书或常规预览字段。版本对勘仍用 `collation_source` 读取两稿各自当前保留的原字。

### 原叶与图版（开发版）

`open` 可传顶层 `origins:[{block,scan,digest,folio}]`，按原稿段号升序、每段一项。OCR 每页独立起段，`scan` 是零基物理页，`digest` 是扫描快照的 SHA-256（标准 Base64），两项必须同时存在或同时为空。`folio:{volume,leaf,verso}` 为手填卷、叶和正背，未标时为空；纯手工标记不含书影。授权和路径只在本机宿主持有，不传给排版或导出。`open` 和编辑结果中 `has_illustrations:true` 表示全稿有图版或来源，假时省略。

`set_folio`、`set_plate` 与 `replace` 一样传 `session,range,expected`，检查原稿字素和字面，成功可撤销。另传 `folio` 或 `plate:{columns,caption,image}`，显式 `null` 清除对应标记。`columns:0` 单独占页，1–16 为随文栏数。`image` 为 PNG/JPEG 字节的标准 Base64，重配时省略沿用原图。`undo_correction.illustration` 为 `folio` 或 `plate` 时无文字逆补丁。`locate_retained` 对段首传 `plate:true` 可定位其独占图版；普通定位始终指向文字。

`page`、`book_page` 的正文结果可附本页 `origins`、`plate_specs`、`plate_sources`（按原稿段号索引的图版锚点原字）。`page.plates` 给出图版规格、右起零基 `from_column`、实际占栏 `span` 和左上角坐标 `x,y,width,height`（pt），规格中 `anchor` 为原稿 UTF-8 半开区间，`asset` 为资源 SHA-256 小写十六进制。图题已在 `book_page.decorations` 中，不能参与选字。`plate_image` 传 `session,asset`，按需返回 `jpeg_base64`，不能读取已删除或隐藏的插图。没有图版时相关数组省略。独占图版页 `glyphs` 为空，不代表书尾。

书稿恢复仅针对新会话：按 `LayoutSession::plates()` 所引用的 ID 去重取 `plate_asset(id)`，以 `load_plate_asset(id,bytes)` 校验后调用 `load_plates`、`load_origins`。`moye_model::Plate` 和 `Origin` 均为可序列化原稿坐标数据，载入不生成撤销记录。完整的原始书影不属于图版资源。

`.moye` 的 `origins`、`plates` 默认为空数组，`plate_assets` 默认为空对象，按图像 ID 唯一映射到标准 Base64 编码的 JPEG。资源 ID 集合必须与当前图版引用完全一致（包含仅在合读时显示的图版，不含只供撤销的图像）。恢复时重新核对 ID、图像及原稿位置。普通成书只取可见图版。

## 文件操作

`open_file` 默认与 `moye_import::import_file(&Path)` 一致，只读打开本地 TXT（UTF-8 或带 BOM 的 UTF-16）、EPUB、DOCX、文字版 PDF 或无保护的 Kindle 文字书；`options` 可省略。导入失败返回 `import_failed`，不改变已有会话。

- EPUB 正文中的 `span.text-1` 仅凭样式名不能认作夹注。[导入器](../engine/crates/moye-import/src/epub.rs)依据明确的引文提示或同节注评结构补入 `【】` 时，原稿锚点按含括号的段落计算 UTF-8 字节，不是 XHTML 文件偏移。
- 普通 PDF 提取文字和书签，优先使用标记中的 `ActualText`，须核对分栏、换行与页眉；不做 OCR。纯图、受限文件和已识别的墨叶 1.1 及以后或 Rust 输出的 PDF 不进入普通重排。要只读打开整书，见[成书保版](#成书保版)。
- `.mobi`、`.azw`、`.azw3` 只接受 BOOKMOBI 容器的 MOBI7 或 KF8 文字书，支持未压缩、PalmDOC 和 HUFF/CDIC，双版只取 KF8。任一版本加密、受 DRM 保护或限制复制则整本拒收。不支持 KFX、复刻版或词典类电子书。文件上限 256 MiB，文字、索引和压缩词典共用 128 MiB 解析预算。

`export` 省略 `book` 时与 `moye_export::export_pdf`、`export_epub` 或 `export_html` 一样只写正文，返回结构不变。完整成书示例：

```json
{"op":"export","session":1,"format":"epub","path":"/books/校本.epub","fonts_dir":"/fonts","book":{}}
```

对应 Rust `export_book_pdf`、`export_book_epub` 或 `export_book_html`，在可变会话、目标文件完整路径、字体目录后传 `&BookOptions`。`pages` 是物理总页数（封面、印刷目录、正文），`body_pages` 只算正文。与预览共用 `BookPlan::new(&session, &book)`、`plan.page(&mut session, part, index)` 的版面规则。三者均保留当前排印稿的元数据，不用手填题签替换。整书 PDF 写入分部清单，关闭封面也保留。文稿导出的定版 EPUB 3 含 SVG 文字，检索取决于阅读器；回读时不把封面、印刷目录和版心并入正文。

`fonts_dir` 需含 `InkLeaf.ttf`，可提供 `InkLeafExt.ttf`、`InkWood.ttf` 及所选 `face` 的字体。可选字面文件缺失或缺汉字时，依次用 `InkLeaf`、`InkLeafExt` 补字并返回警告；仍无字形时画方框，保留原文文字层。字体损坏或禁止嵌入子集不能按缺失处理。目标已存在返回 `already_exists`，其他写出错误返回 `export_failed`；不会覆盖原件。导入和导出的警告各自返回，客户端应展示，不能当作正文。

### 线装打印 PDF

```json
{"op":"export_start","session":1,"format":"pdf","path":"/books/試印.pdf","fonts_dir":"/fonts","book":{},"binding":{"paper":"a4","max_leaves":30,"colophon":true}}
```

普通文稿的 `export` / `export_start` 可在顶层增加 `binding`，仅与 `format:"pdf"` 及显式 `book` 一起使用。`paper` 为横向 `a4` 或 `a3`，`colophon` 决定每册是否另印一叶牌记。省略 `max_leaves` 按一级卷题分册；提供时为每册最多用纸叶数（3–65535，含牌记时至少 4），按实际目录及卷界补白计算。放不下首叶及本册前后页则失败，不发布残本。保版会话返回 `read_only_edition`。

[拼版器](../engine/crates/moye-export/src/pdf/thread_bound.rs) 使用 `book.face` 和题签文字，每册固定另排白底封面、分册目录和折口版心，不使用封面配色或背景。结果额外返回 `booklets` 册数；`pages` 及进度按 PDF 物理印张计，`body_pages` 仍为原会话正文页数。各册共享一份 PDF 和嵌入字体，书签标明从 1 开始的印张范围；不写保版清单或阅读用热区。未传 `binding` 时成书与预览行为不变。详见[打印与折叠](../app/README.md#分册与线装打印)。

### HTML 离线翻页书

```json
{"op":"export_start","session":1,"format":"html","path":"/books/校本.html","fonts_dir":"/fonts","book":{"scheme":"gold"}}
```

`export` 和 `export_start` 均接受 `html`（`.html`，`text/html`）。CLI 用 `moye-cli --export --html 输出目录 输入文件或文件夹…`，与 `--epub` 互斥。只生成一个本地文件，不依赖服务器、联网或外置字库。普通稿直接嵌入排印后的 SVG 和字体子集，不需要 PDF 渲染器。保版稿须传 `book`，资格取 `edition.can_render`，与图版 EPUB 的容量标志无关。

请用允许 JavaScript 的现代浏览器打开，文字版还需 `DecompressionStream`。封面单独显示；宽屏可双页对开，从右向左读，窄屏自动单页。点目录、书内热区或拖动页码条可跳页。页码条按物理页计数，不因对开减半。浏览器只展开阅读和翻动中的书页，不能依赖浏览器的页面查找检索全书；HTML 不作回读原稿。

1.6.2 新导出的 HTML 内置[装帧切换](user-guide.md#翻页书切换装帧)，不增加导出参数。默认蝴蝶装从非封面第 1 页起配对；线装第 1 页独立，从第 2 页起配对。印刷目录与正文连续，不改变物理页、锚点或原图。与 PDF 专用的 `binding` 请求无关；已有 HTML 需重新导出。

相邻页模拟纸叶翻动。点左页边、按 `←` 或 Page Down、在页内向左滑均可前进；点右页边、按 `→` 或 Page Up、在页内向右滑则返回。也可以用鼠标或手指抓住外侧留白向内拖：左叶往右翻到下一开，右叶往左翻回上一开，短拖松手会回弹。`+`、`-` 缩放，`0` 适合窗口，浏览器允许时 `F` 切换全屏。放大后保留平移，不再拖边翻页；放大或系统偏好减少动态效果时，按钮和键盘直接换页。

## 单本进度与停止

原同步 `export` 不创建任务。需要进度或停止时改用 `export_start`，普通稿和保版会话均可用，`book` 的规则不变。启动成功只表示已分配工作线程，示例 `{"ok":true,"result":{"job":2}}`。`job` 是进程内单次使用的正整数，和 `session` 一起传回。原后台 isolate 即可串行发起短请求，不要在等待轮询间隔时阻塞收取停止指令。若在启动回包前按停止，取得本次 `job` 后立即发 `export_cancel`。

`export_poll` 只读最近一次进度，不额外排版。**单路轮询**直到首次成功或错误终态，示例：

```json
{"ok":true,"result":{"job":2,"done":false,"stage":"body","pages":12,"total_pages":null,"stopping":false}}
```

`pages` 是本次已写入的物理页数，含封面和印刷目录；`total_pages` 未知时为 `null`，不可当作 0 或推算百分比。`preparing` 准备版面及资源，`cover`、`contents`、`body` 对应封面、目录、正文，`fonts` 嵌字。保版 PDF 的 `copy`（原样复制）或 `rebind`（改签）按整本写入，写完才从 0 跳到总页数，随后 `verify` 复核。图版 EPUB 每写完一页 PNG 和页面文件才计一页，HTML 每写完一份书页数据才计一页。`finishing` 生成导航、收尾或同步文件，`publishing` 已进入不可取消的拒绝覆盖保存步骤。短阶段可能未被采到；页数到齐不表示成功。

- 成功：`{"ok":true,"result":{"job":2,"done":true,"output":{"path":"/books/新书.pdf","pages":20,"body_pages":18,"warnings":[]}}}`。`output` 与同步 `export` 的 `result` 相同。
- 停止：`export_cancel` 返回 `{"ok":true,"result":{"accepted":true}}`，提交前可重复请求，`stopping:true` 表示正在停止。已经提交到保存步骤或任务已结束则 `accepted:false`。**两种情况都须继续轮询**，仅 `{"ok":false,"error":{"code":"cancelled","message":"…"}}` 表示已取消，未发布成品。不能把同时发生的 `already_exists`、`export_failed` 等失败当作取消，也不能删除已发布文件。
- 回收：首次收取终态即释放任务，可在原会话继续编辑、撤销或重新 `export_start` 从头写。错误或已回收的 `job` 返回 `unknown_export`，关闭的会话返回 `unknown_session`。同会话尚有同步操作时启动、任务未收取时再次启动或操作该文稿均返回 `export_busy`，不等待写出锁。不同会话可并行。

正常关闭先停止并收取终态，再 `close`、归还输出目录权限。直接 `close` 会放弃结果、请求停止并等待工作线程释放，不能据此判定成品是否已发布。停止为协作式：远目标定位在测量页间检查，图版在单页绘制及编码返回后检查；单次字体读取或子集化、长段分析、PDF 解析与序列化、压缩及系统读写不能强行打断。

Rust 调用 `moye_export::export_pdf_with_control` / `export_epub_with_control` / `export_html_with_control` 时，在字体目录后传 `Option<&BookOptions>` 和 `&ExportControl`；`moye_edition` 同名入口须传 `&BookOptions`。每次新建独立的 `ExportControl::default()`，可用 `Arc` 共享，另一线程通过 `progress()` 取快照、`cancel()` 请求停止，最终以写出返回值为准。

## 成书保版

```json
{"op":"open_file","path":"/books/江南小記・豎排.pdf","allow_edition":true}
```

只有顶层 `allow_edition:true` 才分流。Rust `moye_import::open_file(path, true)` 返回 `ImportedFile::Manuscript(ImportResult)` 或 `ImportedFile::Edition(PdfEdition)`。省略、传 `false` 或使用 `import_file` 均不接收保版成书。普通输入和 1.0 原栏还原不变。只读路径接收两类核验通过的 PDF：

- 本版 `墨叶 · Rust` 整书：由正文会话带 `book` 导出，有印刷目录和正文，可无封面；也包括由此保版另存的 PDF。Catalog 的 `/MoyeEdition` 版本 1 清单必须与实际页树、字库、书目、书签、目录、版心和注号目标相符。清单和封面页的 `/MoyeCover` 校验值用于检查错配，不是签名或来源认证，单凭封面键不能认定整书。
- 旧版 `墨叶 · 古籍排印` 1.1、1.1.1、1.2、1.3、1.4、1.5、1.5.1、1.5.2、1.6：按原书目、物理页和导航核验，不要求新版清单。

墨叶纯正文 PDF、无清单的早期 Rust 开发稿、受保护、已签名、版本不符或无法核验的成书返回 `import_failed`，不回退到文字提取。旧开发稿需从原稿重新导出整书。

通过 `result.edition` 是否存在识别保版会话。此时仍有 `session,title,author,warnings,progress`，但顶层 `outline:[]`，没有原稿锚点。`edition` 含 `had_cover,contents_pages,body_pages,can_render,can_export_epub,automatic_slip,outline`；其中 `outline:[{level,title,index}]` 只列正文书签，`level` 从 1 起，`index` 为正文内零基页，未设书签的序文也计页。打开后即可释放选取文件。`progress` 和 `close` 共用；重排、编辑、撤销、`locate`、`locate_retained`、`sample_pages`、`page` 和 `book_page` 均返回 `read_only_edition`。

双层目录的总目和分目都计入 `contents_pages`。总目分栏上框跳到对应分目，下框页码直达该卷正文；无子目的整栏直达正文。使用原有 `links` 分别命中，不按栏合并。`automatic_slip.author` 优先用可确认的书目署名，否则只在首个正文书签指向的原页找唯一明确的「作者：」行，冲突时留空；不改 `author` 元数据。

```json
{"op":"edition_page","session":1,"part":"contents","index":0,"render_scale":2}
```

按 `cover/contents/body` 各自从 0 计页，返回 `part,page,progress,original_index,links,automatic_slip,cover,decorations,verso`。书尾外 `page:null`；`links` 使用与 `book_page` 相同的左上角 pt 矩形及目标分部局部页，包含目录、版心和注号。`original_index` 是原件内的零基物理页，不受新封面影响。请求封面时省略 `book` 查原封面；有 `book` 则按其 `cover` 开关返回新题签矢量页或空页，此时 `original_index:null`。

`edition.can_render` 表示原页渲染器可用。macOS、iOS 用系统 Core Graphics，其他目标需随包提供[兼容的 PDFium](architecture.md#成书保版)。`render_scale` 只接受整数 `1` 或 `2`（其他值含 `null` 返回 `invalid_request`）。传入时仅有原页才附 `result.bitmap:{width,height,png_base64}`：标准 Base64 编码的无损 PNG，分别为 550 × 778 或 1100 × 1556 像素。原页已经含边栏、版心和注号。按整页显示，不叠画边框；命中仍在 `page.width/height` 的 550 × 778 pt 中进行。建议工作线程解码后复用当前页缩放。省略 `render_scale` 只查几何和链接；`glyphs:[]` 不是空白预览。渲染失败返回 `render_failed`，不影响新题签、几何查询或保版 PDF。

```json
{"op":"export","session":1,"format":"pdf","path":"/books/新簽.pdf","fonts_dir":"/fonts","book":{"scheme":"cinnabar","title":"重訂小記","author":"雲溪"}}
```

```json
{"op":"export","session":1,"format":"epub","path":"/books/無封面.epub","fonts_dir":"/fonts","book":{"cover":false}}
```

保版 `export` 必须显式传入 `book` 对象，否则返回 `invalid_request`。传 `cover:false` 去封面，传 `cover:true` 或 `{}` 使用所选题签。`face`、换参和文字处理不改变原件；手填题签不覆盖书目，重开后自动题签仍从书目和可确认的署名拟出，不沿用手填值。返回 `path,pages,body_pages,warnings`。PDF 保留原目录、正文的文字层、字体、页对象和链接，增删或改签后仍用 `allow_edition:true` 打开。

PDF 原本无封面且仍不加签时按快照复制。已有封面、未手填题名和署名时，先按字库生成单页校样；只有原签文字、整页目录链接和双倍分辨率整页像素均可确认一致且无缺字等警告，才复制原件。明确手填（即使文字相同）、颜色或签纸不同、无法确认时均更换首叶。缺少原页渲染器仍可另存 PDF，不走有签复制优化。复制后逐字节核对；增删或更换首叶后重新解析核对。

`edition.can_export_epub` 为真表示渲染器可用、原目录和正文页数能装入图版 EPUB。字段缺失或为假时不要提供该项，保版 PDF 仍可用。输出为从右向左的定版 EPUB 3：每页一张 1100 × 1556 PNG，原目录和正文使用 `render_scale:2` 的同一渲染路径，按所选封面调整书签、目录、版心和注号的跳转页。没有可检索的正文文字层，不能按自有 SVG 文字稿重新导入。含新封面最多 32,764 页，文件须小于 4 GiB；超限、缺渲染器或绘制失败返回 `export_failed`，不写出残本或改存其他格式。

图版保留跨页注号的页级热区，不是文字 EPUB 的页内字素锚点。部分阅读器直接打开 EPUB 包时不会正确处理 SVG 跨文件链接；应实测跳转和回跳后的当前页及画面，不能只看解包后在浏览器中的点击结果。

`moye_edition::export_html` 与图版 EPUB 使用相同的 1100 × 1556 原页 PNG、可选新封面、分级书签和页级热区，不提取文字。`edition.can_render` 为假时不要提供保版 HTML；缺少渲染器或绘制失败返回 `export_failed`，不会退回重排。图版单文件较大，浏览器仍需读取整份文件，超长书建议分册。
