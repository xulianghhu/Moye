# 墨叶 Moye

墨叶在本机将文稿和电子书排成古籍式竖排书页，可直接在书页上校改、批注，再导出成书。

**1.7.0（构建 22）已发布** · **[下载最新正式版](https://github.com/xulianghhu/Moye/releases/latest)** · **[《墨叶使用手册》](docs/user-guide.md)**

## 工作台演示

**桌面版**

![1.7.0 桌面版](docs/images/moye-mac-1.7.0.gif)

**手机版**

<p align="center">
  <img src="docs/images/moye-mobile-1.7.0.gif" alt="1.7.0 手机版" width="350">
</p>

## 下载与安装

在发布页的 **Assets** 中选择对应平台的程序 ZIP，按发布说明核对同名文件的 SHA-256，再完整解压一次。`Source code` 是源码，不是安装包。升级前请备份原稿、退出旧版，将新版解压到新目录。

| 平台 | 安装方式与限制 |
| --- | --- |
| macOS 13 及以上 | Apple Silicon 与 Intel 通用。将 `moye.app` 拖入「应用程序」。仅临时签名，未经 Apple 公证。 |
| Windows x64 | 运行 `moye.exe`，保留同目录的 DLL 和 `data/`。无发行签名。 |
| Linux x64 | 保留完整的 `bundle/`，运行 `./bundle/moye`。基于 Ubuntu 24.04 构建，需兼容的 GTK 3 和桌面文件选择服务。 |
| Android 7.0 及以上 | 解压得到 APK，含 arm64-v8a、armeabi-v7a、x86_64。调试签名，**仅供测试**，不保证能覆盖安装。 |
| iOS 15 及以上 | arm64 未签名的 `Runner.app`，不是 IPA，**不能直接安装**。上机需自行配置证书和描述文件并签名。 |

五端构建通过不代表均已实机验证。Windows、Linux 和 Android 包不含 PDFium。打开核验通过的墨叶成书 PDF 时，这三端可保版换签，但不能预览或保存原页，也不能生成保版 EPUB 或 HTML。普通稿不受影响。

## 快速使用

1. **打开文稿**。初次使用，点「更多操作 → 用示例新建」试排《江南小記》。也可用「添加文档」打开 TXT、DOCX、文字 EPUB、可提取文字的 PDF 或无保护的 MOBI7 / KF8 文字书。扫描件请在支持繁体中文离线识别的 Mac 上用「古籍 OCR」。
2. **试排版式**。桌面点「详细排版」，手机点底栏「排版」。在当前稿副本上试选书衣、纸样和字体，调整刻本行格，满意后再应用。桌面预览空间足够时自动对开。
3. **校读正文**。桌面点「校对与批注」，手机点「校对」。沿竖栏选字，可改字、标专名、写眉批、插图，或在「行款」中按段指定经、注、疏。用「对照」核对原文或比较两个版本；查看 OCR 书影需在 Mac 上授权访问原件。

手机上从「书稿与输出」保存或导出。**生成成品不会保存可编辑书稿。**

- **继续校改 →「保存书稿」**：将单本可重排稿的文字、批注、图版和版式另存为 `.moye`，下次用「添加文档」重开。书稿未加密，可能含隐藏的批语；不保存撤销记录，退出后也不会自动恢复队列。
- **阅读或打印 →「生成」**：整书可选 PDF、定版 EPUB 或单文件离线 HTML。若只想分享几页，右键书页或点「更多操作」，可保存当前页 PNG，或选最多 5 个正文页合成一张长图。

## 开发与测试

`engine/` 中的 Rust 引擎负责导入、竖排分页和导出，`app/` 中的 Flutter 工作台通过 FFI 复用排版结果。复现正式版请使用 `v1.7.0` 标签。

以下以 macOS 为例，需完整 Xcode、Rust stable（最低 1.85）、Flutter 3.50 及以上（Dart 3.14）和 Python 3.11 及以上。每段命令都从仓库根目录执行，测试和打包前先准备资源与依赖。

### 运行工作台

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
(cd app && dart tool/prepare.dart && flutter pub get --enforce-lockfile)
(cd app && flutter run -d macos)
```

### 运行测试

```sh
(cd engine && cargo fmt --all -- --check && cargo test --workspace --locked)
cargo build --manifest-path engine/Cargo.toml --release --locked -p moye-bridge
python3 -m unittest discover -s tests -v
(cd app && dart format --output=none --set-exit-if-changed lib test tool &&
  flutter analyze --no-pub && flutter test --no-pub)
```

## 打包与发布

在干净的检出中构建 macOS 通用包。归档脚本核对双架构、签名和资源，将 ZIP 与校验文件写入根目录 `dist/`，不覆盖旧包。

```sh
(cd app && flutter build macos --release --no-pub) &&
  SOURCE_SHA="$(git rev-parse HEAD)" python3 .github/scripts/package.py macos
```

1. 确认同一提交的 **Build Moye** 和 **Test Moye** 均通过。解压五端原始 ZIP，核对版本、架构、入口、签名和 SHA-256，记录启动、导入和导出的实测范围。
2. 获得发布确认后，在实际通过构建和验收的提交上打标签，不移动已有标签。用该标签创建发布草稿，只上传五个按版本命名的原始 ZIP，不重新压缩。
3. 在正文写明变更、系统要求、限制及各包 SHA-256。核对附件名、大小和摘要后发布，确认最新正式版入口指向新版本，同步更新文档。不要把 `dist/` 提交到 Git。

[开发指南与命令行](docs/development.md) · [各平台构建](app/README.md#准备与运行) · [回归与验收](docs/testing.md) · [更新日志](CHANGELOG.md) · [问题反馈](https://github.com/xulianghhu/Moye/issues)

## 许可

仓库未声明统一的项目源码许可证。分发时请保留[字体许可与来源](resources/licenses/)和[引擎第三方声明](engine/licenses/THIRD-PARTY.txt)。另附 PDFium 时还需提供其完整许可。
