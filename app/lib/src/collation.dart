import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show StringCharacters;

import 'book.dart';

enum Reading { left, right }

class Difference {
  Difference(this.a, this.endA, this.b, this.endB, {this.coarse = false});

  final int a, endA, b, endB;
  final bool coarse;
  Reading? choice;
  String note = '';

  String get label {
    if (a == endA) return '乙多 · 甲或脱';
    if (b == endB) return '甲多 · 乙或脱';
    return coarse ? '长段异文' : '异文';
  }
}

class _Text {
  _Text(Witness source) {
    for (final block in source.blocks) {
      starts.add(tokens.length);
      // A structural break is one token, distinct from literal "# " in prose.
      tokens.add(block.level == 0 ? '\n' : '\n${'#' * block.level} ');
      for (final cluster in block.text.characters) {
        if (tokens.length >= 1000000) {
          throw const MoyeError('collation_limit', '每本最多 100 万字素（含段界），请分卷对勘。');
        }
        tokens.add(cluster);
      }
    }
  }

  final tokens = <String>[];
  final starts = <int>[];

  int paragraph(int offset) {
    var low = 0;
    var high = starts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (starts[mid] <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  String show(int start, int end) => tokens
      .getRange(math.max(start, 0), math.min(end, tokens.length))
      .join()
      .replaceAll('\n', '〈段〉');
}

typedef Passage = ({int paragraph, String before, String change, String after});
typedef Revision = ({Manuscript draft, String notes});

class Collation {
  Collation._(Witness base, Witness other)
    : title = base.title,
      author = base.author,
      otherTitle = other.title,
      skipped = (base.skipped, other.skipped),
      _left = _Text(base),
      _right = _Text(other) {
    differences = _Comparison(_left.tokens, _right.tokens).compare();
  }

  static Future<Collation> compare(Witness base, Witness other) =>
      Isolate.run(() => Collation._(base, other));

  final String title, author, otherTitle;
  final (int, int) skipped;
  final _Text _left, _right;
  late final List<Difference> differences;

  Passage passage(Difference d, Reading side, {bool abbreviate = false}) {
    final (text, start, end) = side == Reading.left
        ? (_left, d.a, d.endA)
        : (_right, d.b, d.endB);
    return (
      paragraph: text.paragraph(start),
      before: text.show(start - 12, start),
      change: abbreviate && end - start > 160
          ? '〔共 ${end - start} 字素〕'
          : text.show(start, end),
      after: text.show(end, end + 12),
    );
  }

  Iterable<String> _selected() sync* {
    var offset = 0;
    for (final d in differences) {
      if (d.choice == null) throw const MoyeError('pending', '还有未取舍的异文。');
      if (d.choice == Reading.right) {
        yield* _left.tokens.getRange(offset, d.a);
        yield* _right.tokens.getRange(d.b, d.endB);
        offset = d.endA;
      }
    }
    yield* _left.tokens.skip(offset);
  }

  Iterable<SourceBlock> _blocks() sync* {
    final text = StringBuffer();
    var level = 0;
    for (final token in _selected()) {
      if (token.startsWith('\n')) {
        if (text.isNotEmpty) yield (level: level, text: text.toString());
        text.clear();
        level = token.length > 1 ? token.length - 2 : 0;
      } else {
        text.write(token);
      }
    }
    if (text.isNotEmpty) yield (level: level, text: text.toString());
  }

  String _notes() {
    final out = StringBuffer('甲本《$title》；乙本《$otherTitle》。〈段〉表示分段。');
    for (final (i, d) in differences.indexed) {
      final a = passage(d, Reading.left);
      final b = passage(d, Reading.right);
      String quote(Passage p) => p.change.isEmpty ? '〔无〕' : '「${p.change}」';
      final decision = switch (d.choice) {
        Reading.left => '从甲',
        Reading.right => '从乙',
        null => '待定',
      };
      out.write(
        '\n${i + 1}．甲第${a.paragraph}段 ${a.before}${quote(a)}${a.after}；'
        '乙第${b.paragraph}段 ${quote(b)}。$decision。',
      );
      if (d.note.trim().isNotEmpty) out.write('按：${d.note.trim()}');
    }
    return out.toString();
  }

  Future<Revision> revise({required bool appendNotes}) =>
      Isolate.run(() => _revise(appendNotes));

  Revision _revise(bool appendNotes) {
    final notes = _notes();
    final body = _blocks().toList();
    if (!body.any((b) => b.text.trim().isNotEmpty)) {
      throw const MoyeError('empty', '所选异文使正文为空，请重新取舍。');
    }
    if (appendNotes) {
      body.add((level: 1, text: '校記'));
      for (final line in notes.split('\n')) {
        body.add((level: 0, text: line));
      }
    }
    return (
      draft: Manuscript.fromBlocks('$title（校订）', author, body),
      notes: notes,
    );
  }
}

class _Comparison {
  _Comparison(this.a, this.b);

  final List<String> a, b;
  final changes = <Difference>[];
  int remainingCells = 8000000;

  // Fixed, disjoint anchors in A; a sliding search in B tolerates insertions.
  // Check the entire anchor after hashing, including supplementary characters.
  static const _width = 8;
  int _hash(List<String> s, int i) => Object.hash(
    s[i],
    s[i + 1],
    s[i + 2],
    s[i + 3],
    s[i + 4],
    s[i + 5],
    s[i + 6],
    s[i + 7],
  );

  List<Difference> compare() {
    var x = 0, y = 0, endA = a.length, endB = b.length;
    while (x < endA && y < endB && a[x] == b[y]) {
      x++;
      y++;
    }
    while (x < endA && y < endB && a[endA - 1] == b[endB - 1]) {
      endA--;
      endB--;
    }
    if ((endA - x) * (endB - y) > 65536) {
      final positions = <int, List<int>>{};
      for (var i = endA - _width; i >= x; i -= _width) {
        (positions[_hash(a, i)] ??= []).add(i);
      }
      for (var j = y; j <= endB - _width; j++) {
        final candidates = positions[_hash(b, j)];
        if (candidates == null) continue;
        while (candidates.isNotEmpty && candidates.last < x) {
          candidates.removeLast();
        }
        if (candidates.isEmpty) continue;
        final i = candidates.last;
        var n = 0;
        while (n < _width && a[i + n] == b[j + n]) {
          n++;
        }
        if (n != _width) continue;
        _gap(x, i, y, j);
        x = i + _width;
        y = j + _width;
        j = y - 1;
      }
    }
    _gap(x, endA, y, endB);
    return changes;
  }

  void _record(int x, int endA, int y, int endB, {bool coarse = false}) {
    if (x == endA && y == endB) return;
    if (changes.length >= 10000) {
      throw const MoyeError('collation_limit', '异文超过 1 万处，请确认两本对应或分卷对勘。');
    }
    changes.add(Difference(x, endA, y, endB, coarse: coarse));
  }

  void _gap(int x, int endA, int y, int endB) {
    while (x < endA && y < endB && a[x] == b[y]) {
      x++;
      y++;
    }
    while (x < endA && y < endB && a[endA - 1] == b[endB - 1]) {
      endA--;
      endB--;
    }
    if (x == endA || y == endB) return _record(x, endA, y, endB);
    final m = endA - x, n = endB - y;
    final stride = n + 1;
    final cells = (m + 1) * stride;
    if (cells > 65536 || cells > remainingCells) {
      return _record(x, endA, y, endB, coarse: true);
    }
    remainingCells -= cells;
    final lcs = Uint16List(cells);
    for (var i = m - 1; i >= 0; i--) {
      for (var j = n - 1; j >= 0; j--) {
        final at = i * stride + j;
        lcs[at] = a[x + i] == b[y + j]
            ? 1 + lcs[at + stride + 1]
            : math.max(lcs[at + stride], lcs[at + 1]);
      }
    }
    var i = 0, j = 0, left = x, right = y;
    while (i < m && j < n) {
      final at = i * stride + j;
      if (a[x + i] == b[y + j]) {
        _record(left, x + i, right, y + j);
        i++;
        j++;
        left = x + i;
        right = y + j;
      } else if (lcs[at + stride] >= lcs[at + 1]) {
        i++;
      } else {
        j++;
      }
    }
    _record(left, endA, right, endB);
  }
}
