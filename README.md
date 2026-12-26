# 墨叶 Moye

墨叶是一款本地古籍竖排工具。它把文稿或电子书排成从右向左阅读的书页，支持诗词分行、双行夹注和目录跳转。你可以先预览、校改正文、编辑封面题签，再批量成书，无需上传文稿。

**[下载最新正式版](https://github.com/xulianghhu/Moye/releases/latest)** · [1.6.2 发布说明与 SHA-256](https://github.com/xulianghhu/Moye/releases/tag/v1.6.2) · [全部版本](https://github.com/xulianghhu/Moye/releases)

**1.6.2（构建 21）已发布。** 在竖排正文中直接改字、标专名线和撤销，试排版式模板、核查缺字、对勘底本。还可分册打印，在离线翻页书中切换装帧。Mac 另支持离线识别古籍书影。[1.6.2 Mac 演示](docs/images/moye-mac-1.6.2.gif) · [本版新功能](#本版新功能) · [操作手册](docs/user-guide.md#本版新功能)

**1.7.0（构建 22）开发版，未发布。** [新版工作台](docs/user-guide.md#工作台与选字工具)可收起队列、在选字处校改、在当前稿副本上实时试排。把可重排稿另存为 [`.moye` 书稿](docs/user-guide.md#保存书稿与继续校改)，下次可继续编辑。还可试用[行款与经注疏](docs/user-guide.md#行款微调与经注疏)、[朱墨评点](docs/user-guide.md#朱墨评点与阅读显隐)、[原叶对照与插图](docs/user-guide.md#原书叶码对照与插图入版)及[刻本行格与版口](docs/user-guide.md#刻本行格与版口)。下方下载仍为正式版 1.6.2，不能打开 `.moye`。[1.7.0 工作台演示](#工作台演示)

[手机和窄窗](docs/user-guide.md#手机与窄屏操作)从「书稿与输出」切稿和导出，精简界面预览的底栏提供阅读、校对、排版和对照。开发版「对照」可核对本次打开时的原文、查看书影或逐处取舍甲乙版本。原文与版本不需要扫描件。书影读取依赖 macOS 本机授权，重开书稿后需重新关联同一原件。只按来源段落联动到原图整页，不推测逐字位置；手标卷叶不等于已有书影。

开发版还可试用[四款纹理书衣与四款素纸](docs/user-guide.md#纹理书衣与素纸)。点书衣或纸样缩略图进入对应的实时试排，应用前不改变本稿。默认仍为玄金封面、无背景。

[安装](#下载与安装) · [快速使用](#快速使用) · [使用手册](docs/user-guide.md) · [技术栈](#技术栈与目录) · [开发与测试](#开发与测试) · [打包与发布](#打包与发布) · [反馈与贡献](#反馈与贡献) · [更新日志](CHANGELOG.md)

## 下载与安装

在[最新正式版发布页](https://github.com/xulianghhu/Moye/releases/latest)的 **Assets** 中选择对应平台的程序 ZIP，**完整解压一次**，不要选 GitHub 自动生成的 `Source code`。下表为 1.6.2 的固定下载链接。[五端构建](https://github.com/xulianghhu/Moye/actions/runs/51923281289)与[自动回归](https://github.com/xulianghhu/Moye/actions/runs/51923281357/attempts/2)均通过，不代表所有设备都做过安装和实机验收。移动端附件仅供测试或开发，不是商店发行包。

| 1.6.2（构建 21） | 平台 | 安装方式与限制 |
| --- | --- | --- |
| [macOS](https://github.com/xulianghhu/Moye/releases/download/v1.6.2/Moye-1.6.2-21-macOS-universal.zip) | Apple Silicon 和 Intel，macOS 13 起 | 将 `moye.app` 拖入「应用程序」。临时签名，未经 Apple 公证。 |
| [Windows](https://github.com/xulianghhu/Moye/releases/download/v1.6.2/Moye-1.6.2-21-Windows-x64.zip) | x64 | 选择「全部解压」，运行根目录的 `moye.exe`，保留同目录的 DLL 和 `data/`。无发行签名。 |
| [Linux](https://github.com/xulianghhu/Moye/releases/download/v1.6.2/Moye-1.6.2-21-Linux-x64.zip) | x64，基于 Ubuntu 24.04 构建 | 保留完整 `bundle/`，在解压目录运行 `./bundle/moye`。需兼容的 GTK 3 运行环境与桌面文件选择服务。 |
| [Android 测试包](https://github.com/xulianghhu/Moye/releases/download/v1.6.2/Moye-1.6.2-21-Android-test.zip) | Android 7.0 起，arm64-v8a、armeabi-v7a、x86_64 | 解压得到 APK。**仅供测试**，使用调试密钥签名，不保证能覆盖安装其他构建。 |
| [iOS 开发包](https://github.com/xulianghhu/Moye/releases/download/v1.6.2/Moye-1.6.2-21-iOS-arm64-unsigned.zip) | arm64，iOS 15 起 | 未签名的 `Runner.app`，不是 IPA，**不能直接安装**。上机需自行配置开发团队、证书和描述文件并签名。 |

**校验 ZIP**：将「文件名」替换为下载的 ZIP 名，运行 `shasum -a 256 "文件名"`（macOS）、`sha256sum "文件名"`（Linux）或 `Get-FileHash -Algorithm SHA256 "文件名"`（PowerShell），与[同一版本发布正文](https://github.com/xulianghhu/Moye/releases/tag/v1.6.2)中的同名摘要对照。

<details>
<summary>查看 1.6.2（构建 21）五个 ZIP 的 SHA-256</summary>

```text
e2bb8da0dd9c574997c11bbc4fc6a0fa80e629e8f9f68b80158f1c7933be6605  Moye-1.6.2-21-macOS-universal.zip
b4e929a6ae572a39cf985e7153e7b5621fa5278a32c692ad3bd6a575dd554e1d  Moye-1.6.2-21-Windows-x64.zip
b87bdf10195f7fce5c0c5bcb3ee735202dbdf3bcb4a89a47ce7949ca63fbaaf8  Moye-1.6.2-21-Linux-x64.zip
160c89aab25d75149e0edcca11e904bd7e12c075f437bb849628756b0822febb  Moye-1.6.2-21-Android-test.zip
fc77d9681e8f12f3e102d134647feac283dc72eea11b0a55a5404272ab0ce726  Moye-1.6.2-21-iOS-arm64-unsigned.zip
```

</details>

**macOS 首次打开**：主程序声明 macOS 12，但随包的 `objective_c.framework` 需要 macOS 13，故按 13 起说明。仅当系统提示无法验证开发者，且已核对来源和 SHA-256 时，才可在尝试打开后前往「系统设置 → 隐私与安全性 → 仍要打开」。若校验不符、系统提示恶意软件或应用损坏，请勿强行运行。

**升级提示**：先保存成品、备份原稿并退出旧版，再将新版解压到新目录。独立体验包的偏好和校稿不会自动迁入正式版。要更新版心书名或切换 HTML 装帧，请从原稿重新导出。核验通过的墨叶整书 PDF 可保版换签，原版内页不变。Windows、Linux 和 Android 包不含可选 PDFium，无法渲染保版原页；普通稿的五种输出不受影响。[上一版 1.6.1 下载与校验](https://github.com/xulianghhu/Moye/releases/tag/v1.6.1)

## 工作台演示

![1.7.0 桌面版](docs/images/moye-mac-1.7.0.gif)

<p align="center">
  <img src="docs/images/moye-mobile-1.7.0.gif" alt="1.7.0 手机版" width="350">
</p>

## 快速使用

以下操作适用于 **1.6.2**。旧版用户请参阅 [1.6.1](https://github.com/xulianghhu/Moye/blob/88f8fd60ad554721a9b304dd9edb38338c7116a8/README.md)、[1.6.0](https://github.com/xulianghhu/Moye/blob/fd1aec67758a64c1dbfdd0c59aeddd327847150e/README.md)或 [1.5.2 使用说明](https://github.com/xulianghhu/Moye/blob/7b211989f1cbde9ef0136975bc1e5784dc5d82c4/README.md)。

旧版 Mac 演示：[1.6.1（构建 20）](docs/images/moye-mac-1.6.1.gif) · [1.6.0（构建 19）](docs/images/moye-mac-1.6.0.gif) · [1.5（构建 17）](docs/images/moye-mac-1.5.gif) · [1.4](docs/images/moye-mac-1.4.gif)

1. **添加文稿**。初次使用可点「更多操作 → 用示例新建」，试排[《江南小記》](resources/samples/江南小記.txt)。空队列里的示例只供预览。
2. **排版与校读**。选择正文字体，在「更多配置」里调整句读、版心和封面配色。点目录跳正文，点「样页」检查注释、夹注和诗词，滚轮可放大到 4 倍。
3. **校改与生成**。点正文旁的「校改」可改字、标专名线。也可改题签、跨页选栏或按正文页码删页。选择保存位置后生成选中稿或整批文稿。校改不改原件，**清空队列或退出前请先导出**。

**1.6.1 新增书页背景**：桌面打开「更多配置」，窄屏打开「排版设置」。默认无背景，可选玉版宣、竹纸、旧藏本、青山笺、洒金笺、薛涛笺、松花笺。普通文稿的印刷目录和正文共用同一纸样，预览与五种输出一致。封面单独在「封面配色」中调整，保版原页和导航菜单不变。

**六款正文字体**：全字齊楷、一點明體、霞鶩文楷 TC、朱雀仿宋、思源宋體 TC、昭源黑體。升级后，源流明體 TC · 丹版和粉圓的旧偏好分别改用思源宋體 TC 和昭源黑體。脚本请按[字体迁移说明](docs/development.md#格式与版本兼容)更新。

可导入 TXT、Word（DOCX）、文字 EPUB、可提取文字的 PDF，以及无保护的 MOBI7 / KF8 文字书（`.mobi`、`.azw`、`.azw3`）。普通导入不做 OCR，不读取加密、受 DRM 保护或限制复制的文件。Word 和 TXT 仅供导入。

### 五种输出

| 输出 | 入口与用途 |
| --- | --- |
| PDF（默认） | 「输出格式」：可检索文字、书签和内部跳转，适合打印。 |
| 定版 EPUB 3 | 「输出格式」：普通稿保留 SVG 文字，可重新导入正文；保版书为图版。 |
| HTML 仿真翻页书 | 「输出格式」：单文件离线阅读，用允许 JavaScript 的现代浏览器打开，不作为原稿导入。 |
| 当前页 PNG | 右键书页或「更多操作」：保存完整封面、目录或正文页，1100 × 1556 像素。macOS 也可复制图片。 |
| 选页长图 | 同一菜单输入正文页码，如 `1,3-4`，去重后最多 5 页，按页码升序合成一张 PNG。 |

重新打开核验通过的墨叶整书 PDF 可**保版换签**，不重排正文。保版原页预览、原页图片及图版 EPUB / HTML 需要原页渲染器。详见[工作台指南](app/README.md#快速开始)和[格式与版本兼容](docs/development.md#格式与版本兼容)。

## 本版新功能

以下为 **1.6.2（构建 21）** 相对 1.6.1 的主要变化：

- [正文就地校改](docs/user-guide.md#正文就地校改)：在可重排稿的竖栏中点字或拖选，改字、标专名线、逐次撤销。不会覆盖原件，退出前请另行导出。
- [桌面分组配置](docs/user-guide.md#桌面分组配置)：点常驻的封面与纸样组合直达设置。四款版式小样可直接套用；「白文」只切换标点。在[模板详情](docs/user-guide.md#版式模板与白文)里可试调《江南小記》实时样页，保存模板或应用到本稿。
- [自动题签与版心](docs/user-guide.md#自动题签与版心书名)：只显示主书名，不带括注和明确分隔的副题。原书目和篇名保留，手填题签只改封面。
- [古籍 OCR](app/README.md#古籍-ocr)：仅 macOS，使用系统 Vision 离线识别扫描 PDF 或 JPG、PNG 书影。可按栏对照原图、手绘分区、保存后续校，再加入排印队列。待核自动栏可按需[原图复读](docs/user-guide.md#原图复读)，不自动改稿。
- [缺字核查与底本对勘](docs/user-guide.md#缺字与异体字清单)：用其他内置字体补同码字形；逐处对照两稿，另排校订副本。导入 EPUB 时核对重复目录和[跨篇注释](docs/user-guide.md#epub-跨篇注释)。
- [分册与线装打印](app/README.md#分册与线装打印)：在普通文稿的「更多操作」中按卷或每册最大叶数另存打印 PDF。A4 或 A3 横向单面印，字面朝外逐张对折，右侧装订。与上述五种输出分开，不改变屏幕对开预览。
- [翻页书切换装帧](docs/user-guide.md#翻页书切换装帧)：新导出的离线 HTML 可在宽屏对开时切换蝴蝶装与线装，保留当前页和跳转位置。已有 HTML 需重新导出。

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

以下命令在本分支构建的是 **1.7.0 开发版**。复现正式版请使用 [v1.6.2 标签源码](https://github.com/xulianghhu/Moye/tree/v1.6.2)。每段命令均从仓库根目录开始，示例使用 macOS / Linux shell。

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

面向 `main` 的 PR 新建、重新打开或更新提交时，[Test Moye](.github/workflows/test.yml) 对 PR 头提交运行 Rust、Python ABI、Flutter 和 macOS 原生回归。它与五端打包分开，不生成下载包。详见[检查范围与本地复现](docs/testing.md#pr-自动回归)。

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

向 `main` 新建或更新 PR 时，[Build Moye](.github/workflows/build-app.yml) 会检出 PR 的实际头提交，分别构建 macOS、Windows x64、Linux x64、Android 和 iOS；单端失败不会取消其余端。也可在 Actions 手动选择分支运行。构建使用 Flutter 3.50.4 和原生工程的 Rust 桥，归档前检查桥、字体、索引、纸样缩略图和许可。

登录 GitHub，在 **Actions → Build Moye → 对应提交 → Artifacts** 下载试用包（保留 14 天）。当前 `main` 每端只上传一个程序 ZIP，不再嵌套压缩。SHA-256 在该次构建的 **Summary** 中，按上方方法校验 ZIP 本身；本地打包脚本另存 `.sha256`，不作为附件上传。

试用包不等于正式发布。维护者将成品和校验文件放入项目根 `dist/`，不要覆盖旧包。签名和可选 PDFium 的限制见[下载与安装](#下载与安装)。

**Release 构建不是正式发布。** 仓库没有一键发版脚本。先核对 [Flutter 版本与构建号](app/pubspec.yaml)（本分支 `1.7.0+22`）、[Rust 工作区版本](engine/Cargo.toml)（`1.7.0`）、锁文件及[更新日志](CHANGELOG.md)。在干净的检出中用 `git status --short` 和 `git rev-parse HEAD` 确认并记录构建提交，再运行测试、构建和验收。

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
3. **先建草稿**。在 [GitHub Releases](https://github.com/xulianghhu/Moye/releases) 选择已核实的标签，或将 `tag` 和 `notes` 设为标签名和发布说明路径，运行 `gh release create "$tag" --verify-tag --draft --notes-file "$notes"`。仅上传五个版本化的程序 ZIP，将各包 SHA-256 写入正文，不上传独立校验文件、裸 APK 或其他归档。
4. **核对后发布**。核对附件名、大小、摘要和解压后的程序入口，在正文注明变更、系统要求、签名和已知限制。试用版标为预发布；发布正式版后，确认首页「下载最新正式版」跳到预期版本，再更新安装说明和版本示例。

## 反馈与贡献

请在 [Issues](https://github.com/xulianghhu/Moye/issues) 提供版本与构建号、系统和架构、输入格式、复现步骤及预期与实际结果。排版问题可附能复现的最短脱敏文本或截图，不要上传私人书稿。

参与开发前请阅读[协作约定](AGENTS.md)，先确认目标分支与改动范围。提交变更时说明验证方式、受影响的平台和未实测项，并为行为变化补充回归用例。

## 许可

仓库目前未声明统一的项目源码许可证。字体和第三方组件各有授权，不能据此推断整个项目采用同一许可。分发时请核对并保留[字体来源](resources/licenses/字体来源.txt)、[各字库许可](resources/licenses/)和[引擎第三方声明](engine/licenses/THIRD-PARTY.txt)；另附 PDFium 时还需随包提供对应的完整许可。
