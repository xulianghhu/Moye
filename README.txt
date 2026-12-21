墨叶 1.5  ·  Apple Silicon，macOS 13 或更高版本（Windows 版见 Windows/README.txt）

使用
完整 ZIP 直接解压。将「墨叶.app」拖到「应用程序」，双击打开。应用是本地临时签名，未经 Apple 公证。若系统阻止首次运行，请先核实来源，再到「系统设置 → 隐私与安全性」查看该应用的「仍要打开」选项。无需关闭系统安全功能。
完整操作和格式范围见 Resources/使用说明.txt，应用菜单「墨叶 → 使用说明」也可打开。
在「正文／诗词」和「目录」中点「上一页」「下一页」翻页，点击书页放大后也可翻页和换字。两栏分开记页，换字体不重排，换书或调整排版开关后重置。导入仍读取全文、识别标题与注号，正文和目录分别按需续排，导出才执行完整排版。

从源码构建
在 Mac 上安装 Apple Command Line Tools（含 Swift、clang、python3），在本目录运行：
    ./build.sh
可传入一个输出目录（路径相对于源码根目录，或使用绝对路径）。默认生成 build/墨叶.app 和 build/墨叶-1.5-Mac.zip。构建脚本使用系统 Python 3 标准库打包以保留 UTF-8 文件名；应用运行不需要 Python、开发工具、网络服务或额外字体。

结构
Sources/main.swift、Window.swift、Model.swift：AppKit 生命周期、SwiftUI 窗口、拖放与串行任务。
Sources/Import.swift、EPUB.swift、Zip.h：系统 libarchive 内存读取，Foundation XML、PDFKit 和系统简繁转换。
Sources/Legacy.swift：按内容流读取墨叶 1.0 竖排 PDF。Sources/Study.swift：体裁、层级、注号和尾注配对。
Sources/Cover.swift：题签、版心和署名，六种预设和自选 sRGB 底色；为可识别的墨叶 1.1 至 1.5 成书及内部预览版成书增删封面或换色，不重排正文。预览将透明题签叠在所选底色上，拖动系统色盘时不需要重新读取原书。
Sources/Typeface.swift：六种正文字体及回退顺序，默认全字齊楷。正文字体只替换汉字，沿用原标点和版面度量。
Sources/Layout.swift：栏位、夹注、题注、诗联与目录分页。Sources/Render.swift：CoreText、Quartz PDF、书签与内部跳转、同目录临时文件及独占重命名。
Sources/Queue.swift：文件夹遍历、重复项过滤、可选的无窗口批量入口。

复核
正常使用不需要终端。开发者可用以下命令检查已构建的应用，输出目录须已存在：
    build/墨叶.app/Contents/MacOS/InkLeaf --export [--traditional] [--no-cover] [--font=kai|ming|genryu|wenkai|zhuque|serif] 输出目录 文件或文件夹…
可选回归测试需要独立的开发环境和 PyMuPDF（不随应用分发）：
    python3 Tools/regression.py build/墨叶.app
可选窗口冒烟测试（另行编译测试入口，非发布包）：
    UI_TEST=1 ./build.sh ui-build
    mkdir -p ui-output
    ui-build/墨叶.app/Contents/MacOS/InkLeaf "$PWD/ui-output" "$PWD/window.png" "$PWD/Resources/江南小記.txt"
测试入口默认从湖蓝切换到朱砂，检查切色时复用预览，并核对输出底色。可在该命令前加 INK_TEST_RGB=427E73 试自定义颜色；输入上一次输出的 PDF 可检查成书换色。
加 INK_TEST_FACE=genryu 等可验证正文字体切换、预览页和队列输出。正式包不含测试入口。
加 INK_TEST_PAGING=1 可验证目录、正文和放大预览翻页。可分别传入多页、单页及已排成书的样本。

字体与资源
Resources/InkLeaf.ttf、InkLeafExt.ttf 是按 SIL OFL 1.1 改制并更名的竖排楷体，源自 @xiao-xue-seng/tw-kai-aligned 1.0.3 的 base 与 ext-b；版权及授权见 Resources/OFL.txt。竖排旋转和标点度量已预制，PDF 中仍按连续文字写出。源码包已含这些字体，无需重新生成。如需修改字形，先在独立开发环境安装 fonttools 和 brotli，使用 python3 Tools/font.py /path/to/unpacked/package。Tools/icon.swift 使用 AppKit 绘制图标。江南小記.txt 是应用内示例，不含用户原书。

其余五款的版本、文件名、下载地址、许可证及还原原版的方法见 Resources/字体来源.txt。无需联网重建字体。仅在调整字体制备过程时，按该清单将五个原文件放在同一目录，安装 fonttools，运行 python3 Tools/columns.py /path/to/fonts；末尾可加 ming、genryu、wenkai、zhuque 或 serif 仅重建指定字体。
