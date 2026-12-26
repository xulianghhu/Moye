import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui show Image;
import 'dart:ui' show Rect;

import 'typeface.dart';

export 'typeface.dart';
part 'annotations.dart';

typedef Json = Map<String, Object?>;
typedef Source = ({int block, int byte});
typedef SourceSpan = ({Source start, Source end});
typedef UndoCorrection = ({
  SourceSpan range,
  String? original,
  bool flow,
  bool annotation,
});
typedef ReadingStatus = ({bool canonOnly, Set<int> hiddenBlocks});
typedef FlowChoice = ({StartRule start, ReadingLayer layer, bool keepNext});
typedef FlowSelection = ({FlowChoice choice, bool heading});
typedef BodyColumn = ({int index, int column});
typedef PageRange = ({int start, int end});
typedef Chapter = ({
  int block,
  int byte,
  int level,
  String title,
  bool bookmarkOnly,
});
typedef Progress = ({int ready, int? total});
typedef RetainedLocation = ({int index, Source source, Progress progress});
typedef BookMetadata = ({String title, String author, List<String> warnings});
typedef Configuration = ({
  Progress progress,
  List<Chapter>? outline,
  BookMetadata? metadata,
});
typedef PageResult = ({BookPage? page, Progress progress});
typedef SamplePages = ({
  List<SamplePage> samples,
  int checkedPages,
  Progress progress,
});
typedef ExportResult = ({
  String path,
  int pages,
  int bodyPages,
  int? booklets,
  List<String> warnings,
});

enum PrintPaper { a4, a3 }

enum StartRule {
  auto('自动'),
  column('另起一栏'),
  lower('低两格'),
  page('另起一面'),
  leaf('另起一叶');

  const StartRule(this.label);
  final String label;
}

enum ReadingLayer {
  auto('自动分层'),
  canon('经文'),
  gloss('注文'),
  commentary('疏文');

  const ReadingLayer(this.label);
  final String label;
}

class PrintBinding {
  const PrintBinding({
    required this.paper,
    required this.colophon,
    this.maxLeaves,
  });

  final PrintPaper paper;
  final bool colophon;
  final int? maxLeaves;

  Json toJson() => {
    'paper': paper.name,
    'colophon': colophon,
    'max_leaves': ?maxLeaves,
  };
}

extension SourceOrder on Source {
  bool before(Source other) =>
      block < other.block || block == other.block && byte < other.byte;
}

extension ChapterPosition on Chapter {
  Source get source => (block: block, byte: byte);
}

enum BookPart {
  cover('封面'),
  contents('目录'),
  body('正文');

  const BookPart(this.label);
  final String label;
}

enum SampleKind {
  notes('注释样页'),
  gloss('夹注样页'),
  poetry('诗词样页');

  const SampleKind(this.label);
  final String label;
}

class SamplePage {
  SamplePage.fromJson(Json json)
    : kind = switch (json['kind']) {
        'notes' => SampleKind.notes,
        'gloss' => SampleKind.gloss,
        'poetry' => SampleKind.poetry,
        _ => throw const FormatException('无法识别的正文样页类别。'),
      },
      index = json['index'] as int,
      source = _source(json['source'] as Json);

  final SampleKind kind;
  final int index;
  final Source source;
}

sealed class PageTexture {
  String get label;
}

enum CoverScheme implements PageTexture {
  gold('玄金', 0x222529, 0xe7c285),
  pine('松墨', 0x13413c, 0xf6f1dc),
  indigo('靛青', 0x2a446b, 0xf7edd3),
  sandalwood('紫檀', 0x6c3141, 0xf8e3c5),
  celadon('青瓷', 0xa9cfc2, 0x14403c),
  paper('宣朱', 0xf6eddb, 0xb93424),
  cinnabar('朱砂', 0xc33e2c, 0xfcedca),
  cangqing('藏青绫', 0x1c3555, 0xfaefd7, textured: true),
  yuebai('月白锦', 0xb9d3d6, 0xfaefd7, textured: true),
  jiangyun('绛云锦', 0x962e3c, 0xfaefd7, textured: true),
  zhuye('竹叶青', 0x135347, 0xfaefd7, textured: true);

  const CoverScheme(
    this.label,
    this.swatch,
    this.slipColor, {
    this.textured = false,
  });
  @override
  final String label;
  final int swatch;
  final int slipColor;
  final bool textured;
}

enum BodyPaper implements PageTexture {
  none('无背景', 0xffffff),
  xuan('玉版宣', 0xf8f4e7),
  bamboo('竹纸', 0xf2e4c0),
  aged('旧藏本', 0xecd4ac),
  qingshan('青山笺', 0xe1e9ed),
  sajin('洒金笺', 0xfaf1d7),
  xuetao('薛涛笺', 0xf8dcd9),
  songhua('松花笺', 0xe6ebc5),
  suzhu('素楮纸', 0xf5ead5),
  yanqing('烟青笺', 0xe6eff2),
  bailuo('白罗笺', 0xfaf9f5),
  zhusu('竹素笺', 0xe9eddf);

  const BodyPaper(this.label, this.swatch);
  @override
  final String label;
  final int swatch;
}

typedef BookStyle = ({
  bool cover,
  CoverScheme scheme,
  int? rgb,
  BodyFace face,
  BodyPaper paper,
});
const BookStyle defaultStyle = (
  cover: true,
  scheme: CoverScheme.gold,
  rgb: null,
  face: BodyFace.kai,
  paper: BodyPaper.none,
);

extension BookStyleSettings on BookStyle {
  String get coverLabel => !cover
      ? '无封面'
      : rgb == null
      ? scheme.label
      : '自定义';

  BookStyle withCover(bool enabled) =>
      (cover: enabled, scheme: scheme, rgb: rgb, face: face, paper: paper);
  BookStyle withColor(CoverScheme next, {int? custom}) =>
      (cover: cover, scheme: next, rgb: custom, face: face, paper: paper);
  BookStyle withFace(BodyFace next) =>
      (cover: cover, scheme: scheme, rgb: rgb, face: next, paper: paper);
  BookStyle withPaper(BodyPaper next) =>
      (cover: cover, scheme: scheme, rgb: rgb, face: face, paper: next);
  BookStyle withBodyOf(BookStyle other) => (
    cover: cover,
    scheme: scheme,
    rgb: rgb,
    face: other.face,
    paper: other.paper,
  );

  Json toJson() => {
    'cover': cover,
    'scheme': scheme.name,
    'rgb': rgb,
    'face': face.name,
    if (paper != BodyPaper.none) 'paper': paper.name,
  };
}

class BookOptions {
  const BookOptions({
    this.style = defaultStyle,
    this.title,
    this.author,
    this.supplement = false,
  });

  final BookStyle style;
  final String? title;
  final String? author;
  final bool supplement;

  BookOptions withStyle(BookStyle next) => BookOptions(
    style: next,
    title: title,
    author: author,
    supplement: supplement,
  );

  Json toJson() => {
    ...style.toJson(),
    'title': title,
    'author': author,
    if (supplement) 'supplement': true,
  };
}

typedef Slip = ({String title, String author});
typedef BookLink = ({Rect rect, BookPart part, int index});
typedef EditionBookmark = ({int level, String title, int index});
typedef OriginalPage = ({int index, Uint8List png});
typedef NoteLink = ({
  Rect rect,
  SourceSpan source,
  Source target,
  bool definition,
});

Rect _rect(Json json) => Rect.fromLTWH(
  (json['x'] as num).toDouble(),
  (json['y'] as num).toDouble(),
  (json['width'] as num).toDouble(),
  (json['height'] as num).toDouble(),
);

Slip _slip(Json json) =>
    (title: json['title'] as String, author: json['author'] as String);

Source _source(Json json) =>
    (block: json['block'] as int, byte: json['byte'] as int);

class PendingLink {
  PendingLink.fromJson(Json json)
    : rect = _rect(json),
      target = _source(json['target'] as Json);

  final Rect rect;
  final Source target;
}

class Cover {
  Cover.fromJson(Json json)
    : slip = _slip(json),
      texture = json['texture'] == null
          ? null
          : CoverScheme.values.byName(json['texture'] as String),
      rect = _rect(json),
      stroke = (json['stroke_width'] as num).toDouble(),
      rgb = json['rgb'] as int,
      paper = json['paper'] as int,
      ink = json['ink'] as int;

  final Slip slip;
  final CoverScheme? texture;
  late final ui.Image textureImage;
  final Rect rect;
  final double stroke;
  final int rgb;
  final int paper;
  final int ink;
}

class Stamp {
  Stamp.fromJson(Json json)
    : rect = _rect(json),
      stroke = (json['stroke_width'] as num).toDouble(),
      glyphs = [
        for (final g in (json['glyphs'] as List).cast<Json>())
          Glyph.fromJson(g),
      ];

  final Rect rect;
  final double stroke;
  final List<Glyph> glyphs;
}

SourceSpan sourceSpan(Json source) {
  final block = source['block'] as int;
  return (
    start: (block: block, byte: source['start'] as int),
    end: (block: block, byte: source['end'] as int),
  );
}

NoteLink _note(Json json) => (
  rect: _rect(json),
  source: sourceSpan(json['source'] as Json),
  target: _source(json['target'] as Json),
  definition: json['definition'] as bool,
);

enum BookFormat {
  pdf('PDF', 'application/pdf'),
  epub('EPUB', 'application/epub+zip'),
  html('HTML', 'text/html');

  const BookFormat(this.label, this.mimeType);
  final String label;
  final String mimeType;

  String? unavailableReason(Edition? edition) => switch (this) {
    epub when edition?.canExportEpub == false => Edition.noEpub,
    html when edition?.canRender == false => Edition.noHtml,
    _ => null,
  };
}

enum ExportStage {
  preparing('准备版面'),
  cover('写封面'),
  contents('写目录'),
  body('写正文'),
  fonts('嵌入字体'),
  copy('复制原书'),
  rebind('调整封面'),
  verify('复核成书'),
  finishing('收尾'),
  publishing('保存成品');

  const ExportStage(this.label);
  final String label;
}

sealed class ExportUpdate {
  const ExportUpdate();
}

final class ExportProgress extends ExportUpdate {
  const ExportProgress(this.stage, this.pages, this.totalPages, this.stopping);

  final ExportStage stage;
  final int pages;
  final int? totalPages;
  final bool stopping;
}

final class ExportDone extends ExportUpdate {
  const ExportDone(this.output);

  final ExportResult output;
}

class MoyeError implements Exception {
  const MoyeError(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => message;
}

class ColumnRange {
  ColumnRange(BodyColumn a, BodyColumn b)
    : start = _before(a, b) ? a : b,
      end = _before(a, b) ? b : a;

  final BodyColumn start;
  final BodyColumn end;

  static bool _before(BodyColumn a, BodyColumn b) =>
      a.index < b.index || a.index == b.index && a.column < b.column;

  bool contains(BodyColumn point) =>
      !_before(point, start) && !_before(end, point);

  String get label {
    String position(BodyColumn p) => '第 ${p.index + 1} 页右起第 ${p.column + 1} 列';
    if (start == end) return position(start);
    return '${position(start)} 至 ${position(end)}';
  }
}

class PageRanges {
  PageRanges._(this.ranges);
  final List<PageRange> ranges;

  // Normalize without expanding large intervals into individual page numbers.
  factory PageRanges.parse(String input, {int? total}) {
    const invalid = FormatException('请输入正序页码或范围，例如 1,3,5-8');
    final pattern = RegExp(r'^([0-9]+)(?:\s*-\s*([0-9]+))?$');
    final parsed = <PageRange>[];
    for (final field in input.split(RegExp('[,，]'))) {
      final match = pattern.firstMatch(field.trim());
      if (match == null) throw invalid;
      final a = int.tryParse(match[1]!);
      final b = int.tryParse(match[2] ?? match[1]!);
      if (a == null || b == null || a <= 0 || b < a) throw invalid;
      if (b > 1000000) throw const FormatException('正文页码不能超过 1000000');
      if (total != null && b > total) {
        throw FormatException('正文共 $total 页，页码超出范围');
      }
      parsed.add((start: a - 1, end: b - 1));
    }
    parsed.sort((a, b) => a.start.compareTo(b.start));
    final merged = <PageRange>[];
    for (final span in parsed) {
      if (merged.isEmpty || span.start > merged.last.end + 1) {
        merged.add(span);
      } else if (span.end > merged.last.end) {
        merged.last = (start: merged.last.start, end: span.end);
      }
    }
    return PageRanges._(List.unmodifiable(merged));
  }

  int get count => ranges.fold(0, (n, r) => n + r.end - r.start + 1);
  String get label => ranges
      .map(
        (r) =>
            r.start == r.end ? '${r.start + 1}' : '${r.start + 1}-${r.end + 1}',
      )
      .join(', ');
}

enum Punctuation {
  original('原有样式', '原样'),
  vermilion('朱色句读', '朱点'),
  plain('白文无标点', '白文');

  const Punctuation(this.label, this.shortLabel);
  final String label;
  final String shortLabel;

  static final labels = Map<Punctuation, String>.unmodifiable({
    for (final p in values) p: p.label,
  });
  static final shortLabels = Map<Punctuation, String>.unmodifiable({
    for (final p in values) p: p.shortLabel,
  });
}

class LayoutOptions {
  const LayoutOptions({
    this.columns = 11,
    this.fontSize = 29.5,
    bool vermilion = true,
    Punctuation? punctuation,
    this.halfRail = true,
    this.smart = true,
    this.traditional = true,
    this.omitCopyright = true,
    this.topMargin = 65,
    this.bottomMargin = 65,
    this.gridRows = 0,
    this.blackMouth = false,
    this.sideDouble = false,
    this.singleFrame = false,
    this.hideFishtails = false,
    this.titleWave = false,
  }) : punctuation =
           punctuation ??
           (vermilion ? Punctuation.vermilion : Punctuation.original);

  final int columns;
  final double fontSize;
  final Punctuation punctuation;
  bool get vermilion => punctuation == Punctuation.vermilion;
  final bool halfRail;
  final bool smart;
  final bool traditional;
  final bool omitCopyright;
  final int topMargin;
  final int bottomMargin;
  final int gridRows;
  final bool blackMouth;
  final bool sideDouble;
  final bool singleFrame;
  final bool hideFishtails;
  final bool titleWave;

  LayoutOptions copyWith({
    int? columns,
    double? fontSize,
    bool? vermilion,
    Punctuation? punctuation,
    bool? halfRail,
    bool? smart,
    bool? traditional,
    bool? omitCopyright,
    int? topMargin,
    int? bottomMargin,
    int? gridRows,
    bool? blackMouth,
    bool? sideDouble,
    bool? singleFrame,
    bool? hideFishtails,
    bool? titleWave,
  }) => LayoutOptions(
    columns: columns ?? this.columns,
    fontSize: fontSize ?? this.fontSize,
    punctuation:
        punctuation ??
        (vermilion == null
            ? this.punctuation
            : vermilion
            ? Punctuation.vermilion
            : Punctuation.original),
    halfRail: halfRail ?? this.halfRail,
    smart: smart ?? this.smart,
    traditional: traditional ?? this.traditional,
    omitCopyright: omitCopyright ?? this.omitCopyright,
    topMargin: topMargin ?? this.topMargin,
    bottomMargin: bottomMargin ?? this.bottomMargin,
    gridRows: gridRows ?? this.gridRows,
    blackMouth: blackMouth ?? this.blackMouth,
    sideDouble: sideDouble ?? this.sideDouble,
    singleFrame: singleFrame ?? this.singleFrame,
    hideFishtails: hideFishtails ?? this.hideFishtails,
    titleWave: titleWave ?? this.titleWave,
  );

  Json toJson() => {
    'columns': columns,
    'font_size': fontSize,
    'punctuation': punctuation.name,
    'half_rail': halfRail,
    'smart': smart,
    'traditional': traditional,
    'omit_copyright': omitCopyright,
    'top_margin': topMargin,
    'bottom_margin': bottomMargin,
    'grid_rows': gridRows,
    'black_mouth': blackMouth,
    'side_double': sideDouble,
    'single_frame': singleFrame,
    'hide_fishtails': hideFishtails,
    'title_wave': titleWave,
  };
}

typedef SourceBlock = ({int level, String text});
typedef OpeningParagraph = ({
  int block,
  int openingBlock,
  String text,
  bool changed,
  bool before,
  bool after,
});
typedef Witness = ({
  String title,
  String author,
  List<SourceBlock> blocks,
  int skipped,
});

class Manuscript {
  const Manuscript({required this.title, this.author = '', required this.text})
    : _markers = null;
  Manuscript._edited(this.title, this.author, this.text, this._markers);

  factory Manuscript.fromEditor(Json editor) {
    final raw = Manuscript(
      title: editor['title'] as String,
      author: editor['author'] as String,
      text: editor['text'] as String,
    );
    final markers = List.filled(raw._lines.length, (prefix: 0, level: 0));
    for (final item in (editor['headings'] as List).cast<List>()) {
      markers[item[0] as int] = (prefix: item[2] as int, level: item[1] as int);
    }
    return Manuscript._edited(raw.title, raw.author, raw.text, markers);
  }

  factory Manuscript.fromBlocks(
    String title,
    String author,
    Iterable<SourceBlock> blocks,
  ) {
    final text = StringBuffer();
    final markers = <({int prefix, int level})>[];
    for (final block in blocks) {
      if (block.text.trim().isEmpty) continue;
      final prefix = block.level > 0 ? '${'#' * block.level} ' : '';
      if (text.isNotEmpty) text.writeln();
      text
        ..write(prefix)
        ..write(block.text);
      markers.add((prefix: prefix.length, level: block.level));
    }
    if (markers.isEmpty) throw const MoyeError('empty', '所选异文使正文为空，请重新取舍。');
    return Manuscript._edited(title, author, text.toString(), markers);
  }

  final String title;
  final String author;
  final String text;
  final List<({int prefix, int level})>? _markers;

  Iterable<({int start, int end, int bodyStart, int level, String body})>
  get _lines sync* {
    final heading = RegExp(r'^(#{1,6})[ \t]+(\S.*)$');
    var block = 0;
    for (final row in RegExp(r'([^\r\n]+)(?:\r\n?|\n)?').allMatches(text)) {
      final line = row[1]!;
      if (line.trim().isEmpty) continue;
      // A cut can expose a literal "# " inside a paragraph. Only reclassify
      // headings when the user submits new text, not between Rust edits.
      final marker = _markers?[block++];
      final match = marker == null ? heading.firstMatch(line) : null;
      final body = marker == null
          ? (match?[2] ?? line)
          : line.substring(marker.prefix);
      yield (
        start: row.start,
        end: row.end,
        bodyStart: row.start + line.length - body.length,
        level: marker?.level ?? match?[1]?.length ?? 0,
        body: body,
      );
    }
  }

  // Imported documents and automatic block classification belong to Rust.
  Json toJson() => {
    'title': title,
    'author': author,
    'blocks': [
      for (final line in _lines)
        {
          'text': line.body,
          if (line.level > 0) ...{'kind': 'heading', 'level': line.level},
        },
    ],
  };

  // Intersect sorted, non-overlapping UTF-16 ranges with the exact blocks
  // sent to Rust. Heading prefixes and empty lines have no source position.
  List<SourceSpan> sourceSpans(
    List<({int start, int end})> ranges, {
    void Function(int rangeIndex, int block)? onBlock,
  }) {
    final result = <SourceSpan>[];
    var i = 0;
    for (final (block, line) in _lines.indexed) {
      if (i >= ranges.length) break;
      final end = line.bodyStart + line.body.length;
      var offset = line.bodyStart, byte = 0;
      while (i < ranges.length && ranges[i].start < end) {
        final range = ranges[i];
        final a = range.start.clamp(offset, end);
        final b = range.end.clamp(a, end);
        if (a < b) {
          onBlock?.call(i, block);
          final from = byte + utf8.encode(text.substring(offset, a)).length;
          byte = from + utf8.encode(text.substring(a, b)).length;
          result.add((
            start: (block: block, byte: from),
            end: (block: block, byte: byte),
          ));
          offset = b;
        }
        if (range.end > end) break;
        i++;
      }
    }
    return List.unmodifiable(result);
  }

  Future<Manuscript> without(
    List<SourceSpan> spans, {
    Set<int> preserve = const {},
  }) => Isolate.run(() => _without(spans, preserve: preserve));

  Future<Manuscript> replace(SourceSpan span, String replacement) =>
      Isolate.run(() => _without([span], replacement: replacement));

  Manuscript _without(
    List<SourceSpan> spans, {
    String? replacement,
    Set<int> preserve = const {},
  }) {
    final kept = StringBuffer();
    final markers = <({int prefix, int level})>[];
    var from = 0;
    var i = 0;
    for (final (block, line) in _lines.indexed) {
      final marker = (prefix: line.bodyStart - line.start, level: line.level);
      if (i >= spans.length ||
          spans[i].start.block > block ||
          preserve.contains(block)) {
        markers.add(marker);
        continue;
      }
      final bytes = utf8.encode(line.body);
      final remaining = <int>[];
      var cursor = 0;
      while (i < spans.length && spans[i].start.block <= block) {
        final (:start, :end) = spans[i];
        if (start.block == block && cursor < start.byte) {
          remaining.addAll(bytes.getRange(cursor, start.byte));
        }
        if (replacement != null) remaining.addAll(utf8.encode(replacement));
        if (end.block > block) {
          cursor = bytes.length;
          break;
        }
        cursor = end.byte;
        i++;
      }
      remaining.addAll(bytes.skip(cursor));
      final body = utf8.decode(remaining);
      // Keep untouched blank lines, heading whitespace and line endings verbatim.
      if (replacement == null && body.trim().isEmpty) {
        kept.write(text.substring(from, line.start));
        from = line.end;
      } else {
        markers.add(marker);
        kept.write(text.substring(from, line.bodyStart));
        kept.write(body);
        from = line.bodyStart + line.body.length;
      }
    }
    kept.write(text.substring(from));
    final edited = kept.toString();
    if (edited.trim().isEmpty) throw const MoyeError('empty', '不能删除全部正文。');
    return Manuscript._edited(title, author, edited, markers);
  }
}

class Edition {
  static const renderScale = 2;
  static const noPreview = '本机不能预览原页或生成 HTML 翻页书，仍可调整封面并另存 PDF。';
  static const noEpub = '本书无法生成图版 EPUB，请选择 PDF。';
  static const noHtml = '本机无法渲染原页，本书不能生成 HTML 翻页书，请选择 PDF。';

  Edition.fromJson(Json json)
    : hadCover = json['had_cover'] as bool,
      canRender = json['can_render'] == true,
      canExportEpub = json['can_export_epub'] == true,
      contentsPages = json['contents_pages'] as int,
      bodyPages = json['body_pages'] as int,
      automaticSlip = _slip(json['automatic_slip'] as Json),
      outline = [
        for (final entry in (json['outline'] as List).cast<Json>())
          (
            level: entry['level'] as int,
            title: entry['title'] as String,
            index: entry['index'] as int,
          ),
      ];

  final bool hadCover;
  final bool canRender;
  final bool canExportEpub;
  final int contentsPages;
  final int bodyPages;
  final Slip automaticSlip;
  final List<EditionBookmark> outline;
}

typedef SavedManuscript = ({
  LayoutOptions options,
  BookOptions publication,
  Manuscript? draft,
  List<SourceSpan>? suspectColumns,
  String? collationNotes,
});

class OpenBook {
  OpenBook({
    required this.session,
    required this.title,
    required this.author,
    required this.outline,
    required this.warnings,
    required this.progress,
    required this.canUndo,
    required this.canRestore,
    this.undoCorrection,
    this.reading,
    this.undoIllustration,
    this.hasIllustrations = false,
    this.edition,
    this.manuscript,
  });

  final int session;
  final String title;
  final String author;
  final List<Chapter> outline;
  final List<String> warnings;
  final Progress progress;
  final bool canUndo;
  final bool canRestore;
  final UndoCorrection? undoCorrection;
  final ReadingStatus? reading;
  final String? undoIllustration;
  final bool hasIllustrations;
  final Edition? edition;
  final SavedManuscript? manuscript;

  late final List<Chapter> printedOutline = outline.any((e) => e.bookmarkOnly)
      ? outline.where((e) => !e.bookmarkOnly).toList(growable: false)
      : outline;

  OpenBook reconfigured(Configuration result, {Progress? progress}) => OpenBook(
    session: session,
    title: result.metadata?.title ?? title,
    author: result.metadata?.author ?? author,
    outline: result.outline ?? outline,
    warnings: result.metadata?.warnings ?? warnings,
    progress: progress ?? result.progress,
    canUndo: canUndo,
    canRestore: canRestore,
    undoCorrection: undoCorrection,
    reading: reading,
    undoIllustration: undoIllustration,
    hasIllustrations: hasIllustrations,
  );
}

class ScanOrigin {
  ScanOrigin.fromJson(Json data)
    : block = data['block'] as int,
      scan = data['scan'] as int?,
      digest = data['digest'] as String?,
      folio = data['folio'] as Json?;

  final int block;
  final int? scan;
  final String? digest;
  final Json? folio;

  String get label => folio == null
      ? '书影第 ${scan! + 1} 页'
      : '原卷${folio!['volume']}·第${folio!['leaf']}叶${folio!['verso'] == true ? '背' : '正'}';
}

class PlateSpec {
  PlateSpec.fromJson(Json data)
    : anchor = sourceSpan(data['anchor'] as Json),
      asset = data['asset'] as String,
      columns = data['columns'] as int,
      caption = data['caption'] as String;

  final SourceSpan anchor;
  final String asset;
  final int columns;
  final String caption;
}

class PlacedPlate {
  PlacedPlate.fromJson(Json data)
    : spec = PlateSpec.fromJson(data['plate'] as Json),
      fromColumn = data['from_column'] as int,
      span = data['span'] as int,
      rect = _rect(data);
  final PlateSpec spec;
  final int fromColumn;
  final int span;
  final Rect rect;
  late final ui.Image image;

  bool spansRule(int boundary) =>
      fromColumn < boundary && boundary < fromColumn + span;
}

class BookPage {
  BookPage.fromJson(
    Json json,
    Json result, {
    BodyFace face = BodyFace.kai,
    bool supplement = false,
    bool edition = false,
  }) : original = edition ? _original(json, result) : null,
       supplement = supplement && !edition && result['part'] != 'cover',
       _forms = result['forms'] as Json? ?? const {},
       _originals = result['originals'] as Json? ?? const {},
       proofStops = (result['proof_stops'] as List? ?? const [])
           .cast<int>()
           .toSet(),
       reservedSource = result['reserved_source'] == null
           ? null
           : _source(result['reserved_source'] as Json),
       paper = !edition && result['part'] != BookPart.cover.name
           ? BodyPaper.values.byName(result['paper'] as String? ?? 'none')
           : BodyPaper.none,
       face = edition || result['part'] == BookPart.cover.name
           ? BodyFace.kai
           : face,
       part = BookPart.values.byName(result['part'] as String),
       index = json['index'] as int,
       width = (json['width'] as num).toDouble(),
       height = (json['height'] as num).toDouble(),
       verso = result['verso'] as bool,
       automaticSlip = _slip(result['automatic_slip'] as Json),
       cover = result['cover'] == null
           ? null
           : Cover.fromJson(result['cover'] as Json),
       glyphs = [
         for (final glyph in json['glyphs'] as List)
           Glyph.fromJson(glyph as Json),
       ],
       origins = {
         for (final o in (result['origins'] as List? ?? const []).cast<Json>())
           o['block'] as int: ScanOrigin.fromJson(o),
       },
       plateSpecs = {
         for (final p
             in (result['plate_specs'] as List? ?? const []).cast<Json>())
           (p['anchor'] as Json)['block'] as int: PlateSpec.fromJson(p),
       },
       plates = [
         for (final p in (json['plates'] as List? ?? const []).cast<Json>())
           PlacedPlate.fromJson(p),
       ],
       plateSources = result['plate_sources'] as Json? ?? const {},
       decorations = [
         for (final g in (result['decorations'] as List).cast<Json>())
           Glyph.fromJson(g),
       ],
       stamps = [
         for (final s in (result['stamps'] as List? ?? const []).cast<Json>())
           Stamp.fromJson(s),
       ],
       annotationsVisible = result['annotations_visible'] as bool?,
       annotations = AnnotationLayer.fromJson(result['annotations'] as Json?),
       links = [
         for (final l in (result['links'] as List).cast<Json>())
           (
             rect: _rect(l),
             part: BookPart.values.byName(l['part'] as String),
             index: l['index'] as int,
           ),
       ],
       pendingLinks = [
         for (final l
             in (result['pending_links'] as List? ?? const []).cast<Json>())
           PendingLink.fromJson(l),
       ],
       notePairs = edition ? 0 : result['note_pairs'] as int,
       noteLinks = [
         if (!edition)
           for (final l in (result['note_links'] as List).cast<Json>())
             _note(l),
       ];

  // An edition's new slip is vector art. Its other leaves have only geometry
  // and page links, never layout glyphs or source positions.
  static OriginalPage? _original(Json page, Json result) {
    if (result['part'] == BookPart.cover.name) {
      if (result['cover'] == null || result['original_index'] != null) {
        throw const FormatException('未收到新题签的封面坐标。');
      }
      return null;
    }
    if (result
        case {
          'original_index': final int index,
          'bitmap': {
            'width': final int width,
            'height': final int height,
            'png_base64': final String png,
          },
        }
        when index >= 0 && png.isNotEmpty) {
      final bytes = base64Decode(png);
      final data = ByteData.sublistView(bytes);
      if (width != (page['width'] as num) * Edition.renderScale ||
          height != (page['height'] as num) * Edition.renderScale ||
          bytes.length < 24 ||
          data.getUint32(0) != 0x89504e47 ||
          data.getUint32(4) != 0x0d0a1a0a ||
          data.getUint32(12) != 0x49484452 ||
          data.getUint32(16) != width ||
          data.getUint32(20) != height) {
        throw const FormatException('旧书原页图像损坏或与页面尺寸不符。');
      }
      return (index: index, png: bytes);
    }
    throw const FormatException('未收到旧书原页图像，请检查排版库版本。');
  }

  final BookPart part;
  final OriginalPage? original;
  final BodyPaper paper;
  // Attached on the UI isolate only for textured pages. Owned by Engine.
  late final ui.Image paperImage;
  final BodyFace face;
  final bool supplement;
  final Json _forms;
  final Json _originals;
  final Set<int> proofStops;
  final Source? reservedSource;

  String originalAt(int index) =>
      _originals['$index'] as String? ?? glyphs[index].text;

  // Inclusive page glyph indices, not UTF-16 offsets or manuscript bytes.
  String? selectionIssue(int start, int end, {bool allowHiddenStops = false}) {
    final first = glyphs[start], last = glyphs[end];
    if (noteLinks.any(
      (link) =>
          link.source.start.block == first.source.block &&
          link.source.start.byte < last.endByte &&
          first.source.byte < link.source.end.byte,
    )) {
      return '选区含注号，请避开注号，分段选字。';
    }
    final selected = glyphs.getRange(start, end + 1);
    if (selected.any((g) => g.lane != first.lane)) {
      return '选区跨越双行夹注，正文和夹注请分开选，夹注逐行选。';
    }
    for (var i = start; i <= end; i++) {
      if (glyphs[i].hidden && !(allowHiddenStops && proofStops.contains(i))) {
        return '选区含受保护的隐藏符号，请在符号两侧分别选字。';
      }
    }
    return null;
  }

  String originalText(SourceSpan span) {
    final text = StringBuffer();
    var next = span.start.byte;
    if (span.start.block == span.end.block) {
      for (final (index, g) in glyphs.indexed) {
        if (g.source.block != span.start.block || g.source.byte < next) {
          continue;
        }
        if (g.source.byte != next || g.endByte > span.end.byte) break;
        text.write(originalAt(index));
        next = g.endByte;
        if (next == span.end.byte) return text.toString();
      }
    }
    throw const MoyeError('invalid_source', '请在本页同一段中选取连续的完整字。');
  }

  String displayText(String text) =>
      (_forms[text] as List?)?.first as String? ?? text;

  bool uncertainForm(String text) => (_forms[text] as List?)?.last == true;
  final int index;
  final double width;
  final double height;
  final bool verso;
  final Slip automaticSlip;
  final Cover? cover;
  final List<Glyph> glyphs;
  final Map<int, ScanOrigin> origins;
  final Map<int, PlateSpec> plateSpecs;
  final List<PlacedPlate> plates;
  final Json plateSources;
  bool get standalonePlate => glyphs.isEmpty && plates.isNotEmpty;
  final List<Glyph> decorations;
  final List<Stamp> stamps;
  final bool? annotationsVisible;
  final AnnotationLayer annotations;
  final List<BookLink> links;
  final List<PendingLink> pendingLinks;
  final int notePairs;
  final List<NoteLink> noteLinks;

  bool get isContentsOverview =>
      original == null &&
      part == BookPart.contents &&
      index == 0 &&
      links.any((l) => l.part == BookPart.contents && l.index > 0);

  Iterable<Glyph> get printedGlyphs => glyphs
      .followedBy(decorations)
      .followedBy(stamps.expand((s) => s.glyphs))
      .followedBy(annotations.glyphs);

  String get sourceText {
    final text = StringBuffer();
    int? previous;
    for (final glyph in glyphs) {
      if (previous != null && previous != glyph.source.block) text.writeln();
      text.write(glyph.text);
      previous = glyph.source.block;
    }
    return text.toString();
  }
}

class Glyph {
  Glyph.fromJson(Json json)
    : text = json['text'] as String,
      source = (
        block: (json['source'] as Json)['block'] as int,
        byte: (json['source'] as Json)['start'] as int,
      ),
      endByte = (json['source'] as Json)['end'] as int,
      column = json['column'] as int,
      x = (json['x'] as num).toDouble(),
      y = (json['y'] as num).toDouble(),
      advance = (json['advance'] as num).toDouble(),
      fontSize = (json['font_size'] as num).toDouble(),
      kind = json['kind'] as String,
      lane =
          json['lane'] as String? ?? (throw const FormatException('字形行位格式无效。')),
      upright = json['upright'] as bool? ?? false,
      wood =
          json['wood'] as bool? ??
          (throw const FormatException('排版库缺少字形 wood 字段，请更新排版库。')),
      vermilion = json['vermilion'] as bool,
      hidden = json['hidden'] as bool,
      nameLine = json['name_line'] as bool? ?? false,
      wave = json['wave'] as bool;

  final String text;
  final Source source;
  final int endByte;
  final int column;
  final double x;
  final double y;
  final double advance;
  final double fontSize;
  final String kind;
  final String lane;
  final bool upright;
  final bool wood;
  final bool vermilion;
  final bool hidden;
  final bool wave;
  final bool nameLine;
}
