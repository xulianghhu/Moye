"""Independent, offline checks of the release CLI with the full book fonts."""

import os
from pathlib import Path
from struct import pack, pack_into
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile

import pymupdf

from accept_documents import pdf_links
from moye_abi import FONTS, ROOT


CLI = ROOT / "engine/target/release" / ("moye-cli.exe" if sys.platform == "win32" else "moye-cli")


def epub(path, chapters, nav=""):
    with ZipFile(path, "w") as book:
        book.writestr("mimetype", "application/epub+zip")
        book.writestr("META-INF/container.xml",
                      '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>')
        items, spine = [], []
        if nav:
            items.append('<item id="nav" href="toc.xhtml" media-type="application/xhtml+xml" properties="nav"/>')
            book.writestr("toc.xhtml", '<html xmlns:epub="http://www.idpf.org/2007/ops"><body>'
                          f'<nav epub:type="toc">{nav}</nav></body></html>')
        for i, text in enumerate(chapters):
            items.append(f'<item id="p{i}" href="{i}.xhtml" media-type="application/xhtml+xml"/>')
            spine.append(f'<itemref idref="p{i}"/>')
            book.writestr(f"{i}.xhtml", f"<html><body>{text}</body></html>")
        book.writestr("book.opf", f"<package><metadata><title>{path.stem}</title><creator>林小山</creator>"
                      f"</metadata><manifest>{''.join(items)}</manifest><spine>{''.join(spine)}</spine></package>")


def kindle(version, text, hybrid=False):
    # Uncompressed Palm records. EXTH 121 points past BOUNDARY to the second header.
    def header(v, body, extra=()):
        length = 264 if v == 8 else 232
        data = bytearray(16 + length)
        pack_into(">HHIHH", data, 0, 1, 0, len(body), 1, 4096)
        pack_into(">4sIIIII", data, 16, b"MOBI", length, 2, 65001, 0, v)
        pack_into(">I", data, 128, 64)
        fields = [(100, "林小舟".encode()), (503, "溪山小記".encode()), *extra]
        exth = b"".join(pack(">II", key, 8 + len(value)) + value for key, value in fields)
        return data + pack(">4sII", b"EXTH", len(exth) + 12, len(fields)) + exth

    body = f"<html><body>{text}</body></html>".encode()
    records = [header(version, body), body]
    if hybrid:
        old = b"<html><body>OLD</body></html>"
        records[:0] = [header(6, old, [(121, pack(">I", 3))]), old, b"BOUNDARY"]
    data = bytearray(80 + 8 * len(records))
    data[60:68] = b"BOOKMOBI"
    pack_into(">H", data, 76, len(records))
    for i, record in enumerate(records):
        pack_into(">I", data, 78 + 8 * i, len(data))
        data.extend(record)
    return data


class CliTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.src = self.root / "文稿"
        self.src.mkdir()

    def export(self, name, *flags, status=0):
        out = self.root / name
        out.mkdir(exist_ok=True)
        result = subprocess.run([CLI, "--export", *flags, out, self.src],
                                env={**os.environ, "MOYE_FONTS_DIR": str(FONTS)},
                                capture_output=True, encoding="utf-8")
        self.assertEqual(result.returncode, status, result.stderr)
        return out, result

    def test_mixed_sources_and_partial_retry(self):
        sub = self.src / "選集"
        sub.mkdir()
        (sub / "诗稿.txt").write_text("# 卷一\n## 山中\n【有序】\n风起山云动，石间泉水清。\n𠀀", encoding="utf-8")
        epub(self.src / "山水別集.epub", [
            '<div id="q">清晨</div><p><span id="p">晨景</span></p><p>山雨初晴<br/>日照松林</p>',
            "<h1>暮色</h1><p>晚霞映水</p>",
        ], '<ol><li><a href="0.xhtml#q">清晨</a><ol><li><a href="0.xhtml#p">晨景</a></li></ol></li>'
           '<li><a href="1.xhtml">暮色</a></li></ol>')
        ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
        with ZipFile(self.src / "山居笔记.docx", "w") as book:
            book.writestr("word/document.xml", f'<w:document {ns}><w:body><w:p><w:pPr>'
                          '<w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>山居</w:t></w:r></w:p><w:p>'
                          '<w:r><w:t>窗前竹影</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r>'
                          '<w:r><w:t>斜入书房</w:t></w:r></w:p></w:body></w:document>')
            book.writestr("word/footnotes.xml", f'<w:footnotes {ns}><w:footnote w:id="2">'
                          '<w:p><w:r><w:t>一作松影</w:t></w:r></w:p></w:footnote></w:footnotes>')
        with pymupdf.open() as doc:
            for text in ("序言\n云开月出。", "夜渡\n风过小桥。"):
                doc.new_page().insert_text((80, 96), text, fontname="china-s", fontsize=18)
            doc.set_toc([[1, "序言", 1], [1, "夜渡", 2]])
            doc.save(self.src / "湖上行舟.pdf")
        out, _ = self.export("成书", "--traditional")
        saved = {p: p.read_bytes() for p in out.iterdir()}
        self.assertEqual(len(saved), 4)
        for title, phrase in [("诗稿", "山中【有序】風起山雲動，石間泉水清。𠀀"),
                              ("山居笔记", "窗前竹影【一作松影】斜入書房"),
                              ("湖上行舟", "序言雲開月出。夜渡風過小橋。"),
                              ("山水別集", "清晨晨景山雨初晴日照松林")]:
            with self.subTest(title=title), pymupdf.open(out / f"{title}・繁體豎排.pdf") as doc:
                toc = doc.get_toc()
                self.assertEqual(toc[:2], [[1, "封面", 1], [1, "目錄", 2]])
                self.assertEqual([n + 1 for n, _ in pdf_links(doc[1]) if n >= 2], [row[2] for row in toc[2:]])
                self.assertIn(phrase, "".join(doc[2].get_text().split()))
                if title == "山水別集":
                    self.assertEqual(toc[2:], [[1, "清晨", 3], [2, "晨景", 3], [1, "暮色", 4]])
                    self.assertEqual(doc.metadata["author"], "林小山")
                    self.assertIn("晚霞映水", "".join(doc[3].get_text().split()))
        (self.src / "损坏.epub").write_bytes(b"not an archive")
        with pymupdf.open() as doc:
            doc.new_page().draw_rect((10, 10, 90, 90))
            doc.save(self.src / "扫描.pdf")
        _, retry = self.export("成书", "--traditional", status=1)
        for bad in ("损坏.epub", "扫描.pdf"):
            self.assertIn(bad, retry.stderr)
        self.assertEqual(len(list(out.iterdir())), 8)
        for path, data in saved.items():
            self.assertEqual(path.read_bytes(), data)

    def test_body_faces_preserve_slip_text_and_links(self):
        text = "作者：林小山\n# 字例\n明月幾時有[1]，把酒問青天。\n[1]原注。\n万萬东東俞兪清淸閒𠀀\n"
        (self.src / "異體.txt").write_text(text, encoding="utf-8")
        faces = {"kai": "InkLeaf", "ming": "InkColumnOne", "genryu": "InkRiverTC",
                 "wenkai": "InkCloudTC", "zhuque": "InkVermilion", "serif": "InkSerifTC",
                 "huninn": "InkPearl", "hei": "InkHarborSans"}
        for key, family in faces.items():
            out, result = self.export(key, "--font=" + key)
            with self.subTest(face=key), pymupdf.open(out / "異體・豎排.pdf") as doc:
                self.assertTrue(any(f"+{family}-" in f[3] for f in doc[2].get_fonts()))
                self.assertEqual("补排" in result.stdout, key not in ("kai", "ming"))
                self.assertIn("万萬东東俞兪清淸閒𠀀", "".join(doc[2].get_text().split()))
                self.assertEqual([n for n, _ in pdf_links(doc[2])].count(2), 2)
                book = (doc[0].get_pixmap().samples, doc.get_toc(),
                        [(p.get_text(), list(pdf_links(p))) for p in doc])
                if key == "kai":
                    reference, body = book, doc[2].get_pixmap().samples
                else:
                    self.assertEqual(book, reference)
                    self.assertNotEqual(doc[2].get_pixmap().samples, body)

    def test_folded_book_pairs_rails_and_links_all_eighty_volumes(self):
        text = "".join(f"第{i}卷\n山風明月，溪上輕舟。\n" for i in range(1, 81))
        (self.src / "折頁.txt").write_text(text, encoding="utf-8")
        for cover, red in ((True, True), (True, False), (False, False)):
            flags = ["--half-rail"]
            if red:
                flags.append("--vermilion")
            if not cover:
                flags.append("--no-cover")
            out, _ = self.export(f"{cover}-{red}", *flags)
            with self.subTest(cover=cover, red=red), pymupdf.open(out / "折頁・豎排.pdf") as doc:
                contents = int(cover)
                body = contents + 8
                self.assertEqual(len(doc), body + 80)
                self.assertEqual(doc.get_toc()[contents + 1:],
                                 [[1, f"第{i + 1}卷", body + i + 1] for i in range(80)])
                self.assertEqual([n for i in range(contents, body) for n, _ in pdf_links(doc[i]) if n >= body],
                                 list(range(body, body + 80)))
                for i in range(contents, len(doc)):
                    page = doc[i]
                    verso = (i - contents) % 2
                    spans = page.get_texttrace()
                    rail = [(c[0], c[2][1]) for s in spans for c in s["chars"] if c[2][0] == 550 * verso]
                    self.assertTrue(rail)
                    if verso:
                        self.assertEqual(rail, recto)
                    else:
                        recto = rail
                    if i >= body:
                        self.assertIn("山風明月", "".join(page.get_text().split()))
                        self.assertEqual(any("InkWood" in s["font"] for s in spans), red)
                        # The first contents column is the heading, not a volume.
                        self.assertEqual([n for n, _ in pdf_links(page)],
                                         [contents, contents + (i - body + 1) // 11])

    def test_restarted_epub_notes_do_not_consume_the_next_chapter(self):
        rights = "<h1>版权信息</h1><p>版权所有，侵权必究。</p>"
        epub(self.src / "江村志.epub", [
            rights,
            '<h1>目录</h1><p>CONTENTS</p><p><a href="#pre">序</a></p><p><a href="#main">目录学</a></p>'
            '<h1 id="pre">序</h1><p>岁时有记。</p><h1 id="main">目录学</h1>'
            '<p>甲<span class="sup">[1]</span>。</p><p>[1] 溪畔。</p>'
            '<p>乙<span class="sup">[1]</span>。</p><p>[1] 桥边。</p>'
            '<p>丙<sup>①</sup>。</p><p>①集解。</p><p class="note">校记。</p><p>舟过山前。</p>',
            rights + "<p>本章考察古代出版制度。</p>",
        ])
        for omit in (False, True):
            out, _ = self.export(str(omit), "--vermilion", *(["--omit-copyright"] if omit else []))
            with self.subTest(omit=omit), pymupdf.open(out / "江村志・豎排.pdf") as doc:
                chars = [(chr(c[0]), round(s["size"], 1)) for page in list(doc)[2:]
                         for s in page.get_texttrace() for c in s["chars"]]
                text = "".join(c for c, _ in chars)
                self.assertNotIn("CONTENTS", text)
                self.assertEqual(text.count("版权所有"), 2 - int(omit))
                self.assertIn("本章考察古代出版制度", text)
                for field, size in [("溪桥集校", 22), ("甲乙丙舟考察", 29.5)]:
                    for c in field:
                        self.assertEqual([s for char, s in chars if char == c], [size], c)

    def test_kindle_variants_and_navigation(self):
        text = ('<h1>Table of Contents</h1><p><a filepos=12>卷一</a></p><p><a filepos=47>卷二</a></p>'
                '<mbp:pagebreak/><h1>版权页</h1><p>版权所有，侵权必究。</p><h1>卷一</h1><p>暮春初霽。</p>'
                '<h2>溪橋</h2><p>風過長堤【一作短堤】。</p><h2>夜泊</h2><p>日暮維舟。</p>'
                '<h1>卷二</h1><p>明晨出谷。</p>')
        books = {"舊版.mobi": kindle(6, text), "新版.azw3": kindle(8, text), "合訂.azw": kindle(8, text, True)}
        for name, data in books.items():
            (self.src / name).write_bytes(data)
        for omit in (False, True):
            out, _ = self.export(str(omit), "--vermilion", *(["--omit-copyright"] if omit else []))
            self.assertEqual(len(list(out.iterdir())), 3)
            for name in books:
                with self.subTest(name=name, omit=omit), pymupdf.open(out / f"{Path(name).stem}・豎排.pdf") as doc:
                    self.assertEqual((doc.metadata["title"], doc.metadata["author"]), ("溪山小記", "林小舟"))
                    self.assertIn("林小舟", "".join(doc[0].get_text().split()))
                    toc = doc.get_toc()[2:]
                    self.assertEqual([t[1] for t in toc], (["版权页"] if not omit else []) + ["卷一", "溪橋", "夜泊", "卷二"])
                    self.assertEqual([t[0] for t in toc[-4:]], [1, 2, 2, 1])
                    self.assertEqual([n + 1 for n, _ in pdf_links(doc[1]) if n >= 2], [t[2] for t in toc])
                    self.assertIn("明晨出谷", "".join(doc[toc[-1][2] - 1].get_text().split()))
                    body = "".join("".join(p.get_text().split()) for p in list(doc)[2:])
                    self.assertNotIn("TableofContents", body)
                    self.assertEqual(body.count("版权所有"), int(not omit))
                    for phrase in ("暮春初霽", "一作短堤", "日暮維舟", "明晨出谷"):
                        self.assertEqual(body.count(phrase), 1)
        for name, data in books.items():
            self.assertEqual((self.src / name).read_bytes(), data)

    def test_kindle_rejects_damaged_and_protected_books_without_output(self):
        for suffix, version in ((".mobi", 6), (".azw3", 8), (".azw", 8)):
            data = kindle(version, "<p>溪上。</p>", hybrid=suffix == ".azw")
            first = int.from_bytes(data[78:82], "big")
            (self.src / ("损坏" + suffix)).write_bytes(data[:first + 8])
            if suffix == ".azw":
                second = data.index(b"BOUNDARY") + 8
                protected = data.copy()
                protected[second + 13] = 1
                (self.src / "副本保护.azw").write_bytes(protected)
            data[first + 13] = 2
            (self.src / ("保护" + suffix)).write_bytes(data)
        (self.src / "其他.azw3").write_bytes(b"not bookmobi" * 100)
        out, result = self.export("拒收", status=1)
        self.assertEqual(list(out.iterdir()), [])
        self.assertEqual(result.stderr.count("DRM 保护"), 4, result.stderr)
        self.assertEqual(result.stderr.count("Kindle 文件损坏"), 3, result.stderr)
        self.assertIn("不支持此 Kindle", result.stderr)
        (self.src / "溪上.mobi").write_bytes(kindle(6, "<p>溪上。</p>"))
        mixed, _ = self.export("混合", status=1)
        self.assertEqual(list(mixed.iterdir()), [mixed / "溪上・豎排.pdf"])


if __name__ == "__main__":
    unittest.main()
