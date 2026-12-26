import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/collation.dart';
import 'package:moye/src/reader.dart';

import 'native.dart';

Witness witness(String text) => (
  title: '山記',
  author: '某甲',
  skipped: 0,
  blocks: [for (final line in text.split('\n')) (level: 0, text: line)],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('取舍异文、衍脱与按语，不拆扩展字和变体序列，保留字面井号', () async {
    final result = await Collation.compare(
      witness('# 非标题\n山𠀀\u{e0100}水，舟過石橋。夜深歸。'),
      witness('# 非标题\n山𠀀水，舟初過石橋。夜歸。'),
    );
    final edits = result.differences;
    expect(edits.map((d) => result.passage(d, Reading.left).change), [
      '𠀀\u{e0100}',
      '',
      '深',
    ]);
    expect(edits.map((d) => result.passage(d, Reading.right).change), [
      '𠀀',
      '初',
      '',
    ]);
    await expectLater(
      result.revise(appendNotes: false),
      throwsA(isA<MoyeError>()),
    );
    edits.first.choice = Reading.left;
    edits[1]
      ..choice = Reading.right
      ..note = '乙有初字';
    edits.last.choice = Reading.right;
    final copy = await result.revise(appendNotes: true);
    expect(
      copy.draft.text,
      startsWith('# 非标题\n山𠀀\u{e0100}水，舟初過石橋。夜歸。\n# 校記\n'),
    );
    expect(copy.notes, contains('按：乙有初字'));
    final blocks = copy.draft.toJson()['blocks'] as List;
    expect(blocks.first, {'text': '# 非标题'});
    expect(blocks[2], {'text': '校記', 'kind': 'heading', 'level': 1});
  });

  test('单向全取乙还原跨段增删和标题，长书只做有界细比，大段不伪造字级对齐', () async {
    final middle = '溪邊小徑通山寺，門外松風起。' * 10000;
    final a = witness('甲$middle橋\n月出');
    final b = witness('乙$middle雨\n橋頭\n月出');
    final book = await Collation.compare(a, b);
    expect(book.differences.length, greaterThanOrEqualTo(2));
    for (final d in book.differences) {
      d.choice = Reading.right;
    }
    final revision = await book.revise(appendNotes: false);
    expect(revision.draft.text, b.blocks.map((b) => b.text).join('\n'));
    expect((await Collation.compare(a, a)).differences, isEmpty);
    final coarse = await Collation.compare(
      witness('山' * 100000),
      witness('水' * 100000),
    );
    expect(coarse.differences.single.coarse, isTrue);
    await expectLater(
      Collation.compare(witness('甲' * 1000000), a),
      throwsA(isA<MoyeError>()),
    );
  });

  test('两份本地原稿按当前删改和原字对勘，保版稿不可作乙本，原文件不回写', () async {
    final root = await Directory.systemTemp.createTemp('moye-collation-');
    addTearDown(() => root.delete(recursive: true));
    const base = '# 开卷\n山色青。\n# 次卷\n万里云。';
    const other = '# 次卷\n万里風。';
    final a = await File.fromUri(root.uri.resolve('甲本.txt'))
        .writeAsString(base);
    final b = await File.fromUri(root.uri.resolve('乙本.txt'))
        .writeAsString(other);
    final fixed = await writeTestEdition(
      File.fromUri(root.uri.resolve('丙本.pdf')),
    );
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    await reader.openPaths([a.path, b.path, fixed.path]);
    await reader.configure(
      reader.options.copyWith(traditional: true, columns: 1),
    );
    await reader.view(BookPart.body);
    await reader.remove(null);
    expect(reader.failed, isFalse, reason: reader.message);
    final left = await reader.witness(reader.queue.first);
    expect(left.blocks.first.text, isNot('开卷'));
    expect(left.blocks.last.text, '万里云。');
    final right = await reader.witness(reader.queue[1]);
    expect(reader.queue[1].book, isNull);
    expect(right.blocks.first.level, 1);
    final result = await Collation.compare(left, right);
    for (final d in result.differences) {
      d.choice = Reading.right;
    }
    final copy = await result.revise(appendNotes: false);
    expect(copy.draft.text, other);
    await expectLater(
      reader.witness(reader.queue[2]),
      throwsA(
        isA<MoyeError>().having((e) => e.code, 'code', 'read_only_edition'),
      ),
    );
    expect(await a.readAsString(), base);
    expect(await b.readAsString(), other);
  });
}
