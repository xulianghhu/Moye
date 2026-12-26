import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'panels.dart' show compactButton, pine, seal;
import 'reader.dart';

class AnnotationEditor extends StatefulWidget {
  const AnnotationEditor({
    super.key,
    required this.reader,
    required this.page,
    required this.span,
    required this.cancel,
    required this.brow,
    required this.selection,
  });

  final Reader reader;
  final BookPage page;
  final SourceSpan span;
  final VoidCallback cancel;
  final bool brow;
  final String selection;

  @override
  State<AnnotationEditor> createState() => _AnnotationEditorState();
}

class _AnnotationEditorState extends State<AnnotationEditor> {
  final _input = TextEditingController();
  final _drafts = <AnnotationKind, String>{};
  List<BookAnnotation>? _items;
  var _kind = AnnotationKind.circle;
  var _ink = AnnotationInk.vermilion;
  bool _inkChosen = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final items = await widget.reader.annotationsAt(widget.page, widget.span);
      if (!mounted) return;
      setState(() {
        _items = items;
        final local = items.where(
          (a) => a.kind != AnnotationKind.summary || a.range == widget.span,
        );
        _select(
          widget.brow
              ? AnnotationKind.brow
              : local.firstOrNull?.kind ?? AnnotationKind.circle,
        );
      });
    } on MoyeError catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  BookAnnotation? get _existing => _items
      ?.where((a) => a.kind == _kind || a.kind.isMark && _kind.isMark)
      .firstOrNull;

  void _select(AnnotationKind kind) {
    if (!_kind.isMark) _drafts[_kind] = _input.text;
    _kind = kind;
    if (!_inkChosen) _ink = _existing?.ink ?? AnnotationInk.vermilion;
    _input.text = _drafts[kind] ?? _existing?.text ?? '';
    _error = null;
  }

  void _chooseInk(AnnotationInk ink) => setState(() {
    _ink = ink;
    _inkChosen = true;
  });

  bool get _composing =>
      _input.value.isComposingRangeValid && !_input.value.composing.isCollapsed;

  Future<void> _apply({bool remove = false}) async {
    if (_composing || widget.reader.busy) return;
    final text = _kind.isMark ? '' : _input.text.trim();
    if (!remove &&
        !_kind.isMark &&
        (text.isEmpty ||
            text.characters.length > _kind.limit ||
            text.contains(RegExp(r'[\r\n]')))) {
      setState(() => _error = '请输入不超过 ${_kind.limit} 字的单行${_kind.label}');
      return;
    }
    await widget.reader.annotate(
      widget.page,
      BookAnnotation(widget.span, _kind, _ink, text),
      remove: remove,
    );
    if (mounted && widget.reader.failed) {
      setState(() => _error = widget.reader.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final touch = MediaQuery.sizeOf(context).width < 900;
    final entering =
        touch && !_kind.isMark && View.of(context).viewInsets.bottom > 0;
    final items = _items;
    final existing = _existing;
    Widget choice(
      String label,
      bool selected,
      Color color,
      VoidCallback select,
    ) => Semantics(
      selected: selected,
      child: TextButton(
        style: compactButton(color: color, touch: touch).copyWith(
          backgroundColor: WidgetStatePropertyAll(
            selected ? const Color(0xffe9f3ee) : null,
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: selected ? pine : const Color(0xffdce1dd)),
          ),
          minimumSize: WidgetStatePropertyAll(
            touch ? const Size(54, 40) : const Size(75, 34),
          ),
        ),
        onPressed: select,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            if (label == '朱' || label == '墨')
              Icon(Icons.circle, size: 15, color: color)
            else if (label == '旁线')
              Container(
                width: 2.5,
                height: 14,
                decoration: BoxDecoration(
                  color: _ink == AnnotationInk.vermilion
                      ? seal
                      : const Color(0xff292824),
                  borderRadius: BorderRadius.circular(2),
                ),
              )
            else if (label == '圈' || label == '点')
              Icon(
                label == '圈' ? Icons.circle_outlined : Icons.circle,
                size: label == '点' ? 8 : 15,
                color: _ink == AnnotationInk.vermilion
                    ? seal
                    : const Color(0xff292824),
              )
            else if (!touch)
              Icon(
                label == '眉批' ? Icons.edit_outlined : Icons.chat_outlined,
                size: 15,
              ),
            Text(label),
          ],
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (items == null && _error == null)
          const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        if (items != null) ...[
          if (!entering)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  const Text(
                    '评点',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '「${widget.selection}」',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('用色  '),
              choice(
                '朱',
                _ink == AnnotationInk.vermilion,
                seal,
                () => _chooseInk(AnnotationInk.vermilion),
              ),
              choice(
                '墨',
                _ink == AnnotationInk.black,
                const Color(0xff262421),
                () => _chooseInk(AnnotationInk.black),
              ),
              if (!_kind.isMark)
                Text(
                  _kind == AnnotationKind.brow
                      ? '天头 · 限 32 字'
                      : '篇末地脚 · 限 64 字',
                  style: const TextStyle(fontSize: 12),
                ),
            ],
          ),
          if (!entering) ...[
            const SizedBox(height: 7),
            for (final marks in [true, false])
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 5,
                  children: [
                    if (marks) const Text('标记  '),
                    for (final kind in AnnotationKind.values.where(
                      (k) => k.isMark == marks,
                    ))
                      choice(
                        kind.label,
                        _kind == kind,
                        pine,
                        () => setState(() => _select(kind)),
                      ),
                  ],
                ),
              ),
          ],
          if (!_kind.isMark)
            DefaultTextEditingShortcuts(
              child: Focus(
                onKeyEvent: (_, event) {
                  if (_composing) return KeyEventResult.skipRemainingHandlers;
                  if (event is KeyDownEvent) {
                    if (event.logicalKey == LogicalKeyboardKey.escape) {
                      widget.cancel();
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.enter ||
                        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                      _apply();
                      return KeyEventResult.handled;
                    }
                  }
                  return KeyEventResult.ignored;
                },
                child: TextField(
                  key: ValueKey(_kind),
                  controller: _input,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onEditingComplete: () {},
                  onSubmitted: (_) => _apply(),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '写${_kind.label}',
                  ),
                ),
              ),
            ),
          if (existing != null &&
              existing.range != widget.span &&
              _kind != AnnotationKind.summary)
            const Text('将修改整条已有评点', style: TextStyle(fontSize: 12)),
          if (widget.page.annotationsVisible == false)
            const Text('评点已隐藏，显示后才会印出', style: TextStyle(fontSize: 12)),
        ],
        if (_error != null)
          Text(_error!, style: const TextStyle(fontSize: 12, color: seal)),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (existing != null)
              TextButton(
                style: compactButton(color: seal, touch: touch),
                onPressed: () => _apply(remove: true),
                child: Text('移除${existing.kind.label}'),
              ),
            TextButton(
              style: compactButton(touch: touch),
              onPressed: widget.cancel,
              child: const Text('取消'),
            ),
            if (items != null)
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(50, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: _apply,
                child: const Text('确认'),
              ),
          ],
        ),
      ],
    );
  }
}
