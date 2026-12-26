# 墨叶开发指南

**1.7.0（构建 22）开发版，未发布** · [1.6.2 正式版下载](../README.md#下载与安装) · [工作台与平台构建](../app/README.md) · [桌面命令行](#桌面命令行) · [格式与版本兼容](#格式与版本兼容) · [维护字体与图标](#维护字体与图标)

以下命令均从**仓库根目录**执行，示例使用 macOS / Linux 的 shell。`develop/v2` 是集成分支名，不是产品版本号。

应用与[试用包命名](../.github/scripts/package.py)读取 [pubspec.yaml](../app/pubspec.yaml) 的 `1.7.0+22`；桥和 CLI 等 Rust 包继承[工作区](../engine/Cargo.toml)的 `1.7.0`。更新版本时同步锁文件中的本地包和随包许可说明，勿联动修改 ABI、成书标记、书稿或校稿存档格式。复现正式版请使用 [v1.6.2 标签源码](https://github.com/xulianghhu/Moye/tree/v1.6.2)。

## 从源码运行

图形工作台使用 Rust stable、Flutter 3.50 及以上、Dart 3.14 和目标平台的原生工具链。macOS 需要完整 Xcode：

```sh
cd app
dart tool/prepare.dart
flutter pub get --enforce-lockfile
flutter run -d macos
```

以上步骤会进入 `app/`，执行其他代码块前请回到仓库根目录。工作台构建时自动编译 Rust 桥。Windows、macOS、Linux、Android、iOS 的构建前提和命令见[平台指南](../app/README.md#准备与运行)。有构建入口不代表已完成五端实机验收。**应用打包成品统一放在仓库根目录 `dist/`**，不要提交生成物；这与用户选择的书籍保存目录无关。

仅开发[引擎](../engine/Cargo.toml)不需要 Flutter。Rust 最低版本为 1.85；离线构建前需备好锁定依赖，包括 [lopdf 固定修订](architecture.md#成书保版)。

```sh
cargo fetch --manifest-path engine/Cargo.toml --locked
cargo test --manifest-path engine/Cargo.toml --workspace --locked
```

设计与验证：[架构](architecture.md) · [Rust 接口与桥协议](api.md) · [排版规则](typography.md) · [回归与长书验收](testing.md)

## 桌面命令行

[moye-cli](../engine/crates/moye-cli/src/main.rs) 是独立程序，不要向图形应用传 `--export`。只需 Rust 和现成字库。Windows 可执行文件名为 `moye-cli.exe`。先创建书籍输出目录，再用[示例文稿](../resources/samples/江南小記.txt)生成三种整书：

```sh
cargo build --manifest-path engine/Cargo.toml --release --locked -p moye-cli
mkdir -p out
engine/target/release/moye-cli --export --half-rail --vermilion --font=ming out resources/samples/江南小記.txt
MOYE_FONTS_DIR="$PWD/resources/fonts" engine/target/release/moye-cli --export --epub --no-cover out resources/samples/江南小記.txt
engine/target/release/moye-cli --export --html out resources/samples/江南小記.txt
```

用法：`moye-cli --export [选项] 输出目录 输入文件或文件夹…`。命令行不读取工作台偏好，默认保留原字、原样句读、完整版心，生成带封面和印刷目录的 PDF。单页 PNG 和选页长图只在[工作台](../app/README.md#五种输出)提供。

| 选项 | 作用 |
| --- | --- |
| `--epub`、`--html` | 改用定版 EPUB 3 或单文件 HTML 翻页书，二者互斥。 |
| `--traditional` | 使用本地词典简转繁，请核对专名和多义字。 |
| `--omit-copyright` | 只跳过可确认的独立版权页或章节，不修改原件。 |
| `--no-cover` | 不生成封面，保留印刷目录。 |
| `--vermilion` 或 `--wood` | 使用朱色句读。 |
| `--half-rail` | 使用半边版心。 |
| `--font=名称` 或 `--font 名称` | 选择封面以外的汉字字面，见下表。 |
| `--` | 结束选项解析，后续参数均按路径处理。 |

| 字面 | 正文字体 | 字面 | 正文字体 |
| --- | --- | --- | --- |
| `kai`（默认） | 全字齊楷 | `ming` | 一點明體 |
| `wenkai` | 霞鶩文楷 TC | `zhuque` | 朱雀仿宋 |
| `serif` | 思源宋體 TC | `hei` | 昭源黑體 |

可以一次传入多份文件和目录。程序先递归扫描、去重，再逐份写出，同名从 `(2)` 起编号，不覆盖原件或已有成品。成功项写到标准输出，错误写到标准错误；单稿失败不中断后续文件。退出码 `0` 表示全部成功，`1` 表示失败、部分失败或没有可导出的文稿，`2` 表示参数错误。

### 字库查找与部署

`MOYE_FONTS_DIR` 优先，直接指向含 `InkLeaf.ttf` 的目录，不是其上级。未设置时，程序先查找可执行文件旁的 `resources/fonts/`，再兼容旧便携版平铺的 `Resources/`。macOS 包内的 `Contents/MacOS/` 可使用同级的 `Contents/Resources/`。从默认 `engine/target/` 运行时会自动找到仓库的 [resources/fonts/](../resources/fonts/)。

独立部署建议带齐六款正文、扩展楷体和刻本符号。各字面的文件名见[成书分部预览](api.md#成书分部预览)。有效字面缺汉字时先用全字齊楷，再用扩展楷体补排；字库损坏或不允许嵌入子集会报错。

## 格式与版本兼容

历史资料：[1.5.2 说明](https://github.com/xulianghhu/Moye/tree/v1.5.2) · [Mac 构建 17 演示](images/moye-mac-1.5.gif) · [1.4 演示](images/moye-mac-1.4.gif)

- **[可编辑书稿](user-guide.md#保存书稿与继续校改)（1.7.0 开发版）**：工作台通过 `save_manuscript` / `open_manuscript` 读写 `.moye`，不走普通 `open_file`。请搭配同一修订的桥；1.6.2 正式版和当前 `moye-cli` 均不读取 `.moye`。书稿[格式版本](api.md#可编辑书稿开发版)独立于产品版本。
- **工作台偏好**：1.5.2 的首选项不会自动迁入。旧偏好的芫荽（`iansui`）改用霞鶩文楷 TC（`wenkai`），昭源宋體（`sung`）和源流明體 TC · 丹版（`genryu`）改用思源宋體 TC（`serif`），粉圓（`huninn`）改用昭源黑體（`hei`），其他设置不变。CLI 和桥显式指定旧值会报错，请更新脚本。
- **成书 PDF**：带印刷目录的本版整书和兼容的旧书（含 1.5.2）通过[保版核验](api.md#成书保版)后，保留目录、正文文字层、字体和导航，不重新排版、转字或过滤。新签按书目拟出，不沿用上次手填的题签。CLI 默认追加「・題簽版」，`--no-cover` 去封面并追加「・無封面」。确认原签与自动题签一致，或原本无封面且仍不加签时，另存 PDF 逐字节复制原件。
- **旧书边界**：整书分部标记用于检查内容和页码是否对应，不是数字签名。墨叶纯正文 PDF、缺少标记的早期 Rust 开发稿、受保护、带签名或核验失败的成书不回退到普通重排。可还原栏序的墨叶 1.0 文件仍按原栏还原重排。1.5.2 会把本版 PDF 当普通文字稿，可能将封面、目录和版心混入正文；跨版本校改请使用原稿。
- **定版 EPUB 3**：普通稿保留 SVG 文字和导航，可在支持的阅读器中检索，墨叶可回读正文。带[有效转换标记](api.md#文字处理)的成书不会重复简转繁，关闭开关也不能将「萬里」等用字还原为原稿。已转换过的早期无标记 EPUB 请关闭简转繁后再打开，或从原稿重新生成。部分阅读器的跨页注号可能跳转失败或无法回到原页。
- **[HTML 翻页书](api.md#html-离线翻页书)**：用允许 JavaScript 的现代浏览器离线打开，普通稿内嵌 SVG 和字体子集，需支持 `DecompressionStream`。1.6.2 宽屏对开可切换蝴蝶装与线装，窄屏自动单页。向内拖动左页边前进、右页边返回，短拖松手回弹；也可按左、右方向键。放大后可平移，按 `0` 恢复适页。浏览器查找不能检索全书。阅读器随每本书内嵌，升级墨叶不会改写已有 HTML；要使用新翻页效果，请从原稿或保版 PDF 重新导出，不能直接导入旧 HTML。
- **保版图像**：同一批次加 `--epub` 或 `--html` 时，普通稿生成文字版，保版书生成图版。原页为 1100 × 1556 像素的 PNG，保留导航和跳转热区，不提供正文检索、选字或文字回读。长书请预留磁盘空间。保版原页预览、原页 PNG 和两种图版均需原页渲染器。苹果端用 Core Graphics，其他端按[原页渲染指南](../app/README.md#旧书原页渲染)准备 PDFium 和许可；Windows、Linux 的 CLI 需将对应动态库放在可执行文件旁。缺少渲染器仍可预览和保存新封面 PNG、另存保版 PDF。普通稿的五种输出均不需要原页渲染器。

## 维护字体与图标

正常构建直接使用[离线资源](../resources/)，无需下载或重制字体。`fonts/` 放字库，`licenses/` 放字体许可和来源，`icons/` 放图标，`samples/` 放示例文稿。`papers/` 下的七张整页 JPEG 由引擎内嵌，设置面板使用 [同名缩略 PNG](../app/assets/papers/)，两者都随源码提供。分发时保留[字体来源](../resources/licenses/字体来源.txt)、各字库的 OFL / IPA 许可和[引擎第三方许可](../engine/licenses/THIRD-PARTY.txt)。

只有需要重制资源时才运行下列[脚本](../tools/)。先备份对应输出，在独立 Python 3.10+ 环境安装 `fonttools`；处理 WOFF2 还需 `brotli`，重制图标另需 `Pillow` 和 `PyMuPDF`。上游版本和原文件名见字体来源说明。

```sh
python3 tools/font.py /path/to/unpacked/package   # 从 TW-Kai-Aligned 制备 InkLeaf、InkLeafExt 和 OFL.txt
python3 tools/columns.py /path/to/fonts           # 制备其余五款字面，可追加字面名，如 ming wenkai
python3 tools/wood.py                            # 制备 resources/fonts/InkWood.ttf
python3 tools/stops.py                           # 仅重制测试夹具 tests/fixtures/InkStops.ttf
python3 tools/icon.py                            # 重制母图和桌面图标
```

[图标设计稿](../resources/icons/design/)保留 `D-玄金.png` 与 `D-玄金.svg`。图标脚本使用其中的 PNG 和 `resources/fonts/InkLeaf.ttf`，写入 [InkLeaf.png](../resources/icons/InkLeaf.png)、[Windows 图标](../app/windows/runner/resources/app_icon.ico)和 [macOS 图标集](../app/macos/Runner/Assets.xcassets/AppIcon.appiconset/)。

更换资源后，从仓库根目录运行 `dart app/tool/prepare.dart`，再完整重启应用。也可在命令末尾传入外部资源根目录，支持分类布局和旧式平铺布局。[准备脚本](../app/tool/prepare.dart)将字体、索引、图标与许可平铺至 `app/assets/book/`，不打包设计稿、样稿或测试夹具。
