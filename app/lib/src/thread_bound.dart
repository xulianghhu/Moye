import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'files.dart';

class ThreadBoundDialog extends StatefulWidget {
  const ThreadBoundDialog({super.key, required this.folder});

  final Directory? folder;

  @override
  State<ThreadBoundDialog> createState() => _ThreadBoundDialogState();
}

class _ThreadBoundDialogState extends State<ThreadBoundDialog> {
  PrintPaper _paper = PrintPaper.a4;
  bool _limited = false;
  bool _colophon = false;
  String _input = '30';

  @override
  Widget build(BuildContext context) {
    final min = _colophon ? 4 : 3;
    final limit = int.tryParse(_input.trim(), radix: 10);
    final valid = !_limited || limit != null && limit >= min && limit <= 65535;
    VoidCallback? save(bool share) => !valid
        ? null
        : () {
            final binding = PrintBinding(
              paper: _paper,
              colophon: _colophon,
              maxLeaves: _limited ? limit : null,
            );
            Navigator.pop(context, (binding, share));
          };

    return AlertDialog(
      title: const Text('分册与线装打印'),
      scrollable: true,
      content: SizedBox(
        width: 370,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final paper in PrintPaper.values)
                  ChoiceChip(
                    label: Text(paper == PrintPaper.a4 ? 'A4 → A5' : 'A3 → A4'),
                    selected: _paper == paper,
                    onSelected: (_) => setState(() => _paper = paper),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final limited in [false, true])
                  ChoiceChip(
                    label: Text(limited ? '按厚度' : '一卷一册'),
                    selected: _limited == limited,
                    onSelected: (_) => setState(() => _limited = limited),
                  ),
              ],
            ),
            if (_limited) ...[
              TextFormField(
                initialValue: _input,
                keyboardType: TextInputType.number,
                selectAllOnFocus: true,
                decoration: InputDecoration(
                  labelText: '每册最大叶数',
                  errorText: valid ? null : '请输入 $min 至 65535 的整数',
                  errorMaxLines: 2,
                ),
                onChanged: (text) => setState(() => _input = text),
              ),
              const Text('一张纸折成一叶，正背两面。封面、目录和牌记都计入上限。先合整卷，单卷过厚才拆分。'),
            ] else
              const Text('按“卷一”“第十二卷”等一级卷题分册，序文随首卷。无卷题时合为一册。'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('每册末附牌记（另占一叶）'),
              value: _colophon,
              onChanged: (value) => setState(() => _colophon = value!),
            ),
            const Text('每册另排白底封面和目录，不印纸纹。生成一份 PDF，书签列出各册打印范围。'),
            Text(
              '${_paper.name.toUpperCase()} 横向 · 单面 · 实际大小 · 每张一页',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text('字面朝上，左半向纸背折，版心在左侧折口。按页序叠齐，封面在上，右侧散口穿线。不要双面或小册子打印。'),
            if (!mobile)
              Text(
                widget.folder == null
                    ? '另选本次保存位置，不改变整书设置。'
                    : '保存到「${p.basename(widget.folder!.path)}」，重名自动编号。',
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (Platform.isAndroid)
          TextButton(onPressed: save(true), child: const Text('分享…')),
        FilledButton(
          onPressed: save(false),
          child: Text(!mobile && widget.folder == null ? '选择文件夹…' : '生成线装 PDF'),
        ),
      ],
    );
  }
}
