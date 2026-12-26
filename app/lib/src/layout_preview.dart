part of 'layout_details.dart';

class _ProofView extends StatefulWidget {
  const _ProofView({
    required this.trial,
    required this.source,
    required this.fonts,
    required this.page,
    required this.compact,
    required this.expanded,
    required this.warnings,
    required this.error,
    required this.onRetry,
    required this.onReturn,
  });

  final Reader trial;
  final _Source source;
  final BookFonts fonts;
  final BookPage? page;
  final bool compact;
  final bool expanded;
  final List<String> warnings;
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback onReturn;

  @override
  State<_ProofView> createState() => _ProofViewState();
}

class _ProofViewState extends State<_ProofView> {
  final _transform = TransformationController();
  final _viewport = GlobalKey();
  double get _zoom => _transform.value.getMaxScaleOnAxis();

  @override
  void didUpdateWidget(_ProofView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source ||
        widget.expanded != oldWidget.expanded ||
        widget.compact != oldWidget.compact ||
        widget.page?.part != oldWidget.page?.part) {
      _transform.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _zoomTo(double scale, [Offset? point]) {
    final size = _viewport.currentContext?.size;
    if (size != null) zoomAt(_transform, size, scale, point);
  }

  Widget _toolbar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            '实时预览',
            style: fieldLabel.copyWith(fontSize: 16),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _transform,
          builder: (_, value, _) => Row(
            children: [
              IconButton(
                tooltip: '缩小样页',
                onPressed: _zoom <= 1 ? null : () => _zoomTo(_zoom - .25),
                icon: const Icon(Icons.zoom_out),
              ),
              TextButton(
                onPressed: () => _zoomTo(1),
                child: Text('${(_zoom * 100).round()}%'),
              ),
              IconButton(
                tooltip: '放大样页',
                onPressed: _zoom >= 4 ? null : () => _zoomTo(_zoom + .25),
                icon: const Icon(Icons.zoom_in),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _paper(BookPage page) {
    Offset? point;
    return PreviewPaper(
      page: page,
      child: GestureDetector(
        onDoubleTapDown: (details) => point = details.localPosition,
        onDoubleTap: () => _zoomTo(_zoom > 1 ? 1 : 2, point),
        child: InteractiveViewer(
          key: _viewport,
          transformationController: _transform,
          minScale: 1,
          maxScale: 4,
          child: RepaintBoundary(
            child: Semantics(
              image: true,
              label: widget.source == _Source.draft
                  ? '${page.part.label}第 ${page.index + 1} 页'
                  : '《${example.title}》${widget.source.label}',
              child: CustomPaint(
                painter: SheetPainter(page, widget.trial.options, widget.fonts),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer(BookPage page) {
    final trial = widget.trial;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.source != _Source.draft) ...[
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.source == _Source.grid
                    ? gridProofCount(page, trial.options)
                    : '《${example.title}》含注示例',
                style: detail,
              ),
            ),
          ),
          TextButton(
            style: compactButton(touch: true),
            onPressed: trial.busy ? null : widget.onReturn,
            child: const Text('返回当前稿'),
          ),
        ] else if (page.part == BookPart.body) ...[
          IconButton(
            tooltip: '上一张样页',
            onPressed: trial.busy || page.index == 0
                ? null
                : () => trial.goTo(page.index - 1),
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${page.index + 1}   /   ${trial.progress.total ?? '…'}',
                style: fieldLabel.copyWith(fontSize: 15),
              ),
            ),
          ),
          IconButton(
            tooltip: '下一张样页',
            onPressed: trial.busy || trial.progress.total == page.index + 1
                ? null
                : () => trial.goTo(page.index + 1),
            icon: const Icon(Icons.chevron_right),
          ),
        ] else
          const Text('封面', style: detail),
        if (widget.warnings.isNotEmpty)
          IconButton(
            tooltip: '查看样页字库提示',
            icon: const Icon(Icons.warning_amber, color: seal),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                scrollable: true,
                title: const Text('样页字库提示'),
                content: Text(widget.warnings.join('\n')),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    return ColoredBox(
      color: desk,
      child: LayoutBuilder(
        builder: (_, box) {
          final toolbar =
              (!widget.compact || widget.expanded) && box.maxHeight >= 200;
          if (widget.error case final error?) {
            return Center(
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  children: [
                    Text(error, style: detail.copyWith(color: seal)),
                    TextButton(
                      onPressed: widget.onRetry,
                      child: const Text('重试'),
                    ),
                    if (widget.source != _Source.draft)
                      TextButton(
                        onPressed: widget.onReturn,
                        child: const Text('返回当前稿'),
                      ),
                  ],
                ),
              ),
            );
          }
          if (page == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return Column(
            children: [
              if (toolbar) _toolbar(),
              if (widget.trial.busy)
                const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, toolbar ? 3 : 12, 16, 4),
                  child: _paper(page),
                ),
              ),
              if (box.maxHeight >= 100)
                SizedBox(height: 46, child: _footer(page)),
            ],
          );
        },
      ),
    );
  }
}

// Enlarge just the rules and fold for comparison; a scaled-down page makes
// single and double strokes indistinguishable on small displays.
class _BlockSample extends CustomPainter {
  const _BlockSample(this.edges, this.black);

  final FrameEdges? edges;
  final bool black;

  @override
  void paint(Canvas canvas, Size size) {
    const color = Color(0xff323832);
    final pen = Paint()..color = color;
    final inner = (Offset.zero & size).deflate(5);
    if (edges case final frame?) {
      drawFrameEdges(canvas, inner, frame, color, gap: 3, outerWidth: 2);
      for (var i = 1; i < 7; i++) {
        final x = inner.left + inner.width * i / 7;
        canvas.drawLine(
          Offset(x, inner.top),
          Offset(x, inner.bottom),
          pen..strokeWidth = .6,
        );
      }
    } else {
      for (final y in [inner.top, inner.bottom]) {
        canvas.drawLine(
          Offset(0, y),
          Offset(size.width, y),
          pen..strokeWidth = 1.6,
        );
      }
    }
    final x = edges == null ? inner.center.dx : inner.left + inner.width / 14;
    final half = edges == null ? 11.0 : inner.width / 14;
    for (final dx in [x - half, x + half]) {
      canvas.drawLine(
        Offset(dx, inner.top),
        Offset(dx, inner.bottom),
        pen..strokeWidth = 1.2,
      );
    }
    if (black) {
      drawBlackMouth(
        canvas,
        Rect.fromLTRB(x - half, inner.top, x + half, inner.bottom),
        inner.top + 9,
        inner.bottom - 9,
        color,
      );
    }
    for (final direction in [1, -1]) {
      final y = direction == 1 ? inner.top + 11 : inner.bottom - 11;
      canvas.drawPath(
        Path()
          ..moveTo(x - half, y)
          ..lineTo(x + half, y)
          ..lineTo(x, y + direction * 6)
          ..close(),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_BlockSample oldDelegate) =>
      edges != oldDelegate.edges || black != oldDelegate.black;
}
