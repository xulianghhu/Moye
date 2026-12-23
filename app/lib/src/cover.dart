import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'fonts.dart';
import 'reader.dart';
import 'sheet.dart';

String _hex(int rgb) =>
    '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';

class CoverChip extends StatelessWidget {
  const CoverChip({super.key, required this.rgb, required this.paper});

  final int rgb;
  final int paper;

  @override
  Widget build(BuildContext context) => Container(
    width: 30,
    height: 20,
    alignment: Alignment.topLeft,
    decoration: BoxDecoration(
      color: Color(0xff000000 | rgb),
      border: Border.all(color: const Color(0x22000000)),
      borderRadius: BorderRadius.circular(3),
    ),
    child: Container(
      width: 5,
      height: 13,
      margin: const EdgeInsets.only(top: 2, left: 3),
      decoration: BoxDecoration(
        color: Color(0xff000000 | paper),
        border: Border.all(color: const Color(0x66000000), width: .5),
      ),
    ),
  );
}

class CoverPalette extends StatelessWidget {
  const CoverPalette({
    super.key,
    required this.reader,
    required this.fonts,
    required this.touch,
  });

  final Reader reader;
  final BookFonts fonts;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final style = reader.publication.style;
    final color = style.rgb ?? style.scheme.swatch;
    final enabled = !reader.busy && reader.visiblePage != null;
    return LayoutBuilder(
      builder: (context, box) {
        final count = touch ? 4 : 8;
        final width = (box.maxWidth - 3 * (count - 1)) / count;
        return Wrap(
          spacing: 3,
          runSpacing: 6,
          children: [
            for (final scheme in CoverScheme.values)
              _Swatch(
                label: scheme.label,
                width: width,
                rgb: scheme.swatch,
                paper: scheme.slipColor,
                selected: style.rgb == null && style.scheme == scheme,
                onTap: enabled
                    ? () => reader.setStyle(style.withColor(scheme))
                    : null,
              ),
            _Swatch(
              label: '自定义',
              width: width,
              rgb: color,
              selected: style.rgb != null,
              onTap: !enabled
                  ? null
                  : () async {
                      final book = reader.book;
                      final rgb = await showDialog<int>(
                        context: context,
                        builder: (_) => _ColorDialog(color, reader, fonts),
                      );
                      if (context.mounted &&
                          rgb != null &&
                          reader.book == book) {
                        await reader.setStyle(
                          style.withColor(style.scheme, custom: rgb),
                        );
                      }
                    },
            ),
          ],
        );
      },
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.label,
    this.width,
    required this.rgb,
    this.paper = 0xffffff,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final double? width;
  final int rgb;
  final int paper;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      selected: selected,
      child: Tooltip(
        message: '$label · ${_hex(rgb)}',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(
            width: width,
            height: 44,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: selected ? ink : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: CoverChip(rgb: rgb, paper: paper),
                ),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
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
        ),
      ),
    );
  }
}

class _ColorDialog extends StatefulWidget {
  const _ColorDialog(this.color, this.reader, this.fonts);
  final int color;
  final Reader reader;
  final BookFonts fonts;

  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late final _input = TextEditingController(text: _hex(widget.color));
  late HSVColor _hsv = _fromRgb(widget.color);
  late final _proof = _loadCover();
  static const _colors = {
    '湖蓝': 0x2f74ba,
    '朱砂': 0xb83232,
    '松绿': 0x276555,
    '黛青': 0x263f59,
    '绛紫': 0x70425d,
    '赭石': 0x98552d,
  };

  // Rust supplies this book's actual white slip once. Dragging only repaints
  // its background, without reconfiguring the book or queuing page requests.
  Future<BookPage> _loadCover() async {
    final style = widget.reader.publication.style;
    final page = await widget.reader.previewCover(
      style.withColor(style.scheme, custom: widget.color),
    );
    await widget.fonts.preparePreview(page).loading;
    return page;
  }

  static HSVColor _fromRgb(int rgb) =>
      HSVColor.fromColor(Color(0xff000000 | rgb));

  int? get _rgb {
    final hex = _input.text.trim();
    return RegExp(r'^#?[\da-fA-F]{6}$').hasMatch(hex)
        ? int.parse(hex.replaceFirst('#', ''), radix: 16)
        : null;
  }

  void _pick(HSVColor color) {
    setState(() {
      _hsv = color;
      _input.text = _hex(color.toColor().toARGB32() & 0xffffff);
    });
  }

  void _type(String _) {
    setState(() {
      if (_rgb case final rgb?) {
        final color = _fromRgb(rgb);
        _hsv = color.saturation == 0 ? color.withHue(_hsv.hue) : color;
      }
    });
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Widget _slider(
    String label,
    double value,
    List<Color> colors,
    ValueChanged<double> change,
  ) => MergeSemantics(
    child: Row(
      children: [
        Text(label),
        Expanded(
          child: SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: 16,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: colors),
                    border: Border.all(color: const Color(0x24000000)),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                Positioned.fill(
                  child: Slider(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    activeColor: Colors.transparent,
                    inactiveColor: Colors.transparent,
                    thumbColor: Colors.white,
                    value: value,
                    onChanged: change,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _proof,
    builder: (context, snapshot) {
      final rgb = _rgb;
      final page = snapshot.data;
      final narrow = MediaQuery.sizeOf(context).width < 590;
      final apply = page == null || rgb == null
          ? null
          : () => Navigator.pop(context, rgb);
      final proof = SizedBox(
        width: narrow ? 118 : 176,
        height: narrow ? 167 : 249,
        child: page != null
            ? Semantics(
                image: true,
                label:
                    '白签预览：${page.cover!.slip.title} ${page.cover!.slip.author}',
                child: PreviewPaper(
                  page: page,
                  child: CustomPaint(
                    painter: SheetPainter(
                      page,
                      widget.reader.options,
                      widget.fonts,
                      coverRgb: rgb ?? _hsv.toColor().toARGB32() & 0xffffff,
                    ),
                  ),
                ),
              )
            : snapshot.hasError
            ? SingleChildScrollView(child: Text('题签预览失败：${snapshot.error}'))
            : const Center(
                child: CircularProgressIndicator(semanticsLabel: '载入题签'),
              ),
      );
      final controls = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _slider('色相', _hsv.hue / 360, [
            for (var i = 0; i <= 6; i++)
              HSVColor.fromAHSV(1, i * 60.0, 1, 1).toColor(),
          ], (v) => _pick(_hsv.withHue(v * 360))),
          _slider('浓淡', _hsv.saturation, [
            _hsv.withSaturation(0).toColor(),
            _hsv.withSaturation(1).toColor(),
          ], (v) => _pick(_hsv.withSaturation(v))),
          _slider('明暗', _hsv.value, [
            Colors.black,
            _hsv.withValue(1).toColor(),
          ], (v) => _pick(_hsv.withValue(v))),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final color in _colors.entries)
                Expanded(
                  child: _Swatch(
                    label: color.key,
                    rgb: color.value,
                    selected: rgb == color.value,
                    onTap: () => _pick(_fromRgb(color.value)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _input,
            onChanged: _type,
            onSubmitted: (_) => apply?.call(),
            autocorrect: false,
            decoration: InputDecoration(
              labelText: '底色（#RRGGBB）',
              prefixIcon: Icon(
                Icons.circle,
                color: rgb == null
                    ? Colors.transparent
                    : Color(0xff000000 | rgb),
              ),
              errorText: rgb == null ? '请输入六位十六进制颜色，如 #263F59' : null,
              errorMaxLines: 2,
            ),
          ),
        ],
      );

      return AlertDialog(
        title: const Text('自定义底色 · 白签'),
        scrollable: true,
        insetPadding: const EdgeInsets.all(16),
        content: SizedBox(
          width: 510,
          child: narrow
              ? Column(spacing: 12, children: [proof, controls])
              : Row(
                  spacing: 22,
                  children: [
                    proof,
                    Expanded(child: controls),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(onPressed: apply, child: const Text('应用底色')),
        ],
      );
    },
  );
}

typedef SlipEdits = ({String? title, String? author});

class SlipDialog extends StatefulWidget {
  const SlipDialog({super.key, required this.automatic, required this.book});

  final Slip automatic;
  final BookOptions book;

  @override
  State<SlipDialog> createState() => _SlipDialogState();
}

class _SlipDialogState extends State<SlipDialog> {
  final _form = GlobalKey<FormState>();
  late String? _title = widget.book.title;
  late String? _author = widget.book.author;
  late final _name = TextEditingController(
    text: _title ?? widget.automatic.title,
  );
  late final _credit = TextEditingController(
    text: _author ?? widget.automatic.author,
  );

  @override
  void dispose() {
    _name.dispose();
    _credit.dispose();
    super.dispose();
  }

  String? _validate(String? value) {
    if (value == null) return null;
    if (value.runes.any((c) => c < 32 || c >= 127 && c <= 159)) {
      return '题签不能含控制字符';
    }
    return utf8.encode(value).length > 4096 ? '题签文字不能超过 4096 字节' : null;
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, (title: _title, author: _author));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.all(16),
    title: const Text('编辑题签'),
    scrollable: true,
    content: SizedBox(
      width: 430,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 18,
          children: [
            const Text('只改本书封面，不更改书名、作者信息或正文。'),
            TextFormField(
              controller: _name,
              validator: _validate,
              onChanged: (value) => setState(() => _title = value),
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: '封面标题',
                helperText: _title == null || _title!.trim().isEmpty
                    ? '自动 · 清空后使用自动书名'
                    : '手填 · 自动书名：${widget.automatic.title}',
                suffixIcon: IconButton(
                  tooltip: '恢复自动标题',
                  onPressed: _title == null
                      ? null
                      : () => setState(() {
                          _title = null;
                          _name.text = widget.automatic.title;
                        }),
                  icon: const Icon(Icons.restart_alt),
                ),
              ),
            ),
            TextFormField(
              controller: _credit,
              validator: _validate,
              onChanged: (value) => setState(() => _author = value),
              onFieldSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: '封面署名',
                helperText: _author == null
                    ? '自动 · 清空可隐藏署名'
                    : '${_author!.trim().isEmpty ? '已隐藏' : '手填'} · 自动署名：${widget.automatic.author.isEmpty ? '无' : widget.automatic.author}',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '隐藏署名',
                      onPressed: () => setState(() {
                        _author = '';
                        _credit.clear();
                      }),
                      icon: const Icon(Icons.visibility_off_outlined),
                    ),
                    IconButton(
                      tooltip: '恢复自动署名',
                      onPressed: _author == null
                          ? null
                          : () => setState(() {
                              _author = null;
                              _credit.text = widget.automatic.author;
                            }),
                      icon: const Icon(Icons.restart_alt),
                    ),
                  ],
                ),
              ),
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
      FilledButton(onPressed: _submit, child: const Text('应用题签')),
    ],
  );
}
