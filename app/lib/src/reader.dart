import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'engine.dart';
import 'example.dart';
import 'files.dart';
import 'fonts.dart';
import 'page_image.dart';
import 'preferences.dart';
import 'scan_draft.dart';
import 'templates.dart';

typedef _Undo = ({Manuscript draft, int page});
typedef _SampleQuery = ({BookPage page, int? current, int ready});
typedef _SampleOrigin = ({
  BookPart part,
  int index,
  Source? anchor,
  Source? note,
  Source? contentsAnchor,
});
typedef OutlinePreview = ({BookPage page, Progress progress});
typedef PageAddress = ({BookPart part, int index});

class ReadingSpread {
  const ReadingSpread._(this.right, this.left, this.contents, this.body);

  final BookPage right;
  final BookPage? left;
  final Progress contents;
  final Progress body;

  BookPage? partner(BookPage page) => page == right
      ? left
      : page == left
      ? right
      : null;

  PageAddress? turn(bool back, {required bool cover}) {
    final edge = back ? right : left ?? right;
    final index = edge.index + (back ? -1 : 1);
    if (index < 0) {
      if (edge.part == BookPart.body && contents.total! > 0) {
        return (part: BookPart.contents, index: contents.total! - 1);
      }
      return cover ? (part: BookPart.cover, index: 0) : null;
    }
    final total = edge.part == BookPart.body ? body.total : contents.total;
    if (total != null && index >= total) {
      return edge.part == BookPart.contents && body.total != 0
          ? (part: BookPart.body, index: 0)
          : null;
    }
    return (part: edge.part, index: index);
  }
}

enum MessageKind { notice, saved, neutral, failure }

typedef MessagePart = ({String text, MessageKind kind});

class QueueEntry {
  QueueEntry._(
    OpenBook book,
    Manuscript? draft,
    this.path,
    this._options,
    this._publication,
  ) : _book = book,
      _draft = draft,
      _original = draft,
      _bookmark = null,
      _progress = book.progress;

  QueueEntry._file(
    String this.path,
    this._options,
    this._publication,
    this._bookmark,
  ) : _original = null,
      _progress = (ready: 0, total: null);

  OpenBook? _book;
  Manuscript? _original;
  Manuscript? _draft;
  bool _savedOpening = true;
  bool _savedCanonOnly = false;
  bool _savedAnnotationsHidden = false;
  bool _unsavedText = false;
  bool _unsavedStyle = false;
  LayoutOptions? _savedLayout;
  BookOptions? _savedPublication;
  _Undo? _undo;
  final String? path;
  final Uint8List? _bookmark;
  LayoutOptions _options;
  BookOptions _publication;
  BookPart _part = BookPart.cover;
  BookPage? _cover;
  Progress _progress;
  BookPage? _page;
  Source? _anchor;
  Source? _noteTarget;
  Source? _proofTarget;
  List<SourceSpan>? _suspectColumns;
  final _scanBookmarks = <String, Uint8List>{};
  String? _collationNotes;
  SamplePage? _sample;
  _SampleOrigin? _sampleOrigin;
  ExportReceipt? _output;
  ExportReceipt? _previous;
  String? _error;
  List<String> _importWarnings = const [];
  bool _batchEdition = false;
  OutlinePreview? _outline;
  String? _outlineFailure;
  Source? _outlineAnchor;

  OpenBook? get book => _book;
  bool get isEdition => book == null ? _batchEdition : book!.edition != null;
  BookOptions get publication => _publication;
  Manuscript? get draft => _draft;
  String get name => path == null ? book!.title : p.basename(path!);
  String get title => book?.title ?? name;
  String? get error => _error;
  BookFormat? get generated => _output?.format;
  bool get viaShare => _output?.viaShare == true;
  String? get outputPath => mobile ? null : _output?.result.path;
  ExportReceipt? get lastSaved => mobile ? null : _output ?? _previous;
  List<String> get warnings => {
    ...book?.warnings ?? _importWarnings,
    ?_outlineFailure,
    ...?_output?.result.warnings,
  }.toList();
  bool get canRestore => book?.canRestore == true;
  int? get bodyPages => _progress.total;
  bool get unsaved =>
      book != null &&
      !isEdition &&
      (_unsavedText ||
          _unsavedStyle ||
          _savedAnnotationsHidden != (_page?.annotationsVisible == false) ||
          _savedCanonOnly != (book?.reading?.canonOnly ?? false));
  bool get _pendingManuscript =>
      book == null && path != null && isManuscript(path!);

  void _markSaved() {
    _savedOpening = !canRestore;
    _savedCanonOnly = book?.reading?.canonOnly ?? false;
    _savedAnnotationsHidden = _page?.annotationsVisible == false;
    _unsavedText = _unsavedStyle = false;
    _savedLayout = _options;
    _savedPublication = _publication;
  }

  void _adopt(SavedManuscript saved) {
    _original = _draft = saved.draft;
    _suspectColumns = saved.suspectColumns;
    _collationNotes = saved.collationNotes;
    _options = saved.options;
    _publication = saved.publication;
  }

  Future<OpenBook> _openFile(Engine engine) =>
      withFileAccess([?_bookmark], () => engine.openFile(path!, _options));

  void _invalidateOutput() {
    _previous = lastSaved;
    _output = null;
    _error = null;
  }

  void _showBody(PageResult result, [Source? source]) {
    final next = result.page;
    if (next == null) {
      throw MoyeError(
        'page',
        '已超出正文范围，共 ${result.progress.total ?? result.progress.ready} 页。',
      );
    }
    _progress = result.progress;
    _page = next;
    _part = BookPart.body;
    _anchor = source ?? next.glyphs.firstOrNull?.source ?? next.reservedSource;
    _noteTarget = null;
    _proofTarget = null;
    _sample = null;
  }
}

class Reader extends ChangeNotifier {
  Reader(this._engine) : _preview = false;
  Reader._preview(this._engine) : _preview = true;

  final bool _preview;

  static const _readOnly = MoyeError(
    'read_only_edition',
    '墨叶成书仅能调整封面。如需重排或校改，请添加原始文稿。',
  );

  final Engine _engine;
  Future<bool> Function()? saveScan;
  Future<bool> Function()? confirmCollation;
  final _queue = <QueueEntry>[];
  QueueEntry? _active;
  OutputFolder? _output;
  bool _rememberOutput = false;
  Future<void>? _changingOutput;
  File? _preferencesFile;
  Preferences _defaults = const Preferences();
  Future<void> _saving = Future.value();
  QueueEntry? _running;
  Completer<void>? _exportDone;
  Completer<void>? _pollWait;
  ExportProgress? _exportProgress;
  String? _stopNotice;
  int _finished = 0;
  int _batchSize = 0;
  bool _scanning = false;
  bool _stop = false;
  bool _closeRequested = false;
  String? activity;
  List<MessagePart> _message = const [];
  int _revision = 0;
  bool _closed = false;
  bool _exclusive = false;
  _SampleQuery? _sampleRequest;
  SamplePages? _samples;
  String? _sampleWarning;

  List<QueueEntry> get queue => UnmodifiableListView(_queue);
  int get unsavedCount => _queue.where((entry) => entry.unsaved).length;
  bool get showingExample => _queue.isEmpty;
  QueueEntry? get selected => showingExample ? null : _active;
  Directory? get outputDirectory => _output?.directory;
  bool get rememberOutput => _rememberOutput;
  String get outputLabel =>
      outputDirectory?.path ?? (rememberOutput ? '请重选保存文件夹' : '生成时选择');
  BookFormat get format => _defaults.format;
  QueueEntry? get running => _running;
  bool get scanning => _scanning;
  bool get exporting => _exportDone != null;
  bool get writingBooks => _batchSize > 0;
  bool get stopping => _stop;
  ExportProgress? get exportProgress => _exportProgress;
  double? get batchProgress {
    if (_batchSize == 0) return null;
    if (_batchSize > 1 || mobile) return _finished / _batchSize;
    final progress = _exportProgress;
    final total = progress?.totalPages;
    // Writing the last page can still be followed by a long verification.
    return progress != null && total != null && progress.pages < total
        ? progress.pages / total
        : null;
  }

  int get remaining => _queue.where((entry) => entry.generated == null).length;
  String get generateLabel {
    if (mobile || _queue.isEmpty) return '生成 ${format.label}';
    final pending = remaining;
    if (pending == 0) return '重新生成 ${format.label}';
    if (pending < _queue.length || _queue.any((e) => e.error != null)) {
      return '继续生成 $pending 份';
    }
    return pending == 1 ? '生成 ${format.label}' : '生成全部 $pending 份';
  }

  OpenBook? get book => _active?.book;
  Edition? get edition => book?.edition;
  Manuscript? get draft => _active?.draft;
  BookPage? get page => _active?._page;
  BookPage? get coverPage => _active?._cover;
  BookOptions get publication =>
      _active?.publication ?? BookOptions(style: _defaults.style);
  BookPart get part => _active?._part ?? BookPart.cover;
  BookPage? get visiblePage => switch (part) {
    BookPart.body => page,
    BookPart.contents => outlinePreview?.page,
    BookPart.cover => _active?._cover,
  };
  Source? get noteTarget => _active?._noteTarget;
  Source? get proofTarget => _active?._proofTarget;
  bool get hasPlatesOrOrigins => book?.hasIllustrations == true;
  int? get originBlock => _active?._anchor?.block;
  List<SourceSpan>? get suspectColumns => _active?._suspectColumns;
  String? get collationNotes => _active?._collationNotes;
  SamplePage? get sample => part == BookPart.body ? _active?._sample : null;
  bool get canReturnFromSample => _active?._sampleOrigin != null;
  SamplePages? get samples => _sampleRequest == _sampleQuery ? _samples : null;
  String? get sampleWarning =>
      _sampleRequest == _sampleQuery ? _sampleWarning : null;
  OutlinePreview? get outlinePreview => _active?._outline;
  String? get outlineFailure => _active?._outlineFailure;
  Progress get progress => _active?._progress ?? (ready: 0, total: null);
  LayoutOptions get options => _active?._options ?? _defaults.layout;
  Map<String, BodyTemplate> get templates => _defaults.templates;
  bool get busy => activity != null;
  Iterable<MessagePart> get messageParts => _message;
  String? get message =>
      _message.isEmpty ? null : _message.map((part) => part.text).join();
  bool get failed => _message.any((part) => part.kind == MessageKind.failure);
  MessageKind? get messageKind =>
      failed ? MessageKind.failure : _message.firstOrNull?.kind;
  bool get canUndo => book?.canUndo == true;
  String get undoLabel => switch (book?.undoCorrection) {
    null => '撤销删除',
    final patch when patch.flow => '撤销行款与分层',
    final patch when patch.annotation => '撤销评点',
    _ when book?.undoIllustration == 'plate' => '撤销图版',
    _ when book?.undoIllustration == 'folio' => '撤销原叶标记',
    final patch => patch.original == null ? '撤销专名线' : '撤销改字',
  };
  Uint8List? scanBookmark(String digest) => _active?._scanBookmarks[digest];
  void rememberScan(String digest, Uint8List bookmark) {
    _active?._scanBookmarks[digest] = bookmark;
  }

  bool get canRestore => _active?.canRestore == true;
  String? get copyrightNotice {
    final current = book;
    if (current == null || current.edition != null || !options.omitCopyright) {
      return null;
    }
    if (draft != null) return '手编稿不跳过文字';
    // ABI 1 reports nonzero omissions in the import warnings, not page counts.
    final notice = current.warnings
        .where((w) => w.startsWith('已跳过 ') && w.contains('个独立版权页或章节'))
        .firstOrNull;
    return notice ?? '已跳过 0 个独立版权页或章节';
  }

  List<Chapter> get outline {
    final current = book;
    if (current == null || current.edition != null) return const [];
    // When filtering, the first visible block need not be block zero. The
    // title-only contents page has its own Rust link to the first body page.
    if (current.printedOutline.isEmpty &&
        selected?.path != null &&
        current.reading?.canonOnly != true &&
        !options.omitCopyright) {
      return [
        (
          block: 0,
          byte: 0,
          level: 1,
          title: current.title,
          bookmarkOnly: false,
        ),
      ];
    }
    return current.printedOutline;
  }

  int _currentEntry(List<Chapter> entries) {
    final anchor = _active?._anchor;
    if (anchor == null) return -1;
    return entries.lastIndexWhere((e) => !anchor.before(e.source));
  }

  int get currentChapter => _currentEntry(outline);
  int get currentBookmark =>
      edition?.outline.indexWhere((mark) => mark.index == page?.index) ??
      _currentEntry(book?.outline ?? const []);

  Future<void> initialize({File? preferencesFile}) async {
    String? warning;
    String? outputWarning;
    try {
      final file = _preferencesFile =
          preferencesFile ?? await Preferences.location();
      _defaults = await Preferences.read(file);
    } on Exception catch (error) {
      warning = '未能读取排版偏好，暂用默认设置：${_errorText('读取', error)}';
    }
    if (!mobile && _preferencesFile != null) {
      try {
        final file = _outputPreference;
        _rememberOutput = await file.exists();
        if (_rememberOutput) _output = await OutputFolder.restore(file);
      } on Exception catch (error) {
        outputWarning = switch (error) {
          MoyeError() || PlatformException(code: 'output_access') => _errorText(
            '恢复保存文件夹',
            error,
          ),
          _ => '请重新选择保存文件夹。${_errorText('恢复', error)}',
        };
      }
    }
    if (_closed) return;
    await resetToExample();
    if (!_closed && (warning != null || outputWarning != null)) {
      if (outputWarning != null) _prependFailure(outputWarning);
      if (warning != null) _appendNotice(warning);
      notifyListeners();
    }
  }

  void _remember({
    LayoutOptions? layout,
    BookStyle? style,
    BookFormat? format,
    Map<String, BodyTemplate>? templates,
  }) {
    final snapshot = _defaults = Preferences(
      layout: layout ?? _defaults.layout,
      style: style ?? _defaults.style,
      format: format ?? _defaults.format,
      templates: templates ?? _defaults.templates,
    );
    final file = _preferencesFile;
    if (file == null) return;
    _saving = _saving.then((_) async {
      try {
        await snapshot.write(file);
      } on FileSystemException catch (error) {
        if (_closed) return;
        _appendNotice('本次排版偏好未保存：${_errorText('保存', error)}');
        notifyListeners();
      }
    });
  }

  void _report(String? text, [MessageKind kind = MessageKind.notice]) {
    _message = [if (text != null) (text: text, kind: kind)];
  }

  void _prependFailure(String text) {
    _message = [
      (text: _message.isEmpty ? text : '$text\n', kind: MessageKind.failure),
      ..._message,
    ];
  }

  void _appendNotice(String text) {
    _message = [
      ..._message,
      (text: _message.isEmpty ? text : '\n$text', kind: MessageKind.notice),
    ];
  }

  void dismissMessage() {
    _message = const [];
    notifyListeners();
  }

  bool _current(int revision) => !_closed && revision == _revision;

  String _errorText(String label, Exception error) => switch (error) {
    MoyeError(code: 'hidden_source') =>
      book?.reading?.canonOnly == true
          ? '${error.message}，请先从“更多操作”切回“经注疏合读”。'
          : '${error.message}，请关闭“移除版权页”后再跳转。',
    MoyeError(code: 'invalid_source') => '原文位置无效或已过期，请重新定位。${error.message}',
    MoyeError() => error.message,
    PlatformException() => '系统操作失败：${error.message ?? error.code}',
    FileSystemException() =>
      '文件操作失败：${error.osError?.message ?? error.message} ${error.path ?? ''}',
    _ => '$label失败：$error',
  };

  Future<void> _run(
    String label,
    Future<void> Function(int revision) action, {
    bool exclusive = false,
  }) async {
    if (_closed || _exclusive) return;
    final revision = ++_revision;
    _exclusive = exclusive;
    activity = label;
    _message = const [];
    notifyListeners();
    try {
      await action(revision);
    } on Exception catch (error) {
      if (!_current(revision)) return;
      _report(_errorText(label, error), MessageKind.failure);
    } finally {
      if (_current(revision)) {
        if (_closeRequested) {
          _message = [
            (text: '请再次关闭窗口退出。', kind: MessageKind.neutral),
            ..._message,
          ];
          _closeRequested = false;
        }
        _exclusive = false;
        activity = null;
        notifyListeners();
      }
    }
  }

  void _activate(QueueEntry entry) {
    _active = entry;
    entry
      .._sample = null
      .._sampleOrigin = null;
    _sampleRequest = null;
    _samples = null;
    _sampleWarning = null;
    final warnings = entry.warnings;
    _report(
      entry.error ?? (warnings.isEmpty ? null : warnings.join('\n')),
      entry.error == null ? MessageKind.notice : MessageKind.failure,
    );
  }

  Future<void> select(QueueEntry entry) async {
    if (_closed || busy || entry == selected || !_queue.contains(entry)) return;
    _activate(entry);
    if (entry.book == null && entry.error == null) {
      await reloadPreview();
    } else {
      notifyListeners();
    }
  }

  Future<void> reloadPreview() {
    if (book != null) {
      return part == BookPart.contents ? loadOutline() : goTo(0);
    }
    return _run(
      '加载预览',
      (revision) => _loadFile(revision, selected!),
      exclusive: true,
    );
  }

  Future<void> _loadFile(
    int revision,
    QueueEntry entry, {
    bool activate = true,
  }) async {
    try {
      final next = await entry._openFile(_engine);
      try {
        if (!_current(revision)) return;
        await _refresh(
          revision,
          entry,
          next,
          next.manuscript?.publication ?? entry.publication,
        );
        if (!_current(revision)) return;
        if (next.manuscript case final saved?) entry._adopt(saved);
        entry
          .._book = next
          .._markSaved()
          .._error = null;
        if (activate) _activate(entry);
      } finally {
        if (!_closed && entry.book == null) await _engine.close(next.session);
      }
    } on Exception catch (error) {
      entry._error = _errorText('打开文档', error);
      rethrow;
    }
  }

  Future<void> resetToExample() => _run(
    '排印示例',
    (revision) => _open(
      revision,
      _engine.open(example, options),
      example,
      asExample: true,
    ),
    exclusive: true,
  );

  Future<void> _closeEntry(QueueEntry entry) async {
    if (entry.book case final book?) await _engine.close(book.session);
  }

  Future<void> closeEntry(QueueEntry entry) {
    if (_queue.length == 1 && selected == entry) return resetToExample();
    return _run('移除文稿', (revision) async {
      final index = _queue.indexOf(entry);
      if (index < 0) throw const MoyeError('queue', '文稿已不在队列中。');
      await _closeEntry(entry);
      if (!_current(revision)) return;
      _queue.removeAt(index);
      if (_active == entry) {
        _activate(index < _queue.length ? _queue[index] : _queue.last);
        if (book == null && !failed) await _loadFile(revision, selected!);
      }
    }, exclusive: true);
  }

  Future<void> openDraft(
    Manuscript manuscript, {
    bool replace = false,
    Preferences? scanSettings,
    bool preserveCharacters = false,
    List<SourceSpan>? suspectColumns,
    String? collationNotes,
  }) => _run('排印文稿', (revision) {
    if (replace && edition != null) throw _readOnly;
    final settings = scanSettings?.layout ?? options;
    final layout = preserveCharacters
        ? settings.copyWith(traditional: false)
        : settings;
    return _open(
      revision,
      _engine.open(manuscript, layout),
      manuscript,
      replace: replace && !hasPlatesOrOrigins,
      layout: layout,
      style: scanSettings?.style,
      suspectColumns: suspectColumns,
      collationNotes: collationNotes,
    );
  });

  Future<void> openFile([String? path]) => _run('打开文档', (revision) async {
    if (!mobile) {
      return _enqueue(revision, path == null ? await pickDocuments() : [path]);
    }
    Future<void> open(String file) =>
        _open(revision, _engine.openFile(file, options), null, path: file);
    return path == null ? pickMobileDocument(open) : open(path);
  }, exclusive: true);

  Future<void> saveManuscript(Rect origin, {Directory? directory}) =>
      _run('保存书稿', (revision) async {
        final entry = selected;
        final opened = entry?.book;
        if (entry == null || opened == null) {
          throw const MoyeError('queue', '请先打开文稿。');
        }
        if (entry.isEdition) throw _readOnly;
        final receipt = await saveManuscriptFile(
          title: opened.title,
          directory: directory,
          shareOrigin: origin,
          write: (path) => _engine.saveManuscript(
            opened.session,
            path,
            entry.publication,
            draft: entry.draft,
            suspectColumns: entry._suspectColumns,
            collationNotes: entry._collationNotes,
          ),
        );
        if (!_current(revision)) return;
        if (receipt == null) {
          _report('已取消，未保存书稿。', MessageKind.neutral);
        } else if (receipt.viaShare) {
          _report('${receipt.status}。无法确认保存，仍保留未保存提示。');
        } else {
          entry._markSaved();
          _report(receipt.status, MessageKind.saved);
        }
      }, exclusive: true);

  Future<void> openFolder() => _run('添加文件夹', (revision) async {
    await _enqueue(revision, await pickFolder());
  }, exclusive: true);

  Future<void> openPaths(
    List<String> paths, {
    Map<String, Uint8List> bookmarks = const {},
  }) => _run(
    '添加文档',
    (revision) => _enqueue(revision, paths, bookmarks: bookmarks),
    exclusive: true,
  );

  Future<void> _enqueue(
    int revision,
    List<String> paths, {
    Map<String, Uint8List> bookmarks = const {},
  }) async {
    if (paths.isEmpty || !_current(revision)) return;
    _scanning = true;
    activity = '正在扫描文档…';
    notifyListeners();
    late final ScanResult scan;
    try {
      scan = await withFileAccess(bookmarks.values, () => scanDocuments(paths));
    } finally {
      _scanning = false;
    }
    if (!_current(revision)) return;
    final (:files, :errors) = scan;
    if (_closeRequested) {
      _report(
        ['扫描已结束，未添加新文稿。', ...errors].join('\n'),
        errors.isEmpty ? MessageKind.neutral : MessageKind.failure,
      );
      return;
    }
    final known = _queue.map((e) => e.path).nonNulls.map(documentKey).toSet();
    final added = [
      for (final path in files.keys)
        if (known.add(documentKey(path)))
          QueueEntry._file(
            path,
            options,
            BookOptions(style: publication.style),
            bookmarks[files[path]],
          ),
    ];
    if (added.isEmpty && errors.isEmpty) {
      _report(
        files.isEmpty ? '请选择 $documentTypes，或包含这些文档的文件夹。' : '这些文档已在队列中。',
        files.isEmpty ? MessageKind.failure : MessageKind.notice,
      );
      return;
    }
    if (added.isNotEmpty) {
      final sample = showingExample ? _active : null;
      _queue.addAll(added);
      _activate(added.first);
      activity = '加载预览 · ${added.first.name}';
      notifyListeners();
      if (sample != null) await _closeEntry(sample);
      try {
        await _loadFile(revision, added.first);
      } on Exception catch (error) {
        errors.insert(0, _errorText('加载预览', error));
      }
    }
    if (errors.isNotEmpty) {
      _prependFailure(errors.join('\n'));
    }
  }

  Future<void> openLocation(String path, {bool folder = false}) =>
      _run('系统打开', (_) {
        final entry = _queue.where((e) => e.path == path).firstOrNull;
        Future<void> open() => openLocal(path, folder: folder);
        final output = _output;
        if (entry == null &&
            output != null &&
            p.equals(p.dirname(path), output.directory.path)) {
          return output.withAccess(open);
        }
        return withFileAccess([?entry?._bookmark], open);
      }, exclusive: true);

  Future<PageResult> _readPage(
    OpenBook opened,
    BookOptions book,
    BookPart part,
    int index, {
    bool deferTargets = true,
  }) {
    if (opened.edition == null) {
      return _engine.page(
        opened.session,
        index,
        part: part,
        book: book,
        deferTargets: deferTargets,
      );
    }
    if (part != BookPart.cover && !opened.edition!.canRender) {
      throw const MoyeError('render_unavailable', Edition.noPreview);
    }
    return _engine.editionPage(opened.session, index, part: part, book: book);
  }

  Future<BookPage> _cover(OpenBook opened, BookOptions book) async {
    final result = await _readPage(opened, book, BookPart.cover, 0);
    return result.page ?? (throw const MoyeError('page', '未能载入封面。'));
  }

  Future<BookPage> previewCover(BookStyle style) =>
      _cover(book!, publication.withStyle(style));

  Future<Reader> previewLayout() async {
    final entry = _active!;
    final opened = await _engine.openPreview(entry.book!.session);
    final trial = Reader._preview(_engine);
    final copy = QueueEntry._(
      opened,
      null,
      null,
      entry._options,
      entry.publication,
    );
    trial._queue.add(copy);
    trial._activate(copy);
    var ready = false;
    try {
      final at = entry._anchor;
      final index = at == null
          ? 0
          : (await _engine.locateRetained(
              opened.session,
              at,
              plate: entry._page?.standalonePlate == true,
            )).index;
      await trial._refresh(
        0,
        copy,
        opened,
        entry.publication,
        part: BookPart.body,
        index: index,
        at: at,
      );
      ready = true;
      return trial;
    } finally {
      if (!ready) trial.dispose();
    }
  }

  Future<void> applyLayout(
    LayoutOptions layout,
    BookOptions book, {
    Source? at,
  }) => _change(
    layout,
    book,
    at: at,
    focus: part == BookPart.cover && !book.style.cover ? BookPart.body : null,
  );

  Future<BookPage> previewTemplate(
    BodyTemplate template, {
    bool fullGrid = false,
  }) async {
    // Never reconfigure the reader's session, even when it shows the example.
    final book = BookOptions(
      style: defaultStyle.withFace(template.face).withPaper(template.paper),
      supplement: publication.supplement,
    );
    final sample = await _engine.open(
      fullGrid ? gridExample : example,
      template.applyTo(options),
    );
    try {
      final result = await _engine.page(sample.session, 0, book: book);
      return result.page ?? (throw const MoyeError('page', '未能载入示例正文。'));
    } finally {
      if (!_closed) await _engine.close(sample.session);
    }
  }

  // Measuring a printed index with deferred targets never paginates the
  // manuscript. Folded books normally already know its length from body 0.
  Future<ReadingSpread?> readSpread() async {
    final opened = book;
    final current = visiblePage;
    if (busy ||
        _closed ||
        opened == null ||
        current == null ||
        current.part == BookPart.cover) {
      return null;
    }
    final revision = _revision;
    final style = publication;
    bool valid() =>
        _current(revision) &&
        book == opened &&
        current == visiblePage &&
        style == publication;
    final original = opened.edition;
    var contents = original == null
        ? outlinePreview?.progress ?? (ready: 0, total: null)
        : (ready: original.contentsPages, total: original.contentsPages);
    var body = progress;
    BookPage? measured;
    // The index length matters only at the boundary or when verso isn't
    // supplied (full rails). Original PDFs have their own physical ordinals.
    if (current.part == BookPart.body &&
        (!options.halfRail ||
            current.index == 0 ||
            current.index == 1 && current.verso)) {
      while (contents.total == null) {
        final probe = await _readPage(
          opened,
          style,
          BookPart.contents,
          contents.ready * 2,
        );
        if (!valid()) return null;
        if (probe.progress.total == null &&
            probe.progress.ready <= contents.ready) {
          throw const MoyeError('page', '无法确定印刷目录的页数。');
        }
        contents = probe.progress;
        measured = probe.page;
      }
    }
    final onLeft = switch (current.original) {
      final page? => (page.index - (original!.hadCover ? 1 : 0)).isOdd,
      _ when options.halfRail => current.verso,
      _ when current.part == BookPart.contents => current.index.isOdd,
      _ => (contents.total! + current.index).isOdd,
    };
    var part = current.part;
    var index = current.index + (onLeft ? -1 : 1);
    if (index < 0) {
      part = BookPart.contents;
      index = contents.total! - 1;
    } else if (part == BookPart.contents && index == contents.total) {
      part = BookPart.body;
      index = 0;
    }
    BookPage? other;
    if (part == BookPart.contents && measured?.index == index) {
      other = measured;
    } else if (part != BookPart.body || index != body.total) {
      final result = await _readPage(opened, style, part, index);
      if (!valid()) return null;
      other = result.page;
      if (part == BookPart.contents) {
        contents = result.progress;
      } else {
        body = result.progress;
      }
    }
    if (onLeft && other == null) {
      throw const MoyeError('page', '未能载入对开的右页。');
    }
    return ReadingSpread._(
      onLeft ? other! : current,
      onLeft ? current : other,
      contents,
      body,
    );
  }

  // Only an explicit interaction moves the reading anchor to the other leaf.
  bool activateLeaf(ReadingSpread spread, BookPage leaf) {
    final current = visiblePage;
    if (_closed || busy || current == null || spread.partner(current) != leaf) {
      return false;
    }
    final entry = _active!;
    if (leaf.part == BookPart.body) {
      entry._showBody((page: leaf, progress: spread.body));
    } else {
      entry
        .._part = BookPart.contents
        .._outline = (page: leaf, progress: spread.contents)
        .._outlineAnchor = leaf.glyphs.firstOrNull?.source
        .._outlineFailure = null;
    }
    notifyListeners();
    return true;
  }

  // Contents offsets belong to the printed index, never to the body session's
  // locate operation. Search the ordered source bounds of Rust leaves on reflow.
  Future<OutlinePreview> _contents(
    OpenBook opened,
    BookOptions book,
    int index, {
    Source? anchor,
  }) async {
    if (anchor?.block == 0) index = 0;
    var low = 0;
    int? high;
    while (high == null || low <= high) {
      final result = await _readPage(opened, book, BookPart.contents, index);
      final leaf = result.page;
      if (leaf == null) {
        if (anchor == null) {
          throw MoyeError('page', '已超出目录范围，共 ${result.progress.ready} 页。');
        }
        high = result.progress.ready - 1;
      } else if (anchor != null && anchor.before(leaf.glyphs.first.source)) {
        high = index - 1;
      } else if (anchor != null &&
          anchor.block > 0 &&
          (leaf.isContentsOverview || leaf.glyphs.last.source.before(anchor))) {
        // Volume names repeat on the overview. Only detail pages are ordered.
        low = index + 1;
        if (result.progress.total case final total?) high ??= total - 1;
      } else {
        return (page: leaf, progress: result.progress);
      }
      index = high == null ? index * 2 + 1 : (low + high) ~/ 2;
    }
    // A standalone volume leaves a gap between detail pages.
    if (anchor != null) {
      final first = await _readPage(opened, book, BookPart.contents, 0);
      final leaf = first.page;
      if (leaf != null &&
          leaf.isContentsOverview &&
          leaf.glyphs.any((g) => g.source.block == anchor.block)) {
        return (page: leaf, progress: first.progress);
      }
    }
    throw const MoyeError('page', '无法在新目录中找到原来的位置。');
  }

  Future<void> _refresh(
    int revision,
    QueueEntry entry,
    OpenBook opened,
    BookOptions book, {
    BookPart part = BookPart.cover,
    int index = 0,
    Source? at,
    Source? contentsAnchor,
  }) async {
    if (part == BookPart.cover && !book.style.cover) part = BookPart.contents;
    if (!_current(revision)) return;
    // Rebinding never changes either original leaf. Request a bitmap only
    // when the reader actually visits that part, not when editing the slip.
    PageResult? body;
    if (opened.edition == null) {
      body = await _engine.page(opened.session, index, book: book);
      if (at == null &&
          body.page == null &&
          index > 0 &&
          body.progress.ready > 0) {
        body = await _engine.page(
          opened.session,
          body.progress.ready - 1,
          book: book,
        );
      }
      if (!_current(revision)) return;
    }
    final cover = part == BookPart.cover ? await _cover(opened, book) : null;
    var contents = opened.edition == null ? null : entry._outline;
    String? outlineFailure;
    if (part == BookPart.contents && opened.edition?.canRender != false) {
      try {
        contents ??= await _contents(
          opened,
          book,
          entry._outline?.page.index ?? 0,
          anchor: contentsAnchor,
        );
      } on MoyeError catch (error) {
        // A failed first raster must not discard an already verified PDF.
        if (opened.edition == null || error.code != 'render_failed') rethrow;
        outlineFailure = '${error.message} 仍可调整封面或另存保版 PDF。';
      }
    }
    if (!_current(revision)) return;
    if (body != null) {
      entry._showBody(body, at);
      entry._sampleOrigin = null;
      entry._outlineAnchor =
          contentsAnchor ?? contents?.page.glyphs.firstOrNull?.source;
    } else {
      entry._progress = opened.progress;
    }
    entry
      .._publication = book
      .._part = part
      .._cover = cover
      .._outlineFailure = outlineFailure
      .._outline = contents;
  }

  Future<void> _open(
    int revision,
    Future<OpenBook> opening,
    Manuscript? manuscript, {
    String? path,
    bool asExample = false,
    bool replace = false,
    LayoutOptions? layout,
    BookStyle? style,
    List<SourceSpan>? suspectColumns,
    String? collationNotes,
  }) async {
    final next = await opening;
    var adopted = false;
    try {
      if (!_current(revision)) return;
      final entry = QueueEntry._(
        next,
        manuscript,
        path,
        layout ?? options,
        replace && selected != null
            ? publication
            : BookOptions(
                style: style ?? publication.style,
                supplement: collationNotes != null && publication.supplement,
              ),
      );
      entry._suspectColumns = suspectColumns;
      if (manuscript case ScanManuscript(
        digest: final digest?,
        bookmark: final bookmark?,
      )) {
        entry._scanBookmarks[digest] = bookmark;
      }
      entry._collationNotes =
          collationNotes ?? (replace ? this.collationNotes : null);
      if (next.manuscript case final saved?) entry._adopt(saved);
      await _refresh(revision, entry, next, entry.publication);
      if (!_current(revision)) return;
      entry._markSaved();
      if (manuscript != null && !asExample) {
        entry._savedOpening = false;
        entry._unsavedText = true;
      }
      final retired = <QueueEntry>[];
      if (showingExample && _active != null) retired.add(_active!);
      if (asExample) {
        retired.addAll(_queue);
        _queue.clear();
      } else if (replace && selected != null) {
        entry._previous = selected!.lastSaved;
        retired.add(selected!);
        _queue[_queue.indexOf(selected!)] = entry;
      } else {
        _queue.add(entry);
      }
      _activate(entry);
      adopted = true;
      for (final old in retired) {
        await _closeEntry(old);
      }
    } finally {
      if (!_closed && !adopted) await _engine.close(next.session);
    }
  }

  Future<void> _edit(
    int revision,
    Future<OpenBook> editing, {
    Manuscript? updated,
    int? returnTo,
    Source? at,
    bool inkOnly = false,
    bool readingOnly = false,
    bool focusPlate = false,
  }) async {
    final next = await editing;
    if (!_current(revision)) return;
    var index = returnTo ?? page?.index ?? 0;
    final previous = draft;
    // Rust has committed the edit in place. Never reuse the old page's ranges.
    if (at == null) {
      _active!._undo =
          previous != null && next.canUndo && next.undoCorrection == null
          ? (draft: previous, page: index)
          : null;
    }
    if (!readingOnly) {
      _active!._unsavedText = next.canRestore || !_active!._savedOpening;
    }
    _active!
      .._draft = updated
      .._book = next
      .._invalidateOutput()
      .._progress = next.progress
      .._page = null
      .._anchor = null
      .._noteTarget = null
      .._proofTarget = null
      .._suspectColumns = inkOnly ? _active!._suspectColumns : null
      .._sample = null
      .._sampleOrigin = null
      .._cover = null
      .._outline = null
      .._part = BookPart.body
      .._outlineAnchor = null;
    // Publish the invalidation before the next page read can yield a frame.
    notifyListeners();
    if (at != null) {
      final target = await _engine.locateRetained(
        next.session,
        at,
        plate: focusPlate,
      );
      if (!_current(revision)) return;
      index = target.index;
      at = target.source;
    }
    await _refresh(
      revision,
      _active!,
      next,
      publication,
      part: BookPart.body,
      index: index,
      at: at,
    );
    if (_current(revision) && at != null && !inkOnly) {
      _active!._proofTarget = at;
    }
  }

  // Only the editable text buffer needs a mirror of the cut. Read the original
  // endpoint leaves, never the intervening pages or the reflowed document.
  Future<Manuscript> _cutDraft(
    Manuscript manuscript,
    BookPage visible,
    ColumnRange? columns,
    PageRanges? pages,
  ) async {
    var cached = visible;
    Future<BookPage> leaf(int index) async {
      if (cached.index == index) return cached;
      final result = await _engine.page(
        book!.session,
        index,
        book: publication,
      );
      return cached =
          result.page ??
          (throw MoyeError('page', '正文共 ${result.progress.ready} 页，页码超出范围。'));
    }

    SourceSpan span(Glyph first, Glyph last) => (
      start: first.source,
      end: (block: last.source.block, byte: last.endByte),
    );

    final preserve = book!.reading?.hiddenBlocks ?? const <int>{};
    if (columns != null) {
      Future<Iterable<Glyph>> glyphs(BodyColumn point) async {
        final page = await leaf(point.index);
        final hits = page.glyphs.where((g) => g.column == point.column);
        if (hits.isEmpty) {
          throw const MoyeError('invalid_column', '请选择有文字的正文列。');
        }
        return hits;
      }

      final first = (await glyphs(columns.start)).first;
      final last = (await glyphs(columns.end)).last;
      return manuscript.without([span(first, last)], preserve: preserve);
    }
    final spans = <SourceSpan>[];
    for (final range
        in pages?.ranges ?? [(start: visible.index, end: visible.index)]) {
      var start = range.start, end = range.end;
      if ((await leaf(start)).standalonePlate ||
          (await leaf(end)).standalonePlate) {
        throw const MoyeError('invalid_page', '请以文字页为起止页；整叶图版请在图版设置中移除。');
      }
      while (start <= end && (await leaf(start)).glyphs.isEmpty) {
        start++;
      }
      if (start > end) {
        throw const MoyeError('invalid_page', '空面没有可删除的正文，请调整下一面的行款。');
      }
      final first = (await leaf(start)).glyphs.first;
      while (end > start && (await leaf(end)).glyphs.isEmpty) {
        end--;
      }
      final last = (await leaf(end)).glyphs.last;
      spans.add(span(first, last));
    }
    return manuscript.without(spans, preserve: preserve);
  }

  Future<void> remove(int? column) => _remove(column: column);
  Future<void> removeColumns(ColumnRange columns) => _remove(columns: columns);
  Future<void> removePages(PageRanges pages) => _remove(pages: pages);

  Future<void> _remove({
    int? column,
    ColumnRange? columns,
    PageRanges? pages,
  }) => _run('更新文稿', (revision) async {
    if (edition != null) throw _readOnly;
    final previous = page;
    if (previous == null || part != BookPart.body) {
      throw const MoyeError('page', '请先打开正文页。');
    }
    final id = book!.session;
    Manuscript? updated;
    if (draft case final manuscript?) {
      final point = column == null
          ? null
          : (index: previous.index, column: column);
      updated = await _cutDraft(
        manuscript,
        previous,
        point == null ? columns : ColumnRange(point, point),
        pages,
      );
      if (!_current(revision)) return;
    }
    return _edit(
      revision,
      columns != null
          ? _engine.removeColumns(id, columns)
          : pages != null
          ? _engine.removePages(id, pages)
          : _engine.remove(id, previous.index, column: column),
      updated: updated,
    );
  }, exclusive: true);

  Future<void> undo() => _run(undoLabel, (revision) async {
    if (!canUndo) throw const MoyeError('undo', '没有可撤销的操作。');
    if (book!.undoCorrection case final patch?) {
      final text = patch.original;
      final plate = book!.undoIllustration == 'plate';
      final updated = text == null
          ? draft
          : await draft?.replace(patch.range, text);
      if (!_current(revision)) return;
      return _edit(
        revision,
        _engine.undo(book!.session),
        updated: updated,
        at: plate
            ? (block: patch.range.start.block, byte: 0)
            : patch.range.start,
        focusPlate: plate,
        inkOnly: text == null,
      );
    }
    final previous = _active!._undo;
    return _edit(
      revision,
      _engine.undo(book!.session),
      updated: previous?.draft,
      returnTo: previous?.page,
    );
  }, exclusive: true);

  Future<void> restore() => _run('恢复全部正文', (revision) {
    if (!canRestore) throw const MoyeError('restore', '没有可恢复的修改。');
    return _edit(
      revision,
      _engine.restore(book!.session),
      updated: _active!._original,
    );
  }, exclusive: true);

  Future<void> view(BookPart next) async {
    final entry = _active;
    if (busy ||
        _closed ||
        entry == null ||
        visiblePage == null ||
        part == next) {
      return;
    }
    if (next == BookPart.body && page == null) return goTo(0);
    if (next == BookPart.contents) return loadOutline();
    if (next == BookPart.cover) {
      if (!publication.style.cover) return;
      if (entry._cover == null) {
        return _run('排印封面', (revision) async {
          final cover = await _cover(book!, publication);
          if (!_current(revision)) return;
          entry
            .._cover = cover
            .._part = next;
        });
      }
    }
    entry._part = next;
    notifyListeners();
  }

  Future<void> goTo(int index) => _run(edition == null ? '正在排印' : '读取原页', (
    revision,
  ) async {
    if (edition != null && page?.index == index) {
      _active!._part = BookPart.body;
      return;
    }
    final result = await _readPage(book!, publication, BookPart.body, index);
    if (!_current(revision)) return;
    if (result.page == null) _active!._progress = result.progress;
    _active!._showBody(result);
  });

  Future<void> loadOutline([int? index]) async {
    final entry = _active;
    if (entry == null || book == null || busy) return;
    await _run(edition == null ? '排印目录' : '读取原目录', (revision) async {
      final cached = entry._outline;
      if (edition != null &&
          cached != null &&
          (index == null || index == cached.page.index)) {
        entry._part = BookPart.contents;
        return;
      }
      final anchor = index == null ? entry._outlineAnchor : null;
      final preview = await _contents(
        book!,
        publication,
        index ?? entry._outline?.page.index ?? 0,
        anchor: entry._outline == null ? anchor : null,
      );
      if (!_current(revision)) return;
      entry
        .._part = BookPart.contents
        .._outlineFailure = null
        .._outline = preview
        .._outlineAnchor = anchor ?? preview.page.glyphs.firstOrNull?.source;
    }, exclusive: true);
  }

  Future<void> jump(Chapter chapter) => _locate(
    chapter.source,
    bookmark: chapter.bookmarkOnly ? chapter.title : null,
  );

  // A new page object also invalidates results after in-place Rust edits.
  _SampleQuery? get _sampleQuery {
    final body = page;
    if (body == null || edition != null) return null;
    return (
      page: body,
      current: part == BookPart.body ? body.index : null,
      ready: progress.ready,
    );
  }

  Future<void> checkSamples() async {
    final query = _sampleQuery;
    if (_closed || busy || _sampleRequest == query) return;
    _sampleRequest = query;
    _samples = null;
    _sampleWarning = null;
    if (query == null) return;
    try {
      final result = await _engine.samplePages(
        book!.session,
        current: query.current,
      );
      if (_closed || _sampleRequest != query) return;
      _samples = result;
    } on MoyeError catch (error) {
      if (_closed || _sampleRequest != query) return;
      _sampleWarning = '未能查询正文样页：${error.message}';
    }
    if (_sampleQuery == query) notifyListeners();
  }

  Future<void> showSample(SamplePage target) async {
    if (busy || samples?.samples.contains(target) != true) return;
    await _run('查看${target.kind.label}', (revision) async {
      final entry = _active!;
      final result = await _engine.page(
        book!.session,
        target.index,
        book: publication,
      );
      if (!_current(revision)) return;
      if (result.page?.glyphs.any((g) => g.source == target.source) != true) {
        throw const MoyeError('page', '未能在正文样页中找到原稿位置。');
      }
      entry._sampleOrigin ??= (
        part: part,
        index: page!.index,
        anchor: entry._anchor,
        note: noteTarget,
        contentsAnchor: entry._outlineAnchor,
      );
      entry
        .._showBody(result, target.source)
        .._sample = target;
    }, exclusive: true);
  }

  Future<void> returnFromSample() async {
    final entry = _active;
    final origin = entry?._sampleOrigin;
    if (busy || entry == null || origin == null) return;
    await _run('返回原页', (revision) async {
      // Re-read the original part: visiting a sample can resolve pending links.
      await _refresh(
        revision,
        entry,
        book!,
        publication,
        part: origin.part,
        index: origin.index,
        at: origin.anchor,
        contentsAnchor: origin.contentsAnchor,
      );
      if (_current(revision)) entry._noteTarget = origin.note;
    }, exclusive: true);
  }

  Future<void> followPending(PendingLink link) async {
    if (busy ||
        part != BookPart.contents ||
        visiblePage?.pendingLinks.contains(link) != true) {
      return;
    }
    await _locate(link.target);
  }

  Future<void> followNote(NoteLink link) async {
    if (busy ||
        part != BookPart.body ||
        page?.noteLinks.contains(link) != true) {
      return;
    }
    await _locate(link.target, note: true);
  }

  Future<PageResult> proofPage(OpenBook opened, int index) {
    if (opened.edition != null) throw _readOnly;
    if (book != opened) throw const MoyeError('stale', '当前文稿已变更，请重新核查。');
    return _engine.proofPage(opened.session, index, publication);
  }

  Future<List<OpeningParagraph>> openingText(BookPage leaf) async {
    if (edition != null) throw _readOnly;
    if (leaf != visiblePage || leaf.part != BookPart.body) {
      throw const MoyeError('stale', '当前书页已变更，请重新对照。');
    }
    final anchors = SplayTreeMap<int, Source>();
    for (final glyph in leaf.glyphs) {
      anchors.putIfAbsent(glyph.source.block, () => glyph.source);
    }
    if (anchors.isEmpty) return const [];
    return _engine.openingText(book!.session, anchors.values.toList());
  }

  Future<Witness> witness(QueueEntry entry) async {
    if (!_queue.contains(entry)) throw const MoyeError('queue', '文稿已移除。');
    return _readWitness(entry);
  }

  Future<Witness> _readWitness(QueueEntry entry) async {
    final temporary = entry.book == null;
    final opened = entry.book ?? await entry._openFile(_engine);
    try {
      if (opened.edition != null) throw _readOnly;
      return await _engine.collationSource(opened.session);
    } finally {
      if (temporary && !_closed) await _engine.close(opened.session);
    }
  }

  Future<Witness?> pickWitness() async {
    Witness? result;
    Future<void> read(String path) async {
      result = await _readWitness(
        QueueEntry._file(
          path,
          options.copyWith(traditional: false),
          publication,
          null,
        ),
      );
    }

    if (mobile) {
      await pickMobileDocument(read);
    } else {
      final paths = await pickDocuments();
      if (paths.length > 1) throw const MoyeError('input', '请选择一份乙本。');
      if (paths.isNotEmpty) await read(paths.single);
    }
    return result;
  }

  Future<void> locateProof(Source source) => _locate(source, proof: true);

  Future<void> _locate(
    Source source, {
    bool note = false,
    bool proof = false,
    String? bookmark,
  }) => _run('正在定位', (revision) async {
    if (edition != null) throw _readOnly;
    final id = book!.session;
    final index = await _engine.locate(id, source);
    if (!_current(revision)) return;
    final result = await _engine.page(id, index, book: publication);
    if (!_current(revision)) return;
    _active!._showBody(result, source);
    if (note) _active!._noteTarget = source;
    if (proof) _active!._proofTarget = source;
    if (bookmark != null) {
      final target = page!.glyphs.where((g) => g.source == source).firstOrNull;
      _report(
        '已定位「$bookmark」：正文第 ${index + 1} 页'
        '${target == null ? '' : '，右起第 ${target.column + 1} 列'}',
      );
    }
  });

  void saveTemplates(Map<String, BodyTemplate> next) {
    _remember(templates: Map.unmodifiable(next));
    notifyListeners();
  }

  Future<void> configure(LayoutOptions next, {Source? at}) =>
      _change(next, publication, at: at);

  Future<void> setName(SourceSpan range, bool enabled, {BookPage? leaf}) =>
      _correct(leaf ?? page, range, mark: enabled);

  Future<List<BookAnnotation>> annotationsAt(
    BookPage leaf,
    SourceSpan range,
  ) async {
    if (edition != null) throw _readOnly;
    if (leaf != page || part != BookPart.body) {
      throw const MoyeError('stale_selection', '书页已变，请重新选字。');
    }
    return _engine.annotationsAt(
      book!.session,
      range,
      leaf.originalText(range),
    );
  }

  Future<void> annotate(
    BookPage leaf,
    BookAnnotation item, {
    bool remove = false,
  }) => _run(remove ? '移除评点' : '写入评点', (revision) {
    if (edition != null) throw _readOnly;
    if (leaf != page || part != BookPart.body) {
      throw const MoyeError('stale_selection', '书页已变，请重新选字。');
    }
    return _edit(
      revision,
      _engine.annotate(
        book!.session,
        item,
        leaf.originalText(item.range),
        remove: remove,
      ),
      at: item.range.start,
      updated: draft,
      inkOnly: true,
    );
  }, exclusive: true);

  Future<void> showAnnotations(bool visible) =>
      _run(visible ? '显示评点' : '隐藏评点', (revision) async {
        if (edition != null) throw _readOnly;
        final leaf = page;
        if (part != BookPart.body ||
            leaf == null ||
            leaf.annotationsVisible == null) {
          throw const MoyeError('page', '请先打开有评点的文稿正文。');
        }
        final id = book!.session;
        final entry = _active!;
        await _engine.showAnnotations(id, visible);
        if (!_current(revision)) return;
        try {
          final fresh = await _engine.page(id, leaf.index, book: publication);
          if (!_current(revision)) return;
          entry._page =
              fresh.page ?? (throw const MoyeError('page', '无法重新读取当前页。'));
          entry._progress = fresh.progress;
          entry._invalidateOutput();
        } on MoyeError {
          if (_current(revision)) {
            await _engine.showAnnotations(id, leaf.annotationsVisible!);
          }
          rethrow;
        }
      }, exclusive: true);

  Future<void> replace(BookPage leaf, SourceSpan range, String text) =>
      _correct(leaf, range, replacement: text);

  Future<void> setPlate(
    BookPage leaf,
    SourceSpan range, {
    int? columns,
    String caption = '',
    Uint8List? image,
  }) => _illustrate(
    leaf,
    range,
    plate: true,
    columns: columns,
    caption: caption,
    image: image,
  );

  Future<void> setFolio(BookPage leaf, SourceSpan range, Json? folio) =>
      _illustrate(leaf, range, plate: false, folio: folio);

  Future<void> _illustrate(
    BookPage leaf,
    SourceSpan range, {
    required bool plate,
    Json? folio,
    int? columns,
    String caption = '',
    Uint8List? image,
  }) => _run(plate ? '调整图版' : '标记原叶', (revision) async {
    if (edition != null) throw _readOnly;
    if (leaf != page || part != BookPart.body) {
      throw const MoyeError('stale_selection', '书页已变，请重新选字。');
    }
    final block = range.start.block;
    // A plate is placed at the paragraph head. Its selected word can be on
    // a later page even when the image itself only spans a few columns.
    final anchor = leaf.plateSpecs[block]?.anchor;
    final source = anchor == range
        ? leaf.plateSources['$block'] as String?
        : null;
    final expected = source ?? leaf.originalText(range);
    final id = book!.session;
    final focus = plate && columns != null || !plate && leaf.standalonePlate;
    await _edit(
      revision,
      plate
          ? _engine.setPlate(
              id,
              range,
              expected,
              columns: columns,
              caption: caption,
              image: image,
            )
          : _engine.setFolio(id, range, expected, folio),
      updated: draft,
      at: focus ? (block: block, byte: 0) : range.start,
      focusPlate: focus,
      inkOnly: true,
    );
  }, exclusive: true);

  Future<FlowSelection> flowChoice(BookPage leaf, SourceSpan range) async {
    if (edition != null) throw _readOnly;
    if (leaf != page || part != BookPart.body) {
      throw const MoyeError('stale_selection', '书页已变，请重新选字。');
    }
    return _engine.flowChoice(book!.session, range, leaf.originalText(range));
  }

  Future<void> setFlow(BookPage leaf, SourceSpan range, FlowChoice choice) =>
      _correct(leaf, range, flow: choice);

  Future<void> setCanonOnly(bool enabled) => _run('切换经注疏', (revision) async {
    if (edition != null) throw _readOnly;
    await _edit(
      revision,
      _engine.setCanonOnly(book!.session, enabled),
      updated: draft,
      at: _active!._anchor ?? (block: 0, byte: 0),
      inkOnly: true,
      readingOnly: true,
    );
    if (_current(revision)) {
      _report(enabled ? '只看经文：预览和导出均隐藏手动标记的注疏。' : '已切回经注疏合读。');
    }
  }, exclusive: true);

  Future<void> _correct(
    BookPage? leaf,
    SourceSpan range, {
    String? replacement,
    bool? mark,
    FlowChoice? flow,
  }) => _run(
    flow != null
        ? '调整行款与分层'
        : mark == null
        ? '校改文字'
        : '标记专名',
    (revision) async {
      if (edition != null) throw _readOnly;
      if (leaf == null || leaf != page || part != BookPart.body) {
        throw const MoyeError('stale_selection', '书页已变，请重新选字。');
      }
      final expected = leaf.originalText(range);
      final updated = replacement == null
          ? draft
          : await draft?.replace(range, replacement);
      if (!_current(revision)) return;
      final id = book!.session;
      await _edit(
        revision,
        flow != null
            ? _engine.setFlow(id, range, expected, flow)
            : mark == null
            ? _engine.replace(id, range, expected, replacement!)
            : _engine.markName(id, range, expected, mark),
        at: range.start,
        updated: updated,
        inkOnly: replacement == null,
      );
    },
    exclusive: true,
  );

  Future<void> applyTemplate(BodyTemplate template, {Source? at}) => _change(
    template.applyTo(options),
    publication.withStyle(
      publication.style.withFace(template.face).withPaper(template.paper),
    ),
    at: at,
    focus: part == BookPart.cover ? BookPart.body : null,
  );

  Future<void> setStyle(BookStyle next) => _change(
    options,
    publication.withStyle(next),
    focus: next.cover ? BookPart.cover : null,
  );

  Future<void> setFace(BodyFace face) =>
      _change(options, publication.withStyle(publication.style.withFace(face)));

  Future<void> setSupplement(bool enabled) => _change(
    options,
    BookOptions(
      style: publication.style,
      title: publication.title,
      author: publication.author,
      supplement: enabled,
    ),
    remember: false,
  );

  Future<void> setPaper(BodyPaper paper) => _change(
    options,
    publication.withStyle(publication.style.withPaper(paper)),
    focus: part == BookPart.cover ? BookPart.body : null,
  );

  Future<void> resetStyle() => edition == null
      ? _change(const LayoutOptions(), publication.withStyle(defaultStyle))
      : setStyle(defaultStyle.withBodyOf(publication.style));

  Future<void> setSlip({required String? title, required String? author}) {
    final name = title?.trim();
    return _change(
      options,
      BookOptions(
        style: publication.style,
        supplement: publication.supplement,
        title: name == null || name.isEmpty ? null : name,
        author: author?.trim(),
      ),
      focus: BookPart.cover,
      remember: false,
    );
  }

  Future<void> _change(
    LayoutOptions layout,
    BookOptions book, {
    Source? at,
    BookPart? focus,
    bool remember = true,
  }) => _run(edition == null ? '正在重排' : '调整封面', (revision) async {
    final entry = _active!;
    final filterChanged = layout.omitCopyright != options.omitCopyright;
    await _apply(revision, entry, layout, book, at: at, focus: focus);
    if (!_current(revision)) return;
    if (filterChanged) {
      if (entry.book == null) {
        // An all-imprint import has no session until the filter is disabled.
        await _loadFile(revision, entry);
      } else {
        _report(copyrightNotice ?? '已保留版权页');
      }
    }
    if (_current(revision) && remember) {
      _rememberStyle();
    }
  }, exclusive: true);

  void _rememberStyle() {
    if (edition == null) {
      _remember(layout: options, style: publication.style);
    } else {
      _remember(style: publication.style.withBodyOf(_defaults.style));
    }
  }

  Future<void> applyStyleToQueue() => _run('统一队列样式', (revision) async {
    final layout = options;
    final style = publication.style;
    for (final entry in _queue) {
      if (entry == selected) continue;
      try {
        // A saved manuscript has its own slip and layout, unlike a raw import.
        if (entry._pendingManuscript) {
          await _loadFile(revision, entry, activate: false);
          if (!_current(revision)) return;
        }
        final coverOnly = edition != null || entry.isEdition;
        await _apply(
          revision,
          entry,
          coverOnly ? entry._options : layout,
          entry.publication.withStyle(
            coverOnly ? style.withBodyOf(entry.publication.style) : style,
          ),
        );
      } on MoyeError catch (error) {
        throw MoyeError(error.code, '统一样式在《${entry.name}》处停止：${error.message}');
      }
      if (!_current(revision)) return;
    }
    _rememberStyle();
    _report(
      '已统一 ${_queue.length} 份文稿的${edition == null ? '' : '封面'}样式，保留各书题签文字与校改。',
    );
  }, exclusive: true);

  Future<void> _apply(
    int revision,
    QueueEntry entry,
    LayoutOptions layout,
    BookOptions book, {
    Source? at,
    BookPart? focus,
  }) async {
    final reflow = !mapEquals(entry._options.toJson(), layout.toJson());
    if (entry.isEdition &&
        (reflow ||
            book.style.face != entry.publication.style.face ||
            book.style.paper != entry.publication.style.paper)) {
      throw _readOnly;
    }
    final processingChanged =
        entry._options.traditional != layout.traditional ||
        entry._options.omitCopyright != layout.omitCopyright;
    final changed =
        reflow || !mapEquals(entry.publication.toJson(), book.toJson());
    if (!changed && (focus == null || entry._part == focus)) return;
    // Do not open unvisited manuscripts just to change the batch style.
    if (entry.book case final opened?) {
      final id = opened.session;
      var updated = opened;
      final anchor = at ?? entry._anchor;
      RetainedLocation? retained;
      var contentsAnchor = entry._outlineAnchor;
      final result = reflow ? await _engine.configure(id, layout) : null;
      if (!_current(revision)) return;
      try {
        if (processingChanged &&
            (result?.metadata == null || result?.outline == null)) {
          throw const MoyeError('abi', '排版库未返回文字处理后的书目与目录，请更新排版库。');
        }
        if (result != null) {
          if (anchor != null) {
            retained = await _engine.locateRetained(
              id,
              anchor,
              plate: at == null && entry._page?.standalonePlate == true,
            );
            if (!_current(revision)) return;
          }
          updated = opened.reconfigured(result, progress: retained?.progress);
          // Rebind by manuscript position. A wrapped title's continuation
          // byte is meaningful only if its printed text and level survived.
          if (result.outline != null &&
              contentsAnchor != null &&
              contentsAnchor.block > 0) {
            final old = opened.printedOutline.elementAtOrNull(
              contentsAnchor.block - 1,
            );
            final index = updated.printedOutline.indexWhere(
              (e) => e.source == old?.source,
            );
            final unchanged =
                index >= 0 && updated.printedOutline[index] == old;
            contentsAnchor = (
              block: index < 0 ? 1 : index + 1,
              byte: unchanged ? contentsAnchor.byte : 0,
            );
          }
        }
        await _refresh(
          revision,
          entry,
          updated,
          book,
          part: focus ?? entry._part,
          index: retained?.index ?? entry._page?.index ?? 0,
          at: retained?.source ?? anchor,
          contentsAnchor: contentsAnchor,
        );
      } on MoyeError {
        if (reflow && _current(revision)) {
          await _engine.configure(id, entry._options);
        }
        rethrow;
      }
      if (!_current(revision)) return;
      entry._book = updated;
    } else if (processingChanged) {
      // Batch-only imports cached warnings for the previous printing.
      entry._importWarnings = const [];
    }
    if (changed) {
      entry
        .._invalidateOutput()
        .._options = layout
        .._publication = book
        .._unsavedStyle =
            !mapEquals(entry._savedLayout?.toJson(), layout.toJson()) ||
            !mapEquals(entry._savedPublication?.toJson(), book.toJson());
    }
  }

  void _setTarget(BookFormat format, OutputFolder? target) {
    final previous = outputDirectory;
    final folder = target?.directory;
    final sameFolder = folder == null || previous == null
        ? folder == previous
        : p.equals(folder.path, previous.path);
    _output = target;
    if (this.format == format && sameFolder) {
      return;
    }
    if (this.format != format) _remember(format: format);
    for (final entry in _queue) {
      entry._invalidateOutput();
    }
    _message = const [];
  }

  void setFormat(BookFormat format) {
    if (busy || _closed || format == this.format) return;
    _setTarget(format, _output);
    notifyListeners();
  }

  File get _outputPreference {
    final file = _preferencesFile;
    if (file == null) throw const MoyeError('io', '无法访问本机偏好，未记住保存文件夹。');
    return OutputFolder.location(file);
  }

  Future<void> chooseOutput([Directory? directory]) =>
      _changeOutput(directory: directory);

  Future<void> openOutputFolder() async {
    final output = _output;
    if (mobile || busy || output == null) return;
    final status = failed ? const <MessagePart>[] : _message;
    await _run('打开保存文件夹', (_) async {
      await output.withAccess(() async {
        if (!await output.directory.exists()) throw OutputFolder.unavailable;
        await launchLocal(output.directory);
      });
      _message = status;
    }, exclusive: true);
  }

  Future<void> setRememberOutput(bool enabled) =>
      _changeOutput(remember: enabled);

  Future<void> _changeOutput({Directory? directory, bool? remember}) async {
    if (mobile || busy || _closed) return;
    _changingOutput = _run('设置保存位置', (revision) async {
      if (remember == false) {
        final file = _outputPreference;
        if (await file.exists()) await file.delete();
        _rememberOutput = false;
        _report('已清除保存位置记录，下次启动时重新选择。');
        return;
      }
      final persist = remember ?? _rememberOutput;
      var target = remember == true ? _output : null;
      if (target == null) {
        final folder =
            directory ?? await pickOutputDirectory(remember: persist);
        if (!_current(revision) || folder == null) return;
        target = OutputFolder(folder);
      }
      if (persist) target = await target.remember(_outputPreference);
      if (!_current(revision)) return;
      _rememberOutput = persist;
      _setTarget(format, target);
      if (persist) _report('下次启动沿用此保存文件夹。');
    }, exclusive: true);
    await _changingOutput;
  }

  bool deferClose() {
    if (mobile || _closed) return false;
    if (_closeRequested) return true;
    if (!busy) return false;
    _closeRequested = true;
    if (scanning) {
      activity = '正在等待扫描结束…';
      notifyListeners();
    } else if (exporting) {
      stop();
    }
    return true;
  }

  void stop() {
    if (mobile || !exporting || _stop) return;
    _stop = true;
    _pollWait?.complete();
    if (_closed) return;
    activity = _exportActivity();
    notifyListeners();
  }

  String _exportActivity() {
    final entry = _running;
    final progress = _exportProgress;
    if (entry == null) {
      if (_stop) return '正在停止…';
      return '线装 PDF · ${progress?.stage.label ?? '准备版面'} · 已写 ${progress?.pages ?? 0} 叶';
    }
    final batch = '${_finished + 1}/$_batchSize';
    if (progress == null) {
      return '${_stop ? '正在停止' : '生成 ${format.label}'} $batch · ${entry.name}';
    }
    final total = progress.totalPages;
    final pages = total == null
        ? '${progress.pages}'
        : '${progress.pages}/$total';
    return '$batch · ${progress.stage.label} · 已写 $pages 页\n'
        '${_stop ? '等待结果' : format.label} · ${entry.name}';
  }

  Future<ExportResult> _collectExport(int session, int job) async {
    // Only this loop consumes the terminal reply. Stop wakes the delay, never
    // queues a second poll or sends a cancel after the job has been collected.
    var requested = false;
    while (true) {
      if (_stop && !requested) {
        requested = true;
        try {
          if (!await _engine.cancelExport(session, job)) {
            _stopNotice = '停止时本书已进入保存或已经结束。';
          }
        } on MoyeError catch (error) {
          _stopNotice = '未能请求停止本书：${error.message}';
        }
      }
      switch (await _engine.pollExport(session, job)) {
        case ExportDone(:final output):
          return output;
        case final ExportProgress progress:
          if (progress.stopping) {
            _stop = true;
            requested = true;
          }
          _exportProgress = progress;
          final status = _exportActivity();
          if (!_closed && status != activity) {
            activity = status;
            notifyListeners();
          }
      }
      if (_stop && !requested) continue;
      final wait = _pollWait = Completer<void>();
      final tick = Timer(const Duration(milliseconds: 75), wait.complete);
      await wait.future;
      tick.cancel();
      _pollWait = null;
    }
  }

  Future<ExportReceipt?> _generate(
    int revision,
    QueueEntry entry,
    Directory work,
    Rect origin,
    bool share,
  ) async {
    if (!_current(revision) || _stop) return null;
    if (entry == selected && entry.book == null) {
      await _loadFile(revision, entry);
    }
    if (!_current(revision) || _stop) return null;
    // Only viewed manuscripts retain editing sessions. Release a batch-only
    // book before opening the next, even if the exporter rejected it.
    final temporary = entry.book == null;
    final source = entry.book ?? await entry._openFile(_engine);
    final publication = temporary
        ? source.manuscript?.publication ?? entry.publication
        : entry.publication;
    try {
      if (!_current(revision) || _stop) return null;
      if (temporary) {
        entry
          .._importWarnings = source.warnings
          .._batchEdition = source.edition != null;
      }
      if (format.unavailableReason(source.edition) case final reason?) {
        throw MoyeError('export_failed', reason);
      }
      final folder = outputDirectory;
      if (!mobile && folder == null) {
        throw const MoyeError('io', '请先选择保存文件夹。');
      }
      final path = await newOutputPath(folder ?? work, source.title, format);
      if (!_current(revision) || _stop) return null;
      final session = source.session;
      final ExportResult result;
      if (mobile) {
        result = await _engine.export(
          session,
          format,
          path,
          work.path,
          book: publication,
        );
      } else {
        final job = await _engine.startExport(
          session,
          format,
          path,
          work.path,
          book: publication,
        );
        result = await _collectExport(session, job);
      }
      return await finishExport(
        result: result,
        format: format,
        shareOrigin: origin,
        share: share,
      );
    } finally {
      if (temporary && !_closed) await _engine.close(source.session);
    }
  }

  Future<void> export(
    BookFonts fonts,
    BookFormat format,
    Rect origin, {
    bool share = false,
    bool all = false,
  }) => _run('准备生成 ${format.label}', (revision) async {
    final current = selected;
    if (current == null) throw const MoyeError('queue', '请先添加文档或新建文稿。');
    final reason = format.unavailableReason(edition);
    if (reason != null && (!all || mobile || _queue.length == 1)) {
      throw MoyeError('export_failed', reason);
    }
    var target = _output;
    if (!mobile && target == null) {
      if (_rememberOutput) throw OutputFolder.unavailable;
      final folder = await pickOutputDirectory();
      if (!_current(revision) || folder == null) return;
      target = OutputFolder(folder);
    }
    Future<void> generate() async {
      if (!_current(revision)) return;
      if (_stop) {
        _report('已停止，未开始生成。', MessageKind.neutral);
        return;
      }
      _setTarget(format, target);
      await _writeBooks(revision, current, fonts, origin, share, all);
    }

    await _duringExport(() async {
      if (target == null) {
        await generate();
      } else {
        await target.withAccess(generate);
      }
    });
  }, exclusive: true);

  Future<void> exportThreadBound(
    BookFonts fonts,
    PrintBinding binding,
    Rect origin, {
    bool share = false,
  }) => _run('准备线装 PDF', (revision) async {
    final source = selected?.book;
    if (source == null) throw const MoyeError('queue', '请先打开文稿。');
    if (source.edition != null) throw _readOnly;
    var target = _output;
    if (!mobile && target == null) {
      final folder = await pickOutputDirectory();
      if (!_current(revision) || folder == null) return;
      target = OutputFolder(folder);
    }
    Future<void> generate() async {
      final work = await Directory.systemTemp.createTemp('moye-print-');
      try {
        await fonts.writeTo(
          work,
          faces: publication.supplement
              ? BodyFace.values
              : [publication.style.face],
        );
        final paper = binding.paper.name.toUpperCase();
        final path = await newOutputPath(
          target?.directory ?? work,
          source.title,
          BookFormat.pdf,
          label: '线装 $paper',
        );
        if (!_current(revision) || _stop) {
          _report('已停止，未生成线装 PDF。', MessageKind.neutral);
          return;
        }
        final job = await _engine.startPrint(
          source.session,
          path,
          work.path,
          publication,
          binding,
        );
        final result = await _collectExport(source.session, job);
        if (result.booklets == null) {
          throw const MoyeError('export_failed', '未收到线装分册结果，请检查排版库。');
        }
        final receipt = await finishExport(
          result: result,
          format: BookFormat.pdf,
          shareOrigin: origin,
          share: share,
        );
        if (receipt == null) {
          _report('已取消，未保存线装 PDF。', MessageKind.neutral);
          return;
        }
        _report(
          '${receipt.status}（${result.booklets} 册，共 ${result.pages} 叶；按 PDF 书签分册）',
          receipt.viaShare ? MessageKind.notice : MessageKind.saved,
        );
        for (final warning in result.warnings) {
          _appendNotice(warning);
        }
        if (_stopNotice case final notice?) _appendNotice(notice);
      } on MoyeError catch (error) {
        if (error.code != 'cancelled') rethrow;
        _report(error.message, MessageKind.neutral);
      } finally {
        _exportProgress = null;
        await work.delete(recursive: true);
      }
    }

    await _duringExport(() async {
      notifyListeners();
      if (target == null) {
        await generate();
      } else {
        await target.withAccess(generate);
      }
    });
  }, exclusive: true);

  Future<void> exportImage(
    BookFonts fonts,
    PageImage image,
    Rect origin, {
    bool copy = false,
    bool share = false,
  }) => _run(copy ? '复制书页图片' : '生成 PNG', (revision) async {
    final source = selected?.book;
    if (source == null || image.preview != visiblePage) {
      throw const MoyeError('image', '请先打开要保存的书页。');
    }
    if (copy && (!Platform.isMacOS || image.pages != null)) {
      throw const MoyeError('clipboard', '仅 macOS 可复制当前页图片，请改用保存 PNG。');
    }
    var target = _output;
    if (!copy && !mobile && target == null) {
      final folder = await pickOutputDirectory();
      if (!_current(revision) || folder == null) return;
      target = OutputFolder(folder);
    }
    // Resolve the printed contents numbers without navigating or changing
    // the queue's whole-book destination, progress or last receipt.
    Future<BookPage> read(BookPart part, int index) async {
      final result = await _readPage(
        source,
        publication,
        part,
        index,
        deferTargets: false,
      );
      return result.page ??
          (throw MoyeError(
            'page',
            '${part.label}共 ${result.progress.total ?? result.progress.ready} 页，页码超出范围。',
          ));
    }

    await _duringExport(() async {
      notifyListeners();
      bool cancelled() => !_current(revision) || _stop;
      final png = await image.render(
        fonts: fonts,
        options: options,
        read: read,
        cancelled: cancelled,
      );
      if (png == null || cancelled()) {
        _report('已停止，未输出图片。', MessageKind.neutral);
        return;
      }
      if (copy) {
        await macDocuments.invokeMethod<void>('copyPageImage', png);
        _report(
          '已复制当前页图片（${image.width} × ${image.height}）',
          MessageKind.saved,
        );
        return;
      }
      Future<FileReceipt?> save() => cancelled()
          ? Future.value()
          : savePageImage(
              png: png,
              directory: target?.directory,
              title: source.title,
              label: image.label,
              shareOrigin: origin,
              share: share,
            );
      final receipt = target == null
          ? await save()
          : await target.withAccess(save);
      if (receipt == null) {
        _report('已取消，未保存图片。', MessageKind.neutral);
      } else {
        _report(
          receipt.status,
          receipt.viaShare ? MessageKind.notice : MessageKind.saved,
        );
      }
    });
  }, exclusive: true);

  Future<void> _duringExport(Future<void> Function() write) async {
    final done = _exportDone = Completer<void>();
    try {
      await write();
    } finally {
      _batchSize = 0;
      _stop = false;
      _stopNotice = null;
      _exportDone = null;
      done.complete();
    }
  }

  Future<void> _writeBooks(
    int revision,
    QueueEntry current,
    BookFonts fonts,
    Rect origin,
    bool share,
    bool all,
  ) async {
    final batch = all && !mobile;
    final jobs = batch
        ? _queue.where((e) => e.generated == null).toList()
        : [current];
    if (jobs.isEmpty) jobs.addAll(_queue);
    _batchSize = jobs.length;
    _finished = 0;
    notifyListeners();
    Directory? work;
    try {
      work = await Directory.systemTemp.createTemp('moye-');
      await fonts.writeTo(
        work,
        faces: jobs.any((e) => e.publication.supplement || e._pendingManuscript)
            ? BodyFace.values
            : jobs
                  .where((e) => !e.isEdition)
                  .map((e) => e.publication.style.face),
      );
      if (!_current(revision)) return;
      if (!_stop && !mobile) {
        for (final entry in jobs) {
          if (entry.generated != null) entry._invalidateOutput();
        }
      }
      for (final entry in jobs) {
        if (_stop) break;
        _running = entry;
        if (!mobile) entry._error = null;
        activity = _exportActivity();
        notifyListeners();
        try {
          final receipt = await _generate(revision, entry, work, origin, share);
          if (!_current(revision)) return;
          if (receipt == null) {
            if (_stop) break;
            return;
          }
          final result = receipt.result;
          entry
            .._progress = (ready: result.bodyPages, total: result.bodyPages)
            .._error = null
            .._output = receipt;
        } on Exception catch (error) {
          if (!_current(revision)) return;
          if (!mobile && error is MoyeError && error.code == 'cancelled') {
            _stop = true;
            break;
          }
          entry._error = _errorText('生成 ${format.label}', error);
        }
        _running = null;
        _exportProgress = null;
        _finished++;
        notifyListeners();
      }
      final failures = jobs
          .take(_finished)
          .where((e) => e.error != null)
          .length;
      final left = _batchSize - _finished;
      if (left > 0 || batch && _queue.length > 1) {
        final saved = _finished - failures;
        _message = [
          if (left > 0) (text: '已停止，', kind: MessageKind.neutral),
          (
            text: '本次成功 $saved 份',
            kind: saved > 0 ? MessageKind.saved : MessageKind.neutral,
          ),
          if (failures > 0 || left > 0)
            (
              text: '，失败 $failures 份',
              kind: failures > 0 ? MessageKind.failure : MessageKind.neutral,
            ),
          if (left > 0) (text: '，待处理 $left 份', kind: MessageKind.neutral),
          (text: '。', kind: MessageKind.neutral),
        ];
      } else if (current.error case final error?) {
        _report(error, MessageKind.failure);
      } else if (current._output case final receipt?) {
        _report(
          '${receipt.status}（全书 ${receipt.result.pages} 页，正文 ${receipt.result.bodyPages} 页）',
          receipt.viaShare ? MessageKind.notice : MessageKind.saved,
        );
      }
      if (_stopNotice case final notice?) _appendNotice(notice);
    } finally {
      _running = null;
      _exportProgress = null;
      if (work != null) await work.delete(recursive: true);
    }
  }

  Future<void> shutdown() async {
    if (_preview) {
      if (_closed) return;
      _closed = true;
      if (book case final opened?) await _engine.close(opened.session);
      return;
    }
    _closed = true;
    if (!mobile && exporting) {
      stop();
      await _exportDone!.future;
    }
    await Future.wait([_engine.shutdown(), _saving, ?_changingOutput]);
  }

  @override
  void dispose() {
    unawaited(shutdown());
    super.dispose();
  }
}
