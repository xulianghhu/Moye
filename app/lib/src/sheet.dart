import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'book.dart';
import 'fonts.dart';
import 'woodblock.dart';

class PreviewPaper extends StatelessWidget {
  const PreviewPaper({
    super.key,
    required this.page,
    this.partner,
    required this.child,
  });

  final BookPage page;
  final BookPage? partner;
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: AspectRatio(
      aspectRatio:
          page.width / page.height +
          (partner == null ? 0 : partner!.width / partner!.height),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Color(0xffffffff),
          boxShadow: [
            BoxShadow(
              color: Color(0x21000000),
              blurRadius: 18,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: child,
      ),
    ),
  );
}

class SheetPainter extends CustomPainter {
  SheetPainter(
    this.page,
    this.options,
    this.fonts, {
    this.originalImage,
    this.selection,
    this.noteTarget,
    this.sampleTarget,
    this.coverRgb,
  });

  final BookPage page;
  final LayoutOptions options;
  final BookFonts fonts;
  final ui.Image? originalImage;
  final ColumnRange? selection;
  final Source? noteTarget;
  final Source? sampleTarget;
  final int? coverRgb;

  static const _ink = Color(0xff272521);
  static const _red = Color(0xffb83224);
  static const _lightInk = Color(0xff696969);
  static const _railEdge = 72.5;
  static const _railCenter = 49.75;
  Rect get _inner => Rect.fromLTRB(
    26.5,
    page.part == BookPart.body ? options.topMargin - 9.0 : 56,
    page.width - 26.5,
    page.height -
        (page.part == BookPart.body ? options.bottomMargin - 9.0 : 56),
  );

  Rect columnBox(int column) {
    final frame = _inner;
    final width = (frame.right - _railEdge) / options.columns;
    final right = !options.halfRail
        ? frame.right
        : page.verso
        ? page.width - (_railEdge - _railCenter)
        : frame.right - _railCenter;
    return Rect.fromLTWH(
      right - (column + 1) * width,
      frame.top,
      width,
      frame.height,
    );
  }

  static Rect _box(Glyph g) => Rect.fromLTRB(
    g.x - g.fontSize * .55,
    g.y,
    g.x + g.fontSize * .55,
    g.y + math.max(g.advance, g.fontSize),
  );

  Set<int> get _visibleColumns => {
    for (final glyph in page.glyphs)
      if (!glyph.hidden && glyph.text.trim().isNotEmpty) glyph.column,
  };

  int? columnAt(Offset local, Size size) {
    if (page.original != null || page.part != BookPart.body) return null;
    final point = Offset(
      local.dx * page.width / size.width,
      local.dy * page.height / size.height,
    );
    for (final stamp in page.stamps) {
      if (stamp.rect.inflate(stamp.stroke / 2).contains(point)) return null;
    }
    // A short line can also be selected in the blank part of its printed cell.
    for (final column in _visibleColumns) {
      if (columnBox(column).contains(point)) return column;
    }
    for (final glyph in page.glyphs) {
      if (!glyph.hidden &&
          glyph.text.trim().isNotEmpty &&
          _box(glyph).contains(point)) {
        return glyph.column;
      }
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (page.original != null) {
      paintImage(
        canvas: canvas,
        rect: Offset.zero & size,
        image: originalImage!,
        fit: BoxFit.fill,
      );
      return;
    }
    canvas.save();
    canvas.scale(size.width / page.width, size.height / page.height);
    final paper = Rect.fromLTWH(0, 0, page.width, page.height);
    canvas.clipRect(paper);
    Color? coverInk;
    if (page.cover case final cover?) {
      coverInk = Color(0xff000000 | cover.ink);
      if (cover.texture != null && coverRgb == null) {
        paintImage(
          canvas: canvas,
          rect: paper,
          image: cover.textureImage,
          fit: BoxFit.fill,
        );
      } else {
        canvas.drawRect(
          paper,
          Paint()..color = Color(0xff000000 | (coverRgb ?? cover.rgb)),
        );
      }
      canvas.drawRect(
        cover.rect,
        Paint()..color = Color(0xff000000 | cover.paper),
      );
      canvas.drawRect(
        cover.rect,
        Paint()
          ..color = coverInk
          ..style = PaintingStyle.stroke
          ..strokeWidth = cover.stroke,
      );
    } else {
      if (page.paper == BodyPaper.none) {
        canvas.drawRect(paper, Paint()..color = const Color(0xffffffff));
      } else {
        paintImage(
          canvas: canvas,
          rect: paper,
          image: page.paperImage,
          fit: BoxFit.fill,
        );
      }
      _frame(canvas);
      for (final plate in page.plates) {
        paintImage(
          canvas: canvas,
          rect: plate.rect,
          image: plate.image,
          fit: BoxFit.fill,
        );
      }
    }
    if (sampleTarget != null) {
      for (final glyph in page.glyphs) {
        if (glyph.hidden || glyph.source != sampleTarget) continue;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            _box(glyph).inflate(2),
            const Radius.circular(4),
          ),
          Paint()..color = const Color(0x90ffc65a),
        );
        break;
      }
    }
    if (noteTarget != null) {
      for (final link in page.noteLinks) {
        if (link.source.start != noteTarget) continue;
        final box = RRect.fromRectAndRadius(
          link.rect.inflate(3),
          const Radius.circular(4),
        );
        canvas.drawRRect(box, Paint()..color = const Color(0x70ffc65a));
        canvas.drawRRect(
          box,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = _red,
        );
      }
    }
    if (selection case final range? when page.part == BookPart.body) {
      final fill = Paint()..color = const Color(0x2e1c4a42);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0xb31c4a42)
        ..strokeWidth = 1.2;
      for (final column in _visibleColumns) {
        if (!range.contains((index: page.index, column: column))) continue;
        final box = columnBox(column);
        canvas.drawRect(box, fill);
        canvas.drawRect(box, stroke);
      }
    }

    final shapes = <(String, double, String?, Color), ui.Paragraph>{};
    try {
      for (final stamp in page.stamps) {
        canvas.drawRect(
          stamp.rect,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = _red
            ..strokeWidth = stamp.stroke,
        );
      }
      // Every lane, including both halves of a gloss, is already positioned.
      for (final g in page.printedGlyphs) {
        if (g.hidden) continue;
        if (g.wave) _wave(canvas, g);
        if (g.nameLine) {
          final x = g.x + (g.wave ? .53 : -.53) * g.fontSize;
          canvas.drawLine(
            Offset(x, g.y),
            Offset(x, g.y + g.advance),
            Paint()
              ..strokeWidth = .021 * g.fontSize
              ..color = const Color(0xff696861),
          );
        }
        // The outline's indent is already in the coordinates, even on hosts
        // with no system font for ideographic space.
        if (g.text.trim().isEmpty) continue;
        final family = fonts.familyFor(page, g);
        if (family == null) {
          final size = g.fontSize;
          canvas.drawRect(
            Rect.fromLTWH(
              g.x - size * .36,
              g.y + size * .14,
              size * .72,
              size * .72,
            ),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = size * .035
              ..color = coverInk ?? _ink,
          );
          continue;
        }
        final color =
            coverInk ??
            (g.vermilion ? _red : (family == woodFamily ? _lightInk : _ink));
        final display = page.displayText(g.text);
        final key = (display, g.fontSize, family, color);
        final text = shapes.putIfAbsent(key, () {
          final builder =
              ui.ParagraphBuilder(
                  ui.ParagraphStyle(
                    textDirection: TextDirection.ltr,
                    fontSize: g.fontSize,
                    maxLines: 1,
                  ),
                )
                ..pushStyle(
                  ui.TextStyle(
                    fontFamily: family,
                    fontSize: g.fontSize,
                    color: color,
                  ),
                )
                ..addText(display);
          return builder.build()
            ..layout(ui.ParagraphConstraints(width: page.width));
        });
        if (g.upright) {
          canvas.drawParagraph(
            text,
            Offset(
              g.x - text.longestLine / 2,
              g.y + g.fontSize / 2 - text.alphabeticBaseline,
            ),
          );
        } else {
          // All prepared faces use a horizontal baseline through the column centre.
          canvas.save();
          canvas.translate(g.x, g.y);
          canvas.rotate(math.pi / 2);
          canvas.drawParagraph(text, Offset(0, -text.alphabeticBaseline));
          canvas.restore();
        }
      }
      for (final m in page.annotations.marks) {
        final paint = Paint()
          ..color = m.ink == AnnotationInk.vermilion ? _red : _ink;
        if (m.shape == MarkShape.sideline) {
          canvas.drawPath(
            Path()
              ..moveTo(m.x, m.y - m.ry)
              ..lineTo(m.x + m.rx, m.y)
              ..lineTo(m.x, m.y + m.ry)
              ..lineTo(m.x - m.rx, m.y)
              ..close(),
            paint,
          );
        } else {
          if (m.shape == MarkShape.circle) {
            paint
              ..style = PaintingStyle.stroke
              ..strokeWidth = m.rx * .38;
          }
          canvas.drawCircle(Offset(m.x, m.y), m.rx, paint);
        }
      }
    } finally {
      for (final paragraph in shapes.values) {
        paragraph.dispose();
      }
      canvas.restore();
    }
  }

  void _wave(Canvas canvas, Glyph g) {
    final x = g.x - .554 * g.fontSize;
    final path = Path()..moveTo(x, g.y);
    final steps = math.max(1, (4 * g.advance / g.fontSize).round());
    final dy = g.advance / steps;
    for (var i = 0; i < steps; i++) {
      path.quadraticBezierTo(
        x + (i.isEven ? .064 : -.064) * g.fontSize,
        g.y + (i + .5) * dy,
        x,
        g.y + (i + 1) * dy,
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .021 * g.fontSize
        ..color = const Color(0xff696861),
    );
  }

  // The engraved rules are ornaments, not input into glyph placement.
  void _frame(Canvas canvas) {
    canvas.save();
    if (options.halfRail) {
      if (page.verso) {
        canvas.translate(page.width, 0);
        canvas.scale(-1, 1);
      }
      canvas.translate(-_railCenter, 0);
    }
    final inner = _inner;
    drawFrameEdges(canvas, inner, options.edges, _ink);
    if (options.blackMouth) {
      drawBlackMouth(
        canvas,
        Rect.fromLTRB(
          _railCenter - 7,
          inner.top,
          _railCenter + 7,
          inner.bottom,
        ),
        155.5,
        page.height - 155.5,
        _ink,
      );
    }
    final rules = Paint()
      ..style = PaintingStyle.stroke
      ..color = _ink
      ..strokeWidth = .45;
    for (var i = 0; i < options.columns; i++) {
      final boundary = options.halfRail && page.verso ? i : options.columns - i;
      if (page.plates.any((p) => p.spansRule(boundary))) continue;
      final x = _railEdge + (inner.right - _railEdge) * i / options.columns;
      canvas.drawLine(Offset(x, inner.top), Offset(x, inner.bottom), rules);
    }
    for (final sign in options.hideFishtails ? const <int>[] : const [-1, 1]) {
      final y = sign > 0 ? 155.5 : page.height - 155.5;
      canvas.drawPath(
        Path()
          ..moveTo(27, y)
          ..lineTo(_railEdge, y)
          ..lineTo(_railEdge, y + 9 * sign)
          ..lineTo(_railCenter, y + 24 * sign)
          ..lineTo(27, y + 9 * sign)
          ..close(),
        rules..style = PaintingStyle.fill,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(SheetPainter oldDelegate) =>
      page != oldDelegate.page ||
      originalImage != oldDelegate.originalImage ||
      options != oldDelegate.options ||
      fonts != oldDelegate.fonts ||
      coverRgb != oldDelegate.coverRgb ||
      noteTarget != oldDelegate.noteTarget ||
      sampleTarget != oldDelegate.sampleTarget ||
      selection != oldDelegate.selection;
}

void zoomAt(
  TransformationController transform,
  Size size,
  double zoom, [
  Offset? at,
]) {
  final scale = zoom.clamp(1.0, 4.0);
  final focal = at ?? size.center(Offset.zero);
  final offset = focal - transform.toScene(focal) * scale;
  transform.value = Matrix4.diagonal3Values(scale, scale, 1)
    ..setTranslationRaw(
      offset.dx.clamp(size.width * (1 - scale), 0.0),
      offset.dy.clamp(size.height * (1 - scale), 0.0),
      0,
    );
}

typedef PlateTap = void Function(BookPage page, PlateSpec spec);

Iterable<Widget> plateTargets(
  BookPage page,
  PlateTap? onTap, {
  Rect Function(Rect)? transform,
}) sync* {
  if (onTap == null || page.part != BookPart.body || page.original != null) {
    return;
  }
  for (final plate in page.plates) {
    final spec = plate.spec;
    final rect = transform?.call(plate.rect) ?? plate.rect;
    if (rect.isEmpty) continue;
    yield Positioned.fromRect(
      rect: rect,
      child: Semantics(
        label: spec.caption.isEmpty ? '图版设置' : '图版设置：${spec.caption}',
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTap(page, spec),
          ),
        ),
      ),
    );
  }
}

class BookViewport extends StatelessWidget {
  const BookViewport({
    super.key,
    required this.painter,
    this.partner,
    this.onLeft = false,
    required this.expanded,
    required this.paired,
    required this.transform,
    required this.onTurn,
    required this.onFocus,
    required this.activate,
    this.onMenu,
    required this.onSelect,
    required this.selecting,
    required this.links,
  });

  final SheetPainter painter;
  final SheetPainter? partner;
  final bool onLeft;
  final bool expanded;
  final bool paired;
  final TransformationController transform;
  final ValueChanged<int> onTurn;
  final VoidCallback onFocus;
  final bool Function(BookPage) activate;
  final GestureTapUpCallback? onMenu;
  final ValueChanged<int> onSelect;
  final bool selecting;
  final Widget Function(BookPage) links;

  @override
  Widget build(BuildContext context) => PageGestures(
    transform: transform,
    onTurn: onTurn,
    child: partner == null
        ? _leaf(painter)
        : Row(
            textDirection: TextDirection.rtl,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final leaf
                  in onLeft ? [partner!, painter] : [painter, partner!])
                AspectRatio(
                  aspectRatio: leaf.page.width / leaf.page.height,
                  child: _leaf(leaf),
                ),
            ],
          ),
  );

  Widget _leaf(SheetPainter sheet) => LayoutBuilder(
    key: ObjectKey(sheet.page),
    builder: (context, constraints) {
      final area = constraints.biggest;
      final page = sheet.page;
      final left = sheet == painter ? onLeft : !onLeft;
      void select(Offset point) {
        final column = sheet.columnAt(point, area);
        if (column != null && activate(page)) onSelect(column);
      }

      return GestureDetector(
        onSecondaryTapUp: onMenu == null
            ? null
            : (details) {
                if (activate(page)) onMenu!(details);
              },
        onLongPressStart: page.part == BookPart.body && page.original == null
            ? (details) => select(details.localPosition)
            : null,
        onTapUp: (details) {
          final fit = transform.value.getMaxScaleOnAxis() <= 1.001;
          final x = details.localPosition.dx / area.width;
          final margin = details.kind == ui.PointerDeviceKind.mouse ? .04 : .22;
          if (selecting) {
            select(details.localPosition);
          } else if (paired) {
            // Only the outer blank margins turn a spread. The shared
            // rail, text and zoomed pages never act as page edges.
            if (fit && (partner == null || left) && x < .04) {
              onTurn(1);
            } else if (fit && (partner == null || !left) && x > .96) {
              onTurn(-1);
            } else if (activate(page) && !expanded) {
              onFocus();
            }
          } else if (fit && x < margin) {
            onTurn(-1);
          } else if (fit && x > 1 - margin) {
            onTurn(1);
          } else {
            onFocus();
          }
        },
        child: RepaintBoundary(
          child: Semantics(
            label:
                '${page.part.label}第 ${page.index + 1} 页，'
                '${page.original == null ? page.sourceText : '原件第 ${page.original!.index + 1} 页'}',
            explicitChildNodes: true,
            child: CustomPaint(
              painter: sheet,
              child: selecting ? const SizedBox.expand() : links(page),
            ),
          ),
        ),
      );
    },
  );
}

class PageGestures extends StatefulWidget {
  const PageGestures({
    super.key,
    required this.transform,
    required this.onTurn,
    required this.child,
  });

  final TransformationController transform;
  final ValueChanged<int> onTurn;
  final Widget child;

  @override
  State<PageGestures> createState() => _PageGesturesState();
}

class _PageGesturesState extends State<PageGestures> {
  Offset? _start;
  Offset? _doubleTap;
  double get _zoom => widget.transform.value.getMaxScaleOnAxis();

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      _start = _start == null && _zoom <= 1.001 ? event.localPosition : null;
    },
    onPointerCancel: (_) => _start = null,
    onPointerUp: (event) {
      final start = _start;
      _start = null;
      if (start == null || _zoom > 1.001) return;
      final delta = event.localPosition - start;
      if (delta.dx.abs() > 48 && delta.dx.abs() > 1.5 * delta.dy.abs()) {
        widget.onTurn(delta.dx < 0 ? 1 : -1);
      }
    },
    child: GestureDetector(
      supportedDevices: const {
        ui.PointerDeviceKind.touch,
        ui.PointerDeviceKind.stylus,
        ui.PointerDeviceKind.invertedStylus,
      },
      onDoubleTapDown: (details) => _doubleTap = details.localPosition,
      onDoubleTap: () => zoomAt(
        widget.transform,
        context.size!,
        _zoom < 1.5 ? 2 : 1,
        _doubleTap,
      ),
      child: InteractiveViewer(
        transformationController: widget.transform,
        minScale: 1,
        maxScale: 4,
        child: widget.child,
      ),
    ),
  );
}
