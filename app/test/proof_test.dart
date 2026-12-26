import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/main.dart';
import 'package:moye/src/book.dart';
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
  final finder = find.byType(BookViewport);
  final viewport = tester.widget<BookViewport>(finder);
  final area = tester.getRect(finder);
  final left = viewport.painter.page == leaf
      ? viewport.onLeft
      : !viewport.onLeft;
  final width = area.width / (viewport.partner == null ? 1 : 2);
  final dx = viewport.partner != null && !left ? width : 0.0;
  final pos = Offset(
    dx + g.x * width / leaf.width,
    (g.y + g.advance / 2) * area.height / leaf.height,
  );
  return area.topLeft +
      MatrixUtils.transformPoint(viewport.transform.value, pos);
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
  testWidgets('原字边界与中文组词：就地改字、反选同名加线、去线与快捷撤销', (tester) async {
    final reader = await open(tester, const Size(1080, 800));
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('校改');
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
    await tap('加专名线');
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
    await tap('完成校改');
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
    await button(tester, reader, '校改');
    final viewport = find.byType(BookViewport);
    final view = tester.widget<BookViewport>(viewport);
    final right = view.painter.page;
    final left = view.partner!.page;
    expect(view.onLeft, isFalse);
    await drag(tester, left, left.glyphs.first, left.glyphs[1]);
    expect(reader.page, same(left));
    await button(tester, reader, '加专名线');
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
    await button(tester, reader, '完成校改');
    await scrollWheel(tester, -90);
    expect(
      tester.widget<BookViewport>(viewport).transform.value.getMaxScaleOnAxis(),
      greaterThan(1),
    );
  });

  testWidgets('窄屏触控选字不翻页，取消不写入，换稿不能套用旧选区', (tester) async {
    final reader = await open(tester, const Size(360, 740));
    await button(tester, reader, '校改');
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
    expect(find.text('完成校改'), findsNothing);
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
    await tap('校改');
    await select('雲');
    await tap('改字');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '云',
    );
    await tap('取消');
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
    await tap('完成校改');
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
