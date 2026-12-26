import 'package:flutter/widgets.dart';

import 'book.dart';

enum FrameEdges {
  single('单线'),
  sides('左右双边'),
  all('四周双边');

  const FrameEdges(this.label);
  final String label;
}

extension WoodblockLayout on LayoutOptions {
  FrameEdges get edges => singleFrame
      ? FrameEdges.single
      : sideDouble
      ? FrameEdges.sides
      : FrameEdges.all;

  LayoutOptions withEdges(FrameEdges edges) => copyWith(
    singleFrame: edges == FrameEdges.single,
    sideDouble: edges == FrameEdges.sides,
  );
}

void drawFrameEdges(
  Canvas canvas,
  Rect inner,
  FrameEdges edges,
  Color color, {
  double gap = 5,
  double outerWidth = 3,
}) {
  final ink = Paint()
    ..style = PaintingStyle.stroke
    ..color = color
    ..strokeWidth = outerWidth;
  final outer = inner.inflate(gap);
  if (edges == FrameEdges.sides) {
    for (final x in [outer.left, outer.right]) {
      canvas.drawLine(Offset(x, inner.top), Offset(x, inner.bottom), ink);
    }
    ink.strokeWidth = 1;
    for (final x in [inner.left, inner.right]) {
      canvas.drawLine(Offset(x, inner.top), Offset(x, inner.bottom), ink);
    }
    for (final y in [inner.top, inner.bottom]) {
      canvas.drawLine(Offset(outer.left, y), Offset(outer.right, y), ink);
    }
  } else {
    if (edges == FrameEdges.all) canvas.drawRect(outer, ink);
    canvas.drawRect(inner, ink..strokeWidth = 1);
  }
}

void drawBlackMouth(
  Canvas canvas,
  Rect strip,
  double upperEnd,
  double lowerStart,
  Color color,
) {
  final ink = Paint()..color = color;
  canvas.drawRect(
    Rect.fromLTRB(strip.left, strip.top, strip.right, upperEnd),
    ink,
  );
  canvas.drawRect(
    Rect.fromLTRB(strip.left, lowerStart, strip.right, strip.bottom),
    ink,
  );
}

class WoodblockSwatch extends CustomPainter {
  const WoodblockSwatch.edges(this.edges) : black = false;
  const WoodblockSwatch.mouth(this.black) : edges = null;

  final FrameEdges? edges;
  final bool black;

  @override
  void paint(Canvas canvas, Size size) {
    const ink = Color(0xff272521);
    final box = Offset.zero & size;
    if (edges case final edges?) {
      drawFrameEdges(canvas, box.deflate(4), edges, ink, gap: 3, outerWidth: 2);
    } else {
      final center = box.center.dx;
      final rail = Rect.fromLTRB(center - 6, 1, center + 6, size.height - 1);
      final pen = Paint()..color = ink;
      canvas.drawRect(rail, pen..style = PaintingStyle.stroke);
      for (final y in [rail.top + 6, rail.bottom - 6]) {
        canvas.drawLine(Offset(rail.left, y), Offset(rail.right, y), pen);
      }
      if (black) {
        drawBlackMouth(
          canvas,
          Rect.fromLTRB(center - 2, rail.top, center + 2, rail.bottom),
          rail.top + 6,
          rail.bottom - 6,
          ink,
        );
      }
    }
  }

  @override
  bool shouldRepaint(WoodblockSwatch oldDelegate) =>
      edges != oldDelegate.edges || black != oldDelegate.black;
}
