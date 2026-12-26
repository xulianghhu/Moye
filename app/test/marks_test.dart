import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/page_image.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/sheet.dart';
import 'package:moye/src/workspace.dart';

import 'native.dart';
import 'proof_test.dart' show at, button, drag, open;
import 'workspace_test.dart' show settleReader;

Future<void> openNames(
  WidgetTester tester,
  Reader reader,
  BookPage page,
  Glyph glyph,
) async {
  expect(find.text('专名直线…'), findsNothing);
  await tester.tapAt(at(tester, page, glyph));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('选字更多操作'));
  await tester.pumpAndSettle();
  await button(tester, reader, '跨栏标专名');
  expect(find.text('跨栏标专名 · 正文第 ${page.index + 1} 页'), findsOneWidget);
}

Future<void> selectName(WidgetTester tester, int start, int end) async {
  final field = tester.state<EditableTextState>(find.byType(EditableText));
  final render = field.renderEditable;
  Offset caret(int index) => render.localToGlobal(
    render.getLocalRectForCaret(TextPosition(offset: index)).center,
  );
  final mouse = await tester.startGesture(
    caret(start),
    kind: PointerDeviceKind.mouse,
  );
  await mouse.moveTo(caret(end));
  await mouse.up();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('在本页拖选第二处同名，换字宽、段号和注号不混淆，可去线', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1150, 800);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.openDraft(
        const Manuscript(title: '遊記', text: '# 遊記[1]\n㓆王維遇王維。\n[1]舊稿。'),
      );
      await reader.view(BookPart.body);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    final before = reader.page!;
    expect(before.noteLinks.length, 2);
    await tap('详细排版');
    await tap('句读与标记');
    await tap('篇题波浪线');
    await tap('应用版式');
    expect(
      reader.page!.glyphs.where((g) => g.wave).map((g) => g.text).join(),
      '遊記',
    );
    await tap('校对与批注');
    for (final label in ['标为专名', '去除直线']) {
      final page = reader.page!;
      await openNames(
        tester,
        reader,
        page,
        page.glyphs.lastWhere((g) => g.text == '王'),
      );
      final offset = before.sourceText.lastIndexOf('王維');
      await selectName(tester, offset, offset + 2);
      expect(find.text('选中：王維'), findsOneWidget);
      await button(tester, reader, label);
      final marked = reader.page!.glyphs.where((g) => g.nameLine);
      if (label == '标为专名') {
        expect(marked.map((g) => g.source), [
          (block: 1, byte: 12),
          (block: 1, byte: 15),
        ]);
      } else {
        expect(marked, isEmpty);
      }
      expect(reader.page!.sourceText, before.sourceText);
      expect(reader.page!.noteLinks, before.noteLinks);
    }
  });

  testWidgets('对开点另一页跨栏标专名，只改所选同名，可去线和撤销', (tester) async {
    final reader = await open(
      tester,
      const Size(1350, 930),
      columns: 2,
      manuscript: const Manuscript(
        title: '遊記',
        text: '甲\n乙\n丙\n丁\n山山山山山山山山山王維與王維。\n末',
      ),
    );
    await tester.runAsync(() async {
      await reader.configure(
        reader.options.copyWith(gridRows: 10, smart: false),
      );
      await reader.goTo(1);
    });
    await settleReader(tester, reader);
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    Future<void> tap(String text) => button(tester, reader, text);
    await tap('校对与批注');
    final spread = tester.widget<BookViewport>(find.byType(BookViewport));
    final left = spread.partner!.page;
    expect(reader.page!.index, 1);
    expect(left.index, 2);
    expect(left.glyphs[9].column, isNot(left.glyphs[10].column));
    for (final action in ['取消', '标为专名', '去除直线']) {
      final page = reader.page!.index == 1 ? left : reader.page!;
      await openNames(tester, reader, page, page.glyphs[9]);
      expect(reader.page, same(page));
      await selectName(tester, 9, 11);
      expect(find.text('选中：王維'), findsOneWidget);
      await tap(action);
      expect(
        reader.page!.glyphs.where((g) => g.nameLine).map((g) => g.source),
        action == '标为专名'
            ? [left.glyphs[9].source, left.glyphs[10].source]
            : isEmpty,
      );
      if (action == '取消') expect(reader.canUndo, isFalse);
    }
    await tap('撤销');
    expect(reader.page!.glyphs.where((g) => g.nameLine), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄屏本栏标线不经菜单，横排不跨注号、隐藏符号，切稿后旧选区失效', (tester) async {
    const draft = Manuscript(title: '甲本', text: '甲乙[1]丙，丁\n[1]小注。');
    final reader = await open(tester, const Size(390, 844), manuscript: draft);
    await tester.runAsync(
      () => reader.configure(
        reader.options.copyWith(punctuation: Punctuation.plain),
      ),
    );
    await settleReader(tester, reader);
    Future<void> tap(String text) => button(tester, reader, text);
    await tap('校对');
    for (final action in ['专名线', '去除直线']) {
      final page = reader.page!;
      await drag(
        tester,
        page,
        page.glyphs.first,
        page.glyphs[1],
        kind: PointerDeviceKind.touch,
      );
      await tap(action);
      expect(
        reader.page!.glyphs.where((g) => g.nameLine).length,
        action == '专名线' ? 2 : 0,
      );
    }
    final page = reader.page!;
    await openNames(tester, reader, page, page.glyphs.first);
    for (final (start, end, reason) in [(0, 6, '选区含注号'), (5, 8, '受保护的隐藏符号')]) {
      await selectName(tester, start, end);
      expect(find.textContaining(reason), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '标为专名'))
            .onPressed,
        isNull,
      );
    }
    await selectName(tester, 0, 2);
    expect(find.text('选中：甲乙'), findsOneWidget);
    await tester.runAsync(
      () => reader.openDraft(const Manuscript(title: '乙本', text: '甲乙')),
    );
    await settleReader(tester, reader);
    await tap('标为专名');
    expect(reader.book!.title, '乙本');
    expect(reader.canUndo, isFalse);
    expect(reader.page!.glyphs.any((g) => g.nameLine), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  test('专名只影响本稿正文 PNG，不改变目录、原稿或另一份同文稿', () async {
    final engine = await startNativeEngine();
    addTearDown(engine.shutdown);
    final fonts = await BookFonts.load();
    const options = LayoutOptions(titleWave: true);
    const draft = Manuscript(title: '題', text: '# 洛陽\n洛陽。');
    final book = await engine.open(draft, options);
    Future<List<int>?> png(BookPage page) => PageImage(page).render(
      fonts: fonts,
      options: options,
      cancelled: () => false,
      read: (_, _) => throw StateError('不应重读正文'),
    );
    final first = (await engine.page(book.session, 0)).page!;
    final before = await png(first);
    const name = (start: (block: 1, byte: 0), end: (block: 1, byte: 6));
    await engine.setName(book.session, name, true);
    final current = (await engine.page(book.session, 0)).page!;
    expect(current.sourceText, first.sourceText);
    expect(await png(current), isNot(equals(before)));
    final index = await engine.page(book.session, 0, part: BookPart.contents);
    expect(index.page!.printedGlyphs.any((g) => g.wave || g.nameLine), isFalse);
    final second = await engine.open(draft, options);
    expect(await png((await engine.page(second.session, 0)).page!), before);
    await engine.setName(book.session, name, false);
    expect(await png((await engine.page(book.session, 0)).page!), before);
  });
}
