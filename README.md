# 墨叶 Moye

墨叶是一款 macOS 古籍排版工具，可在本地将 EPUB、TXT、DOCX 和文字版 PDF 批量排印为可检索的竖排 PDF。支持简转繁、诗词分层、双行夹注、书签目录、六款字体和自选封面底色。

**[免费下载 Moye-1.4-Mac.zip](https://github.com/xulianghhu/Moye/releases/download/v1.4/Moye-1.4-Mac.zip)** · 93.62 MiB · [查看发布页](https://github.com/xulianghhu/Moye/releases/tag/v1.4)

适用于 **Apple Silicon（M 系列芯片）** 的 Mac，系统要求 **macOS 13 或更高版本**。不支持 Intel Mac。可在苹果菜单  →「关于本机」查看芯片和系统版本。

## 安装与首次打开

1. 从本页下载 `Moye-1.4-Mac.zip`。GitHub 自动生成的 `Source code` 压缩包是源码，不是可直接打开的应用。
2. 双击 ZIP 解压，将「墨叶.app」拖到「应用程序」文件夹，再双击打开。
3. 本版使用临时签名（ad hoc），未经 Apple 公证。若 macOS 提示无法验证开发者，请先确认下载来源并核对下方校验值。仅在确认可信后，前往「系统设置」→「隐私与安全性」，在「安全性」中找到刚被阻止的「墨叶」，点「仍要打开」并按提示确认。

无需关闭系统安全功能。若文件校验不符，或系统报告文件已损坏、含有恶意软件或会损害电脑，请勿继续打开。[Apple 关于安全打开 Mac 应用的说明](https://support.apple.com/zh-cn/102445)

## 核对下载文件

ZIP 文件大小：98,164,492 字节。若下载到默认的「下载」文件夹，可在「终端」中执行以下命令核对 ZIP（不是解压后的应用）：

```sh
shasum -a 256 ~/Downloads/Moye-1.4-Mac.zip
```

预期 SHA-256：

```text
ed711a57319a190f3540a4ebd2df3dd4ec4f6a425339fcdef038d56f1ebfdde3
```

安装后无需额外安装字体或运行环境。使用方法见应用菜单「墨叶」→「使用说明」。

## 从源码构建

在 Apple Silicon Mac 上安装 Apple Command Line Tools，进入本仓库根目录运行：

```sh
./build.sh
```

应用和 ZIP 输出至 `build/`。免编译安装包在本仓库的 [Releases](https://github.com/xulianghhu/Moye/releases) 中。

详见[构建与测试说明](README.txt)、[使用说明](Resources/使用说明.txt)和[字体来源及许可](Resources/字体来源.txt)。
