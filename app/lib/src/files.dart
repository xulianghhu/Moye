import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'book.dart';

bool get mobile => Platform.isAndroid || Platform.isIOS;
const macDocuments = MethodChannel('moye/documents');
const _extensions = [
  'txt',
  'epub',
  'docx',
  'pdf',
  'mobi',
  'azw',
  'azw3',
  'moye',
];
const documentTypes =
    '墨叶书稿（.moye）、TXT、EPUB、DOCX、文字 PDF、墨叶成书 PDF 或无 DRM 的 MOBI、AZW、AZW3';

bool isManuscript(String path) => p.extension(path).toLowerCase() == '.moye';

bool _supported(String path) =>
    _extensions.contains(p.extension(path).toLowerCase().replaceFirst('.', ''));

// A bundled application or document on a shared drive still looks like a
// directory to dart:io, even on hosts where Finder would show a single item.
const _packageDirectories = {
  '.app',
  '.appex',
  '.bundle',
  '.framework',
  '.kext',
  '.pkg',
  '.plugin',
  '.prefpane',
  '.xpc',
  '.playground',
  '.xcodeproj',
  '.xcworkspace',
  '.docx',
  '.epub',
  '.key',
  '.numbers',
  '.pages',
  '.photoslibrary',
  '.rtfd',
};

Future<List<String>> pickDocuments() async {
  final files = await FilePicker.pickFiles(
    dialogTitle: '添加文档（可多选）',
    type: FileType.custom,
    allowedExtensions: Platform.isLinux
        ? [..._extensions, for (final ext in _extensions) ext.toUpperCase()]
        : _extensions,
  );
  return [
    for (final file in files)
      file.path ?? (throw MoyeError('io', '无法取得「${file.name}」的本地路径。')),
  ];
}

Future<void> pickMobileDocument(Future<void> Function(String path) open) async {
  // Android drops extensions unknown to its MIME map from a mixed filter.
  // Let the user select a document there and check the local copy by name.
  final selected = await FilePicker.pickFile(
    dialogTitle: '打开文稿或电子书',
    type: Platform.isAndroid ? FileType.any : FileType.custom,
    allowedExtensions: Platform.isAndroid ? null : _extensions,
  );
  if (selected == null) return;
  try {
    // Mobile pickers copy provider URIs to their private cache. Do not pass
    // content:// identifiers to Rust or materialize the entire file in Dart.
    final path = selected.path;
    if (path == null || !await File(path).exists()) {
      throw const MoyeError('io', '无法读取所选文档，请先将文件下载到本机。');
    }
    if (!_supported(path)) {
      throw const MoyeError('unsupported', '请确认扩展名，选择 $documentTypes。');
    }
    await open(path);
  } finally {
    await FilePicker.clearTemporaryFiles();
  }
}

Future<List<String>> pickFolder() async {
  final uri = await FilePicker.pickDirectory(dialogTitle: '添加文件夹（包含子文件夹）');
  return [if (uri != null) uri.toFilePath()];
}

String documentKey(String path) =>
    Platform.isWindows ? path.toLowerCase() : path;

// A dropped folder authorizes its children too. Keep its bookmark, not an
// open scope, while a book waits in the queue. Some local files are already
// readable without a scope; the actual scan/open reports access failures.
Future<T> withFileAccess<T>(
  Iterable<Uint8List> bookmarks,
  Future<T> Function() read,
) async {
  final scoped = <Uint8List>[];
  final drop = DesktopDrop.instance;
  try {
    for (final bookmark in bookmarks) {
      if (await drop.startAccessingSecurityScopedResource(bookmark: bookmark)) {
        scoped.add(bookmark);
      }
    }
    return await read();
  } finally {
    await Future.wait([
      for (final bookmark in scoped)
        drop.stopAccessingSecurityScopedResource(bookmark: bookmark),
    ]);
  }
}

typedef ScanResult = ({Map<String, String> files, List<String> errors});

// Keep the filesystem walk (including slow directory listings) off the UI
// isolate. Return paths only; the bridge opens each book on demand.
Future<ScanResult> scanDocuments(List<String> paths) =>
    Isolate.run(() => _scan(paths));

ScanResult _scan(List<String> paths) {
  final files = <String, String>{};
  final visited = <String>{};
  final errors = <String>[];
  bool skip(String path) {
    final name = p.basename(path);
    return name.startsWith('.') || name.startsWith(r'~$');
  }

  void visit(String path, String root) {
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: path == root);
      if (type == FileSystemEntityType.notFound) {
        errors.add('找不到或无法读取：$path');
        return;
      }
      if (type == FileSystemEntityType.file) {
        if (skip(path) || !_supported(path)) return;
        final file = File(path).resolveSymbolicLinksSync();
        if (!skip(file) && _supported(file)) {
          files.putIfAbsent(file, () => root);
        }
      } else if (type == FileSystemEntityType.directory) {
        final folder = Directory(path).resolveSymbolicLinksSync();
        if (skip(folder) ||
            _packageDirectories.contains(p.extension(folder).toLowerCase()) ||
            !visited.add(documentKey(folder))) {
          return;
        }
        final entries = Directory(folder).listSync(followLinks: false)
          ..sort((a, b) => a.path.compareTo(b.path));
        for (final file in entries.whereType<File>()) {
          if (!skip(file.path)) visit(file.path, root);
        }
        for (final child in entries.whereType<Directory>()) {
          if (!skip(child.path)) visit(child.path, root);
        }
      }
    } on FileSystemException catch (error) {
      errors.add(
        '${error.path ?? path}：${error.osError?.message ?? error.message}',
      );
    }
  }

  for (final path in paths) {
    if (path.isEmpty || path.contains('://')) {
      errors.add('请选择本地文件或文件夹：$path');
    } else {
      visit(path, path);
    }
  }
  return (files: files, errors: errors);
}

Future<void> openLocal(String path, {bool folder = false}) async {
  final file = File(path);
  final reveal = folder && Platform.isMacOS;
  final target = folder && !reveal ? file.parent : file;
  if (!await target.exists()) {
    throw MoyeError('io', '找不到：${target.path}');
  }
  if (reveal) return macDocuments.invokeMethod<void>('reveal', path);
  return launchLocal(target);
}

Future<void> launchLocal(FileSystemEntity target) async {
  if (!await launchUrl(target.uri, mode: LaunchMode.externalApplication)) {
    throw MoyeError('io', '系统无法打开：${target.path}');
  }
}

Future<Directory?> pickOutputDirectory({bool remember = false}) async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: remember ? '选择下次沿用的保存文件夹' : '选择保存文件夹（同名文件自动编号）',
  );
  return uri == null ? null : Directory.fromUri(uri);
}

Future<String> newOutputPath(
  Directory directory,
  String title,
  BookFormat format, {
  String label = '竖排',
}) => _newPath(directory, title, label, format.name);

Future<String> _newPath(
  Directory directory,
  String title,
  String label,
  String extension,
) async {
  final safe = String.fromCharCodes(title.runes.take(48))
      .replaceAll(RegExp(r'[\x00-\x1f/\\:*?"<>|]'), '_')
      .trim();
  final stem = safe.isEmpty ? '墨叶排印' : '$safe · $label';
  for (var i = 1; ; i++) {
    final suffix = i == 1 ? '' : ' ($i)';
    final target = p.join(directory.path, '$stem$suffix.$extension');
    if (await FileSystemEntity.type(target, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return target;
    }
  }
}

typedef ExportReceipt = ({
  BookFormat format,
  ExportResult result,
  String status,
  bool viaShare,
});

typedef FileReceipt = ({String status, bool viaShare});

Future<FileReceipt?> saveManuscriptFile({
  required String title,
  required Rect shareOrigin,
  required Future<void> Function(String path) write,
  Directory? directory,
}) async {
  if (!mobile && directory == null) {
    final folder = await FilePicker.pickDirectory(
      dialogTitle: '保存墨叶书稿（.moye，同名自动编号）',
    );
    if (folder == null) return null;
    directory = Directory.fromUri(folder);
  }
  final work = mobile
      ? await Directory.systemTemp.createTemp('moye-draft-')
      : null;
  try {
    final path = await _newPath(work ?? directory!, title, '书稿', 'moye');
    await write(path);
    if (!mobile) return (status: '已保存书稿：$path', viaShare: false);
    return await _finishFile(
      File(path),
      'application/octet-stream',
      shareOrigin,
      false,
    );
  } finally {
    if (work != null) await work.delete(recursive: true);
  }
}

Future<FileReceipt?> savePageImage({
  required Uint8List png,
  required Directory? directory,
  required String title,
  required String label,
  required Rect shareOrigin,
  required bool share,
}) async {
  if (!mobile && directory == null) {
    throw const MoyeError('io', '请先选择保存文件夹。');
  }
  final work = mobile
      ? await Directory.systemTemp.createTemp('moye-png-')
      : null;
  try {
    final path = await _newPath(work ?? directory!, title, label, 'png');
    final file = await File(path).create(exclusive: true);
    try {
      await file.writeAsBytes(png, flush: true);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      rethrow;
    }
    return await _finishFile(file, 'image/png', shareOrigin, share);
  } finally {
    if (work != null) await work.delete(recursive: true);
  }
}

Future<ExportReceipt?> finishExport({
  required ExportResult result,
  required BookFormat format,
  required Rect shareOrigin,
  bool share = false,
}) async {
  final receipt = await _finishFile(
    File(result.path),
    format.mimeType,
    shareOrigin,
    share,
  );
  if (receipt == null) return null;
  return (
    format: format,
    result: result,
    status: receipt.status,
    viaShare: receipt.viaShare,
  );
}

Future<FileReceipt?> _finishFile(
  File file,
  String mimeType,
  Rect shareOrigin,
  bool share,
) async {
  if (!await file.exists() || await file.length() == 0) {
    throw const MoyeError('io', '导出未生成可用文件。');
  }
  var status = '已保存 ${p.basename(file.path)}';
  final viaShare = mobile && (share || !FilePicker.supportsSaveFileFromStream);
  if (mobile && !viaShare) {
    final destination = await FilePicker.saveFileFromStream(
      fileName: p.basename(file.path),
      mimeType: mimeType,
      data: file.openRead().map(Uint8List.fromList),
    );
    if (destination == null) return null;
    status = '已保存到所选位置';
  } else if (viaShare) {
    final response = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: mimeType)],
        sharePositionOrigin: shareOrigin,
      ),
    );
    if (response.status == ShareResultStatus.dismissed) return null;
    status = '已交给系统分享面板，请在目标应用中确认保存';
  }
  return (status: status, viaShare: viaShare);
}
