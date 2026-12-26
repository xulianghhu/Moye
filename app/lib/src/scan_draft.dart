import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/widgets.dart' show StringCharacters;

import 'book.dart';
import 'preferences.dart';

Rect scanBox(Object? value) {
  if (value case [final num x, final num y, final num w, final num h]
      when x >= 0 &&
          y >= 0 &&
          w > 0 &&
          h > 0 &&
          x + w <= 1.000001 &&
          y + h <= 1.000001) {
    return Rect.fromLTWH(
      x.toDouble(),
      y.toDouble(),
      w.toDouble(),
      h.toDouble(),
    );
  }
  throw const FormatException('原图区域坐标无效。');
}

List<double> boxData(Rect box) => [box.left, box.top, box.width, box.height];

enum ZoneKind {
  body('正文'),
  gloss('双行夹注'),
  rail('版心'),
  figure('插图');

  const ZoneKind(this.label);
  final String label;
  bool get excluded => this == rail || this == figure;

  static ZoneKind read(Object? value) =>
      ZoneKind.values.where((kind) => kind.name == value).firstOrNull ??
      (throw const FormatException('未知书影分区。'));
}

class ScanZone {
  ScanZone(this.id, this.box, this.kind, {this.parentId, this.split = .5});
  final int id;
  Rect box;
  ZoneKind kind;
  int? parentId;
  double split;
  ScanZone copy() => ScanZone(id, box, kind, parentId: parentId, split: split);
  Json toJson() => {
    'id': id,
    'box': boxData(box),
    'kind': kind.name,
    'parentId': parentId,
    'split': split,
  };
  factory ScanZone.read(Object? data) {
    if (data
        case {
          'id': final int id,
          'box': final Object box,
          'kind': final String kind,
          'parentId': final int? parent,
          'split': final num split,
        }
        when id >= 0 && split >= .25 && split <= .75) {
      return ScanZone(
        id,
        scanBox(box),
        ZoneKind.read(kind),
        parentId: parent,
        split: split.toDouble(),
      );
    }
    throw const FormatException('校稿分区信息损坏。');
  }
  List<Rect> get lanes {
    if (kind.excluded) return [];
    if (kind == ZoneKind.body) return [box];
    final x = box.left + split * box.width;
    return [
      Rect.fromLTRB(x, box.top, box.right, box.bottom),
      Rect.fromLTRB(box.left, box.top, x, box.bottom),
    ];
  }
}

class ScanColumn {
  ScanColumn({
    required this.id,
    required this.box,
    required this.original,
    required this.cells,
    required this.start,
    required this.end,
    this.confidence,
    this.checked = false,
    this.linked = true,
    this.kind = ZoneKind.body,
    this.parentId,
  });
  final int id;
  final Rect box;
  final String original;
  final int cells;
  final ZoneKind kind;
  final int? parentId;
  final double? confidence;
  int start;
  int end;
  bool checked;
  bool linked;

  bool get suspect =>
      !checked &&
      (!linked ||
          original.isEmpty ||
          original.characters.length != cells ||
          confidence == null ||
          confidence! < .85);
  String get evidence {
    if (!linked) return '跨栏改写，位置待重核';
    if (original.isEmpty) return '此栏未读出';
    if (original.characters.length != cells) {
      return '检测 $cells 格 · 识出 ${original.characters.length} 字';
    }
    if (confidence == null) return '无置信度';
    return '识别片段最低置信度 ${(confidence! * 100).round()}%';
  }

  Json toJson() => {
    'id': id,
    'box': boxData(box),
    'text': original,
    'cells': cells,
    'confidence': confidence,
    'start': start,
    'end': end,
    'checked': checked,
    'linked': linked,
    'kind': kind.name,
    'parentId': parentId,
  };

  factory ScanColumn.read(Object? data, {int? id, int? offset}) {
    if (data
        case {
          'text': final String text,
          'cells': final int cells,
          'box': final Object box,
        }
        when cells >= 0) {
      final confidence = data['confidence'];
      final key = id ?? data['id'];
      final start = offset ?? data['start'];
      final end = offset == null ? data['end'] : offset + text.length;
      final checked = data['checked'] ?? false;
      final linked = data['linked'] ?? true;
      final parent = data['parentId'];
      if (key is int &&
          key >= 0 &&
          start is int &&
          start >= 0 &&
          end is int &&
          end >= start &&
          checked is bool &&
          linked is bool &&
          (parent == null || parent is int) &&
          (confidence == null ||
              confidence is num && confidence >= 0 && confidence <= 1)) {
        return ScanColumn(
          id: key,
          box: scanBox(box),
          original: text,
          cells: cells,
          start: start,
          end: end,
          confidence: (confidence as num?)?.toDouble(),
          checked: checked,
          linked: linked,
          kind: ZoneKind.read(data['kind'] ?? 'body'),
          parentId: parent as int?,
        );
      }
    }
    throw const FormatException('识别栏信息不完整。');
  }
}

class ScanPage {
  ScanPage(this.index);
  final int index;
  String text = '';
  String? error;
  final columns = <ScanColumn>[];
  int get unread => columns.where((c) => c.original.isEmpty).length;
  bool reviewed = false;
  bool omitted = false;
  List<ScanZone>? regions;
  ScanPage? previous;

  List<ScanZone> get plan =>
      regions?.map((z) => z.copy()).toList() ??
      [
        for (final column in columns)
          ScanZone(
            column.id,
            column.box,
            column.kind,
            parentId: column.parentId,
          ),
      ];

  void recognize(List<Object?> data) {
    final result = <ScanColumn>[];
    final buffer = StringBuffer();
    for (final line in data) {
      if (result.isNotEmpty) buffer.writeln();
      final column = ScanColumn.read(
        line,
        id: result.length,
        offset: buffer.length,
      );
      buffer.write(column.original);
      result.add(column);
    }
    if (buffer.toString().trim().isEmpty) {
      throw const FormatException('没有读到文字，请对照原页手录。');
    }
    text = buffer.toString();
    columns
      ..clear()
      ..addAll(result);
  }

  ScanColumn? at(int offset) {
    if (offset < 0) return null;
    return columns
            .where((c) => c.linked && c.start <= offset && c.end > offset)
            .firstOrNull ??
        columns.where((c) => c.linked && c.end == offset).firstOrNull;
  }

  // A generic text diff can pick the wrong anchor when adjacent columns
  // repeat the same text. A confirmed reading has an exact owner and range.
  void replaceReading(ScanColumn column, String expected, String replacement) {
    final index = columns.indexOf(column);
    if (reviewed ||
        regions != null ||
        index < 0 ||
        !column.linked ||
        columns.take(index).any((c) => c.linked && c.end > column.start) ||
        columns.skip(index + 1).any((c) => c.linked && c.start < column.end) ||
        text.substring(column.start, column.end) != expected) {
      throw const FormatException('校稿已变动，未替换原栏。');
    }
    final delta = replacement.length - expected.length;
    text = text.replaceRange(column.start, column.end, replacement);
    column
      ..end += delta
      ..checked = false;
    for (final next in columns.skip(index + 1)) {
      if (next.linked) {
        next.start += delta;
        next.end += delta;
      }
    }
  }

  // Anchor ranges to the edit, not line numbers: adding a paragraph break or
  // merging two lines must not move the next column onto the wrong image.
  void edit(String next, {ScanColumn? active}) {
    if (next == text) return;
    var start = 0;
    while (start < text.length &&
        start < next.length &&
        text.codeUnitAt(start) == next.codeUnitAt(start)) {
      start++;
    }
    var oldEnd = text.length, newEnd = next.length;
    while (oldEnd > start &&
        newEnd > start &&
        text.codeUnitAt(oldEnd - 1) == next.codeUnitAt(newEnd - 1)) {
      oldEnd--;
      newEnd--;
    }
    final delta = next.length - text.length;
    final owner =
        active != null &&
            active.linked &&
            active.start <= start &&
            active.end >= oldEnd
        ? active
        : columns
              .where((c) => c.linked && c.start <= start && c.end >= oldEnd)
              .firstOrNull;
    for (final column in columns) {
      if (!column.linked) continue;
      if (column == owner) {
        column.end += delta;
        column.checked = false;
      } else if (column.end <= start && column.start < start) {
        continue;
      } else if (column.start >= oldEnd) {
        column.start += delta;
        column.end += delta;
      } else {
        column
          ..linked = false
          ..start = 0
          ..end = 0
          ..checked = false;
      }
    }
    text = next;
  }

  Json toJson() => {
    'index': index,
    'text': text,
    'error': error,
    'columns': columns,
    'unread': unread,
    'reviewed': reviewed,
    'omitted': omitted,
    'regions': regions,
    if (previous != null) 'previous': previous,
  };

  factory ScanPage.read(Object? data, int index, {bool backup = false}) {
    if (data
        case {
          'index': final int i,
          'text': final String text,
          'error': final String? error,
          'columns': final Object columns,
          'unread': final int unread,
          'reviewed': final bool reviewed,
          'omitted': final bool omitted,
        }
        when i == index &&
            (!omitted || reviewed) &&
            (columns is List && columns.length >= unread ||
                columns is int && columns >= unread) &&
            unread >= 0) {
      final page = ScanPage(i)
        ..text = text
        ..error = error
        ..reviewed = reviewed
        ..omitted = omitted;
      if (data['regions'] case final List list) {
        page.regions = list.map(ScanZone.read).toList();
        if (page.regions!.map((z) => z.id).toSet().length != list.length) {
          throw const FormatException('分区编号重复。');
        }
      }
      if (!backup && data['previous'] != null) {
        page.previous = ScanPage.read(data['previous'], index, backup: true);
      }
      // Earlier drafts stored only a count. Keep their corrected text without
      // inferring image coordinates from the number of paragraphs.
      if (columns is! List) return page;
      final ids = <int>{};
      for (final item in columns) {
        final column = ScanColumn.read(item);
        if (!ids.add(column.id) || column.end > text.length) {
          throw const FormatException('校稿栏位置无效。');
        }
        page.columns.add(column);
      }
      return page;
    }
    throw FormatException('第 ${index + 1} 页存档损坏，未覆盖校稿。');
  }
}

class ScanPlan {
  ScanPlan(this.zones);
  final List<ScanZone> zones;
  List<ScanZone> get bodies =>
      zones.where((z) => z.kind == ZoneKind.body).toList();
  List<ScanZone> get readingOrder => [
    for (final body in bodies) ...[
      body,
      ...zones.where((z) => z.kind == ZoneKind.gloss && z.parentId == body.id),
    ],
  ];
  List<Rect> get lanes => readingOrder.expand((zone) => zone.lanes).toList();
  List<bool> get gloss => [
    for (final zone in readingOrder)
      if (zone.kind == ZoneKind.gloss) ...[true, true] else false,
  ];
  List<Rect> get masks => zones
      .where((zone) => zone.kind.excluded)
      .map((zone) => zone.box)
      .toList();
  void validate() {
    if (bodies.isEmpty) throw const FormatException('请至少保留一个正文栏。');
    final marked = zones.where((zone) => !zone.kind.excluded).toList();
    for (final (i, a) in marked.indexed) {
      for (final b in marked.skip(i + 1)) {
        final overlap = a.box.intersect(b.box);
        if (!overlap.isEmpty &&
            overlap.width * overlap.height >
                .1 *
                    math.min(
                      a.box.width * a.box.height,
                      b.box.width * b.box.height,
                    )) {
          throw const FormatException('正文和夹注框重叠，请重画或移除重复栏。');
        }
      }
    }
    for (final z in zones) {
      if (z.kind == ZoneKind.gloss && !bodies.any((b) => b.id == z.parentId)) {
        throw const FormatException('请为每组双行夹注选择归属正文栏。');
      }
    }
    if (lanes.length > 128 ||
        masks.length > 128 ||
        lanes.any((r) => r.width > .4)) {
      throw const FormatException('最多 128 栏和 128 个排除区，请逐栏框选正文。');
    }
  }

  ScanPage compose(int index, List<Object?> raw) {
    validate();
    final order = readingOrder;
    if (raw.length != lanes.length) {
      throw const FormatException('分栏识别不完整，请重新框选。');
    }
    final page = ScanPage(index)..regions = zones.map((z) => z.copy()).toList();
    final text = StringBuffer();
    var i = 0;
    for (final zone in order) {
      final note = zone.kind == ZoneKind.gloss;
      if (note) {
        text.write('【');
      } else if (i != 0) {
        text.writeln();
      }
      for (final (side, box) in zone.lanes.indexed) {
        final line = raw[i++];
        if (line is! Map) throw const FormatException('分区没有返回识别结果。');
        final column = ScanColumn.read(
          {
            'text': line['text'],
            'box': boxData(box),
            'cells': line['cells'],
            'confidence': line['confidence'],
            'kind': zone.kind.name,
            'parentId': zone.parentId,
          },
          id: side == 0 ? zone.id : 0x10000000 + zone.id,
          offset: text.length,
        );
        page.columns.add(column);
        text.write(column.original);
      }
      if (note) text.write('】');
    }
    page.text = text.toString();
    if (page.columns.every((c) => c.original.isEmpty)) {
      throw const FormatException('分区未读出文字，原校稿未改动。');
    }
    return page;
  }
}

class ScanManuscript extends Manuscript {
  ScanManuscript._(
    String title,
    String text,
    List<({int start, int end})> ranges,
    List<({int start, int end})> pageRanges,
    List<int> indices,
    this.digest,
    this.bookmark,
  ) : super(title: title, text: text) {
    suspectColumns = sourceSpans(ranges);
    sourceSpans(
      pageRanges,
      onBlock: (index, block) {
        origins.add({'block': block, 'scan': indices[index], 'digest': digest});
      },
    );
  }
  late final List<SourceSpan> suspectColumns;
  final List<Json> origins = [];
  final String? digest;
  final Uint8List? bookmark;

  factory ScanManuscript(
    String title,
    List<ScanPage> pages, {
    String? digest,
    Uint8List? bookmark,
  }) {
    final text = StringBuffer();
    final ranges = <({int start, int end})>[];
    final pageRanges = <({int start, int end})>[];
    final indices = <int>[];
    for (final page in pages.where((page) => !page.omitted)) {
      if (text.isNotEmpty) text.writeln();
      final offset = text.length;
      text.write(page.text);
      pageRanges.add((start: offset, end: text.length));
      indices.add(page.index);
      for (final column in page.columns) {
        if (column.linked && column.suspect && column.start < column.end) {
          ranges.add((start: offset + column.start, end: offset + column.end));
        }
      }
    }
    return ScanManuscript._(
      title.trim().isEmpty ? '未题名' : title.trim(),
      text.toString(),
      ranges,
      pageRanges,
      indices,
      digest,
      bookmark,
    );
  }
}

class ScanDraft {
  ScanDraft({
    required this.dir,
    required this.name,
    required this.digest,
    required this.count,
    required this.selection,
    required this.settings,
    required this.title,
    this.bookmark,
    this.current = 0,
    this.processed = 0,
  });
  final Directory dir;
  final String name;
  final String digest;
  final int count;
  final PageRanges selection;
  final Preferences settings;
  String title;
  Uint8List? bookmark;
  int current;
  int processed;

  static Future<Directory> library() async => Directory.fromUri(
    (await Preferences.location()).parent.uri.resolve('scans/'),
  );

  static Future<List<Directory>> list(Directory library) async {
    if (!await library.exists()) return [];
    final result = <Directory>[];
    await for (final entry in library.list(followLinks: false)) {
      if (entry is Directory &&
          entry.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .last
              .startsWith('draft-')) {
        result.add(entry);
      }
    }
    return result..sort((a, b) => b.path.compareTo(a.path));
  }

  static File _manifest(Directory dir) =>
      File.fromUri(dir.uri.resolve('book.json'));
  File _page(int index) => File.fromUri(dir.uri.resolve('$index.json'));

  static Future<ScanDraft> read(Directory dir) async {
    final data = jsonDecode(await _manifest(dir).readAsString());
    if (data
        case {
          'version': 1,
          'name': final String name,
          'digest': final String digest,
          'count': final int count,
          'selection': final String selection,
          'current': final int current,
          'processed': final int processed,
          'settings': final Json settings,
          'title': final String title,
          'bookmark': final String? bookmark,
        }
        when count > 0 &&
            count <= 50000 &&
            current >= 0 &&
            processed >= 0 &&
            (processed == 0 ? current == 0 : current < processed) &&
            digest.isNotEmpty) {
      final ranges = PageRanges.parse(selection, total: count);
      if (processed <= ranges.count) {
        return ScanDraft(
          dir: dir,
          name: name,
          digest: digest,
          count: count,
          selection: ranges,
          settings: Preferences.fromJson(settings),
          title: title,
          bookmark: bookmark == null ? null : base64Decode(bookmark),
          current: current,
          processed: processed,
        );
      }
    }
    throw const FormatException('书稿存档损坏或版本不兼容。');
  }

  Future<List<ScanPage>> loadPages() => Isolate.run(() {
    final pages = <ScanPage>[];
    for (final range in selection.ranges) {
      for (var i = range.start; i <= range.end; i++) {
        pages.add(
          pages.length < processed
              ? ScanPage.read(jsonDecode(_page(i).readAsStringSync()), i)
              : ScanPage(i),
        );
      }
    }
    return pages;
  });

  // Commit dirty pages before advancing the manifest. A partially written
  // recognition batch can resume at the last committed physical page.
  Future<void> save(Iterable<ScanPage> dirty) async {
    final manifest = jsonEncode({
      'version': 1,
      'name': name,
      'digest': digest,
      'count': count,
      'selection': selection.label,
      'current': current,
      'processed': processed,
      'settings': settings.toJson(),
      'title': title,
      'bookmark': bookmark == null ? null : base64Encode(bookmark!),
    });
    final changes = {for (final page in dirty) page.index: jsonEncode(page)};
    for (final page in changes.entries) {
      await writeSetting(_page(page.key), utf8.encode(page.value));
    }
    await writeSetting(_manifest(dir), utf8.encode(manifest));
  }
}
