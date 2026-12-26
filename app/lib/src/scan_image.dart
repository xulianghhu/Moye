import 'package:material_ui/material_ui.dart';

import 'panels.dart';
import 'scan_draft.dart';

class ScanImage extends StatefulWidget {
  const ScanImage({
    super.key,
    required this.image,
    required this.size,
    required this.columns,
    required this.active,
    required this.onSelect,
  });
  final MemoryImage image;
  final Size size;
  final List<ScanColumn> columns;
  final ScanColumn? active;
  final ValueChanged<ScanColumn>? onSelect;

  @override
  State<ScanImage> createState() => _ScanImageState();
}

class _ScanImageState extends State<ScanImage> {
  final _transform = TransformationController();
  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ScanImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final column = widget.active;
    if (column == null || oldWidget.active == column) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active == column) _reveal(column);
    });
  }

  void _reveal(ScanColumn column) {
    final zoom = _transform.value.getMaxScaleOnAxis();
    if (zoom <= 1) return;
    final size = context.size;
    if (size == null) return;
    final center = column.box.center;
    double pan(double extent, double fraction) =>
        (extent * (.5 - fraction * zoom))
            .clamp(extent * (1 - zoom), 0)
            .toDouble();
    _transform.value = Matrix4.identity()
      ..translateByDouble(
        pan(size.width, center.dx),
        pan(size.height, center.dy),
        0,
        1,
      )
      ..scaleByDouble(zoom, zoom, 1, 1);
  }

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: widget.size.aspectRatio,
    child: InteractiveViewer(
      transformationController: _transform,
      maxScale: 7,
      child: LayoutBuilder(
        builder: (context, box) {
          final size = box.biggest;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              final point = Offset(
                details.localPosition.dx / size.width,
                details.localPosition.dy / size.height,
              );
              final hit = widget.columns
                  .where((c) => c.box.contains(point))
                  .firstOrNull;
              if (hit != null) widget.onSelect?.call(hit);
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image(image: widget.image, fit: BoxFit.fill),
                for (final c in widget.columns)
                  if (c == widget.active || c.suspect)
                    Positioned.fromRect(
                      rect: Rect.fromLTWH(
                        c.box.left * size.width,
                        c.box.top * size.height,
                        c.box.width * size.width,
                        c.box.height * size.height,
                      ),
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: c == widget.active
                                ? Border.all(color: pine, width: 1.6)
                                : const Border(
                                    top: BorderSide(color: seal, width: 2.5),
                                  ),
                            color: c == widget.active
                                ? pine.withValues(alpha: .16)
                                : null,
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
