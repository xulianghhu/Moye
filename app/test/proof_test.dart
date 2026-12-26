import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/main.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/sheet.dart';
import 'package:moye/src/workspace.dart';

import 'native.dart';
import 'workspace_test.dart' show settleReader, scrollWheel;

const draft = Manuscript(
  title: '讀元集記',
  text: '# 讀元集記\r\n㓆元積與元稹同名【小注】。\r\n次行止。',
);

Future<Reader> open(
  WidgetTester tester,
  Size size, {
  Manuscript manuscript = draft,
  int columns = 11,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  late Reader reader;
  late BookFonts fonts;
  await tester.runAsync(() async {
    fonts = await BookFonts.load();
    reader = Reader(await startNativeEngine());
    await reader.openDraft(manuscript);
    await reader.configure(LayoutOptions(columns: columns));
    await reader.view(BookPart.body);
  });
  addTearDown(reader.dispose);
  await tester.pumpWidget(
    MoyeApp(
      home: Workspace(reader: reader, fonts: fonts),
    ),
  );
  await settleReader(tester, reader);
  return reader;
}

Offset at(WidgetTester tester, BookPage leaf, Glyph g) {
  return pagePoint(tester, leaf, Offset(g.x, g.y + g.advance / 2));
}

Offset pagePoint(WidgetTester tester, BookPage leaf, Offset point) {
  final finder = find.byType(BookViewport);
  final viewport = tester.widget<BookViewport>(finder);
  final area = tester.getRect(finder);
  final left = viewport.painter.page == leaf
      ? viewport.onLeft
      : !viewport.onLeft;
  final width = area.width / (viewport.partner == null ? 1 : 2);
  final dx = viewport.partner != null && !left ? width : 0.0;
  final pos = Offset(
    dx + point.dx * width / leaf.width,
    point.dy * area.height / leaf.height,
  );
  return area.topLeft +
      MatrixUtils.transformPoint(viewport.transform.value, pos);
}

Future<void> tapPlate(
  WidgetTester tester,
  Reader reader,
  BookPage page, {
  int index = 0,
}) async {
  final plate = page.plates[index];
  await tester.tapAt(pagePoint(tester, page, plate.rect.center));
  await tester.pump(const Duration(milliseconds: 400));
  await settleReader(tester, reader);
  expect(find.widgetWithText(AlertDialog, '图版设置'), findsOneWidget);
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    plate.spec.caption,
  );
  expect(
    find
        .text(plate.spec.columns == 0 ? '整叶图版' : '随文占 ${plate.spec.columns} 栏')
        .hitTestable(),
    findsOneWidget,
  );
  expect(find.text('更换图片'), findsOneWidget);
}

Future<void> drag(
  WidgetTester tester,
  BookPage page,
  Glyph from,
  Glyph to, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  final pointer = await tester.startGesture(at(tester, page, from), kind: kind);
  await pointer.moveTo(at(tester, page, to));
  await pointer.up();
  await tester.pumpAndSettle();
}

Future<void> button(WidgetTester tester, Reader reader, String text) async {
  await tester.tap(find.text(text).hitTestable());
  await settleReader(tester, reader);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('示例与封面、目录都能从顶部进入校对，放大后选字直接写入天头', (tester) async {
    final reader = await open(tester, const Size(1230, 820));
    Future<void> tap(String text) => button(tester, reader, text);
    await tester.runAsync(reader.resetToExample);
    await settleReader(tester, reader);
    await tap('校对与批注');
    expect(reader.queue, isEmpty);
    await tap('取消');
    expect(reader.showingExample, isTrue);
    await tap('校对与批注');
    await tap('用示例新建');
    expect(reader.part, BookPart.body);
    expect(reader.queue, hasLength(1));
    await tap('完成校对');
    for (final part in ['封面', '目录']) {
      await tap(part);
      await tap('校对与批注');
      expect(reader.part, BookPart.body);
      expect(find.text('点字或沿竖栏拖选，可改字、写眉批'), findsOneWidget);
      await tap('阅读');
    }
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    expect(tester.getCenter(find.text('校对与批注')).dy, lessThan(100));
    await tap('校对与批注');
    final page = reader.page!;
    final word = page.glyphs.firstWhere((g) => !g.hidden && g.advance > 0);
    final point = at(tester, page, word);
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    await tap('眉批');
    expect(tester.getRect(find.byType(TextField)).contains(point), isFalse);
    await tester.enterText(find.byType(TextField), '首句');
    await tap('确认');
    final glyphs = reader.page!.annotations.glyphs;
    expect(glyphs.map((g) => g.text).join(), '首句');
    expect(glyphs.every((g) => g.y < reader.options.topMargin), isTrue);
    await tap('撤销');
    expect(reader.page!.annotations.glyphs, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });
  test('隐藏的注文评点随书稿重开，合读才印出，行款与评点共用撤销顺序', () async {
    final root = await Directory.systemTemp.createTemp('moye-annotated-');
    addTearDown(() => root.delete(recursive: true));
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.dispose);
    await reader.openDraft(const Manuscript(title: '評本', text: '經文\n注解\n同字'));
    await reader.view(BookPart.body);
    const span = (start: (block: 1, byte: 0), end: (block: 1, byte: 3));
    const flow = (
      start: StartRule.column,
      layer: ReadingLayer.gloss,
      keepNext: false,
    );
    const circle = BookAnnotation(
      span,
      AnnotationKind.circle,
      AnnotationInk.vermilion,
      '',
    );
    const summary = BookAnnotation(
      span,
      AnnotationKind.summary,
      AnnotationInk.black,
      '僅批注文',
    );
    await reader.annotate(reader.page!, circle);
    await reader.setFlow(reader.page!, span, flow);
    await reader.annotate(reader.page!, summary);
    expect(reader.undoLabel, '撤销评点');
    await reader.undo();
    expect(reader.undoLabel, '撤销行款与分层');
    expect(reader.page!.annotations.glyphs, isEmpty);
    await reader.undo();
    expect(reader.page!.annotations.marks, hasLength(1));
    expect(reader.undoLabel, '撤销评点');
    await reader.setFlow(reader.page!, span, flow);
    await reader.annotate(reader.page!, summary);
    await reader.showAnnotations(false);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.shutdown();

    final restored = Reader(await startNativeEngine());
    addTearDown(restored.dispose);
    await restored.openFile((await root.list().single).path);
    await restored.view(BookPart.body);
    expect(restored.page!.annotationsVisible, isFalse);
    expect(restored.unsavedCount, 0);
    expect(
      (await restored.annotationsAt(restored.page!, span)).last.text,
      '僅批注文',
    );
    await restored.chooseOutput(root);
    final fonts = await BookFonts.load();
    Future<bool> hasToggle() async {
      await restored.export(fonts, BookFormat.html, Rect.zero);
      expect(restored.failed, isFalse, reason: restored.message);
      final html = await File(restored.selected!.outputPath!).readAsString();
      return html.contains('id="annotations" aria-pressed="true"');
    }

    expect(await hasToggle(), isFalse);
    await restored.showAnnotations(true);
    expect(restored.unsavedCount, 1);
    expect(restored.page!.annotations.marks, hasLength(1));
    expect(await hasToggle(), isTrue);
    await restored.setCanonOnly(true);
    expect(restored.page!.annotations.marks, isEmpty);
    expect(restored.page!.annotations.glyphs, isEmpty);
    expect(await hasToggle(), isFalse);
    await restored.setCanonOnly(false);
    expect(restored.page!.annotations.glyphs.map((g) => g.text).join(), '僅批注文');
    await restored.annotate(restored.page!, summary, remove: true);
    expect(restored.page!.annotations.glyphs, isEmpty);
    await restored.undo();
    await restored.showAnnotations(false);
    expect(restored.unsavedCount, 0);
    await restored.shutdown();
  });

  test('刻本行款和经注疏随书稿重开，低两格服从实排格距，合读恢复隐藏原段', () async {
    final root = await Directory.systemTemp.createTemp('moye-flow-');
    addTearDown(() => root.delete(recursive: true));
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.dispose);
    const manuscript = Manuscript(title: '經解', text: '㓆經正文\n注文小字\n疏文另欄\n後段');
    await reader.openDraft(manuscript);
    await reader.configure(
      const LayoutOptions(
        gridRows: 16,
        columns: 8,
        topMargin: 80,
        bottomMargin: 90,
        fontSize: 22,
      ),
    );
    await reader.view(BookPart.body);
    const start = (start: (block: 0, byte: 3), end: (block: 0, byte: 6));
    const choice = (
      start: StartRule.lower,
      layer: ReadingLayer.canon,
      keepNext: true,
    );
    await reader.setFlow(reader.page!, start, choice);
    for (final (block, layer) in [
      (1, ReadingLayer.gloss),
      (2, ReadingLayer.commentary),
    ]) {
      await reader.setFlow(
        reader.page!,
        (start: (block: block, byte: 0), end: (block: block, byte: 3)),
        (start: StartRule.auto, layer: layer, keepNext: false),
      );
    }
    await reader.setCanonOnly(true);
    expect(reader.failed, isFalse, reason: reader.message);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.unsavedCount, 0);
    await reader.setCanonOnly(false);
    expect(reader.unsavedCount, 1);
    await reader.setCanonOnly(true);
    expect(reader.unsavedCount, 0);
    await reader.shutdown();

    final reopened = Reader(await startNativeEngine());
    addTearDown(reopened.dispose);
    await reopened.openFile((await root.list().single).path);
    expect(reopened.failed, isFalse, reason: reopened.message);
    expect(reopened.canRestore, isFalse);
    expect(reopened.book!.reading!.hiddenBlocks, {1, 2});
    expect(reopened.page!.glyphs.map((g) => g.source.block).toSet(), {0, 3});
    expect(reopened.draft!.text, manuscript.text);
    await reopened.view(BookPart.body);
    expect((await reopened.flowChoice(reopened.page!, start)).choice, choice);
    await reopened.setCanonOnly(false);
    expect(reopened.unsavedCount, 1);
    final glyphs = reopened.page!.glyphs;
    expect(glyphs[1].source, start.start);
    expect(glyphs[1].y, 156);
    expect(glyphs[1].advance, 38);
    expect(glyphs.firstWhere((g) => g.source.block == 2).y, 156);
    final gloss = glyphs.where((g) => g.source.block == 1);
    expect(gloss.map((g) => g.lane).toSet(), {'gloss_right', 'gloss_left'});
    expect(gloss.first.advance, 19);
    await reopened.configure(reopened.options.copyWith(gridRows: 32));
    expect(reopened.page!.glyphs[1].y, 118);
    await reopened.shutdown();
  });

  test('另叶空背可翻看，换字号时以正文首字定位，不误删后文', () async {
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    const manuscript = Manuscript(title: '短章', text: '甲\n乙\n丙');
    await reader.openDraft(manuscript);
    await reader.view(BookPart.body);
    Future<void> rule(int block, StartRule start) => reader.setFlow(
      reader.page!,
      (start: (block: block, byte: 0), end: (block: block, byte: 3)),
      (start: start, layer: ReadingLayer.auto, keepNext: false),
    );
    await rule(1, StartRule.page);
    await rule(2, StartRule.leaf);
    expect(reader.page!.index, 3);
    expect(reader.page!.sourceText, '丙');
    await reader.goTo(2);
    expect(reader.page!.glyphs, isEmpty);
    await reader.remove(null);
    expect(reader.failed, isTrue);
    expect(reader.draft!.text, manuscript.text);
    await reader.configure(reader.options.copyWith(fontSize: 25));
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.sourceText, '丙');
    await reader.undo();
    expect(reader.page!.index, 1);
    expect(reader.page!.sourceText, '乙\n丙');
  });

  testWidgets('选字调行款、分层、切回合读并撤销，删栏时保留未显示的注疏', (tester) async {
    const manuscript = Manuscript(
      title: '聽雨',
      text: '少年聽雨歌樓上。而今聽雨僧廬下。\n注文小字\n疏文另欄\n次段\n末段',
    );
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: manuscript,
    );
    Future<void> tap(String label) => button(tester, reader, label);
    final printed = reader.page!.sourceText;
    Glyph glyph(String word) {
      final page = reader.page!;
      return page.glyphs.indexed
          .firstWhere((g) => page.originalAt(g.$1) == word)
          .$2;
    }

    Future<void> edit(String word, String rule) async {
      await tester.tapAt(at(tester, reader.page!, glyph(word)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('行款').hitTestable());
      final elapsed = Stopwatch()..start();
      while (find.text('行款与分层').evaluate().isEmpty) {
        if (elapsed.elapsed > const Duration(seconds: 5)) fail('未能查询选字行款');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      await tap(rule);
      await tap('应用');
    }

    Future<void> menu(String label) async {
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tap(label);
    }

    await tap('校对与批注');
    await edit('而', '另起一栏');
    expect(glyph('而').column, 1);
    expect(glyph('而').y, glyph('少').y);
    await edit('而', '低两格');
    expect(glyph('而').y - glyph('少').y, closeTo(glyph('少').advance * 2, 0.01));
    await edit('而', '自动');
    expect(glyph('而').column, 0);
    await tap('撤销');
    expect(glyph('而').column, 1);
    await edit('注', '注文');
    expect(glyph('注').lane, 'gloss_right');
    expect(glyph('小').lane, 'gloss_left');
    await edit('疏', '疏文');
    expect(glyph('疏').y, glyph('而').y);
    await tap('完成校对');
    await menu('只看经文');
    expect(reader.page!.glyphs.map((g) => g.source.block).toSet(), {0, 3, 4});
    expect(glyph('次').source.block, 3);
    await tester.runAsync(
      () => reader.removeColumns(
        ColumnRange((index: 0, column: 1), (index: 0, column: 2)),
      ),
    );
    await settleReader(tester, reader);
    expect(reader.draft!.text, '少年聽雨歌樓上。\n注文小字\n疏文另欄\n末段');
    await tester.runAsync(reader.undo);
    await settleReader(tester, reader);
    await menu('经注疏合读');
    expect(reader.page!.sourceText, printed);
    expect(glyph('小').lane, 'gloss_left');
    expect(reader.draft!.text, manuscript.text);
  });

  testWidgets('白文跨逗号正反拖选可评点和写批语，不误删原标点，书稿重开仍按原字定位', (tester) async {
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: example,
    );
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('白文');
    await tap('校对与批注');
    const source = '東風拂過小橋，桃花映水';
    final span = (
      start: (block: 2, byte: 0),
      end: (block: 2, byte: utf8.encode(source).length),
    );
    Future<void> select({bool reverse = false}) async {
      final page = reader.page!;
      final east = page.glyphs.firstWhere((g) => g.source == span.start);
      final water = page.glyphs.firstWhere(
        (g) => g.source.block == 2 && g.endByte == span.end.byte,
      );
      expect(page.originalText(span), source);
      await drag(tester, page, reverse ? water : east, reverse ? east : water);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '改字'))
            .onPressed,
        isNotNull,
      );
      expect(find.text('专名线'), findsNothing);
    }

    final comma = reader.page!.glyphs.firstWhere(
      (g) => g.source.block == 2 && g.text == '，',
    );
    expect(comma.advance, 0);
    expect(comma.hidden, isTrue);
    for (final (label, shape) in [
      ('圈', MarkShape.circle),
      ('点', MarkShape.dot),
      ('旁线', MarkShape.sideline),
    ]) {
      await select(reverse: shape == MarkShape.dot);
      await tap('评点');
      expect(find.text('「東風拂過小橋桃花映水」'), findsOneWidget);
      await tap(label);
      await tap('墨');
      await tap('确认');
      final marks = reader.page!.annotations.marks;
      expect(marks, hasLength(10));
      expect(
        marks.every((m) => m.shape == shape && m.ink == AnnotationInk.black),
        isTrue,
      );
    }
    await select(reverse: true);
    await tap('眉批');
    await tester.enterText(find.byType(TextField), '橋映桃花');
    await tap('确认');
    expect(reader.page!.annotations.glyphs.map((g) => g.text).join(), '橋映桃花');
    await select();
    await tap('评点');
    await tap('总评');
    await tester.enterText(find.byType(TextField), '江南春色');
    await tap('确认');
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('moye-white-'),
    );
    addTearDown(() => root!.delete(recursive: true));
    await tester.runAsync(() async {
      final records = await reader.annotationsAt(reader.page!, span);
      expect(records, hasLength(3));
      expect(records.every((a) => a.range == span), isTrue);
      await reader.saveManuscript(Rect.zero, directory: root!);
      await reader.undo();
      expect(await reader.annotationsAt(reader.page!, span), hasLength(2));
      await reader.openFile(root.listSync().single.path);
      await reader.view(BookPart.body);
      expect(reader.page!.annotations.marks, hasLength(10));
      expect(await reader.annotationsAt(reader.page!, span), hasLength(3));
      await reader.configure(
        reader.options.copyWith(punctuation: Punctuation.original),
      );
      expect(reader.page!.originalText(span), source);
      expect(
        reader.page!.glyphs.singleWhere((g) => g.source == comma.source).hidden,
        isFalse,
      );
      expect(reader.draft!.text, example.text);
    });
    await settleReader(tester, reader);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('朱点和白文改整句预填原标点、取消及撤销不丢字，改后保存重开保持白文', (tester) async {
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: example,
    );
    Future<void> tap(String label) => button(tester, reader, label);
    const old = '東風拂過小橋，桃花映水';
    const next = '東風輕拂小橋；桃花倒映春水';
    final field = find.byType(TextField);
    for (final style in [Punctuation.vermilion, Punctuation.plain]) {
      final white = style == Punctuation.plain;
      await tap(style.shortLabel);
      await tap('校对与批注');
      final page = reader.page!;
      final line = page.glyphs.where((g) => g.source.block == 2);
      final from = line.first;
      final to = line.firstWhere((g) => g.text == '水');
      await drag(tester, page, white ? to : from, white ? from : to);
      await tap('改字');
      final input = tester.widget<TextField>(field).controller!;
      expect(input.text, old);
      expect(
        input.selection,
        const TextSelection.collapsed(offset: old.length),
      );
      expect(find.text('原稿：$old'), findsOneWidget);
      expect(find.text('排印：${white ? '東風拂過小橋桃花映水' : old}'), findsOneWidget);
      await tester.enterText(field, '取消此改');
      await tap('取消');
      expect(reader.page, same(page));
      expect(reader.draft!.text, example.text);
      await tap('改字');
      await tester.enterText(field, next);
      await tap('确认');
      expect(reader.options.punctuation, style);
      expect(reader.proofTarget, from.source);
      expect(reader.draft!.text, example.text.replaceFirst(old, next));
      final changed = reader.page!.glyphs.where((g) => g.source.block == 2);
      expect(changed.map((g) => g.text).join(), startsWith('$next。【園西有橋'));
      final stop = changed.firstWhere((g) => g.text == '；');
      expect(stop.hidden, white);
      expect(stop.vermilion, !white);
      if (white) {
        final root = await tester.runAsync(
          () => Directory.systemTemp.createTemp('moye-punct-'),
        );
        addTearDown(() => root!.delete(recursive: true));
        await tester.runAsync(
          () => reader.saveManuscript(Rect.zero, directory: root!),
        );
        await settleReader(tester, reader);
        await tap('撤销');
        expect(reader.draft!.text, example.text);
        await tester.runAsync(() async {
          await reader.openFile(root!.listSync().single.path);
          await reader.view(BookPart.body);
        });
        await settleReader(tester, reader);
        expect(reader.options.punctuation, Punctuation.plain);
        expect(reader.draft!.text, example.text.replaceFirst(old, next));
        await tap('原样');
        expect(
          reader.page!.glyphs.where((g) => !g.hidden).map((g) => g.text).join(),
          contains('$next。'),
        );
      } else {
        await tap('撤销');
        expect(reader.draft!.text, example.text);
        await tap('完成校对');
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('校对分别提示注号端点、跨双行夹注和非白文隐藏符号', (tester) async {
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: const Manuscript(
        title: '校',
        text: '云桥，映水[1]甲【小字旧注】乙「丙」丁\n[1]附注。',
      ),
    );
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('白文');
    await tap('校对与批注');
    Future<void> select(String from, String to) async {
      final page = reader.page!;
      Glyph g(String word) => page.glyphs.firstWhere((g) => g.text == word);
      await drag(tester, page, g(from), g(to));
    }

    await select('雲', '水');
    await tap('改字');
    expect(find.text('原稿：云桥，映水'), findsOneWidget);
    expect(find.text('排印：雲橋映水'), findsOneWidget);
    await tap('取消');
    await tap('眉批');
    await tester.enterText(find.byType(TextField), '此處');
    await tap('确认');
    expect(reader.draft!.text, startsWith('云桥，映水'));
    for (final (start, end) in [
      ('水', '甲'),
      ('1', '甲'),
      ('水', ']'),
      ('[', '['),
    ]) {
      await select(start, end);
      expect(find.textContaining('选区含注号'), findsOneWidget);
      expect(find.text('眉批'), findsNothing);
    }
    for (final (start, end) in [('甲', '小'), ('乙', '甲'), ('小', '注')]) {
      await select(start, end);
      expect(find.textContaining('双行夹注'), findsOneWidget);
      expect(find.text('评点'), findsNothing);
    }
    await select('乙', '丁');
    expect(find.textContaining('受保护的隐藏符号'), findsOneWidget);
    expect(find.text('改字'), findsNothing);
    await tap('完成校对');
    await tap('朱点');
    await tap('校对与批注');
    await select('乙', '丁');
    expect(find.textContaining('受保护的隐藏符号'), findsOneWidget);
    expect(find.text('评点'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('评点就地增改、取消、移除和撤销；显隐不影响朱色句读与原文', (tester) async {
    const manuscript = Manuscript(title: '夜記', text: '聽雨。聽雨。聽雨。');
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: manuscript,
    );
    Future<void> tap(String label) => button(tester, reader, label);
    Future<void> select(int i) async {
      final p = reader.page!;
      await drag(tester, p, p.glyphs[i], p.glyphs[i + 1]);
      await tap('评点');
    }

    await tap('校对与批注');
    for (final i in [0, 3, 6]) {
      await select(i);
      await tap('确认');
    }
    expect(reader.page!.annotations.marks.length, 6);
    await select(3);
    await tap('墨');
    await tap('旁线');
    await tap('确认');
    final marks = reader.page!.annotations.marks;
    expect(
      marks
          .where(
            (m) =>
                m.shape == MarkShape.sideline && m.ink == AnnotationInk.black,
          )
          .length,
      2,
    );
    await select(3);
    await tap('眉批');
    await tester.enterText(find.byType(TextField), '三番聽雨，寫盡一生');
    await tap('确认');
    String comments() =>
        reader.page!.annotations.glyphs.map((g) => g.text).join();
    expect(comments(), '三番聽雨，寫盡一生');
    await select(3);
    await tap('眉批');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      comments(),
    );
    await tester.enterText(find.byType(TextField), '不落紙');
    await tap('取消');
    expect(comments(), '三番聽雨，寫盡一生');
    await tap('评点');
    await tap('眉批');
    await tester.enterText(find.byType(TextField), '細雨');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleReader(tester, reader);
    expect(comments(), '細雨');
    await select(3);
    await tap('移除旁线');
    expect(reader.page!.annotations.marks.length, 4);
    await tap('撤销');
    expect(reader.page!.annotations.marks.length, 6);
    expect(reader.undoLabel, '撤销评点');
    await tap('完成校对');
    await tester.tap(find.byTooltip('隐藏评点（生成时不印）'));
    await settleReader(tester, reader);
    expect(reader.page!.annotations.marks, isEmpty);
    expect(comments(), isEmpty);
    expect(reader.page!.glyphs.where((g) => g.vermilion).length, 3);
    expect(reader.page!.sourceText, manuscript.text);
    await tester.tap(find.byTooltip('显示评点（生成时印出）'));
    await settleReader(tester, reader);
    expect(comments(), '細雨');
    await tester.runAsync(reader.undo);
    await settleReader(tester, reader);
    expect(comments(), '三番聽雨，寫盡一生');
    expect(reader.draft!.text, manuscript.text);
  });

  testWidgets('窄屏在本篇任一字重开总评，键盘弹出时可确认和移除', (tester) async {
    final reader = await open(tester, const Size(360, 740));
    Future<void> tap(String label) => button(tester, reader, label);
    Future<void> select(String glyph) async {
      final p = reader.page!;
      await tester.tapAt(
        at(tester, p, p.glyphs.firstWhere((g) => g.text == glyph)),
      );
      await tester.pumpAndSettle();
      await tap('评点');
      await tap('总评');
    }

    await tap('校对');
    await select('積');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '只此一句');
    await tap('确认');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(reader.page!.annotations.glyphs.every((g) => g.y > 730), isTrue);
    await select('止');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '只此一句',
    );
    await tap('移除总评');
    expect(reader.page!.annotationsVisible, isNull);
  });

  testWidgets('选字插图与整叶换版：调整图题、移除、撤销不改原文', (tester) async {
    final reader = await open(tester, const Size(1080, 800));
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('校对与批注');
    final page = reader.page!;
    final g = page.glyphs.singleWhere((g) => g.text == '積');
    await tester.tapAt(at(tester, page, g));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选字更多操作'));
    await tester.pumpAndSettle();
    await tap('插图');
    expect(find.text('选择 PNG 或 JPEG'), findsOneWidget);
    await tap('取消');
    final span = (
      start: g.source,
      end: (block: g.source.block, byte: g.endByte),
    );
    await tester.runAsync(() async {
      final data = await rootBundle.load('assets/papers/xuan.png');
      await reader.setPlate(
        page,
        span,
        columns: 3,
        caption: '輿圖',
        image: Uint8List.sublistView(data),
      );
    });
    await settleReader(tester, reader);
    final inserted = reader.page!.plates.single;
    expect(inserted.rect.width / inserted.rect.height, closeTo(1.5, .01));
    expect(inserted.image.width, 90);
    expect(
      reader.page!.glyphs
          .firstWhere((glyph) => glyph.source == g.source)
          .column,
      4,
    );
    expect(reader.undoLabel, '撤销图版');
    await tapPlate(tester, reader, reader.page!);
    await tester.enterText(find.byType(TextField), '留在试调');
    await tap('取消');
    expect(reader.page!.plates.single.spec.caption, '輿圖');
    await tester.runAsync(
      () => reader.configure(reader.options.copyWith(columns: 3, fontSize: 34)),
    );
    await settleReader(tester, reader);
    // The text remains the navigation target, with its own plate immediately before it.
    final textPage = reader.page!.index;
    await tester.runAsync(() => reader.goTo(textPage - 1));
    await settleReader(tester, reader);
    expect(reader.page!.standalonePlate, isTrue);
    await tapPlate(tester, reader, reader.page!);
    await tester.enterText(find.byType(TextField), '山川圖');
    await tester.pump();
    await tap('应用');
    expect(reader.page!.plates.single.spec.caption, '山川圖');
    expect(reader.page!.decorations.map((g) => g.text).join(), contains('山川圖'));
    await tap('图版设置');
    await tap('移除图版');
    expect(reader.page!.plates, isEmpty);
    await tap('撤销');
    expect(reader.page!.standalonePlate, isTrue);
    expect(reader.draft!.text, draft.text);
    await tester.runAsync(() => reader.restore());
    await settleReader(tester, reader);
    expect(reader.page!.plates, isEmpty);
    expect(reader.canUndo, isFalse);
  });

  testWidgets('窄窗点图优先于翻页，缩放平移后仍按锚点选择同图不同段，试排不改图', (tester) async {
    final reader = await open(
      tester,
      const Size(390, 844),
      manuscript: const Manuscript(title: '圖', text: '甲\n乙'),
    );
    Future<void> tap(String text) => button(tester, reader, text);
    await tester.runAsync(() async {
      final bytes = Uint8List.sublistView(
        await rootBundle.load('assets/papers/xuan.png'),
      );
      for (final block in [0, 1]) {
        await reader.setPlate(
          reader.page!,
          (start: (block: block, byte: 0), end: (block: block, byte: 3)),
          columns: 2,
          caption: block == 0 ? '第一圖' : '第二圖',
          image: bytes,
        );
      }
    });
    await settleReader(tester, reader);
    final page = reader.page!;
    expect(page.plates, hasLength(2));
    expect(page.plates.first.spec.asset, page.plates.last.spec.asset);
    final first = pagePoint(tester, page, page.plates.first.rect.center);
    final frame = tester.getRect(find.byType(BookViewport));
    expect(first.dx, greaterThan(frame.left + frame.width * .78));
    await tester.dragFrom(first, const Offset(0, 55));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tapPlate(tester, reader, page);
    await tap('取消');
    await tap('排版');
    expect(find.bySemanticsLabel('图版设置：第一圖').hitTestable(), findsNothing);
    final sample = tester.getRect(find.byType(PreviewPaper).last);
    await tester.tapAt(
      sample.topLeft +
          page.plates.first.rect.center * (sample.width / page.width),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsNothing);
    await tap('取消');
    await scrollWheel(tester, -100, at: first);
    await tester.dragFrom(first, const Offset(-38, 18));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tapPlate(tester, reader, page, index: 1);
    await tester.enterText(find.byType(TextField), '乙圖');
    await tester.pump();
    await tap('应用');
    expect(reader.page!.plates.map((p) => p.spec.caption), ['第一圖', '乙圖']);
    await tap('校对');
    final image = pagePoint(
      tester,
      reader.page!,
      reader.page!.plates.last.rect.center,
    );
    final finger = await tester.startGesture(image);
    final second = await tester.startGesture(image + const Offset(5, 0));
    await second.moveBy(const Offset(40, 20));
    await second.up();
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tapPlate(tester, reader, reader.page!, index: 1);
    await tap('移除图版');
    expect(reader.page!.plates.single.spec.caption, '第一圖');
    await tap('撤销');
    expect(reader.page!.plates.last.spec.caption, '乙圖');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('段首随文图锚点在后页：重开点图换整页，对开点非活动图页应用再撤销', (tester) async {
    final reader = await open(
      tester,
      const Size(1080, 800),
      manuscript: Manuscript(title: '長卷', text: '${'山' * 280}圖說'),
      columns: 4,
    );
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('moye-hit-'),
    );
    addTearDown(() => root!.delete(recursive: true));
    late SourceSpan anchor;
    await tester.runAsync(() async {
      while (!reader.page!.sourceText.contains('圖')) {
        await reader.goTo(reader.page!.index + 1);
        expect(reader.failed, isFalse, reason: reader.message);
      }
      final glyph = reader.page!.glyphs.singleWhere((g) => g.text == '圖');
      anchor = (
        start: glyph.source,
        end: (block: glyph.source.block, byte: glyph.endByte),
      );
      await reader.setPlate(
        reader.page!,
        anchor,
        columns: 2,
        caption: '山圖',
        image: Uint8List.sublistView(
          await rootBundle.load('assets/papers/xuan.png'),
        ),
      );
      await reader.saveManuscript(Rect.zero, directory: root!);
      await reader.openFile(root.listSync().single.path);
      await reader.view(BookPart.body);
    });
    await settleReader(tester, reader);
    Future<void> tap(String text) => button(tester, reader, text);
    final first = reader.page!;
    expect(first.glyphs.any((g) => g.source == anchor.start), isFalse);
    expect(first.plates.single.spec.anchor, anchor);
    await tapPlate(tester, reader, first);
    await tap('随文占 2 栏');
    await tap('整叶图版');
    await tap('应用');
    expect(reader.page!.standalonePlate, isTrue);
    expect(reader.page!.plates.single.spec.anchor, anchor);
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    final viewport = find.byType(BookViewport);
    final picture = reader.page!;
    final view = tester.widget<BookViewport>(viewport);
    final other = view.partner!.page;
    expect(other.part, BookPart.contents);
    await tester.tapAt(pagePoint(tester, other, const Offset(150, 30)));
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(reader.part, BookPart.contents);
    await tapPlate(tester, reader, picture);
    expect(reader.part, BookPart.body);
    await tester.enterText(find.byType(TextField), '全幅山圖');
    await tester.pump();
    await tap('应用');
    expect(reader.page!.plates.single.spec.caption, '全幅山圖');
    await tap('校对与批注');
    await tapPlate(tester, reader, reader.page!);
    await tap('取消');
    await tap('撤销');
    await tester.runAsync(() => reader.goTo(0));
    await settleReader(tester, reader);
    expect(reader.page!.plates.single.spec.caption, '山圖');
    await tap('完成校对');
    await tap('完成');
    tester.view.physicalSize = const Size(1720, 930);
    await settleReader(tester, reader);
    await tap('目录');
    final pair = tester.widget<BookViewport>(viewport);
    expect(pair.expanded, isFalse);
    await tapPlate(tester, reader, pair.partner!.page);
    expect(reader.part, BookPart.body);
    await tap('取消');
    expect(tester.widget<BookViewport>(viewport).expanded, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('原字边界与中文组词：就地改字、反选同名加线、去线与快捷撤销', (tester) async {
    final reader = await open(tester, const Size(1080, 800));
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('校对与批注');
    final page = reader.page!;
    final point = at(
      tester,
      page,
      page.glyphs.singleWhere((g) => g.text == '積'),
    );
    await tester.tapAt(point, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('改字')).contains(point), isFalse);
    await tap('改字');
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).controller!.text, '積');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(reader.page, same(page));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'zhen',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(reader.page, same(page));
    expect(input, findsOneWidget);
    await tester.enterText(input, '稹');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, contains('𠗣元稹與元稹'));
    expect(reader.draft!.text, draft.text.replaceFirst('積', '稹'));
    expect(reader.proofTarget, (block: 1, byte: 6));
    Future<void> selectName() async {
      final leaf = reader.page!;
      final name = leaf.glyphs.where((g) => g.source.block == 1).toList();
      await drag(tester, leaf, name[2], name[1]);
    }

    await selectName();
    await tap('专名线');
    expect(
      reader.page!.glyphs.where((g) => g.nameLine).map((g) => g.source.byte),
      [3, 6],
    );
    await selectName();
    await tap('去除直线');
    expect(reader.page!.glyphs.any((g) => g.nameLine), isFalse);
    await tap('撤销');
    expect(reader.page!.glyphs.where((g) => g.nameLine).length, 2);
    for (final key in [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.controlLeft,
    ]) {
      await tester.sendKeyDownEvent(key);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(key);
      await settleReader(tester, reader);
    }
    expect(reader.draft!.text, draft.text);
    expect(reader.canUndo, isFalse);
    await tap('完成校对');
    expect(find.text('选列删除'), findsOneWidget);
  });

  testWidgets('对开左右页独立命中并可变长校改，退出后恢复缩放', (tester) async {
    final reader = await open(
      tester,
      const Size(1350, 930),
      manuscript: const Manuscript(title: '文集', text: '甲\n乙\n元積\n丙\n元稹\n丁\n戊'),
      columns: 2,
    );
    await tester.runAsync(() => reader.goTo(1));
    await settleReader(tester, reader);
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    await button(tester, reader, '校对与批注');
    final viewport = find.byType(BookViewport);
    final view = tester.widget<BookViewport>(viewport);
    final right = view.painter.page;
    final left = view.partner!.page;
    expect(view.onLeft, isFalse);
    await drag(tester, left, left.glyphs.first, left.glyphs[1]);
    expect(reader.page, same(left));
    await button(tester, reader, '专名线');
    expect(reader.page!.glyphs.where((g) => g.nameLine).length, 2);
    final other = tester.widget<BookViewport>(viewport).partner!.page;
    await drag(tester, other, other.glyphs.first, other.glyphs[1]);
    expect(reader.page!.index, right.index);
    await button(tester, reader, '改字');
    await tester.enterText(find.byType(TextField), '元微之');
    await button(tester, reader, '确认');
    expect(reader.page!.sourceText, startsWith('元微之'));
    expect(reader.proofTarget, (block: 2, byte: 0));
    expect(
      tester
          .widget<BookViewport>(viewport)
          .partner!
          .page
          .glyphs
          .where((g) => g.nameLine)
          .length,
      2,
    );
    await button(tester, reader, '完成校对');
    await scrollWheel(tester, -90);
    expect(
      tester.widget<BookViewport>(viewport).transform.value.getMaxScaleOnAxis(),
      greaterThan(1),
    );
  });

  testWidgets('主画布收放队列自动对开，选对页、放大、键盘翻对与单页末尾都不丢定位', (tester) async {
    final reader = await open(
      tester,
      const Size(1290, 920),
      manuscript: const Manuscript(title: '小集', text: '甲\n乙\n丙\n丁\n戊\n己\n庚\n辛'),
      columns: 2,
    );
    final viewport = find.byType(BookViewport);
    BookViewport view() => tester.widget<BookViewport>(viewport);
    Future<void> settle() => settleReader(tester, reader);
    Future<void> tap(String text) => button(tester, reader, text);
    Future<void> toggle(String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await settle();
    }

    final anchor = reader.page!;
    expect(view().partner, isNull);
    await toggle('收起转换队列');
    expect(view().expanded, isFalse);
    expect(view().partner!.page.part, BookPart.contents);
    expect(view().onLeft, isTrue);
    expect(reader.page, same(anchor));
    await toggle('展开转换队列');
    expect(view().partner, isNull);
    expect(reader.page, same(anchor));
    tester.view.physicalSize = const Size(1800, 1000);
    await tester.pump();
    tester.view.physicalSize = const Size(930, 665);
    await settle();
    expect(view().partner, isNull);
    expect(reader.page, same(anchor));
    tester.view.physicalSize = const Size(1800, 1000);
    await settle();
    expect(view().partner!.page.part, BookPart.contents);
    expect(find.text('添加文档'), findsOneWidget);
    await tap('封面');
    expect(view().partner, isNull);
    await tap('目录');
    expect(view().partner!.page.part, BookPart.body);
    await tap('校对与批注');
    expect(reader.part, BookPart.body);
    await tap('完成校对');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle();
    expect(reader.page!.index, 1);
    expect(view().partner!.page.index, 2);
    final painted = find.descendant(
      of: viewport,
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SheetPainter,
      ),
    );
    final right = tester.getRect(painted.first);
    final left = tester.getRect(painted.last);
    expect(left.topRight, right.topLeft);
    expect(left.bottomRight, right.bottomLeft);
    expect(right.height, greaterThanOrEqualTo(540));
    await tap('校对与批注');
    final other = view().partner!.page;
    await tester.tapAt(at(tester, other, other.glyphs.first));
    await tester.pumpAndSettle();
    expect(reader.page, same(other));
    await tap('专名线');
    await settle();
    expect(reader.page!.glyphs.first.nameLine, isTrue);
    await tap('完成校对');
    await scrollWheel(tester, -90);
    expect(view().transform.value.getMaxScaleOnAxis(), greaterThan(1));
    await scrollWheel(tester, 500);
    await tester.tapAt(
      tester.getRect(viewport).centerLeft + const Offset(2, 0),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(reader.page!.index, 3);
    expect(view().partner, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle();
    expect(reader.page!.index, 2);
    await tester.tapAt(pagePoint(tester, reader.page!, const Offset(230, 400)));
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(view().expanded, isTrue);
    expect(reader.page!.index, 2);
    await tap('完成');
    expect(view().expanded, isFalse);
    expect(view().partner!.page.index, 1);
    tester.view.physicalSize = const Size(1000, 755);
    await settle();
    expect(view().partner, isNull);
    expect(reader.page!.index, 2);
    expect(reader.page!.glyphs.first.nameLine, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄屏触控选字不翻页，取消不写入，换稿不能套用旧选区', (tester) async {
    final reader = await open(tester, const Size(360, 740));
    await button(tester, reader, '校对');
    final p = reader.page!;
    final word = p.glyphs.where((g) => g.source.block == 1).toList();
    await drag(tester, p, word[1], word[2], kind: PointerDeviceKind.touch);
    await button(tester, reader, '改字');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('确认'), findsOneWidget);
    expect(find.text('确认').hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byType(TextField)).bottom, lessThan(420));
    await tester.enterText(find.byType(TextField), '別名');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(reader.page, same(p));
    expect(reader.canUndo, isFalse);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await drag(
      tester,
      p,
      word[1],
      p.glyphs.last,
      kind: PointerDeviceKind.touch,
    );
    expect(find.text('改字'), findsNothing);
    await drag(tester, p, word[1], word[2], kind: PointerDeviceKind.touch);
    await button(tester, reader, '改字');
    await tester.runAsync(
      () => reader.openDraft(const Manuscript(title: '別稿', text: '另一稿')),
    );
    await settleReader(tester, reader);
    expect(find.text('完成校对'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(reader.draft!.text, '另一稿');
  });

  testWidgets('简转繁下输入原字，夹注、标点和复制均用所选位置，校后注号仍可跳转', (tester) async {
    final reader = await open(
      tester,
      const Size(1060, 770),
      manuscript: const Manuscript(title: '書', text: '云橋【元稹注】記[1]。\n[1]人名。'),
    );
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    Future<void> select(String text) async {
      final leaf = reader.page!;
      final glyph = leaf.glyphs.firstWhere((g) => g.text == text);
      await tester.tapAt(at(tester, leaf, glyph));
      await tester.pumpAndSettle();
    }

    Future<void> tap(String text) => button(tester, reader, text);
    await tap('校对与批注');
    await select('雲');
    await tap('改字');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '云',
    );
    await tap('取消');
    await tester.tap(find.byTooltip('选字更多操作'));
    await tester.pumpAndSettle();
    await tap('复制');
    expect(copied, '雲');
    await select('稹');
    await tap('改字');
    await tester.enterText(find.byType(TextField), '微之');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleReader(tester, reader);
    expect(reader.draft!.text, startsWith('云橋【元微之注】'));
    await select('。');
    await tap('改字');
    await tester.enterText(find.byType(TextField), '！');
    await tap('确认');
    expect(reader.draft!.text, contains('[1]！'));
    await tap('完成校对');
    final marker = reader.page!.noteLinks.first;
    final viewport = tester.getRect(find.byType(BookViewport));
    await tester.tapAt(
      viewport.topLeft + marker.rect.center * (viewport.width / 550),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(reader.noteTarget, marker.target);
  });

  test('变长重排回原字位、混合删栏和撤销；导入稿按校改后的文字导出，不覆盖原件', () async {
    final engine = await startNativeEngine();
    final reader = Reader(engine);
    addTearDown(reader.shutdown);
    final tmp = await Directory.systemTemp.createTemp('moye-proof-');
    addTearDown(() => tmp.delete(recursive: true));
    final file = await File.fromUri(tmp.uri.resolve('元集.txt'))
        .writeAsString('# 卷首\n${'雨' * 18}元積[1]。\n[1] 字微之。');
    final original = await file.readAsBytes();
    await reader.openFile(file.path);
    await reader.configure(const LayoutOptions(columns: 1));
    await reader.goTo(1);
    final page = reader.page!;
    final wrong = page.glyphs.singleWhere((g) => g.text == '積');
    final span = (
      start: wrong.source,
      end: (block: wrong.source.block, byte: wrong.endByte),
    );
    await reader.replace(page, span, '稹字微之');
    expect(reader.failed, isFalse, reason: reader.message);
    expect(
      reader.page!.glyphs.any((g) => g.source == wrong.source && g.text == '稹'),
      isTrue,
    );
    expect(reader.canUndo, isTrue);
    await reader.replace(page, span, '甲');
    expect(reader.failed, isTrue);
    await reader.chooseOutput(tmp);
    await reader.export(await BookFonts.load(), BookFormat.epub, Rect.zero);
    final copy = await engine.openFile(
      reader.selected!.outputPath!,
      const LayoutOptions(),
    );
    final source = await engine.collationSource(copy.session);
    expect(source.blocks.map((b) => b.text).join(), contains('元稹字微之[1]'));
    expect(await file.readAsBytes(), original);
    await reader.remove(0);
    await reader.undo();
    expect(reader.canUndo, isTrue);
    await reader.undo();
    expect(reader.page!.sourceText, contains('元積'));
    expect(reader.selected!.outputPath, isNull);
  });

  test('OCR 手稿只校入队副本，撤销后可恢复原字、标题层级和换行', () async {
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    const scan = Manuscript(title: '影本', text: '## 题名\r\n元積。\r\n\r\n原文。');
    const span = (start: (block: 1, byte: 0), end: (block: 1, byte: 6));
    await reader.openDraft(
      scan,
      preserveCharacters: true,
      suspectColumns: const [span],
    );
    await reader.view(BookPart.body);
    await reader.replace(reader.page!, span, '元稹公');
    expect(reader.draft!.text, '## 题名\r\n元稹公。\r\n\r\n原文。');
    expect(reader.suspectColumns, isNull);
    expect(scan.text, contains('元積。'));
    await reader.configure(
      reader.options.copyWith(columns: 1, traditional: true),
    );
    await reader.undo();
    expect(reader.draft!.toJson(), scan.toJson());
    expect(reader.draft!.text, scan.text);
    expect(reader.book!.outline.single.level, 2);
    expect(reader.page!.sourceText, contains('元積。'));
  });
}
