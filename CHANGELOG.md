# 墨叶更新日志

## [v1.5.2](https://github.com/xulianghhu/Moye/releases/tag/v1.5.2) · 2026-12-22

- **导出 EPUB 3 固定版**：保留竖排、夹注和分页，支持目录跳转。图片页不可重排、搜索或复制，需用支持固定版的阅读器，部分阅读器会忽略翻页方向或链接。默认仍导出可检索的 PDF。
- **编辑封面**：可逐书修改书名和作者，清空作者即可隐藏署名。新增七款配色，也可自选纯色搭配白底题签。
- **预览与删改**：封面、目录和正文自动适应窗口，整页显示。可按页删除或跨页点选起止列删除，后文自动接排，支持撤销，不改原件。
- **改进 EPUB 导入**：减少目录重复，保留与目录同页的序言和正文，改善卷篇、版权页及注释识别。

[操作演示（Mac，不含 EPUB 导出）](docs/images/moye-mac-build17-demo.gif) · [与 v1.5.1 比较](https://github.com/xulianghhu/Moye/compare/v1.5.1...v1.5.2)

## [v1.5.1](https://github.com/xulianghhu/Moye/releases/tag/v1.5.1) · 2026-12-22

- 支持导入无 DRM 的 MOBI、AZW、AZW3 文字书，单本上限 256 MiB；不支持 KFX、Print Replica、词典或纯图片书。
- 新增四款字体、朱色句读、半边版心和可选的独立版权页移除功能。
- 改进诗词、卷篇与双行夹注排版。预览可点击目录跳转，修复部分 EPUB 目录重复和正文页码偏移。

[与 v1.5 比较](https://github.com/xulianghhu/Moye/compare/v1.5...v1.5.1)

## [v1.5](https://github.com/xulianghhu/Moye/releases/tag/v1.5) · 2026-12-21

- 新增 Windows x64 便携版，可离线批量生成竖排 PDF。
- 长书按需预览，目录与正文分别记页。放大预览可翻页、换字体。

## [v1.4](https://github.com/xulianghhu/Moye/releases/tag/v1.4) · 2026-12-20

- 首发 Apple Silicon Mac 版，支持将 EPUB、TXT、DOCX 和文字版 PDF 批量转为可检索的竖排 PDF。
- 支持简转繁、诗词分层、双行夹注、目录与书签，内置六款字体，可自选封面底色。
