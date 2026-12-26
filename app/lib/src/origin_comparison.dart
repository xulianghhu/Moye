import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'collation_dialog.dart';
import 'files.dart' show isManuscript;
import 'fonts.dart';
import 'illustration_dialog.dart';
import 'opening_text.dart';
import 'panels.dart'
    show ChoiceRow, border, compactButton, detail, ink, muted, pine, seal;
import 'reader.dart';
import 'sheet.dart';

const _desk = Color(0xfff4f3ee);
const _tray = Color(0xffeeede7);
const _sage = Color(0xffe3eee8);
const _heading = TextStyle(color: ink, fontWeight: FontWeight.w600);

enum _Mode { text, scan, versions }

class OriginComparison extends StatelessWidget {
  const OriginComparison({
    super.key,
    required this.reader,
    required this.fonts,
    required this.onClose,
  });

  final Reader reader;
  final BookFonts fonts;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Material(
    color: _desk,
    child: ListenableBuilder(
      listenable: reader,
      builder: (context, _) {
        final page = reader.visiblePage;
        if (reader.edition != null ||
            page == null ||
            page.part != BookPart.body) {
          return _Message(
            reader.edition != null ? '保版成书没有可对照的重排正文。' : '请打开可重排正文，再进行对照。',
            actions: [
              if (reader.edition == null && page != null)
                TextButton(
                  onPressed: reader.busy
                      ? null
                      : () => reader.view(BookPart.body),
                  child: const Text('查看正文'),
                ),
              TextButton(onPressed: onClose, child: const Text('退出对照')),
            ],
          );
        }
        return _Pages(
          key: ObjectKey(reader.selected),
          reader: reader,
          page: page,
          fonts: fonts,
          onClose: onClose,
        );
      },
    ),
  );
}

class _Pages extends StatefulWidget {
  const _Pages({
    super.key,
    required this.reader,
    required this.page,
    required this.fonts,
    required this.onClose,
  });

  final Reader reader;
  final BookPage page;
  final BookFonts fonts;
  final VoidCallback onClose;

  @override
  State<_Pages> createState() => _PagesState();
}

class _PagesState extends State<_Pages> {
  Reader get reader => widget.reader;
  BookPage get page => widget.page;
  final _scanZoom = TransformationController();
  final _bodyZoom = TransformationController();
  final _scanView = GlobalKey();
  final _bodyView = GlobalKey();
  final _versions = GlobalKey<CollationPanelState>();
  late _Mode _mode = page.origins.isEmpty ? _Mode.text : _Mode.scan;
  bool get _text => _mode == _Mode.text;
  bool _showSource = true;
  Future<List<OpeningParagraph>>? _opening;
  int? _block;
  ScanOrigin? _fixed;
  ScanOrigin? get _origin =>
      _mode == _Mode.scan ? _fixed ?? page.origins[_block] : null;
  Future<void>? _fonts;
  MemoryImage? _image;
  String? _error;
  bool _reading = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _followPage();
    _syncImage(null);
  }

  @override
  void didUpdateWidget(_Pages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != page) {
      final previous = _mode == _Mode.scan
          ? _fixed ?? oldWidget.page.origins[_block]
          : null;
      if (oldWidget.page.index == page.index) _fixed = null;
      _followPage();
      _syncImage(previous);
    } else if (oldWidget.fonts != widget.fonts) {
      _fonts = widget.fonts.preparePreview(page).loading;
    }
  }

  @override
  void dispose() {
    _image?.evict();
    _scanZoom.dispose();
    _bodyZoom.dispose();
    super.dispose();
  }

  void _followPage() {
    _opening = null;
    _fonts = widget.fonts.preparePreview(page).loading;
    _bodyZoom.value = Matrix4.identity();
    final anchor = reader.originBlock;
    _block =
        (_text || page.origins.isNotEmpty) &&
            page.glyphs.any((g) => g.source.block == anchor)
        ? anchor
        : _text
        ? page.glyphs.firstOrNull?.source.block
        : page.origins.values.firstOrNull?.block;
  }

  Future<void> _switchMode(_Mode next) async {
    if (reader.busy || _mode == next) return;
    final versions = _versions.currentState;
    if (versions != null && !await versions.confirmLeave()) return;
    if (!mounted || reader.busy) return;
    final previous = _origin;
    setState(() {
      _mode = next;
      _fixed = null;
      _showSource = true;
      if (_text) {
        _block ??= page.glyphs.firstOrNull?.source.block;
      } else if (next == _Mode.scan && page.origins.isEmpty) {
        _block = null;
      }
      _syncImage(previous);
    });
  }

  void _syncImage(ScanOrigin? previous) {
    final origin = _origin;
    if (previous?.scan == origin?.scan && previous?.digest == origin?.digest) {
      return;
    }
    _image?.evict();
    _image = null;
    _error = null;
    _reading = false;
    _scanZoom.value = Matrix4.identity();
    if (origin?.scan != null) {
      _read(origin!);
    } else {
      _request++;
    }
  }

  Future<void> _read(ScanOrigin origin, {bool pick = false}) async {
    final request = ++_request;
    bool current() => mounted && request == _request;
    _reading = true;
    try {
      final image = await readOriginPreview(
        reader,
        origin,
        current: current,
        pick: pick,
      );
      if (!current() || image == null) return;
      _image = image;
      _error = null;
    } on FormatException catch (error) {
      if (current()) _error = error.message;
    } finally {
      if (current()) setState(() => _reading = false);
    }
  }

  void _select(int block) {
    if (reader.busy || reader.visiblePage != page) return;
    final previous = _origin;
    setState(() {
      _block = block;
      _syncImage(previous);
    });
  }

  void _chooseOrigin(ScanOrigin origin) {
    if (!mounted || reader.busy || page.origins[origin.block] != origin) return;
    _pointTo(origin.block);
  }

  void _pointTo(int block) {
    _select(block);
    // A different source can start outside the magnified viewport. Keep the
    // user's scale and reveal its first printed line, never a guessed scan box.
    final scale = _bodyZoom.value.getMaxScaleOnAxis();
    if (scale <= 1) return;
    final size = (_bodyView.currentContext ?? _scanView.currentContext)?.size;
    final glyph = page.glyphs
        .where((g) => g.source.block == block && !_bounds(g).isEmpty)
        .firstOrNull;
    if (size == null || glyph == null) return;
    final fit = applyBoxFit(
      BoxFit.contain,
      Size(page.width, page.height),
      size,
    );
    final sheet = Alignment.center.inscribe(
      fit.destination,
      Offset.zero & size,
    );
    final point =
        sheet.topLeft + _bounds(glyph).center * (sheet.width / page.width);
    final offset = size.center(Offset.zero) - point * scale;
    _bodyZoom.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(
        offset.dx.clamp(size.width * (1 - scale), 0.0),
        offset.dy.clamp(size.height * (1 - scale), 0.0),
        0,
      );
  }

  void _link() {
    final previous = _origin;
    setState(() {
      _fixed = _fixed == null ? previous : null;
      _syncImage(previous);
    });
  }

  SourceSpan? get _selection {
    if (page.standalonePlate) return page.plates.first.spec.anchor;
    final glyph = page.glyphs
        .where((g) => g.source.block == _block)
        .firstOrNull;
    if (glyph == null) return null;
    return (
      start: glyph.source,
      end: (block: glyph.source.block, byte: glyph.endByte),
    );
  }

  Future<void> _edit(SourceSpan span) async {
    final before = page;
    await showOrigin(context, reader, before, selection: span);
    if (!mounted || before != page || _image != null || _reading) return;
    final origin = _origin;
    if (origin?.digest != null &&
        reader.scanBookmark(origin!.digest!) != null) {
      _read(origin);
      setState(() {});
    }
  }

  bool _canTurn(int delta) {
    final index = page.index + delta;
    final total = reader.progress.total;
    return !reader.busy && index >= 0 && (total == null || index < total);
  }

  void _turn(int delta) {
    if (_canTurn(delta) && reader.visiblePage == page) {
      reader.goTo(page.index + delta);
    }
  }

  String _excerpt(int? block) => page.glyphs
      .where((g) => g.source.block == block && !g.hidden)
      .map((g) => page.displayText(g.text))
      .join()
      .trim();

  String _label(ScanOrigin origin) =>
      origin.folio != null && origin.scan != null
      ? '${origin.label} · 书影第 ${origin.scan! + 1} 页'
      : origin.label;

  Widget _source() {
    final origins = pageOrigins(page, _block);
    final origin = _origin;
    final label = origin == null
        ? (_block == null ? '未标原叶' : '本段未标原叶')
        : _label(origin);
    if (_fixed != null ||
        origins.isEmpty ||
        origins.length == 1 && origin != null) {
      return Tooltip(
        message: label,
        child: _line(_fixed == null ? label : '已固定 · $label'),
      );
    }
    return PopupMenuButton<ScanOrigin>(
      tooltip: '切换本页出处',
      enabled: !reader.busy,
      initialValue: origin,
      onSelected: _chooseOrigin,
      itemBuilder: (_) => [
        for (final o in origins)
          PopupMenuItem(
            value: o,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_label(o)),
                _line(_excerpt(o.block), style: detail),
              ],
            ),
          ),
      ],
      child: Row(
        children: [
          Flexible(child: _line(label, style: _heading)),
          const Icon(Icons.expand_more, size: 18),
        ],
      ),
    );
  }

  Widget _scan() {
    final origin = _origin;
    if (origin == null) {
      if (page.glyphs.isEmpty && !page.standalonePlate) {
        return const _Message('本页没有正文出处。');
      }
      return _Message(
        _block != null
            ? '本段没有原叶记录，可标记卷叶。'
            : page.standalonePlate
            ? '本页是入版插图，没有原叶记录。'
            : '本页没有原叶记录。\n在重排页点选正文，可手动标记卷叶。',
      );
    }
    if (origin.scan == null) {
      return _Message('${origin.label}\n仅标记了卷叶，没有关联书影。');
    }
    if (_reading) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '读取书影'),
      );
    }
    Widget unavailable(String message) => _Message(
      message,
      actions: [
        if (Platform.isMacOS)
          TextButton.icon(
            onPressed: reader.busy
                ? null
                : () {
                    _read(origin, pick: true);
                    setState(() {});
                  },
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('重新关联本机书影'),
          ),
      ],
    );
    final image = _image;
    if (image == null) return unavailable(_error ?? '未能读取书影。');
    return PageGestures(
      key: _scanView,
      transform: _scanZoom,
      onTurn: _turn,
      child: Center(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            boxShadow: [BoxShadow(color: Color(0x26000000), blurRadius: 14)],
          ),
          child: Image(
            image: image,
            fit: BoxFit.contain,
            semanticLabel: '原件书影第 ${origin.scan! + 1} 页',
            errorBuilder: (_, _, _) => unavailable('无法解码本机书影，请重选原件。'),
          ),
        ),
      ),
    );
  }

  Widget _openingText() {
    if (page.glyphs.isEmpty) {
      return _Message(
        page.standalonePlate ? '本页为独占图版，请翻到正文页查看原文。' : '本页没有正文段落，请翻页查看原文。',
      );
    }
    return FutureBuilder<List<OpeningParagraph>>(
      key: ObjectKey(page),
      future: _opening ??= reader.openingText(page),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _Message(
            '无法载入原文：${snapshot.error}',
            actions: [
              TextButton(
                onPressed: reader.busy
                    ? null
                    : () => setState(() => _opening = null),
                child: const Text('重试'),
              ),
            ],
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: CircularProgressIndicator(semanticsLabel: '读取原文'),
          );
        }
        return OpeningText(
          paragraphs: snapshot.requireData,
          block: _block,
          onSelect: _pointTo,
        );
      },
    );
  }

  Widget _body() {
    final loading = _fonts;
    if (loading == null) return _paper();
    return FutureBuilder<void>(
      future: loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _Message(
            '字库载入失败：${snapshot.error}',
            actions: [
              TextButton(
                onPressed: () => setState(() {
                  _fonts = widget.fonts.preparePreview(page).loading;
                }),
                child: const Text('重试'),
              ),
            ],
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        return _paper();
      },
    );
  }

  Widget _paper() => PageGestures(
    key: _bodyView,
    transform: _bodyZoom,
    onTurn: _turn,
    child: PreviewPaper(
      page: page,
      child: LayoutBuilder(
        builder: (context, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (tap) {
            final point = tap.localPosition * (page.width / box.maxWidth);
            final blocks = {
              for (final g in page.glyphs)
                if (_bounds(g).contains(point)) g.source.block,
            };
            if (blocks.length == 1) _select(blocks.single);
          },
          child: Semantics(
            label: '正文第 ${page.index + 1} 页，${page.sourceText}',
            child: CustomPaint(
              painter: SheetPainter(page, reader.options, widget.fonts),
              foregroundPainter: _BlockHighlight(page, _block),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _arrow(int delta, bool wide) => _button(
    delta < 0 ? '上一正文页' : '下一正文页',
    delta < 0 ? Icons.chevron_left : Icons.chevron_right,
    _canTurn(delta) ? () => _turn(delta) : null,
    wide,
  );

  IconData get _linkIcon =>
      _fixed == null && _origin?.scan != null ? Icons.link : Icons.link_off;

  Widget _linkButton(bool wide) => _button(
    _image == null
        ? '没有可固定的书影'
        : _fixed == null
        ? '关闭联动定位，固定书影'
        : '恢复联动定位',
    _linkIcon,
    _image == null || reader.busy ? null : _link,
    wide,
  );

  Widget _zoom(bool scan, bool wide) {
    final controller = scan ? _scanZoom : _bodyZoom;
    final label = scan ? '原书影' : '重排页';
    final enabled = !scan || _image != null;
    void zoom(double value) {
      final size = (scan ? _scanView : _bodyView).currentContext?.size;
      if (size != null) zoomAt(controller, size, value);
    }

    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, matrix, _) {
        final scale = matrix.getMaxScaleOnAxis();
        final value = '${(scale * 100).round()}%';
        if (!wide) {
          return PopupMenuButton<double>(
            enabled: enabled,
            tooltip: '$label缩放',
            onSelected: zoom,
            itemBuilder: (_) => [
              for (final factor in [1.0, 1.5, 2.0, 3.0, 4.0])
                PopupMenuItem(
                  value: factor,
                  child: Text(
                    factor == 1 ? '适合窗口' : '${(factor * 100).round()}%',
                  ),
                ),
            ],
            child: SizedBox.square(
              dimension: 44,
              child: Center(
                child: scale == 1
                    ? Icon(Icons.zoom_in, color: enabled ? pine : border)
                    : FittedBox(child: Text(value)),
              ),
            ),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _button(
              '缩小$label',
              Icons.zoom_out,
              enabled && scale > 1 ? () => zoom(scale / 1.25) : null,
              wide,
            ),
            TextButton(
              style: compactButton().copyWith(
                textStyle: WidgetStatePropertyAll(
                  Theme.of(context).textTheme.labelMedium,
                ),
              ),
              onPressed: enabled ? () => zoom(1) : null,
              child: SizedBox(
                width: 48,
                child: FittedBox(fit: BoxFit.scaleDown, child: Text(value)),
              ),
            ),
            _button(
              '放大$label',
              Icons.zoom_in,
              enabled && scale < 4 ? () => zoom(scale * 1.25) : null,
              wide,
            ),
          ],
        );
      },
    );
  }

  String get _number => '${page.index + 1} / ${reader.progress.total ?? '…'}';
  String get _sourceName => _text ? '原文段落' : '原书影';
  IconData get _sourceIcon =>
      _text ? Icons.article_outlined : Icons.image_outlined;
  String get _basis {
    final path = reader.selected?.path;
    return path == null || isManuscript(path) || reader.draft != null
        ? '以本次打开的文字为准'
        : '本次导入时提取的文字';
  }

  Widget _header(bool scan, bool wide) {
    final selection = _selection;
    final chapter = scan ? -1 : reader.currentChapter;
    return SizedBox(
      height: wide ? 56 : 50,
      child: Row(
        children: [
          if (wide) ...[
            Icon(scan ? _sourceIcon : Icons.menu_book_outlined, size: 19),
            const SizedBox(width: 7),
            Text(scan ? _sourceName : '重排页', style: _heading),
            const SizedBox(height: 17, child: VerticalDivider(width: 26)),
          ],
          if (scan && _text)
            Expanded(child: _line(_basis, style: detail))
          else if (scan) ...[
            Expanded(child: _source()),
            if (selection != null && !reader.showingExample && _fixed == null)
              _button(
                _origin?.folio == null ? '标记原叶' : '编辑原叶',
                Icons.edit_outlined,
                reader.busy || _reading ? null : () => _edit(selection),
                wide,
              ),
          ] else ...[
            Expanded(
              child: _line(
                chapter < 0
                    ? reader.book!.title
                    : reader.outline[chapter].title,
              ),
            ),
            if (wide) _arrow(-1, wide),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(_number, style: _heading),
              ),
            ),
            if (wide) _arrow(1, wide),
          ],
          if (!wide && (!scan || !_text)) _zoom(scan, wide),
        ],
      ),
    );
  }

  Widget _pane(bool scan, bool wide) => Container(
    color: wide && scan ? _tray : _desk,
    padding: EdgeInsets.fromLTRB(
      wide ? 24 : 14,
      0,
      wide ? 24 : 14,
      wide ? 20 : 10,
    ),
    child: Column(
      children: [
        _header(scan, wide),
        Expanded(
          key: scan ? const ValueKey('source') : const ValueKey('reflow'),
          child: !scan
              ? _body()
              : _text
              ? KeyedSubtree(key: _scanView, child: _openingText())
              : _scan(),
        ),
      ],
    ),
  );

  Widget _switcher() => Container(
    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: const Color(0xffe5e8e1),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        for (final scan in [true, false])
          Expanded(
            child: Semantics(
              selected: _showSource == scan,
              child: TextButton.icon(
                style: compactButton(touch: true).copyWith(
                  textStyle: WidgetStatePropertyAll(
                    Theme.of(context).textTheme.labelLarge,
                  ),
                  backgroundColor: WidgetStatePropertyAll(
                    _showSource == scan ? pine : Colors.transparent,
                  ),
                  foregroundColor: WidgetStatePropertyAll(
                    _showSource == scan ? Colors.white : muted,
                  ),
                ),
                onPressed: () => setState(() => _showSource = scan),
                icon: Icon(scan ? _sourceIcon : Icons.menu_book_outlined),
                label: _line(scan ? _sourceName : '重排页'),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _footer(bool wide) {
    final excerpt = _excerpt(_block);
    final status = _text
        ? '正文第 ${page.index + 1} 页${_block == null ? '' : ' · 现第 ${_block! + 1} 段'}'
        : _fixed != null
        ? '书影已固定 · 正文第 ${page.index + 1} 页'
        : _origin == null
        ? '正文第 ${page.index + 1} 页 · 无对应书影'
        : excerpt.isEmpty
        ? _origin!.label
        : excerpt;
    return Container(
      height: wide ? 54 : 48,
      padding: EdgeInsets.symmetric(horizontal: wide ? 18 : 4),
      decoration: BoxDecoration(
        color: wide ? Colors.white : _desk,
        border: wide ? const Border(top: BorderSide(color: border)) : null,
      ),
      child: Row(
        children: [
          if (wide && _text)
            const Text('点选段落或竖排文字定位', style: detail)
          else if (wide)
            _zoom(true, wide)
          else
            _arrow(-1, wide),
          Expanded(
            child: Center(
              child: Container(
                decoration: BoxDecoration(
                  color: wide ? _sage : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.only(right: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (wide || _text)
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: Icon(_text ? Icons.link : _linkIcon, size: 17),
                      )
                    else
                      _linkButton(false),
                    Flexible(
                      child: Tooltip(
                        message: _origin?.scan == null
                            ? status
                            : '按原件整页对照，重排页按段标示',
                        child: _line(
                          status,
                          style: const TextStyle(
                            color: pine,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (wide) _zoom(false, wide) else _arrow(1, wide),
        ],
      ),
    );
  }

  Widget _tabs(bool wide) => Material(
    color: Colors.white,
    child: Row(
      children: [
        if (wide) const SizedBox(width: 44),
        Expanded(
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 5),
              constraints: const BoxConstraints(maxWidth: 336),
              child: ChoiceRow<_Mode>(
                label: wide ? '对照方式' : '',
                choices: const {
                  _Mode.text: '原文',
                  _Mode.scan: '书影',
                  _Mode.versions: '版本',
                },
                selected: _mode,
                touch: !wide,
                minHeight: wide ? 32 : 42,
                onChanged: reader.busy ? null : _switchMode,
              ),
            ),
          ),
        ),
        _button('退出对照', Icons.close, () {
          final versions = _versions.currentState;
          if (versions == null) {
            widget.onClose();
          } else {
            versions.close();
          }
        }, wide),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 760 && box.maxWidth >= box.maxHeight;
      return Column(
        children: [
          _tabs(wide),
          const Divider(height: 1),
          if (reader.failed)
            _line(reader.message!, style: const TextStyle(color: seal)),
          if (_mode == _Mode.versions)
            Expanded(
              child: reader.selected == null
                  ? const _Message('请先将甲本加入排印队列。')
                  : CollationPanel(
                      reader,
                      reader.selected!,
                      key: _versions,
                      onClose: widget.onClose,
                    ),
            )
          else ...[
            Expanded(
              child: wide
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        Row(
                          children: [
                            Expanded(child: _pane(true, true)),
                            const VerticalDivider(width: 1),
                            Expanded(child: _pane(false, true)),
                          ],
                        ),
                        if (_image != null)
                          Material(
                            color: Colors.white,
                            elevation: 2,
                            shape: const CircleBorder(
                              side: BorderSide(color: border),
                            ),
                            child: _linkButton(true),
                          ),
                      ],
                    )
                  : _pane(_showSource, false),
            ),
            if (!wide) _switcher(),
            _footer(wide),
          ],
        ],
      );
    },
  );
}

Widget _line(String value, {TextStyle? style}) =>
    Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);

Widget _button(
  String label,
  IconData icon,
  VoidCallback? onPressed,
  bool wide,
) => IconButton(
  tooltip: label,
  onPressed: onPressed,
  icon: Icon(icon, size: wide ? 20 : 22),
  style: IconButton.styleFrom(
    foregroundColor: pine,
    minimumSize: Size.square(wide ? 36 : 44),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  ),
);

class _Message extends StatelessWidget {
  const _Message(this.message, {this.actions = const []});
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.image_search_outlined, color: muted, size: 30),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted, height: 1.6),
          ),
          ...actions,
        ],
      ),
    ),
  );
}

Rect _bounds(Glyph g) => g.hidden || g.advance <= 0 || g.text.trim().isEmpty
    ? Rect.zero
    : Rect.fromLTWH(g.x - g.fontSize / 2, g.y, g.fontSize, g.advance);

// A scan origin belongs to a block, not a column or a rectangle on the scan.
class _BlockHighlight extends CustomPainter {
  const _BlockHighlight(this.page, this.block);
  final BookPage page;
  final int? block;

  @override
  void paint(Canvas canvas, Size size) {
    if (block == null) return;
    canvas.save();
    canvas.scale(size.width / page.width, size.height / page.height);
    final fill = Paint()..color = pine.withValues(alpha: .12);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..color = pine.withValues(alpha: .42);
    void draw(Rect rect) {
      final shape = RRect.fromRectAndRadius(
        rect.inflate(1),
        const Radius.circular(4),
      );
      canvas.drawRRect(shape, fill);
      canvas.drawRRect(shape, stroke);
    }

    Rect? run;
    for (final glyph in page.glyphs) {
      if (glyph.source.block != block) continue;
      final rect = _bounds(glyph);
      if (rect.isEmpty) continue;
      if (run != null &&
          run.center.dx == rect.center.dx &&
          (run.bottom - rect.top).abs() < 1) {
        run = run.expandToInclude(rect);
      } else {
        if (run != null) draw(run);
        run = rect;
      }
    }
    if (run != null) draw(run);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BlockHighlight oldDelegate) =>
      oldDelegate.page != page || oldDelegate.block != block;
}
