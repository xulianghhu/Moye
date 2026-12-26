import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/layout_details.dart';
import 'package:moye/src/origin_comparison.dart';
import 'package:moye/src/sheet.dart';
import 'package:moye/src/workbench.dart';
import 'package:moye/src/workspace.dart';

import 'proof_test.dart' show at, button, open;
import 'workspace_test.dart' show settleReader;

void main() {
  testWidgets('窄屏封面和全屏都能开始校对，键盘上方可写眉批', (tester) async {
    final reader = await open(
      tester,
      const Size(360, 680),
      manuscript: example,
    );
    await tester.runAsync(() => reader.view(BookPart.cover));
    await settleReader(tester, reader);
    await button(tester, reader, '校对');
    expect(reader.part, BookPart.body);
    await button(tester, reader, '完成校对');
    await tester.tap(find.byTooltip('全屏阅读'));
    await settleReader(tester, reader);
    expect(find.text('校对').hitTestable(), findsOneWidget);
    await button(tester, reader, '校对');
    final page = reader.page!;
    final g = page.glyphs.firstWhere((g) => !g.hidden && g.advance > 0);
    await tester.tapAt(at(tester, page, g));
    await tester.pumpAndSettle();
    await button(tester, reader, '眉批');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '試批');
    expect(tester.getBottomLeft(find.text('确认')).dy, lessThan(360));
    await button(tester, reader, '确认');
    tester.view.resetViewInsets();
    await settleReader(tester, reader);
    expect(reader.page!.annotations.glyphs.map((g) => g.text).join(), '試批');
    await button(tester, reader, '完成校对');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('手机校改时横竖切换与键盘收放保留选字、输入及撤销', (tester) async {
    final reader = await open(tester, const Size(360, 740));
    final original = reader.draft!.text;
    const insets = FakeViewPadding(top: 36, bottom: 24);
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    await tester.pumpAndSettle();
    final nav = tester.getRect(find.text('阅读'));
    expect(nav.bottom, lessThan(740 - 24));
    expect(tester.getTopLeft(find.text('墨叶')).dy, greaterThan(36));
    expect(tester.getSize(find.byType(BookViewport)).width, greaterThan(270));
    await button(tester, reader, '校对');
    final page = reader.page!;
    final glyph = page.glyphs.firstWhere((g) => g.text == '積');
    await tester.tapAt(at(tester, page, glyph));
    await tester.pumpAndSettle();
    await button(tester, reader, '改字');
    await tester.enterText(find.byType(TextField), '稹');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(find.text('阅读'), findsNothing);
    expect(find.text('确认').hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(740, 360);
    tester.view.padding = const FakeViewPadding(left: 32, right: 32);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    expect(find.text('稹'), findsOneWidget);
    expect(tester.getBottomLeft(find.text('确认')).dy, lessThan(160));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await button(tester, reader, '确认');
    expect(reader.draft!.text, original.replaceFirst('積', '稹'));
    await button(tester, reader, '撤销');
    expect(reader.draft!.text, original);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('完成校对'), findsNothing);
    expect(reader.selected!.unsaved, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('紧凑队列可换稿，导出返回不标记已保存，示例不能保存或生成', (tester) async {
    final reader = await open(tester, const Size(390, 844));
    final entry = reader.selected!;
    final page = reader.page;
    await tester.runAsync(() => reader.openDraft(example));
    await settleReader(tester, reader);
    await button(tester, reader, '书稿与输出');
    expect(find.byType(DocumentQueue), findsOneWidget);
    await button(tester, reader, entry.name);
    expect(reader.selected, same(entry));
    expect(reader.page, same(page));
    await button(tester, reader, '书稿与输出');
    await button(tester, reader, '生成与导出');
    expect(find.text('批量生成 PDF'), findsOneWidget);
    expect(find.text('仅导出选中稿 PDF'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(entry.unsaved, isTrue);
    expect(entry.generated, isNull);

    await tester.runAsync(reader.resetToExample);
    await settleReader(tester, reader);
    tester.view.physicalSize = const Size(740, 320);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('转换队列'));
    await tester.pumpAndSettle();
    expect(find.text('添加文档').hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '保存书稿'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '生成与导出'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('返回书页'));
    await tester.pumpAndSettle();
    expect(find.byType(BookViewport), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄窗与矮屏放大文字后仍可翻页、查看队列并返回', (tester) async {
    final reader = await open(
      tester,
      const Size(390, 844),
      manuscript: example,
    );
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in [
      const Size(360, 620),
      const Size(360, 320),
      const Size(740, 300),
    ]) {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      expect(find.byTooltip('跳转页码').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('转换队列'));
      await tester.pumpAndSettle();
      final generate = find.text('生成与导出');
      await tester.ensureVisible(generate);
      await tester.pumpAndSettle();
      expect(generate.hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('底栏排版可取消或应用，不切换正文会话', (tester) async {
    final reader = await open(tester, const Size(360, 640));
    final session = reader.book!.session;
    final original = reader.options;
    for (final apply in [false, true]) {
      await button(tester, reader, '排版');
      expect(find.byType(LayoutDetails), findsOneWidget);
      final stops = find.text('句读');
      await tester.ensureVisible(stops);
      await tester.pumpAndSettle();
      await button(tester, reader, '句读');
      final plain = find.text('白文');
      await tester.ensureVisible(plain);
      await tester.pumpAndSettle();
      await tester.tap(plain);
      await settleReader(tester, reader);
      expect(reader.options, original);
      if (apply) {
        await button(tester, reader, '应用');
        expect(reader.options.punctuation, Punctuation.plain);
      } else {
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(reader.options, original);
      }
      expect(reader.book!.session, session);
      expect(reader.part, BookPart.body);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('无原叶可看打开时原文，手标卷叶后默认书影并说明限制', (tester) async {
    final reader = await open(tester, const Size(390, 844));
    final page = reader.page!;
    await button(tester, reader, '对照');
    expect(find.textContaining('㓆元積與元稹同名'), findsOneWidget);
    await button(tester, reader, '书影');
    expect(find.textContaining('本页没有原叶'), findsOneWidget);
    await tester.tap(find.byTooltip('退出对照'));
    await settleReader(tester, reader);
    expect(reader.page, same(page));
    final g = page.glyphs.first;
    await tester.runAsync(
      () => reader.setFolio(
        page,
        (start: g.source, end: (block: g.source.block, byte: g.endByte)),
        {'volume': '三', 'leaf': '十二', 'verso': true},
      ),
    );
    await settleReader(tester, reader);
    final marked = reader.page!;
    await button(tester, reader, '对照');
    expect(find.text('原卷三·第十二叶背'), findsWidgets);
    expect(find.byType(OriginComparison), findsOneWidget);
    expect(find.textContaining('仅标记了卷叶，没有关联书影'), findsOneWidget);
    await button(tester, reader, '重排页');
    expect(find.byTooltip('退出对照'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(reader.page, same(marked));
    expect(reader.canUndo, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('白文变长校改仍能对原文，跨宽窄保留甲乙取舍，返回和切换均确认放弃', (tester) async {
    const base = Manuscript(title: '甲稿', text: '东风拂过小桥，桃花映水。');
    const other = Manuscript(title: '乙稿', text: '春风轻拂小桥，桃花映水。');
    final reader = await open(tester, const Size(1400, 1000), manuscript: base);
    final entry = reader.selected!;
    await tester.runAsync(() async {
      await reader.openDraft(other);
      await reader.select(entry);
      await reader.configure(
        reader.options.copyWith(punctuation: Punctuation.plain),
      );
      await reader.replace(reader.page!, (
        start: (block: 0, byte: 0),
        end: (block: 0, byte: 33),
      ), '东风轻轻拂过小桥，桃花映水');
    });
    await settleReader(tester, reader);
    final original = reader.page!;
    expect(original.sourceText, '東風輕輕拂過小橋，桃花映水。');
    expect(
      original.glyphs.where((g) => !g.hidden).map((g) => g.text).join(),
      '東風輕輕拂過小橋桃花映水',
    );
    Future<void> tap(String label) => button(tester, reader, label);
    await tap('对照');
    expect(find.text(base.text), findsOneWidget);
    expect(find.text('本段已校改'), findsOneWidget);
    await tap('版本');
    await tap('乙稿');
    await tap('取乙');
    await tester.enterText(find.byType(TextFormField), '据乙本重校');
    final closing = Workspace.confirmExit(
      tester.element(find.byType(Workspace)),
      reader,
    );
    await tester.pumpAndSettle();
    await tap('继续对勘');
    expect(await closing, isFalse);
    tester.view.physicalSize = const Size(390, 844);
    await settleReader(tester, reader);
    expect(find.text('据乙本重校'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap('继续对勘');
    tester.view.physicalSize = const Size(1400, 1000);
    await settleReader(tester, reader);
    expect(find.text('据乙本重校'), findsOneWidget);
    for (final label in ['阅读', '校对与批注', '目录']) {
      await tap(label);
      await tap('继续对勘');
      expect(find.text('据乙本重校'), findsOneWidget);
      expect(reader.page, same(original));
    }
    await tap('阅读');
    await tap('放弃');
    expect(find.byType(OriginComparison), findsNothing);
    expect(reader.confirmCollation, isNull);
    expect(reader.page, same(original));
    expect(reader.selected, same(entry));
    expect(reader.queue, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });
}
