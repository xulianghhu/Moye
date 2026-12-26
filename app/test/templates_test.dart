import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/engine.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/layout_details.dart';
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
  return _sheet(tester);
}

SheetPainter _sheet(WidgetTester tester) {
  final paint = find.descendant(
    of: find.byType(PreviewPaper),
    matching: find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is SheetPainter,
    ),
  );
  return tester.widget<CustomPaint>(paint).painter! as SheetPainter;
}

Future<Reader> _details(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  late Reader reader;
  late BookFonts fonts;
  await tester.runAsync(() async {
    reader = Reader(await startNativeEngine());
    fonts = await BookFonts.load();
    await reader.openDraft(
      Manuscript(title: '試印本', text: '# 冬夜\n${'星移月落，窗外疏梅。' * 110}'),
      preserveCharacters: true,
    );
    await reader.view(BookPart.body);
  });
  addTearDown(reader.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showDialog<LayoutResult>(
                context: context,
                builder: (_) => LayoutDetails(reader: reader, fonts: fonts),
              );
              if (result != null) {
                await reader.applyLayout(result.layout, result.book);
              }
            },
            child: const Text('打开详细排版'),
          ),
        ),
      ),
    ),
  );
  await _layoutTap(tester, find.text('打开详细排版'));
  return reader;
}

Future<void> _layoutTap(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  await tester.pump();
  await _until(
    tester,
    () =>
        find.byType(CircularProgressIndicator).evaluate().isEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
}

Widget _panel(Reader reader, BookFonts fonts) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          final choice = await showDialog<BodyTemplate>(
            context: context,
            builder: (_) => TemplateDialog(reader: reader, fonts: fonts),
          );
          if (choice != null) await reader.applyTemplate(choice);
        },
        child: const Text('古籍版式模板…'),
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

  testWidgets('刻本实排十行二十字，切换含注示例与保存不动当前稿，应用后按格换页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 810);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.openDraft(Manuscript(title: '校樣', text: '${'春，秋。' * 100}末'));
      await reader.view(BookPart.body);
    });
    addTearDown(reader.dispose);
    final original = reader.page;
    await tester.pumpWidget(_panel(reader, fonts));
    await _tap(tester, find.text('古籍版式模板…'));
    Future<void> tap(String label) => _tap(
      tester,
      find.descendant(
        of: find.byType(TemplateDialog),
        matching: find.text(label),
      ),
    );
    await tap('刻本行格');
    await _tap(tester, find.byTooltip('减小半叶行数'));
    await tap('白文');
    await tap('左右双边');
    await tap('黑口');
    final sample = await _proof(tester);
    expect(find.textContaining('实排半叶 10 行 · 每行 20 字'), findsOneWidget);
    expect(sample.page.glyphs.length, 200);
    expect(sample.options.blackMouth && sample.options.sideDouble, isTrue);
    await tap('含注示例');
    final gloss = (await _proof(tester)).page;
    expect(
      gloss.glyphs.map((g) => g.lane),
      containsAll(['gloss_left', 'gloss_right']),
    );
    await tap('保存为我的模板…');
    await tester.enterText(find.byType(TextFormField), '刻本十行');
    await _tap(tester, find.text('保存'));
    expect(reader.page, same(original));
    final restored = Preferences.fromJson(
      Preferences(templates: reader.templates).toJson(),
    );
    expect(
      restored.templates['刻本十行']!.layout.toJson(),
      sample.options.toJson(),
    );
    await tap('应用版式');
    await _until(tester, () => !reader.busy);
    expect(reader.options.toJson(), sample.options.toJson());
    expect(reader.page!.glyphs.where((g) => !g.hidden), hasLength(200));
    await tester.runAsync(() async {
      await reader.goTo(1);
      expect(reader.page!.sourceText, '末');
      await reader.shutdown();
    });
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

  testWidgets('详细排版翻阅本稿副本、切换两种校样，取消只保留主动保存的模板', (tester) async {
    final reader = await _details(tester, const Size(1280, 900));
    final original = reader.page;
    final originalBook = reader.publication;
    final originalOptions = reader.options;
    Future<void> tap(String text) => _layoutTap(tester, find.text(text).first);
    expect(_sheet(tester).page.sourceText, contains('星移月落'));
    expect(
      tester.getSize(find.byType(InteractiveViewer)).height,
      greaterThan(570),
    );
    await _layoutTap(tester, find.byTooltip('下一张样页'));
    expect(_sheet(tester).page.index, 1);
    await _layoutTap(tester, find.byTooltip('放大样页'));
    expect(find.text('125%'), findsOneWidget);
    await tap('125%');
    await tap('刻本行格');
    await _layoutTap(tester, find.byTooltip('减小半叶行数'));
    await tap('左右双边');
    await tap('黑口');
    await tap('满行校样');
    expect(find.text('实排半叶 10 行 · 每行 20 字'), findsOneWidget);
    expect(_sheet(tester).page.glyphs, hasLength(200));
    await tap('含注示例');
    expect(
      _sheet(tester).page.glyphs.map((g) => g.lane),
      contains('gloss_left'),
    );
    await tap('返回当前稿');
    expect(_sheet(tester).page.sourceText, contains('星移月落'));
    await tap('版心与鱼尾');
    await tap('完整');
    await tap('显示鱼尾');
    await tap('保存为模板…');
    await tester.enterText(find.byType(TextFormField), '十行黑口');
    await tap('保存');
    final saved = reader.templates['十行黑口']!.layout;
    expect(saved.gridRows, 20);
    expect(saved.columns, 10);
    expect(saved.blackMouth && saved.sideDouble && saved.hideFishtails, isTrue);
    expect(saved.halfRail, isFalse);
    await tap('恢复默认');
    expect(_sheet(tester).options.toJson(), const LayoutOptions().toJson());
    await tap('取消');
    expect(reader.page, same(original));
    expect(reader.publication, same(originalBook));
    expect(reader.options, same(originalOptions));
    await tap('打开详细排版');
    await tap('默认排版');
    await tap('十行黑口');
    expect(_sheet(tester).options.gridRows, 20);
    await _layoutTap(tester, find.byTooltip('删除模板「十行黑口」'));
    await tap('删除');
    expect(reader.templates, isEmpty);
    await tap('应用版式');
    await _until(tester, () => !reader.busy);
    expect(reader.options.traditional, isFalse);
    expect(reader.options.gridRows, 20);
    expect(reader.page!.sourceText, contains('星移月落'));
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄屏样页与参数同屏，分组修改、恢复原版、保存和应用不串写', (tester) async {
    final reader = await _details(tester, const Size(390, 844));
    final original = reader.page;
    Future<void> tap(String label) =>
        _layoutTap(tester, find.text(label).first);
    final leaf = tester.getRect(find.byType(InteractiveViewer));
    expect(leaf.height, greaterThan(310));
    expect(leaf.bottom, lessThan(tester.getTopLeft(find.text('详细排版')).dy));
    await _layoutTap(tester, _sample('宋刻疏朗'));
    expect(_sheet(tester).page.face, BodyFace.serif);
    await tap('打开时的正文版式');
    expect(_sheet(tester).page.face, original!.face);
    await tap('边距');
    await _layoutTap(tester, find.byTooltip('增大天头'));
    await tap('字体');
    await _layoutTap(tester, find.byTooltip('减小正文字号'));
    await _layoutTap(tester, find.byTooltip('切换排版分类'));
    await _layoutTap(
      tester,
      find.ancestor(
        of: find.text('句读与标记'),
        matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
      ),
    );
    await tap('白文');
    await tap('纸样');
    await tap('烟青笺');
    expect(_sheet(tester).page.paper, BodyPaper.yanqing);
    await tap('封面');
    await tap('藏青绫');
    expect(_sheet(tester).page.part, BookPart.cover);
    expect(_sheet(tester).page.cover!.texture, CoverScheme.cangqing);
    await tap('编辑题签');
    await tester.enterText(find.byType(TextFormField).first, '重訂冬夜');
    await tap('应用题签');
    await tap('自动封面');
    expect(_sheet(tester).page.part, BookPart.body);
    expect(_sheet(tester).page.paper, BodyPaper.yanqing);
    await tap('自动封面');
    expect(_sheet(tester).page.part, BookPart.cover);
    await tap('行格');
    expect(_sheet(tester).page.part, BookPart.body);
    await tap('实时预览');
    expect(
      tester.getSize(find.byType(InteractiveViewer)).height,
      greaterThan(leaf.height),
    );
    await tap('继续调整');
    await _layoutTap(tester, find.byTooltip('保存为模板…'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 310);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '烟青白文');
    await tap('保存');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(reader.templates['烟青白文']!.paper, BodyPaper.yanqing);
    expect(reader.templates['烟青白文']!.toJson(), isNot(contains('scheme')));
    expect(reader.page, same(original));
    expect(reader.publication.title, isNull);
    final proof = _sheet(tester);
    await tap('应用');
    await _until(tester, () => !reader.busy);
    expect(reader.options.topMargin, 70);
    expect(reader.options.fontSize, 29);
    expect(reader.options.punctuation, Punctuation.plain);
    expect(reader.options.toJson(), proof.options.toJson());
    expect(reader.page!.paper, proof.page.paper);
    expect(reader.publication.title, '重訂冬夜');
    expect(reader.publication.style.scheme, CoverScheme.cangqing);
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('详细排版在 360 宽、矮窗和大字下可切组，预览与操作区不溢出', (tester) async {
    final reader = await _details(tester, const Size(360, 700));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _layoutTap(tester, find.text('行格'));
    await _layoutTap(tester, find.text('刻本行格'));
    expect(_sheet(tester).options.gridRows, 20);
    for (final (size, scale) in [
      (const Size(360, 700), 1.0),
      (const Size(360, 600), 2.0),
      (const Size(390, 360), 1.3),
      (const Size(570, 340), 1.6),
      (const Size(900, 385), 1.6),
      (const Size(1024, 520), 1.5),
    ]) {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('取消').hitTestable(), findsOneWidget);
      expect(find.textContaining('应用').hitTestable(), findsOneWidget);
      expect(
        tester.getSize(find.byType(InteractiveViewer)).height,
        greaterThan(50),
      );
      final increase = find.byTooltip('增大每行字数');
      if (increase.evaluate().isEmpty) {
        await tester.drag(find.byType(ListView).last, const Offset(0, 320));
        await tester.pumpAndSettle();
      }
      await _layoutTap(tester, increase);
      expect(tester.takeException(), isNull);
    }
    expect(_sheet(tester).options.gridRows, 26);
    await _layoutTap(tester, find.text('取消'));
    expect(reader.options.gridRows, 0);
    await tester.runAsync(reader.shutdown);
  });
}
