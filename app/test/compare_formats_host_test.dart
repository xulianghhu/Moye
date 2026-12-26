import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moye/src/book.dart';
import 'package:moye/src/reader.dart';

import 'native.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('DOCX、EPUB 和 TXT 在白文简转繁与变长校改后保留导入原字，不回读外部路径', () async {
    final dir = await Directory.systemTemp.createTemp('moye-format-fixtures-');
    addTearDown(() => dir.delete(recursive: true));
    const original = '东风拂过小桥，桃花映水。';
    Future<File> zip(String name, Map<String, String> contents) async {
      final file = File.fromUri(dir.uri.resolve(name));
      for (final entry in contents.entries) {
        final part = File.fromUri(dir.uri.resolve(entry.key));
        await part.parent.create(recursive: true);
        await part.writeAsString(entry.value);
      }
      final result = await Process.run('/usr/bin/zip', [
        '-q',
        '-0',
        file.path,
        ...contents.keys,
      ], workingDirectory: dir.path);
      expect(result.exitCode, 0, reason: result.stderr as String);
      return file;
    }

    final docx = await zip('春.docx', {
      '[Content_Types].xml':
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
          '</Types>',
      '_rels/.rels':
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
          '</Relationships>',
      'word/document.xml':
          '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
          '<w:body><w:p><w:r><w:t>东风拂过小桥，</w:t></w:r><w:r><w:t>桃花映水。</w:t></w:r></w:p></w:body>'
          '</w:document>',
    });
    final epub = await zip('春.epub', {
      'mimetype': 'application/epub+zip',
      'META-INF/container.xml':
          '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>'
          '</container>',
      'OEBPS/book.opf':
          '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:identifier id="id">spring</dc:identifier><dc:title>春</dc:title><dc:language>zh</dc:language></metadata>'
          '<manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest>'
          '<spine><itemref idref="a"/></spine></package>',
      'OEBPS/a.xhtml':
          '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>春天</title></head>'
          '<body><p>东风<span>拂过小桥，</span>桃花映水。</p></body></html>',
    });
    final txt = await File.fromUri(dir.uri.resolve('春.txt'))
        .writeAsString(original);
    final reader = Reader(await startNativeEngine());
    addTearDown(reader.shutdown);
    for (final file in [docx, epub, txt]) {
      await reader.openFile(file.path);
      await reader.view(BookPart.body);
      await reader.configure(
        const LayoutOptions(punctuation: Punctuation.plain, traditional: true),
      );
      expect(reader.failed, isFalse, reason: reader.message);
      expect(reader.selected?.path, await file.resolveSymbolicLinks());
      await file.delete();
      expect((await reader.openingText(reader.page!)).single.text, original);
      expect(reader.page!.glyphs.first.text, '東');
      expect(
        reader.page!.glyphs.where((g) => !g.hidden && g.text == '，'),
        isEmpty,
      );
      await reader.replace(reader.page!, (
        start: (block: 0, byte: 0),
        end: (block: 0, byte: 3),
      ), '仲春');
      expect(reader.failed, isFalse, reason: reader.message);
      final result = (await reader.openingText(reader.page!)).single;
      expect(result.text, original);
      expect(result.changed, isTrue);
      expect(reader.page!.sourceText, contains('仲春'));
      await reader.undo();
      expect((await reader.openingText(reader.page!)).single.changed, isFalse);
    }
  }, skip: !Platform.isMacOS);
}
