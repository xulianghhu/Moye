import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'book.dart';
import 'files.dart' show macDocuments;
import 'templates.dart';

// Only reusable settings cross launches. Neither a book's slip edits nor a
// path granted for this run belongs in the preferences file.
class Preferences {
  const Preferences({
    this.layout = const LayoutOptions(),
    this.style = defaultStyle,
    this.format = BookFormat.pdf,
    this.templates = const {},
  });

  final LayoutOptions layout;
  final BookStyle style;
  final BookFormat format;
  final Map<String, BodyTemplate> templates;

  static Future<File> location() async {
    final root = await getApplicationSupportDirectory();
    return File.fromUri(root.uri.resolve('moye-v2/preferences.json'));
  }

  static Future<Preferences> read(File file) async {
    if (!await file.exists()) return const Preferences();
    return Preferences.fromJson(jsonDecode(await file.readAsString()));
  }

  factory Preferences.fromJson(Object? data) {
    if (data is! Json) throw const FormatException('排版偏好格式或数值无效。');
    final templates = <String, BodyTemplate>{};
    if (data.containsKey('templates')) {
      final saved = data['templates'];
      if (saved is! Json) throw const FormatException('版式模板格式无效。');
      for (final entry in saved.entries) {
        if (entry.key.trim().isEmpty || bodyTemplates.containsKey(entry.key)) {
          throw const FormatException('版式模板名称无效。');
        }
        final item = _decode(entry.value);
        templates[entry.key] = BodyTemplate(
          item.layout,
          item.style.face,
          item.style.paper,
        );
      }
    }
    return _decode(data, templates: Map.unmodifiable(templates));
  }

  static Preferences _decode(
    Object? data, {
    Map<String, BodyTemplate> templates = const {},
  }) {
    const invalid = FormatException('排版偏好格式或数值无效。');
    if (data is! Json) throw invalid;
    const defaults = Preferences();
    final layout = data['layout'];
    final base = defaults.layout.toJson();
    // Reject damaged records before filling fields missing from older layouts.
    if (layout is! Json || !layout.keys.any(base.containsKey)) throw invalid;
    final saved = {
      ...defaults.toJson(),
      'paper': BodyPaper.none.name,
      ...data,
      'layout': {...base, ...layout},
    };
    if (saved case {
      'layout': {
        'columns': final int columns,
        'font_size': final num size,
        'punctuation': final String punctuation,
        'half_rail': final bool halfRail,
        'smart': final bool smart,
        'traditional': final bool traditional,
        'omit_copyright': final bool omitCopyright,
        'top_margin': final int top,
        'bottom_margin': final int bottom,
        'grid_rows': final int rows,
        'black_mouth': final bool blackMouth,
        'side_double': final bool sideDouble,
        'single_frame': final bool single,
        'hide_fishtails': final bool hideFish,
        'title_wave': final bool titleWave,
      },
      'cover': final bool cover,
      'scheme': final String scheme,
      'rgb': final int? rgb,
      'face': final String faceName,
      'paper': final String paperName,
      'format': final String format,
    }) {
      final color = CoverScheme.values.asNameMap()[scheme];
      final paper = switch (paperName) {
        'celadon' => BodyPaper.qingshan,
        'hemp' => BodyPaper.sajin,
        _ => BodyPaper.values.asNameMap()[paperName],
      };
      final face = switch (faceName) {
        'iansui' => BodyFace.wenkai,
        'sung' || 'genryu' => BodyFace.serif,
        'huninn' => BodyFace.hei,
        _ => BodyFace.values.asNameMap()[faceName],
      };
      final output = BookFormat.values.asNameMap()[format];
      final stops = Punctuation.values.asNameMap()[punctuation];
      if (color != null &&
          paper != null &&
          face != null &&
          output != null &&
          (rgb == null || rgb >= 0 && rgb <= 0xffffff) &&
          columns >= 1 &&
          columns <= 16 &&
          size >= 12 &&
          size <= 36 &&
          columns * size <= 451 &&
          top >= 50 &&
          top <= 100 &&
          bottom >= 50 &&
          bottom <= 100 &&
          (rows == 0 || rows >= 10 && rows <= 46) &&
          !(sideDouble && single) &&
          stops != null) {
        return Preferences(
          layout: LayoutOptions(
            columns: columns,
            fontSize: size.toDouble(),
            punctuation: stops,
            halfRail: halfRail,
            smart: smart,
            traditional: traditional,
            omitCopyright: omitCopyright,
            topMargin: top,
            bottomMargin: bottom,
            gridRows: rows,
            blackMouth: blackMouth,
            sideDouble: sideDouble,
            singleFrame: single,
            hideFishtails: hideFish,
            titleWave: titleWave,
          ),
          style: (
            cover: cover,
            scheme: color,
            rgb: rgb,
            face: face,
            paper: paper,
          ),
          format: output,
          templates: templates,
        );
      }
    }
    throw invalid;
  }

  Json toJson() => {
    'layout': layout.toJson(),
    ...style.toJson(),
    'format': format.name,
    if (templates.isNotEmpty)
      'templates': templates.map(
        (name, template) => MapEntry(name, template.toJson()),
      ),
  };

  Future<void> write(File file) =>
      writeSetting(file, utf8.encode(jsonEncode(toJson())));
}

Future<void> writeSetting(File file, Uint8List bytes) async {
  await file.parent.create(recursive: true);
  final temp = await file.parent.createTemp('.settings-');
  try {
    final staged = File.fromUri(temp.uri.resolve('setting'));
    await staged.writeAsBytes(bytes, flush: true);
    await staged.rename(file.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

// A separate opt-in record lets the user forget the folder even if the
// layout settings are damaged or a pending style write completes later.
class OutputFolder {
  const OutputFolder(this.directory) : _grant = null;
  const OutputFolder._(this.directory, this._grant);

  final Directory directory;
  final Uint8List? _grant;

  static File location(File preferences) => File.fromUri(
    preferences.parent.uri.resolve('output-${Platform.operatingSystem}'),
  );

  static const unavailable = MoyeError(
    'output_access',
    '保存文件夹不可用或授权已失效，请重新选择保存文件夹。',
  );

  static Future<OutputFolder> restore(File file) async {
    final grant = await file.readAsBytes();
    return _access(
      grant,
      null,
      (folder) async => OutputFolder._(folder, grant),
    );
  }

  Future<OutputFolder> remember(File file) async {
    final grant =
        _grant ??
        (Platform.isMacOS
            ? await macDocuments.invokeMethod<Uint8List>(
                'bookmarkOutput',
                directory.path,
              )
            : utf8.encode(directory.path));
    if (grant == null || grant.isEmpty) throw unavailable;
    return _access(grant, directory, (folder) async {
      await writeSetting(file, grant);
      return OutputFolder._(folder, grant);
    });
  }

  Future<T> withAccess<T>(Future<T> Function() action) {
    final grant = _grant;
    if (grant == null) return action();
    return _access(grant, directory, (_) => action());
  }

  static Future<T> _access<T>(
    Uint8List grant,
    Directory? expected,
    Future<T> Function(Directory folder) action,
  ) async {
    if (grant.isEmpty) throw unavailable;
    final path = Platform.isMacOS
        ? await macDocuments.invokeMethod<String>('startOutputAccess', grant)
        : utf8.decode(grant);
    if (path == null) throw unavailable;
    try {
      if (!p.isAbsolute(path) ||
          path.contains('\x00') ||
          expected != null && !p.equals(expected.path, path)) {
        throw unavailable;
      }
      final folder = Directory(path);
      if (!Platform.isMacOS) await _checkLocalFolder(folder);
      return await action(folder);
    } finally {
      if (Platform.isMacOS) {
        await macDocuments.invokeMethod<void>('stopOutputAccess');
      }
    }
  }

  static Future<void> _checkLocalFolder(Directory folder) async {
    final path = p.normalize(folder.path);
    final runtime = Platform.environment['XDG_RUNTIME_DIR'];
    bool under(String root) => p.equals(root, path) || p.isWithin(root, path);
    if (Platform.isLinux &&
        (under('/run/user') || runtime != null && under(runtime))) {
      throw const MoyeError('output_access', '不能记住临时授权，请重新选择本地保存文件夹。');
    }
    try {
      if (!p.equals(await folder.resolveSymbolicLinks(), path)) {
        throw unavailable;
      }
      // Existence and POSIX mode bits alone don't tell us the effective ACL.
      final probe = await folder.createTemp('.moye-');
      await probe.delete();
    } on FileSystemException {
      throw unavailable;
    }
  }
}
