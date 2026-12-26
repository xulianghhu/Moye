import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/main.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/cover.dart';
import 'package:moye/src/engine.dart';
import 'package:moye/src/files.dart' show macDocuments;
import 'package:moye/src/fonts.dart';
import 'package:moye/src/layout_details.dart';
import 'package:moye/src/panels.dart'
    show TemplateStrip, muted, noticeColor, progressColor, savedColor, seal;
import 'package:moye/src/preferences.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/scan.dart';
import 'package:moye/src/scan_draft.dart';
import 'package:moye/src/scan_image.dart';
import 'package:moye/src/scan_zones.dart';
import 'package:moye/src/sheet.dart';
import 'package:moye/src/workbench.dart';
import 'package:moye/src/workspace.dart';

import 'native.dart';

class _LocationReader extends Reader {
  _LocationReader(super.engine);

  (String, bool)? opened;

  @override
  Future<void> openLocation(String path, {bool folder = false}) async {
    opened = (path, folder);
  }
}

// Hold the first page read after a real in-place edit across a full frame.
class _DelayedPage extends Fake implements Engine {
  _DelayedPage(this.native);
  final Engine native;
  final resume = Completer<void>();
  bool editing = false;
  bool waiting = false;

  @override
  Future<OpenBook> openFile(String path, LayoutOptions options) =>
      native.openFile(path, options);

  @override
  Future<SamplePages> samplePages(int session, {int? current}) =>
      native.samplePages(session, current: current);

  @override
  Future<OpenBook> remove(int session, int index, {int? column}) {
    editing = true;
    return native.remove(session, index, column: column);
  }

  @override
  Future<OpenBook> removeColumns(int session, ColumnRange columns) {
    editing = true;
    return native.removeColumns(session, columns);
  }

  @override
  Future<PageResult> page(
    int session,
    int index, {
    BookPart part = BookPart.body,
    BookOptions book = const BookOptions(),
    bool deferTargets = true,
  }) async {
    if (editing) {
      waiting = true;
      await resume.future;
    }
    return native.page(
      session,
      index,
      part: part,
      book: book,
      deferTargets: deferTargets,
    );
  }

  @override
  Future<void> shutdown() => native.shutdown();
}

Future<void> settleReader(WidgetTester tester, Reader reader) async {
  await tester.pump();
  // The measured canvas may request a partner leaf after its first layout.
  await tester.pump();
  // Native export and font I/O run on a real clock, not tester.pump's clock.
  final elapsed = Stopwatch()..start();
  while (reader.busy ||
      find.byType(LinearProgressIndicator).evaluate().isNotEmpty ||
      find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
    if (elapsed.elapsed > const Duration(seconds: 10)) {
      fail('等待工作台空闲超时：${reader.activity ?? '载入预览'}');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
  expect(reader.busy, isFalse);
  expect(reader.failed, isFalse, reason: reader.message);
}

Future<void> scrollWheel(WidgetTester tester, double dy, {Offset? at}) async {
  final mouse = TestPointer(42, PointerDeviceKind.mouse);
  final position = at ?? tester.getCenter(find.byType(BookViewport));
  await tester.sendEventToBinding(mouse.hover(position));
  await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
  await tester.pumpAndSettle();
}

Color? textColor(WidgetTester tester, Finder label, {String? part}) {
  final text = tester.renderObject<RenderParagraph>(label).text;
  final offset = part == null ? 0 : text.toPlainText().indexOf(part);
  expect(offset, greaterThanOrEqualTo(0));
  return text.getSpanForPosition(TextPosition(offset: offset))?.style?.color ??
      text.style?.color;
}

Future<void> activateByTab(WidgetTester tester, Finder target) async {
  final label = tester.element(target);
  final focus = Focus.of(label);
  final steps = FocusScope.of(label).traversalDescendants.length;
  for (var i = 0; i < steps && !focus.hasPrimaryFocus; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(focus.hasPrimaryFocus, isTrue);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
}

Finder formatItem(BookFormat format) => find.byWidgetPredicate(
  (w) => w is CheckedPopupMenuItem<BookFormat> && w.value == format,
);

Finder swatch(String label) => find.byWidgetPredicate(
  (w) => w is PaletteSwatch && w.label == label,
  description: '样片 $label',
);

Finder inLayout(Finder target) =>
    find.descendant(of: find.byType(LayoutDetails), matching: target);

Future<void> layoutTap(
  WidgetTester tester,
  Reader reader,
  Finder target,
) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await settleReader(tester, reader);
}

Future<void> compactLayout(
  WidgetTester tester,
  Reader reader,
  String label,
) async {
  await layoutTap(tester, reader, find.text('排版'));
  expect(find.byType(LayoutDetails), findsOneWidget);
  await layoutTap(tester, reader, inLayout(find.text(label)));
}

Future<void> chooseFormat(WidgetTester tester, BookFormat format) async {
  await tester.tap(find.byType(PopupMenuButton<BookFormat>));
  await tester.pumpAndSettle();
  await tester.tap(formatItem(format));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('桌面从校改切到原叶对照，按正文页翻看并原位退出，不猜缺失书影', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 840);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(const Manuscript(title: '校本', text: '甲\n乙\n丙'));
      await reader.configure(const LayoutOptions(columns: 1));
      await reader.view(BookPart.body);
      await reader.setFolio(
        reader.page!,
        (start: (block: 0, byte: 0), end: (block: 0, byte: 3)),
        {'volume': '二', 'leaf': '十', 'verso': true},
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final options = reader.options;
    await tester.tap(find.text('校对与批注'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('对照'));
    await settleReader(tester, reader);
    expect(find.byType(DocumentQueue), findsNothing);
    expect(find.textContaining('仅标记了卷叶，没有关联书影'), findsOneWidget);
    expect(find.text('重排页'), findsOneWidget);
    await tester.tap(find.byTooltip('下一正文页'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    expect(find.textContaining('本页没有原叶记录'), findsOneWidget);
    await tester.tap(find.text('阅读'));
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, '乙');
    expect(reader.options, same(options));
    expect(find.byType(DocumentQueue), findsOneWidget);
    await tester.tap(find.text('对照'));
    await settleReader(tester, reader);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(BookViewport), findsOneWidget);
    expect(reader.page!.index, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('宽屏顶栏切换稿件与收放队列，详细排版可直接进入且取消不动本稿', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 1000);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      for (final title in ['甲稿', '乙稿']) {
        await reader.openDraft(
          Manuscript(title: title, text: '$title\n雙行【小注】原文'),
        );
        await reader.view(BookPart.body);
      }
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final paper = tester.getRect(find.byType(BookViewport));
    expect(
      tester.getRect(find.byType(DocumentQueue)).width,
      inInclusiveRange(390, 465),
    );
    expect(find.text('保存书稿'), findsOneWidget);
    await tester.tap(find.byTooltip('收起转换队列'));
    await settleReader(tester, reader);
    expect(find.byType(DocumentQueue), findsNothing);
    expect(
      tester.getRect(find.byType(BookViewport)).center.dx,
      lessThan(paper.center.dx),
    );
    await tester.tap(find.byTooltip('切换文稿'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<QueueEntry>, '甲稿'),
    );
    await settleReader(tester, reader);
    expect(reader.selected, reader.queue.first);
    await tester.tap(find.byTooltip('展开转换队列'));
    await settleReader(tester, reader);
    final page = reader.page;
    final options = reader.options;
    await tester.tap(find.text('详细排版'));
    await settleReader(tester, reader);
    expect(find.text('应用版式'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await settleReader(tester, reader);
    await tester.tap(find.text('取消'));
    await settleReader(tester, reader);
    expect(reader.page, same(page));
    expect(reader.options, same(options));
    await tester.tap(find.byTooltip('打开文稿处理'));
    await settleReader(tester, reader);
    expect(find.text('智能排版'), findsOneWidget);
    await layoutTap(tester, reader, find.text('取消'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('未保存书稿在退出和清空前提示，取消保留队列，保存后不再拦截退出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 740);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late Directory root;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('moye-exit-');
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(const Manuscript(title: '未刊', text: '手稿'));
    });
    addTearDown(reader.dispose);
    addTearDown(() => root.delete(recursive: true));
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    expect(find.textContaining('书稿未保存'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('保存书稿…'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(Workspace));
    final exit = Workspace.confirmExit(context, reader);
    await tester.pumpAndSettle();
    expect(find.text('有 1 份书稿尚未保存'), findsOneWidget);
    await tester.tap(find.text('返回工作台'));
    await tester.pumpAndSettle();
    expect(await exit, isFalse);
    final removal = DocumentQueue.confirmRemoval(context, reader);
    await tester.pumpAndSettle();
    expect(find.textContaining('生成成品不能代替保存书稿'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await removal;
    expect(reader.queue.single.draft!.text, '手稿');
    await tester.runAsync(
      () => reader.saveManuscript(Rect.zero, directory: root),
    );
    await settleReader(tester, reader);
    expect(find.textContaining('书稿未保存'), findsNothing);
    expect(await Workspace.confirmExit(context, reader), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  test('分区按指定正文顺序归入双行夹注，遮罩不入稿，旧稿可恢复', () {
    final gloss = ScanZone(
      3,
      const Rect.fromLTWH(.4, .2, .2, .6),
      ZoneKind.gloss,
      parentId: 1,
    );
    final plan = ScanPlan([
      ScanZone(2, const Rect.fromLTWH(.2, .1, .1, .6), ZoneKind.body),
      gloss,
      ScanZone(1, const Rect.fromLTWH(.7, .1, .1, .6), ZoneKind.body),
      ScanZone(4, const Rect.fromLTWH(.8, .1, .1, .6), ZoneKind.rail),
      ScanZone(5, const Rect.fromLTWH(.1, .8, .3, .1), ZoneKind.figure),
    ]);
    expect(plan.gloss, [false, false, true, true]);
    expect(plan.lanes[2].left, greaterThan(plan.lanes[3].left));
    expect(plan.masks, hasLength(2));
    final page = plan.compose(8, [
      for (final s in ['先', '文', '右', '左'])
        {'text': s, 'cells': 1, 'confidence': .5},
    ]);
    expect(page.text, '先\n文【右左】');
    expect(page.at(4)!.parentId, 1);
    expect(page.at(5)!.kind, ZoneKind.gloss);
    page.previous = ScanPage(8)..text = '原先人工修订';
    final restored = ScanPage.read(jsonDecode(jsonEncode(page)), 8);
    expect(restored.previous!.text, '原先人工修订');
    expect(restored.plan[1].parentId, 1);
    gloss.parentId = 7;
    expect(plan.validate, throwsFormatException);
  });

  testWidgets('手动画框并重画，分区识别预览不改旧稿', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    final page = ScanPage(0)..text = '人工校正';
    final png = await tester.runAsync(
      () => rootBundle.load('assets/papers/xuan.png'),
    );
    ScanPlan? seen;
    await tester.pumpWidget(
      MoyeApp(
        home: Scaffold(
          body: ZoneDialog(
            page: page,
            image: MemoryImage(Uint8List.sublistView(png!)),
            size: const Size(1800, 1200),
            read: (plan) async {
              seen = plan;
              return plan.compose(0, [
                {'text': '重识结果', 'cells': 4, 'confidence': .75},
              ]);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(InteractiveViewer));
    Future<void> draw(String name, double x) async {
      await tester.tap(find.text(name));
      await tester.pump();
      await tester.dragFrom(
        rect.topLeft + Offset(x * rect.width, rect.height * .1),
        Offset(rect.width * .12, rect.height * .7),
      );
      await tester.pumpAndSettle();
    }

    await draw('＋正文', .6);
    await draw('重画', .5);
    await draw('＋版心', .3);
    await tester.tap(find.text('预览识别'));
    await tester.pumpAndSettle();
    expect(seen!.lanes.single.left, closeTo(.5, .01));
    expect(seen!.masks.single.left, closeTo(.3, .01));
    expect(find.text('替换本页并保留旧稿'), findsOneWidget);
    expect(page.text, '人工校正');
  });

  test('疑栏成稿只映射保留文字，跳过空行和标题前缀并按 UTF-8 分段', () {
    final skipped = ScanPage(1)
      ..omitted = true
      ..text = '不排';
    final page = ScanPage(5)
      ..recognize([
        {
          'text': '# 篇首',
          'cells': 4,
          'box': [.6, .1, .2, .8],
          'confidence': 1.0,
        },
        {
          'text': '𠀀甲乙',
          'cells': 3,
          'box': [.2, .1, .2, .8],
          'confidence': .4,
        },
      ]);
    page.edit('# 篇首𠀀甲乙');
    page.edit('# 篇首𠀀甲\n\n乙');
    final draft = ScanManuscript('试', [skipped, page]);
    expect(draft.suspectColumns, [
      (start: (block: 0, byte: 6), end: (block: 0, byte: 13)),
      (start: (block: 1, byte: 0), end: (block: 1, byte: 3)),
    ]);
    page.columns.last.checked = true;
    expect(ScanManuscript('试', [page]).suspectColumns, isEmpty);
    page.edit('跨栏重写');
    expect(ScanManuscript('试', [page]).suspectColumns, isEmpty);
  });

  test('书影锚点跟随段内增删换行，跨栏覆盖不猜位置', () {
    final page = ScanPage(2)
      ..recognize([
        {
          'text': '書𠀀',
          'cells': 2,
          'box': [.6, .1, .2, .8],
          'confidence': .95,
        },
        {
          'text': '左閒',
          'cells': 3,
          'box': [.2, .1, .2, .8],
          'confidence': .5,
        },
      ]);
    final first = page.columns.first;
    final last = page.columns.last;
    expect(first.suspect, isFalse);
    expect(last.suspect, isTrue);
    page.edit('書\n𠀀\n左閒');
    expect(page.at(3), first);
    expect(page.at(5), last);
    page.edit('書\n𠀀左閒');
    expect(page.at(4), last);
    page.edit('書\n𠀀左欄');
    final restored = ScanPage.read(jsonDecode(jsonEncode(page)), 2);
    expect(restored.at(4)!.box, last.box);
    expect(restored.at(4)!.original, '左閒');
    restored.edit('新句');
    expect(restored.at(0), isNull);
    expect(restored.columns.every((c) => !c.linked && c.suspect), isTrue);
  });

  test('复读确认只改所选栏，增删补字后恢复坐标，拒绝过期或已确认的校稿', () {
    final page = ScanPage(0)
      ..recognize([
        {
          'text': '甲',
          'cells': 1,
          'box': [.6, .1, .2, .8],
        },
        {
          'text': '甲',
          'cells': 1,
          'box': [.2, .1, .2, .8],
        },
      ]);
    final first = page.columns.first..checked = true;
    final last = page.columns.last;
    page.edit('甲甲', active: first);
    page.replaceReading(first, '甲', '甲𠀀');
    expect(first.checked, isFalse);
    expect(page.at(3), last);
    expect(page.text, '甲𠀀甲');
    expect(() => page.replaceReading(first, '甲', '丙'), throwsFormatException);
    page.replaceReading(first, '甲𠀀', '甲');
    expect(page.at(1), last);
    page.reviewed = true;
    expect(() => page.replaceReading(first, '甲', '乙'), throwsFormatException);
    expect(page.text, '甲甲');
  });

  testWidgets('从队列选两份底本，按处取舍，另排副本并重开校记', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1080, 820);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(title: '溪記乙本', text: '# 溪記\n山青水遠，舟過橋。'),
      );
      await reader.openDraft(
        const Manuscript(title: '溪記甲本', text: '# 溪記\n山清水遠，舟初過橋。'),
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    Future<void> menu(String item) async {
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    await menu('两种底本对勘…');
    await tester.tap(find.widgetWithText(ListTile, '溪記乙本'));
    await settleReader(tester, reader);
    expect(find.textContaining('第 1 / 2 处'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '排印校订副本'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('取乙'));
    await tester.enterText(find.byType(TextFormField), '从乙作青');
    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(find.textContaining('甲多'), findsOneWidget);
    await tester.tap(find.text('取甲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('排印校订副本'));
    await settleReader(tester, reader);
    expect(reader.queue, hasLength(3));
    expect(reader.draft!.text, '# 溪記\n山青水遠，舟初過橋。');
    expect(reader.options.traditional, isFalse);
    expect(reader.queue[1].draft!.text, contains('山清'));
    expect(reader.collationNotes, contains('从乙作青'));
    await menu('查看校记…');
    expect(find.textContaining('按：从乙作青'), findsOneWidget);
    expect(find.text('复制全部校记'), findsOneWidget);
  });

  testWidgets('从更多操作核查当前稿、按码点补排、定位第二处并高亮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 780);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(title: '石記', text: '山﨑。石﨑。□'),
        preserveCharacters: true,
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('缺字与异体字清单…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.runAsync(() async => reader.proofPage(reader.book!, 0));
    await tester.pumpAndSettle();
    expect(find.textContaining('无可靠 OCR'), findsOneWidget);
    expect(find.text('缺字 2 · 可补 2'), findsOneWidget);
    await tester.tap(find.text('用其他内置字体补字'));
    await settleReader(tester, reader);
    expect(reader.publication.supplement, isTrue);
    expect(find.text('已补 2 · 仍缺 0'), findsOneWidget);
    await tester.tap(find.byTooltip('下一处').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('已补排'));
    await settleReader(tester, reader);
    expect(reader.part, BookPart.body);
    expect(reader.proofTarget, (block: 0, byte: 12));
    expect(reader.page!.supplement, isTrue);
    expect(reader.draft!.text, '山﨑。石﨑。□');
  });

  testWidgets('书影按选页顺序校对：停止后续读不覆盖修改，失败页须手录或明确跳过', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final first = Completer<List<Json>>();
    final reads = <int>[];
    var closed = false;
    late Directory library;
    ScanDraft? resume;
    final originalDigest = base64Encode(Uint8List(32));
    var digest = originalDigest;
    final previewed = <int>[];
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 250; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (ready()) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      fail('等待校稿读写超时');
    }

    late Reader reader;
    late Uint8List preview;
    await tester.runAsync(() async {
      reader = Reader(await startNativeEngine());
      library = await Directory.systemTemp.createTemp('moye-scan-test-');
      preview = Uint8List.sublistView(
        await rootBundle.load('assets/papers/xuan.png'),
      );
    });
    addTearDown(reader.dispose);
    addTearDown(() => library.delete(recursive: true));
    messenger.setMockMethodCallHandler(macDocuments, (call) async {
      switch (call.method) {
        case 'scanOpen':
        case 'scanResume':
          return {
            'count': 6,
            'digest': digest,
            'bookmark': Uint8List.fromList([42]),
          };
        case 'scanPreview':
          previewed.add(call.arguments as int);
          return {'data': preview, 'width': 90, 'height': 60};
        case 'scanCompare':
          final args = call.arguments as Map;
          expect(args['index'], 1);
          final right = args['column'] == 0;
          expect(args['box'], [right ? .6 : .2, .1, closeTo(.2, .00001), .8]);
          return {'data': preview, 'text': right ? '又𠀀' : '左邊欄'};
        case 'scanRead':
          reads.add(call.arguments as int);
          if (reads.length == 1) return first.future;
          if (reads.length == 2) {
            throw PlatformException(code: 'scan', message: '未检出竖栏');
          }
          return <String>[];
        case 'scanClose':
          closed = true;
          return null;
        default:
          throw MissingPluginException(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(macDocuments, null));
    await tester.pumpWidget(
      MoyeApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => ScanDialog(
                  reader: reader,
                  path: '/book/書影.pdf',
                  library: library,
                  draft: resume,
                ),
              ),
              child: const Text('打开书影'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开书影'));
    await tester.pumpAndSettle();
    final input = find.byType(TextField).last;
    await tester.enterText(input, '7');
    await tester.tap(find.text('开始识别'));
    await tester.pumpAndSettle();
    expect(find.textContaining('页码超出范围'), findsOneWidget);
    expect(reads, isEmpty);
    await tester.enterText(input, '6,2-3,3');
    await tester.tap(find.text('开始识别'));
    await waitFor(() => reads.isNotEmpty);
    await tester.tap(find.text('停止'));
    first.complete([
      {
        'text': '右欄',
        'cells': 2,
        'box': [.6, .1, .2, .8],
        'confidence': .95,
      },
      {
        'text': '左閒',
        'cells': 3,
        'box': [.2, .1, .2, .8],
        'confidence': .5,
      },
    ]);
    await waitFor(() => find.text('继续识别').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(reads, [1]);
    expect(tester.widget<TextField>(input).controller!.text, '右欄\n左閒');
    await tester.tap(find.text('下一疑栏 · 1'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(input)
          .controller!
          .selection
          .textInside('右欄\n左閒'),
      '左閒',
    );
    final image = find.byType(ScanImage);
    expect(tester.widget<ScanImage>(image).active!.original, '左閒');
    final rect = tester.getRect(image);
    await tester.tapAt(rect.center + Offset(rect.width * .2, 0));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(input)
          .controller!
          .selection
          .textInside('右欄\n左閒'),
      '右欄',
    );
    final body = tester.widget<TextField>(input).controller!;
    await tester.tap(find.text('原图复读'));
    await tester.pumpAndSettle();
    expect(body.text, '右欄\n左閒');
    await tester.tap(find.text('2 · 欄 → 𠀀'));
    await tester.pump();
    expect(body.text, '右欄\n左閒');
    await tester.tap(find.text('替换所选字'));
    await tester.pumpAndSettle();
    expect(body.text, '右𠀀\n左閒');
    expect(body.selection.textInside(body.text), '右𠀀');
    await tester.tap(find.text('撤回复读'));
    await tester.pumpAndSettle();
    expect(body.text, '右欄\n左閒');
    tester.widget<TextField>(input).controller!.selection =
        const TextSelection.collapsed(offset: 4);
    await tester.pump();
    expect(tester.widget<ScanImage>(image).active!.original, '左閒');
    await tester.enterText(input, '右欄\n左欄');
    await tester.pump();
    await tester.tap(find.text('原图复读'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不覆盖手改'), findsOneWidget);
    expect(find.text('替换整栏'), findsNothing);
    await tester.tap(find.text('保留校稿'));
    await tester.pumpAndSettle();
    expect(body.text, '右欄\n左欄');
    await tester.tap(find.byTooltip('保存并关闭'));
    await waitFor(() => closed);
    await tester.pumpAndSettle();
    resume = await tester.runAsync(
      () async => ScanDraft.read((await ScanDraft.list(library)).single),
    );
    expect(resume!.processed, 1);
    expect(resume.selection.label, '2-3, 6');
    digest = 'changed';
    await tester.tap(find.text('打开书影'));
    await tester.pumpAndSettle();
    expect(find.textContaining('原书已变动'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭校对'));
    await tester.pumpAndSettle();
    digest = originalDigest;
    closed = false;
    await tester.tap(find.text('打开书影'));
    await waitFor(() => find.text('继续识别').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, '右欄\n左欄');
    await tester.tap(find.text('继续识别'));
    await waitFor(() => find.text('加入排印队列').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(reads, [1, 2, 5]);
    expect(tester.widget<TextField>(input).controller!.text, '右欄\n左欄');
    await tester.enterText(input, '右𠀀欄\n左欄');
    await tester.enterText(input, '右𠀀欄左欄');
    await tester.tap(find.text('确认本页'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 3 页：未检出竖栏'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '加入排印队列'))
          .onPressed,
      isNull,
    );
    await tester.enterText(input, '手录万里');
    await tester.pump();
    await tester.tap(find.text('确认本页'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 6 页：没有读到文字'), findsOneWidget);
    await tester.tap(find.text('跳过失败页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入排印队列'));
    await waitFor(() => closed);
    await settleReader(tester, reader);
    expect(closed, isTrue);
    expect(reader.draft!.text, '右𠀀欄左欄\n手录万里');
    expect(reader.options.traditional, isFalse);
    expect(reader.page!.sourceText, contains('手录万里'));
    expect(reader.page!.origins.values.map((o) => o.scan), [1, 2]);
    expect(reader.suspectColumns, [
      (start: (block: 0, byte: 10), end: (block: 0, byte: 16)),
    ]);
    final fonts = await tester.runAsync(BookFonts.load);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts!),
      ),
    );
    await settleReader(tester, reader);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('缺字与异体字清单…'));
    await waitFor(() => find.textContaining('仅定位栏首').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('仅定位栏首'));
    await settleReader(tester, reader);
    expect(reader.proofTarget, (block: 0, byte: 10));
    expect(
      reader.page!.glyphs
          .firstWhere((g) => g.source == reader.proofTarget)
          .text,
      '左',
    );
    if (Platform.isMacOS) {
      previewed.clear();
      await tester.tap(find.textContaining('书影第 2 页'));
      await tester.pumpAndSettle();
      expect(previewed, [1]);
      expect(find.byType(InteractiveViewer), findsWidgets);
      await tester.enterText(find.byType(TextField).first, '三');
      await tester.enterText(find.byType(TextField).last, '十二');
      await tester.tap(find.text('正').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('背').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('标记叶码'));
      await settleReader(tester, reader);
      expect(find.textContaining('原卷三·第十二叶背'), findsOneWidget);
      digest = 'changed';
      await tester.tap(find.textContaining('原卷三·第十二叶背'));
      await tester.pumpAndSettle();
      expect(find.textContaining('原件不符'), findsOneWidget);
      expect(previewed, [1]);
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
    }
    await tester.runAsync(() => reader.remove(0));
    expect(reader.failed, isFalse, reason: reader.message);
    expect(reader.page!.origins[0]!.scan, 2);
    expect(reader.suspectColumns, isNull);
  });

  testWidgets('左栏快捷项与键盘分组试排不挤队列；全稿被过滤时能直接重试', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 610);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late File file;
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('moye-sidebar-');
      addTearDown(() => folder.delete(recursive: true));
      file = await File.fromUri(folder.uri.resolve('独页.txt'))
          .writeAsString('# 版权页\n版权所有。');
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.resetToExample();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final queue = find.byType(DocumentQueue);
    final preview = find.byType(BookViewport);
    final size = tester.getSize(queue);
    final page = tester.getRect(preview);
    final save = tester.getRect(find.text('生成 PDF'));
    final font = tester.getRect(find.byType(PopupMenuButton<BodyFace>));
    final format = tester.getRect(find.byType(PopupMenuButton<BookFormat>));
    expect(font.top, format.top);
    expect(font.right, lessThan(format.left));
    expect(find.text('玄金'), findsOneWidget);
    expect(find.text('无背景'), findsOneWidget);
    expect(find.text('简转繁 · 移除版权页'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('更多配置'), findsNothing);
    expect(find.text('朱点').hitTestable(), findsOneWidget);
    expect(find.text('半边').hitTestable(), findsOneWidget);
    await activateByTab(tester, find.text('无背景'));
    await settleReader(tester, reader);
    expect(swatch('青山笺'), findsOneWidget);
    expect(swatch('自定义'), findsNothing);
    await layoutTap(tester, reader, find.text('取消'));
    expect(tester.getRect(preview), page);
    expect(tester.getRect(find.text('生成 PDF')), save);
    expect(tester.getSize(queue), size);
    await activateByTab(tester, find.text('PDF'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckedPopupMenuItem<BookFormat>>(formatItem(BookFormat.pdf))
          .checked,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('生成 EPUB'), findsOneWidget);
    await tester.runAsync(() => reader.openFile(file.path));
    await tester.pumpAndSettle();
    expect(reader.failed, isTrue);
    expect(reader.book, isNull);
    await tester.tap(find.text('保留版权页并重试'));
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, '版權頁\n版權所有。');
    expect(reader.queue.single.error, isNull);
    expect(find.textContaining('简转繁 · 保留版权页'), findsOneWidget);
    expect(reader.format, BookFormat.epub);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('保存位置在空队列可点按或键盘打开，窄窗可独立打开和更改，不触发生成', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    const name = '校读 #1 · 江南小記新印本的排印成品';
    late Directory folder;
    late Reader reader;
    late BookFonts fonts;
    final opened = <Uri>[];
    interceptLaunch((uri) {
      opened.add(uri);
      return true;
    });
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('moye-open-');
      addTearDown(() => root.delete(recursive: true));
      folder = await Directory.fromUri(
        root.uri.resolve(Uri.encodeComponent(name)),
      ).create();
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.resetToExample();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    expect(find.text('生成时选择'), findsOneWidget);
    expect(find.byIcon(Icons.folder_open_outlined), findsNothing);
    await reader.chooseOutput(folder);
    await tester.pumpAndSettle();
    expect(find.byTooltip(folder.path), findsOneWidget);
    expect(find.text('更改…'), findsOneWidget);
    await activateByTab(tester, find.text(name));
    await settleReader(tester, reader);
    expect(opened, [folder.uri]);
    await tester.tap(find.byIcon(Icons.folder_open_outlined));
    await settleReader(tester, reader);
    await tester.tap(find.text(name));
    await settleReader(tester, reader);
    expect(opened, List.filled(3, folder.uri));

    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    Future<void> openFrom(String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(find.text('更改保存位置'), findsOneWidget);
      expect(find.text('下次沿用'), findsOneWidget);
      final open = find.text('打开保存文件夹');
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await settleReader(tester, reader);
    }

    await openFrom('转换队列');
    expect(reader.queue, isEmpty);
    await tester.ensureVisible(find.byTooltip('返回书页'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回书页'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => reader.openDraft(const Manuscript(title: '春窗', text: '一簾春雨。')),
    );
    await settleReader(tester, reader);
    await openFrom('导出');
    expect(find.text('导出 PDF'), findsNothing);
    expect(opened, List.filled(5, folder.uri));
    expect(reader.remaining, 1);
    expect(reader.selected!.lastSaved, isNull);
    await tester.runAsync(() async {
      await folder.delete();
      await reader.openOutputFolder();
      expect(await folder.exists(), isFalse);
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('重新选择保存文件夹'), findsOneWidget);
    expect(opened, hasLength(5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('保存授权损坏时明确要求重选，窄屏空队列也可撤回', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late File record;
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('moye-folder-');
      addTearDown(() => root.delete(recursive: true));
      final file = File.fromUri(root.uri.resolve('preferences.json'));
      record = await OutputFolder.location(file).create();
      reader = Reader(await startNativeEngine());
      await reader.initialize(preferencesFile: file);
      fonts = await BookFonts.load();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    expect(reader.outputDirectory, isNull);
    expect(reader.failed, isTrue);
    expect(find.textContaining('请重新选择保存文件夹'), findsOneWidget);
    expect(find.text('请重选保存文件夹'), findsOneWidget);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('转换队列'));
    await tester.pumpAndSettle();
    expect(find.text('打开保存文件夹'), findsNothing);
    expect(find.text('更改保存位置'), findsOneWidget);
    await tester.ensureVisible(find.text('下次沿用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下次沿用'));
    await settleReader(tester, reader);
    expect(reader.rememberOutput, isFalse);
    expect(find.text('生成时选择'), findsOneWidget);
    expect(await tester.runAsync(record.exists), isFalse);
  });

  testWidgets('主窗口、放大预览与窄屏同步简转繁；整批取消不影响其他稿', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 610);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(const Manuscript(title: '山行', text: '书院'));
      await reader.configure(const LayoutOptions(traditional: false));
      await reader.openDraft(
        const Manuscript(title: '云桥', author: '孙云', text: '# 诗稿\n云桥。'),
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    await tap(find.byTooltip('打开文稿处理'));
    await tap(find.text('简转繁'));
    expect(reader.options.traditional, isFalse);
    await tap(find.text('应用版式'));
    expect(reader.visiblePage!.cover!.slip, (title: '雲橋', author: '孫雲'));
    expect(find.text('雲橋').hitTestable(), findsNWidgets(2));
    final notice = find.text('提示 1 项');
    expect(textColor(tester, notice), noticeColor);
    await tap(notice);
    final details = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(details.data, contains('多义字'));
    await tap(find.text('好'));
    await tap(find.text('待生成').last);
    await tap(find.text('统一队列样式…'));
    expect(find.textContaining('开启简转繁'), findsOneWidget);
    expect(find.textContaining('书页背景和封面样式'), findsOneWidget);
    expect(find.textContaining('只采用“自动封面”和“封面配色”'), findsOneWidget);
    await tap(find.text('取消'));
    expect(reader.queue.first.book!.warnings, isEmpty);
    await tap(find.text('正文'));
    await tap(find.byTooltip('放大预览'));
    await tap(find.byTooltip('详细排版'));
    await layoutTap(tester, reader, find.text('文稿处理'));
    await tap(find.text('简转繁'));
    await tap(find.text('应用版式'));
    expect(reader.page!.sourceText, '诗稿\n云桥。');
    await tap(find.text('完成'));
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await compactLayout(tester, reader, '文稿');
    expect(find.textContaining('多义字'), findsWidgets);
    await tap(find.text('简转繁'));
    await tap(find.text('应用'));
    expect(reader.page!.sourceText, '詩稿\n雲橋。');
    expect(reader.draft!.text, '# 诗稿\n云桥。');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('移除版权页同步放大预览和窄屏；书名回到可见首页，失败稿也能关闭过滤', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 610);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late Directory folder;
    late File empty;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('moye-filter-ui-');
      const imprint = '# 版权页\n版权所有。';
      empty = await File.fromUri(folder.uri.resolve('独页.txt'))
          .writeAsString(imprint);
      final book = await File.fromUri(folder.uri.resolve('书院.txt'))
          .writeAsString('$imprint\n\f原文。');
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openFile(book.path);
      await reader.configure(
        const LayoutOptions(omitCopyright: false, traditional: false),
      );
    });
    addTearDown(() => folder.delete(recursive: true));
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    await tap(find.text('正文'));
    await tap(find.byTooltip('放大预览'));
    await tap(find.byTooltip('详细排版'));
    await layoutTap(tester, reader, find.text('文稿处理'));
    await tap(find.text('移除版权页'));
    await tap(find.text('应用版式'));
    expect(reader.page!.sourceText, '原文。');
    expect(reader.page!.glyphs.first.source.block, 2);
    await tap(find.text('完成'));
    await tap(find.text('目录'));
    final contents = reader.visiblePage!;
    final title = contents.links.singleWhere((l) => l.part == BookPart.body);
    final paper = tester.getRect(find.byType(BookViewport));
    await tester.tapAt(
      paper.topLeft +
          Offset(
            title.rect.center.dx * paper.width / contents.width,
            title.rect.center.dy * paper.height / contents.height,
          ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(reader.part, BookPart.body);
    await tap(find.byTooltip('打开文稿处理'));
    await tap(find.text('移除版权页'));
    await tap(find.text('应用版式'));
    expect(reader.page!.sourceText, contains('版权所有。'));
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await compactLayout(tester, reader, '文稿');
    await layoutTap(tester, reader, find.text('移除版权页'));
    expect(find.textContaining('已跳过 1 个'), findsWidgets);
    await tap(find.text('应用'));
    await tester.runAsync(() => reader.openFile(empty.path));
    await tester.pumpAndSettle();
    expect(reader.failed, isTrue);
    expect(find.textContaining('没有可排版的文字'), findsWidgets);
    await tester.tap(find.text('排版'));
    await tester.pumpAndSettle();
    await tap(find.text('保留版权页并重试'));
    expect(reader.page!.sourceText, '版权页\n版权所有。');
    expect(reader.options.omitCopyright, isFalse);
    expect(find.byType(BookViewport).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('桌面缩略图直达独立分类，随应用、换书和恢复同步，去封后仍显示纸样', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(const Manuscript(title: '春', text: '春雨。'));
      await reader.openDraft(const Manuscript(title: '秋', text: '秋月。'));
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    void summary(String cover, String paper) {
      expect(find.text(cover).hitTestable(), findsOneWidget);
      expect(find.text(paper).hitTestable(), findsOneWidget);
      expect(find.textContaining(' · $paper'), findsNothing);
    }

    summary('玄金', '无背景');
    await tap(find.byType(PaletteChip).first);
    expect(find.text('编辑题签'), findsOneWidget);
    expect(find.text('书页背景'), findsNothing);
    expect(
      tester
          .widget<PreviewPaper>(inLayout(find.byType(PreviewPaper)))
          .page
          .part,
      BookPart.cover,
    );
    await tap(swatch('松墨'));
    expect(reader.publication.style.scheme, defaultStyle.scheme);
    await tap(find.text('应用版式'));
    summary('松墨', '无背景');
    await tap(find.text('无背景'));
    expect(find.text('编辑题签'), findsNothing);
    await activateByTab(
      tester,
      find.descendant(of: swatch('青山笺'), matching: find.byType(PaletteChip)),
    );
    await settleReader(tester, reader);
    expect(
      tester.getSemantics(swatch('青山笺')),
      isSemantics(label: '青山笺', isSelected: true, isButton: true),
    );
    await tap(find.text('应用版式'));
    summary('松墨', '青山笺');
    await tester.runAsync(() => reader.select(reader.queue.first));
    await settleReader(tester, reader);
    summary('玄金', '无背景');
    await tester.runAsync(() => reader.select(reader.queue.last));
    await settleReader(tester, reader);
    summary('松墨', '青山笺');
    await tap(find.text('松墨'));
    await tap(find.text('自动封面'));
    expect(find.text('封面配色'), findsNothing);
    await tap(find.text('应用版式'));
    summary('无封面', '青山笺');
    await tap(find.text('青山笺'));
    expect(swatch('玉版宣').hitTestable(), findsOneWidget);
    await tap(swatch('玉版宣'));
    await tap(find.text('应用版式'));
    summary('无封面', '玉版宣');
    await tester.runAsync(() => reader.select(reader.queue.first));
    await settleReader(tester, reader);
    summary('玄金', '无背景');
    await tester.runAsync(() => reader.select(reader.queue.last));
    await settleReader(tester, reader);
    summary('无封面', '玉版宣');
    await tap(find.text('详细排版'));
    await tap(find.text('恢复默认'));
    await tap(find.text('应用版式'));
    summary('玄金', '无背景');
    final ordinary = reader.selected!;
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('moye-sidebar-book-');
      addTearDown(() => root.delete(recursive: true));
      final file = await writeTestEdition(
        File.fromUri(root.uri.resolve('原版.pdf')),
      );
      await reader.openFile(file.path);
    });
    await settleReader(tester, reader);
    expect(find.text('书页背景'), findsNothing);
    expect(find.text('文字排版'), findsNothing);
    expect(swatch('玄金').hitTestable(), findsOneWidget);
    await tester.runAsync(() => reader.select(ordinary));
    await settleReader(tester, reader);
    summary('玄金', '无背景');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('文字排版小样只套本稿，反映微调和换书；默认小样不重置题签及文字处理', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1034, 745);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(const Manuscript(title: '甲', text: '原稿。'));
      await reader.openDraft(const Manuscript(title: '乙', text: '# 秋夜\n云桥。'));
      await reader.configure(
        const LayoutOptions(traditional: false, omitCopyright: false),
      );
      await reader.setStyle(defaultStyle.withColor(CoverScheme.indigo));
      await reader.setSlip(title: '校本', author: '');
      reader.setFormat(BookFormat.epub);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await settleReader(tester, reader);
    }

    Future<void> applySample(String name) async {
      await tap(find.text('详细排版'));
      await tap(find.bySemanticsLabel(RegExp('选择正文模板')));
      final template = find.descendant(
        of: find.byType(TemplateStrip),
        matching: find.text(name),
      );
      await tap(template);
      expect(
        tester.getSemantics(template),
        isSemantics(isButton: true, isSelected: true, hasTapAction: true),
      );
      await tap(find.text('应用版式'));
    }

    expect(find.text('默认排版'), findsOneWidget);
    await tap(find.text('正文'));
    await applySample('宋刻疏朗');
    expect(reader.part, BookPart.body);
    expect(reader.page!.face, BodyFace.serif);
    expect(reader.page!.paper, BodyPaper.xuan);
    expect(reader.options.columns, 9);
    await tap(find.text('宋刻疏朗'));
    expect(find.text('每页栏数'), findsOneWidget);
    await tap(find.text('字体与字号'));
    await tap(find.byTooltip('减小正文字号'));
    await tap(find.text('应用版式'));
    expect(find.text('自定义版式'), findsOneWidget);
    await applySample('明刻密行');
    expect(reader.options.columns, 14);
    expect(find.text('白文无标点'), findsNothing);
    final dense = reader.options;
    final publication = reader.publication;
    await tap(find.text('白文'));
    expect(
      reader.options.toJson(),
      dense.copyWith(punctuation: Punctuation.plain).toJson(),
    );
    expect(reader.publication.toJson(), publication.toJson());
    expect(reader.page!.glyphs.last.hidden, isTrue);
    expect(reader.page!.sourceText, '秋夜\n云桥。');
    expect(
      tester.getSemantics(find.text('白文')),
      isSemantics(label: '白文无标点', isSelected: true, isButton: true),
    );
    await tap(find.byTooltip('放大预览'));
    await tap(find.byTooltip('详细排版'));
    await tap(find.text('句读与标记'));
    await tap(inLayout(find.text('朱点')));
    await tap(find.text('取消'));
    await tap(find.text('完成'));
    expect(reader.options.punctuation, Punctuation.plain);
    expect(reader.publication.toJson(), publication.toJson());
    await applySample('诗词别集');
    expect(reader.page!.paper, BodyPaper.qingshan);
    await tester.runAsync(() => reader.select(reader.queue.first));
    await settleReader(tester, reader);
    expect(find.text('默认排版'), findsOneWidget);
    await tester.runAsync(() => reader.select(reader.queue.last));
    await settleReader(tester, reader);
    expect(find.text('诗词别集'), findsOneWidget);
    await applySample('默认排版');
    expect(reader.options.columns, 11);
    expect(reader.options.fontSize, 29.5);
    expect(reader.options.traditional, isFalse);
    expect(reader.options.omitCopyright, isFalse);
    expect(reader.page!.sourceText, '秋夜\n云桥。');
    expect(reader.publication.title, '校本');
    expect(reader.publication.style.scheme, CoverScheme.indigo);
    expect(reader.format, BookFormat.epub);
    await tap(find.text('详细排版'));
    expect(find.text('保存为模板…'), findsOneWidget);
    await tap(find.text('句读与标记'));
    await tap(find.text('篇题波浪线'));
    await tap(find.text('应用版式'));
    expect(reader.page!.glyphs.first.wave, isTrue);
    expect(find.text('自定义版式'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('紧凑桌面长队列和放大文字下，组合直达小样，不挤掉当前稿和生成按钮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 610);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      for (var i = 1; i <= 12; i++) {
        await reader.openDraft(Manuscript(title: '讀本第$i冊', text: '校樣。'));
      }
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final save = find.text(reader.generateLabel);
    final frame = tester.getRect(save);
    await layoutTap(tester, reader, find.text('无背景'));
    expect(find.text('书页背景'), findsOneWidget);
    await tester.ensureVisible(swatch('青山笺'));
    await tester.pumpAndSettle();
    expect(swatch('青山笺').hitTestable(), findsOneWidget);
    await tester.tap(swatch('青山笺'));
    await settleReader(tester, reader);
    await layoutTap(tester, reader, find.text('应用版式'));
    expect(reader.page!.paper, BodyPaper.qingshan);
    expect(find.text('讀本第12冊').hitTestable(), findsWidgets);
    expect(
      tester.getSize(find.byType(DocumentQueue)).height,
      greaterThanOrEqualTo(100),
    );
    expect(save.hitTestable(), findsOneWidget);
    expect(tester.getRect(save), frame);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('标点版心独立切换，书页背景换纸保留位置，窄屏可恢复无背景', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 755);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        Manuscript(title: '山水', text: '# 雨夜\n${'山雨初歇。' * 200}'),
      );
    });
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    expect(reader.visiblePage!.part, BookPart.cover);
    expect(reader.page!.paper, BodyPaper.none);

    final punctuation = find.text('原样');
    final rail = find.text('完整');
    expect(tester.getCenter(punctuation).dy, tester.getCenter(rail).dy);
    expect(find.bySemanticsLabel('完整版心'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('半边')),
      isSemantics(label: '半边版心', isSelected: true, isButton: true),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    for (final (short, full) in [
      ('原样', '原有样式'),
      ('朱点', '朱色句读'),
      ('白文', '白文无标点'),
    ]) {
      final option = find.text(short);
      expect(
        tester.getSemantics(option),
        isSemantics(label: full, isSelected: short == '朱点'),
      );
      await mouse.moveTo(tester.getCenter(option));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text(full, findRichText: true), findsOneWidget);
    }
    await mouse.removePointer();
    await tester.pumpAndSettle();
    await tester.tap(punctuation);
    await settleReader(tester, reader);
    expect(reader.options.vermilion, isFalse);
    expect(reader.options.halfRail, isTrue);
    await activateByTab(tester, rail);
    await settleReader(tester, reader);
    expect(reader.options.vermilion, isFalse);
    expect(reader.options.halfRail, isFalse);
    Future<void> tap(Finder finder) => layoutTap(tester, reader, finder);
    await tap(find.text('详细排版'));
    await tap(find.text('恢复默认'));
    expect(reader.options.halfRail, isFalse);
    await tap(find.text('应用版式'));
    expect(reader.options.vermilion, isTrue);
    expect(reader.options.halfRail, isTrue);

    tester.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(rail).top,
      greaterThan(tester.getRect(punctuation).bottom),
    );
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    await tap(find.text('正文'));
    await tap(find.byTooltip('背景与纸样'));
    final rows = <double>{};
    for (final paper in BodyPaper.values) {
      final button = swatch(paper.label);
      final chip = find.descendant(
        of: button,
        matching: find.byType(PaletteChip),
      );
      final label = find.descendant(
        of: button,
        matching: find.text(paper.label),
      );
      expect(tester.getRect(chip).bottom, lessThan(tester.getRect(label).top));
      expect(
        tester.getCenter(label).dx,
        closeTo(tester.getCenter(chip).dx, .1),
      );
      expect(tester.widget<PaletteChip>(chip).slip, isNull);
      rows.add(tester.getCenter(chip).dy);
    }
    expect(rows, hasLength((BodyPaper.values.length / 4).ceil()));
    await tap(find.text('取消'));
    Future<void> choose(
      BodyPaper paper, {
      BookPart part = BookPart.body,
    }) async {
      final compact = part == BookPart.contents;
      if (compact) {
        await compactLayout(tester, reader, '纸样');
      } else {
        await tap(find.byTooltip('背景与纸样'));
      }
      final option = swatch(paper.label);
      await tap(option);
      final chip = find.descendant(
        of: option,
        matching: find.byType(PaletteChip),
      );
      expect(
        tester.widget<PaletteChip>(chip).texture == null,
        paper == BodyPaper.none,
      );
      expect(
        tester.getSemantics(option),
        isSemantics(
          label: paper.label,
          isButton: true,
          hasTapAction: true,
          isSelected: true,
        ),
      );
      await tap(find.text(compact ? '应用' : '应用版式'));
      expect(reader.visiblePage!.part, part);
      expect(reader.visiblePage!.paper, paper);
      expect(reader.page!.paper, paper);
    }

    await choose(BodyPaper.xuan);
    await tester.runAsync(() => reader.goTo(1));
    await settleReader(tester, reader);
    final page = reader.page!;
    final spread = await tester.runAsync(reader.readSpread);
    expect(spread!.partner(page)!.paperImage, same(page.paperImage));
    await choose(BodyPaper.aged);
    expect(reader.page!.paperImage, isNot(same(page.paperImage)));
    expect(reader.page!.index, page.index);
    expect(reader.page!.sourceText, page.sourceText);
    await choose(BodyPaper.xuan);
    expect(reader.page!.paperImage, same(page.paperImage));
    await choose(BodyPaper.sajin);
    expect(reader.page!.sourceText, page.sourceText);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    expect(find.textContaining('玄金｜洒金笺'), findsOneWidget);
    await tester.tap(find.text('目录'));
    await settleReader(tester, reader);
    final contents = reader.visiblePage!;
    await compactLayout(tester, reader, '句读');
    await tap(find.text('白文'));
    expect(reader.options.punctuation, Punctuation.vermilion);
    await tap(find.text('朱点'));
    await tap(find.text('版心'));
    expect(
      tester.getSize(find.widgetWithText(TextButton, '半边')).height,
      greaterThanOrEqualTo(44),
    );
    await tap(find.text('应用'));
    await choose(BodyPaper.xuetao, part: BookPart.contents);
    await choose(BodyPaper.songhua, part: BookPart.contents);
    for (final paper in [
      BodyPaper.suzhu,
      BodyPaper.yanqing,
      BodyPaper.bailuo,
      BodyPaper.zhusu,
    ]) {
      await choose(paper, part: BookPart.contents);
      final image = reader.visiblePage!.paperImage;
      expect((image.width, image.height), (825, 1167));
      expect(reader.page!.paperImage, same(image));
    }
    await choose(BodyPaper.qingshan, part: BookPart.contents);
    expect(reader.visiblePage!.links, contents.links);
    await choose(BodyPaper.none, part: BookPart.contents);
    expect(reader.visiblePage!.links, contents.links);
    expect(reader.page!.index, page.index);
    await compactLayout(tester, reader, '封面');
    await tap(find.text('自动封面'));
    expect(find.text('封面配色'), findsNothing);
    await tap(find.text('应用'));
    await choose(BodyPaper.bamboo, part: BookPart.contents);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('主窗口、放大预览与窄屏可换正文字面，保留正文锚点和放大位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        Manuscript(title: '山川', text: '# 卷首\n${'墨葉。' * 320}\n# 卷末\n山川朙'),
      );
      await reader.jump(reader.outline.last);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    final before = reader.page!.index;
    final chapter = reader.currentChapter;
    final picker = find.byType(PopupMenuButton<BodyFace>);
    Future<void> choose(BodyFace face, {bool trial = false}) async {
      if (face == BodyFace.zhuque) {
        await activateByTab(tester, find.text(BodyFace.kai.label));
      } else {
        await tester.tap(picker.hitTestable());
      }
      await tester.pumpAndSettle();
      final choices = tester.widgetList<CheckedPopupMenuItem<BodyFace>>(
        find.byType(CheckedPopupMenuItem<BodyFace>),
      );
      expect(choices.map((item) => item.value), [
        BodyFace.kai,
        BodyFace.ming,
        BodyFace.wenkai,
        BodyFace.zhuque,
        BodyFace.serif,
        BodyFace.hei,
      ]);
      final item = find.byWidgetPredicate(
        (w) => w is CheckedPopupMenuItem<BodyFace> && w.value == face,
      );
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      if (!fonts.available(face)) {
        expect(
          tester.widget<CheckedPopupMenuItem<BodyFace>>(item).enabled,
          isFalse,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tap(item);
        await settleReader(tester, reader);
        if (trial) await layoutTap(tester, reader, find.text('应用'));
        expect(reader.page!.face, face);
      }
      await tester.pumpAndSettle();
      expect(reader.part, BookPart.body);
      expect(reader.currentChapter, chapter);
      expect(reader.page!.index, before);
    }

    await choose(BodyFace.zhuque);
    if (fonts.available(BodyFace.zhuque)) {
      expect(find.textContaining(RegExp(r'^提示 \d+ 项$')), findsOneWidget);
    }
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    await scrollWheel(tester, -95);
    final viewport = find.byType(BookViewport);
    final zoomed = tester
        .widget<BookViewport>(viewport)
        .transform
        .value
        .clone();
    expect(zoomed.getMaxScaleOnAxis(), greaterThan(1));
    await choose(BodyFace.ming);
    expect(tester.widget<BookViewport>(viewport).transform.value, zoomed);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await compactLayout(tester, reader, '字体');
    await choose(BodyFace.serif, trial: true);
    await tester.tap(find.text('目录'));
    await settleReader(tester, reader);
    expect(reader.visiblePage!.face, reader.publication.style.face);
    await tester.tap(find.text('封面'));
    await settleReader(tester, reader);
    expect(reader.visiblePage!.face, BodyFace.kai);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('最小桌面与窄窗使用同一题签：色版、自定白签、隐藏与恢复自动、取消和关封', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 610);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(title: '《蘭亭集序》', author: '王羲之', text: '# 卷首\n正文'),
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    await tap(find.byTooltip('封面与题签'));
    for (final choice in CoverScheme.values) {
      await tap(swatch(choice.label));
      final cover = tester
          .widget<PreviewPaper>(inLayout(find.byType(PreviewPaper)))
          .page
          .cover!;
      expect(cover.rgb, choice.swatch);
      expect(cover.paper, choice.slipColor);
      expect(cover.texture, choice.textured ? choice : null);
      if (choice.textured) {
        expect(
          (cover.textureImage.width, cover.textureImage.height),
          (825, 1167),
        );
        final swatchChip = find.descendant(
          of: swatch(choice.label),
          matching: find.byType(PaletteChip),
        );
        expect(
          tester.widget<PaletteChip>(swatchChip).texture,
          choice.thumbnail,
        );
      }
    }
    await tap(find.text('应用版式'));
    expect(
      tester.widget<PaletteChip>(find.byType(PaletteChip).first).texture,
      CoverScheme.zhuye.thumbnail,
    );
    await tap(find.byTooltip('封面与题签'));
    final input = find.byType(TextField);
    final sliders = find.byType(Slider);
    final preview = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SheetPainter,
      ),
    );
    SheetPainter proof() =>
        tester.widget<CustomPaint>(preview).painter! as SheetPainter;
    final previous = reader.visiblePage;
    await tap(swatch('自定义'));
    final sample = proof().page;
    expect(sample.cover!.slip, previous!.cover!.slip);
    expect(sample.cover!.paper, 0xffffff);
    expect(sample.cover!.texture, isNull);
    await tester.drag(sliders.first, const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(proof().page, same(sample));
    expect(proof().coverRgb, isNot(previous.cover!.rgb));
    expect(reader.visiblePage, same(previous));
    await tap(find.text('取消').last);
    expect(reader.visiblePage, same(previous));
    expect(reader.publication.style.rgb, isNull);
    await tap(swatch('自定义'));
    await tap(find.text('湖蓝'));
    expect(tester.widget<TextField>(input).controller!.text, '#2F74BA');
    await tester.enterText(input, 'GG0000');
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入六位'), findsOneWidget);
    expect(reader.visiblePage, same(previous));
    await tester.enterText(input, '#0a3c59');
    await tap(find.text('应用底色'));
    expect(reader.visiblePage, same(previous));
    await tap(find.text('应用版式'));
    expect(reader.visiblePage!.cover!.rgb, 0x0a3c59);
    expect(reader.visiblePage!.cover!.texture, isNull);
    expect(reader.visiblePage!.cover!.paper, 0xffffff);
    expect(find.text('自定义'), findsOneWidget);
    await tap(find.text('自定义'));
    await tap(find.text('编辑题签'));
    await tester.enterText(find.byType(TextFormField).first, ' 校本 ');
    await tap(find.byTooltip('隐藏署名'));
    await tap(find.text('应用题签'));
    await tap(find.text('应用版式'));
    expect(reader.visiblePage!.cover!.slip, (title: '校本', author: ''));
    expect(reader.book!.author, '王羲之');
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await compactLayout(tester, reader, '封面');
    await tap(find.text('自定义').last);
    expect(proof().page.cover!.slip, (title: '校本', author: ''));
    for (var i = 0; i < 3; i++) {
      await tap(sliders.at(i));
    }
    expect(tester.widget<TextField>(input).controller!.text, '#408080');
    expect(proof().coverRgb, 0x408080);
    await tap(find.text('应用底色'));
    await tap(find.text('应用'));
    expect(reader.visiblePage!.cover!.rgb, 0x408080);
    expect(reader.visiblePage!.cover!.slip, (title: '校本', author: ''));
    await compactLayout(tester, reader, '封面');
    await tap(find.text('编辑题签'));
    await tap(find.byTooltip('恢复自动标题'));
    await tap(find.text('取消').last);
    expect(reader.publication.title, '校本');
    await tap(find.text('编辑题签'));
    await tap(find.byTooltip('恢复自动标题'));
    await tap(find.byTooltip('恢复自动署名'));
    await tap(find.text('应用题签'));
    await tap(find.text('应用'));
    expect(reader.visiblePage!.cover!.slip, (title: '蘭亭集序', author: '王羲之'));
    expect(reader.publication.author, isNull);
    await compactLayout(tester, reader, '封面');
    await tap(find.byType(Switch).last);
    await tap(find.text('应用'));
    expect(reader.part, BookPart.body);
    expect(find.text('封面'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('旧书按原页热区和书签跳转，放大和窄屏不能校改，换签保留两处分部页码', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('moye-bound-');
      addTearDown(() => root.delete(recursive: true));
      final file = await writeTestEdition(
        File.fromUri(root.uri.resolve('成书.pdf')),
      );
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openFile(file.path);
      await file.delete();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final viewport = find.byType(BookViewport);
    BookViewport view() => tester.widget<BookViewport>(viewport);
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await settleReader(tester, reader);
    }

    Future<void> hit(double x, double y) async {
      final paper = tester.getRect(viewport);
      await tester.tapAt(
        paper.topLeft + Offset(x * paper.width / 550, y * paper.height / 778),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await settleReader(tester, reader);
    }

    expect(find.text('墨叶成书 · 仅调整封面'), findsOneWidget);
    await tap(find.text('校对'));
    expect(find.text('保版成书只读'), findsOneWidget);
    await tap(find.text('取消'));
    expect(find.text('文字排版'), findsNothing);
    expect(find.text('篇题与标记'), findsNothing);
    expect(find.text('文稿处理'), findsNothing);
    expect(find.text('恢复默认封面'), findsOneWidget);
    expect(find.text('封面配色'), findsOneWidget);
    expect(find.text('书页背景'), findsNothing);
    expect(swatch('玉版宣'), findsNothing);
    expect(find.text('无背景'), findsNothing);
    expect(find.text('简转繁'), findsNothing);
    expect(find.text('每页栏数'), findsNothing);
    expect(find.text('另存时新增封面'), findsOneWidget);
    await tap(find.text('编辑题签'));
    await tester.enterText(find.byType(TextField).first, '校本');
    await tap(find.text('应用题签'));
    expect(reader.visiblePage!.cover!.slip.title, '校本');
    expect(reader.book!.title, '《云集》');
    if (!reader.edition!.canRender) {
      expect(find.text(Edition.noPreview), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '正文'))
            .onPressed,
        isNull,
      );
    }
    await tap(find.byType(PopupMenuButton<BookFormat>));
    final epub = tester.widget<CheckedPopupMenuItem<BookFormat>>(
      formatItem(BookFormat.epub),
    );
    expect(epub.enabled, reader.edition!.canExportEpub);
    final html = tester.widget<CheckedPopupMenuItem<BookFormat>>(
      formatItem(BookFormat.html),
    );
    expect(html.enabled, reader.edition!.canRender);
    expect(
      find.text(reader.edition!.canRender ? 'HTML 仿真翻页书' : 'HTML 不可用'),
      findsOneWidget,
    );
    if (!reader.edition!.canExportEpub) {
      expect(find.text(Edition.noEpub), findsOneWidget);
      expect(find.text('EPUB 不可用'), findsOneWidget);
    } else {
      expect(find.text('EPUB 图版'), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tap(find.byType(Switch));
    expect(find.text('封面'), findsNothing);
    if (!reader.edition!.canRender) {
      expect(find.text(Edition.noPreview), findsOneWidget);
      expect(viewport, findsNothing);
      await tap(find.byType(Switch));
      expect(reader.visiblePage!.cover!.slip.title, '校本');
      return;
    }
    expect(reader.part, BookPart.contents);
    expect(find.text('1 / 2'), findsOneWidget);
    final image = view().painter.originalImage!;
    expect((image.width, image.height), (1100, 1556));
    await tap(find.text('下一页'));
    expect(image.debugDisposed, isTrue);
    expect(reader.visiblePage!.original!.index, 1);
    await hit(445, 300);
    expect(reader.part, BookPart.body);
    expect(reader.page!.index, 2);
    expect(reader.page!.original!.index, 4);
    expect(find.text('选列删除'), findsNothing);
    expect(find.text('删页'), findsNothing);
    await tap(find.byTooltip('放大预览'));
    expect(find.text('正文字体'), findsNothing);
    expect(find.text('移除版权页'), findsNothing);
    await scrollWheel(tester, -100);
    expect(view().transform.value.getMaxScaleOnAxis(), greaterThan(1));
    await scrollWheel(tester, 200);
    expect(view().transform.value.getMaxScaleOnAxis(), 1);
    await hit(298, 379);
    expect(reader.page!.index, 0);
    expect(view().painter.page.original!.index, 2);
    expect(view().partner!.page.original!.index, 3);
    final otherImage = view().partner!.originalImage!;
    final spread = tester.getRect(viewport);
    await tester.tapAt(
      spread.topLeft +
          Offset(50 * spread.width / 1100, 500 * spread.height / 778),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.original!.index, 0);
    expect(view().partner!.page.original!.index, 1);
    expect(otherImage.debugDisposed, isTrue);
    await hit(137.5, 300);
    expect(reader.visiblePage!.original!.index, 1);
    await tester.tap(find.text('正文').last);
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    await tester.runAsync(() => reader.goTo(0));
    await settleReader(tester, reader);
    await tap(find.text('完成'));
    await tap(find.byType(Switch));
    expect(reader.visiblePage!.cover!.slip.title, '校本');
    await tap(find.text('目录'));
    expect(reader.visiblePage!.index, 1);
    await tap(find.text('正文'));
    expect(reader.page!.index, 0);
    await hit(298, 379);
    expect(reader.page!.index, 2);
    await hit(50, 500);
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.index, 1);
    tester.view.physicalSize = const Size(320, 680);
    await tester.pumpAndSettle();
    await tap(find.byTooltip('原书书签'));
    await tap(find.text('卷一'));
    expect(reader.part, BookPart.body);
    expect(reader.page!.index, 0);
    await tap(find.byTooltip('更多操作'));
    expect(find.textContaining('复制本页'), findsNothing);
    expect(find.text('选取一栏'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tap(find.text('排版'));
    expect(find.text('智能排版'), findsNothing);
    expect(find.text('编辑题签'), findsOneWidget);
    await tap(find.text('完成'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('点真实封面、折面版心和目录页码往返，同页与跨页注号定位到字节并高亮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 755);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '《山水》',
          author: '林某',
          text: '# 序\n𠀀[1]。\n乙\n丙\n丁\n戊\n# 註釋\n[1]異文。',
        ),
      );
      await reader.configure(const LayoutOptions(halfRail: true, columns: 3));
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    final viewport = find.byType(BookViewport);
    SheetPainter painter() => tester.widget<BookViewport>(viewport).painter;
    Future<void> hit(Offset pt) async {
      final paper = tester.getRect(viewport);
      final page = painter().page;
      await tester.tapAt(
        paper.topLeft +
            Offset(
              pt.dx * paper.width / page.width,
              pt.dy * paper.height / page.height,
            ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await settleReader(tester, reader);
    }

    final cover = painter().page;
    expect(cover.cover!.slip, (title: '山水', author: '林某'));
    expect(cover.cover!.rgb, 0x222529);
    expect(cover.cover!.paper, 0xe7c285);
    expect(cover.noteLinks, isEmpty);
    expect(reader.progress.total, isNull);
    expect(find.text('删页'), findsNothing);
    await hit(cover.cover!.rect.center);
    final contents = painter().page;
    expect(contents.part, BookPart.contents);
    expect(contents.noteLinks, isEmpty);
    expect(find.text('选列删除'), findsNothing);
    final number = contents.decorations.firstWhere((g) => g.vermilion);
    expect(contents.sourceText, isNot(contains(number.text)));
    await hit(Offset(number.x, number.y + number.advance / 2));
    final body = painter().page;
    expect(body.index, 0);
    expect(body.verso, isTrue);
    expect(body.notePairs, 1);
    final first = body.noteLinks.single;
    expect(first.source.start, (block: 1, byte: 4));
    expect(painter().columnBox(1).contains(first.rect.center), isTrue);
    await hit(first.rect.center);
    expect(reader.page!.index, greaterThan(0));
    expect(painter().noteTarget, first.target);
    final back = reader.page!.noteLinks.single;
    expect(back.definition, isTrue);
    expect(back.source.start, first.target);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await hit(back.rect.center);
    expect(reader.page!.index, 0);
    expect(painter().noteTarget, first.source.start);
    final rail = painter().page.links.firstWhere(
      (l) => l.part == BookPart.contents,
    );
    expect(rail.rect.right, body.width);
    await hit(rail.rect.center);
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.index, rail.index);

    await tester.runAsync(
      () => reader.openDraft(
        const Manuscript(title: '校', text: '𠀀[1]。\n[1]異文。'),
      ),
    );
    await tester.tap(find.text('正文'));
    await settleReader(tester, reader);
    final same = reader.page!.noteLinks.first;
    await hit(same.rect.center);
    expect(reader.page!.index, 0);
    expect(painter().noteTarget, same.target);
    await hit(reader.page!.noteLinks.last.rect.center);
    expect(painter().noteTarget, same.source.start);
    await tester.runAsync(
      () => reader.configure(reader.options.copyWith(smart: false)),
    );
    await settleReader(tester, reader);
    expect(painter().noteTarget, isNull);
    expect(reader.page!.noteLinks, isEmpty);
    expect(reader.page!.notePairs, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('放大从右向左对开，跨目录链接与注号逐页命中，按对翻页，窄屏保留定位页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 980);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '山水',
          text: '# 序\n𠀀[1]。\n乙\n丙\n丁\n戊\n# 註釋\n[1]異文。',
        ),
      );
      await reader.configure(const LayoutOptions(columns: 3));
      await reader.goTo(0);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    final viewport = find.byType(BookViewport);
    BookViewport view() => tester.widget<BookViewport>(viewport);
    Future<void> hit(Offset point) async {
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 400));
      await settleReader(tester, reader);
    }

    Offset position(Offset point, {required bool left}) {
      final paper = tester.getRect(viewport);
      return paper.topLeft +
          Offset(
            (point.dx + (left ? 0 : 550)) * paper.width / 1100,
            point.dy * paper.height / 778,
          );
    }

    await settleReader(tester, reader);
    expect(view().partner, isNull);
    final original = reader.page;
    await hit(tester.getCenter(viewport));
    expect(reader.page, same(original));
    expect(view().onLeft, isTrue);
    expect(view().partner!.page.part, BookPart.contents);
    expect(view().partner!.page.verso, isFalse);
    expect(view().painter.page.verso, isTrue);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    final paper = tester.getRect(viewport);
    expect(paper.width, greaterThan(800));
    final sheets = find.descendant(
      of: viewport,
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SheetPainter,
      ),
    );
    final right = tester.getRect(sheets.first);
    final left = tester.getRect(sheets.last);
    expect(left.topRight, right.topLeft);
    expect(left.bottomRight, right.bottomLeft);
    expect(left.width / left.height, closeTo(550 / 778, .00001));
    final rail = original!.links.firstWhere((l) => l.part == BookPart.contents);
    await hit(position(rail.rect.center, left: true));
    expect(reader.part, BookPart.contents);
    expect(view().onLeft, isFalse);
    final note = view().partner!.page.noteLinks.single;
    await hit(position(note.rect.center, left: true));
    expect(reader.noteTarget, note.target);
    expect(reader.page!.index, greaterThan(0));
    final other = view().partner!;
    final zoomPoint = tester.getCenter(viewport) + const Offset(85, 54);
    final local = zoomPoint - tester.getTopLeft(viewport);
    await scrollWheel(tester, -105, at: zoomPoint);
    final transform = view().transform;
    expect((transform.toScene(local) - local).distance, lessThan(.01));
    final zoom = transform.value.clone();
    await hit(tester.getRect(viewport).centerRight - const Offset(2, 0));
    expect(transform.value, zoom);
    expect(view().painter.page.index, 1);
    expect(view().partner!.page.index, 2);
    await scrollWheel(tester, 250);
    expect(reader.visiblePage, same(other.page));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await settleReader(tester, reader);
    expect(reader.page!.index, 0);
    expect(view().partner!.page.part, BookPart.contents);
    await hit(tester.getRect(viewport).centerLeft + const Offset(2, 0));
    expect(reader.page!.index, 1);
    await hit(tester.getRect(viewport).centerRight - const Offset(2, 0));
    expect(reader.page!.index, 0);
    await tester.tap(find.text('下一对'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    expect(view().partner!.page.index, 2);
    await tester.tap(find.byTooltip('跳转页码').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '3');
    await tester.tap(find.text('跳转'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 2);
    expect(view().partner!.page.index, 1);
    expect(view().onLeft, isTrue);
    await tester.tap(find.text('选列删除').last);
    await tester.pumpAndSettle();
    await hit(position(view().partner!.columnBox(0).center, left: false));
    expect(reader.page!.index, 1);
    await hit(position(view().partner!.columnBox(0).center, left: true));
    final range = view().painter.selection!;
    expect(range.start, (index: 1, column: 0));
    expect(range.end, (index: 2, column: 0));
    expect(view().partner!.selection, same(range));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除与撤销').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除本页'));
    await tester.pumpAndSettle();
    expect(find.text('删除第 3 页？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(390, 800);
    await settleReader(tester, reader);
    expect(view().partner, isNull);
    expect(view().painter.page.index, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄窗独立设置线装叶数和牌记，打印只用当前文稿并保留预览', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    late Directory folder;
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('moye-binding-');
      addTearDown(() => folder.delete(recursive: true));
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.openDraft(
        const Manuscript(title: '試印', text: '# 卷上\n松風﨑。\n# 卷下\n潮聲。'),
        preserveCharacters: true,
      );
      await reader.setSupplement(true);
      await reader.chooseOutput(folder);
      await reader.export(fonts, BookFormat.epub, Rect.zero);
      await File.fromUri(folder.uri.resolve('試印 · 线装 A3.pdf'))
          .writeAsString('旧成品');
    });
    addTearDown(reader.dispose);
    final page = reader.visiblePage;
    final saved = reader.selected!.lastSaved;
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    Future<void> tap(String text) async {
      final label = find.text(text);
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      await tester.tap(label);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tap('分册与线装打印…');
    await tap('A3 → A4');
    await tap('按厚度');
    await tap('每册末附牌记（另占一叶）');
    final field = find.byType(TextFormField);
    await tester.enterText(field, '3');
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, '生成线装 PDF');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(field, '4');
    await tester.pumpAndSettle();
    await tester.tap(save);
    await settleReader(tester, reader);
    expect(reader.message, contains('2 册，共 8 叶'));
    expect(reader.message, contains('按原码点补排 1 种汉字：﨑'));
    expect(reader.visiblePage, same(page));
    expect(reader.format, BookFormat.epub);
    expect(reader.selected!.lastSaved, saved);
    expect(reader.remaining, 0);
    await tester.runAsync(() async {
      expect(
        await File.fromUri(folder.uri.resolve('試印 · 线装 A3.pdf')).readAsString(),
        '旧成品',
      );
      final pdf = File.fromUri(folder.uri.resolve('試印 · 线装 A3 (2).pdf'));
      expect(await pdf.length(), greaterThan(0));
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('右键保存整页，更多操作在窄窗预报长图尺寸并阻止过大范围', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Directory folder;
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('moye-page-menu-');
      addTearDown(() => folder.delete(recursive: true));
      reader = Reader(await startNativeEngine());
      fonts = await BookFonts.load();
      await reader.openDraft(
        const Manuscript(title: '四時', text: '春。\n夏。\n秋。\n冬。\n夜。\n雨。'),
      );
      await reader.configure(const LayoutOptions(columns: 1));
      await reader.goTo(1);
      await reader.chooseOutput(folder);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    await chooseFormat(tester, BookFormat.html);
    expect(find.text('生成 HTML'), findsOneWidget);
    final page = reader.visiblePage;
    final paper = find.byType(BookViewport);
    await scrollWheel(tester, -90);
    final transform = tester.widget<BookViewport>(paper).transform;
    final zoomed = transform.value.clone();
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.tap(paper, buttons: 2);
    await tester.pumpAndSettle();
    await tap(find.text('保存当前页 PNG…'));
    expect(find.text('1 页 → 1 张 PNG · 1100 × 1556 像素'), findsOneWidget);
    await tester.tap(find.text('保存 PNG'));
    await settleReader(tester, reader);
    expect(reader.messageKind, MessageKind.saved);
    expect(transform.value, zoomed);
    if (Platform.isMacOS) {
      final messenger = tester.binding.defaultBinaryMessenger;
      Uint8List? pasted;
      messenger.setMockMethodCallHandler(macDocuments, (call) async {
        expectSync(call.method, 'copyPageImage');
        pasted = call.arguments as Uint8List;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(macDocuments, null));
      await tester.tap(paper, buttons: 2);
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制当前页图片'));
      await settleReader(tester, reader);
      expect(reader.message, contains('已复制当前页图片'));
      await tester.runAsync(() async {
        final file = (await folder.list().single) as File;
        expect(pasted, await file.readAsBytes());
      });
    }
    tester.view.physicalSize = const Size(320, 680);
    await tester.pumpAndSettle();
    await tap(find.byTooltip('更多操作'));
    await tap(find.text('选页合成长图…'));
    final field = find.byType(TextFormField);
    await tester.enterText(field, '1-6');
    await tester.pumpAndSettle();
    expect(find.textContaining('请缩小范围'), findsOneWidget);
    final save = find.widgetWithText(FilledButton, '保存 PNG');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(field, '3,1-2，3');
    await tester.pumpAndSettle();
    expect(find.text('3 页 → 1 张 PNG · 1100 × 4668 像素'), findsOneWidget);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tap(find.text('取消'));
    await tester.runAsync(() async => expect(await folder.list().length, 1));
    expect(reader.visiblePage, same(page));
    expect(reader.format, BookFormat.html);
    expect(reader.remaining, 1);
    tester.view.physicalSize = const Size(1120, 800);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    final right = tester.getRect(paper).centerRight - const Offset(65, 0);
    expect(tester.widget<BookViewport>(paper).onLeft, isTrue);
    await tester.tapAt(right, buttons: 2);
    await tester.pumpAndSettle();
    expect(reader.page!.index, 0);
    await tap(find.text('保存当前页 PNG…'));
    expect(find.text('1 页 → 1 张 PNG · 1100 × 1556 像素'), findsOneWidget);
    await tester.tap(find.text('保存 PNG'));
    await settleReader(tester, reader);
    await tester.runAsync(() async {
      final files = await folder.list().toList();
      expect(files, hasLength(2));
      expect(files.any((f) => f.path.endsWith('正文第 1 页.png')), isTrue);
    });
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final left = tester.getRect(paper).centerLeft + const Offset(65, 0);
    await tester.tapAt(left, buttons: 2);
    await tester.pumpAndSettle();
    await tap(find.text('复制本页排印文字'));
    expect(reader.page!.index, 1);
    expect(copied, page!.sourceText);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('排版提示只在预览展开，不覆盖已生成、失败和重试状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late File broken;
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('moye-status-');
      addTearDown(() => folder.delete(recursive: true));
      final good = await File.fromUri(folder.uri.resolve('山行.txt'))
          .writeAsString('# 山行\n云桥。🌿');
      broken = await File.fromUri(folder.uri.resolve('秋夜.txt'))
          .writeAsBytes([0xff, 0xff]);
      final other = await File.fromUri(folder.uri.resolve('冬日.txt'))
          .writeAsString('# 冬日\n雪落。');
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.chooseOutput(folder);
      await reader.openPaths([good.path, other.path, broken.path]);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    final pending = find.text('待生成');
    final path = reader.queue.first.path!;
    expect(pending, findsNWidgets(3));
    expect(textColor(tester, pending.first), muted);
    expect(find.byTooltip(path), findsOneWidget);
    expect(textColor(tester, find.text(reader.message!)), noticeColor);

    await tester.tap(find.text('仅生成选中稿'));
    await settleReader(tester, reader);
    final saved = find.text('已生成 PDF');
    expect(textColor(tester, saved), savedColor);
    expect(textColor(tester, find.text(reader.message!)), savedColor);
    expect(find.byTooltip(path), findsOneWidget);
    final hints = reader.selected!.warnings;
    expect(hints.join(), contains('U+1F33F'));
    await tester.tap(find.text('提示 ${hints.length} 项'));
    await tester.pumpAndSettle();
    final details = tester.widget<SelectableText>(find.byType(SelectableText));
    for (final hint in hints) {
      expect(details.data, contains(hint));
    }
    await tester.tap(find.text('好'));
    await tester.pumpAndSettle();

    await tester.runAsync(
      () => reader.export(fonts, reader.format, Rect.zero, all: true),
    );
    await tester.pumpAndSettle();
    expect(saved, findsNWidgets(2));
    expect(textColor(tester, saved.first), savedColor);
    expect(textColor(tester, find.text('失败')), seal);
    final summary = find.text(reader.message!);
    expect(textColor(tester, summary, part: '成功 1 份'), savedColor);
    expect(textColor(tester, summary, part: '失败 1 份'), seal);
    final error = reader.queue.last.error!;
    expect(find.byTooltip('${reader.queue.last.path}\n$error'), findsOneWidget);
    await tester.runAsync(() => broken.writeAsString('# 秋夜\n灯火。'));
    await tester.tap(find.text('继续生成 1 份'));
    await settleReader(tester, reader);
    expect(saved, findsNWidgets(3));
    expect(textColor(tester, saved.last), savedColor);
    expect(textColor(tester, find.text(reader.message!)), savedColor);
    expect(find.text(error), findsNothing);
    tester.view.physicalSize = const Size(390, 806);
    await tester.pumpAndSettle();
    expect(textColor(tester, find.text(reader.message!)), savedColor);
    expect(textColor(tester, find.text('提示 ${hints.length} 项')), noticeColor);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('桌面投放、整批和单份快捷键、右键定位与窄窗重生共用队列，Delete 不抢编辑框', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 755);
    addTearDown(tester.view.reset);
    late _LocationReader reader;
    late BookFonts fonts;
    late File first;
    late Directory folder;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('moye-drop-');
      addTearDown(() => folder.delete(recursive: true));
      first = await File.fromUri(folder.uri.resolve('甲.txt'))
          .writeAsString('# 甲\n春');
      await File.fromUri(folder.uri.resolve('乙.txt')).writeAsString('# 乙\n秋');
      fonts = await BookFonts.load();
      reader = _LocationReader(await startNativeEngine());
      await reader.resetToExample();
      await reader.chooseOutput(folder);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> drag(String method, List<Object> data) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, data)),
        (_) {},
      );
      await tester.pump();
    }

    Future<void> shortcut(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settleReader(tester, reader);
    }

    const drop = MethodChannel('desktop_drop');
    final access = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(drop, (
      call,
    ) async {
      expectSync(call.arguments['apple-bookmark'], [7]);
      access.add(call.method);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        drop,
        null,
      ),
    );
    await drag('entered', [100.0, 100.0]);
    expect(find.textContaining('松开以添加'), findsOneWidget);
    await drag('performOperation_macos', [
      {'path': first.path},
      {
        'path': folder.path,
        'isDirectory': true,
        'apple-bookmark': Uint8List.fromList([7]),
      },
    ]);
    await settleReader(tester, reader);
    const scope = [
      'startAccessingSecurityScopedResource',
      'stopAccessingSecurityScopedResource',
    ];
    expect(access, scope);
    expect(find.textContaining('松开以添加'), findsNothing);
    expect(reader.queue, hasLength(2));
    expect(reader.selected!.name, '甲.txt');
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pumpAndSettle();
    expect(find.text('墨叶使用说明'), findsOneWidget);
    await shortcut(LogicalKeyboardKey.enter);
    expect(reader.remaining, 2);
    await tester.tap(find.text('好'));
    await tester.pumpAndSettle();
    if (Platform.isMacOS) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(find.text('墨叶使用说明'), findsOneWidget);
      await tester.tap(find.text('好'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('更多添加方式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建文稿'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '甲乙');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(find.text('确认移除'), findsNothing);
    await shortcut(LogicalKeyboardKey.numpadEnter);
    expect(reader.remaining, 2);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await shortcut(LogicalKeyboardKey.keyE);
    final saved = reader.selected!.outputPath!;
    expect(reader.remaining, 1);
    expect(find.text('继续生成 1 份'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    expect(reader.exporting, isTrue);
    await tester.pump();
    expect(textColor(tester, find.text(reader.activity!)), progressColor);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    expect(reader.stopping, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.numpadEnter);
    expect(reader.stopping, isTrue);
    await settleReader(tester, reader);
    expect(reader.message, contains('已停止'));
    expect(textColor(tester, find.text(reader.message!)), muted);
    expect(reader.remaining, 1);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.numpadEnter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.numpadEnter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(reader.busy, isFalse);
    expect(reader.selected!.outputPath, saved);
    await shortcut(LogicalKeyboardKey.enter);
    expect(reader.remaining, 0);
    expect(access, [...scope, ...scope]);
    expect(reader.selected!.outputPath, saved);
    final row = find.text('甲.txt');
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 65));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(reader.opened, (saved, false));
    await tester.tap(row, buttons: 2);
    await tester.pumpAndSettle();
    expect(find.text('打开 PDF'), findsOneWidget);
    await tester.tap(find.text('定位成品'));
    await tester.pumpAndSettle();
    expect(reader.opened, (saved, true));
    await chooseFormat(tester, BookFormat.epub);
    expect(reader.remaining, 2);
    expect(textColor(tester, find.text('待生成').first), muted);
    await tester.tap(row, buttons: 2);
    await tester.pumpAndSettle();
    expect(find.text('打开上次生成的 PDF'), findsOneWidget);
    await tester.tap(find.text('定位原件'));
    await tester.pumpAndSettle();
    expect(reader.opened, (reader.selected!.path!, true));
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('导出'));
    await tester.pumpAndSettle();
    expect(find.text('EPUB 固定版'), findsOneWidget);
    await chooseFormat(tester, BookFormat.pdf);
    expect(find.text('批量生成 PDF'), findsOneWidget);
    await chooseFormat(tester, BookFormat.epub);
    await tester.tap(find.text('批量生成 EPUB'));
    await settleReader(tester, reader);
    expect(reader.queue.map((job) => job.generated), [
      BookFormat.epub,
      BookFormat.epub,
    ]);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await settleReader(tester, reader);
    expect(reader.queue.single.name, '乙.txt');
    expect(await tester.runAsync(() => File(saved).exists()), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('翻页不把起始栏当作本页单删，删除后等待重排的中间帧不能沿用选区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 755);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late _DelayedPage engine;
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('moye-frame-');
      addTearDown(() => folder.delete(recursive: true));
      final file = File.fromUri(folder.uri.resolve('校樣.txt'));
      await file.writeAsString('# 卷首\n校樣一\n校樣二\n# 卷末\n正文');
      fonts = await BookFonts.load();
      engine = _DelayedPage(await startNativeEngine());
      reader = Reader(engine);
      await reader.openFile(file.path);
      await reader.view(BookPart.body);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> select() async {
      final page = reader.page!;
      final box = tester.getRect(find.byType(BookViewport));
      final x = page.glyphs.firstWhere((g) => g.text == '一').x;
      await tester.longPressAt(
        Offset(box.left + box.width * x / page.width, box.center.dy),
      );
      await tester.pumpAndSettle();
      expect(find.text('确认删除…'), findsOneWidget);
    }

    await select();
    await tester.tap(find.text('下一页'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    expect(find.text('确认删除…'), findsNothing);
    expect(find.textContaining('可翻页选末列'), findsOneWidget);
    await tester.tap(find.text('上一页'));
    await settleReader(tester, reader);
    await select();
    await tester.tap(find.text('确认删除…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    for (var i = 0; !engine.waiting && i < 100; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(engine.waiting, isTrue);
    tester.view.physicalSize = const Size(1000, 755);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    expect(reader.page, isNull);
    expect(find.byType(BookViewport), findsNothing);
    expect(find.text('确认删除…'), findsNothing);
    for (final target in [
      find.text('原样'),
      find.text('完整'),
      find.text('详细排版'),
      find.text('无背景'),
    ]) {
      expect(
        tester.getSemantics(target),
        isSemantics(isEnabled: false, hasTapAction: false),
      );
    }
    engine.resume.complete();
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, '卷首\n校樣二');
    expect(reader.canUndo, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('反向跨页选列、窄窗核对与取消、多段删页、撤销和全恢复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '校樣',
          text: '甲\n乙\n丙【雙行注】\n丁\n戊\n己\n庚\n辛\n壬\n癸',
        ),
      );
      await reader.configure(const LayoutOptions(columns: 2, smart: false));
      await reader.goTo(2);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await settleReader(tester, reader);
    }

    Future<void> menu(String label) async {
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tap(label);
    }

    final viewport = find.byType(BookViewport);
    SheetPainter painter() => tester.widget<BookViewport>(viewport).painter;
    Future<void> column(int c) async {
      final page = tester.getRect(viewport);
      final x = painter().columnBox(c).center.dx;
      await tester.tapAt(
        Offset(page.left + page.width * x / reader.page!.width, page.center.dy),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
    }

    await tap('选列删除');
    await column(0);
    await tap('上一页');
    expect(find.text('确认删除…'), findsNothing);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await tester.drag(viewport, const Offset(160, 0));
    await settleReader(tester, reader);
    expect(reader.page!.index, 0);
    await column(1);
    final range = painter().selection!;
    expect(range.start, (index: 0, column: 1));
    expect(range.end, (index: 2, column: 0));
    expect(find.text('复制'), findsNothing);
    await tap('删除');
    expect(find.textContaining('包含首尾两列'), findsOneWidget);
    await tap('取消');
    expect(reader.canUndo || reader.canRestore, isFalse);
    expect(painter().selection, same(range));
    await tap('删除');
    await tap('确认删除');
    expect(painter().selection, isNull);
    expect(reader.page!.sourceText, '甲\n己');
    expect(reader.draft!.text, '甲\n己\n庚\n辛\n壬\n癸');
    final afterColumns = reader.page;
    await menu('删除指定页…');
    await tester.enterText(find.byType(TextFormField), '3-1');
    await tap('下一步');
    expect(find.textContaining('请输入正序'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '1,3,3');
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入正序'), findsNothing);
    await tap('下一步');
    expect(find.text('删除正文第 1, 3 页？'), findsOneWidget);
    await tap('取消');
    expect(reader.page, same(afterColumns));
    await menu('删除指定页…');
    await tester.enterText(find.byType(TextFormField), '1,3');
    await tap('下一步');
    await tap('确认删除');
    expect(reader.page!.sourceText, '庚\n辛');
    await menu('撤销删除');
    expect(reader.page!.sourceText, '甲\n己');
    expect(reader.canUndo, isFalse);
    await menu('恢复全部正文');
    await tap('取消');
    expect(reader.canRestore, isTrue);
    await menu('恢复全部正文');
    await tap('确认恢复');
    expect(reader.page!.sourceText, '甲\n乙');
    expect(reader.canRestore, isFalse);
    await menu('选列删除');
    await column(1);
    await tester.runAsync(
      () => reader.configure(const LayoutOptions(columns: 4)),
    );
    await settleReader(tester, reader);
    expect(painter().selection, isNull);
    await menu('选列删除');
    await column(1);
    final first = reader.selected!;
    await tester.runAsync(
      () => reader.openDraft(const Manuscript(title: '他卷', text: '甲\n乙')),
    );
    await settleReader(tester, reader);
    await tester.runAsync(() => reader.select(first));
    await settleReader(tester, reader);
    expect(painter().selection, isNull);
    expect(find.byTooltip('退出选栏'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('从桌面切换到平板和手机，键盘、手势与底部设置操作同一会话', (tester) async {
    final view = tester.view;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(1000, 755);
    addTearDown(view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.resetToExample();
    });
    addTearDown(reader.dispose);
    Future<void> settle() => settleReader(tester, reader);

    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settle();
    final cover = find.descendant(
      of: find.byType(BookViewport),
      matching: find.byWidgetPredicate(
        (w) =>
            w is CustomPaint &&
            w.painter is SheetPainter &&
            (w.painter! as SheetPainter).page.part == BookPart.cover,
      ),
    );
    expect(reader.queue, isEmpty);
    expect(find.text('排版示例'), findsOneWidget);
    expect(find.text('添加文档'), findsOneWidget);
    expect(find.textContaining('示例封面不导出'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '生成 PDF'))
          .onPressed,
      isNull,
    );
    final paper = tester.getRect(cover);
    final queue = tester.getRect(find.byType(DocumentQueue));
    expect(paper.top, greaterThan(queue.top));
    expect(paper.left, greaterThan(queue.right));
    expect(paper.width / paper.height, closeTo(550 / 778, .001));
    expect(queue.width, lessThan(view.physicalSize.width * .4));
    view.physicalSize = const Size(930, 665);
    await tester.pumpAndSettle();
    expect(cover, findsOneWidget);
    expect(find.text('点击添加文档'), findsOneWidget);
    await tester.tap(find.text('正文'));
    await settle();
    expect(find.text('1 / …'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await settle();
    expect(reader.page!.index, 1);
    await tester.tap(find.text('目录'));
    await settle();
    tester.semantics.tap(find.semantics.byLabel('冬日訪友'));
    await settle();
    expect(reader.currentChapter, reader.book!.outline.length - 1);
    expect(find.byType(BookViewport), findsOneWidget);
    await tester.tap(find.text('原样'));
    await settle();
    expect(reader.options.vermilion, isFalse);
    await tester.tap(find.text('朱点'));
    await settle();
    expect(reader.options.vermilion, isTrue);
    expect(reader.page!.glyphs.any((g) => g.vermilion), isTrue);
    final viewport = find.byType(BookViewport);
    final transform = tester.widget<BookViewport>(viewport).transform;
    double scale() => transform.value.getMaxScaleOnAxis();
    final point = tester.getCenter(viewport) + const Offset(55, -96);
    final local = point - tester.getTopLeft(viewport);
    await scrollWheel(tester, -90, at: point);
    expect(scale(), inExclusiveRange(1, 4));
    expect((transform.toScene(local) - local).distance, lessThan(.01));
    final zoomed = scale();
    await scrollWheel(tester, 40, at: point);
    expect(scale(), inExclusiveRange(1, zoomed));
    await scrollWheel(tester, 500, at: point);
    expect(scale(), 1);
    await scrollWheel(
      tester,
      -90,
      at: tester.getCenter(find.byType(DocumentQueue)),
    );
    expect(scale(), 1);
    await tester.tap(find.byTooltip('放大预览'));
    await settle();
    expect(find.text('放大细节'), findsNothing);
    await scrollWheel(tester, -500);
    expect(scale(), 4);
    expect(find.text('适合整页'), findsNothing);
    await scrollWheel(tester, -120);
    expect(scale(), 4);
    await scrollWheel(tester, 500);
    expect(scale(), 1);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    view.physicalSize = const Size(768, 1024);
    await tester.pumpAndSettle();
    expect(find.byType(DocumentQueue), findsNothing);
    expect(find.byType(BookViewport), findsOneWidget);
    view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    expect(find.byTooltip('排版设置'), findsNothing);
    expect(find.text('排版'), findsOneWidget);
    final before = reader.page!.index;
    await tester.drag(find.byType(BookViewport), const Offset(140, 0));
    await settle();
    expect(reader.page!.index, before - 1);
    await compactLayout(tester, reader, '行格');
    await tester.ensureVisible(find.byTooltip('减小每页栏数'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('减小每页栏数'));
    await settle();
    await layoutTap(tester, reader, find.text('应用'));
    expect(reader.options.columns, 10);
    await tester.tap(find.byType(BookViewport));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.text('排版'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('排版'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('桌面、放大和窄屏查看同页不同样例，返回封面，正文当前页不列样页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 665);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '選詩',
          text: '# 诗稿\n㓆山[1]。㓆。[1]原书。\n㓆【夹注】\n風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。',
        ),
      );
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    Future<void> settleSamples() async {
      await settleReader(tester, reader);
      for (var i = 0; i < 100 && reader.samples == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(reader.samples, isNotNull, reason: reader.sampleWarning);
    }

    await settleSamples();
    final hits = reader.samples!.samples;
    expect(hits.map((s) => s.index), [0, 0, 0]);
    for (final hit in hits) {
      if (hit.kind == SampleKind.gloss) {
        await tester.tap(find.byTooltip('放大预览'));
      } else if (hit.kind == SampleKind.poetry) {
        await tester.tap(find.text('完成'));
        tester.view.physicalSize = const Size(320, 680);
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('查看样页').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(hit.kind.label));
      await settleSamples();
      expect(reader.part, BookPart.body);
      expect(find.byTooltip('查看样页'), findsNothing);
      final painter = tester
          .widget<BookViewport>(find.byType(BookViewport))
          .painter;
      expect(painter.sampleTarget, hit.source);
      expect(painter.page.glyphs.map((g) => g.source), contains(hit.source));
      await tester.tap(find.text('返回原页').last);
      await settleSamples();
      expect(reader.part, BookPart.cover);
      expect(reader.sample, isNull);
      expect(find.text('返回原页'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('窄屏校本书签跳转同块非零字节，注评不挤占印刷标题和页码', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '校本',
          text: '# 雜記\n山𠀀[4]。[4]別本作川。\n說明：見舊抄本。\n集評：善。\n# 卷二\n末\n## 春\n風',
        ),
      );
      await reader.configure(const LayoutOptions(columns: 1, halfRail: true));
      await reader.goTo(1);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    expect(reader.book!.outline[1].source, (block: 1, byte: 13));
    expect(reader.currentBookmark, 0);
    expect(reader.outline.map((e) => e.title), ['雜記', '卷二', '春']);
    expect(find.textContaining('3 项目录'), findsOneWidget);
    await tester.tap(find.byTooltip('校本书签'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('注釋'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 2);
    expect(reader.page!.sourceText, '[4]別本作川。');
    expect(reader.currentBookmark, 1);
    expect(reader.currentChapter, 0);
    expect(reader.message, contains('右起第 1 列'));
    await tester.runAsync(() async {
      await reader.configure(reader.options.copyWith(columns: 6));
      await reader.loadOutline();
    });
    await settleReader(tester, reader);
    expect(reader.currentBookmark, 1);
    expect(find.bySemanticsLabel('注釋'), findsNothing);
    expect(reader.visiblePage!.sourceText, isNot(contains('集評')));
    await tester.tap(find.bySemanticsLabel('卷二'));
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(reader.currentChapter, 1);
    expect(reader.currentBookmark, 4);
    expect(reader.page!.sourceText, contains('卷二'));
    tester.view.physicalSize = const Size(930, 665);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('放大预览'));
    await settleReader(tester, reader);
    await tester.tap(find.byTooltip('校本书签').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('集評'));
    await settleReader(tester, reader);
    expect(reader.currentBookmark, 3);
    expect(reader.message, contains('右起第 5 列'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => reader.configure(reader.options.copyWith(smart: false)),
    );
    await settleReader(tester, reader);
    expect(find.byTooltip('校本书签'), findsNothing);
    expect(reader.currentChapter, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('总目上框只开分目，下框待排和朱码定位同名卷；删至 22 项再撤销刷新热区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.reset);
    late Reader reader;
    late Engine engine;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      engine = await startNativeEngine();
      reader = Reader(engine);
      await reader.openDraft(
        Manuscript(
          title: '溪上',
          text: [
            for (var i = 1; i <= 21; i++) ...[
              if (i == 1 || i == 12) '# 同卷',
              '## 第$i篇',
              i == 1 ? '微雨[1]。\n[1]舊作晴。' : '溪水清。',
            ],
          ].join('\n'),
        ),
      );
      await reader.loadOutline();
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    Future<void> tap(Finder link) async {
      await tester.tap(link);
      await tester.pump(const Duration(milliseconds: 400));
      await settleReader(tester, reader);
    }

    final session = reader.book!.session;
    final target = reader.outline[12];
    expect(reader.book!.outline[13], target);
    expect(reader.visiblePage!.pendingLinks.single.target, target.source);
    Finder area(String message) => find.byWidgetPredicate(
      (w) => w is Tooltip && w.message == message,
      description: message,
    );
    final upper = area('同卷 · 进入分目，目录第 4 页');
    final pending = area('同卷 · 待排，点按定位正文');
    expect(
      tester.getRect(upper).bottom,
      closeTo(tester.getRect(pending).top, .01),
    );
    await tap(upper);
    expect(reader.part, BookPart.contents);
    expect(reader.visiblePage!.index, 3);
    expect(reader.visiblePage!.sourceText, contains('第21篇'));
    expect(await tester.runAsync(() => engine.progress(session)), (
      ready: 1,
      total: null,
    ));
    await tap(find.bySemanticsLabel('目录第 1 页').first);
    await tap(pending);
    expect(reader.currentChapter, 12);
    expect(reader.page!.index, 3);
    await tap(find.bySemanticsLabel('目录第 4 页'));
    expect(reader.visiblePage!.index, 3);
    await tap(find.bySemanticsLabel('目录第 1 页').first);
    expect(pending, findsNothing);
    await tap(area('同卷 · 正文第 4 页'));
    expect(reader.currentChapter, 12);
    expect(reader.currentBookmark, 13);
    await tester.runAsync(() async {
      final last = reader.outline.last;
      await reader.jump(last);
      final title = reader.page!.glyphs.firstWhere(
        (g) => g.source == last.source,
      );
      await reader.remove(title.column);
      await reader.loadOutline();
    });
    await settleReader(tester, reader);
    expect(reader.outline, hasLength(22));
    expect(upper, findsNothing);
    expect(find.bySemanticsLabel('第1篇'), findsOneWidget);
    await tester.runAsync(() async {
      await reader.view(BookPart.body);
      await reader.undo();
      await reader.loadOutline();
    });
    await settleReader(tester, reader);
    expect(reader.book!.session, session);
    expect(reader.outline, hasLength(23));
    expect(upper, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('竖排目录按层级右起，独立翻页并从窄屏同名标题跳回对应正文', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 755);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.openDraft(
        const Manuscript(
          title: '題集',
          text: '# 卷首\n序\n## 同題\n首稿\n### 附錄\n內文\n# 卷二\n題後\n## 同題\n次稿\n# 卷末\n結語',
        ),
      );
      await reader.configure(const LayoutOptions(columns: 5));
    });
    addTearDown(reader.dispose);
    Future<void> settle() => settleReader(tester, reader);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    final body = reader.page;
    final progress = reader.progress;
    await tester.tap(find.text('目录'));
    await settle();
    final first = reader.outlinePreview!.page;
    final sheet = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(BookViewport),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is SheetPainter,
        ),
      ),
    );
    expect((sheet.painter! as SheetPainter).page, same(first));
    Glyph glyph(String text) => first.glyphs.firstWhere((g) => g.text == text);
    expect(glyph('目').x, greaterThan(glyph('首').x));
    expect(glyph('首').x, greaterThan(glyph('同').x));
    expect(glyph('首').y, lessThan(glyph('同').y));
    expect(glyph('同').y, lessThan(glyph('附').y));
    expect(find.bySemanticsLabel('同題'), findsOneWidget);
    expect(find.text('选列删除'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await settle();
    expect(reader.outlinePreview!.page.index, 1);
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byTooltip('跳转目录页码'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1');
    await tester.tap(find.text('跳转'));
    await settle();
    expect(reader.outlinePreview!.page.index, 0);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PageGestures), const Offset(-120, 0));
    await settle();
    final last = reader.outlinePreview!.page;
    expect(last.index, 1);
    expect(reader.page, same(body));
    expect(reader.progress, progress);
    expect(reader.currentChapter, 0);
    expect(find.bySemanticsLabel('同題'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('同題')).hint,
      contains('待排'),
    );
    expect(
      last.pendingLinks.map((l) => l.target),
      contains(reader.outline[4].source),
    );
    final paper = tester.getRect(find.byType(PageGestures));
    final title = last.glyphs.firstWhere((g) => g.text == '同');
    await tester.tapAt(
      paper.topLeft +
          Offset(
            paper.width * title.x / last.width,
            paper.height * (title.y + title.fontSize / 2) / last.height,
          ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(find.byType(BookViewport), findsOneWidget);
    expect(reader.currentChapter, 4);
    expect(reader.page!.sourceText, contains('次稿'));
    final target = reader.page!.index;
    await tester.tap(find.text('目录'));
    await settle();
    expect(reader.visiblePage!.index, last.index);
    expect(
      tester.getSemantics(find.bySemanticsLabel('同題')).hint,
      '正文第 ${target + 1} 页',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('导入后无示例封面，按列确认删除，生成所选格式，撤销并清空', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 755);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    late File file;
    const source = '# 序\n山色如畫。\n# 卷二\n此欄待刪【舊注】。\n江上月明。';
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('moye-workbench-');
      addTearDown(() => folder.delete(recursive: true));
      file = File.fromUri(folder.uri.resolve('古文選讀.txt'));
      await file.writeAsString(source);
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.resetToExample();
      await reader.chooseOutput(folder);
    });
    addTearDown(reader.dispose);
    Future<void> settle() => settleReader(tester, reader);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await tester.runAsync(() => reader.openFile(file.path));
    await settle();
    expect(find.text('封面'), findsOneWidget);
    expect(reader.visiblePage!.cover!.slip.title, '古文選讀');
    expect(find.text('阅读'), findsOneWidget);
    expect(find.text('古文選讀.txt'), findsOneWidget);
    await tester.tap(find.text('目录'));
    await settle();
    await tester.tap(find.bySemanticsLabel('完整版心'));
    await settle();
    final first = reader.outlinePreview!.page;
    await tester.tap(find.bySemanticsLabel('半边版心'));
    await settle();
    expect(
      reader.outlinePreview!.page.glyphs.first.x,
      lessThan(first.glyphs.first.x),
    );
    await tester.tap(find.bySemanticsLabel('卷二'));
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(reader.currentChapter, 1);
    expect(reader.page!.index, 1);
    await tester.tap(find.text('选列删除'));
    await tester.pumpAndSettle();
    final page = reader.page!;
    final glyph = page.glyphs.firstWhere((g) => g.text == '此');
    final paper = tester.getRect(find.byType(BookViewport));
    await tester.tapAt(
      paper.topLeft +
          Offset(paper.width * glyph.x / page.width, paper.height * .7),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.textContaining('右起第 ${glyph.column + 1} 列'), findsOneWidget);
    await tester.tap(find.text('确认删除…'));
    await tester.pumpAndSettle();
    expect(reader.page, same(page));
    await tester.tap(find.text('确认删除'));
    await settle();
    expect(reader.canUndo, isTrue);
    expect(reader.page!.sourceText, isNot(contains('此欄待刪')));
    await tester.tap(find.text('目录'));
    await settle();
    await chooseFormat(tester, BookFormat.epub);
    await tester.tap(find.text('生成 EPUB'));
    await settle();
    expect(find.textContaining('已保存 古文選讀'), findsOneWidget);
    expect(reader.progress.total, 2);
    final original = reader.selected!;
    await tester.runAsync(() async {
      final output = await file.parent
          .list()
          .where((f) => f.path.endsWith('.epub'))
          .single;
      expect(original.outputPath, output.path);
      await reader.openFile(output.path);
      expect(reader.failed, isFalse, reason: reader.message);
      expect(reader.page!.sourceText, '序\n山色如畫。');
      await reader.goTo(1);
      expect(reader.page!.sourceText, '卷二\n江上月明。');
      expect(await file.readAsString(), source);
    });
    await settle();
    tester.view.physicalSize = const Size(390, 806);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('转换队列'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('古文選讀.txt'));
    await settle();
    expect(reader.selected, same(original));
    expect(reader.page!.index, 1);
    expect(reader.canUndo, isTrue);
    tester.view.physicalSize = const Size(1050, 755);
    await tester.pumpAndSettle();
    expect(reader.part, BookPart.contents);
    await tester.tap(find.text('正文'));
    await settle();
    await tester.tap(find.text('删页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销删除'));
    await settle();
    expect(reader.page!.sourceText, page.sourceText);
    expect(original.outputPath, isNull);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(reader.queue, hasLength(2));
    await tester.tap(find.text('确认清空'));
    await settle();
    expect(reader.queue, isEmpty);
    expect(find.text('封面'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });

  testWidgets('导入稿展示警告，长按删栏须确认，更多菜单可以删页或撤销', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    late Reader reader;
    late BookFonts fonts;
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('moye-ui-');
      addTearDown(() => folder.delete(recursive: true));
      final file = File.fromUri(folder.uri.resolve('校閱.txt'));
      await file.writeAsString('甲𠀀【舊注】乙。🌿🌿\n丙丁。');
      fonts = await BookFonts.load();
      reader = Reader(await startNativeEngine());
      await reader.resetToExample();
      await reader.configure(const LayoutOptions(traditional: false));
      await reader.openFile(file.path);
    });
    addTearDown(reader.dispose);
    await tester.pumpWidget(
      MoyeApp(
        home: Workspace(reader: reader, fonts: fonts),
      ),
    );
    await settleReader(tester, reader);
    expect(find.textContaining('未识别到章节'), findsOneWidget);
    await tester.tap(find.text('正文'));
    await settleReader(tester, reader);
    final warnings = reader.book!.warnings;
    await tester.tap(find.text('提示 2 项'));
    await tester.pumpAndSettle();
    final details = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(details, contains('U+1F33F'));
    expect(details, contains('本页字库缺少 1 种字形，已用方框标示'));
    await tester.tap(find.text('好'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('目录'));
    await settleReader(tester, reader);
    expect(reader.book!.outline, isEmpty);
    expect(reader.outlinePreview!.page.sourceText, contains('校閱'));
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == '校閱',
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await settleReader(tester, reader);
    expect(find.byType(BookViewport), findsOneWidget);
    final page = reader.page!;
    final first = page.glyphs.first;
    final paper = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SheetPainter,
      ),
    );
    await tester.longPressAt(
      paper.topLeft +
          Offset(
            paper.width * first.x / page.width,
            paper.height * (first.y + first.fontSize / 2) / page.height,
          ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全屏阅读'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出选栏'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(reader.page, same(page));
    expect(reader.canUndo, isFalse);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, '丙丁。');
    expect(reader.draft, isNull);
    expect(reader.book!.warnings, warnings);
    await tester.tap(find.byType(BookViewport));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('编辑文稿'), findsNothing);
    await tester.tap(find.text('删除本页'));
    await tester.pumpAndSettle();
    expect(find.text('删除第 1 页？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销删除'));
    await settleReader(tester, reader);
    expect(reader.page!.sourceText, page.sourceText);
    expect(reader.book!.warnings, warnings);
    expect(reader.canUndo, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(reader.shutdown);
  });
}
