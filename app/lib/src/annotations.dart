part of 'book.dart';

enum AnnotationKind {
  circle('圈'),
  dot('点'),
  sideline('旁线'),
  brow('眉批', 32),
  summary('总评', 64);

  const AnnotationKind(this.label, [this.limit = 0]);
  final String label;
  final int limit;
  bool get isMark => limit == 0;
}

enum AnnotationInk { vermilion, black }

class BookAnnotation {
  const BookAnnotation(this.range, this.kind, this.ink, this.text);

  BookAnnotation.fromJson(Json json)
    : range = sourceSpan(json['range'] as Json),
      kind = AnnotationKind.values.byName(json['kind'] as String),
      ink = AnnotationInk.values.byName(json['ink'] as String),
      text = json['text'] as String? ?? '';

  final SourceSpan range;
  final AnnotationKind kind;
  final AnnotationInk ink;
  final String text;
}

enum MarkShape { circle, dot, sideline }

class AnnotationMark {
  AnnotationMark.fromJson(Json json)
    : shape = MarkShape.values.byName(json['shape'] as String),
      ink = AnnotationInk.values.byName(json['ink'] as String),
      x = (json['x'] as num).toDouble(),
      y = (json['y'] as num).toDouble(),
      rx = (json['rx'] as num).toDouble(),
      ry = (json['ry'] as num).toDouble();

  final MarkShape shape;
  final AnnotationInk ink;
  final double x, y, rx, ry;
}

class AnnotationLayer {
  AnnotationLayer.fromJson(Json? data)
    : marks = [
        if (data != null)
          for (final mark in (data['marks'] as List).cast<Json>())
            AnnotationMark.fromJson(mark),
      ],
      glyphs = [
        if (data != null)
          for (final g in (data['glyphs'] as List).cast<Json>())
            Glyph.fromJson(g),
      ];

  final List<AnnotationMark> marks;
  final List<Glyph> glyphs;
}
