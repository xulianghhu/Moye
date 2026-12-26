import 'package:material_ui/material_ui.dart';

import 'book.dart';

typedef NameChange = ({SourceSpan range, bool enabled});

class NameDialog extends StatefulWidget {
  const NameDialog({super.key, required this.page});

  final BookPage page;

  @override
  State<NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<NameDialog> {
  final _starts = <int, Glyph>{};
  final _ends = <int, Glyph>{};
  late final _text = _pageText();
  SourceSpan? _range;
  bool _canRemove = false;
  String _feedback = '拖选或长按选取本页同一段中的人名、地名。已有专名带下划线。';

  TextSpan _pageText() {
    final spans = <TextSpan>[];
    var offset = 0;
    int? previous;
    // SelectableText supplies UTF-16 offsets. Only use whole-glyph boundaries
    // and the bridge's original byte positions, even for converted text.
    for (final g in widget.page.glyphs) {
      if (previous != null && previous != g.source.block) {
        spans.add(const TextSpan(text: '\n'));
        offset++;
      }
      _starts[offset] = g;
      offset += g.text.length;
      _ends[offset] = g;
      spans.add(
        TextSpan(
          text: g.text,
          style: g.nameLine
              ? const TextStyle(decoration: TextDecoration.underline)
              : null,
        ),
      );
      previous = g.source.block;
    }
    return TextSpan(children: spans);
  }

  void _select(TextSelection selection, SelectionChangedCause? cause) {
    final first = _starts[selection.start];
    final last = _ends[selection.end];
    setState(() {
      _range = null;
      _canRemove = false;
      if (selection.isCollapsed) {
        _feedback = '请先选取专名。';
      } else if (first == null ||
          last == null ||
          first.source.block != last.source.block) {
        _feedback = '请在同一段中选择完整的字。';
      } else {
        _range = (
          start: first.source,
          end: (block: last.source.block, byte: last.endByte),
        );
        _canRemove = _starts.entries.any(
          (e) =>
              e.key >= selection.start &&
              e.key < selection.end &&
              e.value.nameLine,
        );
        _feedback = '选中：${selection.textInside(widget.page.sourceText)}';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final range = _range;
    return AlertDialog(
      title: Text('专名直线 · 正文第 ${widget.page.index + 1} 页'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('只标本次选中的字，不匹配同名。标记随本稿导出，不写入原文或模板；重新打开或替换稿件后不保留。'),
            const Divider(height: 24),
            SelectableText.rich(
              _text,
              style: const TextStyle(fontSize: 18, height: 1.7),
              onSelectionChanged: _select,
            ),
            const Divider(height: 24),
            Text(_feedback, maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: range == null || !_canRemove
              ? null
              : () => Navigator.pop(context, (range: range, enabled: false)),
          child: const Text('去除直线'),
        ),
        FilledButton(
          onPressed: range == null
              ? null
              : () => Navigator.pop(context, (range: range, enabled: true)),
          child: const Text('标为专名'),
        ),
      ],
    );
  }
}
