import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/engine.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/panels.dart';
import 'package:moye/src/preferences.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/sheet.dart';
import 'package:moye/src/template_dialog.dart';
import 'package:moye/src/templates.dart';

import 'native.dart';

class _HeldPreview extends Fake implements Engine {
  _HeldPreview(this.native);

  final Engine native;
  final first = Completer<void>();
  final last = Completer<void>();
  final opened = <int>[];
  final closed = <int>[];

  @override
  Future<OpenBook> open(Manuscript draft, LayoutOptions options) async {
    expect(draft, same(example));
    final book = await native.open(draft, options);
    opened.add(book.session);
    return book;
  }

  @override
  Future<PageResult> page(
    int session,
    int index, {
    BookPart part = BookPart.body,
    BookOptions book = const BookOptions(),
    bool deferTargets = true,
  }) async {
    if (opened.length == 1) await first.future;
    if (opened.length == 2) throw const MoyeError('page', '测试读取失败');
    if (opened.length == 4) await last.future;
    return native.page(session, index, book: book);
  }

  @override
  Future<void> close(int session) async {
    await native.close(session);
    closed.add(session);
  }

  @override
  Future<void> shutdown() => native.shutdown();
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  final elapsed = Stopwatch()..start();
  while (!done()) {
    if (elapsed.elapsed > const Duration(seconds: 10)) fail('试排超时');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _sample(String name) =>
    find.descendant(of: find.byType(TemplateStrip), matching: find.text(name));

Future<SheetPainter> _proof(WidgetTester tester) async {
  await _until(tester, () => find.text('正在试排…').evaluate().isEmpty);
  final paint = find.descendant(
    of: find.byType(PreviewPaper),
    matching: find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is SheetPainter,
    ),
  );
  return tester.widget<CustomPaint>(paint).painter! as SheetPainter;
}

Widget _panel(Reader reader, BookFonts fonts) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: LayoutPanel(
        reader: reader,
        fonts: fonts,
        onChange: reader.configure,
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('自存白文组合保留补字和专名，成书可保版，线装独立写出', () async {
    final root = await Directory.systemTemp.createTemp('moye-combined-');
    addTearDown(() => root.delete(recursive: true));
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    final fonts = await BookFonts.load();
    await reader.openDraft(
      const Manuscript(title: '試校', text: '# 江行\n王維過山﨑。'),
      preserveCharacters: true,
    );
    await reader.setSupplement(true);
    await reader.view(BookPart.body);
    await reader.setName((
      start: (block: 1, byte: 0),
      end: (block: 1, byte: 6),
    ), true);
    await reader.applyTemplate(
      const BodyTemplate(
        LayoutOptions(
          punctuation: Punctuation.plain,
          topMargin: 90,
          titleWave: true,
        ),
        BodyFace.kai,
        BodyPaper.xuan,
      ),
    );
    expect(reader.failed, isFalse, reason: reader.message);
    final page = reader.page!;
    expect(
      page.glyphs.where((g) => g.nameLine).map((g) => g.text).join(),
      '王維',
    );
    expect(page.glyphs.where((g) => g.wave).map((g) => g.text).join(), '江行');
    expect(page.glyphs.last.hidden, isTrue);
    final variant = page.glyphs.singleWhere((g) => g.text == '﨑');
    expect(fonts.familyFor(page, variant), BodyFace.ming.family);
    expect(reader.options.traditional, isFalse);
    await reader.chooseOutput(root);
    await reader.export(fonts, BookFormat.pdf, Rect.zero);
    expect(reader.failed, isFalse, reason: reader.message);
    final book = reader.selected!.lastSaved!.result;
    expect(book.warnings.join(), contains('按原码点补排 1 种汉字：﨑'));
    await reader.exportThreadBound(
      fonts,
      const PrintBinding(paper: PrintPaper.a4, colophon: false),
      Rect.zero,
    );
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.message, contains('按原码点补排 1 种汉字：﨑'));
    expect(reader.selected!.lastSaved!.result.path, book.path);
    await reader.openFile(book.path);
    expect(reader.edition, isNotNull, reason: reader.message);
    await reader.exportThreadBound(
      fonts,
      const PrintBinding(paper: PrintPaper.a4, colophon: false),
      Rect.zero,
    );
    expect(reader.failed, isTrue);
    expect(reader.message, contains('墨叶成书'));
  });

  test('旧偏好、保存的自定义版式与恢复默认分别生效，换稿不带入文字处理或题签', () async {
    final root = await Directory.systemTemp.createTemp('moye-template-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File.fromUri(root.uri.resolve('settings.json'))
        .writeAsString(
          '{"layout":{"columns":10,"font_size":28.5,"punctuation":"original",'
          '"traditional":false},"face":"iansui","paper":"hemp"}',
        );
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.dispose);
    await reader.initialize(preferencesFile: file);
    expect(reader.options.topMargin, 65);
    expect(reader.options.columns, 10);
    expect(reader.options.punctuation, Punctuation.original);
    final style = reader.publication.style;
    final saved = BodyTemplate(reader.options, style.face, style.paper);
    reader.saveTemplates({'小楷': saved});
    await reader.applyTemplate(bodyTemplates['明刻密行']!);
    expect(reader.options.traditional, isFalse);
    expect(reader.page!.face, BodyFace.ming);
    await reader.resetStyle();
    expect(reader.options.toJson(), const LayoutOptions().toJson());
    await reader.shutdown();

    final prefs = await Preferences.read(file);
    expect(prefs.layout.toJson(), const LayoutOptions().toJson());
    final other = Reader(await startNativeEngine());
    addTearDown(() async {
      await other.shutdown();
      other.dispose();
    });
    await other.initialize(preferencesFile: file);
    await other.openDraft(const Manuscript(title: '自題', text: '# 乙\n新稿，另排。'));
    await other.setSlip(title: '保留題簽', author: '');
    await other.applyTemplate(other.templates['小楷']!);
    expect(other.failed, isFalse, reason: other.message);
    expect(other.options.traditional, isTrue);
    expect(other.options.columns, 10);
    expect(other.page!.face, BodyFace.wenkai);
    expect(other.page!.paper, BodyPaper.sajin);
    expect(other.publication.title, '保留題簽');
    expect(other.part, BookPart.body);
  });

  test('每栏字数与 Rust 实排满栏一致，天头地脚同时改变选栏边界', () async {
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    final fonts = await BookFonts.load();
    for (final template in bodyTemplates.values) {
      final layout = template.layout;
      final options = layout.fitCells(layout.fullCells + 1)!;
      final opened = await engine.open(
        Manuscript(title: '試排', text: '風' * 100),
        options,
      );
      final page = (await engine.page(opened.session, 0)).page!;
      final full = page.glyphs.where((g) => g.column == 1);
      expect(full.length, layout.fullCells + 1);
      expect(full.first.y, options.topMargin);
      final painter = SheetPainter(page, options, fonts);
      expect(painter.columnBox(1).top, options.topMargin - 9);
      expect(painter.columnBox(1).bottom, 778 - options.bottomMargin + 9);
      await engine.close(opened.session);
    }
  });

  testWidgets('四版试排只取示例首叶，恢复和关闭不改变当前稿，应用与样页一致', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 810);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.openDraft(Manuscript(title: '甲本', text: '樓外青山。' * 160));
      await reader.configure(
        const LayoutOptions(
          topMargin: 80,
          traditional: false,
          omitCopyright: false,
        ),
      );
      await reader.setStyle(defaultStyle.withColor(CoverScheme.indigo));
      await reader.setSlip(title: '手填題簽', author: '甲');
      await reader.setSupplement(true);
      reader.setFormat(BookFormat.epub);
      await reader.goTo(1);
    });
    addTearDown(reader.dispose);
    final original = reader.page!;
    final entry = reader.selected;
    final book = reader.publication;
    final layout = reader.options;
    expect(original.index, 1);
    await tester.pumpWidget(_panel(reader, fonts));
    Finder inDialog(String text) => find.descendant(
      of: find.byType(TemplateDialog),
      matching: find.text(text),
    );
    Future<void> tap(String text) => _tap(tester, inDialog(text));
    await _tap(tester, find.text('古籍版式模板…'));
    for (final item in templateSamples.entries) {
      await _tap(tester, _sample(item.key));
      final proof = await _proof(tester);
      expect(proof.page.sourceText, contains('江南小記'));
      expect(proof.page.index, 0);
      expect(proof.page.face, item.value.face);
      expect(proof.page.paper, item.value.paper);
      expect(proof.options.toJson(), item.value.applyTo(layout).toJson());
      expect(proof.page.supplement, isTrue);
      expect(reader.page, same(original));
    }
    await tap('当前版式');
    expect((await _proof(tester)).options.toJson(), layout.toJson());
    await _tap(tester, find.byTooltip('增大正文天头'));
    await tap('关闭');
    expect(reader.page, same(original));
    expect(reader.selected, same(entry));
    expect(reader.publication, same(book));
    expect(reader.options, same(layout));

    await _tap(tester, find.text('古籍版式模板…'));
    await _tap(tester, _sample('明刻密行'));
    await tap('白文');
    final plain = await _proof(tester);
    final dense = bodyTemplates['明刻密行']!.applyTo(layout);
    expect(
      plain.options.toJson(),
      dense.copyWith(punctuation: Punctuation.plain).toJson(),
    );
    expect(plain.page.glyphs.firstWhere((g) => g.text == '，').hidden, isTrue);
    expect(inDialog('自定义'), findsOneWidget);
    await tap('单线');
    await tap('鱼尾');
    await tap('篇题波浪线');
    await _tap(tester, find.byTooltip('减小正文地脚'));
    await _tap(tester, find.byTooltip('减小正文地脚'));
    await _tap(tester, find.byTooltip('增大每栏字数'));
    final proof = await _proof(tester);
    expect(proof.options.bottomMargin, 50);
    expect(proof.options.singleFrame, isTrue);
    expect(proof.options.hideFishtails, isTrue);
    expect(proof.options.fontSize, lessThan(dense.fontSize));
    expect(proof.page.glyphs.any((g) => g.wave), isTrue);
    await tap('应用版式');
    await _until(tester, () => !reader.busy);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.options.toJson(), proof.options.toJson());
    expect(
      reader.publication.toJson(),
      book
          .withStyle(
            book.style.withFace(proof.page.face).withPaper(proof.page.paper),
          )
          .toJson(),
    );
    expect(reader.format, BookFormat.epub);
    expect(reader.selected, same(entry));
    expect(reader.page!.sourceText, contains('樓外青山'));
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('带注号的 EPUB 校改后试排不改稿，套版保留标线、定位和撤销记录', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 810);
    addTearDown(tester.view.reset);
    late Reader reader;
    late Engine engine;
    late BookFonts fonts;
    late Directory root;
    late File input;
    late List<int> original;
    const name = (start: (block: 0, byte: 0), end: (block: 0, byte: 6));
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('moye-proof-style-');
      engine = await startNativeEngine();
      reader = Reader(engine);
      fonts = await BookFonts.load();
      await reader.openDraft(
        const Manuscript(title: '校本', text: '元積[1]。\n[1] 字微之。'),
      );
      await reader.chooseOutput(root);
      await reader.export(fonts, BookFormat.epub, Rect.zero);
      input = File(reader.selected!.outputPath!);
      original = await input.readAsBytes();
      await reader.openFile(input.path);
      await reader.view(BookPart.body);
      await reader.replace(reader.page!, name, '元稹');
      await reader.setName(name, true);
    });
    addTearDown(() => root.delete(recursive: true));
    addTearDown(reader.dispose);
    final edited = reader.page!;
    final session = reader.book!.session;
    String marked() =>
        reader.page!.glyphs.where((g) => g.nameLine).map((g) => g.text).join();
    expect(marked(), '元稹');
    expect(edited.notePairs, 1);
    await tester.pumpWidget(_panel(reader, fonts));
    for (final action in ['关闭', '应用版式']) {
      await _tap(tester, find.text('古籍版式模板…'));
      await _tap(tester, _sample('宋刻疏朗'));
      expect((await _proof(tester)).page.sourceText, contains('江南小記'));
      expect(reader.page, same(edited));
      await _tap(tester, find.text(action));
      await _until(tester, () => !reader.busy);
      expect(reader.book!.session, session);
      expect(marked(), '元稹');
    }
    expect(reader.page!.paper, BodyPaper.xuan);
    await tester.runAsync(() async {
      await reader.replace(reader.page!, name, '元微之');
      expect(marked(), '元微之');
      final reference = reader.page!.noteLinks.singleWhere(
        (n) => !n.definition,
      );
      expect(reference.source.start, (block: 0, byte: 9));
      await reader.followNote(reference);
      expect(reader.noteTarget, reference.target);
      await reader.followNote(
        reader.page!.noteLinks.singleWhere((n) => n.definition),
      );
      expect(reader.noteTarget, reference.source.start);
      await reader.export(fonts, BookFormat.epub, Rect.zero);
      expect(reader.failed, isFalse, reason: reader.message);
      final output = await engine.openFile(
        reader.selected!.outputPath!,
        reader.options,
      );
      final page = (await engine.page(output.session, 0)).page!;
      expect(page.sourceText, contains('元微之[1]'));
      expect(page.notePairs, 1);
      await engine.close(output.session);
      await reader.undo();
      expect(marked(), '元稹');
      await reader.undo();
      expect(marked(), isEmpty);
      await reader.undo();
      expect(reader.page!.sourceText, contains('元積[1]'));
      expect(reader.page!.notePairs, 1);
      expect(reader.page!.paper, BodyPaper.xuan);
      expect(await input.readAsBytes(), original);
      await reader.shutdown();
    });
  });

  testWidgets('快速换版丢弃旧样，失败可重试，关闭后仍释放试排会话', (tester) async {
    late _HeldPreview engine;
    late BookFonts fonts;
    await tester.runAsync(() async {
      engine = _HeldPreview(await startNativeEngine());
      fonts = await BookFonts.load();
    });
    final reader = Reader(engine);
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: TemplateDialog(reader: reader, fonts: fonts),
      ),
    );
    await _until(tester, () => engine.opened.isNotEmpty);
    await _tap(tester, _sample('宋刻疏朗'));
    await _tap(tester, _sample('诗词别集'));
    engine.first.complete();
    await _until(tester, () => find.text('重试').evaluate().isNotEmpty);
    expect(find.textContaining('测试读取失败'), findsOneWidget);
    expect(find.byType(PreviewPaper), findsNothing);
    await _tap(tester, find.text('重试'));
    expect((await _proof(tester)).page.paper, BodyPaper.qingshan);
    await _tap(tester, _sample('明刻密行'));
    await _until(tester, () => engine.opened.length == 4);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.last.complete();
    await _until(tester, () => engine.closed.length == engine.opened.length);
    expect(engine.closed, engine.opened);
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄屏打开模板，调整、命名保存、关闭和重新选用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 740);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.resetToExample();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(_panel(reader, fonts));
    Future<void> tap(Finder finder) => _tap(tester, finder);

    await tap(find.text('古籍版式模板…'));
    await _proof(tester);
    await tap(find.text('示例 · 江南小記'));
    expect(find.byType(PreviewPaper), findsNothing);
    await tap(find.text('白文'));
    await tap(find.byTooltip('增大正文天头'));
    await tap(find.text('保存为我的模板…'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(find.text('保存').hitTestable(), findsOneWidget);
    await tap(find.text('保存'));
    expect(find.text('请填写名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), ' 默认排版 ');
    await tap(find.text('保存'));
    expect(find.text('已有同名模板，请换个名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '自用白文');
    await tap(find.text('保存'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tap(find.text('关闭'));
    expect(reader.options.vermilion, isTrue);
    await tap(find.text('古籍版式模板…'));
    await tap(find.text('自用白文'));
    await tap(find.text('应用版式'));
    await _until(tester, () => !reader.busy);
    expect(reader.busy, isFalse);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.options.topMargin, 70);
    expect(reader.options.hideFishtails, isFalse);
    expect(reader.options.singleFrame, isFalse);
    expect(
      reader.page!.glyphs.where((g) => g.text == '，').first.hidden,
      isTrue,
    );
    await tap(find.text('古籍版式模板…'));
    await tap(find.byTooltip('删除模板「自用白文」'));
    await tap(find.text('取消'));
    expect(reader.templates, contains('自用白文'));
    await tap(find.byTooltip('删除模板「自用白文」'));
    await tap(find.text('删除'));
    expect(reader.templates, isEmpty);
    await tap(find.text('关闭'));
    expect(reader.options.punctuation, Punctuation.plain);
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('375 窄屏、矮窗和放大文字下长模板名不挤掉操作区', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
    });
    addTearDown(reader.dispose);
    reader.saveTemplates({
      for (var i = 0; i < 12; i++) '校本長題${'藏書' * 9}$i': bodyTemplates['宋刻疏朗']!,
    });
    for (final (size, scale) in [
      (const Size(375, 740), 2.0),
      (const Size(900, 385), 1.6),
      (const Size(570, 340), 1.6),
      (const Size(320, 600), 1.3),
    ]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        MaterialApp(
          home: TemplateDialog(reader: reader, fonts: fonts),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('应用版式').hitTestable(), findsOneWidget);
      expect(find.text('关闭').hitTestable(), findsOneWidget);
      await _tap(tester, find.byTooltip('增大每栏字数'));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });
}
