import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'panels.dart' show compactButton, seal;
import 'reader.dart';

typedef _Hit = ({BookPage page, int index});

// Keep hit testing and the floating controls in the same coordinate system.
// A spread places its first leaf on the right; the transform is over both.
class _Geometry {
  _Geometry(this.leaves, Size size, this.transform)
    : sheet = Alignment.center.inscribe(
        applyBoxFit(
          BoxFit.contain,
          Size(leaves.first.width * leaves.length, leaves.first.height),
          size,
        ).destination,
        Offset.zero & size,
      );

  final List<BookPage> leaves;
  final Rect sheet;
  final Matrix4 transform;

  Rect bounds(BookPage page, Glyph glyph) {
    final width = sheet.width / leaves.length;
    final scale = width / page.width;
    final offset = leaves.length == 2 && page == leaves.first ? width : 0.0;
    final rect = Rect.fromLTWH(
      offset + (glyph.x - glyph.fontSize / 2) * scale,
      glyph.y * scale,
      glyph.fontSize * scale,
      glyph.advance * scale,
    );
    return MatrixUtils.transformRect(transform, rect).shift(sheet.topLeft);
  }

  _Hit? hit(Offset point) {
    if (!sheet.contains(point)) return null;
    for (final page in leaves) {
      if (page.part != BookPart.body || page.original != null) continue;
      _Hit? hit;
      for (final (index, glyph) in page.glyphs.indexed) {
        if (glyph.hidden || glyph.advance <= 0 || glyph.text.trim().isEmpty) {
          continue;
        }
        if (!bounds(page, glyph).contains(point)) continue;
        if (hit != null) return null;
        hit = (page: page, index: index);
      }
      if (hit != null) return hit;
    }
    return null;
  }
}

class ProofSurface extends StatefulWidget {
  const ProofSurface({
    super.key,
    required this.reader,
    required this.leaves,
    required this.transform,
    required this.activate,
    required this.child,
  });

  final Reader reader;
  final List<BookPage> leaves;
  final TransformationController transform;
  final bool Function(BookPage page) activate;
  final Widget child;

  @override
  State<ProofSurface> createState() => ProofSurfaceState();
}

class ProofSurfaceState extends State<ProofSurface> {
  final _input = TextEditingController();
  _Hit? _start;
  _Hit? _end;
  int? _pointer;
  bool _editing = false;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ProofSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_start != null &&
        (_start!.page != widget.reader.page ||
            !widget.leaves.contains(_start!.page))) {
      _clear();
    }
  }

  void _clear() {
    _pointer = null;
    _start = _end = null;
    _editing = false;
    _error = null;
  }

  bool escape() {
    if (_editing) {
      setState(() {
        _editing = false;
        _error = null;
      });
      return true;
    }
    if (_start == null) return false;
    setState(_clear);
    return true;
  }

  void _down(PointerDownEvent event, _Geometry geometry) {
    if (widget.reader.busy || event.buttons != kPrimaryButton) return;
    final hit = geometry.hit(event.localPosition);
    if (_editing ||
        _pointer != null ||
        hit == null ||
        !widget.activate(hit.page)) {
      setState(_clear);
      return;
    }
    setState(() {
      _pointer = event.pointer;
      _start = _end = hit;
      _error = null;
    });
  }

  void _extend(PointerEvent event, _Geometry geometry, {bool finish = false}) {
    if (_pointer != event.pointer) return;
    final hit = geometry.hit(event.localPosition);
    final first = _start!;
    final g = first.page.glyphs[first.index];
    final sameRun =
        hit != null &&
        first.page == hit.page &&
        hit.page.glyphs[hit.index].source.block == g.source.block &&
        hit.page.glyphs[hit.index].lane == g.lane &&
        hit.page.glyphs[hit.index].column == g.column;
    setState(() {
      if (sameRun) {
        _end = hit;
      } else if (finish) {
        _clear();
        _error = '请在同一页、同一段的竖栏内选字';
      }
      if (finish) _pointer = null;
    });
  }

  bool get _composing =>
      _input.value.isComposingRangeValid && !_input.value.composing.isCollapsed;

  Future<void> _apply(BookPage page, SourceSpan span) async {
    if (_composing || widget.reader.busy || !_editing) return;
    final text = _input.text;
    if (text.trim().isEmpty || text == page.originalText(span)) {
      setState(() => _error = '请输入不同的文字');
      return;
    }
    if (text.characters.length > 128 || text.contains(RegExp(r'[\r\n]'))) {
      setState(() => _error = '请输入不超过 128 字的单行文字');
      return;
    }
    await widget.reader.replace(page, span, text);
    if (mounted && widget.reader.failed) {
      setState(() => _error = widget.reader.message);
    }
  }

  Future<void> _copy(String text) async {
    final start = _start;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted && _start == start) {
        setState(_clear);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('已复制选中文字'),
            duration: Duration(seconds: 1),
          ),
        );
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = '无法复制：${e.message ?? e.code}');
    }
  }

  Widget _tools(BookPage page, List<Glyph> glyphs, double width) {
    final span = (
      start: glyphs.first.source,
      end: (block: glyphs.last.source.block, byte: glyphs.last.endByte),
    );
    final marked = glyphs.every((g) => g.nameLine);
    final original = page.originalText(span);
    final printed = glyphs.map((g) => g.text).join();
    final touch = MediaQuery.sizeOf(context).width < 900;
    final style = compactButton(touch: touch);
    void edit() {
      _input.value = TextEditingValue(
        text: original,
        selection: TextSelection(baseOffset: 0, extentOffset: original.length),
      );
      setState(() {
        _editing = true;
        _error = null;
      });
    }

    Future<void> mark() async {
      if (widget.reader.busy) return;
      await widget.reader.setName(span, !marked, leaf: page);
      if (mounted && widget.reader.failed) {
        setState(() => _error = widget.reader.message);
      }
    }

    Widget input() => DefaultTextEditingShortcuts(
      child: Focus(
        onKeyEvent: (_, event) {
          if (_composing) return KeyEventResult.skipRemainingHandlers;
          if (event is KeyDownEvent) {
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              escape();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) {
              _apply(page, span);
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: TextField(
          controller: _input,
          autofocus: true,
          style: const TextStyle(fontSize: 17),
          textInputAction: TextInputAction.done,
          onEditingComplete: () {},
          onSubmitted: (_) => _apply(page, span),
          decoration: const InputDecoration(
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 9, vertical: 9),
            hintText: '替换文字',
          ),
        ),
      ),
    );
    final actions = [
      TextButton(style: style, onPressed: escape, child: const Text('取消')),
      FilledButton(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 36),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: () => _apply(page, span),
        child: const Text('确认'),
      ),
    ];
    final controls = _editing
        ? LayoutBuilder(
            builder: (context, box) => box.maxWidth < 220
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      input(),
                      Wrap(children: actions),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: input()),
                      ...actions,
                    ],
                  ),
          )
        : Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            children: [
              TextButton(
                style: style,
                onPressed: edit,
                child: const Text('改字'),
              ),
              TextButton(
                style: style,
                onPressed: mark,
                child: Text(marked ? '去除直线' : '加专名线'),
              ),
              TextButton(
                style: style,
                onPressed: () => _copy(printed),
                child: const Text('复制'),
              ),
            ],
          );
    return Material(
      color: Colors.white,
      elevation: 3,
      shadowColor: const Color(0x55203931),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: const BorderSide(color: Color(0xffd4dfda)),
      ),
      child: SingleChildScrollView(
        primary: false,
        child: Container(
          width: _editing ? math.min(300, width) : null,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_editing && printed != original)
                Text(
                  '排印：$printed　修改原字',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              controls,
              if (_error != null)
                Text(
                  _error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: seal, fontSize: 12),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      return ListenableBuilder(
        listenable: widget.transform,
        builder: (context, child) {
          final geometry = _Geometry(
            widget.leaves,
            box.biggest,
            widget.transform.value,
          );
          final first = _start, last = _end;
          final selection = first == null || last == null
              ? const <Glyph>[]
              : first.page.glyphs.sublist(
                  math.min(first.index, last.index),
                  math.max(first.index, last.index) + 1,
                );
          final rects = [
            for (final g in selection)
              if (!g.hidden)
                geometry.bounds(first!.page, g).intersect(geometry.sheet),
          ].where((r) => !r.isEmpty).toList();
          final blocked =
              selection.any(
                (g) => g.hidden || g.lane != selection.first.lane,
              ) ||
              (first != null &&
                  first.page.noteLinks.any(
                    (l) => selection.any(
                      (g) =>
                          g.source.block == l.source.start.block &&
                          g.source.byte >= l.source.start.byte &&
                          g.source.byte < l.source.end.byte,
                    ),
                  ));
          return Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(child: child),
              for (final rect in rects)
                Positioned.fromRect(
                  rect: rect,
                  child: const ColoredBox(color: Color(0x55339987)),
                ),
              MouseRegion(
                cursor: SystemMouseCursors.text,
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) => _down(e, geometry),
                  onPointerMove: (e) => _extend(e, geometry),
                  onPointerUp: (e) => _extend(e, geometry, finish: true),
                  onPointerCancel: (_) => setState(_clear),
                ),
              ),
              if (first != null &&
                  rects.isNotEmpty &&
                  _pointer == null &&
                  !blocked)
                CustomSingleChildLayout(
                  delegate: _BesideSelection(
                    rects.reduce((a, b) => a.expandToInclude(b)),
                  ),
                  child: _tools(first.page, selection, box.maxWidth),
                ),
              if ((_error != null && first == null) ||
                  blocked && _pointer == null)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Material(
                    color: Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        blocked ? '请避开注号和隐藏符号，夹注请逐行选择' : _error!,
                        style: const TextStyle(color: seal),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
        child: widget.child,
      );
    },
  );
}

class _BesideSelection extends SingleChildLayoutDelegate {
  const _BesideSelection(this.target);
  final Rect target;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    // A long selection can fill a column. Stack actions in the larger
    // side margin instead of obscuring either endpoint.
    final roomY = math.max(target.top, constraints.maxHeight - target.bottom);
    final roomX = math.max(target.left, constraints.maxWidth - target.right);
    if (roomY < 104 && roomX >= 100) {
      return constraints.loosen().copyWith(maxWidth: roomX - 8);
    }
    return constraints.loosen();
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final right = size.width - childSize.width;
    final bottom = size.height - childSize.height;
    final x = (target.center.dx - childSize.width / 2).clamp(0.0, right);
    final y = (target.center.dy - childSize.height / 2).clamp(0.0, bottom);
    const gap = 8.0;
    if (target.left >= childSize.width + gap) {
      return Offset(target.left - childSize.width - gap, y);
    }
    if (target.right + gap <= right) return Offset(target.right + gap, y);
    if (target.bottom + gap <= bottom) return Offset(x, target.bottom + gap);
    if (target.top >= childSize.height + gap) {
      return Offset(x, target.top - childSize.height - gap);
    }
    return Offset(x, target.center.dy > size.height / 2 ? 0 : bottom);
  }

  @override
  bool shouldRelayout(_BesideSelection oldDelegate) =>
      target != oldDelegate.target;
}
