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
  final _starts = <int, int>{};
  final _ends = <int, int>{};
  late final _text = _pageText();
  SourceSpan? _range;
  bool _canRemove = false;
  String _feedback = '拖选或长按选取同一段中的完整专名。已有专名带下划线。';

  TextSpan _pageText() {
    final spans = <TextSpan>[];
    var offset = 0;
    int? previous;
    // SelectableText supplies UTF-16 offsets. Only use whole-glyph boundaries
    // and the bridge's original byte positions, even for converted text.
    for (final (index, g) in widget.page.glyphs.indexed) {
      if (previous != null && previous != g.source.block) {
        spans.add(const TextSpan(text: '\n'));
        offset++;
      }
      _starts[offset] = index;
      offset += g.text.length;
      _ends[offset] = index;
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
    final start = _starts[selection.start];
    final end = _ends[selection.end];
    final glyphs = widget.page.glyphs;
    setState(() {
      _range = null;
      _canRemove = false;
      if (selection.isCollapsed) {
        _feedback = '请先选取专名。';
      } else if (start == null ||
          end == null ||
          glyphs[start].source.block != glyphs[end].source.block) {
        _feedback = '请在同一段中选择完整的字。';
      } else if (widget.page.selectionIssue(start, end) case final issue?) {
        _feedback = issue;
      } else {
        _range = (
          start: glyphs[start].source,
          end: (block: glyphs[end].source.block, byte: glyphs[end].endByte),
        );
        _canRemove = glyphs.getRange(start, end + 1).any((g) => g.nameLine);
        _feedback = '选中：${selection.textInside(widget.page.sourceText)}';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final range = _range;
    return AlertDialog(
      title: Text('跨栏标专名 · 正文第 ${widget.page.index + 1} 页'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '可跨竖栏选取本页同一段中的人名、地名。只标选中这一处，不匹配其他同名。保存为 .moye 书稿后可继续编辑。',
            ),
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
