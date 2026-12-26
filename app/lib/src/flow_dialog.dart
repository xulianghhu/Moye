import 'package:material_ui/material_ui.dart';

import 'book.dart';

class FlowDialog extends StatefulWidget {
  const FlowDialog({super.key, required this.selection, required this.text});

  final FlowSelection selection;
  final String text;

  @override
  State<FlowDialog> createState() => _FlowDialogState();
}

class _FlowDialogState extends State<FlowDialog> {
  late var _start = widget.selection.choice.start;
  late var _layer = widget.selection.choice.layer;
  late var _keep = widget.selection.choice.keepNext;

  @override
  Widget build(BuildContext context) {
    final choice = (start: _start, layer: _layer, keepNext: _keep);
    final hint = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: const Text('行款与分层'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              '从选文首字起 · ${widget.text}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final rule in StartRule.values)
                  ChoiceChip(
                    label: Text(rule.label),
                    selected: _start == rule,
                    onSelected: (_) => setState(() => _start = rule),
                  ),
              ],
            ),
            Text('低两格会另起一栏。另起一面只翻一面；另起一叶从正面开始，必要时留空背。', style: hint),
            const Divider(),
            const Text('选文所在整段'),
            if (!widget.selection.heading) ...[
              Wrap(
                spacing: 6,
                children: [
                  for (final layer in ReadingLayer.values)
                    ChoiceChip(
                      label: Text(layer.label),
                      selected: _layer == layer,
                      onSelected: (_) => setState(() => _layer = layer),
                    ),
                ],
              ),
              Text(
                '经文用大字，注文排双行小字，疏文另栏低两格。标记注疏后可在“更多操作”切换合读或只看经文。',
                style: hint,
              ),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('与下段同页'),
              subtitle: const Text('放不下两段时，尽量保留下段开头。'),
              value: _keep,
              onChanged: (value) => setState(() => _keep = value!),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: choice == widget.selection.choice
              ? null
              : () => Navigator.pop(context, choice),
          child: const Text('应用'),
        ),
      ],
    );
  }
}
