import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'collation.dart';
import 'panels.dart';
import 'reader.dart';

Future<void> openCollation(BuildContext context, Reader reader) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CollationPanel(reader, reader.selected!),
    );

Iterable<String> _chunks(String text) sync* {
  final it = text.characters.iterator;
  while (it.moveNext(320)) {
    yield it.current;
  }
  if (it.isNotEmpty) yield it.current;
}

Future<void> showNotes(BuildContext context, String notes) {
  final lines = notes.split('\n').expand(_chunks).toList();
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('校记'),
      content: SizedBox(
        width: 620,
        height: 480,
        child: ListView.builder(
          itemCount: lines.length,
          itemBuilder: (_, i) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(lines[i]),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            String message;
            try {
              await Clipboard.setData(ClipboardData(text: notes));
              message = '已复制校记';
            } on PlatformException catch (e) {
              message = '无法复制：${e.message ?? e.code}';
            }
            if (!context.mounted) return;
            Navigator.pop(context);
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message)));
          },
          child: const Text('复制全部校记'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class CollationPanel extends StatefulWidget {
  const CollationPanel(this.reader, this.base, {super.key, this.onClose});
  final Reader reader;
  final QueueEntry base;
  final VoidCallback? onClose;

  @override
  State<CollationPanel> createState() => CollationPanelState();
}

class CollationPanelState extends State<CollationPanel> {
  Collation? result;
  int index = 0;
  bool append = false;
  bool changed = false;
  String? activity;
  String? error;
  int _request = 0;
  bool _finishing = false;
  bool get _embedded => widget.onClose != null;

  @override
  void initState() {
    super.initState();
    widget.reader.confirmCollation = confirmLeave;
  }

  @override
  void dispose() {
    if (widget.reader.confirmCollation == confirmLeave) {
      widget.reader.confirmCollation = null;
    }
    super.dispose();
  }

  Future<void> _compare([QueueEntry? other]) async {
    final request = ++_request;
    bool active() => mounted && request == _request;
    setState(() {
      activity = '读取底本…';
      error = null;
    });
    try {
      final reader = widget.reader;
      final b = other == null
          ? await reader.pickWitness()
          : await reader.witness(other);
      if (!active() || b == null) return;
      final a = await reader.witness(widget.base);
      if (!active()) return;
      setState(() => activity = '正在本机对勘…');
      final compared = await Collation.compare(a, b);
      if (active()) result = compared;
    } on Exception catch (e) {
      if (active()) error = '无法对勘：$e';
    } finally {
      if (active()) setState(() => activity = null);
    }
  }

  Future<void> _finish() async {
    _finishing = true;
    setState(() {
      activity = '排印校订副本…';
      error = null;
    });
    try {
      final revision = await result!.revise(appendNotes: append);
      if (!mounted) return;
      final reader = widget.reader;
      if (reader.selected != widget.base || reader.busy) {
        error = '甲本已切换或正在处理，请回到原稿后重试。';
        return;
      }
      await reader.openDraft(
        revision.draft,
        preserveCharacters: true,
        collationNotes: revision.notes,
      );
      if (!mounted) return;
      if (reader.draft != revision.draft) {
        error = reader.message ?? '未能加入排印队列，请重试。';
        return;
      }
      _exit();
    } on Exception catch (e) {
      error = '无法排印校订副本：$e';
    } finally {
      _finishing = false;
      if (mounted) setState(() => activity = null);
    }
  }

  Future<bool> confirmLeave() async {
    if (_finishing) return false;
    if (changed) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('放弃本次对勘？'),
          content: const Text('尚未排印副本，取舍与校记将丢失。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续对勘'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('放弃'),
            ),
          ],
        ),
      );
      if (!mounted || discard != true) return false;
    }
    return true;
  }

  void _exit() {
    if (_embedded) {
      widget.onClose!();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> close() async {
    if (await confirmLeave() && mounted) _exit();
  }

  Future<void> _changeWitness() async {
    if (!await confirmLeave() || !mounted) return;
    setState(() {
      result = null;
      error = null;
      changed = append = false;
      index = 0;
    });
  }

  Widget _choose() {
    final entries = widget.reader.queue
        .where((e) => e != widget.base && !e.isEdition)
        .toList();
    return ListView.builder(
      itemCount: entries.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('甲本 · ${widget.base.name}', style: fieldLabel),
              const SizedBox(height: 10),
              const Text(
                '选择乙本，与当前甲本逐处比对。只读本地原字，保留已有删改，按各稿设置跳过版权页。不比封面、书目或原版页码。',
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => _compare(),
                icon: const Icon(Icons.folder_open),
                label: const Text('打开本地乙本…'),
              ),
              const SizedBox(height: 8),
              const Text(
                '可选 TXT、DOCX、文字 EPUB、文字 PDF 或无保护的 Kindle 文字书。不读取保版成书。',
                style: detail,
              ),
              if (entries.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 24),
                  child: Text('或从队列选择乙本', style: fieldLabel),
                ),
            ],
          );
        }
        final entry = entries[i - 1];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(entry.name),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _compare(entry),
        );
      },
    );
  }

  Widget _reading(Collation book, Difference d, Reading side) {
    final left = side == Reading.left;
    final p = book.passage(d, side, abbreviate: true);
    final selected = d.choice == side;
    final color = left ? seal : pine;
    final name = left ? '甲' : '乙';
    final length = left ? d.endA - d.a : d.endB - d.b;
    return Material(
      color: selected ? color.withValues(alpha: .06) : desk,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: selected ? color : border),
      ),
      child: InkWell(
        onTap: () => setState(() {
          changed = true;
          d.choice = side;
        }),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$name本 · 第 ${p.paragraph} 段',
                      style: fieldLabel,
                    ),
                  ),
                  Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    color: color,
                    size: 18,
                  ),
                  const SizedBox(width: 5),
                  Text('取$name', style: fieldLabel.copyWith(color: color)),
                ],
              ),
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: p.before),
                    TextSpan(
                      text: length == 0 ? '〔无〕' : p.change,
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.bold,
                        backgroundColor: color.withValues(alpha: .12),
                      ),
                    ),
                    TextSpan(text: p.after),
                  ],
                ),
                style: const TextStyle(color: ink, fontSize: 19, height: 1.6),
              ),
              if (length > 160)
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => _LongPassage(book.passage(d, side).change),
                  ),
                  child: const Text('展开长段…'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _review(Collation book) {
    final changes = book.differences;
    final skipped = '跳过版权单元：甲 ${book.skipped.$1}、乙 ${book.skipped.$2}';
    if (changes.isEmpty) {
      return ListView(
        children: [
          Text('甲《${book.title}》与乙《${book.otherTitle}》的可见正文、分段和标题层级相同。'),
          Text(skipped, style: detail),
          TextButton(onPressed: _changeWitness, child: const Text('另选乙本')),
        ],
      );
    }
    final d = changes[index];
    final pending = changes.where((e) => e.choice == null).length;
    return ListView(
      key: ValueKey(index),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '甲《${book.title}》  对  乙《${book.otherTitle}》',
                style: fieldLabel,
              ),
            ),
            TextButton(onPressed: _changeWitness, child: const Text('另选乙本')),
          ],
        ),
        Text('$skipped · 〈段〉表示分段，# 表示标题 · 不判断哪本有误', style: detail),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '第 ${index + 1} / ${changes.length} 处 · ${d.label}',
              style: fieldLabel.copyWith(color: seal),
            ),
            IconButton(
              tooltip: '上一处',
              onPressed: index > 0 ? () => setState(() => index--) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              tooltip: '下一处',
              onPressed: index + 1 < changes.length
                  ? () => setState(() => index++)
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
            TextButton(
              onPressed: pending == 0
                  ? null
                  : () => setState(() {
                      final next = changes.indexWhere(
                        (e) => e.choice == null,
                        index + 1,
                      );
                      index = next < 0
                          ? changes.indexWhere((e) => e.choice == null)
                          : next;
                    }),
              child: Text(pending == 0 ? '已全部取舍' : '下一待定 · 余 $pending 处'),
            ),
          ],
        ),
        if (d.coarse)
          const Text('本段未能逐字对齐，合并为一处。请核对整段后取舍。', style: TextStyle(color: seal)),
        LayoutBuilder(
          builder: (context, box) {
            final left = _reading(book, d, Reading.left);
            final right = _reading(book, d, Reading.right);
            if (box.maxWidth < 620) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [left, const SizedBox(height: 10), right],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: left),
                const SizedBox(width: 14),
                Expanded(child: right),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        TextFormField(
          initialValue: d.note,
          maxLength: 240,
          decoration: const InputDecoration(
            labelText: '校记按语（选填）',
            hintText: '如：据乙本补脱字，甲本此处留白',
          ),
          onChanged: (text) {
            d.note = text;
            if (!changed) setState(() => changed = true);
          },
        ),
        CheckboxListTile(
          value: append,
          onChanged: (v) => setState(() => append = v!),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('在副本末尾排入校记', style: fieldLabel),
          subtitle: const Text(
            '副本可从“更多操作”查阅、复制校记。不附入正文时，移除或退出前请保存书稿或复制留存。',
            style: detail,
          ),
        ),
        const Text('副本作为新手编稿排印，默认不转繁。保留标题层级，其他体裁由工作台重新识别。', style: detail),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 8,
          children: [
            if (pending != 0)
              TextButton(
                onPressed: () => setState(() {
                  changed = true;
                  for (final item in changes) {
                    item.choice ??= Reading.left;
                  }
                }),
                child: const Text('其余待定取甲'),
              ),
            FilledButton(
              onPressed: pending == 0 ? _finish : null,
              child: const Text('排印校订副本'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _content() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (!_embedded)
        Row(
          children: [
            const Expanded(
              child: Text(
                '两种底本对勘',
                style: TextStyle(color: pine, fontSize: 19),
              ),
            ),
            if (activity == null) CloseButton(onPressed: close),
          ],
        ),
      if (error != null)
        Text(
          error!,
          style: const TextStyle(color: seal),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      Expanded(
        child: activity != null
            ? Center(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(activity!),
                      if (!_finishing)
                        TextButton(
                          onPressed: () => setState(() {
                            _request++;
                            activity = null;
                          }),
                          child: const Text('取消对勘'),
                        ),
                    ],
                  ),
                ),
              )
            : result == null
            ? _choose()
            : _review(result!),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (_embedded) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Material(
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: _content(),
            ),
          ),
        ),
      );
    }
    return PopScope(
      canPop: !changed && activity == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && activity == null) close();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
            child: _content(),
          ),
        ),
      ),
    );
  }
}

class _LongPassage extends StatelessWidget {
  const _LongPassage(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final chunks = _chunks(text).toList();
    return AlertDialog(
      title: const Text('本处异文'),
      content: SizedBox(
        width: 620,
        height: 480,
        child: ListView.builder(
          itemCount: chunks.length,
          itemBuilder: (_, i) => Text(chunks[i]),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
