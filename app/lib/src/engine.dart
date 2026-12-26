import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'files.dart' show isManuscript;
import 'preferences.dart';
import 'scan_draft.dart';

class Engine {
  Engine._();

  final _events = ReceivePort();
  final _ready = Completer<SendPort>();
  final _exited = Completer<void>();
  final _pending = Queue<Completer<Object>>();
  final _textures = <PageTexture, ui.Image>{};
  final _loadingTextures = <PageTexture, Future<ui.Image>>{};
  late final SendPort _commands;
  bool _closing = false;

  static Future<Engine> start({String? libraryPath}) async {
    final engine = Engine._();
    final port = engine._events.sendPort;
    engine._events.listen(engine._receive);
    try {
      await Isolate.spawn(
        _run,
        (port, libraryPath),
        debugName: 'moye-bridge',
        onError: port,
        onExit: port,
      );
      engine._commands = await engine._ready.future;
      return engine;
    } finally {
      if (!engine._ready.isCompleted) engine._events.close();
    }
  }

  void _receive(Object? event) {
    if (event is SendPort) {
      _ready.complete(event);
    } else if (event == null || event is List) {
      final error = MoyeError(
        'engine',
        event is List ? '排版引擎出错：${event.first}' : '排版引擎已退出',
      );
      if (!_ready.isCompleted) _ready.completeError(error);
      while (_pending.isNotEmpty) {
        _pending.removeFirst().completeError(error);
      }
      _events.close();
      _closing = true;
      for (final image in _textures.values) {
        image.dispose();
      }
      _textures.clear();
      _exited.complete();
    } else {
      final reply = _pending.removeFirst();
      if (event is MoyeError) {
        reply.completeError(event);
      } else {
        reply.complete(event);
      }
    }
  }

  Future<T> _send<T>(Json request) async {
    if (_closing) throw const MoyeError('closed', '排版引擎已关闭');
    final reply = Completer<Object>();
    _pending.add(reply);
    _commands.send(request);
    return await reply.future as T;
  }

  Future<OpenBook> open(Manuscript draft, LayoutOptions options) => _send({
    'op': 'open',
    'document': draft,
    if (draft is ScanManuscript && draft.digest != null)
      'origins': draft.origins,
    'chapter_flow': true,
    'options': options,
  });

  Future<OpenBook> openPreview(int session) =>
      _send({'op': 'open_preview', 'session': session});

  Future<OpenBook> openFile(String path, LayoutOptions options) {
    if (isManuscript(path)) {
      return _send({'op': 'open_manuscript', 'path': path});
    }

    return _send({
      'op': 'open_file',
      'path': path,
      'allow_edition': true,
      'chapter_flow': true,
      'options': options,
    });
  }

  Future<void> saveManuscript(
    int session,
    String path,
    BookOptions book, {
    Manuscript? draft,
    List<SourceSpan>? suspectColumns,
    String? collationNotes,
  }) async {
    await _send<bool>({
      'op': 'save_manuscript',
      'session': session,
      'path': path,
      'book': book,
      if (draft != null)
        'editor': {
          'text': draft.text,
          'collation_notes': collationNotes,
          if (suspectColumns != null)
            'suspect_columns': [
              for (final span in suspectColumns)
                {
                  'block': span.start.block,
                  'start': span.start.byte,
                  'end': span.end.byte,
                },
            ],
        },
    });
  }

  Future<Witness> collationSource(int session) =>
      _send({'op': 'collation_source', 'session': session});

  Future<List<OpeningParagraph>> openingText(
    int session,
    List<Source> anchors,
  ) async => (await _send<({List<OpeningParagraph> paragraphs})>({
    'op': 'opening_text',
    'session': session,
    'anchors': [
      for (final at in anchors) {'block': at.block, 'byte': at.byte},
    ],
  })).paragraphs;

  Future<OpenBook> remove(int session, int index, {int? column}) => _send({
    'op': 'remove',
    'session': session,
    'index': index,
    'column': ?column,
  });

  Future<OpenBook> removeColumns(int session, ColumnRange columns) => _send({
    'op': 'remove_columns',
    'session': session,
    'start': {'index': columns.start.index, 'column': columns.start.column},
    'end': {'index': columns.end.index, 'column': columns.end.column},
  });

  Future<OpenBook> removePages(int session, PageRanges pages) => _send({
    'op': 'remove_pages',
    'session': session,
    'ranges': [
      for (final r in pages.ranges) {'start': r.start, 'end': r.end},
    ],
  });

  Future<OpenBook> undo(int session) =>
      _send({'op': 'undo', 'session': session});

  Future<OpenBook> restore(int session) =>
      _send({'op': 'restore', 'session': session});

  Future<PageResult> page(
    int session,
    int index, {
    BookPart part = BookPart.body,
    BookOptions book = const BookOptions(),
    bool deferTargets = true,
  }) async {
    final result = await _send<PageResult>({
      'op': 'book_page',
      'session': session,
      'part': part.name,
      if (part == BookPart.body) 'proof': true,
      if (part == BookPart.contents && deferTargets) 'defer_targets': true,
      'index': index,
      'book': book,
    });
    final page = result.page;
    if (page != null) {
      for (final plate in page.plates) {
        final data = await _send<TransferableTypedData>({
          'op': 'plate_image',
          'session': session,
          'asset': plate.spec.asset,
        });
        try {
          final codec = await ui.instantiateImageCodec(
            data.materialize().asUint8List(),
            targetWidth: (plate.rect.width * 3).ceil(),
            allowUpscaling: false,
          );
          try {
            plate.image = (await codec.getNextFrame()).image;
            _plateImages.attach(plate, plate.image);
          } finally {
            codec.dispose();
          }
        } on Exception {
          throw const MoyeError('plate_image', '图版未能解码，请重新选择图片。');
        }
      }
    }
    return _withTexture(result);
  }

  // A page can still be in a spread or a PNG export after the reader moves.
  static final _plateImages = Finalizer<ui.Image>((image) => image.dispose());

  // No paper decoding or font loading is needed to check glyph coverage.
  Future<PageResult> proofPage(int session, int index, BookOptions book) =>
      _send({
        'op': 'book_page',
        'session': session,
        'part': 'body',
        'index': index,
        'book': book,
        'proof': true,
      });

  Future<PageResult> _withTexture(PageResult result) async {
    final page = result.page;
    if (page == null || page.original != null) return result;
    final PageTexture texture = page.cover?.texture ?? page.paper;
    if (texture == BodyPaper.none) return result;
    final image =
        _textures[texture] ??
        await _loadingTextures.putIfAbsent(
          texture,
          () => _loadTexture(texture),
        );
    if (page.cover case final cover?) {
      cover.textureImage = image;
    } else {
      page.paperImage = image;
    }
    return result;
  }

  Future<ui.Image> _loadTexture(PageTexture texture) async {
    try {
      final data = await _send<TransferableTypedData>(switch (texture) {
        BodyPaper paper => {'op': 'paper_texture', 'paper': paper.name},
        CoverScheme scheme => {'op': 'cover_texture', 'scheme': scheme.name},
      });
      final codec = await ui.instantiateImageCodec(
        data.materialize().asUint8List(),
      );
      try {
        final image = (await codec.getNextFrame()).image;
        if (_closing) {
          image.dispose();
          throw const MoyeError('closed', '排版引擎已关闭');
        }
        return _textures[texture] = image;
      } finally {
        codec.dispose();
      }
    } on Exception catch (error) {
      throw MoyeError('paper', '无法载入${texture.label}：$error');
    } finally {
      _loadingTextures.remove(texture);
    }
  }

  Future<PageResult> editionPage(
    int session,
    int index, {
    required BookPart part,
    required BookOptions book,
  }) => _send<PageResult>({
    'op': 'edition_page',
    'session': session,
    'part': part.name,
    'index': index,
    'book': book,
    if (part != BookPart.cover) 'render_scale': Edition.renderScale,
  }).then(_withTexture);

  Future<int> locate(int session, Source source) => _send({
    'op': 'locate',
    'session': session,
    'source': {'block': source.block, 'byte': source.byte},
  });

  Future<RetainedLocation> locateRetained(
    int session,
    Source source, {
    bool plate = false,
  }) => _send({
    'op': 'locate_retained',
    'session': session,
    'source': {'block': source.block, 'byte': source.byte},
    if (plate) 'plate': true,
  });

  Future<Configuration> configure(int session, LayoutOptions options) =>
      _send({'op': 'configure', 'session': session, 'options': options});

  Json _range(SourceSpan range) {
    if (range.start.block != range.end.block) {
      throw const MoyeError('invalid_source', '校改不能跨段。');
    }
    return {
      'block': range.start.block,
      'start': range.start.byte,
      'end': range.end.byte,
    };
  }

  Future<FlowSelection> flowChoice(
    int session,
    SourceSpan range,
    String expected,
  ) => _send({
    'op': 'flow_choice',
    'session': session,
    'range': _range(range),
    'expected': expected,
  });

  Future<OpenBook> setFlow(
    int session,
    SourceSpan range,
    String expected,
    FlowChoice choice,
  ) => _send({
    'op': 'set_flow',
    'session': session,
    'range': _range(range),
    'expected': expected,
    'choice': {
      'start': choice.start.name,
      'paragraph': {'layer': choice.layer.name, 'keep_next': choice.keepNext},
    },
  });

  Future<OpenBook> setCanonOnly(int session, bool enabled) =>
      _send({'op': 'set_canon_only', 'session': session, 'enabled': enabled});

  Future<OpenBook> replace(
    int session,
    SourceSpan range,
    String expected,
    String text,
  ) => _send({
    'op': 'replace',
    'session': session,
    'range': _range(range),
    'expected': expected,
    'text': text,
  });

  Future<OpenBook> setPlate(
    int session,
    SourceSpan range,
    String expected, {
    int? columns,
    String caption = '',
    Uint8List? image,
  }) => _send({
    'op': 'set_plate',
    'session': session,
    'range': _range(range),
    'expected': expected,
    'plate': columns == null
        ? null
        : <String, Object?>{
            'columns': columns,
            'caption': caption,
            'image': ?image,
          },
  });

  Future<OpenBook> setFolio(
    int session,
    SourceSpan range,
    String expected,
    Json? folio,
  ) => _send({
    'op': 'set_folio',
    'session': session,
    'range': _range(range),
    'expected': expected,
    'folio': folio,
  });

  Future<OpenBook> markName(
    int session,
    SourceSpan range,
    String expected,
    bool enabled,
  ) => _send({
    'op': 'mark_name',
    'session': session,
    'range': _range(range),
    'expected': expected,
    'enabled': enabled,
  });

  Future<List<BookAnnotation>> annotationsAt(
    int session,
    SourceSpan range,
    String expected,
  ) async {
    final reply = await _send<({List<BookAnnotation> items})>({
      'op': 'annotations_at',
      'session': session,
      'range': _range(range),
      'expected': expected,
    });
    return reply.items;
  }

  Future<OpenBook> annotate(
    int session,
    BookAnnotation item,
    String expected, {
    required bool remove,
  }) => _send({
    'op': 'annotate',
    'session': session,
    'expected': expected,
    'remove': remove,
    'annotation': {
      'range': _range(item.range),
      'kind': item.kind.name,
      'ink': item.ink.name,
      'text': item.text,
    },
  });

  Future<Progress> showAnnotations(int session, bool visible) =>
      _send({'op': 'show_annotations', 'session': session, 'visible': visible});

  Future<Progress> setName(int session, SourceSpan range, bool enabled) {
    return _send({
      'op': 'set_name',
      'session': session,
      'range': _range(range),
      'enabled': enabled,
    });
  }

  Future<Progress> progress(int session) =>
      _send({'op': 'progress', 'session': session});

  Future<SamplePages> samplePages(int session, {int? current}) =>
      _send({'op': 'sample_pages', 'session': session, 'current': ?current});

  Future<ExportResult> export(
    int session,
    BookFormat format,
    String path,
    String fontsDir, {
    required BookOptions book,
  }) => _write('export', session, format, path, fontsDir, book);

  Future<int> startExport(
    int session,
    BookFormat format,
    String path,
    String fontsDir, {
    required BookOptions book,
  }) => _write('export_start', session, format, path, fontsDir, book);

  Future<int> startPrint(
    int session,
    String path,
    String fontsDir,
    BookOptions book,
    PrintBinding binding,
  ) => _write(
    'export_start',
    session,
    BookFormat.pdf,
    path,
    fontsDir,
    book,
    binding: binding,
  );

  Future<T> _write<T>(
    String op,
    int session,
    BookFormat format,
    String path,
    String fontsDir,
    BookOptions book, {
    PrintBinding? binding,
  }) => _send({
    'op': op,
    'session': session,
    'format': format.name,
    'path': path,
    'fonts_dir': fontsDir,
    'book': book,
    'binding': ?binding,
  });

  Future<ExportUpdate> pollExport(int session, int job) =>
      _send({'op': 'export_poll', 'session': session, 'job': job});

  Future<bool> cancelExport(int session, int job) =>
      _send({'op': 'export_cancel', 'session': session, 'job': job});

  Future<void> close(int session) async {
    // Shutdown drains all remaining handles, including an open trial layout.
    if (_closing) return _exited.future;
    await _send<bool>({'op': 'close', 'session': session});
  }

  Future<void> shutdown() {
    if (!_closing) {
      _closing = true;
      _commands.send(null);
    }
    return _exited.future;
  }
}

DynamicLibrary _library() {
  if (Platform.isIOS) return DynamicLibrary.process();
  if (Platform.isAndroid) return DynamicLibrary.open('libmoye_bridge.so');
  final bin = p.dirname(Platform.resolvedExecutable);
  final path = switch (Platform.operatingSystem) {
    'macos' => p.join(p.dirname(bin), 'Frameworks', 'libmoye_bridge.dylib'),
    'linux' => p.join(bin, 'lib', 'libmoye_bridge.so'),
    'windows' => p.join(bin, 'moye_bridge.dll'),
    _ => throw UnsupportedError(Platform.operatingSystem),
  };
  return DynamicLibrary.open(path);
}

class _Bindings {
  _Bindings(DynamicLibrary library) {
    final version = library.lookupFunction<Uint32 Function(), int Function()>(
      'moye_abi_version',
    )();
    if (version != 1) {
      throw MoyeError('abi', '排版库 ABI $version 与应用要求的 ABI 1 不符');
    }
    _request = library
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Uint8>, Size),
          Pointer<Utf8> Function(Pointer<Uint8>, int)
        >('moye_request');
    _free = library
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('moye_free');
  }

  late final Pointer<Utf8> Function(Pointer<Uint8>, int) _request;
  late final void Function(Pointer<Utf8>) _free;

  Json call(Json request) {
    final bytes = JsonUtf8Encoder().convert(request);
    final input = malloc<Uint8>(bytes.length);
    try {
      input.asTypedList(bytes.length).setAll(0, bytes);
      final output = _request(input, bytes.length);
      if (output == nullptr) throw const MoyeError('ffi', '排版引擎返回了空指针');
      try {
        final reply = jsonDecode(output.toDartString()) as Json;
        if (reply['ok'] != true) {
          final error = reply['error'] as Json;
          throw MoyeError(error['code'] as String, error['message'] as String);
        }
        return reply['result'] as Json;
      } finally {
        _free(output);
      }
    } finally {
      malloc.free(input);
    }
  }
}

// One port owns every handle. Both JSON conversion and synchronous FFI stay
// off the UI isolate; shutdown follows any already queued work in FIFO order.
Future<void> _run((SendPort, String?) init) async {
  final (events, path) = init;
  final bindings = _Bindings(
    path == null ? _library() : DynamicLibrary.open(path),
  );
  final commands = ReceivePort();
  final sessions = <int>{};
  events.send(commands.sendPort);
  try {
    await for (final command in commands) {
      if (command == null) break;
      try {
        events.send(_dispatch(bindings, command as Json, sessions));
      } on MoyeError catch (error) {
        events.send(error);
      } on FormatException catch (error) {
        events.send(MoyeError('format', '无法解析数据：${error.message}'));
      }
    }
  } finally {
    commands.close();
    for (final session in sessions) {
      bindings({'op': 'close', 'session': session});
    }
  }
}

SavedManuscript _manuscript(Json json) {
  final book = json['book'] as Json;
  final settings = Preferences.fromJson({...book, 'layout': json['options']});
  final editor = json['editor'] as Json?;
  return (
    options: settings.layout,
    publication: BookOptions(
      style: settings.style,
      title: book['title'] as String?,
      author: book['author'] as String?,
      supplement: book['supplement'] == true,
    ),
    draft: editor == null ? null : Manuscript.fromEditor(editor),
    suspectColumns: (editor?['suspect_columns'] as List?)
        ?.cast<Json>()
        .map(sourceSpan)
        .toList(growable: false),
    collationNotes: editor?['collation_notes'] as String?,
  );
}

Object _dispatch(_Bindings bindings, Json request, Set<int> sessions) {
  final op = request['op'] as String;
  if (request['plate'] case final Json plate when op == 'set_plate') {
    if (plate['image'] case final Uint8List image) {
      plate['image'] = base64Encode(image);
    }
  }
  final result = bindings(request);

  Progress progress() {
    final json = result['progress'] as Json;
    return (
      ready: json['ready_pages'] as int,
      total: json['total_pages'] as int?,
    );
  }

  List<Chapter> outline() => [
    for (final entry in (result['outline'] as List).cast<Json>())
      (
        block: entry['block'] as int,
        byte: entry['byte'] as int? ?? 0,
        level: entry['level'] as int,
        title: entry['title'] as String,
        bookmarkOnly: entry['bookmark_only'] as bool? ?? false,
      ),
  ];

  BookMetadata metadata() => (
    title: result['title'] as String,
    author: result['author'] as String,
    warnings: List<String>.from(result['warnings'] as List),
  );

  ExportResult output(Json data) => (
    path: data['path'] as String,
    pages: data['pages'] as int,
    bodyPages:
        data['body_pages'] as int? ??
        (throw const FormatException('请更新支持整书导出的排版库。')),
    booklets: data['booklets'] as int?,
    warnings: List<String>.from(data['warnings'] as List),
  );

  switch (op) {
    case 'save_manuscript':
      if (result['path'] != request['path']) {
        throw const FormatException('排版库未确认书稿保存位置。');
      }
      return true;
    case 'annotations_at':
      return (
        items: [
          for (final a in (result['items'] as List).cast<Json>())
            BookAnnotation.fromJson(a),
        ],
      );
    case 'opening_text':
      return (
        paragraphs: <OpeningParagraph>[
          for (final p in (result['paragraphs'] as List).cast<Json>())
            (
              block: p['block'] as int,
              openingBlock: p['opening_block'] as int,
              text: p['text'] as String,
              changed: p['changed'] as bool,
              before: p['before'] as bool,
              after: p['after'] as bool,
            ),
        ],
      );
    case 'collation_source':
      return (
        title: result['title'] as String,
        author: result['author'] as String,
        blocks: [
          for (final block in (result['blocks'] as List).cast<List>())
            (level: block.first as int, text: block.last as String),
        ],
        skipped: result['skipped'] as int,
      );
    case 'paper_texture':
    case 'cover_texture':
    case 'plate_image':
      return TransferableTypedData.fromList([
        base64Decode(result['jpeg_base64'] as String),
      ]);
    case 'flow_choice':
      final choice = result['choice'] as Json;
      final paragraph = choice['paragraph'] as Json;
      return (
        choice: (
          start: StartRule.values.byName(choice['start'] as String),
          layer: ReadingLayer.values.byName(paragraph['layer'] as String),
          keepNext: paragraph['keep_next'] as bool,
        ),
        heading: result['heading'] as bool,
      );
    case 'open':
    case 'open_file':
    case 'open_manuscript':
    case 'open_preview':
    case 'replace':
    case 'set_flow':
    case 'set_canon_only':
    case 'mark_name':
    case 'annotate':
    case 'set_plate':
    case 'set_folio':
    case 'remove':
    case 'remove_columns':
    case 'remove_pages':
    case 'undo':
    case 'restore':
      final id = result['session'] as int;
      final editing = op != 'open_preview' && request.containsKey('session');
      if (editing && request['session'] != id) {
        throw const FormatException('编辑结果与当前排版会话不符。');
      }
      if (!editing) sessions.add(id);
      final draft = request['document'] as Manuscript?;
      final info = draft != null && !result.containsKey('title')
          ? (
              title: draft.title,
              author: draft.author,
              warnings: const <String>[],
            )
          : metadata();
      final correction = result['undo_correction'] as Json?;
      final reading = result['reading'] as Json?;
      SavedManuscript? saved;
      if (op == 'open_manuscript') {
        try {
          saved = _manuscript(result['manuscript'] as Json);
        } on FormatException {
          bindings({'op': 'close', 'session': id});
          sessions.remove(id);
          rethrow;
        }
      }
      return OpenBook(
        session: id,
        manuscript: saved,
        reading: reading == null
            ? null
            : (
                canonOnly: reading['canon_only'] as bool,
                hiddenBlocks: Set<int>.unmodifiable(
                  (reading['hidden_blocks'] as List).cast<int>(),
                ),
              ),
        undoIllustration: correction?['illustration'] as String?,
        hasIllustrations: result['has_illustrations'] == true,
        undoCorrection: correction == null
            ? null
            : (
                range: sourceSpan(correction['range'] as Json),
                original: correction['original'] as String?,
                flow: correction['flow'] == true,
                annotation: correction['annotation'] == true,
              ),
        canUndo: editing && (result['can_undo'] as bool),
        canRestore: editing && (result['can_restore'] as bool),
        title: info.title,
        author: info.author,
        warnings: info.warnings,
        outline: outline(),
        progress: progress(),
        edition: result['edition'] == null
            ? null
            : Edition.fromJson(result['edition'] as Json),
      );
    case 'book_page':
    case 'edition_page':
      final page = result['page'] as Json?;
      if (result['part'] != request['part'] ||
          page != null && page['index'] != request['index']) {
        throw const FormatException('成书预览与请求的分部或页码不符。');
      }
      return (
        page: page == null
            ? null
            : BookPage.fromJson(
                page,
                result,
                face: (request['book'] as BookOptions).style.face,
                supplement: (request['book'] as BookOptions).supplement,
                edition: op == 'edition_page',
              ),
        progress: progress(),
      );
    case 'locate':
      return result['index'] as int;
    case 'locate_retained':
      if (result case {
        'index': final int index,
        'source': {'block': final int block, 'byte': final int byte},
      }) {
        return (
          index: index,
          source: (block: block, byte: byte),
          progress: progress(),
        );
      }
      throw const FormatException('排版库未返回重排后的原文位置。');
    case 'configure':
      return (
        progress: progress(),
        outline: result['outline'] == null ? null : outline(),
        metadata: result.containsKey('title') ? metadata() : null,
      );
    case 'set_name':
    case 'show_annotations':
    case 'progress':
      return progress();
    case 'sample_pages':
      return (
        samples: [
          for (final sample in (result['samples'] as List).cast<Json>())
            SamplePage.fromJson(sample),
        ],
        checkedPages: result['checked_pages'] as int,
        progress: progress(),
      );
    case 'export':
      return output(result);
    case 'export_start':
      if (result case {'job': final int job} when job > 0) return job;
      throw const FormatException('排版库未返回有效的生成任务。');
    case 'export_cancel':
      if (result case {'accepted': final bool accepted}) return accepted;
      throw const FormatException('排版库未确认停止请求。');
    case 'export_poll':
      if (result['job'] != request['job']) {
        throw const FormatException('生成结果与当前任务不符。');
      }
      if (result case {'done': true, 'output': final Json data}) {
        return ExportDone(output(data));
      }
      if (result
          case {
            'done': false,
            'stage': final String name,
            'pages': final int pages,
            'total_pages': final int? total,
            'stopping': final bool stopping,
          }
          when pages >= 0 && (total == null || total >= pages)) {
        final stage = ExportStage.values.asNameMap()[name];
        if (stage != null) return ExportProgress(stage, pages, total, stopping);
      }
      throw const FormatException('排版库返回了无效的生成进度。');
    case 'close':
      sessions.remove(request['session']);
      return true;
    default:
      throw UnsupportedError(op);
  }
}
