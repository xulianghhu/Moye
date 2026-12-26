import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'book.dart';

String codePoints(String text) => text.runes
    .map((cp) => 'U+${cp.toRadixString(16).toUpperCase().padLeft(4, '0')}')
    .join(' ');

class BookFonts {
  BookFonts._(this._coverage);

  static const _root = 'assets/book/';
  static const _sources = '字体来源.txt';
  static const _notices = 'THIRD-PARTY.txt';
  final Map<String, Uint8List> _coverage;
  final _loaded = <String>{};
  final _loading = <String, Future<void>>{};

  static Future<BookFonts> load() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final available = manifest.listAssets().toSet();
    if (!available.contains('$_root$_notices')) {
      throw const FormatException('缺少原生组件许可，请重新准备应用资源。');
    }
    final coverage = <String, Uint8List>{};
    for (final family in bookFamilies.keys) {
      if (!available.contains('$_root$family.ttf')) {
        if (family == BodyFace.kai.family) {
          throw const FormatException('缺少全字齊楷，请重新准备字体资源。');
        }
        continue;
      }
      final license = bookFamilies[family];
      if (!available.contains('$_root$family.bin') ||
          license != null && !available.contains('$_root$license')) {
        throw FormatException('$family 缺少字形索引或许可，请重新准备字体资源。');
      }
      final data = await rootBundle.load('$_root$family.bin');
      if (data.lengthInBytes != coverageBytes) {
        throw FormatException('$family 字形索引损坏，请重新准备字体资源。');
      }
      coverage[family] = Uint8List.sublistView(data);
    }
    final fonts = BookFonts._(coverage);
    await fonts._register(BodyFace.kai.family);
    if (coverage.containsKey(woodFamily)) await fonts._register(woodFamily);
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks(const [
        'zhhz',
        'OpenCC 词典',
        'pdf-base14-metrics',
        'adobe-font-metrics',
        'Adobe Core 14',
        '原页渲染',
        'base64',
        'png',
        'fdeflate',
        'miniz_oxide',
        'objc2-core-foundation',
        'objc2-core-graphics',
        'pdfium-render',
        'itertools',
        'either',
        'maybe-owned',
        'utf16string',
        'byteorder',
        'bytes',
        'vecmath',
        'piston-float',
        'libloading',
        'write-fonts',
        'arrayvec',
        'euclid',
        'kurbo',
        'smallvec',
        'lopdf',
        'anyhow',
      ], await rootBundle.loadString('$_root$_notices'));
      for (final name in ['PDFium-LICENSE.txt', 'PDFium-THIRD-PARTY.txt']) {
        if (available.contains('$_root$name')) {
          yield LicenseEntryWithLineBreaks(const [
            'PDFium',
          ], await rootBundle.loadString('$_root$name'));
        }
      }
      for (final license in bookFamilies.values.nonNulls.toSet()) {
        final families = coverage.keys
            .where((family) => bookFamilies[family] == license)
            .toList();
        if (families.isNotEmpty) {
          yield LicenseEntryWithLineBreaks(
            families,
            await rootBundle.loadString('$_root$license'),
          );
        }
      }
      yield LicenseEntryWithLineBreaks(
        coverage.keys.toList(),
        await rootBundle.loadString('$_root$_sources'),
      );
    });
    return fonts;
  }

  Future<void> _register(String family) async {
    try {
      final loader = FontLoader(family);
      loader.addFont(rootBundle.load('$_root$family.ttf'));
      await loader.load();
      _loaded.add(family);
    } finally {
      _loading.remove(family);
    }
  }

  bool available(BodyFace face) => _coverage.containsKey(face.family);

  bool _covers(String family, int cp) {
    final index = _coverage[family];
    return index != null && index[cp >> 3] & (1 << (cp & 7)) != 0;
  }

  // Keep the same Han-only ranges as moye-export; Latin and punctuation
  // retain the metrics of the default engraved faces.
  static bool han(int cp) =>
      cp >= 0x3400 && cp <= 0x4dbf ||
      cp >= 0x4e00 && cp <= 0x9fff ||
      cp >= 0xf900 && cp <= 0xfaff ||
      cp >= 0x20000 && cp <= 0x2ee5f ||
      cp >= 0x2f800 && cp <= 0x2fa1f ||
      cp >= 0x30000 && cp <= 0x323af;

  String? faceFor(
    String text, {
    bool wood = false,
    BodyFace face = BodyFace.kai,
    bool supplement = false,
  }) {
    final cp = text.runes.singleOrNull;
    if (cp == null) return null;
    if (wood) {
      if (_covers(woodFamily, cp)) return woodFamily;
    } else if (face != BodyFace.kai && han(cp) && _covers(face.family, cp)) {
      return face.family;
    }
    if (_covers(BodyFace.kai.family, cp)) return BodyFace.kai.family;
    if (_covers(extendedKai, cp)) return extendedKai;
    if (supplement && !wood && han(cp)) {
      for (final other in BodyFace.values) {
        if (other != face && _covers(other.family, cp)) return other.family;
      }
    }
    return null;
  }

  String? familyFor(BookPage page, Glyph glyph) => faceFor(
    page.displayText(glyph.text),
    wood: glyph.wood,
    face: page.face,
    supplement: page.supplement,
  );

  ({List<String> warnings, Future<void>? loading}) preparePreview(
    BookPage page,
  ) {
    final missing = <String>{};
    final fallback = <String>{};
    final extras = <String, Set<String>>{};
    final needed = <String>{};
    final face = page.face;
    var woodFallback = false;
    var composite = false;
    for (final glyph in page.printedGlyphs) {
      if (glyph.hidden || glyph.text.trim().isEmpty) continue;
      final text = page.displayText(glyph.text);
      composite |= page.uncertainForm(glyph.text);
      final family = familyFor(page, glyph);
      if (family == null) {
        missing.add(text);
        continue;
      }
      if (!_loaded.contains(family)) needed.add(family);
      if (glyph.wood) {
        woodFallback |= family != woodFamily;
      } else if (family != face.family &&
          family != extendedKai &&
          family != BodyFace.kai.family) {
        final extra = BodyFace.values.firstWhere((f) => f.family == family);
        (extras[extra.label] ??= {}).add(text);
      } else if (face != BodyFace.kai &&
          family != face.family &&
          han(text.runes.first)) {
        fallback.add(text);
      }
    }
    return (
      warnings: [
        if (!available(face))
          '未找到${face.label}字库 ${face.family}.ttf，已改用全字齊楷。'
        else if (fallback.isNotEmpty)
          '${face.label} 本页缺少 ${fallback.length} 种汉字，已用全字齊楷补排：'
              '${fallback.take(12).map((c) => '$c（${codePoints(c)}）').join('、')}。',
        for (final entry in extras.entries)
          '已用${entry.key}按原码点补排 ${entry.value.length} 种汉字：${entry.value.take(12).join()}。',
        if (woodFallback) '本页部分刻本句读缺字，预览已改用正文字库。',
        if (missing.isNotEmpty)
          '本页字库缺少 ${missing.length} 种字形，已用方框标示，文字层保留原文：${missing.take(12).map(codePoints).join('、')}。',
        if (composite) '复合字素可能仅显示基础字形，文字层保留完整原文。',
      ],
      loading: needed.isEmpty
          ? null
          : Future.wait([
              for (final name in needed)
                _loading.putIfAbsent(name, () => _register(name)),
            ]),
    );
  }

  Future<void> writeTo(
    Directory directory, {
    Iterable<BodyFace> faces = const [],
  }) async {
    final families = {
      BodyFace.kai.family,
      if (_coverage.containsKey(extendedKai)) extendedKai,
      if (_coverage.containsKey(woodFamily)) woodFamily,
      for (final face in faces)
        if (available(face)) face.family,
    };
    for (final name in {
      for (final family in families) ...['$family.ttf', ?bookFamilies[family]],
      _sources,
    }) {
      final data = await rootBundle.load('$_root$name');
      await File.fromUri(directory.uri.resolve(name))
          .writeAsBytes(Uint8List.sublistView(data));
    }
  }
}
