import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/engine.dart';
import 'package:moye/src/files.dart';
import 'package:moye/src/fonts.dart';

import 'native.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Engine engine;
  setUp(() async => engine = await startNativeEngine());
  tearDown(() => engine.shutdown());

  test('按整页读取，使用 UTF-8 锚点重排，关闭后句柄失效', () async {
    final draft = Manuscript(
      title: '测试',
      text: '# 卷首\n${'甲𠀀乙，' * 240}\n## 卷末\n尾',
    );
    const options = LayoutOptions(vermilion: false);
    final book = await engine.open(draft, options);
    final id = book.session;
    expect(book.outline.last.block, 2);
    expect(book.progress.total, isNull);
    final result = await engine.page(id, 1);
    expect(result.progress.ready, 2);
    expect(result.progress.total, isNull);
    final glyph = result.page!.glyphs.firstWhere((g) => g.text == '𠀀');
    expect(glyph.endByte - glyph.source.byte, 4);
    await engine.configure(id, options.copyWith(columns: 4, vermilion: true));
    final index = await engine.locate(id, glyph.source);
    final next = (await engine.page(id, index)).page!;
    expect(next.glyphs.map((g) => g.source), contains(glyph.source));
    expect(next.glyphs.any((g) => g.vermilion), isTrue);
    final last = await engine.locate(id, (
      block: book.outline.last.block,
      byte: 0,
    ));
    expect(last, greaterThan(index));
    final pastEnd = await engine.page(id, last + 2);
    expect(pastEnd.page, isNull);
    expect(pastEnd.progress.total, isNotNull);
    await engine.close(id);
    await expectLater(
      engine.progress(id),
      throwsA(
        isA<MoyeError>().having((e) => e.code, 'code', 'unknown_session'),
      ),
    );
  });

  test('顺序执行并发请求，参数错误不会污染当前排版', () async {
    final book = await engine.open(
      const Manuscript(title: '试', text: '甲乙丙'),
      const LayoutOptions(),
    );
    final bad = engine.configure(
      book.session,
      const LayoutOptions(columns: 17),
    );
    final page = engine.page(book.session, 0);
    await expectLater(
      bad,
      throwsA(
        isA<MoyeError>().having((e) => e.code, 'code', 'invalid_options'),
      ),
    );
    expect((await page).page!.sourceText, '甲乙丙');
    await engine.shutdown();
    await expectLater(engine.page(book.session, 0), throwsA(isA<MoyeError>()));
  });

  test('标题与题注中的同一标点按引擎区分刻本和朱色', () async {
    final book = await engine.open(
      const Manuscript(title: '小記', text: '## 江—南【舟—雨、夜】\n山—水，3.14'),
      const LayoutOptions(vermilion: true, smart: false),
    );
    final page = (await engine.page(book.session, 0)).page!;
    final dashes = page.glyphs.where((g) => g.text == '—');
    expect(dashes.map((g) => (g.kind, g.wood, g.vermilion)), [
      ('heading', false, false),
      ('heading', true, false),
      ('paragraph', true, false),
    ]);
    final stop = page.glyphs.singleWhere((g) => g.text == '、');
    expect(stop.wood && stop.vermilion, isTrue);
    final decimal = page.glyphs.singleWhere((g) => g.text == '.');
    expect(decimal.wood || decimal.vermilion, isFalse);
  });

  test('无章节 TXT 保留真实导入警告，输出路径避让同名文件', () async {
    final folder = await Directory.systemTemp.createTemp('moye-test-');
    addTearDown(() => folder.delete(recursive: true));
    final source = File.fromUri(folder.uri.resolve('原稿.txt'));
    await source.writeAsString('山川如畫。\r\n\r\n雙燕繞青巖。');
    final book = await engine.openFile(
      source.path,
      const LayoutOptions(traditional: false),
    );
    expect(book.title, '原稿');
    expect(book.warnings.single, contains('未识别到章节'));
    expect(book.outline, isEmpty);
    final invalid = File.fromUri(folder.uri.resolve('损坏.txt'));
    await invalid.writeAsBytes([0xff, 0xff]);
    await expectLater(
      engine.openFile(invalid.path, const LayoutOptions()),
      throwsA(isA<MoyeError>().having((e) => e.code, 'code', 'import_failed')),
    );
    final page = (await engine.page(book.session, 0)).page!;
    expect(page.sourceText, '山川如畫。\n雙燕繞青巖。');
    final path = await newOutputPath(folder, '../原稿', BookFormat.pdf);
    await File(path).writeAsString('旧文件');
    final second = await newOutputPath(folder, '../原稿', BookFormat.pdf);
    expect(File(second).parent.path, folder.path);
    expect(second, isNot(path));
    expect(await File(path).readAsString(), '旧文件');
    expect(await source.readAsString(), '山川如畫。\r\n\r\n雙燕繞青巖。');
  });

  test('带章节 TXT 在原会话删栏后导出 PDF、EPUB 和 HTML，回读正文且拒绝覆盖', () async {
    final folder = await Directory.systemTemp.createTemp('moye-test-');
    addTearDown(() => folder.delete(recursive: true));
    final source = File.fromUri(folder.uri.resolve('江南.txt'));
    const original = '# 春夜\n春雨過江南【舊注】。\n花香入客衫。';
    await source.writeAsString(original);
    const options = LayoutOptions(vermilion: true, traditional: false);
    final book = await engine.openFile(source.path, options);
    expect(book.title, '江南');
    expect(book.warnings, isEmpty);
    expect(book.outline.single, (
      block: 0,
      byte: 0,
      level: 1,
      title: '春夜',
      bookmarkOnly: false,
    ));
    final before = (await engine.page(book.session, 0)).page!;
    expect(before.sourceText, '春夜\n春雨過江南【舊注】。\n花香入客衫。');
    final column = before.glyphs.firstWhere((g) => g.source.block == 1).column;
    final edited = await engine.remove(book.session, 0, column: column);
    expect(edited.session, book.session);
    expect(edited.canUndo, isTrue);
    final preview = (await engine.page(book.session, 0)).page!;
    expect(preview.sourceText, '春夜\n花香入客衫。');
    final fonts = await BookFonts.load();
    await fonts.writeTo(folder);
    for (final format in BookFormat.values) {
      final path = await newOutputPath(folder, book.title, format);
      final file = File(path);
      Future<ExportResult> export() => engine.export(
        book.session,
        format,
        path,
        folder.path,
        book: const BookOptions(),
      );
      final result = await export();
      expect(result.path, path);
      expect(result.pages, 3);
      expect(result.bodyPages, 1);
      final bytes = await file.readAsBytes();
      if (format == BookFormat.html) {
        final html = await file.readAsString();
        expect(html.toLowerCase(), contains('<html'));
        expect(html, contains('<script'));
      } else {
        expect(
          bytes.take(4),
          format == BookFormat.pdf ? '%PDF'.codeUnits : [80, 75, 3, 4],
        );
      }
      if (format == BookFormat.epub) {
        final reopened = await engine.openFile(path, options);
        expect(reopened.outline, edited.outline);
        final page = (await engine.page(reopened.session, 0)).page!;
        expect(page.sourceText, preview.sourceText);
        await engine.close(reopened.session);
      }
      await expectLater(
        export(),
        throwsA(
          isA<MoyeError>().having((e) => e.code, 'code', 'already_exists'),
        ),
      );
      expect(await file.readAsBytes(), bytes);
    }
    await engine.undo(book.session);
    expect(
      (await engine.page(book.session, 0)).page!.sourceText,
      before.sourceText,
    );
    expect(await source.readAsString(), original);
  });
}
