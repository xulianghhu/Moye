# 墨叶 Moye

墨叶是一款本地古籍竖排工具。它把文稿或电子书排成从右向左阅读的书页，支持诗词分行、双行夹注和目录跳转。你可以先预览、校改正文、编辑封面题签，再批量成书，无需上传文稿。

**[下载最新正式版](https://github.com/xulianghhu/Moye/releases/latest)** · [全部版本](https://github.com/xulianghhu/Moye/releases)

**当前源码为 1.6.0（构建 19）开发版，尚未正式发布。** 1.5.2 可生成 PDF 和图片版 EPUB 3；文字版 EPUB、HTML 翻页书及两种 PNG 输出见下方开发版说明。[Actions 试用包](#github-actions-试用包)不是正式版。

[安装](#下载与安装) · [快速使用](#快速使用) · [技术栈](#技术栈与目录) · [开发与测试](#开发与测试) · [打包与发布](#打包与发布) · [反馈与贡献](#反馈与贡献) · [更新日志](CHANGELOG.md)

## 下载与安装

在[最新正式版发布页](https://github.com/xulianghhu/Moye/releases/latest)的 **Assets** 中选择对应平台的安装包，不要选 GitHub 自动生成的 `Source code`。升级前请保存成品并退出旧版。支持的平台、系统要求和安装方式以所选版本的发布说明为准。

| 正式版 1.5.2（构建 18） | 系统要求 | 安装方式 |
| --- | --- | --- |
| [Mac 1.5.2](https://github.com/xulianghhu/Moye/releases/download/v1.5.2/Moye-1.5.2-Mac.zip) | Apple Silicon，macOS 13 及以上 | 解压，将「墨叶.app」拖入「应用程序」。采用临时签名，未经 Apple 公证。 |
| [Windows 1.5.2](https://github.com/xulianghhu/Moye/releases/download/v1.5.2/Moye-1.5.2-Windows-x64.zip) | x64，Windows 10 1809 及以上或 Windows 11 | 选择「全部解压」，保留整个 `Moye` 文件夹，运行 `Moye.exe`。启动器未签名，尚未在 Windows 实机验证。 |

无需另装字体或开发工具。安装前，在下载目录运行 `shasum -a 256 "文件名"`（Mac）或 `Get-FileHash -Algorithm SHA256 "文件名"`（PowerShell），将「文件名」替换为实际包名，与**同一版本、同一附件**的 SHA-256 对照（例如 [1.5.2 发布页](https://github.com/xulianghhu/Moye/releases/tag/v1.5.2)）。若不符或系统报告文件有害，请勿运行。

## 工作台演示

下图录自 **Mac 1.6.0（构建 19）开发版**，界面和功能可能与正式版不同。拖入《江南小記》TXT，预览玄金和松墨两款封面。打开目录，点击《秋夜》跳转到正文，在同一页对照全字齊楷和一點明體。最后切换到双页对开，在浏览器中体验导出后的离线 HTML 仿真翻页。

![墨叶 Mac 1.6.0 开发版：拖入《江南小記》TXT，切换玄金和松墨封面，从目录点《秋夜》跳到正文，对照全字齊楷和一點明體，双页对开并在浏览器中翻阅离线 HTML](docs/images/moye-mac-1.6.gif)

[观看旧版 Mac 构建 17 演示](docs/images/moye-mac-1.5.gif)

## 快速使用

在 **1.5.2** 中，拖入文稿，在「保存到」旁选择 PDF 或 EPUB，检查预览后生成。详见[1.5.2 使用说明](https://github.com/xulianghhu/Moye/blob/7b211989f1cbde9ef0136975bc1e5784dc5d82c4/README.md)。

以下操作适用于 **1.6.0 开发版**：

1. **添加文稿**。初次使用可点「更多操作 → 用示例新建」，试排[《江南小記》](resources/samples/江南小記.txt)。空队列里的示例只供预览。
2. **排版与校读**。从八款正文字体中选择字面，在「更多配置」里调整句读、版心和配色。点目录跳正文，点「样页」检查注释、夹注和诗词，滚轮可放大到 4 倍。
3. **校改与生成**。可改题签、跨页选栏或按正文页码删页。选择保存位置后生成选中稿或整批文稿。校改不改原件，**清空队列或退出前请先导出**。

可导入 TXT、Word（DOCX）、文字 EPUB、可提取文字的 PDF，以及无保护的 MOBI7 / KF8 文字书（`.mobi`、`.azw`、`.azw3`）。不做 OCR，不读取加密、受 DRM 保护或限制复制的文件。Word 和 TXT 仅供导入。

### 五种输出

| 输出 | 入口与用途 |
| --- | --- |
| PDF（默认） | 「输出格式」：可检索文字、书签和内部跳转，适合打印。 |
| 定版 EPUB 3 | 「输出格式」：普通稿保留 SVG 文字，可重新导入正文；保版书为图版。 |
| HTML 仿真翻页书 | 「输出格式」：单文件离线阅读，用允许 JavaScript 的现代浏览器打开，不作为原稿导入。 |
| 当前页 PNG | 右键书页或「更多操作」：保存完整封面、目录或正文页，1100 × 1556 像素。macOS 也可复制图片。 |
| 选页长图 | 同一菜单输入正文页码，如 `1,3-4`，去重后最多 5 页，按页码升序合成一张 PNG。 |

重新打开核验通过的墨叶整书 PDF 可**保版换签**，不重排正文。保版原页预览、原页图片及图版 EPUB / HTML 需要原页渲染器。详见[工作台指南](app/README.md#快速开始)和[格式与版本兼容](docs/development.md#格式与版本兼容)。

## 技术栈与目录

预览和整书导出共用 Rust 排版结果。长书按需取页，调整版式后按原文位置定位，Flutter 不自行分页。

| 位置 | 职责 |
| --- | --- |
| [engine/crates](engine/crates/) | Rust 工作区：文稿导入、文档模型、竖排分页、整书写出和旧书保版。[moye-cli](engine/crates/moye-cli/) 直接调用引擎，批处理无需 Flutter。 |
| [moye-bridge](engine/crates/moye-bridge/) · [Dart 绑定](app/lib/src/engine.dart) | Rust 提供 [C ABI 1](docs/api.md)，Dart 在后台 isolate 通过 FFI 传递 UTF-8 JSON 请求和整页结果。 |
| [app/lib](app/lib/) · [原生构建工具](app/tool/) | Flutter / Dart 管理队列、预览、校改和书页图片。各端原生工程负责装载引擎、文件授权和平台集成；iOS 静态链接，其他端使用动态库。 |
| [resources](resources/) · [tools](tools/) | 离线字库、许可、图标、样稿及[重制工具](docs/development.md#维护字体与图标)。日常构建使用现成资源。 |
| [tests](tests/) · [benchmarks](benchmarks/) | Python 独立验证 ABI、字形与成书，测量长书分页和导出。 |

深入阅读：[架构](docs/architecture.md) · [接口协议](docs/api.md) · [竖排规则](docs/typography.md) · [回归与长书验收](docs/testing.md)

## 开发与测试

以下命令针对含 `app/`、`engine/` 和 `resources/` 的 **1.6.0 源码**。`develop/v2` 是本地集成分支，当前远端 `main` 仍是 1.5.2。每段命令均从仓库根目录开始，示例使用 macOS / Linux shell。

安装 Rust stable（最低 1.85，含 Cargo 和 rustfmt）、Flutter 3.50 及以上（Dart 3.14）和[目标平台工具链](app/README.md#准备与运行)。首次获取依赖需要联网。先运行 `flutter doctor -v` 检查环境。

### 运行工作台

以装有完整 Xcode 的 macOS 为例。准备脚本生成字形索引，并将字库、图标和许可复制到 `app/assets/book/`。构建时由原生工程编译 Rust 桥。

```sh
cargo fetch --manifest-path engine/Cargo.toml --locked
cd app
dart tool/prepare.dart
flutter pub get --enforce-lockfile
flutter devices
flutter run -d macos
```

其他平台把 `macos` 换为对应的设备 ID。Windows、Linux、Android 如需渲染保版原页，请在准备资源和构建前配置 `MOYE_PDFIUM_DIR`，并按[原页渲染指南](app/README.md#旧书原页渲染)备齐动态库和许可。

### 独立命令行

只需 Rust 和仓库字库。下面用同一份样稿生成 PDF 和 HTML；改用 `--epub` 可生成定版 EPUB。输出目录须已存在，重名自动编号。

```sh
cargo build --manifest-path engine/Cargo.toml --release --locked -p moye-cli
mkdir -p out
engine/target/release/moye-cli --export --vermilion --half-rail out resources/samples/江南小記.txt
engine/target/release/moye-cli --export --html out resources/samples/江南小記.txt
```

CLI 不读取工作台偏好。另备字库时，`MOYE_FONTS_DIR` 直接指向含 `InkLeaf.ttf` 的目录。完整参数、退出码和便携部署见[开发指南](docs/development.md#桌面命令行)。

### 运行测试

先完成工作台资源和依赖准备。Flutter 测试及 Python 3.9+ 基础回归都需要当前源码编译的 release 桥。

```sh
(cd engine && cargo fmt --all -- --check && cargo test --workspace --locked)
cargo build --manifest-path engine/Cargo.toml --release --locked -p moye-bridge
python3 -m unittest discover -s tests -v
cd app
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze --no-pub
flutter test --no-pub
```

## 打包与发布

### GitHub Actions 试用包

向 `main` 新建或更新 PR 时，[Build Moye](.github/workflows/build-app.yml) 会检出 PR 的实际头提交，分别构建 macOS、Windows x64、Linux x64、Android 和 iOS；单端失败不会取消其余端。工作流进入默认分支后也可在 Actions 手动选择分支运行。构建使用 Flutter 3.50.4 和原生工程的 Rust 桥，归档前检查桥、字体、索引和许可。

登录 GitHub，在 **Actions → Build Moye → 对应提交 → Artifacts** 下载成功平台的附件（保留 14 天）。**Windows 请直接下载名称以 `.zip` 结尾的程序包，另取同名 `.zip.sha256` 校验文件。** 程序包只需「全部解压」一次，即可在根目录运行 `moye.exe`，请保留同目录的 DLL 和 `data/`。其他平台先解开附件外层 ZIP，取出成品与 `.sha256`。

维护者将成品和校验文件放入项目根 `dist/`，不要覆盖旧包。进入该目录后用 `shasum -a 256 -c 文件名.sha256` 校验，Windows 可用 `Get-FileHash -Algorithm SHA256 文件名` 对照。macOS 为本地签名、未公证，Windows 无发布签名，Android APK 使用调试密钥，iOS 仅为未签名的 `.app`，不可直接安装。未附带可选 PDFium，构建通过不代表实机验收或正式发布。

**Release 构建不是正式发布。** 仓库没有一键发版脚本。先核对 [Flutter 版本与构建号](app/pubspec.yaml)（当前 `1.6.0+19`）、[Rust 工作区版本](engine/Cargo.toml)（`1.6.0`）、锁文件及[更新日志](CHANGELOG.md)。在干净的检出中用 `git status --short` 和 `git rev-parse HEAD` 确认并记录构建提交，再运行测试、构建和验收。

### 构建目标平台

完成资源准备后，从根目录执行 `cd app`，在对应宿主上选择一条命令。以下是工程入口，不代表五端均已通过实机验证。

| 目标 | 命令 | 工具链与分发边界 |
| --- | --- | --- |
| macOS | `flutter build macos --release` | 完整 Xcode、Swift Package Manager、与 `ARCHS` 匹配的 Rust 目标。产物为 `moye.app`。 |
| Windows | `flutter build windows --release` | Visual Studio 桌面 C++、CMake、Rust MSVC。保留含 `moye.exe`、DLL 和 `data/` 的整个 Release 目录。 |
| Linux | `flutter build linux --release` | Clang、CMake、Ninja、GTK 3 开发包、Rust GNU。分发完整 `bundle/`，不能只复制 `moye`。 |
| Android | `flutter build apk --release` | JDK 17、SDK、NDK、`cargo-ndk` 及三个 Rust 目标。[当前配置](app/android/app/build.gradle.kts)仍用调试密钥，正式分发前必须配置发布签名。 |
| iOS | `flutter build ios --release --no-codesign` | macOS、完整 Xcode、`aarch64-apple-ios`。此命令不签名；分发需配置开发团队、证书和描述文件，再归档导出。 |

### 归档与校验

Flutter 默认写入 `app/build/`，不会自动归档到 `dist/`。**最终分发包统一放到仓库根目录 `dist/`**，不提交到 Git。先检查架构、原生桥、资源和许可。直接分发 Mac 版前应完成 Developer ID 签名、公证并附加公证票据；Windows 版应核对代码签名。

以下示例从根目录归档当前提交构建的 [macOS 应用](app/macos/Runner/Configs/AppInfo.xcconfig)。从成品读取版本，在 `dist/` 下创建独立目录；同名目录已存在时停止，不覆盖旧包。签名校验通过不代表已公证。

```sh
(
  set -eu
  bundle=app/build/macos/Build/Products/Release/moye.app
  plist="$bundle/Contents/Info.plist"
  version=$(plutil -extract CFBundleShortVersionString raw "$plist")
  build=$(plutil -extract CFBundleVersion raw "$plist")
  exe=$(plutil -extract CFBundleExecutable raw "$plist")
  archs=$(lipo -archs "$bundle/Contents/MacOS/$exe")
  revision=$(git rev-parse --short HEAD)
  name="Moye-$version-$build-macOS-$(echo "$archs" | tr ' ' '-')-$revision"
  codesign --verify --deep --strict "$bundle"
  mkdir -p dist
  mkdir "dist/$name"
  ditto -c -k --sequesterRsrc --keepParent "$bundle" "dist/$name/$name.zip"
  cd "dist/$name"
  shasum -a 256 "$name.zip" > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
)
```

### 发布到 GitHub Releases

1. **复核候选包**。解压最终归档，在目标系统实测安装、启动、导入和导出，核对版本、架构、SHA-256 和构建提交。
2. **确认后再打标签**。获得发布确认后，在已验收的确切提交上创建 `v主版本.次版本.修订号` 标签并推送该标签，不要让 GitHub 从默认分支自动选取提交，也不要移动已有标签。
3. **先建草稿**。在 [GitHub Releases](https://github.com/xulianghhu/Moye/releases) 选择已推送的标签，上传各平台归档与校验和。也可先将 `tag`、`archive`、`checksums` 分别设为已核实的标签名和文件路径，再运行 `gh release create "$tag" "$archive" "$checksums" --verify-tag --draft`。
4. **核对后发布**。按更新日志填写变更、系统要求、签名状态和已知限制，确认附件齐全。试用版标为预发布；发布正式版后，确认首页「下载最新正式版」跳到预期版本，再更新安装说明和版本示例。

## 反馈与贡献

请在 [Issues](https://github.com/xulianghhu/Moye/issues) 提供版本与构建号、系统和架构、输入格式、复现步骤及预期与实际结果。排版问题可附能复现的最短脱敏文本或截图，不要上传私人书稿。

参与开发前请阅读[协作约定](AGENTS.md)，先确认目标分支与改动范围。提交变更时说明验证方式、受影响的平台和未实测项，并为行为变化补充回归用例。

## 许可

仓库目前未声明统一的项目源码许可证。字体和第三方组件各有授权，不能据此推断整个项目采用同一许可。分发时请核对并保留[字体来源](resources/licenses/字体来源.txt)、[各字库许可](resources/licenses/)和[引擎第三方声明](engine/licenses/THIRD-PARTY.txt)；另附 PDFium 时还需随包提供对应的完整许可。
