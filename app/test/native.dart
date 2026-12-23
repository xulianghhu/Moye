import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/engine.dart';
import 'package:path/path.dart' as p;

void interceptLaunch(bool Function(Uri) launch) {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    expectSync(call.method, 'launch');
    return launch(Uri.parse(call.arguments['url'] as String));
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

Future<Engine> startNativeEngine() {
  const override = String.fromEnvironment('MOYE_TEST_BRIDGE');
  final library = switch (Platform.operatingSystem) {
    'macos' => 'libmoye_bridge.dylib',
    'linux' => 'libmoye_bridge.so',
    'windows' => 'moye_bridge.dll',
    _ => throw UnsupportedError('请在桌面宿主运行原生桥自测'),
  };
  return Engine.start(
    libraryPath: override.isEmpty
        ? p.absolute('..', 'engine', 'target', 'release', library)
        : p.absolute(override),
  );
}

Future<File> writeTestPdf(File file, List<String> objects, {int? info}) {
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final body in objects) {
    offsets.add(pdf.length);
    pdf.writeln('${offsets.length} 0 obj\n$body\nendobj');
  }
  final xref = pdf.length;
  final size = offsets.length + 1;
  pdf.writeln('xref\n0 $size\n0000000000 65535 f ');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.writeln(
    'trailer\n<< /Size $size /Root 1 0 R${info == null ? '' : ' /Info $info 0 R'} >>\nstartxref\n$xref\n%%EOF',
  );
  return file.writeAsString(pdf.toString());
}

String pdfText(String s) =>
    '<FEFF${s.codeUnits.map((u) => u.toRadixString(16).padLeft(4, '0')).join()}>';

// Two contents leaves, then three differently shaded body leaves. The first
// and last body pages link to each other and to different contents pages.
Future<File> writeTestEdition(File file) {
  String link(String rect, int target) =>
      '<< /Type /Annot /Subtype /Link /Rect [$rect] /Dest [$target 0 R /Fit] >>';
  String page(int stream, String links) =>
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 550 778] /Resources << >> '
      '/Contents $stream 0 R /Annots [$links] >>';
  String artwork(int shade) {
    final data = '0.$shade g 0 0 550 778 re f';
    return '<< /Length ${data.length} >>\nstream\n$data\nendstream';
  }

  const column = '425 56 465 722';
  const rail = '27 155 72 338';
  const note = '280 390 316 408';
  return writeTestPdf(file, [
    '<< /Type /Catalog /Pages 2 0 R /Outlines 13 0 R >>',
    '<< /Type /Pages /Count 5 /Kids [3 0 R 4 0 R 5 0 R 6 0 R 7 0 R] >>',
    page(8, link(column, 5)),
    page(9, link(column, 7)),
    page(10, '${link(rail, 3)} ${link(note, 7)}'),
    page(11, link(rail, 3)),
    page(12, '${link(rail, 4)} ${link(note, 5)}'),
    for (final shade in [9, 8, 7, 6, 5]) artwork(shade),
    '<< /Type /Outlines /First 14 0 R /Last 16 0 R /Count 3 >>',
    '<< /Title ${pdfText('目錄')} /Dest [3 0 R /Fit] /Next 15 0 R >>',
    '<< /Title ${pdfText('卷一')} /Dest [5 0 R /Fit] /Prev 14 0 R /Next 16 0 R >>',
    '<< /Title ${pdfText('卷二')} /Dest [7 0 R /Fit] /Prev 15 0 R >>',
    '<< /Creator ${pdfText('墨叶 · 古籍排印 1.5.2')} /Title ${pdfText('《云集》')} '
        '/Author ${pdfText('林泉')} >>',
  ], info: 17);
}
