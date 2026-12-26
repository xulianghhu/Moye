import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'cover.dart';
import 'example.dart';
import 'fonts.dart';
import 'panels.dart';
import 'reader.dart';
import 'sheet.dart';
import 'template_dialog.dart';
import 'templates.dart';
import 'woodblock.dart';

part 'layout_preview.dart';

typedef LayoutResult = ({LayoutOptions layout, BookOptions book});

enum LayoutCategory {
  templates('版式模板', '模板', Icons.auto_stories_outlined),
  margins('纸张与边距', '边距', Icons.crop_free),
  grid('行格与版框', '行格', Icons.view_column_outlined),
  rail('版心与鱼尾', '版心', Icons.vertical_split_outlined),
  type('字体与字号', '字体', Icons.text_fields),
  text('文稿处理', '文稿', Icons.subject),
  stops('句读与标记', '句读', Icons.chat_bubble_outline),
  cover('封面与题签', '封面', Icons.book_outlined),
  paper('背景与纸样', '纸样', Icons.layers_outlined);

  const LayoutCategory(this.label, this.short, this.icon);
  final String label;
  final String short;
  final IconData icon;
}

enum _Source {
  draft('当前稿'),
  grid('满行校样'),
  notes('含注示例');

  const _Source(this.label);
  final String label;
}

class LayoutDetails extends StatefulWidget {
  const LayoutDetails({
    super.key,
    required this.reader,
    required this.fonts,
    this.initialCategory,
  });
  final Reader reader;
  final BookFonts fonts;
  final LayoutCategory? initialCategory;

  @override
  State<LayoutDetails> createState() => _LayoutDetailsState();
}

class _LayoutDetailsState extends State<LayoutDetails> {
  Reader? _trial;
  Reader get trial => _trial!;
  late LayoutCategory _category;
  _Source _source = _Source.draft;
  String? _error;
  bool _previewOnly = false;
  final _activeTab = GlobalKey();
  final _activeNav = GlobalKey();
  BookPage? _original;
  BookPage? _rendered;
  bool _preparing = false;
  List<String> _warnings = const [];
  bool get _busy => trial.busy || _preparing;
  BodyTemplate get _template => BodyTemplate(
    trial.options,
    trial.publication.style.face,
    trial.publication.style.paper,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final copy = await widget.reader.previewLayout();
      if (widget.initialCategory == LayoutCategory.cover &&
          copy.publication.style.cover) {
        await copy.view(BookPart.cover);
      }
      if (!mounted) {
        copy.dispose();
        return;
      }
      _trial = copy;
      _category =
          widget.initialCategory ??
          (MediaQuery.sizeOf(context).width < 700
              ? LayoutCategory.templates
              : LayoutCategory.grid);
      copy.addListener(_refresh);
      _refresh();
      if (widget.initialCategory != null) _revealCategory(true);
    } on Exception catch (error) {
      if (mounted) setState(() => _error = '无法打开试排副本：$error');
    }
  }

  void _refresh() {
    final page = trial.visiblePage;
    if (!_busy &&
        page != null &&
        page.part != BookPart.contents &&
        page != _original) {
      _original = page;
      if (page.part == BookPart.cover ||
          _source == _Source.grid && trial.options.gridRows == 0) {
        _source = _Source.draft;
      }
      unawaited(_prepare(page));
    } else {
      setState(() {});
    }
  }

  Future<void> _prepare(BookPage page) async {
    setState(() {
      _preparing = true;
      _error = null;
      _warnings = const [];
      _rendered = null;
    });
    try {
      if (_source != _Source.draft) {
        page = await trial.previewTemplate(
          _template,
          fullGrid: _source == _Source.grid,
        );
      }
      if (!mounted) return;
      final setup = widget.fonts.preparePreview(page);
      await setup.loading;
      _rendered = page;
      _warnings = setup.warnings;
    } on Exception catch (error) {
      _error = '样页载入失败：$error';
    } finally {
      if (mounted) {
        _preparing = false;
        _refresh();
      } else {
        // Keep the trial alive until previewTemplate closes its sample handle.
        trial.dispose();
      }
    }
  }

  void _selectSource(_Source source) {
    if (_busy || _source == source) return;
    _source = source;
    unawaited(_prepare(_original!));
  }

  @override
  void dispose() {
    _trial?.removeListener(_refresh);
    if (!_preparing) _trial?.dispose();
    super.dispose();
  }

  void _revealCategory(bool forward) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tab = _activeTab.currentContext ?? _activeNav.currentContext;
      if (tab != null) {
        Scrollable.ensureVisible(
          tab,
          alignmentPolicy: forward
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      }
    });
  }

  void _choose(LayoutCategory next) {
    if (_busy || next == _category) return;
    _revealCategory(next.index > _category.index);
    setState(() => _category = next);
    final cover = next == LayoutCategory.cover && trial.publication.style.cover;
    if (cover || trial.part == BookPart.cover) {
      trial.view(cover ? BookPart.cover : BookPart.body);
    } else if (next == LayoutCategory.text || next == LayoutCategory.cover) {
      _selectSource(_Source.draft);
    }
  }

  Future<void> _slip() async {
    final edits = await showDialog<SlipEdits>(
      context: context,
      builder: (_) => SlipDialog(
        automatic: trial.page!.automaticSlip,
        book: trial.publication,
      ),
    );
    if (!mounted || edits == null) return;
    await trial.setSlip(title: edits.title, author: edits.author);
  }

  Future<void> _cover(bool enabled) {
    final style = trial.publication.style.withCover(enabled);
    return enabled
        ? trial.setStyle(style)
        : trial.applyLayout(trial.options, trial.publication.withStyle(style));
  }

  Future<void> _reset() async {
    await trial.resetStyle();
    if (mounted && !trial.failed && _category == LayoutCategory.cover) {
      await trial.view(BookPart.cover);
    }
  }

  Future<void> _delete(String name) async {
    if (await TemplateDialog.delete(context, widget.reader, name) && mounted) {
      setState(() {});
    }
  }

  String? get _chosen {
    final draft = _template;
    return {
      ...widget.reader.templates,
      ...templateSamples,
    }.entries.where((e) => e.value.matches(draft)).firstOrNull?.key;
  }

  Widget _navigation() => Material(
    color: const Color(0xfff6f7f4),
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 10, left: 7),
            child: Text('当前模板', style: detail),
          ),
          Semantics(
            label: '选择正文模板',
            selected: _category == LayoutCategory.templates,
            child: OutlinedButton(
              style: outlineButton(touch: true).copyWith(
                backgroundColor: WidgetStatePropertyAll(
                  _category == LayoutCategory.templates
                      ? const Color(0xffdfebe5)
                      : surface,
                ),
              ),
              onPressed: () => _choose(LayoutCategory.templates),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _chosen ?? '自定义版式',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: fieldLabel.copyWith(fontSize: 15),
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
          ),
          for (final item in LayoutCategory.values.skip(1)) ...[
            if (item == LayoutCategory.margins ||
                item == LayoutCategory.type ||
                item == LayoutCategory.cover)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 26, 0, 9),
                child: Text(switch (item) {
                  LayoutCategory.margins => '版面',
                  LayoutCategory.type => '文字',
                  _ => '装帧',
                }, style: detail),
              ),
            Semantics(
              key: item == _category ? _activeNav : null,
              selected: item == _category,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: item == _category ? pine : muted,
                  backgroundColor: item == _category
                      ? const Color(0xffdfebe5)
                      : null,
                  alignment: Alignment.centerLeft,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                  minimumSize: const Size.fromHeight(48),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: () => _choose(item),
                icon: Icon(item.icon, size: 18),
                label: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: item == _category
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _step(
    String label,
    String value,
    LayoutOptions? less,
    LayoutOptions? more,
  ) {
    Widget button(String action, IconData icon, LayoutOptions? next) =>
        IconButton(
          tooltip: '$action$label',
          style: IconButton.styleFrom(
            foregroundColor: pine,
            minimumSize: const Size.square(44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: Icon(icon, size: 17),
          onPressed: next == null || _busy ? null : () => trial.configure(next),
        );
    const separator = SizedBox(
      height: 22,
      child: VerticalDivider(width: 1, color: Color(0xffcfd8d1)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 9,
      children: [
        Text(label, style: fieldLabel.copyWith(fontSize: 14, color: muted)),
        Container(
          decoration: BoxDecoration(
            color: const Color(0xffeff2ef),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              button('减小', Icons.remove, less),
              separator,
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(value, style: fieldLabel.copyWith(fontSize: 16)),
                ),
              ),
              separator,
              button('增大', Icons.add, more),
            ],
          ),
        ),
      ],
    );
  }

  Widget _switch(String label, bool state, ValueChanged<bool> change) =>
      MergeSemantics(
        child: InkWell(
          onTap: _busy ? null : () => change(!state),
          child: Row(
            children: [
              Expanded(
                child: Text(label, style: fieldLabel.copyWith(fontSize: 16)),
              ),
              Switch.adaptive(
                activeTrackColor: pine,
                value: state,
                onChanged: _busy ? null : change,
              ),
            ],
          ),
        ),
      );

  Widget _sample(
    String label,
    bool selected,
    LayoutOptions options, {
    required bool compact,
    bool mouth = false,
  }) => Expanded(
    child: Semantics(
      selected: selected,
      child: Material(
        color: selected ? const Color(0xffeef5f0) : const Color(0xfffbfbfa),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? pine : border,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: InkWell(
          onTap: _busy ? null : () => trial.configure(options),
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            children: [
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: compact ? 10 : 16,
                  horizontal: compact ? 5 : 10,
                ),
                child: Flex(
                  direction: compact || mouth ? Axis.horizontal : Axis.vertical,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: compact ? 6 : 12,
                  children: [
                    SizedBox(
                      width: compact
                          ? (mouth ? 34 : 26)
                          : mouth
                          ? 60
                          : double.infinity,
                      height: compact ? (mouth ? 44 : 32) : 76,
                      child: FittedBox(
                        child: CustomPaint(
                          size: mouth
                              ? const Size(60, 76)
                              : const Size(100, 76),
                          painter: _BlockSample(
                            mouth ? null : options.edges,
                            options.blackMouth,
                          ),
                        ),
                      ),
                    ),
                    Flexible(
                      flex: compact || mouth ? 1 : 0,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: compact ? 14 : 15,
                            color: selected ? pine : ink,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (selected && (!compact || mouth))
                const Positioned(
                  top: 5,
                  right: 5,
                  child: Icon(Icons.check_circle, color: pine, size: 18),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _frames(bool compact) => Row(
    spacing: compact ? 6 : 8,
    children: [
      for (final e in FrameEdges.values)
        _sample(
          e == FrameEdges.single ? '四周单边' : e.label,
          trial.options.edges == e,
          trial.options.withEdges(e),
          compact: compact,
        ),
    ],
  );

  Widget _settings(bool compact) {
    final o = trial.options;
    final style = trial.publication.style;
    final grid = o.gridRows != 0;
    Widget heading(String text) =>
        Text(text, style: fieldLabel.copyWith(fontSize: 17));
    Widget pair(Widget a, Widget b) => LayoutBuilder(
      builder: (_, box) =>
          box.maxWidth < 280 ||
              box.maxWidth < MediaQuery.textScalerOf(context).scale(210)
          ? Column(spacing: 12, children: [a, b])
          : Row(
              spacing: compact ? 12 : 20,
              children: [
                Expanded(child: a),
                Expanded(child: b),
              ],
            ),
    );
    final chosen = _chosen;
    final controls = switch (_category) {
      LayoutCategory.templates => [
        if (compact)
          Row(
            children: [
              heading('版式模板'),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  chosen ??
                      (grid
                          ? '半叶 ${o.columns} 行 · 每行 ${o.gridRows} 字'
                          : '${o.columns} 栏 · ${o.fontSize.toStringAsFixed(1)} pt'),
                  style: detail.copyWith(fontSize: 13),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        TemplateStrip(
          selected: _template,
          onApply: _busy ? null : trial.applyTemplate,
          imageHeight: compact ? 58 : 76,
        ),
        if (compact) ...[heading('版框'), _frames(true)],
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton.icon(
              style: compactButton(touch: true),
              onPressed: _busy
                  ? null
                  : () => trial.applyTemplate(
                      BodyTemplate(
                        widget.reader.options,
                        widget.reader.publication.style.face,
                        widget.reader.publication.style.paper,
                      ),
                    ),
              icon: const Icon(Icons.history, size: 18),
              label: const Text('打开时的正文版式'),
            ),
            if (compact)
              TextButton.icon(
                style: compactButton(touch: true),
                onPressed: _busy ? null : _save,
                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                label: const Text('保存为模板…'),
              ),
          ],
        ),
        if (widget.reader.templates.isNotEmpty) ...[
          const Divider(),
          heading('我的模板'),
          for (final item in widget.reader.templates.entries)
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    selected: chosen == item.key,
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => trial.applyTemplate(item.value),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.key,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (chosen == item.key)
                            const Icon(Icons.check, size: 18),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '删除模板「${item.key}」',
                  onPressed: _busy ? null : () => _delete(item.key),
                  icon: const Icon(Icons.delete_outline, size: 19),
                ),
              ],
            ),
        ],
        const Text('仅保存正文版式与纸样，不含文稿、简繁和版权页处理、补字、封面或题签。', style: detail),
      ],
      LayoutCategory.grid => [
        _switch(
          '刻本行格',
          grid,
          (v) => trial.configure(o.copyWith(gridRows: v ? 20 : 0)),
        ),
        pair(
          _step(
            grid ? '半叶行数' : '每页栏数',
            '${o.columns} ${grid ? '行' : '栏'}',
            o.fitColumns(o.columns - 1),
            o.fitColumns(o.columns + 1),
          ),
          _step(
            grid ? '每行字数' : '每栏字数',
            '${o.fullCells} 字',
            o.fitCells(o.fullCells - 1),
            o.fitCells(o.fullCells + 1),
          ),
        ),
        if (grid)
          ChoiceRow<_Source>(
            label: '试排',
            choices: {
              for (final source in _Source.values) source: source.label,
            },
            selected: _source,
            onChanged: _busy ? null : _selectSource,
            touch: compact,
            minHeight: compact ? 44 : 34,
          ),
        Text(
          grid ? '正文顶格，夹注双行。题名、诗词和独立注释另排。' : '每栏字数按满栏汉字换算字号。打开刻本行格可固定字格。',
          style: detail,
        ),
        const Divider(),
        heading('版框样式'),
        _frames(compact),
        const Divider(),
        heading('版口'),
        Row(
          spacing: 12,
          children: [
            for (final black in [false, true])
              _sample(
                black ? '黑口' : '白口',
                o.blackMouth == black,
                o.copyWith(blackMouth: black),
                compact: compact,
                mouth: true,
              ),
          ],
        ),
      ],
      LayoutCategory.margins => [
        heading('正文留白'),
        pair(
          _step(
            '天头',
            '${o.topMargin} pt',
            o.topMargin > 50
                ? o.copyWith(topMargin: (o.topMargin - 5).clamp(50, 100))
                : null,
            o.topMargin < 100
                ? o.copyWith(topMargin: (o.topMargin + 5).clamp(50, 100))
                : null,
          ),
          _step(
            '地脚',
            '${o.bottomMargin} pt',
            o.bottomMargin > 50
                ? o.copyWith(bottomMargin: (o.bottomMargin - 5).clamp(50, 100))
                : null,
            o.bottomMargin < 100
                ? o.copyWith(bottomMargin: (o.bottomMargin + 5).clamp(50, 100))
                : null,
          ),
        ),
        const Text(
          '纸面 550 × 778 pt。天头、地脚可调 50–100 pt，印刷目录保留原页码位置。',
          style: detail,
        ),
      ],
      LayoutCategory.rail => [
        ChoiceRow<bool>(
          label: '版心',
          choices: const {false: '完整', true: '半边'},
          selected: o.halfRail,
          onChanged: _busy
              ? null
              : (v) => trial.configure(o.copyWith(halfRail: v)),
          touch: compact,
          minHeight: compact ? 44 : 36,
        ),
        _switch(
          '显示鱼尾',
          !o.hideFishtails,
          (v) => trial.configure(o.copyWith(hideFishtails: !v)),
        ),
        const Text('半边版心在相邻两面合为一条折口，封面不计正背。', style: detail),
      ],
      LayoutCategory.type => [
        heading('正文字体'),
        FacePicker(reader: trial, fonts: widget.fonts, touch: compact),
        _step(
          grid ? '字号上限' : '正文字号',
          '${o.fontSize.toStringAsFixed(1)} pt',
          o.fontSize >= 12.5 ? o.copyWith(fontSize: o.fontSize - .5) : null,
          o.fontSize <= 35.5 && (o.fontSize + .5) * o.columns <= 451
              ? o.copyWith(fontSize: o.fontSize + .5)
              : null,
        ),
        _switch(
          '缺字时尝试其他内置字体',
          trial.publication.supplement,
          trial.setSupplement,
        ),
        if (grid) const Text('刻本行格以字号为上限，字面放不下时会自动缩小。', style: detail),
      ],
      LayoutCategory.text => [
        _switch('智能排版', o.smart, (v) => trial.configure(o.copyWith(smart: v))),
        _switch(
          '简转繁',
          o.traditional,
          (v) => trial.configure(o.copyWith(traditional: v)),
        ),
        _switch(
          '移除版权页',
          o.omitCopyright,
          (v) => trial.configure(o.copyWith(omitCopyright: v)),
        ),
        const Text('转换和过滤只改变排印，不改原字。请核对专名与多义字。正文模板不保存简繁和版权页选项。', style: detail),
        if (o.omitCopyright)
          Text(
            widget.reader.draft != null
                ? '手编稿不跳过文字'
                : trial.copyrightNotice ?? '只跳过明确识别的独立版权页或章节',
            style: detail,
          ),
      ],
      LayoutCategory.stops => [
        ChoiceRow<Punctuation>(
          label: '标点',
          choices: Punctuation.labels,
          shortChoices: Punctuation.shortLabels,
          selected: o.punctuation,
          onChanged: _busy
              ? null
              : (v) => trial.configure(o.copyWith(punctuation: v)),
          touch: compact,
          minHeight: compact ? 44 : 36,
        ),
        _switch(
          '篇题波浪线',
          o.titleWave,
          (v) => trial.configure(o.copyWith(titleWave: v)),
        ),
        const Text('要标专名、写眉批或调行款，请回到预览，点「校对与批注」后选字。', style: detail),
      ],
      LayoutCategory.cover => [
        _switch('自动封面', style.cover, _cover),
        if (style.cover) ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              heading('封面配色'),
              TextButton.icon(
                style: compactButton(touch: true),
                onPressed: _busy ? null : _slip,
                icon: const Icon(Icons.edit_outlined, size: 17),
                label: const Text('编辑题签'),
              ),
            ],
          ),
          CoverPalette(reader: trial, fonts: widget.fonts, touch: true),
        ],
        const Text('封面和题签只应用于本稿，不存入正文模板。', style: detail),
      ],
      LayoutCategory.paper => [
        heading('书页背景'),
        PaperPicker(reader: trial, touch: true),
        const Text('目录与正文使用同一张底图。', style: detail),
      ],
    };
    return IgnorePointer(
      ignoring: _preparing,
      child: ListView(
        primary: false,
        key: ValueKey(_category),
        padding: EdgeInsets.all(compact ? 16 : 28),
        children: [
          if (!compact) ...[
            Text(
              _category.label,
              style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 28),
          ],
          for (final child in controls) ...[
            child,
            SizedBox(height: compact ? 12 : 20),
          ],
        ],
      ),
    );
  }

  Widget _preview(bool compact) {
    return _ProofView(
      trial: trial,
      source: _source,
      fonts: widget.fonts,
      page: _rendered,
      compact: compact,
      expanded: _previewOnly,
      warnings: _warnings,
      error: _error,
      onRetry: () => _prepare(_original!),
      onReturn: () => _selectSource(_Source.draft),
    );
  }

  Future<void> _save() async {
    final name = await TemplateDialog.save(context, widget.reader, _template);
    if (mounted && name != null) setState(() {});
  }

  void _apply() => Navigator.pop<LayoutResult>(context, (
    layout: trial.options,
    book: trial.publication,
  ));

  bool get _canApply => !_busy && !trial.failed && _error == null;

  Widget _header(bool compact) => SizedBox(
    height: compact ? 54 : 66,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Image.asset(
                  'assets/book/InkLeaf.png',
                  width: compact ? 30 : 36,
                  height: compact ? 30 : 36,
                ),
                const SizedBox(width: 10),
                Flexible(
                  flex: compact ? 1 : 0,
                  child: const FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '墨叶',
                      style: TextStyle(
                        fontFamily: 'Songti SC',
                        color: pine,
                        fontSize: 23,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                if (!compact) ...[
                  const SizedBox(height: 22, child: VerticalDivider(width: 36)),
                  Expanded(
                    child: Text(
                      widget.reader.book!.title,
                      style: const TextStyle(color: muted, fontSize: 15),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (compact) ...[
            Flexible(
              child: TextButton.icon(
                style: compactButton(touch: true),
                onPressed: () => setState(() => _previewOnly = !_previewOnly),
                icon: Icon(
                  _previewOnly ? Icons.fullscreen_exit : Icons.fullscreen,
                  size: 18,
                ),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(_previewOnly ? '继续调整' : '实时预览'),
                ),
              ),
            ),
            IconButton(
              tooltip: '恢复默认',
              onPressed: _busy ? null : _reset,
              icon: const Icon(Icons.restart_alt),
            ),
            IconButton(
              tooltip: '保存为模板…',
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.bookmark_add_outlined),
            ),
          ] else ...[
            _title,
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _busy ? null : _reset,
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('恢复默认'),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );

  static const _title = Text(
    '详细排版',
    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
  );

  Widget _tabs() => Row(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) {
            final min = MediaQuery.textScalerOf(context).scale(30) + 20;
            final count = (box.maxWidth / min).floor().clamp(
              1,
              LayoutCategory.values.length,
            );
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final item in LayoutCategory.values)
                    SizedBox(
                      width: box.maxWidth / count,
                      child: Semantics(
                        key: item == _category ? _activeTab : null,
                        selected: item == _category,
                        child: TextButton(
                          style:
                              compactButton(
                                touch: true,
                                color: item == _category ? pine : muted,
                              ).copyWith(
                                backgroundColor: WidgetStatePropertyAll(
                                  item == _category
                                      ? const Color(0xffdfebe5)
                                      : null,
                                ),
                              ),
                          onPressed: _busy ? null : () => _choose(item),
                          child: Text(item.short, semanticsLabel: item.label),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      PopupMenuButton<LayoutCategory>(
        tooltip: '切换排版分类',
        icon: const Icon(Icons.expand_more),
        enabled: !_busy,
        onSelected: _choose,
        itemBuilder: (_) => [
          for (final item in LayoutCategory.values)
            CheckedPopupMenuItem(
              value: item,
              checked: _category == item,
              child: Text(item.label),
            ),
        ],
      ),
    ],
  );

  Widget _sheet() => Material(
    color: surface,
    borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                style: compactButton(touch: true, color: muted),
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              const Flexible(
                child: FittedBox(fit: BoxFit.scaleDown, child: _title),
              ),
              TextButton(
                style: compactButton(touch: true),
                onPressed: _canApply ? _apply : null,
                child: const Text('应用'),
              ),
            ],
          ),
        ),
        const Divider(height: 1, indent: 14, endIndent: 14),
        _tabs(),
        Expanded(child: _settings(true)),
      ],
    ),
  );

  Widget _mobile(BoxConstraints box) {
    if (_previewOnly) return _preview(true);
    if (box.maxWidth >= 550 && box.maxHeight < 490) {
      return Row(
        children: [
          Expanded(flex: 4, child: _preview(true)),
          Expanded(flex: 6, child: _sheet()),
        ],
      );
    }
    return Column(
      children: [
        SizedBox(
          height: (box.maxHeight * (box.maxHeight >= 740 ? .55 : .49)).clamp(
            0,
            (box.maxHeight - 182).clamp(0, double.infinity),
          ),
          child: _preview(true),
        ),
        Expanded(child: _sheet()),
      ],
    );
  }

  Widget _desktop(double width) => Column(
    children: [
      Expanded(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (width * .17).clamp(172, 245),
              child: _navigation(),
            ),
            const VerticalDivider(width: 1),
            SizedBox(
              width: (width * .35).clamp(350, 530),
              child: _settings(false),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: _preview(false)),
          ],
        ),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16),
        child: Row(
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.bookmark_add_outlined, size: 19),
              label: const Text('保存为模板…'),
            ),
            const Spacer(),
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            const SizedBox(width: 14),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(134, 44)),
              onPressed: _canApply ? _apply : null,
              child: const Text('应用版式'),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => MediaQuery.removeViewInsets(
    context: context,
    removeBottom: true,
    child: Dialog.fullscreen(
      backgroundColor: surface,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            if (_trial == null) {
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      if (_error == null)
                        const CircularProgressIndicator()
                      else
                        Text(_error!, style: const TextStyle(color: seal)),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ),
              );
            }
            final compact = box.maxWidth < 900 || box.maxHeight < 420;
            return Column(
              children: [
                _header(compact),
                const Divider(height: 1),
                if (trial.failed)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: box.maxHeight * .15),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Text(
                        trial.message!,
                        style: const TextStyle(color: seal),
                      ),
                    ),
                  ),
                Expanded(
                  child: compact
                      ? ColoredBox(
                          color: desk,
                          child: LayoutBuilder(
                            builder: (_, box) => _mobile(box),
                          ),
                        )
                      : _desktop(box.maxWidth),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
