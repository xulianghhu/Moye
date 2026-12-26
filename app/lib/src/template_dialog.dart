import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'example.dart';
import 'fonts.dart';
import 'panels.dart';
import 'reader.dart';
import 'sheet.dart';
import 'templates.dart';
import 'woodblock.dart';

String gridProofCount(BookPage page, LayoutOptions options) {
  final counts = <int, int>{};
  for (final g in page.glyphs) {
    if (!g.hidden) counts[g.column] = (counts[g.column] ?? 0) + 1;
  }
  if (counts.length != options.columns ||
      counts.values.any((n) => n != options.gridRows)) {
    return '校样未排满，请核对行格';
  }
  return '实排半叶 ${counts.length} 行 · 每行 ${counts.values.first} 字';
}

class TemplateDialog extends StatefulWidget {
  const TemplateDialog({super.key, required this.reader, required this.fonts});

  final Reader reader;
  final BookFonts fonts;
  static Future<String?> save(
    BuildContext context,
    Reader reader,
    BodyTemplate draft,
  ) => _TemplateDialogState.saveTemplate(context, reader, draft);

  static Future<bool> delete(
    BuildContext context,
    Reader reader,
    String name,
  ) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('删除模板？'),
        content: Text('「$name」将从我的模板中移除，已应用的书页不变。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true || !context.mounted) return false;
    reader.saveTemplates({...reader.templates}..remove(name));
    return true;
  }

  @override
  State<TemplateDialog> createState() => _TemplateDialogState();
}

class _TemplateDialogState extends State<TemplateDialog> {
  Reader get reader => widget.reader;
  late final current = BodyTemplate(
    reader.options,
    reader.publication.style.face,
    reader.publication.style.paper,
  );
  late BodyTemplate draft = current;
  String? _savedName;
  bool? _showSample;
  bool _checkGrid = true;
  bool get _fullGrid => _checkGrid && draft.layout.gridRows > 0;
  bool _rendering = false;
  ({BookPage page, LayoutOptions options, List<String> warnings})? _proof;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_render());
  }

  // Keep at most one request in flight. Rapid steps only need the last draft.
  Future<void> _render() async {
    if (_rendering) return;
    _rendering = true;
    while (mounted) {
      final next = draft;
      final fullGrid = _fullGrid;
      bool stale() => !mounted || next != draft || fullGrid != _fullGrid;
      try {
        final page = await reader.previewTemplate(next, fullGrid: fullGrid);
        if (stale()) continue;
        final fonts = widget.fonts.preparePreview(page);
        await fonts.loading;
        if (stale()) continue;
        _proof = (page: page, options: next.layout, warnings: fonts.warnings);
      } on Exception catch (error) {
        if (stale()) continue;
        _error = '示例排版失败：$error';
      }
      setState(() => _rendering = false);
      return;
    }
  }

  void _choose(BodyTemplate next, {String? savedName}) {
    setState(() {
      draft = BodyTemplate(next.applyTo(current.layout), next.face, next.paper);
      _savedName = savedName;
      _error = null;
    });
    unawaited(_render());
  }

  void _adjust(LayoutOptions next) =>
      _choose(BodyTemplate(next, draft.face, draft.paper));

  Future<void> _save() async {
    final result = await saveTemplate(context, reader, draft);
    if (result != null && mounted) setState(() => _savedName = result);
  }

  static Future<String?> saveTemplate(
    BuildContext context,
    Reader reader,
    BodyTemplate draft,
  ) async {
    final form = GlobalKey<FormState>();
    var name = '';
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('保存为我的模板'),
        scrollable: true,
        content: Form(
          key: form,
          child: TextFormField(
            autofocus: true,
            maxLength: 24,
            decoration: const InputDecoration(labelText: '模板名称'),
            onChanged: (value) => name = value.trim(),
            validator: (_) {
              if (name.isEmpty) return '请填写名称';
              if (name == '当前版式' ||
                  templateSamples.containsKey(name) ||
                  reader.templates.containsKey(name)) {
                return '已有同名模板，请换个名称';
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(context, name);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null || !context.mounted) return null;
    reader.saveTemplates({result: draft, ...reader.templates});
    return result;
  }

  Future<void> _delete(String name) async {
    if (!await TemplateDialog.delete(context, reader, name) || !mounted) return;
    setState(() {
      if (_savedName == name) _savedName = null;
    });
  }

  Widget _step(
    String label,
    String hint,
    String value,
    LayoutOptions? less,
    LayoutOptions? more,
    bool narrow,
  ) {
    Widget button(String action, IconData icon, LayoutOptions? next) =>
        IconButton(
          tooltip: '$action$label',
          constraints: BoxConstraints.tightFor(
            width: narrow ? 44 : 38,
            height: narrow ? 44 : 34,
          ),
          style: IconButton.styleFrom(
            foregroundColor: pine,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: Icon(icon, size: 17),
          onPressed: next == null ? null : () => _adjust(next),
        );
    return Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(label, style: fieldLabel),
              if (!narrow) Text(hint, style: detail),
            ],
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              button('减小', Icons.remove, less),
              SizedBox(
                width: MediaQuery.textScalerOf(context).scale(68),
                child: Text(
                  value,
                  textAlign: TextAlign.center,
                  style: fieldLabel,
                ),
              ),
              button('增大', Icons.add, more),
            ],
          ),
        ),
      ],
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool> change) =>
      MergeSemantics(
        child: InkWell(
          onTap: () => change(!value),
          child: Row(
            children: [
              Expanded(child: Text(label, style: fieldLabel)),
              Switch.adaptive(
                activeTrackColor: pine,
                value: value,
                onChanged: change,
              ),
            ],
          ),
        ),
      );

  Widget _swatches(String label, List<Widget> choices) => Row(
    spacing: 10,
    children: [
      Text(label, style: fieldLabel),
      Expanded(child: Wrap(spacing: 6, runSpacing: 4, children: choices)),
    ],
  );

  Widget _swatch(
    String label,
    WoodblockSwatch sample,
    bool selected,
    LayoutOptions options,
  ) => Semantics(
    selected: selected,
    child: TextButton.icon(
      style: TextButton.styleFrom(
        backgroundColor: selected ? pine.withValues(alpha: .09) : surface,
        foregroundColor: pine,
        side: BorderSide(color: selected ? pine : border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        padding: const EdgeInsets.symmetric(horizontal: 7),
        minimumSize: const Size(0, 40),
      ),
      icon: CustomPaint(painter: sample, size: const Size.square(22)),
      label: Text(label),
      onPressed: () {
        if (!selected) _adjust(options);
      },
    ),
  );

  Widget _controls(bool narrow) {
    final o = draft.layout;
    final grid = o.gridRows > 0;
    final large = MediaQuery.textScalerOf(context).scale(13) > 16;
    final heading = fieldLabel.copyWith(fontSize: 15, color: pine);
    final fish = _toggle(
      '鱼尾',
      !o.hideFishtails,
      (v) => _adjust(o.copyWith(hideFishtails: !v)),
    );
    final wave = _toggle(
      '篇题波浪线',
      o.titleWave,
      (v) => _adjust(o.copyWith(titleWave: v)),
    );
    return SingleChildScrollView(
      primary: false,
      padding: EdgeInsets.all(narrow ? 16 : 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('版式小样', style: heading),
          const SizedBox(height: 12),
          TemplateStrip(
            selected: draft,
            onApply: _choose,
            imageHeight: narrow ? 44 : 62,
          ),
          if (reader.templates.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('我的模板', style: fieldLabel),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 100),
              child: SingleChildScrollView(
                primary: false,
                child: Wrap(
                  spacing: 6,
                  children: [
                    for (final item in reader.templates.entries)
                      InputChip(
                        label: Text(
                          item.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        tooltip: item.key,
                        selected: _savedName == item.key,
                        onSelected: (_) =>
                            _choose(item.value, savedName: item.key),
                        deleteButtonTooltipMessage: '删除模板「${item.key}」',
                        onDeleted: () => _delete(item.key),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const Divider(height: 36),
          Text('版面细节', style: heading),
          const SizedBox(height: 12),
          ChoiceRow<Punctuation>(
            label: '标点',
            choices: Punctuation.labels,
            shortChoices: Punctuation.shortLabels,
            selected: o.punctuation,
            onChanged: (v) => _adjust(o.copyWith(punctuation: v)),
            touch: narrow,
            minHeight: narrow ? 44 : 32,
          ),
          const SizedBox(height: 10),
          _swatches('版框', [
            for (final edges in FrameEdges.values)
              _swatch(
                edges.label,
                WoodblockSwatch.edges(edges),
                o.edges == edges,
                o.withEdges(edges),
              ),
          ]),
          const SizedBox(height: 4),
          _swatches('版口', [
            for (final black in [false, true])
              _swatch(
                black ? '黑口' : '白口',
                WoodblockSwatch.mouth(black),
                o.blackMouth == black,
                o.copyWith(blackMouth: black),
              ),
          ]),
          const SizedBox(height: 8),
          if (large) ...[
            fish,
            wave,
          ] else
            Row(
              children: [
                Expanded(child: fish),
                const SizedBox(height: 18, child: VerticalDivider(width: 36)),
                Expanded(child: wave),
              ],
            ),
          const Divider(height: 32),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text('留白与字密', style: heading),
              Text(
                grid
                    ? '小字双行 · 字号上限 ${o.fontSize.toStringAsFixed(1)} pt'
                    : '每页 ${o.columns} 栏 · 字号 ${o.fontSize.toStringAsFixed(1)} pt',
                style: detail,
              ),
            ],
          ),
          _toggle(
            '刻本行格',
            grid,
            (enabled) => _adjust(o.copyWith(gridRows: enabled ? 20 : 0)),
          ),
          if (grid) ...[
            _step(
              '半叶行数',
              '右起竖栏',
              '${o.columns} 行',
              o.fitColumns(o.columns - 1),
              o.fitColumns(o.columns + 1),
              narrow,
            ),
            const SizedBox(height: 8),
          ],
          _step(
            grid ? '每行字数' : '每栏字数',
            grid ? '固定字格' : '换算字号',
            '${o.fullCells} 字',
            o.fitCells(o.fullCells - 1),
            o.fitCells(o.fullCells + 1),
            narrow,
          ),
          const SizedBox(height: 8),
          if (grid) ...[
            ChoiceRow<bool>(
              label: '试排',
              choices: const {true: '满行校样', false: '含注示例'},
              selected: _checkGrid,
              onChanged: (v) {
                setState(() {
                  _checkGrid = v;
                  _error = null;
                });
                unawaited(_render());
              },
              touch: narrow,
              minHeight: narrow ? 44 : 32,
            ),
            const SizedBox(height: 8),
            const Text('正文顶格，夹注后从下一整格接排。题名、诗词和注释段另排。', style: detail),
          ] else
            const Text('按满栏汉字换算字号，夹注、标点和诗行另计。', style: detail),
          const SizedBox(height: 12),
          _step(
            '正文天头',
            '上方留白',
            '${o.topMargin} pt',
            o.topMargin > 50
                ? o.copyWith(topMargin: (o.topMargin - 5).clamp(50, 100))
                : null,
            o.topMargin < 100
                ? o.copyWith(topMargin: (o.topMargin + 5).clamp(50, 100))
                : null,
            narrow,
          ),
          const SizedBox(height: 8),
          _step(
            '正文地脚',
            '下方留白',
            '${o.bottomMargin} pt',
            o.bottomMargin > 50
                ? o.copyWith(bottomMargin: (o.bottomMargin - 5).clamp(50, 100))
                : null,
            o.bottomMargin < 100
                ? o.copyWith(bottomMargin: (o.bottomMargin + 5).clamp(50, 100))
                : null,
            narrow,
          ),
        ],
      ),
    );
  }

  String get _label {
    if (_savedName case final name?) return name;
    for (final item in templateSamples.entries) {
      if (item.value.matches(draft)) return item.key;
    }
    return current.matches(draft) ? '打开时的版式' : '自定义';
  }

  Widget _paper() {
    final proof = _proof;
    if (_error case final error?) {
      return Center(
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            children: [
              Text(error, style: detail.copyWith(color: seal)),
              TextButton(
                onPressed: () => _choose(draft, savedName: _savedName),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (proof == null) return const SizedBox.shrink();
    return Semantics(
      image: true,
      label: '《${example.title}》正文示例',
      child: PreviewPaper(
        page: proof.page,
        child: CustomPaint(
          painter: SheetPainter(proof.page, proof.options, widget.fonts),
        ),
      ),
    );
  }

  Widget _preview(bool narrow, bool expanded) {
    final o = draft.layout;
    final heading = Row(
      children: [
        Text('示例 · ${example.title}', style: fieldLabel),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _error != null
                ? '试排失败'
                : _rendering
                ? '正在试排…'
                : _label,
            style: fieldLabel.copyWith(color: _error == null ? pine : seal),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (narrow)
          Icon(expanded ? Icons.expand_less : Icons.expand_more, color: pine),
      ],
    );
    final caption = [
      if (_fullGrid && !_rendering && _error == null && _proof != null)
        gridProofCount(_proof!.page, _proof!.options),
      if (widget.fonts.available(draft.face)) draft.face.label else '回退全字齊楷',
      draft.paper.label,
      o.halfRail ? '半边版心' : '完整版心',
      o.smart ? '智能排版' : '关闭智能',
    ];
    final warnings = _proof?.warnings ?? const <String>[];
    final info = SingleChildScrollView(
      primary: false,
      child: Column(
        crossAxisAlignment: narrow
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Text(
            caption.join(narrow ? '\n' : '  ·  '),
            textAlign: narrow ? TextAlign.start : TextAlign.center,
            style: detail.copyWith(height: narrow ? 1.7 : 1.4),
          ),
          if (!_rendering && _error == null && warnings.isNotEmpty)
            Text(warnings.join('\n'), style: detail.copyWith(color: seal)),
        ],
      ),
    );
    return Material(
      color: desk,
      child: Column(
        children: [
          if (narrow)
            TextButton(
              onPressed: () => setState(() => _showSample = !expanded),
              style: compactButton(touch: true),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: heading,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: heading,
            ),
          if (expanded)
            Expanded(
              child: Padding(
                padding: narrow
                    ? const EdgeInsets.fromLTRB(14, 2, 14, 14)
                    : const EdgeInsets.all(20),
                child: narrow
                    ? Row(
                        spacing: 12,
                        children: [
                          Expanded(flex: 3, child: _paper()),
                          Expanded(flex: 2, child: info),
                        ],
                      )
                    : Column(
                        spacing: 16,
                        children: [
                          Expanded(child: _paper()),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 72),
                            child: info,
                          ),
                        ],
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _header(bool narrow) => Row(
    children: [
      if (!narrow) ...[
        const Icon(Icons.auto_stories_outlined, color: pine, size: 23),
        const SizedBox(width: 10),
      ],
      Expanded(
        child: Wrap(
          spacing: 18,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '古籍版式模板',
              style: fieldLabel.copyWith(fontSize: narrow ? 18 : 20),
            ),
            if (!narrow && MediaQuery.textScalerOf(context).scale(14) <= 17)
              const Text('仅调整正文版式，保留文字处理、封面与题签。', style: detail),
          ],
        ),
      ),
      Tooltip(
        message: '恢复打开时的版式',
        child: TextButton.icon(
          style: compactButton(touch: true),
          onPressed: () => _choose(current),
          icon: const Icon(Icons.restart_alt, size: 18),
          label: const Text('当前版式'),
        ),
      ),
    ],
  );

  Widget _actions(bool iconOnly) => Row(
    children: [
      if (iconOnly)
        IconButton(
          tooltip: '保存为我的模板…',
          onPressed: _save,
          icon: const Icon(Icons.bookmark_add_outlined),
        )
      else
        TextButton.icon(
          style: compactButton(touch: true),
          onPressed: _save,
          icon: const Icon(Icons.bookmark_add_outlined, size: 18),
          label: const Text('保存为我的模板…'),
        ),
      const Spacer(),
      TextButton(
        style: compactButton(touch: true),
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      const SizedBox(width: 8),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: pine),
        onPressed: () => Navigator.pop(context, draft),
        child: const Text('应用版式'),
      ),
    ],
  );

  Widget _body(BuildContext context, BoxConstraints box) {
    if (box.maxWidth >= 760) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _controls(false)),
          const VerticalDivider(width: 1),
          Expanded(child: _preview(false, true)),
        ],
      );
    }
    final open = _showSample ?? box.maxHeight >= 470;
    return Column(
      children: [
        SizedBox(
          height: open ? (box.maxHeight * .39).clamp(120, 260) : 44,
          child: _preview(true, open),
        ),
        const Divider(height: 1),
        Expanded(child: _controls(true)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 784;
    final padding = EdgeInsets.symmetric(
      horizontal: narrow ? 16 : 24,
      vertical: narrow ? 8 : 12,
    );
    return MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: Dialog(
        backgroundColor: surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        insetPadding: const EdgeInsets.all(12),
        constraints: BoxConstraints(
          maxWidth: 940,
          maxHeight: narrow ? double.infinity : 720,
        ),
        child: Column(
          children: [
            Padding(padding: padding, child: _header(narrow)),
            const Divider(height: 1),
            Expanded(child: LayoutBuilder(builder: _body)),
            const Divider(height: 1),
            Padding(
              padding: padding,
              child: LayoutBuilder(
                builder: (context, box) => _actions(
                  box.maxWidth <
                      116 + MediaQuery.textScalerOf(context).scale(196),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
