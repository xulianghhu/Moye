墨叶 Windows 1.5 源码

与 macOS 版共用上一级 Resources 中的七个竖排 TTF、字体许可和示例。不需要 Mac 构建产物。Windows 下直接使用便携包的操作见 使用说明.txt。

本地运行和测试（Python 3.13，建议独立虚拟环境，在 Windows 子目录执行）：
  python -m pip install -r requirements.txt
  python main.py
  python test_desktop.py
  python main.py --export --traditional --font=kai 输出文件夹 已有文件或文件夹
可选 --no-cover；--font=kai|ming|genryu|wenkai|zhuque|serif。输出文件夹须已存在。无桌面的开发机可将 QT_QPA_PLATFORM 设为 offscreen 后运行测试；这不等同于 Windows 桌面验证。

从 macOS、Linux 或 Windows 本地生成独立的 Windows x64 包：
  python -m pip install ziglang==0.14.1
  python build.py
默认生成 ../dist/墨叶-1.5-Windows-x64.zip。可指定 --output 新路径。首次构建从 Python 官方 NuGet 和 PyPI 下载 CPython 与 windows.lock 中指定的 Windows 轮包，检查 SHA-256。默认缓存 ~/.cache/moye-win64，可用 --cache 指向已有缓存（python.nupkg 和 wheels 子目录）。构建不上传数据，运行应用不依赖网络或本地开发环境。更换第三方版本时同步更新依赖、哈希、打包白名单和许可。

launcher.c 编译为带图标及高 DPI 清单的 x64 GUI 启动器，加载同目录 runtime 下的解释器，独立路径由 python313._pth 限定。main.py 设置 Qt 插件路径；desktop.py 负责窗口、队列和串行工作线程。books.py 读取电子书和旧版 PDF；layout.py 移植文章分层、注释配对、句读断栏和目录规划；printing.py 用 HarfBuzz 子集、pikepdf 和 PDFium 实现可检索 PDF、内部链接、封面维护和预览。测试不包含私人文档。
