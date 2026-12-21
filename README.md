# 墨叶 Moye

墨叶是一款适用于 macOS 和 Windows 的古籍排版工具，能将电子书和文稿排成可检索的竖排 PDF。

## [墨叶 1.5](https://github.com/xulianghhu/Moye/releases/tag/v1.5) · 免费下载

| 完整安装包 | 系统要求 | 大小（字节） |
| --- | --- | ---: |
| [Mac 版](https://github.com/xulianghhu/Moye/releases/download/v1.5/Moye-1.5-Mac.zip) | Apple Silicon（M 系列），macOS 13 或更高版本；不支持 Intel Mac | 98,200,625 |
| [Windows 便携版](https://github.com/xulianghhu/Moye/releases/download/v1.5/Moye-1.5-Windows-x64.zip) | Windows 10 1809 或更高版本、Windows 11，x64 | 145,501,642 |

只需下载对应平台的一个 ZIP，无需安装字体或运行环境。GitHub 自动生成的 `Source code` 是源码，不是应用。[旧版 1.4（Mac）](https://github.com/xulianghhu/Moye/releases/tag/v1.4) 仍可下载。

## 墨叶 1.5 主要功能

- **导入文档**：拖入 EPUB、TXT、DOCX 或带可提取文字层的 PDF，也可直接添加文件夹。
- **智能竖排**：按篇章、诗联和词阕从右向左竖排，可按需开启简转繁。
- **翻页预览**：正文和目录按需续排、分别记页，放大后也能翻页，换字体时停留在当前页。
- **字体与封面**：可选六款正文字体，封面底色可用预设色或自定义颜色。
- **目录与注释**：自动生成可点击的目录和书签，夹注排成双行小字，点击配对的注号可在正文与注释间往返。
- **批量导出**：在本机离线批量生成可检索的 PDF，遇到同名文件自动编号，不覆盖原件。

长书导入时仍需读取全文、识别标题和注释，但只先排开篇，静置时不会继续排版。「…」表示总页数未定，「待排」表示目录项的正文页码未定。点击「生成 PDF」即可完整排印，无需先翻到底。

## 操作演示（Mac 版 1.4）

![用墨叶 Mac 版 1.4 排印《周邦彦选集》：预览竖排正文、切换字体、调整封面颜色并导出 PDF](docs/images/moye-mac-1.4.gif)

## 安装与首次打开

**Mac**：双击 ZIP 解压，将「墨叶.app」拖到「应用程序」文件夹，再双击打开。本版使用临时签名（ad hoc），未经 Apple 公证。若 macOS 提示无法验证开发者，请先确认下载来源并核对下方校验值。仅在确认可信后，前往「系统设置」→「隐私与安全性」，在「安全性」中找到刚被阻止的「墨叶」，点「仍要打开」并按提示确认。

**Windows**：右键 ZIP →「全部解压」，进入 `Moye` 文件夹双击 `Moye.exe`，不要单独移动 EXE。启动器未签名；已在 Mac 上验证 Qt 界面和导出逻辑并检查 Windows 包，尚未在 Windows 实机启动。

无需关闭系统安全功能。若文件校验不符，或系统报告文件已损坏、含有恶意软件或会损害电脑，请勿继续打开。[Apple 关于安全打开 Mac 应用的说明](https://support.apple.com/zh-cn/102445)

## 核对下载文件

在下载文件夹中核对 ZIP 的 SHA-256（不是解压后的应用）。Mac 用「终端」，Windows 用 PowerShell：

```sh
shasum -a 256 Moye-1.5-Mac.zip
```

```powershell
Get-FileHash .\Moye-1.5-Windows-x64.zip -Algorithm SHA256
```

预期 SHA-256：

```text
66088165c345a141495fd52746685e077f47182ebad54cc5fe9bb175fc39afee  Moye-1.5-Mac.zip
7de3724efeb48b92eaddfce5c5323b7afc10ecf4285cd62e885c70b8fa2dac19  Moye-1.5-Windows-x64.zip
```

使用方法见 Mac 应用菜单「墨叶」→「使用说明」，或在 Windows 版中按 F1。

## 从源码构建

在 Apple Silicon Mac 上安装 Apple Command Line Tools，进入本仓库根目录运行：

```sh
./build.sh
```

Mac 应用和 ZIP 输出至 `build/`。详见 [Mac 构建与测试说明](README.txt)、[使用说明](Resources/使用说明.txt)。

Windows 版可使用 Python 3.13、pip 和 ziglang 0.14.1 在 Windows、macOS 或 Linux 上构建。运行 `python Windows/build.py`，便携 ZIP 输出至 `dist/`。详见 [Windows 构建与测试说明](Windows/README.txt)、[使用说明](Windows/使用说明.txt)和[第三方许可](Windows/第三方许可.txt)。两端共用[字体与许可](Resources/字体来源.txt)。
