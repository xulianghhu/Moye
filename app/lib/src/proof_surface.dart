import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'annotation_editor.dart';
import 'book.dart';
import 'flow_dialog.dart';
import 'illustration_dialog.dart';
import 'name_dialog.dart';
import 'panels.dart' show compactButton, pine, seal;
import 'reader.dart';
import 'sheet.dart' show PlateTap, plateTargets;

typedef _Hit = ({BookPage page, int index});
const _annotationWidth = 386.0;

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

  Rect placed(BookPage page, Rect area) {
    final width = sheet.width / leaves.length;
    final scale = width / page.width;
    final offset = leaves.length == 2 && page == leaves.first ? width : 0.0;
    final rect = Rect.fromLTWH(
      offset + area.left * scale,
      area.top * scale,
      area.width * scale,
      area.height * scale,
    );
    return MatrixUtils.transformRect(transform, rect).shift(sheet.topLeft);
  }

  Rect bounds(BookPage page, Glyph glyph) => placed(
    page,
    Rect.fromLTWH(
      glyph.x - glyph.fontSize / 2,
      glyph.y,
      glyph.fontSize,
      glyph.advance,
    ),
  );

  _Hit? hit(Offset point) {
    if (!sheet.contains(point)) return null;
    for (final page in leaves) {
      if (page.part != BookPart.body || page.original != null) continue;
      // Horizontal note markers have overlapping glyph boxes.
      for (final link in page.noteLinks) {
        if (!placed(page, link.rect).contains(point)) continue;
        final index = page.glyphs.indexWhere(
          (g) => g.source == link.source.start,
        );
        if (index >= 0) return (page: page, index: index);
      }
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
    required this.onPlate,
    required this.child,
  });

  final Reader reader;
  final List<BookPage> leaves;
  final TransformationController transform;
  final bool Function(BookPage page) activate;
  final PlateTap? onPlate;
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
  bool _annotating = false;
  bool _brow = false;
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
    _annotating = false;
    _error = null;
  }

  bool escape() {
    if (_editing || _annotating) {
      setState(() {
        _editing = false;
        _annotating = false;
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
        _annotating ||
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
    final hiddenStops = glyphs.any((g) => g.hidden);
    final withStops =
        hiddenStops ||
        glyphs.length > 1 && glyphs.any((g) => g.wood && g.vermilion);
    final punctuation = widget.reader.options.punctuation;
    final printed = glyphs.where((g) => !g.hidden).map((g) => g.text).join();
    final touch = MediaQuery.sizeOf(context).width < 900;
    final style = compactButton(touch: touch);
    void annotate({bool brow = false}) => setState(() {
      _annotating = true;
      _brow = brow;
      _error = null;
    });
    void edit() {
      _input.value = TextEditingValue(
        text: original,
        selection: withStops
            ? TextSelection.collapsed(offset: original.length)
            : TextSelection(baseOffset: 0, extentOffset: original.length),
      );
      setState(() {
        _editing = true;
        _error = null;
      });
    }

    Future<void> mark({bool acrossColumns = false}) async {
      bool current() =>
          mounted &&
          !widget.reader.busy &&
          _start?.page == page &&
          widget.reader.page == page;
      if (!current()) return;
      final change = acrossColumns
          ? await showDialog<NameChange>(
              context: context,
              builder: (_) => NameDialog(page: page),
            )
          : (range: span, enabled: !marked);
      if (change == null || !current()) return;
      await widget.reader.setName(change.range, change.enabled, leaf: page);
      if (mounted && widget.reader.failed) {
        setState(() => _error = widget.reader.message);
      }
    }

    Future<void> flow() async {
      if (widget.reader.busy) return;
      final first = _start;
      try {
        final selection = await widget.reader.flowChoice(page, span);
        if (!mounted || first != _start || page != widget.reader.page) return;
        final choice = await showDialog<FlowChoice>(
          context: context,
          builder: (_) => FlowDialog(selection: selection, text: printed),
        );
        if (!mounted ||
            choice == null ||
            first != _start ||
            widget.reader.busy) {
          return;
        }
        await widget.reader.setFlow(page, span, choice);
        if (mounted && widget.reader.failed) {
          setState(() => _error = widget.reader.message);
        }
      } on MoyeError catch (error) {
        if (mounted && first == _start) setState(() => _error = error.message);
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
          selectAllOnFocus: !withStops,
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
    Widget tool(IconData icon, String label, VoidCallback tap) => TextButton(
      style: style.copyWith(
        minimumSize: WidgetStatePropertyAll(Size(0, touch ? 41 : 34)),
        padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: touch ? 5 : 8),
        ),
      ),
      onPressed: tap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [if (!touch) Icon(icon, size: 16), Text(label)],
      ),
    );
    final controls = _editing
        ? LayoutBuilder(
            builder: (context, box) =>
                box.maxWidth < 220 || withStops && box.maxWidth < 335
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
            spacing: 2,
            children: [
              tool(Icons.edit_outlined, '改字', edit),
              if (!hiddenStops)
                tool(Icons.format_underlined, marked ? '去除直线' : '专名线', mark),
              tool(Icons.chat_bubble_outline, '评点', annotate),
              tool(Icons.edit_note, '眉批', () => annotate(brow: true)),
              if (!hiddenStops) tool(Icons.view_column_outlined, '行款', flow),
              if (!hiddenStops)
                PopupMenuButton<VoidCallback>(
                  tooltip: '选字更多操作',
                  onSelected: (action) => action(),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: () => _copy(printed),
                      child: const Text('复制'),
                    ),
                    PopupMenuItem(
                      value: () => mark(acrossColumns: true),
                      child: const Text('跨栏标专名'),
                    ),
                    PopupMenuItem(
                      value: () =>
                          editPlate(context, widget.reader, page, span),
                      child: Text(
                        page.plateSpecs.containsKey(span.start.block)
                            ? '图版设置'
                            : '插图',
                      ),
                    ),
                    PopupMenuItem(
                      value: () => showOrigin(
                        context,
                        widget.reader,
                        page,
                        selection: span,
                      ),
                      child: Text(
                        page.origins.containsKey(span.start.block)
                            ? '原叶对照'
                            : '标记原叶',
                      ),
                    ),
                  ],
                  child: SizedBox(
                    height: touch ? 41 : 34,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.more_horiz, size: 17),
                        const Text(
                          '更多',
                          style: TextStyle(
                            color: pine,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 5),
                      ],
                    ),
                  ),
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
          width: _annotating || _editing && withStops
              ? math.min(_annotationWidth, width)
              : _editing
              ? math.min(300, width)
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_editing &&
                  (printed != original ||
                      widget.reader.options.traditional)) ...[
                Text(
                  '排印：$printed',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
                Text(
                  '原稿：$original',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: pine),
                ),
                const SizedBox(height: 4),
              ],
              if (_annotating)
                AnnotationEditor(
                  reader: widget.reader,
                  page: page,
                  span: span,
                  cancel: escape,
                  brow: _brow,
                  selection: hiddenStops ? printed : original,
                )
              else ...[
                controls,
                if (_editing && withStops)
                  Text(
                    punctuation == Punctuation.plain
                        ? '编辑原稿，确认后仍按白文隐藏标点。'
                        : '编辑原稿，确认后仍按朱色句读排印。',
                    style: const TextStyle(fontSize: 12, color: pine),
                  ),
              ],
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
          final issue = first != null && last != null && _pointer == null
              ? first.page.selectionIssue(
                  math.min(first.index, last.index),
                  math.max(first.index, last.index),
                  allowHiddenStops: true,
                )
              : null;
          return Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(child: child),
              if (rects.isNotEmpty)
                Positioned.fromRect(
                  rect: rects.reduce((a, b) => a.expandToInclude(b)).inflate(2),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0x443a866b),
                      border: Border.all(
                        color: const Color(0xff377863),
                        width: 1.2,
                      ),
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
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
              if (!_editing && !_annotating && _pointer == null)
                for (final leaf in widget.leaves)
                  ...plateTargets(
                    leaf,
                    widget.onPlate,
                    transform: (rect) =>
                        geometry.placed(leaf, rect).intersect(geometry.sheet),
                  ),
              if (first != null &&
                  rects.isNotEmpty &&
                  _pointer == null &&
                  issue == null)
                CustomSingleChildLayout(
                  delegate: _BesideSelection(
                    rects.reduce((a, b) => a.expandToInclude(b)),
                  ),
                  child: _tools(first.page, selection, box.maxWidth),
                ),
              if ((_error != null && first == null) || issue != null)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Material(
                    color: Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        issue ?? _error!,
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
  static const gap = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    // A long selection can fill a column. Stack actions in the larger
    // side margin instead of obscuring either endpoint.
    final roomY = math.max(target.top, constraints.maxHeight - target.bottom);
    final roomX = math.max(target.left, constraints.maxWidth - target.right);
    if (roomY < 104 && roomX >= 100) {
      return constraints.loosen().copyWith(maxWidth: roomX - gap);
    }
    if (roomX < _annotationWidth + gap && roomY >= 104) {
      return constraints.loosen().copyWith(maxHeight: roomY - gap);
    }
    return constraints.loosen();
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final right = size.width - childSize.width;
    final bottom = size.height - childSize.height;
    final x = (target.center.dx - childSize.width / 2).clamp(0.0, right);
    final y = (target.center.dy - childSize.height / 2).clamp(0.0, bottom);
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
