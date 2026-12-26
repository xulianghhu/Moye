import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'files.dart';
import 'panels.dart';
import 'preferences.dart';
import 'reader.dart';
import 'scan_draft.dart';
import 'scan_image.dart';
import 'scan_zones.dart';

String _message(Exception error) => switch (error) {
  PlatformException() => error.message ?? error.code,
  MissingPluginException() => '当前版本没有内置古籍识别，请更新 macOS 应用。',
  FormatException() => error.message,
  _ => '无法处理书影：$error',
};

Future<String?> pickScanSource() async {
  final file = await FilePicker.pickFile(
    dialogTitle: '选择竖排古籍扫描 PDF 或书页照片',
    type: FileType.custom,
    allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
  );
  if (file == null) return null;
  final path = file.path;
  if (path == null) throw const FormatException('请先将文件下载到本机。');
  return path;
}

Future<void> openScan(BuildContext context, Reader reader) async {
  if (!Platform.isMacOS || reader.busy) return;
  try {
    final library = await ScanDraft.library();
    final folders = await ScanDraft.list(library);
    if (!context.mounted) return;
    ScanDraft? draft;
    if (folders.isNotEmpty) {
      final selected = await showDialog<({ScanDraft? draft})>(
        context: context,
        builder: (_) => _Shelf(folders: folders),
      );
      if (selected == null) return;
      draft = selected.draft;
    }
    final path = draft?.name ?? await pickScanSource();
    if (!context.mounted || path == null) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ScanDialog(
        reader: reader,
        path: path,
        library: library,
        draft: draft,
      ),
    );
  } on Exception catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_message(error))));
    }
  }
}

class _Shelf extends StatefulWidget {
  const _Shelf({required this.folders});
  final List<Directory> folders;
  @override
  State<_Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<_Shelf> {
  final _books = <Directory, Future<ScanDraft>>{};
  String? _error;
  Future<void> _remove(Directory dir) async {
    final delete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本机校稿？'),
        content: const Text('将删除校改文字、识别进度和原件授权记录，不能恢复。不删除原件或已排印的书。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除校稿'),
          ),
        ],
      ),
    );
    if (!mounted || delete != true) return;
    try {
      await dir.delete(recursive: true);
      if (mounted) setState(() => widget.folders.remove(dir));
    } on FileSystemException catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('本机校稿'),
    content: SizedBox(
      width: 520,
      height: 320,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('校稿仅存本机，续校时会核对原件。', style: detail),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: seal)),
          Expanded(
            child: ListView.builder(
              itemCount: widget.folders.length,
              itemBuilder: (context, index) {
                final dir = widget.folders[index];
                return FutureBuilder<ScanDraft>(
                  key: ValueKey(dir.path),
                  future: _books.putIfAbsent(dir, () => ScanDraft.read(dir)),
                  builder: (context, snapshot) {
                    final book = snapshot.data;
                    return ListTile(
                      title: Text(
                        book == null
                            ? (snapshot.hasError ? '无法读取校稿' : '读取中…')
                            : book.title.isEmpty
                            ? book.name
                            : book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        book == null
                            ? '${snapshot.error ?? ''}'
                            : '${book.name} · 已处理 ${book.processed}/${book.selection.count} · 选页 ${book.selection.label}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: book == null
                          ? null
                          : () => Navigator.pop(context, (draft: book)),
                      trailing: IconButton(
                        tooltip: '删除校稿',
                        onPressed: () => _remove(dir),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    );
                  },
                );
              },
            ),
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
        onPressed: () => Navigator.pop(context, (draft: null)),
        child: const Text('新建校稿'),
      ),
    ],
  );
}

class _ReadingDialog extends StatefulWidget {
  const _ReadingDialog({
    required this.image,
    required this.column,
    required this.current,
    required this.candidate,
  });
  final MemoryImage image;
  final ScanColumn column;
  final String current;
  final String candidate;

  @override
  State<_ReadingDialog> createState() => _ReadingDialogState();
}

class _ReadingDialogState extends State<_ReadingDialog> {
  final _selected = <int>{};
  late final _initial = widget.column.original.characters.toList();
  late final _other = widget.candidate.characters.toList();

  @override
  Widget build(BuildContext context) {
    final column = widget.column;
    final edited = widget.current != column.original;
    final blank = widget.candidate.trim().isEmpty;
    final same = column.original == widget.candidate;
    final aligned =
        _initial.length == column.cells && _other.length == column.cells;
    final preview = aligned
        ? [
            for (final (i, c) in _initial.indexed)
              _selected.contains(i) ? _other[i] : c,
          ].join()
        : widget.candidate;
    final notice = edited
        ? '本栏已有校改，只供对照，不覆盖手改。'
        : blank
        ? '原图未读出文字，请对照手校。'
        : same
        ? '两次读法一致，仍需核对原图。'
        : aligned
        ? '按文字顺序选择要换的字；只定位到栏，字序不一定与书影吻合。'
        : '字数与字格不齐，无法逐字对应。请仔细核对，再决定是否整栏替换。';
    Widget reading(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: detail),
          const SizedBox(height: 3),
          Text(
            value.isEmpty ? '（未读出）' : value,
            style: const TextStyle(fontSize: 19, height: 1.45),
          ),
        ],
      ),
    );
    return Dialog(
      backgroundColor: surface,
      child: SizedBox(
        width: 730,
        height: 600,
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('原图复读 · 第 ${column.id + 1} 栏', style: fieldLabel),
              const SizedBox(height: 14),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 150,
                      child: ColoredBox(
                        color: desk,
                        child: InteractiveViewer(
                          maxScale: 8,
                          child: Image(
                            image: widget.image,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            reading('初识', column.original),
                            reading('原图候选', widget.candidate),
                            if (edited) reading('当前校稿', widget.current),
                            Text(
                              notice,
                              style: detail.copyWith(
                                color: edited || !aligned ? seal : pine,
                              ),
                            ),
                            if (!edited && !blank && !same && aligned) ...[
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  for (final (i, c) in _initial.indexed)
                                    if (_other[i] != c)
                                      FilterChip(
                                        label: Text(
                                          '${i + 1} · $c → ${_other[i]}',
                                        ),
                                        selected: _selected.contains(i),
                                        onSelected: (on) => setState(() {
                                          if (on) {
                                            _selected.add(i);
                                          } else {
                                            _selected.remove(i);
                                          }
                                        }),
                                      ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              reading('替换预览', preview),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Text('滚轮放大原栏，拖动查看', style: detail),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('保留校稿'),
                  ),
                  if (!edited && !blank && !same)
                    FilledButton(
                      onPressed: aligned && _selected.isEmpty
                          ? null
                          : () => Navigator.pop(context, preview),
                      child: Text(aligned ? '替换所选字' : '替换整栏'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ScanDialog extends StatefulWidget {
  const ScanDialog({
    super.key,
    required this.reader,
    required this.path,
    required this.library,
    this.draft,
  });
  final Reader reader;
  final String path;
  final Directory library;
  final ScanDraft? draft;

  @override
  State<ScanDialog> createState() => _ScanDialogState();
}

class _ScanDialogState extends State<ScanDialog> {
  late final _title = TextEditingController(
    text: p.basenameWithoutExtension(widget.path),
  );
  final _range = TextEditingController(text: '1');
  final _body = TextEditingController();
  final _bodyFocus = FocusNode();
  ScanColumn? _active;
  ({ScanColumn column, String applied, bool checked})? _lastReading;
  bool _comparing = false;
  Size? _size;
  final _pages = <ScanPage>[];
  final _dirty = <ScanPage>{};
  ScanDraft? _draft;
  String? _digest;
  Uint8List? _bookmark;
  String? _warning;
  String? _saveError;
  bool _connected = false;
  Timer? _delay;
  Future<void> _saving = Future.value();
  int _revision = 0;
  int _saved = 0;
  int _count = 0;
  int _current = 0;
  int _processed = 0;
  bool _running = false;
  bool _stop = false;
  bool _submitting = false;
  String? _error;
  MemoryImage? _image;
  int? _previewIndex;
  String? _previewError;

  ScanPage get _page => _pages[_current];
  bool get _busy => _running || _submitting || _comparing;
  bool get _review => _pages.isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.reader.saveScan = _beforeExit;
    _body.addListener(_followCursor);
    _open();
  }

  Future<void> _open({bool locate = false}) async {
    final book = widget.draft;
    try {
      final path = locate ? await pickScanSource() : widget.path;
      if (!mounted || path == null) return;
      setState(() => _error = null);
      final restore = book != null && !locate;
      if (restore && book.bookmark == null) {
        throw const FormatException('缺少文件授权，请重新选择原件。');
      }
      final data = await macDocuments.invokeMapMethod<String, Object?>(
        restore ? 'scanResume' : 'scanOpen',
        restore ? book.bookmark : path,
      );
      _connected = true;
      if (data case {'count': final int count, 'digest': final String digest}
          when count > 0 && digest.isNotEmpty) {
        if (book != null && (book.digest != digest || book.count != count)) {
          throw const FormatException('原书已变动或选择的不是原件。原校稿未改动，请重选相同内容的原书，或另建校稿。');
        }
        final pages = await book?.loadPages();
        if (!mounted) return;
        _digest = digest;
        _warning = data['warning'] as String?;
        _bookmark = data['bookmark'] as Uint8List?;
        if (book != null && pages != null) {
          _draft = book;
          _pages.addAll(pages);
          _processed = book.processed;
          _current = book.current;
          _range.text = book.selection.label;
          _title.text = book.title;
          _body.text = _page.text;
          _changed();
        }
        setState(() => _count = count);
        await _preview(_review ? _page.index : 0);
      } else {
        throw const FormatException('没有可识别的页面。');
      }
    } on Exception catch (error) {
      if (_connected) await _disconnect();
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (!mounted) {
        await _disconnect();
      }
    }
  }

  Future<void> _disconnect() async {
    if (!_connected) return;
    _connected = false;
    await macDocuments.invokeMethod<void>('scanClose');
  }

  void _changed([ScanPage? page]) {
    if (_draft == null) return;
    if (page != null) _dirty.add(page);
    _revision++;
    _delay?.cancel();
    _delay = Timer(const Duration(milliseconds: 350), _flush);
  }

  Future<bool> _flush() async {
    _delay?.cancel();
    final draft = _draft;
    if (draft == null) return true;
    _saving = _saving.then((_) async {
      if (_revision == _saved || !mounted) return;
      final version = _revision;
      final changes = _dirty.toList();
      _dirty.clear();
      draft
        ..current = _current
        ..processed = _processed
        ..title = _title.text
        ..bookmark = _bookmark;
      try {
        await draft.save(changes);
        _saved = version;
        _saveError = null;
      } on Exception catch (error) {
        _dirty.addAll(changes);
        _saveError = '校稿未保存：${_message(error)}';
      }
      if (mounted) setState(() {});
    });
    await _saving;
    return _saveError == null && _saved == _revision;
  }

  Future<bool> _beforeExit() async {
    if (_busy) {
      setState(() {
        _stop = true;
        _error = '请等本页处理完成后再退出。';
      });
      return false;
    }
    return _flush();
  }

  @override
  void dispose() {
    widget.reader.saveScan = null;
    _delay?.cancel();
    unawaited(_disconnect());
    _image?.evict();
    _title.dispose();
    _bodyFocus.dispose();
    _range.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _preview(int index) async {
    if (_previewIndex == index && _image != null) return;
    _image?.evict();
    setState(() {
      _previewIndex = index;
      _image = null;
      _previewError = null;
    });
    try {
      final preview = await macDocuments.invokeMapMethod<String, Object?>(
        'scanPreview',
        index,
      );
      if (preview
          case {
            'data': final Uint8List bytes,
            'width': final int w,
            'height': final int h,
          }
          when bytes.isNotEmpty && w > 0 && h > 0) {
        if (mounted && _previewIndex == index) {
          setState(() {
            _image = MemoryImage(bytes);
            _size = Size(w.toDouble(), h.toDouble());
          });
        }
      } else {
        throw const FormatException('未收到原页预览。');
      }
    } on Exception catch (error) {
      if (mounted && _previewIndex == index) {
        setState(() => _previewError = _message(error));
      }
    }
  }

  void _select(int position) {
    setState(() {
      _lastReading = null;
      _active = null;
      _current = position;
      _body.text = _page.text;
      _error = null;
    });
    _preview(_page.index);
    _changed();
  }

  Future<void> _read() async {
    if (_busy) return;
    if (!_review) {
      try {
        final ranges = PageRanges.parse(_range.text, total: _count);
        setState(() => _running = true);
        await widget.library.create(recursive: true);
        final dir = await widget.library.createTemp(
          'draft-${DateTime.now().microsecondsSinceEpoch}-',
        );
        if (!mounted) return;
        _draft = ScanDraft(
          dir: dir,
          name: p.basename(widget.path),
          digest: _digest!,
          count: _count,
          selection: ranges,
          settings: Preferences(
            layout: widget.reader.options.copyWith(traditional: false),
            style: widget.reader.publication.style,
          ),
          title: _title.text,
          bookmark: _bookmark,
        );
        for (final range in ranges.ranges) {
          for (var i = range.start; i <= range.end; i++) {
            _pages.add(ScanPage(i));
          }
        }
        _range.text = ranges.label;
        _select(0);
      } on Exception catch (error) {
        if (mounted) {
          setState(() {
            _running = false;
            _error = _message(error);
          });
        }
        return;
      }
    }
    setState(() {
      _running = true;
      _stop = false;
      _error = null;
    });
    if (!await _flush() || !mounted) {
      if (mounted) setState(() => _running = false);
      return;
    }
    // Only one physical page is in flight. Stop at the boundary and resume
    // from the next page without overwriting corrections or skipping failures.
    while (_processed < _pages.length && !_stop) {
      final page = _pages[_processed];
      try {
        final lines = await macDocuments.invokeListMethod<Object?>(
          'scanRead',
          page.index,
        );
        if (lines == null) throw const FormatException('缺少识别结果。');
        page.recognize(lines);
      } on Exception catch (error) {
        page.error = _message(error);
      }
      if (!mounted) return;
      setState(() {
        _processed++;
        if (page == _page) _body.text = page.text;
      });
      _changed(page);
      if (!await _flush() || !mounted) break;
    }
    if (mounted) setState(() => _running = false);
  }

  void _followCursor() {
    final selection = _body.selection;
    if (!_review || !selection.isValid || _body.text != _page.text) return;
    final column = _page.at(selection.start);
    if (column != _active) setState(() => _active = column);
  }

  void _locate(ScanColumn column) {
    if (column.linked) {
      _bodyFocus.requestFocus();
      _body.selection = TextSelection(
        baseOffset: column.start,
        extentOffset: column.end,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _active != column) return;
        final editor = _bodyFocus.context
            ?.findAncestorStateOfType<EditableTextState>();
        editor?.bringIntoView(TextPosition(offset: column.start));
      });
    } else {
      _body.selection = const TextSelection.collapsed(offset: -1);
    }
    setState(() => _active = column);
  }

  void _nextSuspect() {
    final columns = _page.columns;
    final start = _active == null ? 0 : columns.indexOf(_active!) + 1;
    final next = columns
        .followedBy(columns)
        .skip(start)
        .where((c) => c.suspect)
        .firstOrNull;
    if (next != null) _locate(next);
  }

  Future<void> _compare() async {
    final column = _active;
    if (_busy || column == null || !column.linked || _page.reviewed) return;
    final page = _page;
    final before = page.text.substring(column.start, column.end);
    setState(() {
      _comparing = true;
      _error = null;
    });
    try {
      final result = await macDocuments.invokeMapMethod<String, Object?>(
        'scanCompare',
        {
          'index': page.index,
          'column': column.id,
          'cells': column.cells,
          'box': boxData(column.box),
        },
      );
      if (!mounted || page != _page) return;
      if (result case {'data': final Uint8List bytes, 'text': final String text}
          when bytes.isNotEmpty) {
        final image = MemoryImage(bytes);
        final chosen = await showDialog<String>(
          context: context,
          builder: (_) => _ReadingDialog(
            image: image,
            column: column,
            current: before,
            candidate: text,
          ),
        );
        unawaited(image.evict());
        if (chosen == null ||
            !mounted ||
            page != _page ||
            before != column.original) {
          return;
        }
        _applyReading(column, before, chosen);
      } else {
        throw const FormatException('未收到完整的原栏复读结果。');
      }
    } on Exception catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _comparing = false);
    }
  }

  void _applyReading(
    ScanColumn column,
    String before,
    String after, {
    bool undo = false,
  }) {
    final checked = column.checked;
    try {
      _page.replaceReading(column, before, after);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    setState(() {
      if (undo) column.checked = _lastReading!.checked;
      _lastReading = undo
          ? null
          : (column: column, applied: after, checked: checked);
      _body.value = TextEditingValue(
        text: _page.text,
        selection: TextSelection(
          baseOffset: column.start,
          extentOffset: column.end,
        ),
      );
      _active = column;
      _changed(_page);
    });
    _locate(column);
  }

  Future<void> _zones() async {
    if (_busy || _image == null || _page.reviewed) return;
    final page = _page;
    final template = _pages
        .take(_current)
        .where((p) => p.regions != null)
        .lastOrNull;
    final result = await showDialog<ScanPage>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ZoneDialog(
        page: page,
        image: _image!,
        size: _size!,
        template: template?.regions,
        read: (plan) async {
          try {
            final lines = await macDocuments.invokeListMethod<Object?>(
              'scanRegions',
              {
                'index': page.index,
                'lanes': plan.lanes.map(boxData).toList(),
                'gloss': plan.gloss,
                'masks': plan.masks.map(boxData).toList(),
              },
            );
            return plan.compose(page.index, lines ?? []);
          } on PlatformException catch (error) {
            throw FormatException(_message(error));
          }
        },
      ),
    );
    if (result != null && mounted) _replacePage(result);
  }

  void _replacePage(ScanPage next) {
    final old = _page..previous = null;
    next.previous = old;
    setState(() {
      _lastReading = null;
      _active = null;
      _pages[_current] = next;
      _body.text = next.text;
      _changed(next);
    });
    unawaited(_flush());
  }

  void _confirm() {
    setState(() {
      _lastReading = null;
      _page.reviewed = !_page.reviewed;
      _page.omitted =
          _page.reviewed &&
          (_previewError != null || _page.text.trim().isEmpty);
    });
    _changed(_page);
    unawaited(_flush());
    if (!_page.reviewed) return;
    final next = _pages.indexWhere((page) => !page.reviewed);
    if (next >= 0 && next < _processed) _select(next);
  }

  Future<void> _submit() async {
    final draft = ScanManuscript(
      _title.text,
      _pages,
      digest: _digest,
      bookmark: _bookmark,
    );
    setState(() => _submitting = true);
    if (!await _flush() || !mounted) {
      if (mounted) setState(() => _submitting = false);
      return;
    }
    await widget.reader.openDraft(
      draft,
      scanSettings: _draft!.settings,
      suspectColumns: draft.suspectColumns,
    );
    if (!mounted) return;
    if (widget.reader.draft == draft) {
      Navigator.pop(context);
    } else {
      setState(() {
        _submitting = false;
        _error = widget.reader.message ?? '文稿未排印，请稍后重试。';
      });
    }
  }

  Future<void> _leave() async {
    if (_busy) return;
    if (!await _flush() && mounted) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('未能保存校稿，仍要关闭？'),
          content: const Text('上次成功保存后的修改会丢失。原件不受影响。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('继续校对'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('放弃'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context);
  }

  Widget _original() => ColoredBox(
    color: desk,
    child: Center(
      child: _image != null
          ? ScanImage(
              key: ValueKey(_previewIndex),
              image: _image!,
              size: _size!,
              columns: _review ? _page.columns : const [],
              active: _active,
              onSelect: _busy ? null : _locate,
            )
          : _previewError != null
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_previewError!, style: const TextStyle(color: seal)),
                TextButton(
                  onPressed: () => _preview(_previewIndex!),
                  child: const Text('重试预览'),
                ),
              ],
            )
          : const CircularProgressIndicator(),
    ),
  );

  Widget _setup() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      const Text('竖排繁体', style: fieldLabel),
      const SizedBox(height: 8),
      const Text('每栏从上到下，自右向左。双页书影按一张处理，先读右页，再读左页。'),
      const SizedBox(height: 20),
      if (_count > 1)
        TextField(
          controller: _range,
          decoration: InputDecoration(
            labelText: '识别页码 · 共 $_count 页',
            helperText: '按 PDF 物理页码，例如 1,3,5-8',
          ),
          onSubmitted: (_) => _read(),
        ),
      const SizedBox(height: 16),
      const Text(
        '开始后在本机自动保存校稿和只读授权，不修改原件。可从“古籍 OCR”续校或清除。文字版 PDF 请用「添加文档」。',
        style: detail,
      ),
    ],
  );

  Widget _editor() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          const Text('校对文字', style: fieldLabel),
          const Spacer(),
          if (_page.columns.any((c) => c.suspect))
            TextButton(
              onPressed: _busy ? null : _nextSuspect,
              style: compactButton(color: seal),
              child: Text(
                '下一疑栏 · ${_page.columns.where((c) => c.suspect).length}',
              ),
            ),
          if (_active?.suspect == true && !_page.reviewed)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _active!.checked = true;
                      _changed(_page);
                    }),
              style: compactButton(),
              child: const Text('已复核'),
            ),
          const SizedBox(width: 8),
          if (_processed > 0)
            Text(
              _page.omitted
                  ? '已跳过'
                  : _page.reviewed
                  ? '已核对'
                  : '待核对',
              style: detail.copyWith(color: _page.reviewed ? pine : seal),
            ),
        ],
      ),
      const SizedBox(height: 8),
      if (_page.error != null)
        Text(
          '第 ${_page.index + 1} 页：${_page.error}',
          style: detail.copyWith(color: seal),
        )
      else if (_page.columns.isNotEmpty)
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(
              _active == null
                  ? '右起 ${_page.columns.length} 栏 · 红线标疑 · 点图文可互查'
                  : '第 ${_page.columns.indexOf(_active!) + 1} 栏 · ${_active!.evidence}',
              style: detail,
            ),
            if (_page.regions == null && !_page.reviewed) ...[
              TextButton(
                onPressed: _busy || _active?.linked != true || _image == null
                    ? null
                    : _compare,
                style: compactButton(),
                child: Text(_comparing ? '正在复读…' : '原图复读'),
              ),
              if (_lastReading case final last?)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _applyReading(
                          last.column,
                          last.applied,
                          last.column.original,
                          undo: true,
                        ),
                  style: compactButton(color: seal),
                  child: const Text('撤回复读'),
                ),
            ],
          ],
        ),
      const SizedBox(height: 8),
      Expanded(
        child: TextField(
          key: ValueKey(_page.index),
          controller: _body,
          focusNode: _bodyFocus,
          expands: true,
          maxLines: null,
          textAlignVertical: TextAlignVertical.top,
          readOnly:
              _busy || _processed == 0 || _page.reviewed || _image == null,
          enableSuggestions: false,
          autocorrect: false,
          style: const TextStyle(fontSize: 16, height: 1.65),
          decoration: const InputDecoration(hintText: '在此校正或手动补录'),
          onChanged: (text) => setState(() {
            _lastReading = null;
            _page.edit(text, active: _active);
            _active = _page.at(_body.selection.start);
            _changed(_page);
          }),
        ),
      ),
      const SizedBox(height: 8),
      const Text('请核对版心、夹注和异体字。排印时每行一段，删去换行可接排，# 加空格标记标题。', style: detail),
    ],
  );

  String get _reviewAction {
    if (_page.reviewed) return '重新校对';
    if (_previewError != null) return '跳过无法预览页';
    if (_page.text.trim().isEmpty) {
      return _page.error == null ? '跳过此空页' : '跳过失败页';
    }
    return '确认本页';
  }

  String _status(int checked, int errors, int omitted) {
    if (!_review) return '识别后逐页校对，再加入排印队列。';
    final total = _pages.length;
    if (_running) {
      final page = _processed < total ? _pages[_processed] : _pages.last;
      final action = _stop ? '本页结束后停止' : '正在识别第 ${page.index + 1} 页';
      return '$action · 已处理 $_processed / $total';
    }
    return [
      if (_processed < total)
        '已停止 · 已处理 $_processed / $total'
      else
        '已核对 $checked / $total',
      if (errors > 0) '$errors 页识别失败',
      if (omitted > 0) '跳过 $omitted 页',
      '排印保留原字',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final checked = _pages.where((p) => p.reviewed).length;
    final omitted = _pages.where((p) => p.omitted).length;
    final errors = _pages.where((p) => p.error != null && !p.reviewed).length;
    final pending = _processed < _pages.length;
    final index = _review ? _page.index : 0;
    return PopScope(
      canPop: !_review && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        backgroundColor: surface,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1380, maxHeight: 920),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.document_scanner_outlined),
                    const SizedBox(width: 10),
                    const Text(
                      '古籍 OCR',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        p.basename(widget.path),
                        style: detail,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      !_review
                          ? '本机离线识别'
                          : _saveError != null
                          ? '未保存'
                          : _saved == _revision
                          ? '已保存至本机'
                          : '正在保存…',
                      style: detail,
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      onPressed: _busy ? null : _leave,
                      icon: const Icon(Icons.close),
                      tooltip: _review ? '保存并关闭' : '关闭校对',
                    ),
                  ],
                ),
                const Divider(),
                if (_count == 0)
                  Expanded(
                    child: Center(
                      child: _error == null
                          ? const CircularProgressIndicator()
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _error!,
                                  style: const TextStyle(color: seal),
                                ),
                                if (widget.draft != null)
                                  TextButton(
                                    onPressed: () => _open(locate: true),
                                    child: const Text('重新选择原件'),
                                  ),
                              ],
                            ),
                    ),
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        Text(
                          '原图 · 第 ${index + 1} / $_count 页',
                          style: fieldLabel,
                        ),
                        const SizedBox(width: 12),
                        if (_review) ...[
                          TextButton.icon(
                            style: compactButton(),
                            onPressed:
                                _busy ||
                                    _processed == 0 ||
                                    _page.reviewed ||
                                    _image == null
                                ? null
                                : _zones,
                            icon: const Icon(Icons.crop_free, size: 16),
                            label: const Text('版面分区'),
                          ),
                          if (_page.previous != null)
                            TextButton(
                              style: compactButton(),
                              onPressed: _busy || _page.reviewed
                                  ? null
                                  : () => _replacePage(_page.previous!),
                              child: const Text('交换旧稿'),
                            ),
                        ] else
                          const Text('滚轮缩放，拖动查看', style: detail),
                        if (_review && _processed > 1) ...[
                          IconButton(
                            onPressed: _busy || _current == 0
                                ? null
                                : () => _select(_current - 1),
                            icon: const Icon(Icons.chevron_left),
                            tooltip: '上一张书影',
                          ),
                          IconButton(
                            onPressed: _busy || _current + 1 >= _processed
                                ? null
                                : () => _select(_current + 1),
                            icon: const Icon(Icons.chevron_right),
                            tooltip: '下一张书影',
                          ),
                        ],
                        const Spacer(),
                        SizedBox(
                          width: 280,
                          child: TextField(
                            controller: _title,
                            onChanged: (_) => setState(() => _changed()),
                            readOnly: _busy,
                            decoration: const InputDecoration(
                              labelText: '书名',
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 3, child: _original()),
                        const SizedBox(width: 20),
                        Expanded(
                          flex: 2,
                          child: _review ? _editor() : _setup(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_running)
                    LinearProgressIndicator(
                      value: _processed / _pages.length,
                      minHeight: 2,
                    ),
                  if (_error != null)
                    Text(_error!, style: const TextStyle(color: seal)),
                  if (_warning != null) Text(_warning!, style: detail),
                  if (_saveError != null)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _saveError!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: detail.copyWith(color: seal),
                          ),
                        ),
                        TextButton(
                          onPressed: _flush,
                          child: const Text('重试保存'),
                        ),
                      ],
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _status(checked, errors, omitted),
                          style: detail,
                        ),
                      ),
                      if (_running)
                        OutlinedButton(
                          onPressed: _stop
                              ? null
                              : () => setState(() => _stop = true),
                          child: const Text('停止'),
                        )
                      else ...[
                        if (_review && _processed > 0)
                          OutlinedButton(
                            onPressed:
                                _busy ||
                                    (_image == null && _previewError == null)
                                ? null
                                : _confirm,
                            child: Text(_reviewAction),
                          ),
                        const SizedBox(width: 10),
                        if (!_review || pending)
                          FilledButton(
                            onPressed: _busy ? null : _read,
                            child: Text(pending ? '继续识别' : '开始识别'),
                          )
                        else
                          FilledButton(
                            onPressed:
                                !_busy &&
                                    checked == _pages.length &&
                                    checked > omitted
                                ? _submit
                                : null,
                            child: Text(_submitting ? '正在排印…' : '加入排印队列'),
                          ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
