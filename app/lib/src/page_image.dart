import 'dart:typed_data';
import 'dart:ui' as ui;

import 'book.dart';
import 'fonts.dart';
import 'sheet.dart';

Future<ui.Image> decodeOriginal(OriginalPage original) async {
  final codec = await ui.instantiateImageCodec(original.png);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

class PageImage {
  PageImage(this.preview, {this.pages})
    : width = (preview.width * Edition.renderScale).round(),
      pageHeight = (preview.height * Edition.renderScale).round() {
    // Five standard leaves fit below 8192 px and 33 MiB of raw RGBA.
    if (count > maxPages ||
        width > 8192 ||
        height > 8192 ||
        width * height > 9000000) {
      throw const FormatException('图片过大，请缩小范围，每张长图最多 $maxPages 页。');
    }
  }

  static const maxPages = 5;
  final BookPage preview;
  final PageRanges? pages;
  final int width;
  final int pageHeight;
  int get count => pages?.count ?? 1;
  int get height => pageHeight * count;
  String get label => pages != null
      ? '正文第 ${pages!.label} 页'
      : preview.part == BookPart.cover
      ? '封面'
      : '${preview.part.label}第 ${preview.index + 1} 页';

  Iterable<int> get _indices sync* {
    if (pages == null) {
      yield preview.index;
      return;
    }
    for (final range in pages!.ranges) {
      for (var i = range.start; i <= range.end; i++) {
        yield i;
      }
    }
  }

  Future<Uint8List?> render({
    required BookFonts fonts,
    required LayoutOptions options,
    required Future<BookPage> Function(BookPart, int) read,
    required bool Function() cancelled,
  }) async {
    final part = pages == null ? preview.part : BookPart.body;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final size = ui.Size(width.toDouble(), pageHeight.toDouble());
    ui.Picture? picture;
    ui.Image? image;
    try {
      for (final index in _indices) {
        if (cancelled()) return null;
        final page =
            preview.part == part &&
                preview.index == index &&
                preview.pendingLinks.isEmpty
            ? preview
            : await read(part, index);
        if (cancelled()) return null;
        if (page.width * Edition.renderScale != width ||
            page.height * Edition.renderScale != pageHeight) {
          throw const MoyeError('image', '书页尺寸不一致，无法合成长图。');
        }
        if (page.original case final original?) {
          if (count == 1) return original.png;
          final leaf = await decodeOriginal(original);
          try {
            canvas.drawImage(leaf, ui.Offset.zero, ui.Paint());
          } finally {
            leaf.dispose();
          }
        } else {
          await fonts.preparePreview(page).loading;
          SheetPainter(page, options, fonts).paint(canvas, size);
        }
        canvas.translate(0, size.height);
      }
      if (cancelled()) return null;
      picture = recorder.endRecording();
      image = await picture.toImage(width, height);
      if (cancelled()) return null;
      if (image.width != width || image.height != height) {
        throw const MoyeError('image', '本机无法绘制此尺寸，请缩小页码范围。');
      }
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw const MoyeError('image', '未能编码 PNG 图片。');
      return Uint8List.sublistView(bytes);
    } finally {
      image?.dispose();
      (picture ?? recorder.endRecording()).dispose();
    }
  }
}
