墨叶 Windows 1.5.2（构建 18）源码

与 macOS 版共用上一级 Resources 中的竖排 TTF（含朱色句读 InkWood.ttf）、字体许可和示例。不需要 Mac 构建产物。Windows 下直接使用便携包的操作见 使用说明.txt。
Moye.rc 和 Qt 窗口共用 Moye.ico（玄金线装书，竖题「墨葉」）。仅更换图标时需在独立开发环境安装 fonttools、Pillow、PyMuPDF，运行 python ../Tools/icon.py 从共享原图生成两端图标。

本地运行和测试（Python 3.13，建议独立虚拟环境，在 Windows 子目录执行）：
  python -m pip install -r requirements.txt
  python -m pip install ziglang==0.14.1
  python ../Tools/Kindle/build_reader.py KindleReader.exe
  python main.py
  python test_desktop.py
  python main.py --export --traditional --font=kai 输出文件夹 已有文件或文件夹
在 --export 后加 --epub 可生成 EPUB 3 固定版，默认仍输出 PDF。fixed_epub.py 从临时 PDF 读取书签和跳转，逐页使用 PDFium 和 Pillow 写入图片及 XHTML，不使用 ZIP64。
源码运行时，macOS Apple Silicon 上将上述 KindleReader.exe 参数换为 KindleReader。打包时 build.py 会自动编译并附带该独立离线组件、源码和许可，不需要用户安装任何工具。仅开发回归另需 PyMuPDF 和 calibre：python ../Tools/kindle_test.py ebook-convert python main.py。
可选 --no-cover；--font=kai|ming|genryu|wenkai|zhuque|serif|sung|iansui|huninn|hei（后四项为昭源宋體、芫荽、粉圓、昭源黑體）；--vermilion 使用朱色句读（兼容旧参数 --wood），--half-rail 独立开启半边版心，--omit-copyright 跳过可靠识别的独立版权页。默认原有样式、完整版心，保留版权页。输出文件夹须已存在。无桌面的开发机可将 QT_QPA_PLATFORM 设为 offscreen 后运行测试；这不等同于 Windows 桌面验证。
正文与目录各自记页，主窗口和放大预览的目录均可点选。换版心复用布局，长书正文换标点可按原文位置局部试排。智能排版识别诗词署名后将题名和作者同栏；夹注按双行小字自然分排，单字不拆。
半边版心从目录起两面一叶，封面不计。正面版心在左，反面在右，共用正面题记和叶码。预览只计目录栏数，必要时量长题，不预排全部正文。实际跳转仍按页定位。

从 macOS、Linux 或 Windows 本地生成独立的 Windows x64 包：
  python -m pip install ziglang==0.14.1
  python build.py
默认生成 ../dist/墨叶-1.5.2-Windows-x64.zip。可指定 --output 新路径。首次构建从 Python 官方 NuGet 和 PyPI 下载 CPython 与 windows.lock 中指定的 Windows 轮包，检查 SHA-256。默认缓存 ~/.cache/moye-win64，可用 --cache 指向已有缓存（python.nupkg 和 wheels 子目录）。构建不上传数据，运行应用不依赖网络或本地开发环境。更换第三方版本时同步更新依赖、哈希、打包白名单和许可。

1.5.1 将卷名与编号篇题分级，卷首另页、篇题连排。正文超过 64 页时，按篇成批释放已定页的绘制数据，定位目录后重放正文并校验页数和导航。按页、栏、文字段和导航数量估算工作量，预算为 1 GiB 等价值，并非进程内存上限；全文、单篇、目录及 PDF 对象仍占内存。

launcher.c 编译为带图标及高 DPI 清单的 x64 GUI 启动器，加载同目录 runtime 下的解释器，独立路径由 python313._pth 限定。main.py 设置 Qt 插件路径；desktop.py 负责窗口、队列和串行工作线程。books.py 读取电子书和旧版 PDF；layout.py 移植文章分层、注释配对、句读断栏和目录规划；printing.py 用 HarfBuzz 子集、pikepdf 和 PDFium 实现可检索 PDF、内部链接、封面维护和预览。测试不包含私人文档。
