import 'dart:io';
import 'dart:typed_data';

// This script also runs on a fresh checkout before flutter pub get.
// ignore: avoid_relative_lib_imports
import '../lib/src/typeface.dart';

// The book faces have pre-rotated outlines. Only rotate a grapheme if the
// corresponding face really maps it, never a platform fallback selected by Skia.
Uint8List indexFace(File file) {
  final data = ByteData.sublistView(file.readAsBytesSync());
  int u16(int offset) => data.getUint16(offset);
  int u32(int offset) => data.getUint32(offset);
  final tables = {
    for (var i = 12; i < 12 + 16 * u16(4); i += 16)
      String.fromCharCodes(Uint8List.sublistView(data, i, i + 4)): u32(i + 8),
  };
  int table(String tag) =>
      tables[tag] ?? (throw FormatException('${file.path} 缺少 $tag 表'));
  if (u16(table('OS/2') + 8) & 0x0302 != 0) {
    throw FormatException('${file.path} 不允许嵌入字体子集');
  }
  final glyphCount = u16(table('maxp') + 4);
  final coverage = Uint8List(coverageBytes);
  void mark(int cp, int glyph) {
    if (glyph > 0 && glyph < glyphCount) coverage[cp >> 3] |= 1 << (cp & 7);
  }

  final cmap = table('cmap');
  final subtables = <int, int>{};
  for (var i = cmap + 4; i < cmap + 4 + 8 * u16(cmap + 2); i += 8) {
    if (u16(i) == 0 || (u16(i) == 3 && [1, 10].contains(u16(i + 2)))) {
      final offset = cmap + u32(i + 4);
      subtables[u16(offset)] = offset;
    }
  }
  if (subtables[12] case final int table) {
    for (var i = table + 16; i < table + 16 + 12 * u32(table + 12); i += 12) {
      for (var cp = u32(i); cp <= u32(i + 4); cp++) {
        mark(cp, u32(i + 8) + cp - u32(i));
      }
    }
  } else if (subtables[4] case final int table) {
    final span = u16(table + 6);
    for (var i = table + 14; i < table + 14 + span; i += 2) {
      final start = u16(i + span + 2);
      final delta = u16(i + 2 * span + 2);
      final range = i + 3 * span + 2;
      for (var cp = start; cp <= u16(i); cp++) {
        final offset = u16(range);
        final id = offset == 0 ? cp : u16(range + offset + 2 * (cp - start));
        if (offset == 0 || id != 0) mark(cp, (id + delta) & 0xffff);
      }
    }
  } else {
    throw FormatException('${file.path} 没有可识别的 Unicode cmap');
  }
  if (!coverage.any((byte) => byte != 0)) {
    throw FormatException('${file.path} 没有可用字形');
  }
  return coverage;
}

void checkTextures(Directory app) {
  // The native library always embeds the repository's JPEGs, even when the
  // caller supplies an external font directory.
  for (final (folder, count) in [('covers', 4), ('papers', 11)]) {
    final originals = Directory.fromUri(
      app.parent.uri.resolve('resources/$folder/'),
    );
    final images = originals.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.jpg'),
    );
    if (images.length != count) {
      throw FileSystemException('应有 $count 款内置纹理', originals.path);
    }
    for (final file in images) {
      final name = file.uri.pathSegments.last.replaceFirst('.jpg', '.png');
      final sample = File.fromUri(app.uri.resolve('assets/$folder/$name'));
      final png = ByteData.sublistView(sample.readAsBytesSync());
      if (png.lengthInBytes < 24 ||
          png.getUint32(0) != 0x89504e47 ||
          png.getUint32(16) != 90 ||
          png.getUint32(20) != 60) {
        throw FormatException('色样必须是 90 × 60 PNG：${sample.path}');
      }
      final jpeg = file.readAsBytesSync();
      if (jpeg.length < 4 ||
          jpeg[0] != 0xff ||
          jpeg[1] != 0xd8 ||
          jpeg[jpeg.length - 2] != 0xff ||
          jpeg.last != 0xd9) {
        throw FormatException('缺少完整 JPEG 纹理：${file.path}');
      }
    }
  }
}

void main(List<String> arguments) {
  final app = File.fromUri(Platform.script).parent.parent;
  checkTextures(app);
  final source = arguments.isEmpty
      ? Directory.fromUri(app.parent.uri.resolve('resources/'))
      : Directory(arguments.single);
  // Explicit resource bundles prepared for earlier builds may still be flat.
  final flat =
      arguments.isNotEmpty &&
      File.fromUri(source.uri.resolve('InkLeaf.ttf')).existsSync();
  final notices = File.fromUri(
    app.parent.uri.resolve('engine/licenses/THIRD-PARTY.txt'),
  );
  if (!notices.existsSync() || notices.lengthSync() == 0) {
    throw FileSystemException('缺少原生组件许可，请先补齐引擎资源', notices.path);
  }
  final assets = Directory.fromUri(app.uri.resolve('assets/book/'));
  assets.createSync(recursive: true);
  File input(String name) {
    final folder = switch (name.split('.').last) {
      'ttf' => 'fonts',
      'png' => 'icons',
      'txt' => 'licenses',
      _ => throw ArgumentError.value(name, 'name', '未知的资源类型'),
    };
    return File.fromUri(source.uri.resolve(flat ? name : '$folder/$name'));
  }

  File output(String name) => File.fromUri(assets.uri.resolve(name));
  final families = {
    for (final name in bookFamilies.keys)
      if (name == BodyFace.kai.family || input('$name.ttf').existsSync()) name,
  };
  final files = {
    'InkLeaf.png',
    '字体来源.txt',
    for (final name in families) ...['$name.ttf', ?bookFamilies[name]],
  };
  for (final name in files) {
    if (!input(name).existsSync()) {
      throw FileSystemException('缺少必要资源或许可', input(name).path);
    }
  }
  for (final name in bookFamilies.keys) {
    if (families.contains(name)) {
      output('$name.bin').writeAsBytesSync(indexFace(input('$name.ttf')));
    } else {
      stderr.writeln('未找到可选字库 $name.ttf，预览将使用可用字形。');
      for (final file in [output('$name.ttf'), output('$name.bin')]) {
        if (file.existsSync()) file.deleteSync();
      }
    }
  }
  // Flutter bundles the entire directory, including leftovers from older builds.
  for (final name in {
    'coverage.bin',
    ...bookFamilies.values.nonNulls,
    'InkHerb.ttf',
    'InkHerb.bin',
    'Iansui-OFL.txt',
    'InkHarborSerif.ttf',
    'InkHarborSerif.bin',
    'ChironSung-OFL.txt',
    'InkRiverTC.ttf',
    'InkRiverTC.bin',
    'GenRyu-OFL.txt',
    'InkPearl.ttf',
    'InkPearl.bin',
    'Huninn-OFL.txt',
  }) {
    if (!files.contains(name) && output(name).existsSync()) {
      output(name).deleteSync();
    }
  }
  for (final name in files) {
    input(name).copySync(output(name).path);
  }
  notices.copySync(output('THIRD-PARTY.txt').path);
  final pdfium = Platform.environment['MOYE_PDFIUM_DIR'];
  for (final name in ['LICENSE.txt', 'THIRD-PARTY.txt']) {
    final bundled = output('PDFium-$name');
    if (pdfium == null || pdfium.isEmpty) {
      if (bundled.existsSync()) bundled.deleteSync();
      continue;
    }
    final license = File.fromUri(Directory(pdfium).uri.resolve(name));
    if (!Directory(pdfium).isAbsolute ||
        !license.existsSync() ||
        license.readAsStringSync().trim().isEmpty) {
      throw FileSystemException('请指定含完整 PDFium 许可的绝对目录', license.path);
    }
    license.copySync(bundled.path);
  }
  stdout.writeln('已准备 ${families.length} 个墨叶字库、字形索引和许可，核对 4 款书衣与 11 款纸样。');
}
