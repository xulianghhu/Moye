墨叶 1.5.2（构建 18） · Apple Silicon，macOS 13 或更高版本（Windows 版见 Windows/README.txt）

使用
完整 ZIP 直接解压。将「墨叶.app」拖到「应用程序」，双击打开。应用是本地临时签名，未经 Apple 公证。若系统阻止首次运行，请先核实来源，再到「系统设置 → 隐私与安全性」查看该应用的「仍要打开」选项。无需关闭系统安全功能。
完整操作和格式范围见 Resources/使用说明.txt，应用菜单「墨叶 → 使用说明」也可打开。
正文和目录分别记页。在主窗口或放大预览点目录题名或页码可跳到正文。换字体或版心复用现有排版；会改变分页的设置可按原文位置显示「局部试排」，翻页或跳转时再按需定位。首次导入仍要读取全文、识别标题与注号。
「移除版权页」默认关闭，仅跳过能明确识别的独立版权页或章节。智能排版时，识别出的诗词署名以小字接在题目下方。夹注按双行小字自然分排，单字不拆。

从源码构建
在 Mac 上安装 Apple Command Line Tools（含 Swift、clang、python3），在本目录运行：
    ./build.sh
可传入一个输出目录（路径相对于源码根目录，或使用绝对路径）。默认生成 build/墨叶.app 和 build/墨叶-1.5.2-Mac.zip。构建脚本使用系统 Python 3 标准库打包以保留 UTF-8 文件名；应用运行不需要 Python、开发工具、网络服务或额外字体。

结构
Sources/main.swift、Window.swift、Model.swift：AppKit 生命周期、SwiftUI 窗口、拖放与串行任务。
Sources/Import.swift、EPUB.swift、Zip.h：系统 libarchive 内存读取，Foundation XML、PDFKit 和系统简繁转换。
Sources/Kindle.swift：无 DRM MOBI、AZW、AZW3 共用独立的 KindleReader，按内容读取 MOBI7 或 KF8，恢复文字、OPF 和 NCX 后复用 EPUB 排版。Tools/Kindle 内含 libmobi 0.12 的无加密源码与构建入口；组件单独按 LGPL-3.0-or-later 分发，见 NOTICE.txt，成品附带源码及许可。无需另装解析器。
Sources/Legacy.swift：按内容流读取墨叶 1.0 竖排 PDF。Sources/Study.swift：体裁、层级、注号和尾注配对。
Sources/Cover.swift：题签、版心和署名，七款配色和自选 sRGB 纯色底配白签；为可识别的墨叶 1.1 至 1.5.2 成书及内部预览版成书增删封面或换色，不重排正文。预览将透明题签叠在所选底色上，拖动系统色盘时不需要重新读取原书。
Sources/Typeface.swift：十种正文字体及回退顺序，默认全字齊楷。正文字体只替换汉字，沿用原标点和版面度量。
Sources/Layout.swift：栏位、夹注、题注、诗联与目录分页。Sources/Render.swift：CoreText、Quartz PDF、书签与内部跳转、同目录临时文件及独占重命名。
1.5.1 将卷名与编号篇题分级，卷首另页、篇题连排。正文超过 64 页时，按篇成批释放已定页的绘制数据，定位目录后重放正文并校验页数和导航。按页、栏、文字段和导航数量估算工作量，预算为 1 GiB 等价值，并非进程内存上限；全文、单篇、目录及 PDF 元数据仍占内存。
Sources/Queue.swift：文件夹遍历、重复项过滤、可选的无窗口批量入口。
Sources/FixedEPUB.swift：在 --export 后加 --epub，从临时 PDF 按页生成带导航和跳转热区的 EPUB 3 固定版。使用系统 ImageIO 和 zlib，普通 ZIP（不支持 ZIP64）；不加此参数仍输出 PDF。

复核
正常使用不需要终端。开发者可用以下命令检查已构建的应用，输出目录须已存在：
    build/墨叶.app/Contents/MacOS/InkLeaf --export [--epub] [--traditional] [--no-cover] [--vermilion] [--half-rail] [--omit-copyright] [--font=kai|ming|genryu|wenkai|zhuque|serif|sung|iansui|huninn|hei] 输出目录 文件或文件夹…
默认原有样式、完整版心。--vermilion 对应朱色句读（兼容旧参数 --wood），使用 InkWood.ttf，可在装有 fontTools 的开发环境用 python3 Tools/wood.py 重新生成。--half-rail 独立开启半边版心。--omit-copyright 对应移除版权页。
半边版心从目录起两面一叶，封面不计。正面版心在左，反面在右，共用正面题记和叶码。预览只计目录栏数，必要时量长题，不预排全部正文。实际跳转仍按页定位。
可选回归测试需要独立的开发环境和 PyMuPDF（不随应用分发）：
    python3 Tools/regression.py build/墨叶.app
Kindle 回归另需 calibre 的 ebook-convert，仅用于从自写文本生成三种无保护样书：
    python3 Tools/kindle_test.py /Applications/calibre.app/Contents/MacOS/ebook-convert build/墨叶.app/Contents/MacOS/InkLeaf
可选窗口冒烟测试（另行编译测试入口，非发布包）：
    UI_TEST=1 ./build.sh ui-build
    mkdir -p ui-output
    ui-build/墨叶.app/Contents/MacOS/InkLeaf "$PWD/ui-output" "$PWD/window.png" "$PWD/Resources/江南小記.txt"
测试入口默认从松墨切换到自定义朱砂，检查切色时复用预览，并核对输出底色。可在该命令前加 INK_TEST_RGB=427E73 试自定义颜色；输入上一次输出的 PDF 可检查成书换色。加 INK_TEST_EDITS=themes 并传入两份文稿（第一份有作者）可检查七种配色、深浅纯色、隐藏与恢复署名。
加 INK_TEST_FACE=genryu 等可验证正文字体切换、预览页和队列输出。正式包不含测试入口。
加 INK_TEST_PAGING=1 可验证目录、正文和放大预览翻页。可分别传入多页、单页及已排成书的样本。

字体与资源
Resources/InkLeaf.ttf、InkLeafExt.ttf 是按 SIL OFL 1.1 改制并更名的竖排楷体，源自 @xiao-xue-seng/tw-kai-aligned 1.0.3 的 base 与 ext-b；版权及授权见 Resources/OFL.txt。竖排旋转和标点度量已预制，PDF 中仍按连续文字写出。源码包已含这些字体，无需重新生成。如需修改字形，先在独立开发环境安装 fonttools 和 brotli，使用 python3 Tools/font.py /path/to/unpacked/package。江南小記.txt 是应用内示例，不含用户原书。

图标：Resources/D-玄金.png 和同名 SVG 为原图。Tools/icon.py 用内置全字齊楷在书签中竖题「墨葉」，生成 Resources/InkLeaf.png 和 Windows/Moye.ico。仅修改图标时需安装 fonttools、Pillow、PyMuPDF 并运行 python3 Tools/icon.py。正常构建直接使用已生成资源，Mac 由 Tools/icon.swift 和 iconutil 生成多尺寸 ICNS。

其余九款的版本、原文件名、下载地址和授权见 Resources/字体来源.txt。构建应用无需重新生成字体。若需调整字库，将原文件放在同一目录，安装 fonttools，运行 python3 Tools/columns.py /path/to/fonts；末尾可加一个或多个字体参数，仅重建指定字体。新增四款对应 sung（昭源宋體）、iansui（芫荽）、huninn（粉圓）、hei（昭源黑體）。
