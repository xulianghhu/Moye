import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moye/main.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/example.dart';
import 'package:moye/src/files.dart' show macDocuments;
import 'package:moye/src/fonts.dart';
import 'package:moye/src/origin_comparison.dart';
import 'package:moye/src/reader.dart';
import 'package:moye/src/scan_draft.dart';
import 'package:moye/src/sheet.dart';

import 'native.dart';
import 'workspace_test.dart' show settleReader;

final _digest = base64Encode(Uint8List(32));

ScanManuscript _scan({bool authorized = true}) => ScanManuscript(
  '渡口小記',
  [
    ScanPage(3)..text = '岸邊初見水',
    ScanPage(9)..text = '隔浦一舟來',
    ScanPage(12)..text = '歸人已過橋',
  ],
  digest: _digest,
  bookmark: authorized ? Uint8List.fromList([7]) : null,
);

final class _Picked extends PlatformFile {
  _Picked(this.uri);
  @override
  final Uri uri;

  @override
  Never noSuchMethod(Invocation invocation) => fail('$invocation');
}

class _Picker extends FilePickerPlatform {
  Uri? witness;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => [if (witness case final uri?) _Picked(uri)];

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _Picked(Uri.file('/fixture.png'));
}

Future<Reader> _open(
  WidgetTester tester,
  Manuscript draft, {
  Size size = const Size(1040, 700),
  Future<void> Function(Reader)? prepare,
  Future<Object?> Function(MethodCall, Uint8List)? channel,
  VoidCallback? close,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  late Reader reader;
  late BookFonts fonts;
  late Uint8List preview;
  await tester.runAsync(() async {
    reader = Reader(await startNativeEngine());
    fonts = await BookFonts.load();
    preview = Uint8List.sublistView(
      await rootBundle.load('assets/papers/xuan.png'),
    );
    await reader.openDraft(draft, preserveCharacters: true);
    await reader.configure(reader.options.copyWith(columns: 2, smart: false));
    await reader.view(BookPart.body);
    await prepare?.call(reader);
  });
  addTearDown(reader.dispose);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(macDocuments, (call) async {
    if (channel == null) fail('意外读取本机书影：${call.method}');
    return channel(call, preview);
  });
  addTearDown(() => messenger.setMockMethodCallHandler(macDocuments, null));
  expect(reader.failed, isFalse, reason: reader.message);
  await tester.pumpWidget(
    MoyeApp(
      home: OriginComparison(
        reader: reader,
        fonts: fonts,
        onClose: close ?? () {},
      ),
    ),
  );
  await tester.pump();
  return reader;
}

final _paper = find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is SheetPainter,
);

Offset _firstGlyph(WidgetTester tester, Reader reader, int block) {
  final page = reader.page!;
  final glyph = page.glyphs.firstWhere(
    (g) => g.source.block == block && !g.hidden,
  );
  final box = tester.renderObject<RenderBox>(_paper);
  return box.localToGlobal(
    Offset(glyph.x, glyph.y + glyph.advance / 2) *
        (box.size.width / page.width),
  );
}

Future<void> _select(WidgetTester tester, Reader reader, int block) async {
  await tester.tapAt(
    _firstGlyph(tester, reader, block),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
}

void main() {
  test('TXT 打开后不重读，删栏、变长校改、换版及书稿重开各守其原文基准', () async {
    final root = await Directory.systemTemp.createTemp('moye-opening-');
    addTearDown(() => root.delete(recursive: true));
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    const original = '东风拂过小桥，桃花映水。';
    final file = await File.fromUri(root.uri.resolve('春.txt'))
        .writeAsString('旧序\n$original\n尾声');
    await reader.openFile(file.path);
    await file.writeAsString('磁盘已更改');
    await reader.configure(
      const LayoutOptions(columns: 1, punctuation: Punctuation.plain),
    );
    await reader.view(BookPart.body);
    await reader.remove(0);
    expect(reader.failed, isFalse, reason: reader.message);
    final before = (await reader.openingText(reader.page!)).single;
    expect(before.openingBlock, 1);
    expect(before.block, 0);
    expect(before.text, original);
    expect(before.changed, isFalse);
    final proof = (await reader.proofPage(reader.book!, 0)).page!;
    expect(proof.glyphs.first.text, '東');
    await reader.configure(reader.options.copyWith(traditional: false));
    const range = (start: (block: 0, byte: 0), end: (block: 0, byte: 3));
    await reader.replace(reader.page!, range, '新訂東');
    await reader.configure(
      reader.options.copyWith(columns: 3, traditional: true),
    );
    expect(reader.failed, isFalse, reason: reader.message);
    final next = await reader.openingText(reader.page!);
    expect(next.first.text, original);
    expect(next.first.changed, isTrue);
    expect(next.last.text, '尾声');
    expect(next.last.openingBlock, 2);
    await reader.saveManuscript(Rect.zero, directory: root);
    expect(reader.failed, isFalse, reason: reader.message);
    final saved =
        await root.list().firstWhere((f) => f.path.endsWith('.moye')) as File;
    expect(await saved.readAsString(), isNot(contains('旧序')));
    await reader.undo();
    expect((await reader.openingText(reader.page!)).first, before);
    await reader.undo();
    expect((await reader.openingText(reader.page!)).first.text, '旧序');
    await reader.openFile(saved.path);
    await reader.view(BookPart.body);
    final reopened = (await reader.openingText(reader.page!)).first;
    expect(reopened.text, '新訂東风拂过小桥，桃花映水。');
    expect(reopened.openingBlock, 0);
    expect(reopened.changed, isFalse);
    expect(await file.readAsString(), '磁盘已更改');
  });

  testWidgets('江南小記白文仍显示打开时的标点，左右互选段落，窄屏切换不丢位置', (tester) async {
    final reader = await _open(
      tester,
      example,
      prepare: (reader) async {
        await reader.configure(
          const LayoutOptions(columns: 11, punctuation: Punctuation.plain),
        );
        await reader.goTo(0);
      },
    );
    await settleReader(tester, reader);
    final original = reader.page!;
    expect(find.text('以本次打开的文字为准'), findsOneWidget);
    expect(find.textContaining('東風拂過小橋，桃花映水。'), findsOneWidget);
    expect(original.glyphs.where((g) => g.text == '，' && !g.hidden), isEmpty);
    await tester.tap(find.textContaining('東風拂過小橋，桃花映水。'));
    await tester.pumpAndSettle();
    expect(find.textContaining('现第 3 段'), findsOneWidget);
    await _select(tester, reader, 1);
    await tester.pumpAndSettle();
    expect(find.textContaining('现第 2 段'), findsOneWidget);
    tester.view.physicalSize = const Size(390, 700);
    await settleReader(tester, reader);
    await tester.tap(find.text('重排页'));
    await tester.pumpAndSettle();
    expect(find.textContaining('现第 2 段'), findsOneWidget);
    await tester.tap(find.text('原文段落'));
    await settleReader(tester, reader);
    expect(find.textContaining('東風拂過小橋，桃花映水。'), findsOneWidget);
    expect(reader.page, same(original));
    expect(reader.draft, same(example));
  });

  testWidgets('版本就地比较增删改，切换乙本、取消取舍和排印副本不改甲本', (tester) async {
    const base = Manuscript(title: '甲稿', text: '清溪風起，舟初過橋。夜深歸。');
    const other = Manuscript(title: '乙稿', text: '青溪風起，舟過橋。夜更深歸。');
    final reader = await _open(
      tester,
      base,
      prepare: (reader) async {
        final a = reader.selected!;
        await reader.openDraft(other);
        await reader.openDraft(Manuscript(title: '同文', text: base.text));
        await reader.select(a);
        await reader.view(BookPart.body);
        const span = (start: (block: 0, byte: 0), end: (block: 0, byte: 3));
        await reader.annotate(
          reader.page!,
          const BookAnnotation(
            span,
            AnnotationKind.circle,
            AnnotationInk.vermilion,
            '',
          ),
        );
      },
    );
    await settleReader(tester, reader);
    final original = reader.page;
    Future<void> tap(String value) async {
      await tester.tap(find.text(value));
      await settleReader(tester, reader);
    }

    await tap('版本');
    expect(find.byType(Dialog), findsNothing);
    await tap('同文');
    expect(find.textContaining('标题层级相同'), findsOneWidget);
    await tap('另选乙本');
    await tap('乙稿');
    expect(find.textContaining('第 1 / 3 处'), findsOneWidget);
    expect(
      tester.getCenter(find.text('取甲')).dx,
      lessThan(tester.getCenter(find.text('取乙')).dx),
    );
    await tap('取乙');
    await tester.enterText(find.byType(TextFormField), '据乙本');
    await tap('原文');
    await tap('继续对勘');
    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(find.textContaining('甲多'), findsOneWidget);
    await tap('取乙');
    tester.view.physicalSize = const Size(360, 720);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(find.textContaining('乙多'), findsOneWidget);
    expect(
      tester.getCenter(find.text('取甲')).dy,
      lessThan(tester.getCenter(find.text('取乙')).dy),
    );
    await tap('取乙');
    await tester.tap(find.byTooltip('上一处'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 2 / 3 处'), findsOneWidget);
    expect(reader.page, same(original));
    await tester.scrollUntilVisible(
      find.text('排印校订副本'),
      220,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tap('排印校订副本');
    expect(reader.queue, hasLength(4));
    expect(reader.draft!.text, other.text);
    expect(reader.collationNotes, contains('据乙本'));
    await tester.runAsync(() => reader.select(reader.queue.first));
    await settleReader(tester, reader);
    expect(reader.draft, same(base));
    expect(reader.page!.annotations.marks, hasLength(1));
  });

  testWidgets('本地乙本取消、读取失败和再次选择不会入队或影响当前甲稿', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    final reader = await _open(
      tester,
      const Manuscript(title: '甲本', text: '江邊月'),
    );
    await settleReader(tester, reader);
    final page = reader.page;
    await tester.tap(find.text('版本'));
    await tester.pumpAndSettle();
    Future<void> choose() async {
      await tester.tap(find.text('打开本地乙本…'));
      await settleReader(tester, reader);
    }

    await choose();
    expect(find.textContaining('无法对勘'), findsNothing);
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('moye-pick-'),
    ))!;
    addTearDown(() => root.delete(recursive: true));
    picker.witness = root.uri.resolve('乙本.txt');
    await choose();
    expect(find.textContaining('无法对勘'), findsOneWidget);
    await tester.runAsync(
      () => File.fromUri(picker.witness!).writeAsString('江邊雪'),
    );
    await choose();
    expect(find.textContaining('第 1 / 1 处'), findsOneWidget);
    expect(reader.page, same(page));
    expect(reader.queue, hasLength(1));
  });

  testWidgets('宽屏从阅读锚点对照，换出处、独立缩放和固定书影不改正文或批校', (tester) async {
    final previews = <int>[];
    var closed = false;
    final draft = _scan();
    final reader = await _open(
      tester,
      draft,
      close: () => closed = true,
      prepare: (reader) async {
        const span = (start: (block: 1, byte: 0), end: (block: 1, byte: 3));
        await reader.setFolio(reader.page!, span, {
          'volume': '三',
          'leaf': '十二',
          'verso': true,
        });
        await reader.annotate(
          reader.page!,
          const BookAnnotation(
            span,
            AnnotationKind.circle,
            AnnotationInk.vermilion,
            '',
          ),
        );
        await reader.locateProof(span.start);
      },
      channel: (call, bytes) async {
        switch (call.method) {
          case 'scanResume':
            return {'digest': _digest, 'count': 13};
          case 'scanPreview':
            previews.add(call.arguments as int);
            return {'data': bytes};
          case 'scanClose':
            return null;
          default:
            fail(call.method);
        }
      },
    );
    await settleReader(tester, reader);
    final first = reader.page!;
    expect(first.origins.keys, [0, 1]);
    expect(find.text('原卷三·第十二叶背 · 书影第 10 页'), findsOneWidget);
    expect(find.text('隔浦一舟來'), findsOneWidget);
    expect(
      (tester.widget<CustomPaint>(_paper).painter as SheetPainter).page,
      same(first),
    );
    await _select(tester, reader, 0);
    await tester.pumpAndSettle();
    expect(find.text('书影第 4 页'), findsOneWidget);
    expect(find.text('岸邊初見水'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('放大重排页'));
      await tester.pumpAndSettle();
    }
    final viewport = tester.getRect(find.byType(PageGestures).last);
    expect(viewport.contains(_firstGlyph(tester, reader, 1)), isFalse);
    await tester.tap(find.byTooltip('切换本页出处'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('原卷三·第十二叶背 · 书影第 10 页'));
    await tester.pumpAndSettle();
    expect(reader.page, same(first));
    expect(reader.proofTarget, (block: 1, byte: 0));
    expect(viewport.contains(_firstGlyph(tester, reader, 1)), isTrue);
    await tester.tap(find.text('156%'));
    await tester.pumpAndSettle();
    if (Platform.isMacOS) {
      expect(previews, [9, 3, 9]);
      expect(
        tester.getCenter(find.byType(Image)).dx,
        lessThan(tester.getCenter(_paper).dx),
      );
      await tester.tap(find.byTooltip('放大原书影'));
      await tester.pumpAndSettle();
      expect(find.text('125%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
    } else {
      expect(find.textContaining('需在 Mac'), findsOneWidget);
      expect(find.text('重新关联本机书影'), findsNothing);
      expect(previews, isEmpty);
    }
    await tester.tap(find.byTooltip('放大重排页'));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsNWidgets(Platform.isMacOS ? 2 : 1));
    if (Platform.isMacOS) {
      await tester.tap(find.byTooltip('关闭联动定位，固定书影'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('下一正文页'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    if (Platform.isMacOS) {
      expect(find.textContaining('已固定 · 原卷三·第十二叶背'), findsOneWidget);
      expect(find.byTooltip('编辑原叶'), findsNothing);
      await tester.tap(find.byTooltip('恢复联动定位'));
      await tester.pumpAndSettle();
    }
    expect(find.text('书影第 13 页'), findsOneWidget);
    if (Platform.isMacOS) expect(previews, [9, 3, 9, 12]);
    await tester.tap(find.byTooltip('上一正文页'));
    await settleReader(tester, reader);
    expect(reader.page!.annotations.marks, hasLength(1));
    expect(reader.draft, same(draft));
    expect(reader.undoLabel, '撤销评点');
    expect(find.text('书影第 4 页'), findsOneWidget);
    await tester.tap(find.byTooltip('退出对照'));
    expect(closed, isTrue);
  });

  testWidgets('竖屏无出处不猜图，选段标叶后切换、缩放和翻页仍沿用 Reader', (tester) async {
    final reader = await _open(
      tester,
      const Manuscript(title: '小記', text: '雲初起\n一舟至\n水未平'),
      size: const Size(320, 584),
    );
    await settleReader(tester, reader);
    expect(find.text('雲初起'), findsOneWidget);
    await tester.tap(find.text('书影'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本页没有原叶记录'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.text('重排页'));
    await tester.pumpAndSettle();
    await _select(tester, reader, 1);
    await tester.tap(find.byTooltip('重排页缩放'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('150%'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('原书影'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本段没有原叶记录'), findsOneWidget);
    await tester.tap(find.text('重排页'));
    await tester.pumpAndSettle();
    expect(find.text('150%'), findsOneWidget);
    await tester.tap(find.text('原书影'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('标记原叶'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '二');
    await tester.enterText(find.byType(TextField).last, '五');
    await tester.tap(find.text('标记叶码'));
    await settleReader(tester, reader);
    expect(reader.page!.origins.keys, [1]);
    expect(find.textContaining('仅标记了卷叶'), findsOneWidget);
    expect(find.text('原卷二·第五叶正'), findsOneWidget);
    expect(find.text('重新关联本机书影'), findsNothing);
    await tester.tap(find.text('重排页'));
    await tester.pumpAndSettle();
    expect(find.text('一舟至'), findsOneWidget);
    await tester.tap(find.byTooltip('下一正文页'));
    await settleReader(tester, reader);
    expect(reader.page!.index, 1);
    await tester.tap(find.text('原书影'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本页没有原叶记录'), findsOneWidget);
    expect(reader.page!.index, 1);
    await tester.tap(find.byTooltip('上一正文页'));
    await settleReader(tester, reader);
    expect(find.textContaining('本段没有原叶记录'), findsOneWidget);
    await tester.tap(find.byTooltip('切换本页出处'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('原卷二·第五叶正'));
    await tester.pumpAndSettle();
    expect(find.textContaining('仅标记了卷叶'), findsOneWidget);
  });

  testWidgets('重关联拒绝不同原件和越界页，不保存无效授权，正确原件才出图', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _Picker();
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    var digest = 'other';
    var count = 13;
    final calls = <String>[];
    final reader = await _open(
      tester,
      _scan(authorized: false),
      size: const Size(390, 696),
      channel: (call, bytes) async {
        calls.add(call.method);
        switch (call.method) {
          case 'scanOpen':
            expect(call.arguments, '/fixture.png');
            return {
              'digest': digest,
              'count': count,
              'bookmark': Uint8List.fromList([42]),
            };
          case 'scanPreview':
            expect(call.arguments, 3);
            return {'data': bytes};
          case 'scanClose':
            return null;
          default:
            fail(call.method);
        }
      },
    );
    await settleReader(tester, reader);
    expect(find.textContaining('未关联本机书影'), findsOneWidget);
    expect(calls, isEmpty);
    Future<void> pick() async {
      await tester.tap(find.text('重新关联本机书影'));
      await tester.pumpAndSettle();
    }

    await pick();
    expect(find.textContaining('原件不符'), findsOneWidget);
    expect(reader.scanBookmark(_digest), isNull);
    digest = _digest;
    count = 3;
    await pick();
    expect(find.byType(Image), findsNothing);
    expect(reader.scanBookmark(_digest), isNull);
    expect(calls, ['scanOpen', 'scanClose', 'scanOpen', 'scanClose']);
    count = 4;
    await pick();
    expect(reader.scanBookmark(_digest), [42]);
    expect(calls.last, 'scanClose');
    expect(find.byType(Image), findsOneWidget);
    await tester.tap(find.text('重排页'));
    await tester.pumpAndSettle();
    expect(_paper, findsOneWidget);
    await tester.tap(find.text('原书影'));
    await tester.pumpAndSettle();
    expect(calls.where((name) => name == 'scanPreview'), hasLength(1));
  }, skip: !Platform.isMacOS);

  testWidgets('原叶间的预留空背不借用后续段的书影，继续翻页才显示下一出处', (tester) async {
    final reader = await _open(
      tester,
      _scan(authorized: false),
      prepare: (reader) async {
        Future<void> start(int block, StartRule rule) => reader.setFlow(
          reader.page!,
          (start: (block: block, byte: 0), end: (block: block, byte: 3)),
          (start: rule, layer: ReadingLayer.auto, keepNext: false),
        );
        await start(1, StartRule.page);
        await start(2, StartRule.leaf);
        await reader.goTo(2);
      },
    );
    await settleReader(tester, reader);
    expect(reader.page!.glyphs, isEmpty);
    expect(find.textContaining('本页没有正文段落'), findsOneWidget);
    await tester.tap(find.text('书影'));
    await tester.pumpAndSettle();
    expect(find.text('本页没有正文出处。'), findsOneWidget);
    expect(find.byTooltip('标记原叶'), findsNothing);
    expect(find.text('书影第 13 页'), findsNothing);
    await tester.tap(find.byTooltip('下一正文页'));
    await settleReader(tester, reader);
    expect(find.text('书影第 13 页'), findsOneWidget);
    expect(find.text('歸人已過橋'), findsOneWidget);
  });

  testWidgets('快速点选另一出处时串行释放原件，迟到书影与授权不串页', (tester) async {
    final lateImage = Completer<void>();
    final calls = <String>[];
    final reader = await _open(
      tester,
      _scan(),
      channel: (call, bytes) async {
        calls.add(call.method);
        switch (call.method) {
          case 'scanResume':
            expect(call.arguments, [7]);
            return {
              'digest': _digest,
              'count': 13,
              'bookmark': Uint8List.fromList([42]),
            };
          case 'scanPreview':
            if (call.arguments == 3) await lateImage.future;
            return {'data': bytes};
          case 'scanClose':
            return null;
          default:
            fail(call.method);
        }
      },
    );
    await _select(tester, reader, 1);
    expect(find.text('书影第 10 页'), findsOneWidget);
    expect(calls, ['scanResume', 'scanPreview']);
    lateImage.complete();
    await tester.pumpAndSettle();
    expect(calls, [
      'scanResume',
      'scanPreview',
      'scanClose',
      'scanResume',
      'scanPreview',
      'scanClose',
    ]);
    expect(
      tester.widget<Image>(find.byType(Image)).semanticLabel,
      '原件书影第 10 页',
    );
    expect(reader.scanBookmark(_digest), [42]);
  }, skip: !Platform.isMacOS);
}
