import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'panels.dart' show border, detail, ink, pine, seal;

class OpeningText extends StatefulWidget {
  const OpeningText({
    super.key,
    required this.paragraphs,
    required this.block,
    required this.onSelect,
  });

  final List<OpeningParagraph> paragraphs;
  final int? block;
  final ValueChanged<int> onSelect;

  @override
  State<OpeningText> createState() => _OpeningTextState();
}

class _OpeningTextState extends State<OpeningText> {
  final _active = GlobalKey();

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(OpeningText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.block != widget.block ||
        oldWidget.paragraphs != widget.paragraphs) {
      _reveal();
    }
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _active.currentContext;
      if (target == null) return;
      final tall = target.size!.height > context.size!.height;
      Scrollable.ensureVisible(target, alignment: tall ? 0 : .4);
    });
  }

  Widget _paragraph(OpeningParagraph p) {
    final active = p.block == widget.block;
    final shifted = p.block != p.openingBlock;
    return Semantics(
      key: active ? _active : null,
      selected: active,
      button: true,
      child: Material(
        color: active ? const Color(0xffe6f0eb) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: active ? pine : Colors.transparent),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => widget.onSelect(p.block),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  children: [
                    Text('原第 ${p.openingBlock + 1} 段', style: detail),
                    if (shifted) Text('现第 ${p.block + 1} 段', style: detail),
                    if (p.changed)
                      Text('本段已校改', style: detail.copyWith(color: seal)),
                    if (p.before || p.after) const Text('长段节选', style: detail),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${p.before ? '…' : ''}${p.text}${p.after ? '…' : ''}',
                  style: TextStyle(
                    color: active ? pine : ink,
                    fontSize: 18,
                    height: 1.8,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: const BorderSide(color: border),
    ),
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [for (final p in widget.paragraphs) _paragraph(p)],
      ),
    ),
  );
}
