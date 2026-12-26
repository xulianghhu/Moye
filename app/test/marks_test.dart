import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/fonts.dart';
import 'package:moye/src/page_image.dart';
import 'package:moye/src/panels.dart';
import 'package:moye/src/reader.dart';

import 'native.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('在本页拖选第二处同名，换字宽、段号和注号不混淆，可去线', (tester) async {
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
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: reader,
              builder: (_, _) => LayoutPanel(
                reader: reader,
                fonts: fonts,
                onChange: reader.configure,
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      final elapsed = Stopwatch()..start();
      while (reader.busy && elapsed.elapsed < const Duration(seconds: 10)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(reader.busy, isFalse);
      expect(reader.failed, isFalse, reason: reader.message);
    }

    final before = reader.page!;
    expect(before.noteLinks.length, 2);
    await tap('篇题波浪线');
    expect(
      reader.page!.glyphs.where((g) => g.wave).map((g) => g.text).join(),
      '遊記',
    );
    for (final label in ['标为专名', '去除直线']) {
      await tap('专名直线…');
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      final render = field.renderEditable;
      final offset = before.sourceText.lastIndexOf('王維');
      Offset at(int index) => render.localToGlobal(
        render.getLocalRectForCaret(TextPosition(offset: index)).center,
      );
      final mouse = await tester.startGesture(
        at(offset),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveTo(at(offset + 2));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('选中：王維'), findsOneWidget);
      await tap(label);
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
