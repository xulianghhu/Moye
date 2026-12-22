# 墨叶 Moye

墨叶是一款适用于 macOS 和 Windows 的古籍排版工具。拖入电子书或文稿，即可在本机预览、调整并批量生成从右向左阅读的竖排书。

默认生成可检索的 PDF，也可导出保留原版式的 EPUB 3 图片书。导出前可整页预览、编辑封面题签，或按页、按列删除正文。

## [墨叶 1.5.2](https://github.com/xulianghhu/Moye/releases/tag/v1.5.2) · 构建 18 · 免费下载

[查看更新日志](CHANGELOG.md) · [所有正式版本](https://github.com/xulianghhu/Moye/releases)

| 完整安装包 | 系统要求 | 大小（字节） |
| --- | --- | ---: |
| [Mac 版](https://github.com/xulianghhu/Moye/releases/download/v1.5.2/Moye-1.5.2-Mac.zip) | Apple Silicon（M 系列），macOS 13 或更高版本；不支持 Intel Mac | 128,759,723 |
| [Windows 便携版](https://github.com/xulianghhu/Moye/releases/download/v1.5.2/Moye-1.5.2-Windows-x64.zip) | Windows 10 1809 或更高版本、Windows 11，x64 | 175,650,782 |

只需下载对应平台的一个 ZIP，无需安装字体或运行环境。GitHub 自动生成的 `Source code` 是源码，不是应用。旧版 [1.5.1](https://github.com/xulianghhu/Moye/releases/tag/v1.5.1)、[1.5](https://github.com/xulianghhu/Moye/releases/tag/v1.5) 和 [1.4（Mac）](https://github.com/xulianghhu/Moye/releases/tag/v1.4) 仍可下载。

## Mac 操作演示 · 构建 17

以《古文選讀》为例，演示如何换封面、修改书名、隐藏或恢复署名，从目录跳转到《兰亭集序》，再选列删除、切换字体和放大查看朱色句读。

![墨叶 Mac 构建 17：编辑题签、从目录跳转、选列删除与放大预览](docs/images/moye-mac-build17-demo.gif)

[单独查看动图](docs/images/moye-mac-build17-demo.gif) · [旧版 1.4 演示](docs/images/moye-mac-1.4.gif)。动图录制于构建 17，未展示构建 18 新增的 EPUB 导出；新版将「玄金」移到了配色列表首位。

## 使用方法 · v1.5.2

### 导入与排版

- **导入文档**：拖入 EPUB、TXT、DOCX、带可提取文字层的 PDF 或无 DRM 的 MOBI、AZW、AZW3，也可直接添加文件夹。
- **智能竖排**：按篇章、诗联和词阕从右向左竖排，可按需开启简转繁。
- **字体与句读**：内置十款正文字体，默认全字齊楷。可分别开启朱色句读和半边版心。朱色句读下，夹注隐藏标点和外括号，保留书名旁的波浪线，PDF 文字层仍保留原标点。
- **目录与注释**：自动生成可点击的目录和书签，夹注排成双行小字，点击配对的注号可在正文与注释间往返。
- **前置页处理**：可选「移除版权页」，仅跳过明确识别的独立版权页。识别出的 EPUB 书内链接目录不再重复排入正文，不受此开关影响。

Kindle 导入支持 256 MiB 以内的 MOBI7 和 KF8 文字书，混合版只取 KF8。不解密，不支持 KFX、Print Replica、词典或纯图片书。旧书可能缺少多级目录，请在预览中核对。

### 封面与题签

开启「自动封面」后，选中队列中的书，即可直接修改自动识别的标题和作者。未识别到作者时留空。**清空标题会恢复自动书名，清空作者则隐藏署名**；点击作者旁的回转箭头才恢复自动署名。题签逐书保存，不改正文、版心、目录、文件名或书籍元数据。

配色对整批文档生效。依次可选玄金、松墨（默认）、靛青、紫檀、青瓷、宣朱、朱砂和自定义。选「自定义」后，直接点六种纯色之一或自由取色，题签使用白底、深色边框与文字。

### 预览与删改

主窗口和放大预览都按窗口大小居中显示整页。点「放大细节」查看局部，点「适合整页」返回。正文和目录分别记页，点目录题名或页码可跳转。长书先排开篇，翻页时再续排。「…」表示总页数未定，「待排」表示对应的正文页码未定。导出时完整排印，无需先翻到底。

- **选列删除**：在「正文」或「诗词」预览中点「选列删除」，依次点首尾两列。可反向或跨页选择，点同一列两次只选该列。核对高亮后确认，选中栏内的双行夹注一并删除。
- **整页删除**：点「删页」移除当前页，或输入 `1,3,5-8` 等页码范围。以删除前的正文预览页码为准，不计封面和墨叶生成的目录。

删除按原文内容定位，后文自动接排，换样式不会恢复已删文字。可在「删页」中撤销上次删除或恢复全部。题签和删改只在本次队列中保留，不改原件。已排好的墨叶 PDF 只能调整封面；要删改正文请导入原始文档。

### 批量导出

在「保存到」旁选择格式，再点「生成 PDF」或「生成 EPUB」。切换格式会将队列重置为待生成，保留本次编辑和已保存的文件。重名自动编号，不覆盖原件。

| 格式 | 适用场景 | 阅读限制 |
| --- | --- | --- |
| PDF（默认） | 搜索、复制正文或打印 | 竖排文字的选取顺序取决于阅读器 |
| EPUB 3 固定版 | 在电子书阅读器保留与 PDF 相同的封面、目录、竖排、夹注和分页 | 每页为 1100 × 1556 像素的 PNG，正文不可重排、搜索、复制或作为文字书重新导入 |

EPUB 指定从右向左翻页，包含分级导航和可点击的目录、版心与配对注号。请使用支持固定版的阅读器；部分阅读器可能忽略翻页方向或链接。转换期间需留出临时 PDF 和成品的磁盘空间，超大书请分册导出。

## 安装与首次打开

**Mac**：双击 ZIP 解压，将「墨叶.app」拖到「应用程序」文件夹，再双击打开。本版使用临时签名（ad hoc），未经 Apple 公证。若 macOS 提示无法验证开发者，请先确认下载来源并核对下方校验值。仅在确认可信后，前往「系统设置」→「隐私与安全性」，在「安全性」中找到刚被阻止的「墨叶」，点「仍要打开」并按提示确认。

**Windows**：右键 ZIP →「全部解压」，进入 `Moye` 文件夹双击 `Moye.exe`，不要单独移动 EXE。启动器未签名；已在 Mac 上验证 Qt 界面和导出逻辑并检查 Windows 包，尚未在 Windows 实机启动。

无需关闭系统安全功能。若文件校验不符，或系统报告文件已损坏、含有恶意软件或会损害电脑，请勿继续打开。[Apple 关于安全打开 Mac 应用的说明](https://support.apple.com/zh-cn/102445)

## 核对下载文件

在下载文件夹中核对 ZIP 的 SHA-256（不是解压后的应用）。Mac 用「终端」，Windows 用 PowerShell：

```sh
shasum -a 256 Moye-1.5.2-Mac.zip
```

```powershell
Get-FileHash .\Moye-1.5.2-Windows-x64.zip -Algorithm SHA256
```

预期 SHA-256：

```text
d693c2895d0d2ce5ff7e4bc34d4ca9d9ea6171cbd25c56f95adb1ef0880fe73a  Moye-1.5.2-Mac.zip
5bedfcf54955f622fa51af2eae2888865d9d87db8cfaa2e65ca4efeeb20af70e  Moye-1.5.2-Windows-x64.zip
```

使用方法见 Mac 应用菜单「墨叶」→「使用说明」，或在 Windows 版中按 F1。

## 从源码构建

正式版源码见 [v1.5.2 标签](https://github.com/xulianghhu/Moye/tree/v1.5.2)。本地构建生成 `墨叶-1.5.2-Mac.zip` 或 `墨叶-1.5.2-Windows-x64.zip`。上方校验值仅适用于 GitHub 发布的安装包。

两个平台都会构建独立的 KindleReader，随包提供其源码、构建脚本与许可，详见 [KindleReader 说明](Tools/Kindle/NOTICE.txt)。

在 Apple Silicon Mac 上安装 Apple Command Line Tools，进入本仓库根目录运行：

```sh
./build.sh
```

Mac 应用和 ZIP 输出至 `build/`。详见 [Mac 构建与测试说明](README.txt)、[使用说明](Resources/使用说明.txt)。

Windows 版可使用 Python 3.13、pip 和 ziglang 0.14.1 在 Windows、macOS 或 Linux 上构建。运行 `python Windows/build.py`，便携 ZIP 输出至 `dist/`。详见 [Windows 构建与测试说明](Windows/README.txt)、[使用说明](Windows/使用说明.txt)和[第三方许可](Windows/第三方许可.txt)。两端共用[字体与许可](Resources/字体来源.txt)。
