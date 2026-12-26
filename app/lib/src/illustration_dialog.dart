import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'files.dart';
import 'panels.dart';
import 'reader.dart';
import 'scan.dart' show pickScanSource;

Future<void> editPlate(
  BuildContext context,
  Reader reader,
  BookPage page,
  SourceSpan range,
) => showDialog<void>(
  context: context,
  builder: (_) => _PlateDialog(reader, page, range),
);

class _PlateDialog extends StatefulWidget {
  const _PlateDialog(this.reader, this.page, this.range);
  final Reader reader;
  final BookPage page;
  final SourceSpan range;
  @override
  State<_PlateDialog> createState() => _PlateDialogState();
}

class _PlateDialogState extends State<_PlateDialog> {
  late final _old = widget.page.plateSpecs[widget.range.start.block];
  late final _caption = TextEditingController(text: _old?.caption);
  late int _columns = _old?.columns ?? 3;
  Uint8List? _bytes;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    const limit = 12 << 20;
    setState(() => _busy = true);
    try {
      final selected = await FilePicker.pickFile(
        dialogTitle: '选择入版插图',
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png'],
      );
      if (selected == null || !mounted) return;
      try {
        final path = selected.path;
        if (path == null) throw const FormatException('请先将图片下载到本机。');
        final file = await File(path).open();
        try {
          final length = await file.length();
          if (length > limit) throw const FormatException('图片不能超过 12 MiB。');
          final bytes = await file.read(length);
          if (bytes.isEmpty || bytes.length != length) {
            throw const FormatException('图片未读完整，请重新选择。');
          }
          if (mounted) {
            setState(() {
              _bytes = bytes;
              _error = null;
            });
          }
        } finally {
          await file.close();
        }
      } finally {
        if (mobile) await FilePicker.clearTemporaryFiles();
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception {
      if (mounted) setState(() => _error = '无法读取图片，请检查本机文件和访问权限。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool remove = false}) async {
    setState(() => _busy = true);
    await widget.reader.setPlate(
      widget.page,
      widget.range,
      columns: remove ? null : _columns,
      caption: _caption.text.trim(),
      image: _bytes,
    );
    if (!mounted) return;
    if (widget.reader.failed) {
      setState(() {
        _error = widget.reader.message;
        _busy = false;
      });
    } else {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_old == null ? '插图入版' : '图版设置'),
    scrollable: true,
    content: SizedBox(
      width: 345,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('图排在所选段落前，会随正文一起导出。每段可放一图。', style: detail),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _choose,
            icon: const Icon(Icons.image_outlined, size: 18),
            label: Text(
              _bytes != null
                  ? '已选图片 · 重新选择'
                  : _old == null
                  ? '选择 PNG 或 JPEG'
                  : '更换图片',
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            initialValue: _columns,
            decoration: const InputDecoration(labelText: '版位'),
            items: [
              const DropdownMenuItem(value: 0, child: Text('整叶图版')),
              for (var n = 1; n <= 16; n++)
                DropdownMenuItem(value: n, child: Text('随文占 $n 栏')),
            ],
            onChanged: _busy ? null : (n) => setState(() => _columns = n!),
          ),
          if (_columns >= widget.reader.options.columns)
            const Text('占栏数达到正文栏数，本版将单独占一页。', style: detail),
          const SizedBox(height: 12),
          TextField(
            controller: _caption,
            maxLength: 32,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '竖排图题（可选）'),
          ),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: seal)),
        ],
      ),
    ),
    actions: [
      if (_old != null)
        TextButton(
          onPressed: _busy ? null : () => _save(remove: true),
          child: const Text('移除图版'),
        ),
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed:
            _busy ||
                _old == null && _bytes == null ||
                _old != null &&
                    _bytes == null &&
                    _columns == _old.columns &&
                    _caption.text.trim() == _old.caption
            ? null
            : _save,
        child: Text(_old == null ? '插入图版' : '应用'),
      ),
    ],
  );
}

Future<void> showOrigin(
  BuildContext context,
  Reader reader,
  BookPage page, {
  SourceSpan? selection,
}) => showDialog<void>(
  context: context,
  builder: (_) => _OriginDialog(reader, page, selection),
);

// The Mac channel holds one snapshot. A second preview must wait for the
// entire open / verify / read / close sequence, even after a quick page turn.
Future<void>? _previewClosed;

Future<MemoryImage?> readOriginPreview(
  Reader reader,
  ScanOrigin origin, {
  required bool Function() current,
  bool pick = false,
}) async {
  if (!Platform.isMacOS) {
    throw const FormatException('书影对照需在 Mac 上打开原件。');
  }
  final digest = origin.digest!;
  final index = origin.scan!;
  final entry = reader.selected;
  bool active() => current() && reader.selected == entry;
  try {
    final source = pick ? await pickScanSource() : reader.scanBookmark(digest);
    if (!active() || pick && source == null) return null;
    if (source == null) {
      throw const FormatException('未关联本机书影，请重新选择相同原件。');
    }
    final previous = _previewClosed;
    final closed = Completer<void>();
    _previewClosed = closed.future;
    try {
      if (previous != null) await previous;
      if (!active()) return null;
      final info = await macDocuments.invokeMapMethod<String, Object?>(
        pick ? 'scanOpen' : 'scanResume',
        source,
      );
      try {
        if (!active()) return null;
        if (info == null ||
            info['digest'] != digest ||
            info['count'] is! int ||
            index < 0 ||
            index >= (info['count'] as int)) {
          throw const FormatException('原件不符或已更改，未显示书影。请重选相同原件。');
        }
        final preview = await macDocuments.invokeMapMethod<String, Object?>(
          'scanPreview',
          index,
        );
        if (!active()) return null;
        if (preview case {'data': final Uint8List bytes}
            when bytes.isNotEmpty) {
          if (info['bookmark'] case final Uint8List bookmark) {
            reader.rememberScan(digest, bookmark);
          }
          return MemoryImage(bytes);
        }
        throw const FormatException('本机未能生成书影预览。');
      } finally {
        await macDocuments.invokeMethod<void>('scanClose');
      }
    } finally {
      if (_previewClosed == closed.future) _previewClosed = null;
      closed.complete();
    }
  } on MissingPluginException {
    throw const FormatException('当前版本没有内置书影预览，请更新 macOS 应用。');
  } on FileSystemException {
    throw const FormatException('无法读取原件，请检查本机文件和访问权限。');
  } on PlatformException {
    throw const FormatException('本机书影缺失、授权失效或无法读取，请重选原件。');
  }
}

class _OriginDialog extends StatefulWidget {
  const _OriginDialog(this.reader, this.page, this.selection);
  final Reader reader;
  final BookPage page;
  final SourceSpan? selection;
  @override
  State<_OriginDialog> createState() => _OriginDialogState();
}

class _OriginDialogState extends State<_OriginDialog> {
  final _volume = TextEditingController();
  final _leaf = TextEditingController();
  late final _origins = pageOrigins(widget.page, widget.reader.originBlock);
  ScanOrigin? _origin;
  bool _verso = false;
  MemoryImage? _image;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final selected = widget.selection;
    _select(
      selected == null
          ? _origins.first
          : widget.page.origins[selected.start.block],
    );
  }

  @override
  void dispose() {
    _volume.dispose();
    _leaf.dispose();
    _image?.evict();
    super.dispose();
  }

  void _select(ScanOrigin? origin) {
    _origin = origin;
    _volume.text = origin?.folio?['volume'] as String? ?? '';
    _leaf.text = origin?.folio?['leaf'] as String? ?? '';
    _verso = origin?.folio?['verso'] == true;
    _image?.evict();
    _image = null;
    _error = null;
    if (origin?.scan != null) _read();
  }

  Future<void> _read({bool pick = false}) async {
    setState(() => _busy = true);
    try {
      final image = await readOriginPreview(
        widget.reader,
        _origin!,
        current: () => mounted,
        pick: pick,
      );
      if (!mounted || image == null) return;
      _image = image;
      _error = null;
    } on FormatException catch (error) {
      _error = error.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool clear = false}) async {
    if (!clear && (_volume.text.trim().isEmpty || _leaf.text.trim().isEmpty)) {
      setState(() => _error = '请同时填写原卷与原叶。');
      return;
    }
    final page = widget.page;
    SourceSpan atOrigin() {
      if (page.standalonePlate) return page.plates.first.spec.anchor;
      final g = page.glyphs.firstWhere((g) => g.source.block == _origin!.block);
      return (start: g.source, end: (block: g.source.block, byte: g.endByte));
    }

    setState(() => _busy = true);
    await widget.reader.setFolio(
      page,
      widget.selection ?? atOrigin(),
      clear
          ? null
          : {
              'volume': _volume.text.trim(),
              'leaf': _leaf.text.trim(),
              'verso': _verso,
            },
    );
    if (!mounted) return;
    if (widget.reader.failed) {
      setState(() {
        _error = widget.reader.message;
        _busy = false;
      });
    } else {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scan = _origin?.scan;
    return AlertDialog(
      title: Text(_origin?.label ?? '标记原叶'),
      scrollable: true,
      content: SizedBox(
        width: scan == null ? 360 : 600,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.selection == null && _origins.length > 1)
              DropdownButton<ScanOrigin>(
                isExpanded: true,
                value: _origin,
                items: [
                  for (final o in _origins)
                    DropdownMenuItem(
                      value: o,
                      child: Text(o.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy ? null : (o) => setState(() => _select(o)),
              ),
            if (_image case final image?)
              SizedBox(
                height: MediaQuery.sizeOf(context).height * .46,
                width: double.infinity,
                child: InteractiveViewer(
                  maxScale: 7,
                  child: Image(image: image, fit: BoxFit.contain),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: seal)),
            if (scan != null && _image == null && Platform.isMacOS)
              TextButton(
                onPressed: _busy ? null : () => _read(pick: true),
                child: const Text('重新关联本机书影'),
              ),
            const SizedBox(height: 8),
            Text(
              scan == null
                  ? '标记本段，不关联图片。'
                  : '书影第 ${scan + 1} 页 · 标记适用于同一原页，书影不随成书导出。',
              style: detail,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _volume,
                    maxLength: 16,
                    decoration: const InputDecoration(
                      labelText: '原卷',
                      hintText: '三',
                      counterText: '',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _leaf,
                    maxLength: 16,
                    decoration: const InputDecoration(
                      labelText: '原叶',
                      hintText: '十二',
                      counterText: '',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                DropdownButton<bool>(
                  value: _verso,
                  items: const [
                    DropdownMenuItem(value: false, child: Text('正')),
                    DropdownMenuItem(value: true, child: Text('背')),
                  ],
                  onChanged: (v) => setState(() => _verso = v!),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        if (_origin?.folio != null)
          TextButton(
            onPressed: _busy ? null : () => _save(clear: true),
            child: const Text('清除叶码'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('标记叶码'),
        ),
      ],
    );
  }
}

List<ScanOrigin> pageOrigins(BookPage page, int? block) {
  final seen = <(String?, int)>{};
  final first = page.origins[block];
  return [
    for (final o in [?first, ...page.origins.values])
      if (seen.add((o.digest, o.scan ?? o.block))) o,
  ];
}
