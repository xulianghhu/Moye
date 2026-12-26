import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/engine.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/files.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/page_image.dart';
import 'package:moye/src/preferences.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/scan_draft.dart';

import 'native.dart';

Future<ByteData> imagePixels(File file, int pages) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final image = (await codec.getNextFrame()).image;
  try {
    expect((image.width, image.height), (1100, 1556 * pages));
    return (await image.toByteData())!;
  } finally {
    image.dispose();
    codec.dispose();
  }
}

// Delay only the start reply: the native writer can already be publishing.
class _HeldStart extends Fake implements Engine {
  _HeldStart(this.engine);
  final Engine engine;
  final started = Completer<({int job, File file, Directory work})>();
  final release = Completer<void>();
  final accepted = <bool>[];
  final terminals = <String>[];

  @override
  Future<OpenBook> open(Manuscript draft, LayoutOptions options) =>
      engine.open(draft, options);

  @override
  Future<PageResult> page(
    int session,
    int index, {
    BookPart part = BookPart.body,
    BookOptions book = const BookOptions(),
    bool deferTargets = true,
  }) => engine.page(
    session,
    index,
    part: part,
    book: book,
    deferTargets: deferTargets,
  );

  @override
  Future<int> startExport(
    int session,
    BookFormat format,
    String path,
    String fontsDir, {
    required BookOptions book,
  }) async {
    final job = await engine.startExport(
      session,
      format,
      path,
      fontsDir,
      book: book,
    );
    started.complete((job: job, file: File(path), work: Directory(fontsDir)));
    await release.future;
    return job;
  }

  @override
  Future<bool> cancelExport(int session, int job) async {
    final result = await engine.cancelExport(session, job);
    accepted.add(result);
    return result;
  }

  @override
  Future<ExportUpdate> pollExport(int session, int job) async {
    try {
      final update = await engine.pollExport(session, job);
      if (update is ExportDone) terminals.add('saved');
      return update;
    } on MoyeError catch (error) {
      terminals.add(error.code);
      rethrow;
    }
  }

  @override
  Future<void> shutdown() => engine.shutdown();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Engine engine;
  late Reader reader;

  setUp(() async {
    engine = await startNativeEngine();
    reader = Reader(engine);
  });
  tearDown(() async {
    await reader.shutdown();
    reader.dispose();
  });

  test('对开从印刷目录起计，按需读取不移动锚点；换版和切稿丢弃旧对页', () async {
    await reader.openDraft(
      Manuscript(title: '長卷', text: List.filled(2000, '山中。').join('\n')),
    );
    await reader.configure(const LayoutOptions(columns: 2));
    expect(await reader.readSpread(), isNull);
    await reader.loadOutline(0);
    final index = reader.visiblePage;
    final first = (await reader.readSpread())!;
    expect(first.right, same(index));
    expect(first.left!.part, BookPart.body);
    expect(first.left!.index, 0);
    expect(first.left!.verso, isTrue);
    expect(reader.visiblePage, same(index));
    expect(first.turn(true, cover: false), isNull);
    expect(first.turn(true, cover: true)?.part, BookPart.cover);
    expect(first.turn(false, cover: true), (part: BookPart.body, index: 1));

    await reader.goTo(1);
    final anchor = reader.page;
    final second = (await reader.readSpread())!;
    expect(second.right, same(anchor));
    expect(second.left!.index, 2);
    expect(reader.page, same(anchor));
    expect(reader.visiblePage, same(anchor));
    expect(second.body, (ready: 3, total: null));
    expect((await engine.page(reader.book!.session, 0)).progress, second.body);
    final pending = reader.readSpread();
    await reader.configure(reader.options.copyWith(halfRail: false));
    expect(await pending, isNull);
    expect(reader.activateLeaf(second, second.left!), isFalse);
    await reader.goTo(2);
    final full = (await reader.readSpread())!;
    expect((full.right.index, full.left!.index), (1, 2));
    expect(full.left!.verso, isFalse);
    await reader.goTo(999);
    final last = (await reader.readSpread())!;
    expect(last.right.index, 999);
    expect(last.left, isNull);
    expect(last.turn(false, cover: false), isNull);
    expect(last.turn(true, cover: false), (part: BookPart.body, index: 998));
    final stale = reader.readSpread();
    await reader.openDraft(const Manuscript(title: '別卷', text: '夜雨。'));
    expect(await stale, isNull);
    expect(reader.visiblePage!.part, BookPart.cover);
  });

  test('无偏好时示例、新稿和导入共用玄金朱批；恢复默认保留手填题签、校改和格式', () async {
    final root = await Directory.systemTemp.createTemp('moye-defaults-');
    addTearDown(() => root.delete(recursive: true));
    final prefs = File.fromUri(root.uri.resolve('preferences.json'));
    await reader.initialize(preferencesFile: prefs);
    expect(reader.showingExample, isTrue);
    expect(reader.format, BookFormat.pdf);
    expect(reader.rememberOutput, isFalse);
    expect(reader.visiblePage!.cover!.rgb, 0x222529);
    expect(reader.visiblePage!.cover!.paper, 0xe7c285);
    expect(reader.page!.glyphs.any((g) => g.vermilion), isTrue);
    await reader.openDraft(
      const Manuscript(title: '云桥', text: '# 小记\n校样\n山云。'),
    );
    expect(reader.visiblePage!.cover!.slip.title, '雲橋');
    expect(reader.page!.verso, isTrue);
    await reader.setSlip(title: '手填云桥', author: '');
    await reader.view(BookPart.body);
    await reader.remove(1);
    await reader.configure(
      const LayoutOptions(
        columns: 4,
        vermilion: false,
        halfRail: false,
        smart: false,
        traditional: false,
        omitCopyright: false,
      ),
    );
    await reader.setStyle(
      defaultStyle
          .withColor(CoverScheme.pine, custom: 0x123456)
          .withCover(false),
    );
    reader.setFormat(BookFormat.epub);
    await reader.resetStyle();
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.sourceText, '小記\n山雲。');
    expect(reader.page!.glyphs.any((g) => g.vermilion), isTrue);
    expect(reader.page!.verso, isTrue);
    expect(reader.options.smart, isTrue);
    expect(reader.options.columns, 11);
    expect(reader.canUndo, isTrue);
    expect(reader.format, BookFormat.epub);
    await reader.view(BookPart.cover);
    expect(reader.visiblePage!.cover!.slip, (title: '手填云桥', author: ''));
    expect(reader.publication.style.rgb, isNull);
    expect(reader.visiblePage!.cover!.rgb, 0x222529);
    expect(reader.visiblePage!.cover!.paper, 0xe7c285);
    final file = await File.fromUri(root.uri.resolve('山行.txt'))
        .writeAsString('# 版权页\n版权所有。\n\f# 春云\n云桥。');
    await reader.openFile(file.path);
    expect(reader.copyrightNotice, contains('已跳过 1 个'));
    expect(reader.visiblePage!.cover!.slip.title, '山行');
    expect(reader.page!.sourceText, '春雲\n雲橋。');
    await reader.chooseOutput(root);
    final fonts = await BookFonts.load();
    for (final format in BookFormat.values) {
      await reader.export(fonts, format, Rect.zero);
      expect(reader.failed, isFalse, reason: reader.message);
      final result = reader.selected!.lastSaved!.result;
      expect((result.pages, result.bodyPages), (3, 1));
      if (format == BookFormat.html) {
        expect(result.path, endsWith('.html'));
        expect(reader.selected!.generated, BookFormat.html);
        continue;
      }
      final saved = await engine.openFile(
        result.path,
        const LayoutOptions(traditional: false, omitCopyright: false),
      );
      if (format == BookFormat.pdf) {
        expect(saved.edition!.hadCover, isTrue);
        expect(saved.edition!.bodyPages, 1);
      } else {
        final page = (await engine.page(saved.session, 0)).page!;
        expect(page.sourceText, reader.page!.sourceText);
      }
      await engine.close(saved.session);
    }
    expect(await OutputFolder.location(prefs).exists(), isFalse);
  });

  test('简转繁用原稿字节往返书签和注号，切回时一并更新书目与印刷目录', () async {
    const original = Manuscript(
      title: '《云桥小记》',
      author: '孙云',
      text: '# 诗稿\n㓆山[1]。㓆。[1]原书。\n# 一出剧院',
    );
    await reader.openDraft(original);
    await reader.configure(const LayoutOptions(traditional: false));
    await reader.configure(const LayoutOptions(traditional: true));
    await reader.openDraft(original);
    final id = reader.book!.session;
    expect(reader.draft, same(original));
    expect(reader.selected!.name, '《雲橋小記》');
    expect(reader.book!.author, '孫雲');
    expect(reader.selected!.warnings.single, contains('多义字'));
    expect(reader.visiblePage!.cover!.slip, (title: '雲橋小記', author: '孫雲'));
    final first = reader.page!.glyphs.firstWhere((g) => g.text == '𠗣');
    expect(first.source, (block: 1, byte: 0));
    expect(first.endByte, 3);
    await reader.setSlip(title: '手填书名', author: '杨云');
    await reader.configure(reader.options.copyWith(columns: 1));
    final section = reader.book!.outline.singleWhere((c) => c.bookmarkOnly);
    expect(section.source, (block: 1, byte: 18));
    await reader.jump(section);
    expect(reader.page!.sourceText, '[1]原書。');
    await reader.followNote(reader.page!.noteLinks.single);
    expect(reader.noteTarget, (block: 1, byte: 6));
    expect(reader.page!.sourceText, '𠗣山[1]。𠗣。');
    await reader.followNote(reader.page!.noteLinks.single);
    expect(reader.noteTarget, section.source);
    await reader.loadOutline(2);
    expect(reader.visiblePage!.sourceText, '一出劇院');
    final previous = reader.visiblePage;
    final raw = reader.options.copyWith(traditional: false);
    await reader.configure(raw, at: (block: 1, byte: 4));
    expect(reader.failed, isTrue);
    expect(reader.options.traditional, isTrue);
    expect(reader.visiblePage, same(previous));
    expect(reader.book!.title, '《雲橋小記》');
    expect((await engine.page(id, 1)).page!.sourceText, startsWith('𠗣'));
    await reader.configure(raw);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.book!.session, id);
    expect(reader.book!.title, original.title);
    expect(reader.book!.author, original.author);
    expect(reader.selected!.warnings, isEmpty);
    expect(reader.outline.map((c) => c.title), ['诗稿', '一出剧院']);
    expect(reader.visiblePage!.sourceText, '一出剧院');
    expect(reader.page!.glyphs.first.source, section.source);
    expect(reader.page!.sourceText, '[1]原书。');
    expect(reader.noteTarget, isNull);
    await reader.view(BookPart.cover);
    expect(reader.visiblePage!.automaticSlip, (title: '云桥小记', author: '孙云'));
    expect(reader.visiblePage!.cover!.slip, (title: '手填书名', author: '杨云'));
  });

  test('变字后跨页删栏同步手稿，关闭简转繁仍可原会话撤销', () async {
    final original = Manuscript(title: '云桥', text: '${'㓆' * 240}\n末段云桥');
    await reader.openDraft(original);
    final id = reader.book!.session;
    await reader.configure(
      const LayoutOptions(columns: 2, traditional: true, smart: false),
    );
    await reader.goTo(1);
    final start = reader.page!.glyphs.where((g) => g.column == 1);
    await reader.goTo(2);
    final end = reader.page!.glyphs.where((g) => g.column == 0);
    final count = start.length + end.length;
    expect(start.followedBy(end).map((g) => g.text), everyElement('𠗣'));
    await reader.removeColumns(
      ColumnRange((index: 2, column: 0), (index: 1, column: 1)),
    );
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.draft!.text, '${'㓆' * (240 - count)}\n末段云桥');
    expect(reader.page!.sourceText, startsWith('𠗣'));
    await reader.configure(reader.options.copyWith(traditional: false));
    expect(reader.book!.session, id);
    expect(reader.canUndo && reader.canRestore, isTrue);
    expect(reader.page!.sourceText, startsWith('㓆'));
    await reader.undo();
    expect(reader.draft, same(original));
    expect(reader.canUndo || reader.canRestore, isFalse);
    expect(reader.options.traditional, isFalse);
  });

  test('换参按保留原稿位置恢复中段及书尾，隐藏目录不能跳转，跨段校改不删隐藏单元', () async {
    final root = await Directory.systemTemp.createTemp('moye-retained-');
    addTearDown(() => root.delete(recursive: true));
    const raw = '开卷。\n\f# 版权页\n版权所有。\n\f㓆后\n末段论版权。\n\f# 版权信息\n版权所有。';
    final file = await File.fromUri(root.uri.resolve('云桥.txt'))
        .writeAsString(raw);
    await reader.openFile(file.path);
    const initial = LayoutOptions(
      columns: 1,
      omitCopyright: false,
      traditional: false,
    );
    final filtered = initial.copyWith(omitCopyright: true, traditional: true);
    await reader.configure(initial);
    final id = reader.book!.session;
    final old = reader.outline.last;
    await reader.goTo(2);
    await reader.loadOutline(2);
    await reader.configure(filtered, at: (block: 2, byte: 3));
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.book!.session, id);
    expect(reader.book!.title, '雲橋');
    expect(reader.book!.outline, isEmpty);
    expect(reader.visiblePage!.sourceText, '雲橋');
    expect(reader.visiblePage!.pendingLinks, isEmpty);
    expect(reader.copyrightNotice, contains('已跳过 2 个'));
    expect(reader.page!.sourceText, '𠗣後');
    expect(reader.page!.index, 1);
    expect(reader.book!.progress.ready, 2);
    final retained = await engine.locateRetained(id, (block: 3, byte: 3));
    expect(retained.source, (block: 3, byte: 3));
    expect(retained.index, 1);
    expect(retained.progress, reader.progress);
    await reader.jump(old);
    expect(reader.failed, isTrue);
    expect(reader.message, contains('隐藏'));
    expect(reader.part, BookPart.contents);
    await reader.configure(initial);
    expect(reader.page!.index, 3);
    expect(reader.page!.sourceText, '㓆后');
    expect(reader.outline.last, old);
    await reader.jump(old);
    expect(reader.page!.index, 5);
    await reader.configure(filtered);
    expect(reader.page!.index, 2);
    expect(reader.page!.sourceText, '末段論版權。');
    await reader.configure(initial);
    expect(reader.page!.index, 4);
    await reader.configure(filtered, at: (block: 2, byte: 2));
    expect(reader.message, contains('过期'));
    expect(reader.options.omitCopyright, isFalse);
    expect(reader.page!.index, 4);
    await reader.configure(filtered);
    await reader.removePages(PageRanges.parse('1-2'));
    expect(reader.page!.sourceText, '末段論版權。');
    await reader.configure(initial.copyWith(columns: 11));
    expect(reader.canUndo && reader.canRestore, isTrue);
    expect(reader.page!.sourceText, '版权页\n版权所有。\n末段论版权。\n版权信息\n版权所有。');
    await reader.undo();
    expect(reader.page!.sourceText, contains('开卷。'));
    expect(reader.page!.sourceText, contains('㓆后'));
    expect(await file.readAsString(), raw);
  });

  test('移除版权页只作用于标记的独立页；全稿被跳过时可关闭重试，不动已有成品', () async {
    final root = await Directory.systemTemp.createTemp('moye-imprint-');
    addTearDown(() => root.delete(recursive: true));
    const imprint = '# 版权页\n版权所有。';
    final file = await File.fromUri(root.uri.resolve('版权.txt'))
        .writeAsString(imprint);
    const filter = LayoutOptions(omitCopyright: true, traditional: false);
    await reader.openDraft(const Manuscript(title: '手编', text: imprint));
    await reader.configure(filter);
    expect(reader.page!.sourceText, '版权页\n版权所有。');
    expect(reader.draft!.text, imprint);
    await reader.openFile(file.path);
    expect(reader.failed, isTrue);
    expect(reader.book, isNull);
    expect(reader.message, contains('没有可排版的文字'));
    await reader.configure(filter.copyWith(omitCopyright: false));
    expect(reader.page!.sourceText, '版权页\n版权所有。');
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.epub, Rect.zero);
    final saved = File(reader.selected!.outputPath!);
    final bytes = await saved.readAsBytes();
    final preview = reader.visiblePage;
    await reader.configure(filter);
    expect(reader.failed, isTrue);
    expect(reader.visiblePage, same(preview));
    expect(reader.options.omitCopyright, isFalse);
    expect(reader.selected!.outputPath, saved.path);
    expect(await saved.readAsBytes(), bytes);
    final mixed = await File.fromUri(root.uri.resolve('合页.txt'))
        .writeAsString('$imprint\n本章考察古代出版制度。');
    await reader.openFile(mixed.path);
    await reader.configure(filter);
    expect(reader.page!.sourceText, '版权页\n版权所有。\n本章考察古代出版制度。');
    expect(reader.copyrightNotice, contains('已跳过 0 个'));
  });

  test('整队套用排版与封面不覆盖各书题签、原文锚点、校改和历史成品，也不打开未读稿', () async {
    final root = await Directory.systemTemp.createTemp('moye-styles-');
    addTearDown(() => root.delete(recursive: true));
    final files = <String>[];
    for (final name in ['甲', '乙']) {
      final file = File.fromUri(root.uri.resolve('$name.txt'));
      final front = name == '乙' ? '# 版权页\n版权所有。\n\f' : '';
      await file.writeAsString('$front# 卷首\n校樣\n甲\n乙\n丙\n# 卷末\n云桥');
      files.add(file.path);
    }
    await reader.resetToExample();
    await reader.configure(
      const LayoutOptions(
        halfRail: false,
        traditional: false,
        omitCopyright: false,
      ),
    );
    await reader.openPaths(files);
    final first = reader.selected!;
    final unread = reader.queue.last;
    await reader.setSlip(title: '甲校本', author: '');
    await reader.view(BookPart.body);
    await reader.remove(1);
    await reader.jump(reader.outline.last);
    final target = reader.page!.glyphs.first.source;
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    await reader.export(fonts, BookFormat.epub, Rect.zero, all: true);
    final old = File(first.outputPath!);
    final bytes = await old.readAsBytes();
    expect(reader.remaining, 0);
    expect(unread.book, isNull);

    await reader.openDraft(
      const Manuscript(title: '《手稿》', author: '原署名', text: '# 序\n文'),
    );
    expect(reader.visiblePage!.cover!.slip, (title: '手稿', author: '原署名'));
    await reader.configure(
      const LayoutOptions(
        columns: 3,
        halfRail: true,
        traditional: true,
        omitCopyright: true,
      ),
    );
    await reader.setStyle(
      defaultStyle.withColor(CoverScheme.gold, custom: 0x0a3350),
    );
    await reader.setFace(BodyFace.hei);
    await reader.setPaper(BodyPaper.bamboo);
    await reader.setSlip(title: '丙校本', author: '新署名');
    await reader.export(fonts, BookFormat.epub, Rect.zero);
    final saved = reader.selected!.outputPath;
    final slip = reader.visiblePage;
    await reader.setSlip(title: '題' * 1400, author: null);
    expect(reader.failed, isTrue);
    expect(reader.selected!.outputPath, saved);
    expect(reader.visiblePage, same(slip));
    await reader.applyStyleToQueue();
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.remaining, 2);
    expect(reader.selected!.outputPath, saved);
    expect(reader.book!.title, '《手稿》');
    expect(reader.book!.author, '原署名');
    expect(reader.visiblePage!.face, BodyFace.kai);
    expect(reader.visiblePage!.automaticSlip, (title: '手稿', author: '原署名'));
    expect(reader.visiblePage!.cover!.slip, (title: '丙校本', author: '新署名'));
    expect(first.outputPath, isNull);
    expect(first.lastSaved!.result.path, old.path);
    expect(unread.book, isNull);
    expect(unread.publication.title, isNull);
    expect(unread.publication.style, reader.publication.style);
    await reader.select(first);
    expect(reader.part, BookPart.body);
    expect(reader.page!.face, BodyFace.hei);
    expect(reader.page!.paper, BodyPaper.bamboo);
    expect(reader.page!.glyphs.map((g) => g.source), contains(target));
    expect(reader.options.columns, 3);
    expect(reader.options.traditional, isTrue);
    expect(reader.options.omitCopyright, isTrue);
    expect(reader.canUndo, isTrue);
    await reader.view(BookPart.cover);
    final cover = reader.visiblePage!.cover!;
    expect(cover.slip, (title: '甲校本', author: ''));
    expect(cover.rgb, 0x0a3350);
    expect(cover.paper, 0xffffff);
    await reader.remove(0);
    expect(reader.failed, isTrue);
    expect(reader.canUndo, isTrue);
    await reader.setStyle(reader.publication.style.withCover(false));
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.face, BodyFace.hei);
    expect(reader.visiblePage!.paper, BodyPaper.bamboo);
    expect(reader.visiblePage!.paperImage, same(reader.page!.paperImage));
    expect(reader.publication.title, '甲校本');
    await reader.export(fonts, BookFormat.epub, Rect.zero, all: true);
    expect(reader.remaining, 0);
    expect(unread.book, isNull);
    expect(unread.warnings.join(), contains('多义字'));
    expect(unread.warnings.join(), contains('已跳过 1 个'));
    final copy = await engine.openFile(
      unread.outputPath!,
      const LayoutOptions(),
    );
    final last = await engine.locate(copy.session, copy.outline.last.source);
    expect(copy.outline.first.title, '卷首');
    expect(
      (await engine.page(copy.session, last)).page!.sourceText,
      contains('雲橋'),
    );
    await engine.close(copy.session);
    expect(
      first.lastSaved!.result.pages,
      first.lastSaved!.result.bodyPages + 1,
    );
    expect(
      unread.lastSaved!.result.pages,
      unread.lastSaved!.result.bodyPages + 2,
    );
    for (final entry in reader.queue) {
      final epub = await File(entry.outputPath!).readAsBytes();
      expect(latin1.decode(epub), contains('paper.jpg'));
      if (fonts.available(BodyFace.hei)) {
        expect(latin1.decode(epub), contains('InkHarborSans.ttf'));
      } else {
        expect(entry.warnings.join(), contains('未找到昭源黑體'));
      }
    }
    expect(await old.readAsBytes(), bytes);
    await reader.view(BookPart.body);
    await reader.undo();
    await reader.goTo(0);
    expect(reader.page!.sourceText, contains('校樣'));
    await reader.configure(
      reader.options.copyWith(traditional: false, omitCopyright: false),
    );
    await reader.applyStyleToQueue();
    expect(unread.book, isNull);
    expect(unread.warnings.join(), isNot(contains('多义字')));
    expect(unread.warnings.join(), isNot(contains('已跳过')));
    expect(await old.readAsBytes(), bytes);
    expect(await File(files.last).readAsString(), endsWith('云桥'));
  });

  test('详细排版隔离当前原稿及评点，关闭副本不关闭原句柄和撤销历史', () async {
    await reader.openDraft(const Manuscript(title: '甲', text: '山川。\n河流。'));
    await reader.view(BookPart.body);
    const range = (start: (block: 0, byte: 0), end: (block: 0, byte: 3));
    await reader.annotate(
      reader.page!,
      const BookAnnotation(
        range,
        AnnotationKind.circle,
        AnnotationInk.black,
        '',
      ),
    );
    final page = reader.page;
    final trial = await reader.previewLayout();
    expect(trial.book!.session, isNot(reader.book!.session));
    expect(trial.page!.annotations.marks, hasLength(1));
    await trial.configure(trial.options.copyWith(gridRows: 16));
    expect(trial.options.gridRows, 16);
    expect(reader.options.gridRows, 0);
    expect(reader.page, same(page));
    expect(trial.canUndo, isFalse);
    await trial.shutdown();
    trial.dispose();
    await reader.undo();
    expect(reader.page!.annotations.marks, isEmpty);
  });

  test('保存书稿后关闭引擎再开：手编全文、字节标线、校记和本稿版式以保存时为准', () async {
    final root = await Directory.systemTemp.createTemp('moye-manuscript-');
    addTearDown(() => root.delete(recursive: true));
    const draft = Manuscript(
      title: '云记',
      author: '孙云',
      text: '\r\n#\t 诗稿\r\n\r\n㓆元積。\n',
    );
    await reader.openDraft(draft, collationNotes: '積，乙本作稹。');
    await reader.configure(
      const LayoutOptions(columns: 7, topMargin: 91, titleWave: true),
    );
    await reader.setStyle(
      defaultStyle
          .withColor(CoverScheme.pine, custom: 0x232423)
          .withPaper(BodyPaper.songhua)
          .withFace(BodyFace.ming),
    );
    await reader.setSupplement(true);
    await reader.setSlip(title: '手填书名', author: '');
    await reader.view(BookPart.body);
    const name = (start: (block: 1, byte: 3), end: (block: 1, byte: 9));
    await reader.setName(name, true);
    await reader.replace(reader.page!, name, '元微之');
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.unsavedCount, 1);
    final layout = reader.options.toJson();
    final publication = reader.publication.toJson();
    final text = reader.draft!.text;
    expect(text, '\r\n#\t 诗稿\r\n\r\n㓆元微之。\n');
    final saving = reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.deferClose(), isTrue);
    await saving;
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.unsavedCount, 0);
    expect(reader.canUndo, isTrue);
    final first = (await root.list().single) as File;
    final bytes = await first.readAsBytes();
    await reader.undo();
    expect(reader.unsavedCount, 1);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(await root.list().length, 2);
    expect(await first.readAsBytes(), bytes);
    await reader.shutdown();

    final restored = Reader(await startNativeEngine());
    addTearDown(restored.dispose);
    await restored.openFile(first.path);
    expect(restored.failed, isFalse, reason: restored.message);
    expect(restored.unsavedCount, 0);
    expect(restored.canUndo || restored.canRestore, isFalse);
    expect(restored.options.toJson(), layout);
    expect(restored.publication.toJson(), publication);
    expect(restored.visiblePage!.cover!.slip, (title: '手填书名', author: ''));
    expect(restored.draft!.title, draft.title);
    expect(restored.draft!.author, draft.author);
    expect(restored.draft!.text, text);
    expect(restored.collationNotes, '積，乙本作稹。');
    expect(
      restored.page!.glyphs.where((g) => g.nameLine).map((g) => g.text).join(),
      '元微之',
    );
    await restored.view(BookPart.body);
    await restored.replace(restored.page!, name, '乙');
    expect(restored.draft!.text, contains('㓆乙之'));
    await restored.restore();
    expect(restored.draft!.text, text);
    expect(restored.unsavedCount, 0);
    await restored.shutdown();
  });

  test('纹理书衣与素纸独立重开，保版换签和切回纯色不残留旧书衣', () async {
    final root = await Directory.systemTemp.createTemp('moye-cloth-');
    addTearDown(() => root.delete(recursive: true));
    final fonts = await BookFonts.load();
    await reader.openDraft(
      const Manuscript(title: '清溪集（重刊）', author: '林泉', text: '# 山居\n松影入窗。'),
    );
    final style = defaultStyle
        .withColor(CoverScheme.jiangyun)
        .withPaper(BodyPaper.zhusu);
    final prefs = File.fromUri(root.uri.resolve('prefs.json'));
    await Preferences(style: style).write(prefs);
    expect((await Preferences.read(prefs)).style, style);
    await prefs.delete();
    await reader.setStyle(style);
    expect(reader.visiblePage!.cover!.slip.title, '清溪集');
    await reader.setSlip(title: '重校清溪別集', author: '林泉校');
    await reader.saveManuscript(Rect.zero, directory: root);
    final file = await root.list().single;
    final restored = Reader(await startNativeEngine());
    addTearDown(restored.shutdown);
    await restored.openFile(file.path);
    expect(restored.failed, isFalse, reason: restored.message);
    expect(restored.publication.style, style);
    final cover = restored.visiblePage!.cover!;
    expect(cover.texture, CoverScheme.jiangyun);
    expect(cover.slip, (title: '重校清溪別集', author: '林泉校'));
    expect(restored.page!.paper, BodyPaper.zhusu);
    await restored.chooseOutput(root);
    await restored.exportImage(
      fonts,
      PageImage(restored.visiblePage!),
      Rect.zero,
    );
    final png =
        (await root.list().firstWhere((f) => f.path.endsWith('.png'))) as File;
    final pixels = await imagePixels(png, 1);
    expect(
      {for (var x = 500; x < 900; x++) pixels.getUint32((900 * 1100 + x) * 4)}
          .length,
      greaterThan(10),
    );
    await restored.export(fonts, BookFormat.pdf, Rect.zero);
    expect(restored.failed, isFalse, reason: restored.message);
    final pdf = restored.selected!.lastSaved!.result.path;
    await restored.setStyle(
      style.withColor(CoverScheme.jiangyun, custom: 0x123456),
    );
    expect(restored.visiblePage!.cover!.texture, isNull);
    expect(restored.visiblePage!.cover!.rgb, 0x123456);
    await restored.setStyle(style.withColor(CoverScheme.gold));
    expect(restored.visiblePage!.cover!.texture, isNull);
    await restored.openFile(pdf);
    expect(restored.edition, isNotNull, reason: restored.message);
    await restored.setStyle(style.withColor(CoverScheme.yuebai));
    expect(restored.visiblePage!.cover!.texture, CoverScheme.yuebai);
    expect(restored.visiblePage!.cover!.textureImage.width, 825);
    await restored.export(fonts, BookFormat.pdf, Rect.zero);
    expect(restored.failed, isFalse, reason: restored.message);
    final rebound = File(restored.selected!.lastSaved!.result.path);
    final data = latin1.decode(await rebound.readAsBytes());
    for (final (resource, included) in [
      ('covers/jiangyun', false),
      ('covers/yuebai', true),
      ('papers/zhusu', true),
    ]) {
      final source = await File('../resources/$resource.jpg').readAsBytes();
      expect(data.contains(latin1.decode(source)), included, reason: resource);
    }
  });

  test('导入稿独立保存，写入失败、坏书稿和保版原页不影响待存修改', () async {
    final root = await Directory.systemTemp.createTemp('moye-source-');
    addTearDown(() => root.delete(recursive: true));
    final input = await File.fromUri(root.uri.resolve('诗.txt'))
        .writeAsString('旧字。\n# 卷二\n后文。');
    await reader.openFile(input.path);
    expect(reader.unsavedCount, 0);
    await reader.view(BookPart.body);
    const span = (start: (block: 0, byte: 0), end: (block: 0, byte: 3));
    await reader.replace(reader.page!, span, '校');
    final current = reader.selected!;
    await reader.saveManuscript(
      Rect.zero,
      directory: Directory.fromUri(root.uri.resolve('missing/')),
    );
    expect(reader.failed, isTrue);
    expect(current.unsaved, isTrue);
    expect(reader.canUndo, isTrue);
    expect(await input.readAsString(), '旧字。\n# 卷二\n后文。');
    final broken = await File.fromUri(root.uri.resolve('坏.moye'))
        .writeAsString('不是书稿');
    await reader.openFile(broken.path);
    expect(reader.failed, isTrue);
    expect(reader.unsavedCount, 1);
    final edition = await writeTestEdition(
      File.fromUri(root.uri.resolve('成书.pdf')),
    );
    await reader.openFile(edition.path);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.message, contains('仅能调整封面'));
    await reader.select(current);
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.pdf, Rect.zero);
    final product = current.outputPath;
    expect(product, isNotNull);
    expect(current.unsaved, isTrue);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(current.unsaved, isFalse);
    expect(current.outputPath, product);
    final path =
        (await root.list().where((f) => f.path.endsWith('书稿.moye')).single)
            .path;
    await input.delete();
    await reader.openFile(path);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.draft, isNull);
    expect(reader.page!.sourceText, startsWith('校字'));
    await reader.setSlip(title: '新题', author: null);
    expect(reader.unsavedCount, 1);
    await reader.setSlip(title: null, author: null);
    expect(reader.unsavedCount, 0);
  });

  test('书稿仅嵌入在用图，注疏隐藏时不输出图和批语，重开不携带书影授权', () async {
    final root = await Directory.systemTemp.createTemp('moye-illustrated-');
    addTearDown(() => root.delete(recursive: true));
    final digest = base64Encode(List.filled(32, 8));
    final bookmark = Uint8List.fromList(utf8.encode('local-only-grant'));
    final draft = ScanManuscript(
      '圖說',
      [ScanPage(7)..text = '經文\n注文\n疏文\n後段'],
      digest: digest,
      bookmark: bookmark,
    );
    await reader.openDraft(draft, preserveCharacters: true);
    await reader.view(BookPart.body);
    SourceSpan first(int b) =>
        (start: (block: b, byte: 0), end: (block: b, byte: 3));
    await reader.setFolio(reader.page!, first(1), {
      'volume': '三',
      'leaf': '十二',
      'verso': true,
    });
    final image = Uint8List.sublistView(
      await rootBundle.load('assets/papers/xuan.png'),
    );
    for (final b in [1, 2]) {
      await reader.setFlow(reader.page!, first(b), (
        start: StartRule.auto,
        layer: b == 1 ? ReadingLayer.gloss : ReadingLayer.commentary,
        keepNext: false,
      ));
      await reader.setPlate(
        reader.page!,
        first(b),
        columns: 2,
        caption: '圖$b',
        image: image,
      );
    }
    await reader.annotate(
      reader.page!,
      BookAnnotation(first(1), AnnotationKind.brow, AnnotationInk.black, '注解'),
    );
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.plates, hasLength(2));
    final asset = reader.page!.plates.first.spec.asset;
    await reader.setCanonOnly(true);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    final file = (await root.list().single) as File;
    final data = await file.readAsString();
    final saved = jsonDecode(data.substring(data.indexOf('\n') + 1)) as Json;
    expect((saved['plate_assets'] as Json).keys.single, asset);
    expect(data, isNot(contains(base64Encode(bookmark))));
    expect(data, isNot(contains('bookmark')));
    await reader.resetToExample();
    await reader.openFile(file.path);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.scanBookmark(digest), isNull);
    expect(reader.hasPlatesOrOrigins, isTrue);
    expect(reader.page!.origins[0]!.scan, 7);
    expect(reader.page!.origins[0]!.label, '原卷三·第十二叶背');
    expect(reader.page!.plates, isEmpty);
    expect(reader.page!.annotations.glyphs, isEmpty);
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.html, Rect.zero);
    final html = await File(reader.selected!.outputPath!).readAsString();
    expect(html, isNot(contains(asset)));
    expect(html, isNot(contains(digest)));
    expect(html, isNot(contains('id="annotations"')));
    await reader.setCanonOnly(false);
    expect(reader.page!.plates.map((p) => p.spec.caption), ['圖1', '圖2']);
    expect(reader.page!.annotations.glyphs.map((g) => g.text).join(), '注解');
    await reader.replace(reader.page!, first(1), '釋義');
    expect(reader.page!.plates.first.spec.anchor.end.byte, 6);
    await reader.undo();
    expect(reader.page!.plates.first.spec.anchor.end.byte, 3);
    final column = reader.page!.glyphs
        .firstWhere((g) => g.source.block == 1)
        .column;
    await reader.remove(column);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.plates.single.spec.caption, '圖2');
    expect(reader.page!.annotations.glyphs, isEmpty);
    await reader.undo();
    expect(reader.draft!.text, draft.text);
    expect(reader.page!.plates, hasLength(2));
    expect(reader.page!.annotations.glyphs.map((g) => g.text).join(), '注解');
    final original = reader.selected!;
    await reader.openDraft(
      const Manuscript(title: '文字副本', text: '新文'),
      replace: true,
    );
    expect(reader.queue, [original, reader.selected]);
    expect(reader.hasPlatesOrOrigins, isFalse);
    await reader.select(original);
    expect(reader.page!.plates, hasLength(2));
    expect(reader.page!.origins[0]!.label, '原卷三·第十二叶背');
  });

  test('OCR 入队书稿重开保留疑栏，后续改字不复用失效定位', () async {
    final root = await Directory.systemTemp.createTemp('moye-ocr-book-');
    addTearDown(() => root.delete(recursive: true));
    final page = ScanPage(3)
      ..recognize([
        {
          'text': '𠀀甲乙',
          'cells': 3,
          'box': [.6, .1, .2, .8],
          'confidence': .4,
        },
      ]);
    final draft = ScanManuscript('试', [page]);
    await reader.openDraft(
      draft,
      preserveCharacters: true,
      suspectColumns: draft.suspectColumns,
    );
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.resetToExample();
    await reader.openFile((await root.list().single).path);
    expect(reader.suspectColumns, [
      (start: (block: 0, byte: 0), end: (block: 0, byte: 10)),
    ]);
    expect(reader.options.traditional, isFalse);
    await reader.view(BookPart.body);
    await reader.replace(reader.page!, (
      start: (block: 0, byte: 0),
      end: (block: 0, byte: 4),
    ), '正');
    expect(reader.draft!.text, '正甲乙');
    expect(reader.suspectColumns, isNull);
  });

  test('重启只读取布局、底色和格式，损坏的偏好明确提示，不恢复题签、原稿或路径', () async {
    final root = await Directory.systemTemp.createTemp('moye-preferences-');
    addTearDown(() => root.delete(recursive: true));
    final file = File.fromUri(root.uri.resolve('app/preferences.json'));
    await file.create(recursive: true);
    await file.writeAsString('{"layout":123}');
    await reader.initialize(preferencesFile: file);
    expect(reader.message, contains('未能读取排版偏好'));
    expect(reader.page, isNotNull);
    await reader.openDraft(const Manuscript(title: '私稿', text: '原文'));
    await reader.chooseOutput(root);
    await reader.setSlip(title: '仅此一稿', author: '私人署名');
    await reader.configure(
      const LayoutOptions(
        columns: 6,
        smart: false,
        vermilion: true,
        traditional: true,
        omitCopyright: true,
      ),
    );
    await reader.setStyle(defaultStyle.withColor(CoverScheme.paper, custom: 0));
    await reader.setFace(BodyFace.serif);
    await reader.setPaper(BodyPaper.aged);
    reader.setFormat(BookFormat.epub);
    await reader.shutdown();
    expect(await OutputFolder.location(file).exists(), isFalse);
    final data = jsonDecode(await file.readAsString()) as Json;
    expect(
      data.keys,
      unorderedEquals([
        'layout',
        'cover',
        'scheme',
        'rgb',
        'face',
        'paper',
        'format',
      ]),
    );
    final restored = Reader(await startNativeEngine());
    addTearDown(restored.dispose);
    await restored.initialize(preferencesFile: file);
    expect(restored.message, contains('多义字'));
    expect(restored.format, BookFormat.epub);
    expect(restored.options.columns, 6);
    expect(restored.options.smart, isFalse);
    expect(restored.options.vermilion, isTrue);
    expect(restored.options.traditional, isTrue);
    expect(restored.options.omitCopyright, isTrue);
    expect(restored.visiblePage!.cover!.rgb, 0);
    expect(restored.page!.face, BodyFace.serif);
    expect(restored.page!.paper, BodyPaper.aged);
    expect(restored.visiblePage!.paper, BodyPaper.none);
    expect(restored.visiblePage!.face, BodyFace.kai);
    expect(restored.publication.title, isNull);
    expect(restored.publication.author, isNull);
    expect(restored.queue, isEmpty);
    expect(restored.outputDirectory, isNull);
    await restored.setPaper(BodyPaper.songhua);
    await restored.shutdown();
    final updated = await Preferences.read(file);
    expect(updated.style.paper, BodyPaper.songhua);
    expect(updated.style.rgb, 0);
    final layout = data['layout'] as Json;
    layout.remove('traditional');
    layout.remove('omit_copyright');
    await file.writeAsString(jsonEncode(data));
    final legacy = await Preferences.read(file);
    expect(legacy.layout.traditional, isTrue);
    expect(legacy.layout.omitCopyright, isTrue);
    expect(legacy.layout.smart, isFalse);
    expect(legacy.layout.columns, 6);
    layout['traditional'] = 'true';
    await file.writeAsString(jsonEncode(data));
    await expectLater(Preferences.read(file), throwsFormatException);
    layout.remove('traditional');
    layout['omit_copyright'] = 1;
    await file.writeAsString(jsonEncode(data));
    await expectLater(Preferences.read(file), throwsFormatException);
  });

  test('旧纸样偏好迁移到新名称，保留同名的青瓷封面配色', () async {
    final root = await Directory.systemTemp.createTemp('moye-legacy-paper-');
    addTearDown(() => root.delete(recursive: true));
    final file = File.fromUri(root.uri.resolve('preferences.json'));
    for (final (old, next) in [
      ('celadon', BodyPaper.qingshan),
      ('hemp', BodyPaper.sajin),
    ]) {
      await file.writeAsString(
        jsonEncode({
          'layout': const LayoutOptions().toJson(),
          'scheme': 'celadon',
          'paper': old,
        }),
      );
      final restored = await Preferences.read(file);
      expect(restored.style.paper, next);
      expect(restored.style.scheme, CoverScheme.celadon);
      await restored.write(file);
      final saved = jsonDecode(await file.readAsString()) as Json;
      expect(saved['paper'], next.name);
      expect(saved['scheme'], 'celadon');
    }
  });

  test('旧版字面只迁移字体，保留其他偏好并在下次保存时写入新名称', () async {
    final root = await Directory.systemTemp.createTemp('moye-legacy-face-');
    addTearDown(() => root.delete(recursive: true));
    final file = File.fromUri(root.uri.resolve('preferences.json'));
    final settings = {
      'layout': const LayoutOptions(columns: 6, smart: false).toJson(),
      'cover': false,
      'scheme': 'pine',
      'rgb': 0x123456,
      'format': 'html',
      'paper': 'qingshan',
    };
    for (final (old, next) in [
      ('iansui', BodyFace.wenkai),
      ('sung', BodyFace.serif),
      ('genryu', BodyFace.serif),
      ('huninn', BodyFace.hei),
    ]) {
      await file.writeAsString(jsonEncode({...settings, 'face': old}));
      final restored = await Preferences.read(file);
      expect(restored.style.face, next);
      expect(restored.style.paper, BodyPaper.qingshan);
      await restored.write(file);
      expect(jsonDecode(await file.readAsString()), {
        ...settings,
        'face': next.name,
      });
    }
    for (final invalid in [
      {...settings, 'face': 'unknown'},
      {...settings, 'face': 'kai', 'paper': 'unknown'},
      {...settings, 'face': 'sung', 'format': 'unknown'},
    ]) {
      await file.writeAsString(jsonEncode(invalid));
      await expectLater(Preferences.read(file), throwsFormatException);
    }
  });

  test('旧偏好逐项补缺，不覆盖已关闭的开关、原标点、完整版心或松墨', () async {
    final root = await Directory.systemTemp.createTemp('moye-legacy-');
    addTearDown(() => root.delete(recursive: true));
    final file = File.fromUri(root.uri.resolve('preferences.json'));
    await file.writeAsString('''
      {"layout":{"smart":false,"traditional":false,"omit_copyright":false,
                 "punctuation":"original","half_rail":false},
       "scheme":"pine","cover":false,"format":"epub"}
    ''');
    await reader.initialize(preferencesFile: file);
    expect(reader.part, BookPart.contents);
    expect(reader.publication.style.scheme, CoverScheme.pine);
    expect(reader.publication.style.paper, BodyPaper.none);
    expect(reader.options.smart, isFalse);
    expect(reader.options.halfRail, isFalse);
    expect(reader.options.vermilion, isFalse);
    expect(reader.options.traditional, isFalse);
    expect(reader.options.omitCopyright, isFalse);
    expect(reader.format, BookFormat.epub);
    await file.writeAsString('{"layout":{"traditional":false}}');
    final partial = await Preferences.read(file);
    expect(partial.layout.traditional, isFalse);
    expect(partial.layout.omitCopyright, isTrue);
    expect(partial.layout.vermilion && partial.layout.halfRail, isTrue);
    expect(partial.style.cover, isTrue);
    expect(partial.style.scheme, CoverScheme.gold);
    for (final invalid in [
      '{}',
      '{"layout":{}}',
      '{"layout":{"unknown":true}}',
      '{"layout":{"traditional":null}}',
      '{"layout":{"columns":0}}',
    ]) {
      await file.writeAsString(invalid);
      await expectLater(Preferences.read(file), throwsFormatException);
    }
  });

  test('仅沿用最后选择的输出目录，授权不匹配时不另存、不清除已完成项', () async {
    final root = await Directory.systemTemp.createTemp('moye-output-');
    addTearDown(() => root.delete(recursive: true));
    final prefs = File.fromUri(root.uri.resolve('app/preferences.json'));
    final record = OutputFolder.location(prefs);
    final first = await Directory.fromUri(root.uri.resolve('初印')).create();
    final last = await Directory.fromUri(root.uri.resolve('定稿')).create();
    var redirected = false;
    var active = false;
    var allowOpen = true;
    final opened = <Uri>[];
    interceptLaunch((uri) {
      if (Platform.isMacOS) expectSync(active, isTrue);
      opened.add(uri);
      return allowOpen;
    });
    if (Platform.isMacOS) {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(macDocuments, (call) async {
        switch (call.method) {
          case 'bookmarkOutput':
            return Uint8List.fromList([call.arguments == first.path ? 1 : 2]);
          case 'startOutputAccess':
            expectSync(active, isFalse);
            active = true;
            final data = call.arguments as Uint8List;
            return redirected || data.single == 1 ? first.path : last.path;
          case 'stopOutputAccess':
            expectSync(active, isTrue);
            active = false;
            return null;
          default:
            throw MissingPluginException(call.method);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(macDocuments, null));
    }

    await reader.initialize(preferencesFile: prefs);
    await reader.openDraft(const Manuscript(title: '未刊', text: '私人手稿'));
    await reader.chooseOutput(first);
    await reader.setRememberOutput(true);
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.chooseOutput(last);
    reader.setFormat(BookFormat.epub);
    await reader.shutdown();
    if (Platform.isMacOS) expect(await record.readAsBytes(), [2]);

    final next = Reader(await startNativeEngine());
    addTearDown(next.dispose);
    await next.initialize(preferencesFile: prefs);
    expect(next.rememberOutput, isTrue);
    expect(next.outputDirectory?.path, last.path);
    expect(next.queue, isEmpty);
    expect(next.format, BookFormat.epub);
    expect(active, isFalse);
    final opening = next.openOutputFolder();
    await next.openOutputFolder();
    await opening;
    expect(opened, [last.uri]);
    expect(active, isFalse);
    expect(await last.list().isEmpty, isTrue);
    await next.openDraft(const Manuscript(title: '春秋', text: '甲乙'));
    final fonts = await BookFonts.load();
    await next.export(fonts, next.format, Rect.zero);
    expect(next.failed, isFalse, reason: next.message);
    final receipt = next.selected!.outputPath!;
    expect(File(receipt).parent.path, last.path);
    expect(await File(receipt).length(), greaterThan(0));
    final status = next.message;
    await next.openOutputFolder();
    expect(next.message, status);
    expect(next.selected!.outputPath, receipt);
    expect(opened, [last.uri, last.uri]);
    expect(active, isFalse);

    allowOpen = false;
    await next.openOutputFolder();
    expect(next.failed, isTrue);
    expect(next.message, contains('系统无法打开'));
    expect(next.rememberOutput, isTrue);
    expect(next.outputDirectory?.path, last.path);
    expect(next.remaining, 0);
    expect(opened, [last.uri, last.uri, last.uri]);
    expect(active, isFalse);

    if (Platform.isMacOS) {
      redirected = true;
    } else {
      await last.rename('${last.path}-moved');
    }
    await next.openOutputFolder();
    expect(next.message, contains('重新选择'));
    expect(opened, hasLength(3));
    expect(active, isFalse);
    await next.export(fonts, BookFormat.pdf, Rect.zero);
    expect(next.failed, isTrue);
    expect(next.message, contains('重新选择'));
    expect(next.selected!.outputPath, receipt);
    expect(next.remaining, 0);
    expect(active, isFalse);
    expect(await first.list().isEmpty, isTrue);
    await next.chooseOutput(first);
    expect(next.failed, isFalse, reason: next.message);
    expect(next.remaining, 1);
    await next.setRememberOutput(false);
    expect(await record.exists(), isFalse);
    expect(next.outputDirectory?.path, first.path);
    expect(next.selected!.lastSaved!.result.path, receipt);
    expect((await Preferences.read(prefs)).format, BookFormat.epub);
  });

  test('目录换栏按原目录页首定位，切换版心和恢复默认不漂移正文或目录', () async {
    final text = List.generate(25, (i) => '# 第${i + 1}章\n正文').join('\n');
    await reader.openDraft(Manuscript(title: '長目錄', text: text));
    await reader.jump(reader.outline[13]);
    await reader.loadOutline(1);
    final anchor = reader.outlinePreview!.page.glyphs.first.source;
    for (final options in const [
      LayoutOptions(halfRail: false),
      LayoutOptions(columns: 3),
      LayoutOptions(),
    ]) {
      await reader.configure(options);
      await reader.loadOutline();
      final page = reader.outlinePreview!.page;
      expect(page.glyphs.map((g) => g.source), contains(anchor));
      expect(page.index, options.columns == 3 ? 3 : 1);
      expect(reader.currentChapter, 13);
    }
  });

  test('换版在分目找同名卷与长题续栏，仅总目有的独卷可往返单层目录', () async {
    await reader.openDraft(
      Manuscript(
        title: '合訂',
        text:
            '# 同卷\n## ${'山' * 140}\n微雨[1]。\n[1]舊作晴。\n## 末篇\n'
            '# 獨卷\n別記。\n# 同卷\n## 甲\n## 乙\n## 丙\n## 丁',
      ),
    );
    const grouped = LayoutOptions(columns: 4, halfRail: true);
    final flat = grouped.copyWith(smart: false);
    await reader.configure(grouped);
    final session = reader.book!.session;
    final initial = await engine.progress(session);
    await reader.loadOutline(4);
    expect(reader.visiblePage!.glyphs.first.source.block, 5);
    await reader.view(BookPart.body);
    await reader.configure(grouped.copyWith(halfRail: false));
    await reader.view(BookPart.contents);
    expect(reader.visiblePage!.index, 4, reason: reader.message);

    await reader.loadOutline(2);
    final continued = reader.visiblePage!.glyphs.first.source;
    expect(continued.block, 2);
    expect(continued.byte, isPositive);
    await reader.setPaper(BodyPaper.xuan);
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.index, 2);
    expect(reader.visiblePage!.glyphs.first.source, continued);
    expect(reader.visiblePage!.paper, BodyPaper.xuan);
    for (final options in [flat, grouped]) {
      await reader.configure(options);
      expect(reader.failed, isFalse, reason: reader.message);
      expect(
        reader.visiblePage!.glyphs.map((g) => g.source),
        contains(continued),
      );
    }

    await reader.configure(flat);
    await reader.loadOutline(3);
    expect(reader.visiblePage!.glyphs.first.source.block, 4);
    await reader.configure(grouped);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.visiblePage!.index, 0);
    expect(reader.visiblePage!.sourceText, contains('獨卷'));
    await reader.configure(flat);
    expect(reader.visiblePage!.index, 3);
    await reader.loadOutline(0);
    await reader.configure(grouped);
    expect(reader.visiblePage!.index, 0);
    expect(reader.visiblePage!.paper, BodyPaper.xuan);
    await reader.setPaper(BodyPaper.none);
    expect(reader.visiblePage!.isContentsOverview, isTrue);
    expect(reader.visiblePage!.paper, BodyPaper.none);
    expect(reader.page!.paper, BodyPaper.none);
    expect(reader.book!.session, session);
    expect(await engine.progress(session), initial);
  });

  test('翻目录不推进正文，点击待排才定位，重排和编辑作废旧热区', () async {
    await reader.openDraft(
      Manuscript(title: '兩卷', text: '# 卷一\n題序：舊作。\n${'山水。' * 650}\n# 卷二\n末篇。'),
    );
    final id = reader.book!.session;
    final before = await engine.progress(id);
    expect(before.ready, 1);
    await reader.view(BookPart.contents);
    final first = reader.visiblePage!;
    await reader.checkSamples();
    expect(reader.samples!.checkedPages, 8);
    expect(reader.samples!.samples, isEmpty);
    expect(reader.samples!.progress, before);
    expect(await engine.progress(id), before);
    expect(first.links.where((l) => l.part == BookPart.body).single.index, 0);
    final pending = first.pendingLinks.single;
    expect(pending.target, (block: 3, byte: 0));
    expect(
      first.decorations.where((g) => g.vermilion).map((g) => g.text).join(),
      '一待排',
    );
    await reader.configure(reader.options.copyWith(halfRail: false));
    await reader.followPending(pending);
    expect(reader.part, BookPart.contents);
    expect(await engine.progress(id), before);
    final next = reader.visiblePage!.pendingLinks.single;
    await reader.followPending(next);
    final leaf = reader.page!;
    expect(leaf.index, greaterThan(1));
    expect(leaf.glyphs.map((g) => g.source), contains(next.target));
    expect(reader.currentChapter, 1);
    await reader.view(BookPart.contents);
    final refreshed = reader.visiblePage!;
    expect(refreshed.pendingLinks, isEmpty);
    expect(refreshed.decorations.map((g) => g.text), isNot(contains('待')));
    expect(
      refreshed.links.where((l) => l.part == BookPart.body).last.index,
      leaf.index,
    );
    await reader.view(BookPart.body);
    await reader.remove(null);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.outlinePreview, isNull);
    await reader.loadOutline();
    expect(reader.visiblePage!.sourceText, isNot(contains('卷二')));
    await reader.followPending(next);
    expect(reader.part, BookPart.contents);
    expect(reader.failed, isFalse);
  });

  test('样页只查开篇与已排正文，跳转后能回原目录，切稿不复用旧入口', () async {
    await reader.openDraft(
      Manuscript(
        title: '遠卷',
        text: '${'序\n' * 8}甲【夾注】\n# 末章\n乙【再注】\n${'末\n' * 16}',
      ),
    );
    await reader.configure(const LayoutOptions(columns: 1));
    final first = reader.selected!;
    await reader.loadOutline(1);
    final contents = reader.visiblePage!;
    final pending = contents.pendingLinks.single.target;
    await reader.checkSamples();
    expect(reader.samples!.samples, isEmpty);
    expect(reader.samples!.checkedPages, 8);
    expect(reader.progress, (ready: 1, total: null));
    expect(reader.visiblePage, same(contents));
    await reader.goTo(12);
    await reader.loadOutline();
    expect(reader.visiblePage!.pendingLinks, isEmpty);
    await reader.checkSamples();
    expect(reader.samples!.checkedPages, 13);
    final gloss = reader.samples!.samples.single;
    expect(gloss.kind, SampleKind.gloss);
    expect(gloss.index, 8);
    await reader.showSample(gloss);
    expect(reader.page!.sourceText, '甲【夾注】');
    await reader.checkSamples();
    expect(reader.samples!.samples, isEmpty);
    await reader.returnFromSample();
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.index, contents.index);
    expect(reader.visiblePage!.sourceText, contents.sourceText);
    expect(reader.page!.index, 12);
    expect(reader.outline.single.source, pending);
    await reader.openDraft(const Manuscript(title: '空', text: '山川。'));
    await reader.checkSamples();
    expect(reader.samples!.samples, isEmpty);
    await reader.select(first);
    await reader.checkSamples();
    await reader.showSample(gloss);
    expect(reader.part, BookPart.contents);
    expect(reader.canReturnFromSample, isFalse);
  });

  test('样页按原稿字节落点并恢复注号，过滤、删除与撤销均重查，保版不查询', () async {
    final root = await Directory.systemTemp.createTemp('moye-sample-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File.fromUri(root.uri.resolve('选诗.txt')).writeAsString(
      '# 版权页\n版权所有，侵权必究。\n\f# 诗稿\n㓆山[1]。㓆。[1]原书。\n㓆【夹注】\n'
      '風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。',
    );
    await reader.openFile(file.path);
    const filtered = LayoutOptions(
      columns: 1,
      vermilion: true,
      traditional: true,
      omitCopyright: true,
    );
    await reader.configure(filtered);
    await reader.checkSamples();
    final hits = reader.samples!.samples;
    expect(hits.map((s) => (s.kind, s.index, s.source)), [
      (SampleKind.notes, 2, (block: 3, byte: 18)),
      (SampleKind.gloss, 3, (block: 4, byte: 6)),
      (SampleKind.poetry, 4, (block: 5, byte: 0)),
    ]);
    await reader.goTo(1);
    await reader.followNote(reader.page!.noteLinks.single);
    expect(reader.noteTarget, hits.first.source);
    await reader.checkSamples();
    for (final hit in hits.skip(1)) {
      final target = reader.samples!.samples.singleWhere(
        (s) => s.kind == hit.kind,
      );
      await reader.showSample(target);
      expect(reader.page!.index, hit.index);
      expect(reader.sample!.source, hit.source);
      expect(reader.noteTarget, isNull);
      await reader.checkSamples();
      expect(
        reader.samples!.samples.map((s) => s.kind),
        isNot(contains(hit.kind)),
      );
    }
    await reader.returnFromSample();
    expect(reader.page!.index, 2);
    expect(reader.noteTarget, hits.first.source);
    expect(reader.currentBookmark, 1);
    await reader.checkSamples();
    final old = reader.samples!.samples.first;
    await reader.configure(filtered.copyWith(omitCopyright: false));
    expect(reader.samples, isNull);
    await reader.checkSamples();
    final gloss = reader.samples!.samples.first;
    expect(gloss.index, old.index + 2);
    await reader.showSample(old);
    expect(reader.canReturnFromSample, isFalse);
    await reader.showSample(gloss);
    await reader.remove(null);
    expect(reader.canReturnFromSample, isFalse);
    await reader.view(BookPart.cover);
    await reader.checkSamples();
    expect(
      reader.samples!.samples.map((s) => s.kind),
      isNot(contains(SampleKind.gloss)),
    );
    await reader.undo();
    await reader.view(BookPart.cover);
    await reader.checkSamples();
    expect(reader.samples!.samples[1].source, gloss.source);
    await reader.openFile(
      (await writeTestEdition(File.fromUri(root.uri.resolve('旧书.pdf')))).path,
    );
    expect(reader.edition, isNotNull);
    await reader.checkSamples();
    expect(reader.samples, isNull);
    expect(reader.sampleWarning, isNull);
  });

  test('换句读更新校本题名，按原稿目标重找目录；换栏不丢书签和撤销', () async {
    await reader.openDraft(
      const Manuscript(
        title: '詩集',
        text: '# 卷三\n## 卷3_2【夏夜】白居易\n文。\n集評：善。\n## 卷3_3【春日】\n文二。\n校樣',
      ),
    );
    await reader.jump(reader.outline.last);
    await reader.remove(reader.page!.glyphs.last.column);
    expect(reader.canUndo, isTrue);
    final target = reader.outline.last.source;
    final session = reader.book!.session;
    await reader.jump(reader.outline.last);
    await reader.configure(const LayoutOptions(columns: 1, vermilion: false));
    expect(reader.book!.outline.any((c) => c.bookmarkOnly), isTrue);
    await reader.loadOutline(3);
    expect(reader.visiblePage!.sourceText, contains('卷3_3【春日】'));
    await reader.configure(reader.options.copyWith(vermilion: true));
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.book!.session, session);
    expect(reader.outline[1].title, '卷三·二　夏夜　白居易');
    expect(reader.outline.last.title, '卷三·三　春日');
    expect(reader.visiblePage!.sourceText, contains(reader.outline.last.title));
    expect(reader.page!.glyphs.first.source, target);
    await reader.configure(reader.options.copyWith(smart: false));
    expect(reader.book!.outline, reader.outline);
    expect(reader.visiblePage!.sourceText, contains('卷3_3【春日】'));
    expect(reader.page!.glyphs.first.source, target);
    expect(reader.canUndo, isTrue);
    await reader.view(BookPart.body);
    await reader.undo();
    expect(reader.draft!.text, endsWith('校樣'));
  });

  test('同级短章在导入稿和手编稿接排，跳转、换参、撤销和写出沿用正文分页', () async {
    final root = await Directory.systemTemp.createTemp('moye-flow-');
    addTearDown(() => root.delete(recursive: true));
    final text = List.generate(
      25,
      (i) => '# 第${i + 1}章\n正文第${i + 1}章。',
    ).join('\n');
    final path = await File.fromUri(root.uri.resolve('長目錄.txt'))
        .writeAsString(text);
    await reader.openDraft(Manuscript(title: '手编', text: text));
    await reader.jump(reader.outline.last);
    expect(reader.page!.index, 4);
    await reader.openFile(path.path);
    expect(reader.page!.sourceText, endsWith('正文第5章。'));
    expect(reader.progress.total, isNull);
    await reader.jump(reader.outline[13]);
    expect(reader.currentChapter, 13);
    expect(reader.page!.index, 2);
    await reader.configure(const LayoutOptions(smart: false));
    expect(reader.page!.sourceText, contains('正文第14章。'));
    await reader.remove(null);
    expect(reader.outline[10].title, '第16章');
    await reader.undo();
    await reader.jump(reader.outline.last);
    expect(reader.page!.index, 4);
    expect(reader.progress.total, 5);
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    for (final format in BookFormat.values) {
      await reader.export(fonts, format, Rect.zero);
      expect(reader.failed, isFalse, reason: reader.message);
      expect(reader.selected!.lastSaved!.result.pages, 9);
      expect(reader.selected!.lastSaved!.result.bodyPages, 5);
      expect(reader.progress.total, 5);
    }
  });

  test('无章节稿保留空大纲，印刷目录使用 Rust 返回的书名和首页链接', () async {
    final folder = await Directory.systemTemp.createTemp('moye-outline-');
    addTearDown(() => folder.delete(recursive: true));
    final file = File.fromUri(folder.uri.resolve('無章.txt'));
    await file.writeAsString('山色如畫。' * 120);
    await reader.openFile(file.path);
    await reader.configure(
      const LayoutOptions(traditional: false, omitCopyright: false),
    );
    await reader.goTo(1);
    await reader.loadOutline();
    expect(reader.page!.index, 1);
    expect(reader.outline.single.title, '無章');
    await reader.jump(reader.outline.single);
    expect(reader.page!.index, 0);
    expect(reader.book!.warnings.single, contains('目录仅列书名'));
    await reader.openDraft(const Manuscript(title: '手稿', text: '未分章。'));
    await reader.loadOutline();
    expect(reader.outline, isEmpty);
    expect(reader.visiblePage!.sourceText, contains('手稿'));
    expect(
      reader.visiblePage!.links
          .where((l) => l.part == BookPart.body)
          .single
          .index,
      0,
    );
  });

  test('目录跳转后改变栏数、字号和版心，仍停在同一标题', () async {
    await reader.openDraft(example);
    final chapter = reader.book!.outline.last;
    await reader.jump(chapter);
    expect(reader.page!.index, greaterThan(0));
    await reader.configure(
      const LayoutOptions(columns: 3, fontSize: 34, halfRail: true),
    );
    expect(
      reader.page!.glyphs.map((g) => g.source),
      contains((block: chapter.block, byte: 0)),
    );
    expect(reader.book!.outline[reader.currentChapter], chapter);
    final before = reader.page;
    await reader.configure(const LayoutOptions(columns: 16, fontSize: 36));
    expect(reader.failed, isTrue);
    expect(reader.page, same(before));
    expect(reader.options.columns, 3);
  });

  test('调换文稿丢弃迟到结果，打开失败保留可读正文', () async {
    const latest = Manuscript(title: '新稿', text: '新书一卷。');
    await reader.resetToExample();
    await reader.configure(const LayoutOptions(traditional: false));
    await Future.wait([reader.openDraft(example), reader.openDraft(latest)]);
    expect(reader.page!.sourceText, latest.text);
    await reader.openDraft(const Manuscript(title: '空稿', text: ' \n'));
    expect(reader.failed, isTrue);
    expect(reader.book!.title, '新稿');
    await reader.goTo(0);
    expect(reader.page!.sourceText, latest.text);
  });

  test('队列保留各自的页、排版和撤销记录，替换及移除时释放旧句柄', () async {
    Future<void> closed(int id) => expectLater(
      engine.progress(id),
      throwsA(
        isA<MoyeError>().having((e) => e.code, 'code', 'unknown_session'),
      ),
    );
    await reader.resetToExample();
    final sample = reader.book!.session;
    await reader.openDraft(example);
    await closed(sample);
    final first = reader.selected!;
    await reader.jump(first.book!.outline.last);
    final page = reader.page;
    await reader.loadOutline();
    final preview = reader.outlinePreview!;
    await reader.openDraft(const Manuscript(title: '新稿', text: '甲\n乙'));
    expect(reader.outlinePreview, isNull);
    final replaced = reader.book!.session;
    await reader.openDraft(
      const Manuscript(title: '新稿', text: '甲\n乙'),
      replace: true,
    );
    await closed(replaced);
    final retained = reader.book!.session;
    await reader.view(BookPart.body);
    await reader.remove(0);
    expect(reader.book!.session, retained);
    expect(reader.queue, hasLength(2));
    final second = reader.selected!;
    await reader.configure(const LayoutOptions(columns: 4));
    await reader.select(first);
    expect(reader.page, same(page));
    expect(reader.outlinePreview, preview);
    expect(reader.options.columns, 11);
    expect(reader.canUndo, isFalse);
    await reader.closeEntry(first);
    await closed(first.book!.session);
    expect(reader.selected, same(second));
    expect(reader.options.columns, 4);
    expect(reader.canUndo, isTrue);
    await reader.undo();
    expect(reader.draft!.text, '甲\n乙');
    final restored = reader.selected!;
    await reader.closeEntry(restored);
    await closed(restored.book!.session);
    expect(reader.showingExample, isTrue);
    expect(reader.queue, isEmpty);
  });

  test('目录扫描区分同名文稿、去重别名、跳过隐藏文件和循环，部分路径出错仍可预览', () async {
    final root = await Directory.systemTemp.createTemp('moye-scan-');
    addTearDown(() => root.delete(recursive: true));
    Future<File> write(String name) async {
      final file = await File.fromUri(root.uri.resolve(name))
          .create(recursive: true);
      return file.writeAsString('# 目\n$name');
    }

    final first = await write('甲.TXT');
    final second = await write('子/甲.TXT');
    for (final name in [
      '.忽略.txt',
      '.隐藏/乙.txt',
      r'~$锁.docx',
      '图.png',
      'README',
    ]) {
      await write(name);
    }
    final paths = [first.path, root.path, root.path, '${root.path}/缺少.txt'];
    if (!Platform.isWindows) {
      await Link.fromUri(root.uri.resolve('子/循环')).create(root.path);
      final alias = await Link.fromUri(root.uri.resolve('别名.txt'))
          .create(first.path);
      paths.insert(0, alias.path);
    }
    await reader.openPaths(paths);
    expect(reader.failed, isTrue);
    expect(reader.message, contains('缺少.txt'));
    expect(reader.queue, hasLength(2));
    expect(reader.selected, same(reader.queue.first));
    expect(reader.page!.sourceText, contains('甲.TXT'));
    expect(reader.queue.last.book, isNull);
    await reader.openFile(second.path);
    expect(reader.failed, isFalse);
    expect(reader.message, contains('已在队列中'));
    expect(reader.queue, hasLength(2));
    await reader.closeEntry(reader.queue.first);
    expect(reader.page!.sourceText, contains('子/甲.TXT'));
    expect(await first.exists(), isTrue);
  });

  test('递归导入文字 PDF 保留提示；纯图和仅有墨叶标识的正文不重排，修复后仅重试失败稿', () async {
    final root = await Directory.systemTemp.createTemp('moye-pdf-');
    addTearDown(() => root.delete(recursive: true));
    final folder = await Directory.fromUri(root.uri.resolve('原稿/子目/'))
        .create(recursive: true);
    final output = await Directory.fromUri(root.uri.resolve('成品/')).create();
    Future<File> writePdf(
      String name,
      String content, {
      bool marked = false,
    }) => writeTestPdf(File.fromUri(folder.uri.resolve(name)), [
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 550 778] /Contents 4 0 R '
          '/Resources << /Font << /F 5 0 R >> >> >>',
      '<< /Length ${content.length} >>\nstream\n$content\nendstream',
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
      if (marked) '<< /Title (The lake) /Creator ${pdfText('墨叶 · Rust')} >>',
    ], info: marked ? 6 : null);

    const text = 'BT /F 12 Tf 72 660 Td (The lake) Tj ET';
    final first = await writePdf('A.PDF', text);
    final second = await writePdf('B.pdf', '0 0 40 40 re f');
    final original = await first.readAsBytes();
    await reader.openPaths([folder.parent.path, first.path]);
    expect(reader.queue, hasLength(2));
    expect(reader.page!.sourceText, 'The lake');
    expect(reader.selected!.warnings.join(), contains('PDF 文字层'));
    final fonts = await BookFonts.load();
    await reader.chooseOutput(output);
    await reader.export(fonts, BookFormat.pdf, Rect.zero, all: true);
    final saved = reader.queue.first.outputPath!;
    expect(reader.queue.last.error, contains('OCR'));
    expect(reader.remaining, 1);
    await first.copy(second.path);
    await reader.export(fonts, BookFormat.pdf, Rect.zero, all: true);
    expect(reader.remaining, 0);
    expect(reader.queue.last.warnings.join(), contains('PDF 文字层'));
    expect(reader.queue.first.outputPath, saved);
    expect(await output.list().length, 2);
    final incomplete = await writePdf('仅正文.pdf', text, marked: true);
    await reader.openFile(incomplete.path);
    expect(reader.failed, isTrue);
    expect(reader.selected!.error, contains('原始文档'));
    expect(reader.book, isNull);
    expect(reader.visiblePage, isNull);
    await reader.select(reader.queue.first);
    expect(reader.page!.sourceText, 'The lake');
    expect(await first.readAsBytes(), original);
  });

  test('本版整书 PDF 重开后只换签，去签和混批加签保留原书目、分卷和跨页互注', () async {
    final root = await Directory.systemTemp.createTemp('moye-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    const source = Manuscript(
      title: '《溪橋集》',
      author: '林泉',
      text:
          '# 溪上\n## 春日\n江上微雨[1]。\n[1]舊作晴。\n## 水色\n碧水連天。\n'
          '## 靜夜\n一燈如豆。\n# 橋南\n## 暮景\n薄暮歸舟。\n## 小橋\n溪橋如畫。',
    );
    await reader.openDraft(source);
    await reader.configure(const LayoutOptions(columns: 3, vermilion: true));
    await reader.setSlip(title: '初印小集', author: '舟客');
    final marks = reader.book!.outline.map((m) => (m.level, m.title)).toList();
    final copies = <String, List<int>>{};

    Future<void> printAndReopen({required bool cover, bool all = false}) async {
      final current = reader.selected!;
      await reader.export(fonts, BookFormat.pdf, Rect.zero, all: all);
      expect(reader.failed, isFalse, reason: reader.message);
      final result = current.lastSaved!.result;
      expect((result.pages, result.bodyPages), (cover ? 10 : 9, 5));
      expect(copies, isNot(contains(result.path)));
      copies[result.path] = await File(result.path).readAsBytes();
      await reader.openFile(result.path);
      expect(reader.failed, isFalse, reason: reader.message);
      expect(reader.selected!.isEdition, isTrue);
      await reader.closeEntry(current);
      expect(reader.outline, isEmpty);
      expect(reader.draft, isNull);
      expect(reader.book!.title, source.title);
      expect(reader.book!.author, source.author);
      final edition = reader.edition!;
      expect(edition.hadCover, cover);
      expect((edition.contentsPages, edition.bodyPages), (4, 5));
      expect(edition.outline.map((m) => (m.level, m.title)), marks);
      expect(edition.outline.map((m) => m.index), [0, 0, 1, 1, 2, 3, 3, 4]);
      expect(edition.automaticSlip, (title: '溪橋集', author: '林泉'));
      if (cover) {
        expect(reader.visiblePage!.cover!.slip, edition.automaticSlip);
      }
      if (edition.canRender) {
        await reader.loadOutline(0);
        final front = reader.visiblePage!;
        expect(front.original!.index, cover ? 1 : 0);
        expect(
          front.links.map((l) => (l.part, l.index)),
          containsAll([
            (BookPart.contents, 1),
            (BookPart.body, 0),
            (BookPart.contents, 3),
            (BookPart.body, 3),
          ]),
        );
        for (final index in [0, 1]) {
          await reader.goTo(index);
          final page = reader.page!;
          expect(page.original!.index, (cover ? 5 : 4) + index);
          final note = page.links.singleWhere((l) => l.part == BookPart.body);
          expect(note.index, 1 - index);
        }
      }
    }

    await printAndReopen(cover: true);
    await reader.remove(null);
    expect(reader.failed, isTrue);
    expect(reader.message, contains('仅能调整封面'));
    await reader.setSlip(title: '校印新集', author: '觀水');
    expect(reader.visiblePage!.cover!.slip, (title: '校印新集', author: '觀水'));
    await printAndReopen(cover: true);
    await reader.setStyle(reader.publication.style.withCover(false));
    await printAndReopen(cover: false);

    final bare = reader.selected!;
    final originalLayout = reader.options;
    await reader.openDraft(const Manuscript(title: '同批', text: '待删\n云桥。'));
    final ordinary = reader.selected!;
    await reader.configure(
      const LayoutOptions(columns: 7, traditional: true, omitCopyright: true),
    );
    await reader.view(BookPart.body);
    await reader.remove(0);
    await reader.setStyle(defaultStyle.withColor(CoverScheme.celadon));
    await reader.applyStyleToQueue();
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.select(bare);
    expect(reader.options.toJson(), originalLayout.toJson());
    expect(reader.publication.style.scheme, CoverScheme.celadon);
    await reader.setSlip(title: '重裝小集', author: '汀洲');
    await printAndReopen(cover: true, all: true);
    expect(ordinary.generated, BookFormat.pdf);
    await reader.select(ordinary);
    expect(reader.canUndo, isTrue);
    expect(reader.page!.sourceText, '雲橋。');
    for (final copy in copies.entries) {
      expect(await File(copy.key).readAsBytes(), copy.value);
    }
  });

  test('旧书保版只替换题签，删除选取缓存后仍可另存 PDF，书目和书签不变', () async {
    final root = await Directory.systemTemp.createTemp('moye-edition-');
    addTearDown(() => root.delete(recursive: true));
    final file = await writeTestEdition(
      File.fromUri(root.uri.resolve('旧书.pdf')),
    );
    await reader.openFile(file.path);
    expect(reader.failed, isFalse, reason: reader.message);
    final book = reader.book!;
    final edition = reader.edition!;
    expect(edition.hadCover, isFalse);
    expect(edition.contentsPages, 2);
    expect(reader.progress, (ready: 3, total: 3));
    expect(reader.outline, isEmpty);
    expect(edition.outline.last, (level: 1, title: '卷二', index: 2));
    expect(reader.visiblePage!.cover!.slip, (title: '云集', author: '林泉'));
    expect(reader.page, isNull);
    await file.delete();
    await reader.setSlip(title: '新签', author: '');
    await reader.setStyle(
      defaultStyle.withColor(CoverScheme.gold, custom: 0x34902e),
    );
    final cover = reader.visiblePage!.cover!;
    expect(cover.rgb, 0x34902e);
    expect(cover.slip, (title: '新签', author: ''));
    expect(reader.canUndo || reader.canRestore, isFalse);
    await reader.configure(
      const LayoutOptions(traditional: false, omitCopyright: false),
    );
    expect(reader.message, contains('仅能调整封面'));
    expect(reader.visiblePage!.cover, same(cover));
    expect(reader.copyrightNotice, isNull);
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.pdf, Rect.zero);
    expect(reader.failed, isFalse, reason: reader.message);
    final result = reader.selected!.lastSaved!.result;
    expect(result.pages, 6);
    expect(result.bodyPages, 3);
    final saved = await engine.openFile(result.path, const LayoutOptions());
    expect(saved.edition!.hadCover, isTrue);
    expect(saved.edition!.outline, edition.outline);
    expect(saved.title, '《云集》');
    expect(saved.author, '林泉');
    await engine.close(saved.session);
    await reader.closeEntry(reader.selected!);
    await expectLater(
      engine.progress(book.session),
      throwsA(
        isA<MoyeError>().having((e) => e.code, 'code', 'unknown_session'),
      ),
    );
  });

  test('混合队列只向旧书应用封面；以旧书为准时不改变手稿排版、校改与各书题签', () async {
    final root = await Directory.systemTemp.createTemp('moye-mixed-');
    addTearDown(() => root.delete(recursive: true));
    final file = await writeTestEdition(
      File.fromUri(root.uri.resolve('甲.pdf')),
    );
    final copy = await file.copy(File.fromUri(root.uri.resolve('乙.pdf')).path);
    final original = await file.readAsBytes();
    await reader.openPaths([file.path, copy.path]);
    final first = reader.selected!;
    final unread = reader.queue.last;
    await reader.setSlip(title: '旧书别题', author: null);
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    await reader.export(fonts, BookFormat.pdf, Rect.zero, all: true);
    expect(reader.remaining, 0, reason: reader.message);
    expect(unread.book, isNull);
    expect(unread.isEdition, isTrue);
    final saved = File(first.outputPath!);
    final before = await saved.readAsBytes();
    expect(unread.outputPath, endsWith(' (2).pdf'));

    await reader.openDraft(const Manuscript(title: '新稿', text: '甲\n云桥。'));
    final draft = reader.selected!;
    await reader.setSlip(title: '手稿别题', author: '');
    await reader.view(BookPart.body);
    await reader.remove(0);
    await reader.configure(
      const LayoutOptions(columns: 3, traditional: true, omitCopyright: true),
    );
    await reader.setFace(BodyFace.hei);
    await reader.setPaper(BodyPaper.aged);
    await reader.applyStyleToQueue();
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.remaining, 1);
    expect(first.outputPath, saved.path);
    expect(unread.book, isNull);
    expect(reader.page!.sourceText, '雲橋。');
    await reader.select(first);
    expect(reader.options.columns, 11);
    expect(reader.publication.style.face, BodyFace.kai);
    expect(reader.publication.style.paper, BodyPaper.none);
    expect(reader.visiblePage!.cover!.slip.title, '旧书别题');
    await reader.setStyle(defaultStyle.withColor(CoverScheme.cinnabar));
    await reader.applyStyleToQueue();
    expect(reader.remaining, 3);
    expect(first.lastSaved!.result.path, saved.path);
    expect(unread.publication.style.scheme, CoverScheme.cinnabar);
    expect(unread.publication.title, isNull);
    await reader.select(draft);
    expect(reader.options.columns, 3);
    expect(reader.options.omitCopyright, isTrue);
    expect(reader.page!.face, BodyFace.hei);
    expect(reader.page!.paper, BodyPaper.aged);
    expect(reader.page!.sourceText, '雲橋。');
    expect(reader.publication.title, '手稿别题');
    expect(reader.canUndo, isTrue);
    await reader.export(fonts, BookFormat.pdf, Rect.zero, all: true);
    expect(reader.remaining, 0, reason: reader.message);
    expect(unread.book, isNull);
    expect(first.outputPath, endsWith(' (3).pdf'));
    expect(unread.outputPath, endsWith(' (4).pdf'));
    expect(await saved.readAsBytes(), before);
    expect(await file.readAsBytes(), original);
    expect(await copy.readAsBytes(), original);
  });

  test('混批 EPUB 按书判断图版能力，旧书不覆盖同名文件且不阻断下一份文字稿', () async {
    final root = await Directory.systemTemp.createTemp('moye-image-book-');
    addTearDown(() => root.delete(recursive: true));
    final source = await writeTestEdition(
      File.fromUri(root.uri.resolve('旧书.pdf')),
    );
    await reader.openFile(source.path);
    final entry = reader.selected!;
    final edition = reader.edition!;
    await source.delete();
    await reader.openDraft(const Manuscript(title: '案头', text: '# 夜读\n一灯。'));
    await reader.configure(const LayoutOptions(traditional: false));
    await reader.chooseOutput(root);
    final fonts = await BookFonts.load();
    await reader.export(fonts, BookFormat.epub, Rect.zero, all: true);
    final manuscript = reader.selected!;
    expect(manuscript.generated, BookFormat.epub, reason: reader.message);
    final reopened = await engine.openFile(
      manuscript.outputPath!,
      const LayoutOptions(traditional: false),
    );
    expect(reopened.outline.single.title, '夜读');
    await engine.close(reopened.session);
    await reader.select(entry);
    if (edition.canExportEpub) {
      expect(reader.remaining, 0, reason: entry.error);
      final result = entry.lastSaved!.result;
      expect((result.pages, result.bodyPages), (6, 3));
      final saved = File(result.path);
      final bytes = await saved.readAsBytes();
      expect(bytes.take(4), [80, 75, 3, 4]);
      await reader.export(fonts, BookFormat.epub, Rect.zero);
      expect(entry.outputPath, endsWith(' (2).epub'));
      expect(await saved.readAsBytes(), bytes);
    } else {
      expect(reader.remaining, 1);
      expect(entry.error, Edition.noEpub);
      expect(entry.outputPath, isNull);
      await reader.export(fonts, BookFormat.pdf, Rect.zero);
      expect(entry.generated, BookFormat.pdf, reason: reader.message);
    }
  });

  test('PNG 封面保留自定底色，目录补齐待排页码并沿用正文纸样', () async {
    final root = await Directory.systemTemp.createTemp('moye-pages-');
    addTearDown(() => root.delete(recursive: true));
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    await reader.openDraft(
      Manuscript(title: '兩卷', text: '# 卷一\n${'山水。' * 650}\n# 卷二\n末篇。'),
    );
    await reader.setStyle(
      defaultStyle.withColor(CoverScheme.gold, custom: 0x34902e),
    );
    await reader.exportImage(fonts, PageImage(reader.visiblePage!), Rect.zero);
    final cover = await imagePixels(
      File.fromUri(root.uri.resolve('兩卷 · 封面.png')),
      1,
    );
    expect(cover.getUint32(0), 0x34902eff);
    await reader.view(BookPart.contents);
    await reader.setPaper(BodyPaper.bamboo);
    final pending = reader.visiblePage!;
    expect(pending.part, BookPart.contents);
    final spread = (await reader.readSpread())!;
    expect(spread.right, same(pending));
    expect(spread.left!.part, BookPart.body);
    expect(spread.right.paperImage, same(spread.left!.paperImage));
    final progress = reader.progress;
    expect(pending.pendingLinks, isNotEmpty);
    await reader.exportImage(fonts, PageImage(pending), Rect.zero);
    expect(reader.visiblePage, same(pending));
    expect(reader.progress, progress);
    final first = File.fromUri(root.uri.resolve('兩卷 · 目录第 1 页.png'));
    final bytes = await first.readAsBytes();
    final paper = await imagePixels(first, 1);
    expect(paper.getUint8(0), greaterThan(paper.getUint8(2) + 30));
    await reader.loadOutline(0);
    expect(reader.visiblePage!.pendingLinks, isEmpty);
    final resolved = reader.visiblePage!;
    await reader.exportImage(fonts, PageImage(reader.visiblePage!), Rect.zero);
    final second = File.fromUri(root.uri.resolve('兩卷 · 目录第 1 页 (2).png'));
    expect(listEquals(bytes, await second.readAsBytes()), isTrue);
    expect(listEquals(bytes, await first.readAsBytes()), isTrue);
    await reader.setPaper(BodyPaper.none);
    final white = reader.visiblePage!;
    expect(white.part, BookPart.contents);
    expect(white.paper, BodyPaper.none);
    expect(white.links, resolved.links);
    expect(
      white.decorations.where((g) => g.vermilion).map((g) => g.text),
      resolved.decorations.where((g) => g.vermilion).map((g) => g.text),
    );
    await reader.exportImage(fonts, PageImage(white), Rect.zero);
    final third = File.fromUri(root.uri.resolve('兩卷 · 目录第 1 页 (3).png'));
    expect((await imagePixels(third, 1)).getUint32(0), 0xffffffff);
    expect(reader.remaining, 1);
  });

  test('PNG 多段长图只保存一张，停止、越界及重试均保留正文锚点和整书回执', () async {
    final root = await Directory.systemTemp.createTemp('moye-long-');
    addTearDown(() => root.delete(recursive: true));
    final fonts = await BookFonts.load();
    await reader.openDraft(
      const Manuscript(title: '四時', text: '春。\n夏。\n秋。\n冬。'),
    );
    await reader.configure(const LayoutOptions(columns: 1));
    await reader.setPaper(BodyPaper.bamboo);
    await reader.goTo(1);
    await reader.chooseOutput(root);
    await reader.export(fonts, BookFormat.pdf, Rect.zero);
    final saved = reader.selected!.lastSaved!;
    final page = reader.visiblePage!;
    final progress = reader.progress;
    Future<void> compose(String range) => reader.exportImage(
      fonts,
      PageImage(page, pages: PageRanges.parse(range)),
      Rect.zero,
    );
    final stopped = compose('1-3');
    reader.stop();
    await stopped;
    expect(reader.messageKind, MessageKind.neutral);
    expect(reader.message, contains('已停止'));
    await compose('2,5');
    expect(reader.message, contains('超出范围'));
    expect(await root.list().length, 1);
    await compose('3,1,3');
    expect(reader.failed, isFalse, reason: reader.message);
    final files = await root
        .list()
        .where((f) => f.path.endsWith('.png'))
        .toList();
    final composite = await imagePixels(files.single as File, 2);
    expect(composite.getUint8(0), greaterThan(composite.getUint8(2) + 30));
    expect(composite.getUint32(0), composite.getUint32(1100 * 1556 * 4));
    expect(reader.visiblePage, same(page));
    expect(reader.progress, progress);
    expect(reader.selected!.lastSaved, saved);
    expect(reader.remaining, 0);
    for (final (position, index) in [0, 2].indexed) {
      await reader.goTo(index);
      await reader.exportImage(
        fonts,
        PageImage(reader.visiblePage!),
        Rect.zero,
      );
      final one = await imagePixels(
        File.fromUri(root.uri.resolve('四時 · 正文第 ${index + 1} 页.png')),
        1,
      );
      final offset = position * one.lengthInBytes;
      expect(
        listEquals(
          Uint8List.sublistView(composite, offset, offset + one.lengthInBytes),
          Uint8List.sublistView(one),
        ),
        isTrue,
        reason: '长图第 ${position + 1} 段应是正文第 ${index + 1} 页',
      );
    }
  });

  test('保版单页直接保存原件图，长图不加框或重画版心', () async {
    final root = await Directory.systemTemp.createTemp('moye-original-png-');
    addTearDown(() => root.delete(recursive: true));
    final file = await writeTestEdition(
      File.fromUri(root.uri.resolve('旧书.pdf')),
    );
    await reader.openFile(file.path);
    await file.delete();
    await reader.chooseOutput(root);
    final fonts = await BookFonts.load();
    final image = PageImage(
      reader.visiblePage!,
      pages: PageRanges.parse('3,1'),
    );
    await reader.exportImage(fonts, image, Rect.zero);
    if (!reader.edition!.canRender) {
      expect(reader.message, Edition.noPreview);
      expect(await root.list().isEmpty, isTrue);
      return;
    }
    final composite = await imagePixels((await root.list().single) as File, 2);
    final first = composite.getUint32(0);
    final last = composite.getUint32(composite.lengthInBytes - 4);
    expect(first, greaterThan(last));
    for (var i = 0; i < composite.lengthInBytes; i += 4) {
      if (composite.getUint32(i) !=
          (i < composite.lengthInBytes ~/ 2 ? first : last)) {
        fail('保版长图中有额外叠画或缺失的像素：${i ~/ 4}');
      }
    }
    await reader.goTo(2);
    final original = reader.visiblePage!;
    await reader.exportImage(fonts, PageImage(original), Rect.zero);
    final single = await root.list().firstWhere(
      (f) => f.path.endsWith('第 3 页.png'),
    );
    expect(
      listEquals(await (single as File).readAsBytes(), original.original!.png),
      isTrue,
    );
  });

  test('HTML 翻页书按原页渲染能力混批，保留同名成品、历史和格式偏好', () async {
    final root = await Directory.systemTemp.createTemp('moye-html-');
    addTearDown(() => root.delete(recursive: true));
    final prefs = File.fromUri(root.uri.resolve('prefs.json'));
    await reader.initialize(preferencesFile: prefs);
    final source = await writeTestEdition(
      File.fromUri(root.uri.resolve('旧书.pdf')),
    );
    await reader.openFile(source.path);
    final original = reader.selected!;
    final canRender = reader.edition!.canRender;
    await source.delete();
    await reader.openDraft(const Manuscript(title: '夜雨', text: '# 小記\n簷下。'));
    final text = reader.selected!;
    final fonts = await BookFonts.load();
    await reader.chooseOutput(root);
    await reader.export(fonts, BookFormat.html, Rect.zero, all: true);
    expect(original.error, canRender ? isNull : Edition.noHtml);
    expect(original.generated, canRender ? BookFormat.html : isNull);
    if (canRender) expect(original.lastSaved!.result.pages, 6);
    expect(text.generated, BookFormat.html, reason: text.error);
    final first = File(text.outputPath!);
    final html = await first.readAsString();
    expect(html, contains('<script'));
    expect(reader.remaining, canRender ? 0 : 1);
    await reader.export(fonts, BookFormat.html, Rect.zero);
    expect(text.outputPath, endsWith(' (2).html'));
    expect(await first.readAsString(), html);
    expect((await Preferences.read(prefs)).format, BookFormat.html);
    reader.setFormat(BookFormat.pdf);
    expect(text.lastSaved!.format, BookFormat.html);
    expect(text.generated, isNull);
    expect(reader.remaining, 2);
    await reader.shutdown();
    expect((await Preferences.read(prefs)).format, BookFormat.pdf);
  });

  test('递归导入 MOBI7 和 KF8，保留异名稿；不收 KFX，受限稿不破坏原会话', () async {
    final root = await Directory.systemTemp.createTemp('moye-kindle-');
    addTearDown(() => root.delete(recursive: true));
    // A two-record Palm database: MOBI header and one uncompressed chapter.
    Future<void> write(
      String path,
      int version, {
      bool restricted = false,
    }) async {
      final html = utf8.encode(
        '<html><body><h1>山行</h1><p>清泉。</p></body></html>',
      );
      const header = 96;
      final length = version == 8 ? 264 : 232;
      final text = header + 16 + length;
      final data = ByteData(text + html.length)
        ..setUint16(76, 2)
        ..setUint32(78, header)
        ..setUint32(86, text)
        ..setUint16(header, 1)
        ..setUint32(header + 4, html.length)
        ..setUint16(header + 8, 1)
        ..setUint16(header + 10, 4096)
        ..setUint16(header + 12, restricted ? 1 : 0)
        ..setUint32(header + 20, length)
        ..setUint32(header + 24, 2)
        ..setUint32(header + 28, 65001)
        ..setUint32(header + 36, version);
      final bytes = data.buffer.asUint8List()
        ..setAll(60, ascii.encode('BOOKMOBI'))
        ..setAll(header + 16, ascii.encode('MOBI'))
        ..setAll(text, html);
      final file = await File.fromUri(root.uri.resolve(path))
          .create(recursive: true);
      await file.writeAsBytes(bytes);
    }

    await write('A.MOBI', 6);
    await write('子目/B.azw', 6, restricted: true);
    await write('子目/C.Azw3', 8);
    await File.fromUri(root.uri.resolve('D.kfx')).create();
    await reader.openPaths([root.path]);
    expect(reader.queue.map((item) => item.name), [
      'A.MOBI',
      'B.azw',
      'C.Azw3',
    ]);
    expect(reader.page!.sourceText, '山行\n清泉。');
    final original = reader.page;
    await reader.select(reader.queue[1]);
    expect(reader.message, contains('DRM'));
    expect(reader.page, isNull);
    await reader.select(reader.queue.last);
    expect(reader.outline.single.title, '山行');
    expect(reader.page!.sourceText, original!.sourceText);
    await reader.select(reader.queue.first);
    expect(reader.page, same(original));
  });

  test('文件夹导入不展开应用包和文档包，保留带点的普通目录与真正的电子书文件', () async {
    final root = await Directory.systemTemp.createTemp('moye-packages-');
    addTearDown(() => root.delete(recursive: true));
    for (final name in [
      '工具.aPP/Contents/Resources/许可.txt',
      '系统/扩展.bundle/说明.txt',
      '图库.photoslibrary/缓存/临时.txt',
      '稿本.pages/目录.txt',
      '解压.epub/说明.txt',
      '稿本.第二版/一.txt',
      '稿本.第二版/乙.epub',
    ]) {
      final file = await File.fromUri(root.uri.resolve(name))
          .create(recursive: true);
      await file.writeAsString('正文');
    }
    await reader.openPaths([root.path, '${root.path}/工具.aPP']);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.queue.map((e) => e.name), ['一.txt', '乙.epub']);
  });

  test('扫描中关闭会等扫描收尾，保留队列与成品，未完成的扫描不入队', () async {
    final root = await Directory.systemTemp.createTemp('moye-scan-');
    addTearDown(() => root.delete(recursive: true));
    final input = await Directory.fromUri(root.uri.resolve('新稿/')).create();
    await File.fromUri(input.uri.resolve('乙.txt')).writeAsString('新文');
    await reader.openDraft(const Manuscript(title: '甲', text: '原文'));
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.pdf, Rect.zero);
    final original = reader.selected!;
    final saved = File(original.outputPath!);
    final bytes = await saved.readAsBytes();
    expect(reader.deferClose(), isFalse);

    final scan = reader.openPaths([input.path]);
    expect(reader.scanning, isTrue);
    expect(reader.deferClose(), isTrue);
    expect(reader.deferClose(), isTrue);
    expect(reader.stopping, isFalse);
    await scan;
    expect(reader.scanning, isFalse);
    expect(reader.message, contains('再次关闭'));
    expect(reader.failed, isFalse);
    expect(reader.queue.single, same(original));
    expect(original.outputPath, saved.path);
    expect(await saved.readAsBytes(), bytes);
    expect(reader.deferClose(), isFalse);

    final missing = reader.openPaths(['${root.path}/不存在']);
    expect(reader.deferClose(), isTrue);
    await missing;
    expect(reader.failed, isTrue);
    expect(reader.message, contains('不存在'));
    expect(reader.message, contains('再次关闭'));
    expect(reader.deferClose(), isFalse);
    await reader.openPaths([input.path]);
    expect(reader.queue.last.name, '乙.txt');
    expect(reader.remaining, 1);
  });

  test('长稿在途停止不计失败或完成，保留校改，同会话可重试', () async {
    final root = await Directory.systemTemp.createTemp('moye-stop-');
    addTearDown(() => root.delete(recursive: true));
    final source = File.fromUri(root.uri.resolve('長卷.txt'));
    final output = await Directory.fromUri(root.uri.resolve('成品/')).create();
    final text = '校樣\n${'春日行舟，溪山如畫。' * 8000}';
    await source.writeAsString(text);
    await reader.openFile(source.path);
    await reader.configure(const LayoutOptions(columns: 1));
    await reader.view(BookPart.body);
    await reader.remove(0);
    expect(reader.canUndo, isTrue, reason: reader.message);
    final edited = reader.page;
    final id = reader.book!.session;
    await reader.chooseOutput(output);
    final fonts = await BookFonts.load();
    String? status;
    void stop() {
      final p = reader.exportProgress;
      if (p == null || reader.stopping) return;
      status = reader.activity;
      reader.stop();
      reader.stop();
    }

    reader.addListener(stop);
    await reader.export(fonts, BookFormat.epub, Rect.zero);
    reader.removeListener(stop);
    expect(status, matches(r'1/1 · .+ · 已写 \d+ 页'), reason: reader.message);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.message, contains('成功 0 份，失败 0 份，待处理 1 份'));
    expect(reader.selected!.error, isNull);
    expect(reader.remaining, 1);
    expect(reader.exportProgress, isNull);
    expect(await output.list().isEmpty, isTrue);
    expect(reader.page, same(edited));
    expect(reader.canUndo, isTrue);
    await reader.configure(const LayoutOptions(columns: 16, fontSize: 12));
    await reader.export(fonts, BookFormat.epub, Rect.zero, all: true);
    expect(reader.book!.session, id);
    expect(reader.remaining, 0, reason: reader.message);
    expect(reader.selected!.lastSaved!.result.pages, greaterThan(3));
    expect(await output.list().length, 1);
    await reader.undo();
    expect(reader.page!.sourceText, contains('校樣'));
    expect(await source.readAsString(), text);
  });

  test('启动回包前关窗，已保存的书照常收取一次，不再启动下一稿', () async {
    final root = await Directory.systemTemp.createTemp('moye-late-');
    addTearDown(() => root.delete(recursive: true));
    final gate = _HeldStart(engine);
    final delayed = Reader(gate);
    addTearDown(delayed.dispose);
    await delayed.openDraft(const Manuscript(title: '春', text: '江山。'));
    final id = delayed.book!.session;
    await delayed.openDraft(const Manuscript(title: '秋', text: '山月。'));
    await delayed.chooseOutput(root);
    final fonts = await BookFonts.load();
    final batch = delayed.export(fonts, BookFormat.epub, Rect.zero, all: true);
    final attempt = await gate.started.future;
    try {
      expect(delayed.deferClose(), isTrue);
      expect(delayed.deferClose(), isTrue);
      await delayed.export(fonts, BookFormat.epub, Rect.zero, all: true);
      for (var i = 0; i < 500 && !await attempt.file.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await attempt.file.exists(), isTrue);
      expect(await attempt.work.exists(), isTrue);
      expect(delayed.remaining, 2);
      await expectLater(
        engine.progress(id),
        throwsA(isA<MoyeError>().having((e) => e.code, 'code', 'export_busy')),
      );
    } finally {
      gate.release.complete();
    }
    await batch;
    expect(gate.accepted, [false]);
    expect(gate.terminals, ['saved']);
    expect(delayed.message, contains('再次关闭'));
    expect(delayed.message, contains('成功 1 份，失败 0 份，待处理 1 份'));
    expect(delayed.queue.first.outputPath, attempt.file.path);
    expect(delayed.queue.last.generated, isNull);
    expect(delayed.deferClose(), isFalse);
    expect(await root.list().length, 1);
    expect(await attempt.work.exists(), isFalse);
    await expectLater(
      engine.pollExport(id, attempt.job),
      throwsA(isA<MoyeError>().having((e) => e.code, 'code', 'unknown_export')),
    );
  });

  test('直接退出也先收取在途任务，再释放字库和关闭引擎', () async {
    final root = await Directory.systemTemp.createTemp('moye-detach-');
    addTearDown(() => root.delete(recursive: true));
    final gate = _HeldStart(engine);
    final delayed = Reader(gate);
    addTearDown(delayed.dispose);
    await delayed.openDraft(const Manuscript(title: '長夜', text: '燈火。'));
    await delayed.chooseOutput(root);
    final batch = delayed.export(
      await BookFonts.load(),
      BookFormat.pdf,
      Rect.zero,
    );
    final attempt = await gate.started.future;
    final closing = delayed.shutdown();
    try {
      expect(await attempt.work.exists(), isTrue);
      await expectLater(
        engine.progress(delayed.book!.session),
        throwsA(isA<MoyeError>().having((e) => e.code, 'code', 'export_busy')),
      );
    } finally {
      gate.release.complete();
    }
    await Future.wait([batch, closing]);
    expect(gate.accepted, hasLength(1));
    expect(gate.terminals, [
      await attempt.file.exists() ? 'saved' : 'cancelled',
    ]);
    expect(await attempt.work.exists(), isFalse);
  });

  test('批处理按队列停续、跳过已完成项、就地修复坏稿重试并保护同名与旧批次', () async {
    final root = await Directory.systemTemp.createTemp('moye-batch-');
    addTearDown(() => root.delete(recursive: true));
    final output = await Directory.fromUri(root.uri.resolve('成品/')).create();
    final fonts = await BookFonts.load();
    const text = '# 甲\n校樣一\n校樣二\n# 卷二\n正文';
    final files = <File>[];
    for (final name in ['同名.txt', '另册/同名.txt', '故卷.txt', '坏稿.txt']) {
      final file = await File.fromUri(root.uri.resolve(name))
          .create(recursive: true);
      files.add(await file.writeAsString(text));
    }
    await files.last.writeAsBytes([0xff, 0xff]);
    await reader.chooseOutput(output);
    await reader.openPaths(files.map((e) => e.path).toList());
    final jobs = reader.queue.toList();
    expect(jobs.skip(1).every((e) => e.book == null), isTrue);
    await reader.select(jobs[2]);
    await reader.view(BookPart.body);
    await reader.remove(1);
    await reader.goTo(1);
    final edited = reader.page;
    final session = reader.book!.session;
    final order = <QueueEntry>[];
    void track() {
      final item = reader.running;
      if (item != null && order.lastOrNull != item) order.add(item);
    }

    void stop() {
      if (reader.running == jobs[1] && !reader.stopping) {
        expect(reader.deferClose(), isTrue);
      }
    }

    Future<void> generate() async {
      order.clear();
      await reader.export(fonts, reader.format, Rect.zero, all: true);
    }

    reader.addListener(track);
    reader.addListener(stop);
    await generate();
    reader.removeListener(stop);
    expect(order, jobs.take(2));
    expect(reader.remaining, 3);
    expect(reader.message, contains('再次关闭'));
    expect(reader.message, contains('成功 1 份，失败 0 份，待处理 3 份'));
    final first = File(jobs.first.outputPath!);
    final bytes = await first.readAsBytes();
    expect(await output.list().length, 1);
    await generate();
    expect(order, jobs.skip(1));
    expect(reader.failed, isTrue);
    expect(reader.message, contains('成功 2 份，失败 1 份'));
    expect(jobs[1].outputPath, endsWith(' (2).pdf'));
    expect(jobs[1].book, isNull);
    expect(jobs.last.error, isNotEmpty);
    expect(await output.list().length, 3);
    await reader.select(jobs.last);
    expect(reader.page, isNull);
    expect(reader.message, jobs.last.error);
    await generate();
    expect(order, [jobs.last]);
    expect(reader.remaining, 1);
    expect(await output.list().length, 3);
    await files.last.writeAsString('# 修复\n新文');
    await generate();
    expect(order, [jobs.last]);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.sourceText, contains('新文'));
    expect(reader.remaining, 0);
    expect(await output.list().length, 4);
    await generate();
    expect(order, jobs);
    expect(await output.list().length, 8);
    expect(await first.readAsBytes(), bytes);
    await reader.select(jobs[2]);
    expect(reader.page, same(edited));
    expect(reader.book!.session, session);
    expect(reader.canUndo, isTrue);
    final saved = jobs[2].outputPath;
    reader.setFormat(BookFormat.epub);
    expect(reader.remaining, 4);
    expect(jobs[2].outputPath, isNull);
    expect(jobs[2].lastSaved!.result.path, saved);
    await reader.export(fonts, reader.format, Rect.zero);
    expect(reader.remaining, 3);
    final epub = File(jobs[2].outputPath!);
    final copy = await engine.openFile(epub.path, reader.options);
    expect((await engine.page(copy.session, 0)).page!.sourceText, '甲\n校樣二');
    await engine.close(copy.session);
    await reader.chooseOutput(output);
    expect(reader.remaining, 3);
    await reader.chooseOutput(root);
    expect(reader.remaining, 4);
    expect(reader.canUndo, isTrue);
    await reader.undo();
    expect(reader.page!.index, 1);
    await reader.resetToExample();
    expect(reader.queue, isEmpty);
    expect(await output.list().length, 9);
    expect(await files[2].readAsString(), text);
  });

  test('按原文 UTF-8 范围选栏移除与撤销，不拆分生僻字或夹注', () async {
    const original = Manuscript(title: '小記', text: '#\t 一\r\n\r\n甲𠀀【注】乙\n丙丁');
    await reader.openDraft(original);
    await reader.view(BookPart.body);
    final column = reader.page!.glyphs
        .firstWhere((g) => g.source.block == 1)
        .column;
    await reader.remove(column);
    expect(reader.draft!.text, '#\t 一\r\n\r\n丙丁');
    expect(reader.page!.sourceText, '一\n丙丁');
    expect(reader.book!.outline.single.title, '一');
    await reader.undo();
    expect(reader.draft, same(original));
    expect(reader.page!.sourceText, '一\n甲𠀀【注】乙\n丙丁');
    expect(reader.canUndo, isFalse);
  });

  test('手编跨页反选和离散删页均以原版为准，撤销一批后仍能恢复最初全文', () async {
    const original = Manuscript(
      title: '校稿',
      text:
          '#\t 序\r\n\r\n甲𠀀【舊注】。\r\n乙\r\n丙\r\n丁\r\n戊\r\n己\r\n庚\r\n辛\r\n壬\r\n癸',
    );
    await reader.openDraft(original);
    await reader.configure(
      const LayoutOptions(columns: 2, vermilion: true, smart: false),
    );
    final id = reader.book!.session;
    await reader.goTo(1);
    await reader.removeColumns(
      ColumnRange((index: 1, column: 1), (index: 0, column: 1)),
    );
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.draft!.text, '#\t 序\r\n\r\n丁\r\n戊\r\n己\r\n庚\r\n辛\r\n壬\r\n癸');
    expect(reader.page!.sourceText, '戊\n己');
    final edited = reader.draft;
    await reader.removePages(PageRanges.parse('3，1, 3'));
    expect(reader.draft!.text, '\r\n戊\r\n己\r\n壬\r\n癸');
    expect(reader.page!.sourceText, '壬\n癸');
    expect(reader.book!.outline, isEmpty);
    await reader.undo();
    expect(reader.draft, same(edited));
    expect(reader.canRestore, isTrue);
    expect(reader.canUndo, isFalse);
    await reader.configure(const LayoutOptions(columns: 5));
    await reader.restore();
    expect(reader.book!.session, id);
    expect(reader.draft, same(original));
    expect(reader.page!.sourceText, '序\n甲𠀀【舊注】。\n乙\n丙\n丁');
    expect(reader.canRestore || reader.canUndo, isFalse);
  });

  test('同段多处校改保留未删除的 UTF-8 字节及手编段落类型', () async {
    final draft = Manuscript(title: '长段', text: '${'甲𠀀【注】丁' * 95}\n末段');
    await reader.openDraft(draft);
    await reader.configure(const LayoutOptions(columns: 1, smart: false));
    final kept = StringBuffer();
    for (var i = 0; ; i++) {
      await reader.goTo(i);
      if (![0, 2, 4, 5, 6, 7].contains(i)) {
        for (final g in reader.page!.glyphs.where((g) => g.source.block == 0)) {
          kept.write(g.text);
        }
      }
      if (reader.progress.total == i + 1) break;
    }
    await reader.removePages(PageRanges.parse('1,3,5-8'));
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.draft!.text, '$kept\n末段');
    await reader.undo();
    expect(reader.draft, same(draft));
  });

  test('导入稿一次删页取并集，空栏、越界和删空不影响先前结果、撤销或原件', () async {
    final root = await Directory.systemTemp.createTemp('moye-pages-');
    addTearDown(() => root.delete(recursive: true));
    final source = File.fromUri(root.uri.resolve('頁選.txt'));
    const text = '甲\n乙\n丙\n丁\n戊\n己\n庚\n辛\n壬';
    await source.writeAsString(text);
    await reader.openFile(source.path);
    await reader.configure(const LayoutOptions(columns: 1, smart: false));
    await reader.view(BookPart.body);
    final session = reader.book!.session;
    final pages = PageRanges.parse('7-8，5-7,1, 3, 3');
    expect(pages.label, '1, 3, 5-8');
    expect(pages.count, 6);
    await reader.removePages(pages);
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.configure(const LayoutOptions(columns: 4));
    expect(reader.page!.sourceText, '乙\n丁\n壬');
    await reader.chooseOutput(root);
    await reader.export(await BookFonts.load(), BookFormat.epub, Rect.zero);
    final saved = reader.selected!.outputPath!;
    final page = reader.page;
    for (final invalid in [
      () => reader.removePages(PageRanges.parse('1,3')),
      () => reader.removePages(PageRanges.parse('1')),
      () => reader.removeColumns(
        ColumnRange((index: 0, column: 1), (index: 0, column: 3)),
      ),
    ]) {
      await invalid();
      expect(reader.failed, isTrue);
      expect(reader.page, same(page));
      expect(reader.canRestore && reader.canUndo, isTrue);
      expect(reader.selected!.outputPath, saved);
    }
    await reader.removeColumns(
      ColumnRange((index: 0, column: 1), (index: 0, column: 1)),
    );
    expect(reader.page!.sourceText, '乙\n壬');
    expect(reader.selected!.outputPath, isNull);
    expect(reader.selected!.lastSaved!.result.path, saved);
    await reader.undo();
    expect(reader.page!.sourceText, '乙\n丁\n壬');
    expect(reader.canRestore, isTrue);
    expect(reader.canUndo, isFalse);
    await reader.restore();
    expect(reader.book!.session, session);
    expect(reader.page!.sourceText, '甲\n乙\n丙\n丁');
    expect(reader.canRestore || reader.canUndo, isFalse);
    final output = await engine.openFile(saved, reader.options);
    expect((await engine.page(output.session, 0)).page!.sourceText, '乙\n丁\n壬');
    await engine.close(output.session);
    expect(await source.readAsString(), text);
  });

  test('正文页码输入拒绝空、零、逆序、非数字和越界，避免误删', () {
    for (final input in [
      '',
      '0',
      '1,,3',
      '3-2',
      '1--2',
      '0x2',
      '3,',
      '4-9',
      '1-1000001',
    ]) {
      expect(
        () => PageRanges.parse(input, total: 8),
        throwsFormatException,
        reason: input,
      );
    }
  });

  test('导入稿删末页后退到新末页，失败不改会话，重排后撤销并恢复目录', () async {
    final folder = await Directory.systemTemp.createTemp('moye-reader-');
    addTearDown(() => folder.delete(recursive: true));
    final file = File.fromUri(folder.uri.resolve('長卷.txt'));
    const original = '# 序\n甲𠀀【舊注】乙。\n# 卷末';
    await file.writeAsString(original);
    await reader.openFile(file.path);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.draft, isNull);
    final session = reader.book!.session;
    await reader.configure(const LayoutOptions(columns: 1));
    await reader.jump(reader.book!.outline.last);
    final last = reader.page!;
    expect(last.sourceText, '卷末');
    await reader.loadOutline(2);
    expect(reader.outlinePreview!.page.sourceText, '卷末');
    expect(reader.page, same(last));
    await reader.view(BookPart.body);
    final deletion = reader.remove(null);
    expect(reader.busy, isTrue);
    expect(reader.canUndo, isFalse);
    expect(reader.page, same(last));
    await deletion;
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.book!.session, session);
    expect(reader.book!.outline.single.title, '序');
    expect(reader.outlinePreview, isNull);
    expect(reader.page!.index, last.index - 1);
    expect(reader.progress.total, last.index);
    expect(reader.page!.sourceText, '甲𠀀【舊注】乙。');
    expect(reader.canUndo, isTrue);

    await reader.configure(const LayoutOptions(columns: 6, vermilion: true));
    await reader.loadOutline();
    expect(reader.outlinePreview!.page.sourceText, isNot(contains('卷末')));
    await reader.view(BookPart.body);
    final combined = reader.page!;
    expect(combined.sourceText, '序\n甲𠀀【舊注】乙。');
    await reader.remove(null);
    expect(reader.failed, isTrue);
    expect(reader.message, contains('不能删除全部正文'));
    expect(reader.page, same(combined));
    expect(reader.canUndo, isTrue);
    await reader.undo();
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.book!.session, session);
    expect(reader.draft, isNull);
    expect(reader.canUndo, isFalse);
    expect(reader.page!.sourceText, combined.sourceText);
    expect(reader.options.columns, 6);
    expect(reader.book!.outline.last.title, '卷末');
    expect(reader.outlinePreview, isNull);
    await reader.loadOutline();
    expect(reader.outlinePreview!.page.sourceText, contains('卷末'));
    await reader.jump(reader.book!.outline.last);
    expect(reader.page!.index, 1);
    expect(reader.page!.sourceText, last.sourceText);
    expect(await file.readAsString(), original);
  });
}
