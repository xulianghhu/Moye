import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'cover.dart';
import 'files.dart' show mobile;
import 'fonts.dart';
import 'name_dialog.dart';
import 'reader.dart';
import 'template_dialog.dart';
import 'templates.dart';

const pine = Color(0xff1c4a42);
const ink = Color(0xff1e2926);
const muted = Color(0xff5c635e);
const seal = Color(0xffad402b);
const noticeColor = Color(0xff426674);
const savedColor = Color(0xff17683f);
const progressColor = Color(0xff265d91);
const surface = Colors.white;
const border = Color(0xffe0e3e1);
const desk = Color(0xfff9f8f3);
const fieldLabel = TextStyle(
  color: ink,
  fontSize: 13,
  fontWeight: FontWeight.w600,
);
const detail = TextStyle(color: muted, fontSize: 12);

Color messageColor(MessageKind? kind) => switch (kind) {
  MessageKind.notice => noticeColor,
  MessageKind.saved => savedColor,
  MessageKind.failure => seal,
  MessageKind.neutral || null => muted,
};

Text feedbackText(Reader reader, {TextStyle style = const TextStyle()}) =>
    Text.rich(
      TextSpan(
        children: [
          for (final part in reader.messageParts)
            TextSpan(
              text: part.text,
              style: TextStyle(color: messageColor(part.kind)),
            ),
        ],
      ),
      style: style.copyWith(color: messageColor(reader.messageKind)),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );

ButtonStyle compactButton({Color color = pine, bool touch = false}) =>
    TextButton.styleFrom(
      foregroundColor: color,
      disabledForegroundColor: color.withValues(alpha: .42),
      padding: EdgeInsets.symmetric(horizontal: touch ? 8 : 4),
      minimumSize: touch ? const Size(44, 44) : const Size(0, 24),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: TextStyle(
        fontSize: touch ? 14 : 13,
        fontWeight: FontWeight.w500,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );

ButtonStyle outlineButton({bool touch = false}) => OutlinedButton.styleFrom(
  foregroundColor: pine,
  side: const BorderSide(color: border),
  minimumSize: Size(0, touch ? 44 : 32),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  padding: const EdgeInsets.symmetric(horizontal: 13),
  textStyle: TextStyle(fontSize: touch ? 14 : 13, fontWeight: FontWeight.w500),
);

class ChoiceRow<T extends Object> extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.label,
    required this.choices,
    this.shortChoices,
    required this.selected,
    required this.onChanged,
    this.touch = false,
    this.minHeight,
  });

  final String label;
  final Map<T, String> choices;
  final Map<T, String>? shortChoices;
  final T selected;
  final ValueChanged<T>? onChanged;
  final bool touch;
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    Widget option(T value, String fullLabel) {
      final active = selected == value;
      final short = shortChoices?[value];
      final button = TextButton(
        style: TextButton.styleFrom(
          foregroundColor: active ? Colors.white : pine,
          backgroundColor: active ? pine : Colors.transparent,
          disabledBackgroundColor: active
              ? pine.withValues(alpha: .45)
              : Colors.transparent,
          disabledForegroundColor: active ? Colors.white : muted,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          padding: const EdgeInsets.symmetric(horizontal: 3),
          minimumSize: Size(0, minHeight ?? (touch ? 44 : 24)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: TextStyle(
            fontSize: touch ? 14 : 13,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        onPressed: onChanged == null
            ? null
            : () {
                if (!active) onChanged!(value);
              },
        child: Semantics(
          selected: active,
          child: Text(short ?? fullLabel, semanticsLabel: fullLabel),
        ),
      );
      return Expanded(
        child: short == null
            ? button
            : Tooltip(
                message: fullLabel,
                excludeFromSemantics: true,
                child: button,
              ),
      );
    }

    return Row(
      spacing: 10,
      children: [
        Text(label, style: fieldLabel),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: const Color(0xffe4ebe6),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xffdae3dd), width: .5),
            ),
            child: Row(
              children: [
                for (final entry in choices.entries)
                  option(entry.key, entry.value),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

Widget _picker<T extends Enum>({
  required String tooltip,
  required T value,
  required List<T> choices,
  required String Function(T) label,
  required bool Function(T) available,
  required ValueChanged<T>? onChanged,
  required bool touch,
  String? selectedLabel,
}) => PopupMenuButton<T>(
  tooltip: tooltip,
  enabled: onChanged != null,
  initialValue: value,
  position: PopupMenuPosition.under,
  borderRadius: BorderRadius.circular(7),
  color: surface,
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
  onSelected: (next) {
    if (next != value) onChanged?.call(next);
  },
  itemBuilder: (context) => [
    for (final choice in choices)
      CheckedPopupMenuItem(
        value: choice,
        checked: choice == value,
        enabled: available(choice),
        height: touch ? 48 : 40,
        child: Text(label(choice)),
      ),
  ],
  child: Ink(
    height: touch ? 44 : 32,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: const Color(0xffeeefed),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Row(
      children: [
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              selectedLabel ?? label(value),
              style: TextStyle(
                fontSize: touch ? 15 : 13,
                color: !available(value)
                    ? noticeColor
                    : onChanged == null
                    ? muted
                    : ink,
              ),
            ),
          ),
        ),
        const Icon(Icons.unfold_more, size: 16),
      ],
    ),
  ),
);

class FacePicker extends StatelessWidget {
  const FacePicker({
    super.key,
    required this.reader,
    required this.fonts,
    this.touch = false,
  });

  final Reader reader;
  final BookFonts fonts;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final face = reader.publication.style.face;
    return _picker<BodyFace>(
      tooltip: '正文字体（题签固定全字齊楷）',
      value: face,
      choices: BodyFace.values,
      available: fonts.available,
      label: (choice) =>
          fonts.available(choice) ? choice.label : '${choice.label} · 缺字库',
      selectedLabel: fonts.available(face) ? null : '${face.label} · 回退楷体',
      onChanged: !reader.busy && reader.page != null ? reader.setFace : null,
      touch: touch,
    );
  }
}

class PaperPicker extends StatelessWidget {
  const PaperPicker({super.key, required this.reader, required this.touch});

  final Reader reader;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final selected = reader.publication.style.paper;
    final enabled = !reader.busy && reader.page != null;
    return PaletteGrid(
      touch: touch,
      children: [
        for (final paper in BodyPaper.values)
          PaletteSwatch.paper(
            paper: paper,
            showLabel: touch,
            selected: selected == paper,
            onTap: enabled ? () => reader.setPaper(paper) : null,
          ),
      ],
    );
  }
}

class FormatPicker extends StatelessWidget {
  const FormatPicker({super.key, required this.reader, this.touch = false});

  final Reader reader;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final batch = !mobile && reader.queue.length > 1;
    final edition = reader.edition;
    return _picker<BookFormat>(
      tooltip: '输出格式',
      value: reader.format,
      choices: BookFormat.values,
      available: (choice) => batch || choice.unavailableReason(edition) == null,
      label: (choice) => switch (choice) {
        _ when !batch && choice.unavailableReason(edition) != null =>
          '${choice.label} 不可用',
        BookFormat.pdf => 'PDF',
        BookFormat.epub => batch || edition == null ? 'EPUB 固定版' : 'EPUB 图版',
        BookFormat.html => 'HTML 仿真翻页书',
      },
      onChanged: reader.busy ? null : reader.setFormat,
      touch: touch,
    );
  }
}

class LayoutSummary extends StatelessWidget {
  const LayoutSummary({super.key, required this.reader, this.narrow = false});

  final Reader reader;
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final options = reader.options;
    final style = reader.publication.style;
    final summary = [
      if (narrow && !mobile) '${style.coverLabel}｜${style.paper.label}',
      options.punctuation.label,
      options.halfRail ? '半边版心' : '完整版心',
      if (narrow && mobile && style.paper != BodyPaper.none) style.paper.label,
      options.traditional ? '简转繁' : '保留原字',
      options.omitCopyright ? '移除版权页' : '保留版权页',
    ].join(' · ');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.circle, size: 7, color: pine),
        const SizedBox(width: 8),
        Flexible(
          child: Tooltip(
            message: reader.copyrightNotice ?? summary,
            child: Text(summary, style: detail),
          ),
        ),
      ],
    );
  }
}

enum _LayoutGroup { typography, paper, marks, processing }

class TemplateStrip extends StatelessWidget {
  const TemplateStrip({
    super.key,
    required this.selected,
    required this.onApply,
    this.imageHeight = 44,
  });

  final BodyTemplate selected;
  final ValueChanged<BodyTemplate>? onApply;
  final double imageHeight;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      spacing: 5,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in templateSamples.entries)
          Expanded(child: _sample(item.key, item.value)),
      ],
    ),
  );

  Widget _sample(String name, BodyTemplate template) {
    final selected = template.matches(this.selected);
    final layout = template.layout;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onApply != null,
      child: Tooltip(
        message:
            '${layout.columns} 栏 · ${layout.fontSize} pt · ${template.face.label} · ${template.paper.label}\n'
            '仅套用正文版式，保留文字处理与封面',
        child: Material(
          clipBehavior: Clip.antiAlias,
          color: selected ? pine : surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(
              color: selected ? pine : border,
              width: selected ? 2 : 1,
            ),
          ),
          child: InkWell(
            onTap: onApply == null ? null : () => onApply!(template),
            child: Column(
              children: [
                Ink.image(
                  image: AssetImage('assets/templates/$name.png'),
                  height: imageHeight,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                ),
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        name,
                        textAlign: TextAlign.center,
                        style: detail.copyWith(
                          color: selected ? surface : ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LayoutPanel extends StatefulWidget {
  const LayoutPanel({
    super.key,
    required this.reader,
    required this.fonts,
    required this.onChange,
    this.selectionAnchor,
    this.expanded = true,
    this.onToggle,
  });

  final Reader reader;
  final BookFonts fonts;
  final ValueChanged<LayoutOptions> onChange;
  final Source? selectionAnchor;
  final bool expanded;
  final VoidCallback? onToggle;

  @override
  State<LayoutPanel> createState() => _LayoutPanelState();
}

class _LayoutPanelState extends State<LayoutPanel> {
  _LayoutGroup? _group = _LayoutGroup.typography;
  final _sections = {
    for (final group in _LayoutGroup.values) group: GlobalKey(),
  };

  Reader get reader => widget.reader;
  BookFonts get fonts => widget.fonts;
  ValueChanged<LayoutOptions> get onChange => widget.onChange;
  bool get touch => widget.onToggle == null;
  bool get desktop => !touch && !mobile;
  bool get expanded => widget.expanded;
  bool get enabled =>
      !reader.busy && (reader.visiblePage != null || reader.edition != null);

  void _revealGroup(_LayoutGroup group) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final section = _sections[group]!.currentContext;
      if (section != null && _group == group) {
        // In a short viewport, show the samples first, not the old scroll offset.
        Scrollable.ensureVisible(section);
      }
    });
  }

  void _showGroup(_LayoutGroup? group) {
    setState(() => _group = group);
    if (!expanded) widget.onToggle!();
    if (group != null) _revealGroup(group);
  }

  void _togglePanel() {
    if (!desktop || expanded || reader.edition != null) {
      widget.onToggle!();
    } else {
      _showGroup(
        reader.book == null && reader.failed
            ? _LayoutGroup.processing
            : _group ?? _LayoutGroup.typography,
      );
    }
  }

  Future<void> _template(BuildContext context) async {
    final entry = reader.selected;
    final choice = await showDialog<BodyTemplate>(
      context: context,
      builder: (_) => TemplateDialog(reader: reader, fonts: fonts),
    );
    if (choice != null &&
        context.mounted &&
        entry == reader.selected &&
        enabled) {
      await reader.applyTemplate(choice, at: widget.selectionAnchor);
    }
  }

  Future<void> _name(BuildContext context) async {
    final page = reader.page;
    if (page == null) return;
    final change = await showDialog<NameChange>(
      context: context,
      builder: (_) => NameDialog(page: page),
    );
    if (change != null && context.mounted && reader.page == page && enabled) {
      await reader.setName(change.range, change.enabled);
    }
  }

  Future<void> _editSlip(BuildContext context) async {
    final entry = reader.selected;
    final slip = reader.edition?.automaticSlip ?? reader.page?.automaticSlip;
    if (entry == null || slip == null) return;
    final edits = await showDialog<SlipEdits>(
      context: context,
      builder: (_) => SlipDialog(automatic: slip, book: entry.publication),
    );
    if (edits != null && context.mounted && entry == reader.selected) {
      await reader.setSlip(title: edits.title, author: edits.author);
    }
  }

  Future<void> _applyToQueue(BuildContext context) async {
    final entry = reader.selected;
    if (entry == null) return;
    final changes = entry.isEdition
        ? '只将《${entry.title}》的“自动封面”和“封面配色”用于整个队列，不改各书的排版和书页背景。'
        : '将《${entry.title}》的排版、书页背景和封面样式用于普通文稿，'
              '${reader.options.traditional ? '开启简转繁，请核对专名与多义字' : '关闭简转繁'}。'
              '${reader.options.omitCopyright ? '移除版权页：仅跳过明确识别的独立页或章节，不改原件' : '保留版权页'}。'
              '墨叶成书只采用“自动封面”和“封面配色”。';
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('统一 ${reader.queue.length} 份文稿的样式？'),
        content: Text('$changes\n\n各书题签文字、阅读位置和校改分别保留；样式改变的文稿需重新生成，不覆盖旧成品。'),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('应用到全部'),
          ),
        ],
      ),
    );
    if (apply == true && context.mounted && entry == reader.selected) {
      await reader.applyStyleToQueue();
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = reader.publication.style;
    final edition = reader.edition;
    final largeText =
        desktop && MediaQuery.textScalerOf(context).scale(13) > 16;
    final combination = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        if (style.cover)
          PaletteChip(
            rgb: style.rgb ?? style.scheme.swatch,
            slip: style.rgb == null ? style.scheme.slipColor : 0xffffff,
          ),
        Text(style.coverLabel, style: style.cover ? fieldLabel : detail),
        if (!touch && edition == null) ...[
          const SizedBox(height: 16, child: VerticalDivider(width: 4)),
          PaletteChip.paper(style.paper),
          Text(style.paper.label, style: fieldLabel),
        ],
      ],
    );
    Widget field(String label, Widget picker) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Text(label, style: fieldLabel),
          picker,
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: switch ((touch, desktop)) {
        (true, _) => 12,
        (_, false) => 10,
        _ => largeText ? 4 : 8,
      },
      children: [
        Row(
          spacing: touch ? 12 : 18,
          children: [
            if (edition == null)
              field(
                '正文字体',
                FacePicker(reader: reader, fonts: fonts, touch: touch),
              )
            else
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        spacing: 5,
                        children: [
                          const Icon(
                            Icons.lock_outline,
                            size: 16,
                            color: noticeColor,
                          ),
                          Text(
                            '墨叶成书 · 仅调整封面',
                            style: fieldLabel.copyWith(color: noticeColor),
                          ),
                        ],
                      ),
                    ),
                    Text(switch ((edition.hadCover, style.cover)) {
                      (true, true) => '另存时替换原封面',
                      (false, true) => '另存时新增封面',
                      (true, false) => '另存时去除原封面',
                      (false, false) => '沿用原书无封面',
                    }, style: detail),
                  ],
                ),
              ),
            field('输出格式', FormatPicker(reader: reader, touch: touch)),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!desktop)
                    combination
                  else
                    Tooltip(
                      message: edition == null ? '打开封面与纸张' : '打开封面设置',
                      child: TextButton(
                        style: compactButton(),
                        onPressed: () => _showGroup(_LayoutGroup.paper),
                        child: combination,
                      ),
                    ),
                  if (style.cover)
                    TextButton.icon(
                      style: compactButton(touch: touch),
                      onPressed: enabled && reader.selected != null
                          ? () => _editSlip(context)
                          : null,
                      label: const Text('编辑题签'),
                      icon: const Icon(Icons.edit_outlined, size: 16),
                    ),
                ],
              ),
            ),
            if (!touch)
              Semantics(
                expanded: expanded,
                child: OutlinedButton.icon(
                  style: outlineButton(),
                  onPressed: _togglePanel,
                  icon: const Icon(Icons.tune, size: 17),
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 5,
                    children: [
                      const Text('更多配置'),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (edition != null) ...[
          if (!edition.canRender && style.cover)
            const Text(Edition.noPreview, style: detail),
          Text(
            edition.canExportEpub
                ? 'PDF 保留原页；图版 EPUB 的正文为图片，不能选取文字。'
                : Edition.noEpub,
            style: detail,
          ),
        ] else if (!expanded)
          LayoutSummary(reader: reader),
        if (touch)
          _advanced(context)
        else if (expanded)
          Flexible(
            child: Material(
              color: desktop ? surface : const Color(0xfff6f8f5),
              borderRadius: BorderRadius.circular(9),
              child: SingleChildScrollView(
                primary: desktop ? false : null,
                padding: desktop
                    ? EdgeInsets.zero
                    : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: _advanced(context),
              ),
            ),
          ),
      ],
    );
  }

  Widget _section(
    _LayoutGroup group,
    IconData icon,
    String title,
    String summary,
    List<Widget> children,
  ) {
    final open = _group == group;
    return Column(
      key: _sections[group],
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          expanded: open,
          child: Material(
            color: open ? const Color(0xffeaf1ed) : surface,
            child: InkWell(
              onTap: () => _showGroup(open ? null : group),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(icon, size: 17, color: pine),
                    Text(
                      title,
                      style: fieldLabel.copyWith(color: open ? pine : ink),
                    ),
                    Expanded(
                      child: Tooltip(
                        message: summary,
                        excludeFromSemantics: true,
                        child: Text(
                          summary,
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: detail.copyWith(color: open ? pine : muted),
                        ),
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(spacing: 5, children: children),
          ),
      ],
    );
  }

  Widget _advanced(BuildContext context) {
    final o = reader.options;
    final style = reader.publication.style;
    Widget control(String label, Widget child, {String? hint}) => Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(child: Text(label, style: fieldLabel)),
        if (hint != null && touch) Text(hint, style: detail),
        child,
      ],
    );
    final compact = !touch && MediaQuery.textScalerOf(context).scale(12) <= 13;
    Widget pair(Widget left, Widget right) => touch || (desktop && !compact)
        ? Column(spacing: 10, children: [left, right])
        : Row(
            children: [
              Expanded(child: left),
              const SizedBox(height: 16, child: VerticalDivider(width: 40)),
              Expanded(child: right),
            ],
          );
    Widget stepper(
      String label,
      String value,
      LayoutOptions? less,
      LayoutOptions? more,
    ) {
      Widget change(IconData icon, String tip, LayoutOptions? next) => Tooltip(
        message: tip,
        child: TextButton(
          style: compactButton(touch: touch),
          onPressed: enabled && next != null ? () => onChange(next) : null,
          child: Icon(icon, size: touch ? 18 : 16),
        ),
      );
      return control(
        label,
        DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: border),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              change(Icons.remove, '减小$label', less),
              SizedBox(
                width: touch
                    ? 62
                    : desktop
                    ? MediaQuery.textScalerOf(context).scale(52)
                    : 52,
                child: Text(
                  value,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: touch ? 14 : 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              change(Icons.add, '增大$label', more),
            ],
          ),
        ),
      );
    }

    Widget toggle(
      String label,
      bool value,
      ValueChanged<bool> change, {
      String? hint,
      bool allowRetry = false,
    }) {
      final button = Semantics(
        label: label,
        child: Switch.adaptive(
          activeTrackColor: pine,
          value: value,
          onChanged: enabled || (allowRetry && !reader.busy) ? change : null,
        ),
      );
      return control(
        label,
        touch
            ? button
            : SizedBox(
                width: 44,
                height: 25,
                child: FittedBox(fit: BoxFit.fill, child: button),
              ),
        hint: hint,
      );
    }

    final conversion = Tooltip(
      message: '离线简转繁，不修改原稿和手填题签。请核对专名与多义字。',
      child: toggle(
        '简转繁',
        o.traditional,
        (v) => onChange(o.copyWith(traditional: v)),
        hint: '请核对专名与多义字',
      ),
    );
    final copyright = Tooltip(
      message: '只在预览和导出时跳过明确识别的独立版权页或章节，不修改原件。',
      child: toggle(
        '移除版权页',
        o.omitCopyright,
        (v) => onChange(o.copyWith(omitCopyright: v)),
        hint: reader.copyrightNotice?.split('，').first ?? '仅独立页，不改原件',
        allowRetry: o.omitCopyright && reader.selected?.path != null,
      ),
    );
    final smart = toggle(
      '智能排版',
      o.smart,
      (v) => onChange(o.copyWith(smart: v)),
    );
    final cover = toggle('自动封面', style.cover, (v) async {
      await reader.setStyle(style.withCover(v));
      if (mounted && desktop && v) _revealGroup(_LayoutGroup.paper);
    });
    final punctuation = ChoiceRow<Punctuation>(
      label: '标点',
      choices: Punctuation.labels,
      shortChoices: compact ? Punctuation.shortLabels : null,
      selected: o.punctuation,
      touch: touch,
      onChanged: enabled ? (v) => onChange(o.copyWith(punctuation: v)) : null,
    );
    final rail = ChoiceRow<bool>(
      label: '版心',
      choices: const {false: '完整版心', true: '半边版心'},
      shortChoices: compact ? const {false: '完整', true: '半边'} : null,
      selected: o.halfRail,
      touch: touch,
      onChanged: enabled ? (v) => onChange(o.copyWith(halfRail: v)) : null,
    );
    final canApply = !mobile && reader.queue.length > 1;
    Widget palette(String title, Widget grid) {
      final heading = Text(title, style: fieldLabel);
      if (touch ||
          MediaQuery.textScalerOf(context).scale(13) > (desktop ? 19.5 : 18)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 5,
          children: [heading, grid],
        );
      }
      return Row(
        spacing: 10,
        children: [
          heading,
          Expanded(child: grid),
        ],
      );
    }

    final template = TextButton.icon(
      style: compactButton(touch: touch),
      onPressed: enabled ? () => _template(context) : null,
      icon: const Icon(Icons.auto_stories_outlined, size: 17),
      label: const Text('古籍版式模板…'),
    );
    final names = TextButton.icon(
      style: compactButton(touch: touch),
      onPressed: enabled && reader.part == BookPart.body && reader.page != null
          ? () => _name(context)
          : null,
      icon: const Icon(Icons.format_underlined, size: 17),
      label: const Text('专名直线…'),
    );
    final wave = FilterChip(
      label: const Text('篇题波浪线'),
      selected: o.titleWave,
      onSelected: enabled ? (v) => onChange(o.copyWith(titleWave: v)) : null,
    );
    final size = o.fontSize.toStringAsFixed(1);
    final dimensions = pair(
      stepper(
        '每页栏数',
        '${o.columns} 栏',
        o.columns > 1 ? o.copyWith(columns: o.columns - 1) : null,
        o.columns < 16 && (o.columns + 1) * o.fontSize <= 451
            ? o.copyWith(columns: o.columns + 1)
            : null,
      ),
      stepper(
        '正文字号',
        '$size pt',
        o.fontSize >= 12.5 ? o.copyWith(fontSize: o.fontSize - .5) : null,
        o.fontSize <= 35.5 && o.columns * (o.fontSize + .5) <= 451
            ? o.copyWith(fontSize: o.fontSize + .5)
            : null,
      ),
    );
    final palettes = [
      if (style.cover)
        palette(
          '封面配色',
          CoverPalette(reader: reader, fonts: fonts, touch: touch),
        ),
      if (reader.edition == null)
        palette('书页背景', PaperPicker(reader: reader, touch: touch)),
    ];
    final actions = SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: canApply ? WrapAlignment.spaceBetween : WrapAlignment.end,
        children: [
          if (canApply)
            TextButton(
              style: compactButton(touch: touch),
              onPressed: enabled ? () => _applyToQueue(context) : null,
              child: const Text('统一队列样式…'),
            ),
          TextButton.icon(
            style: compactButton(touch: touch),
            onPressed: enabled ? reader.resetStyle : null,
            label: Text(reader.edition == null ? '恢复默认排版' : '恢复默认封面'),
            icon: const Icon(Icons.restart_alt, size: 16),
          ),
        ],
      ),
    );
    if (!desktop || reader.edition != null) {
      return Column(
        key: desktop ? _sections[_LayoutGroup.paper] : null,
        mainAxisSize: MainAxisSize.min,
        spacing: touch ? 12 : 6,
        children: [
          if (reader.edition != null) ...[
            cover,
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('目录、正文和书签沿用原版。如需重排或校改，请添加原始文稿。', style: detail),
            ),
          ] else ...[
            Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [template, names, wave],
            ),
            if (touch) ...[
              conversion,
              copyright,
              Row(
                children: [
                  Expanded(child: smart),
                  const SizedBox(
                    width: 18,
                    height: 16,
                    child: VerticalDivider(),
                  ),
                  Expanded(child: cover),
                ],
              ),
            ] else ...[
              pair(smart, conversion),
              pair(copyright, cover),
            ],
            if (compact) pair(punctuation, rail) else ...[punctuation, rail],
            dimensions,
          ],
          if (!touch && palettes.isNotEmpty)
            const Divider(height: 1, color: border),
          ...palettes,
          if (!touch) const Divider(height: 1, color: border),
          actions,
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Material(
          color: const Color(0xfff6f8f5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
            side: const BorderSide(color: border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _section(
                _LayoutGroup.typography,
                Icons.text_fields,
                '文字排版',
                '${o.columns} 栏 · $size pt · ${o.punctuation.label} · ${o.halfRail ? '半边' : '完整'}版心',
                [
                  TemplateStrip(
                    selected: BodyTemplate(o, style.face, style.paper),
                    onApply: enabled
                        ? (t) => reader.applyTemplate(
                            t,
                            at: widget.selectionAnchor,
                          )
                        : null,
                  ),
                  dimensions,
                  if (compact)
                    pair(punctuation, rail)
                  else ...[
                    punctuation,
                    rail,
                  ],
                  Align(alignment: Alignment.centerRight, child: template),
                ],
              ),
              const Divider(),
              _section(
                _LayoutGroup.paper,
                Icons.layers_outlined,
                '封面与纸张',
                '${style.coverLabel}｜${style.paper.label}',
                [cover, ...palettes],
              ),
              const Divider(),
              _section(
                _LayoutGroup.marks,
                Icons.gesture,
                '篇题与标记',
                o.titleWave ? '篇题波浪线已开' : '篇题波浪线已关',
                [
                  Wrap(
                    spacing: 18,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [wave, names],
                  ),
                ],
              ),
              const Divider(),
              _section(
                _LayoutGroup.processing,
                Icons.fact_check_outlined,
                '文稿处理',
                '${o.smart ? '智能排版' : '关闭智能'} · ${o.traditional ? '简转繁' : '保留原字'} · ${o.omitCopyright ? '移除版权页' : '保留版权页'}',
                [smart, conversion, copyright],
              ),
            ],
          ),
        ),
        actions,
      ],
    );
  }
}

class BookmarkDialog extends StatefulWidget {
  const BookmarkDialog({super.key, required this.book, required this.current});

  final OpenBook book;
  final int current;

  @override
  State<BookmarkDialog> createState() => _BookmarkDialogState();
}

class _BookmarkDialogState extends State<BookmarkDialog> {
  static const _height = 48.0;
  List<EditionBookmark>? get _original => widget.book.edition?.outline;
  int get _count => _original?.length ?? widget.book.outline.length;
  late final _scroll = ScrollController(
    initialScrollOffset:
        (widget.current > 1 ? widget.current - 1 : 0) * _height,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400, maxHeight: 500),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(_original == null ? '校本书签' : '原书书签'),
            subtitle: Text(
              _original == null ? '朱印小节仅供跳转，不印入目录' : '按原书正文页码跳转，不含封面和目录',
              style: detail,
            ),
            trailing: IconButton(
              tooltip: '关闭书签',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ),
          const Divider(),
          Flexible(
            child: SizedBox(
              height: _height * _count,
              child: ListView.builder(
                controller: _scroll,
                itemExtent: _height,
                itemCount: _count,
                itemBuilder: (context, i) {
                  final mark = _original?[i];
                  final chapter = mark == null ? widget.book.outline[i] : null;
                  final level = mark?.level ?? chapter!.level;
                  return ListTile(
                    contentPadding: EdgeInsets.only(
                      left: 18 + (level - 1).clamp(0, 5) * 14.0,
                      right: 12,
                    ),
                    selected: widget.current == i,
                    selectedTileColor: pine.withValues(alpha: .08),
                    leading: chapter?.bookmarkOnly == true
                        ? const Icon(Icons.bookmark, size: 17, color: seal)
                        : const Icon(Icons.menu_book, size: 17, color: pine),
                    minLeadingWidth: 18,
                    title: Text(
                      mark?.title ?? chapter!.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: mark == null
                        ? null
                        : Text('第 ${mark.index + 1} 页', style: detail),
                    onTap: () => Navigator.pop(context, i),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );
}

class PageLinks extends StatelessWidget {
  const PageLinks({
    super.key,
    required this.reader,
    required this.page,
    required this.activate,
  });

  final Reader reader;
  final BookPage page;
  final bool Function(BookPage) activate;

  @override
  Widget build(BuildContext context) {
    if (reader.edition?.canRender == false) return const SizedBox.expand();
    final entries = page.part == BookPart.contents
        ? reader.outline
        : const <Chapter>[];
    final current = entries.isEmpty ? -1 : reader.currentChapter;
    final overview = page.isContentsOverview;
    // A volume's lower hit box contains only the red folio or pending label.
    final headings = overview
        ? page.glyphs.followedBy(page.decorations.where((g) => g.vermilion))
        : page.glyphs;
    final areas = <Widget>[];
    void add(
      Rect rect,
      String label,
      VoidCallback action, {
      bool selected = false,
      String? hint,
    }) {
      areas.add(
        Positioned.fromRect(
          rect: rect,
          child: Semantics(
            container: true,
            sortKey: OrdinalSortKey(areas.length.toDouble()),
            button: true,
            label: label,
            hint: hint,
            selected: selected,
            child: Tooltip(
              message: overview && hint != null ? '$label · $hint' : label,
              excludeFromSemantics: true,
              child: InkWell(
                onTap: reader.busy
                    ? null
                    : () {
                        if (activate(page)) action();
                      },
              ),
            ),
          ),
        ),
      );
    }

    void heading(Rect rect, String hint, ValueChanged<Chapter?> follow) {
      // Only the non-bookmark entries have corresponding printed blocks.
      final glyph = headings
          .where((g) => rect.contains(Offset(g.x, g.y)))
          .firstOrNull;
      final i = (glyph?.source.block ?? 0) - 1;
      final chapter = i >= 0 && i < entries.length ? entries[i] : null;
      add(
        rect,
        chapter?.title ?? (glyph != null ? reader.book!.title : hint),
        () => follow(chapter),
        hint: hint,
        selected: chapter != null && current == i,
      );
    }

    for (final link in page.links.where((l) => l.part == BookPart.body)) {
      if (page.original != null) {
        add(
          link.rect,
          '正文第 ${link.index + 1} 页',
          () => reader.goTo(link.index),
        );
        continue;
      }
      heading(
        link.rect,
        '正文第 ${link.index + 1} 页',
        (chapter) =>
            chapter == null ? reader.goTo(link.index) : reader.jump(chapter),
      );
    }
    for (final link in page.pendingLinks) {
      heading(link.rect, '待排，点按定位正文', (_) => reader.followPending(link));
    }
    for (final link in page.links.where((l) => l.part != BookPart.body)) {
      if (overview && link.part == BookPart.contents && link.index > 0) {
        heading(
          link.rect,
          '进入分目，目录第 ${link.index + 1} 页',
          (_) => reader.loadOutline(link.index),
        );
        continue;
      }
      add(
        link.rect,
        '${link.part.label}第 ${link.index + 1} 页',
        () => link.part == BookPart.contents
            ? reader.loadOutline(link.index)
            : reader.view(link.part),
      );
    }
    for (final link in page.noteLinks) {
      add(
        link.rect,
        link.definition ? '返回原文注号' : '前往注释',
        () => reader.followNote(link),
        selected: reader.noteTarget == link.source.start,
      );
    }
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox(
        width: page.width,
        height: page.height,
        child: Material(
          type: MaterialType.transparency,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Stack(children: areas),
          ),
        ),
      ),
    );
  }
}

class EditorDialog extends StatefulWidget {
  const EditorDialog({super.key, this.initial});
  final Manuscript? initial;

  @override
  State<EditorDialog> createState() => _EditorDialogState();
}

class _EditorDialogState extends State<EditorDialog> {
  late final _title = TextEditingController(text: widget.initial?.title);
  late final _author = TextEditingController(text: widget.initial?.author);
  late final _body = TextEditingController(text: widget.initial?.text);
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _title.dispose();
    _author.dispose();
    _body.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    final title = _title.text.trim();
    Navigator.pop(
      context,
      Manuscript(
        title: title.isEmpty ? '未题名' : title,
        author: _author.text.trim(),
        text: _body.text,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.all(16),
    scrollable: true,
    title: Text(widget.initial == null ? '新建文稿' : '编辑文稿'),
    content: SizedBox(
      width: 520,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            TextField(
              controller: _title,
              decoration: const InputDecoration(labelText: '书名'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _author,
              decoration: const InputDecoration(labelText: '作者（可选）'),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _body,
              minLines: 6,
              maxLines: 12,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '正文',
                alignLabelWithHint: true,
                helperText: '每行一段，以 # 加空格标记标题，最多六级。\n编辑仅在本次会话中保留，不修改原件。',
                helperMaxLines: 4,
              ),
              validator: (value) =>
                  value == null || value.trim().isEmpty ? '请先输入正文' : null,
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('排印预览')),
    ],
  );
}
