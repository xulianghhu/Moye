import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/glyph_audit.dart';
import 'package:moye/src/page_image.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/sheet.dart';

import 'native.dart';

Json glyph(
  String text,
  double x,
  double y, {
  String lane = 'main',
  double size = 30,
  bool hidden = false,
  bool wave = false,
  bool wood = false,
  bool red = false,
}) => {
  'text': text,
  'x': x,
  'y': y,
  'font_size': size,
  'advance': size,
  'source': {'block': 0, 'start': 0, 'end': 3},
  'column': 5,
  'kind': 'paragraph',
  'lane': lane,
  'hidden': hidden,
  'wave': wave,
  'wood': wood,
  'vermilion': red,
};

BookPage sheet(List<Json> glyphs) => BookPage.fromJson(
  {'index': 0, 'width': 550, 'height': 778, 'glyphs': glyphs},
  {
    'part': 'body',
    'verso': false,
    'automatic_slip': {'title': '试', 'author': ''},
    'decorations': [],
    'links': [],
    'note_pairs': 0,
    'note_links': [],
  },
);

Future<Uint8List> pixels(SheetPainter painter) async {
  final recorder = PictureRecorder();
  painter.paint(Canvas(recorder), const Size(550, 778));
  final picture = recorder.endRecording();
  final image = await picture.toImage(550, 778);
  final bytes = await image.toByteData();
  picture.dispose();
  image.dispose();
  return Uint8List.sublistView(bytes!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('刻本书稿重开不受当前设置影响，十行二十字、黑白口与三种版框逐像素一致', () async {
    final root = await Directory.systemTemp.createTemp('moye-grid-');
    addTearDown(() => root.delete(recursive: true));
    final fonts = await BookFonts.load();
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.dispose);
    await reader.openDraft(Manuscript(title: '刻本', text: '${'日' * 200}末'));
    for (final (single, sides, black) in [
      (false, true, true),
      (true, false, false),
      (false, false, true),
    ]) {
      final options = LayoutOptions(
        columns: 10,
        gridRows: 20,
        topMargin: 80,
        halfRail: false,
        singleFrame: single,
        sideDouble: sides,
        blackMouth: black,
      );
      await reader.goTo(0);
      await reader.configure(options);
      final before = await pixels(
        SheetPainter(reader.page!, reader.options, fonts),
      );
      final folder = await root.createTemp();
      await reader.saveManuscript(Rect.zero, directory: folder);
      expect(reader.failed, isFalse, reason: reader.message);
      await reader.configure(const LayoutOptions());
      await reader.openFile((await folder.list().single).path);
      expect(reader.failed, isFalse, reason: reader.message);
      expect(reader.options.toJson(), options.toJson());
      expect(reader.page!.glyphs, hasLength(200));
      final after = await pixels(
        SheetPainter(reader.page!, reader.options, fonts),
      );
      expect(listEquals(before, after), isTrue);
      await reader.goTo(1);
      expect(reader.page!.sourceText, '末');
    }
    await reader.shutdown();
  });

  test('刻本左右双边只加竖线，黑口避开题名且在半边图像中沿折口对齐', () async {
    final fonts = await BookFonts.load();
    const options = LayoutOptions(
      columns: 10,
      gridRows: 20,
      topMargin: 80,
      halfRail: false,
      blackMouth: true,
      sideDouble: true,
      hideFishtails: true,
    );
    final blank = sheet([]);
    final black = await pixels(SheetPainter(blank, options, fonts));
    final white = await pixels(
      SheetPainter(
        blank,
        options.copyWith(blackMouth: false, sideDouble: false),
        fonts,
      ),
    );
    bool ink(Uint8List leaf, int x, int y) => leaf[(550 * y + x) * 4] < 100;
    expect(ink(black, 21, 100), isTrue);
    expect(ink(black, 170, 66), isFalse);
    expect(ink(white, 170, 66), isTrue);
    for (final y in [100, 625]) {
      expect(ink(black, 50, y), isTrue);
      expect(ink(white, 50, y), isFalse);
    }
    for (final y in [160, 250, 500, 621]) {
      expect(ink(black, 50, y), isFalse);
    }

    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    final folded = options.copyWith(halfRail: true);
    final book = await engine.open(
      Manuscript(title: '刻本', text: '日' * 400),
      folded,
    );
    for (final index in [0, 1]) {
      final page = (await engine.page(book.session, index)).page!;
      final png = await PageImage(page).render(
        fonts: fonts,
        options: folded,
        read: (_, _) => throw StateError('不应重取当前页'),
        cancelled: () => false,
      );
      final codec = await instantiateImageCodec(png!);
      addTearDown(codec.dispose);
      final image = (await codec.getNextFrame()).image;
      addTearDown(image.dispose);
      final data = (await image.toByteData())!;
      final edge = page.verso ? image.width - 1 : 0;
      final direction = page.verso ? -1 : 1;
      int color(int d) =>
          data.getUint8((200 * image.width + edge + direction * d) * 4);
      expect(color(12), lessThan(100));
      expect(color(16), 255);
    }
  });

  test('带评点的单页图在正文和天头、地脚印墨，隐藏后恢复原图', () async {
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    final fonts = await BookFonts.load();
    const options = LayoutOptions();
    final book = await engine.open(
      const Manuscript(title: '雨', text: '聽雨。'),
      options,
    );
    Future<Uint8List> image() async {
      final page = (await engine.page(book.session, 0)).page!;
      final png = await PageImage(page).render(
        fonts: fonts,
        options: options,
        read: (_, _) => throw StateError('单页不应重取'),
        cancelled: () => false,
      );
      final decoder = await instantiateImageCodec(png!);
      final img = (await decoder.getNextFrame()).image;
      final data = await img.toByteData();
      img.dispose();
      decoder.dispose();
      return Uint8List.sublistView(data!);
    }

    final before = await image();
    for (final (kind, text) in [
      (AnnotationKind.dot, ''),
      (AnnotationKind.brow, '眉批'),
      (AnnotationKind.summary, '篇末'),
    ]) {
      const span = (start: (block: 0, byte: 0), end: (block: 0, byte: 6));
      await engine.annotate(
        book.session,
        BookAnnotation(span, kind, AnnotationInk.vermilion, text),
        '聽雨',
        remove: false,
      );
    }
    final after = await image();
    final regions = <String>{};
    for (var i = 0; i < after.length; i += 4) {
      if (before[i + 1] - after[i + 1] < 60 || after[i] - after[i + 1] < 50) {
        continue;
      }
      final y = i ~/ (4 * 1100 * 2);
      regions.add(
        y < 50
            ? '眉'
            : y > 728
            ? '末'
            : '字旁',
      );
    }
    expect(regions, {'眉', '字旁', '末'});
    await engine.showAnnotations(book.session, false);
    expect(listEquals(before, await image()), isTrue);
  });

  test('原稿方框、兼容字、扩展与复合字分列；补字后预览和三种导出仍保留原码点', () async {
    final fonts = await BookFonts.load();
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions(traditional: false);
    const text = '□﨑﨑𠀀峯神\u{e0100}e\u0301🌿';
    final book = await engine.open(
      const Manuscript(title: '異文', text: text),
      options,
    );
    final page = (await engine.proofPage(
      book.session,
      0,
      const BookOptions(),
    )).page!;
    final audit = GlyphAudit(fonts, [
      (start: (block: 0, byte: 3), end: (block: 0, byte: 9)),
    ])..add(page);
    expect(audit.counts[FindingKind.blank], 1);
    expect(audit.counts[FindingKind.ocr], 1);
    expect(audit.counts[FindingKind.variant], 4);
    expect(audit.counts[FindingKind.missing], 3);
    expect(audit.counts[FindingKind.fallback], 1);
    final gap = audit.findings.singleWhere(
      (e) => e.kind == FindingKind.missing && e.text == '﨑',
    );
    expect(gap.hits.map((h) => h.source.byte), [3, 6]);
    expect(gap.extra, BodyFace.ming.label);
    expect(page.displayText('神\u{e0100}'), '神');
    expect(page.displayText('e\u0301'), 'é');
    expect(fonts.familyFor(page, page.glyphs[1]), isNull);
    const choices = BookOptions(supplement: true);
    final filled = (await engine.page(book.session, 0, book: choices)).page!;
    expect(filled.sourceText, text);
    expect(fonts.familyFor(filled, filled.glyphs[1]), BodyFace.ming.family);
    expect(fonts.familyFor(filled, filled.glyphs.last), isNull);
    final preview = fonts.preparePreview(filled);
    await preview.loading;
    await fonts.preparePreview(page).loading;
    final before = await pixels(SheetPainter(page, options, fonts));
    final after = await pixels(SheetPainter(filled, options, fonts));
    expect(listEquals(before, after), isFalse);
    final root = await Directory.systemTemp.createTemp('moye-proof-');
    addTearDown(() => root.delete(recursive: true));
    for (final format in BookFormat.values) {
      final output = await engine.export(
        book.session,
        format,
        root.uri.resolve('校本.${format.name}').toFilePath(),
        Directory('assets/book').absolute.path,
        book: choices,
      );
      expect(
        output.warnings,
        containsAll(preview.warnings.map((w) => w.replaceFirst('本页字库', '字库'))),
      );
      expect(output.warnings.join(), contains('按原码点补排 1 种汉字：﨑'));
      expect(output.warnings.join(), contains('U+1F33F'));
      if (format == BookFormat.epub) {
        final imported = await engine.openFile(output.path, options);
        expect((await engine.page(imported.session, 0)).page!.sourceText, text);
      }
    }
  });

  test('配对圆括号在原文和释文中直立，方括号和普通竖排不变', () async {
    final fonts = await BookFonts.load();
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions();
    final book = await engine.open(
      const Manuscript(
        title: '小箋',
        text: '山(1)川[1]。\n(1) 山名。\n[1] 水名。\n別記(乙)。',
      ),
      options,
    );
    final page = (await engine.page(
      book.session,
      0,
      part: BookPart.body,
    )).page!;
    expect(page.notePairs, 2);
    expect(
      page.glyphs.where((g) => g.upright).map((g) => g.text).join(),
      '()()',
    );
    await fonts.preparePreview(page).loading;
    final image = await pixels(SheetPainter(page, options, fonts));
    for (final g in page.glyphs.where((g) => g.upright)) {
      final rows = <int>{};
      final cols = <int>{};
      for (var y = g.y.floor(); y < g.y + g.fontSize; y++) {
        for (var x = g.x.round() - 3; x <= g.x.round() + 3; x++) {
          final offset = (550 * y + x) * 4;
          if (image[offset] > image[offset + 1] + 20) {
            rows.add(y);
            cols.add(x);
          }
        }
      }
      expect(rows.length, greaterThan(cols.length));
    }
  });

  test('旧书显示引擎的整页图，不在原件上补画纸张、边栏或文字选区', () async {
    final root = await Directory.systemTemp.createTemp('moye-original-');
    addTearDown(() => root.delete(recursive: true));
    final source = await writeTestEdition(
      File.fromUri(root.uri.resolve('旧书.pdf')),
    );
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions(
      halfRail: true,
      gridRows: 20,
      blackMouth: true,
      sideDouble: true,
    );
    final book = await engine.openFile(source.path, options);
    await source.delete();
    if (Platform.isMacOS) expect(book.edition!.canRender, isTrue);
    final request = engine.editionPage(
      book.session,
      2,
      part: BookPart.body,
      book: const BookOptions(),
    );
    if (!book.edition!.canRender) {
      await expectLater(
        request,
        throwsA(
          isA<MoyeError>().having((e) => e.code, 'code', 'render_failed'),
        ),
      );
      return;
    }
    final page = (await request).page!;
    expect(page.original!.index, 4);
    final codec = await instantiateImageCodec(page.original!.png);
    addTearDown(codec.dispose);
    final image = (await codec.getNextFrame()).image;
    addTearDown(image.dispose);
    final painter = SheetPainter(
      page,
      options,
      await BookFonts.load(),
      originalImage: image,
    );
    expect(
      painter.columnAt(const Offset(300, 320), const Size(550, 778)),
      isNull,
    );
    final buffer = ByteData.sublistView(await pixels(painter));
    // The last original leaf is a solid mid-gray, including its margins.
    final center = buffer.getUint32((550 * 389 + 275) * 4);
    expect(center >> 24, inInclusiveRange(90, 180));
    for (var i = 0; i < buffer.lengthInBytes; i += 4) {
      if (buffer.getUint32(i) != center) fail('原件像素 ${i ~/ 4} 被覆盖');
    }
  });

  test('所选字面只加载本页所需的汉字字库，封面不变，墨木和补字独立', () async {
    final fonts = await BookFonts.load();
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions(vermilion: true);
    const face = BodyFace.zhuque;
    final book = await engine.open(
      const Manuscript(title: '山川', text: '# 墨葉\n山川。A朙朙𠀀'),
      options,
    );
    final alternate = BookOptions(style: defaultStyle.withFace(face));
    Future<BookPage> leaf(BookPart part, BookOptions choices) async =>
        (await engine.page(book.session, 0, part: part, book: choices)).page!;

    for (final part in BookPart.values) {
      final page = await leaf(part, alternate);
      final preview = fonts.preparePreview(page);
      if (part == BookPart.cover) {
        expect(preview.loading, isNull);
        expect(preview.warnings, isEmpty);
      } else if (!fonts.available(face)) {
        expect(preview.warnings.join(), contains('未找到朱雀仿宋'));
      } else if (part == BookPart.contents) {
        expect(preview.loading, isNotNull);
      } else {
        expect(preview.warnings.join(), contains('朙（U+6719）'));
        expect(preview.warnings.join(), contains('U+20000'));
      }
      await preview.loading;
      expect(fonts.preparePreview(page).loading, isNull);
      final base = await leaf(part, const BookOptions());
      await fonts.preparePreview(base).loading;
      final a = await pixels(SheetPainter(base, options, fonts));
      final b = await pixels(SheetPainter(page, options, fonts));
      expect(
        listEquals(a, b),
        part == BookPart.cover || !fonts.available(face),
        reason: part.name,
      );
    }
    for (final choice in BodyFace.values.where(fonts.available)) {
      expect(fonts.faceFor('葉', face: choice), choice.family);
      expect(fonts.faceFor('A', face: choice), 'InkLeaf');
      expect(
        fonts.faceFor('。', face: choice, wood: true),
        fonts.faceFor('。', wood: true),
      );
    }
    expect(fonts.faceFor('朙', face: face), 'InkLeaf');
    expect(fonts.faceFor('𠀀', face: face), fonts.faceFor('𠀀'));
    final folder = await Directory.systemTemp.createTemp('moye-faces-');
    addTearDown(() => folder.delete(recursive: true));
    await fonts.writeTo(folder, faces: [face, face]);
    expect(
      await File.fromUri(folder.uri.resolve('InkVermilion.ttf')).exists(),
      fonts.available(face),
    );
    expect(
      await File.fromUri(folder.uri.resolve('InkSerifTC.ttf')).exists(),
      isFalse,
    );
  });

  test('真实题签按返回纸色和签框绘制，半版正文首页使用目录后的反面，命中与高亮不二次平移', () async {
    final fonts = await BookFonts.load();
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions(halfRail: true);
    final book = await engine.open(
      const Manuscript(title: '山川', text: '甲[1]。\n[1]異文。'),
      options,
    );
    final cover = (await engine.page(
      book.session,
      0,
      part: BookPart.cover,
    )).page!;
    final painter = SheetPainter(cover, options, fonts);
    final colors = ByteData.sublistView(await pixels(painter));
    int rgb(int x, int y) => colors.getUint32((550 * y + x) * 4) >> 8;
    expect(rgb(300, 300), cover.cover!.rgb);
    expect(rgb(60, 62), cover.cover!.paper);
    expect(
      painter.columnAt(cover.cover!.rect.center, const Size(550, 778)),
      isNull,
    );
    Future<BookPage> custom(int rgb) async => (await engine.page(
      book.session,
      0,
      part: BookPart.cover,
      book: BookOptions(
        style: defaultStyle.withColor(CoverScheme.pine, custom: rgb),
      ),
    )).page!;
    final sample = await custom(0x13413c);
    final trial = SheetPainter(sample, options, fonts, coverRgb: 0x8c5039);
    final applied = SheetPainter(await custom(0x8c5039), options, fonts);
    expect(listEquals(await pixels(trial), await pixels(applied)), isTrue);
    final page = (await engine.page(book.session, 0)).page!;
    final plain = SheetPainter(page, options, fonts);
    final before = await pixels(plain);
    expect(before[(160 * 550 + 545) * 4], lessThan(60));
    expect(before[(160 * 550 + 5) * 4], 255);
    final target = page.noteLinks.last;
    final marked = await pixels(
      SheetPainter(page, options, fonts, noteTarget: target.source.start),
    );
    final dot = target.rect.center;
    final changed = <Offset>[];
    for (var i = 0; i < marked.length; i += 4) {
      if (before[i + 2] != marked[i + 2]) {
        changed.add(Offset((i ~/ 4 % 550).toDouble(), (i ~/ 2200).toDouble()));
      }
    }
    expect(changed, isNotEmpty);
    expect(changed.every(target.rect.inflate(6).contains), isTrue);
    expect(plain.columnAt(dot, const Size(550, 778)), 1);
  });

  test('折面朱印按引擎坐标绘制框和字，不加入正文或选列命中', () async {
    final fonts = await BookFonts.load();
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    const options = LayoutOptions(halfRail: true);
    const text = '詩\n山行[1]\n題序：故園舊作。\n明月照山川，清風過客船。\n[1]山中小徑。';
    final book = await engine.open(
      const Manuscript(
        title: '選集',
        text: '# 詩\n## 山行[1]\n題序：故園舊作。\n明月照山川，清風過客船。\n[1]山中小徑。',
      ),
      options,
    );
    final page = (await engine.page(book.session, 0)).page!;
    expect(page.verso, isTrue);
    expect(page.sourceText, text);
    expect(page.stamps.map((s) => s.glyphs.map((g) => g.text).join()), [
      '題序',
      '注釋',
    ]);
    final painter = SheetPainter(page, options, fonts);
    final data = await pixels(painter);
    bool hasRed(Rect area) {
      for (var y = area.top.floor(); y < area.bottom; ++y) {
        for (var x = area.left.floor(); x < area.right; ++x) {
          final i = (550 * y + x) * 4;
          if (data[i] - data[i + 1] > 35) return true;
        }
      }
      return false;
    }

    for (final stamp in page.stamps) {
      expect(painter.columnAt(stamp.rect.center, const Size(550, 778)), isNull);
      for (final corner in [stamp.rect.topLeft, stamp.rect.bottomRight]) {
        expect(hasRed(Rect.fromCircle(center: corner, radius: 2)), isTrue);
      }
      for (final glyph in stamp.glyphs) {
        expect(
          hasRed(Rect.fromLTWH(glyph.x - 7, glyph.y, 14, glyph.fontSize)),
          isTrue,
        );
      }
    }
    expect(
      (await engine.page(
        book.session,
        0,
        part: BookPart.contents,
      )).page!.stamps,
      isEmpty,
    );
    await engine.configure(book.session, options.copyWith(smart: false));
    expect((await engine.page(book.session, 0)).page!.stamps, isEmpty);
  });

  test('预旋转字形对齐水平中线；夹注、隐藏、朱色和波浪线服从引擎坐标', () async {
    final fonts = await BookFonts.load();
    expect(fonts.faceFor('一'), 'InkLeaf');
    expect(fonts.faceFor('🌿'), isNull);
    expect(fonts.faceFor('e\u0301'), isNull);
    const options = LayoutOptions(vermilion: true);
    final empty = await pixels(SheetPainter(sheet([]), options, fonts));
    final painter = SheetPainter(
      sheet([
        glyph('一', 300, 100, size: 40),
        glyph('墨', 380, 250, lane: 'gloss_right', size: 14),
        glyph('葉', 362, 250, lane: 'gloss_left', size: 14),
        glyph('隱', 280, 330, hidden: true),
        glyph('書', 300, 440, wave: true),
        glyph('。', 250, 520, wood: true, red: true),
      ]),
      options,
      fonts,
    );
    final data = await pixels(painter);
    Rect? changed(
      int left,
      int top,
      int right,
      int bottom, {
      bool red = false,
    }) {
      Rect? result;
      for (var y = top; y < bottom; y++) {
        for (var x = left; x < right; x++) {
          final i = (550 * y + x) * 4;
          if (red
              ? data[i] - data[i + 1] < 60
              : empty[i + 1] - data[i + 1] < 30) {
            continue;
          }
          final dot = Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1);
          result = result?.expandToInclude(dot) ?? dot;
        }
      }
      return result;
    }

    final stroke = changed(270, 90, 330, 150)!;
    expect(stroke.width, greaterThan(2 * stroke.height));
    expect(stroke.center.dx, closeTo(300, 4));
    expect(stroke.center.dy, closeTo(120, 6));
    expect(changed(353, 250, 370, 266), isNotNull);
    expect(changed(372, 250, 388, 266), isNotNull);
    expect(changed(260, 320, 300, 370), isNull);
    expect(changed(281, 440, 285, 470), isNotNull);
    expect(changed(230, 515, 275, 555, red: true), isNotNull);
    expect(painter.columnAt(const Offset(190, 128), const Size(275, 389)), 5);
  });

  test('跨页反选只高亮起止范围内的可见栏，不选空列或隐藏符号', () async {
    final fonts = await BookFonts.load();
    final page = sheet([
      glyph('甲', 503, 120)..['column'] = 0,
      glyph('乙', 462, 120)..['column'] = 1,
      glyph('「', 421, 120, hidden: true)..['column'] = 2,
      glyph('丁', 380, 120)..['column'] = 3,
    ]);
    final painter = SheetPainter(
      page,
      const LayoutOptions(halfRail: false),
      fonts,
      selection: ColumnRange((index: 2, column: 0), (index: 0, column: 1)),
    );
    final data = await pixels(painter);
    int red(int x) => data[(400 * 550 + x) * 4];
    expect(red(503), 255);
    expect(red(462), lessThan(255));
    expect(red(421), 255);
    expect(red(380), lessThan(255));
    expect(red(339), 255);
    expect(
      painter.columnAt(const Offset(421, 120), const Size(550, 778)),
      isNull,
    );
  });

  test('题注优先使用刻本浅墨，回退到主字库时保留正文墨色', () async {
    final fonts = await BookFonts.load();
    final page = sheet([
      glyph('—', 300, 100, size: 60, wood: true)..['kind'] = 'heading',
      glyph('—', 300, 200, size: 60),
      glyph('一', 300, 300, size: 60, wood: true),
    ]);
    final bytes = await pixels(
      SheetPainter(page, const LayoutOptions(vermilion: true), fonts),
    );
    final data = ByteData.sublistView(bytes);
    Iterable<int> colors(int top) sync* {
      for (var y = top; y < top + 60; y++) {
        for (var x = 282; x < 315; x++) {
          yield data.getUint32((550 * y + x) * 4);
        }
      }
    }

    final hasWood = fonts.faceFor('—', wood: true) == 'InkWood';
    expect(colors(100), contains(hasWood ? 0x696969ff : 0x272521ff));
    expect(colors(200), contains(0x272521ff));
    expect(colors(300), contains(0x272521ff));
  });
}
