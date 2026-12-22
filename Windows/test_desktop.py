"""Run on the desktop with Python 3.13, or with QT_QPA_PLATFORM=offscreen."""

import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic, sleep
from zipfile import ZipFile
from xml.etree import ElementTree as ET
from io import BytesIO
from PIL import Image

import pikepdf
import pypdfium2 as pdfium
from desktop import Switch, Window, raster
from books import Book, BodyColumns, body_pages, load, prepare_book, remove_body_pages
from layout import Layout, articles, prose
from printing import COLORS, FACES, SCHEMES, Options, export
from PySide6.QtCore import QMimeData, QPoint, QSettings, Qt, QTimer, QUrl
from PySide6.QtGui import QDragEnterEvent, QDropEvent, QIcon
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication, QComboBox, QMessageBox


class Desktop(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])
        cls.app.setStyle("Fusion")
        cls.app.setWindowIcon(QIcon(str(Path(__file__).with_name("Moye.ico"))))

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / "输出"
        self.out.mkdir()
        self.src = self.root / "試排（選本）.txt"
        self.src.write_text(
            "# 词\n## 湖上[1]\n明月几时有[2]，把酒问青天。 归舟入远山。\n说明：春日之景。\n[1]词调。\n[2]月出。\n# 文\n風【一作雲】雨𠀀",
            encoding="utf-8",
        )
        self.settings = QSettings(str(self.root / "test.ini"), QSettings.Format.IniFormat)
        self.settings.setValue("directory", str(self.out))
        self.w = Window(settings=self.settings)
        self.w.show()
        self.addCleanup(self.close)
        self.wait(lambda: self.w.info)

    def close(self):
        if self.w.task:
            self.w.stop.set()
            self.wait(lambda: not self.w.task)
        self.w.close()

    def wait(self, done):
        end = monotonic() + 30
        while not done():
            self.app.processEvents()
            sleep(0.005)
            self.assertLess(monotonic(), end, self.w.proof.text())

    def test_fixed_epub_queue(self):
        w = self.w
        self.assertFalse(w.opt.epub)
        self.assertEqual(next(iter(SCHEMES)), "玄金")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info and w.selected)
        w.generate.click()
        self.wait(lambda: not w.task)
        original = w.selected.output.path
        plan = w.base.prepared[1]
        w.output_format.setCurrentIndex(w.output_format.findData(True))
        self.assertIsNone(w.selected.output)
        self.assertIs(w.base.prepared[1], plan)
        self.assertEqual(w.generate.text(), "生成 EPUB")
        w.generate.click()
        self.assertFalse(w.output_format.isEnabled())
        self.wait(lambda: not w.task)
        result = w.selected.output
        self.assertEqual(result.path, original.with_suffix(".epub"))
        self.assertGreater(result.pairs, 0)
        with ZipFile(result.path) as z, pdfium.PdfDocument(original) as doc:
            self.assertIsNone(z.testzip())
            self.assertEqual(z.infolist()[0].filename, "mimetype")
            self.assertEqual(z.read("mimetype"), b"application/epub+zip")
            opf = ET.fromstring(z.read("book.opf"))
            spine = opf.find("{*}spine")
            self.assertEqual(spine.get("page-progression-direction"), "rtl")
            self.assertEqual(len(spine), len(doc))
            nav = ET.fromstring(z.read("nav.xhtml"))
            self.assertEqual([(a.text,a.get("href")) for a in nav.iterfind(".//{*}a")],
                             [(b.get_title(), f"p{b.get_dest().get_index()+1}.xhtml") for b in doc.get_toc()])
            for n in range(1, len(doc)+1):
                page = ET.fromstring(z.read(f"p{n}.xhtml"))
                self.assertEqual(page.find(".//{*}meta").get("content"), "width=1100, height=1556")
                with Image.open(BytesIO(z.read(f"p{n}.png"))) as image:
                    self.assertEqual(image.tobytes(), doc[n-1].render(scale=2).to_pil().tobytes())
            cover = ET.fromstring(z.read("p1.xhtml"))
            self.assertEqual(cover.find(".//{*}a").get("{http://www.w3.org/1999/xlink}href"), "p2.xhtml")
        w.generate.click()
        self.wait(lambda: not w.task)
        self.assertTrue(w.selected.output.path.name.endswith(" (2).epub"))
        w.output_format.setCurrentIndex(0)
        self.assertFalse(w.opt.epub)
        self.assertTrue(original.exists() and result.path.exists())

    def test_cancel_epub_after_render(self):
        def progress(value, text):
            if text.startswith("生成 EPUB"):
                raise InterruptedError
        with self.assertRaises(InterruptedError):
            export(self.src, self.out, Options(epub=True), progress=progress)
        self.assertFalse(list(self.out.iterdir()))

    def test_cover_schemes_and_white_slip(self):
        w = self.w
        self.assertEqual(w.opt.color, "#13413C")
        self.assertFalse(w.opt.custom_color or w.custom_box.isVisible())
        w.add([self.src])
        self.wait(lambda: not w.task and w.info and w.selected)
        plan = w.base.prepared[1]
        def check_cover(background, paper, ink):
            self.wait(lambda: w.proof.image.toImage().pixelColor(120, 124).name().upper() == paper)
            self.assertIs(w.base.prepared[1], plan)
            w.generate.click()
            self.wait(lambda: not w.task)
            with pdfium.PdfDocument(w.selected.output.path) as doc:
                page = doc[0].render(scale=2).to_pil()
                for point, expected in [((600, 600), background), ((120, 124), paper), ((108, 124), ink)]:
                    self.assertEqual(page.getpixel(point), tuple(bytes.fromhex(expected[1:])))
                    self.assertEqual(w.proof.image.toImage().pixelColor(*point).name().upper(), expected)
        for background, paper, ink in SCHEMES.values():
            w.swatches[background].click()
            self.assertFalse(w.custom_box.isVisible())
            check_cover(background, paper, ink)
            w.custom_scheme.click()
            self.assertTrue(w.custom_box.isVisible())
            check_cover(background, "#FFFFFF", "#231F20")
        for color in COLORS.values():
            w.swatches[color].click()
            check_cover(color, "#FFFFFF", "#231F20")
        w.recolor("#F6EDDB")
        check_cover("#F6EDDB", "#FFFFFF", "#231F20")
        restored = Window(settings=self.settings)
        self.addCleanup(restored.close)
        self.assertEqual(restored.opt, w.opt)
        self.settings.setValue("custom_color", False)
        self.settings.setValue("solid", True)
        migrated = Window(settings=self.settings)
        self.addCleanup(migrated.close)
        self.assertEqual(migrated.opt, w.opt)
        migrated.swatches["#F6EDDB"].click()
        self.assertFalse(migrated.opt.custom_color or self.settings.contains("solid"))
        self.settings.remove("custom_color")
        legacy = Window(settings=self.settings)
        self.addCleanup(legacy.close)
        self.assertEqual(legacy.opt.color, "#F6EDDB")
        self.assertEqual(legacy.opt.slip_colors, ("#FFFFFF", "#231F20"))

    def test_hide_and_restore_author(self):
        source = self.root / "春山集.txt"
        source.write_text("作者：林小山\n# 春日\n山色入簾。", encoding="utf8")
        w = self.w
        w.add([source, self.src])
        self.wait(lambda: not w.task and w.info and w.selected)
        self.assertEqual(w.cover_author.text(), "林小山")
        w.cover_author.setFocus()
        w.cover_author.selectAll()
        QTest.keyClick(w.cover_author, Qt.Key.Key_Backspace)
        QTest.keyClick(w.cover_author, Qt.Key.Key_Return)
        w.cover_title.setFocus()
        w.queue.setCurrentRow(1)
        self.wait(lambda: w.info)
        self.assertIsNone(w.selected.cover_author)
        w.queue.setCurrentRow(0)
        self.wait(lambda: w.info and w.custom_slip)
        w.swatches["#222529"].click()
        for edit, expected in (("", ""), ("山人校注", "山人校注"), (None, "林小山")):
            if edit is None:
                w.auto_author.click()
            elif edit:
                w.cover_author.setText(edit)
            self.assertEqual(w.cover_author.text(), expected)
            self.assertEqual(w.selected.cover_author, edit)
            w.generate.click()
            self.wait(lambda: not w.task)
            with pdfium.PdfDocument(w.selected.output.path) as doc:
                self.assertEqual(doc.get_metadata_dict()["Author"], "林小山")
                text = "".join(doc[0].get_textpage().get_text_bounded().split())
                self.assertIn(text, ("春山集" + expected, expected + "春山集"))
        hidden = export(w.selected.output.path, self.out, Options(color=w.opt.color, cover_author=""))
        with pdfium.PdfDocument(hidden.path) as doc:
            self.assertEqual("".join(doc[0].get_textpage().get_text_bounded().split()), "春山集")

    def test_editable_automatic_cover_fields(self):
        source = self.root / "江南小记（选本）.txt"
        source.write_text("作者：陈云\n# 春日\n江南春早，山光水色。\n# 秋日\n秋水长天。", encoding="utf8")
        w = self.w
        w.add([source, self.src])
        self.wait(lambda: not w.task and w.info and w.selected)
        self.assertEqual((w.cover_title.text(), w.cover_author.text()), ("江南小记", "陈云"))
        self.assertFalse(w.auto_title.isEnabled() or w.auto_author.isEnabled())
        plan = w.base.prepared[1]
        w.cover_author.setText("林小山撰")
        self.wait(lambda: w.custom_slip is not None)
        self.assertIs(plan, w.base.prepared[1])
        w.configure(traditional=True)
        w.cover_author.setText("林小山校注")
        self.wait(lambda: not w.turning)
        self.assertEqual((w.cover_title.text(), w.cover_author.text()), ("江南小記", "林小山校注"))
        w.cover_title.setText("山居別集")
        w.auto_author.click()
        self.assertEqual((w.cover_title.text(), w.cover_author.text()), ("山居別集", "陳雲"))
        w.cover_title.clear()
        w.cover_title.editingFinished.emit()
        self.assertEqual(w.cover_title.text(), "江南小記")
        w.cover_author.setText("林小山撰")
        w.queue.setCurrentRow(1)
        w.cover_author.setText("新署名")
        self.wait(lambda: w.info and w.custom_slip)
        self.assertEqual(w.cover_author.text(), "新署名")
        w.auto_author.click()
        self.assertEqual(w.cover_author.text(), "")
        w.queue.setCurrentRow(0)
        self.wait(lambda: w.info and w.custom_slip)
        self.assertEqual(w.cover_author.text(), "林小山撰")
        w.generate.click()
        self.wait(lambda: not w.task)
        pdf = w.selected.output.path
        changed = export(pdf, self.out, Options(cover_author="西溪林小山校注" * 4, cover_title="山中四時" * 22))
        with pdfium.PdfDocument(pdf) as a, pdfium.PdfDocument(changed.path) as b:
            for doc in (a, b):
                self.assertEqual(doc.get_metadata_dict()["Author"], "陳雲")
                self.assertEqual(doc.get_metadata_dict()["Title"], "江南小記（選本）")
            self.assertIn("林小山撰", a[0].get_textpage().get_text_bounded())
            self.assertIn("西溪林小山校注" * 4, "".join(b[0].get_textpage().get_text_bounded().split()))
            self.assertEqual(a[2].get_textpage().get_text_bounded(), b[2].get_textpage().get_text_bounded())
        author_only = export(pdf, self.out, Options(cover_author="山人"))
        with pdfium.PdfDocument(author_only.path) as doc:
            self.assertIn("山人", doc[0].get_textpage().get_text_bounded())

    def test_cover_and_removal_are_per_job(self):
        w = self.w
        source = self.root / "山居集.txt"
        source.write_text("## 序言\n开篇。\n" + "".join(f"# 山居第{i}篇\n山雨初晴。\n" for i in range(1, 17)), encoding="utf8")
        w.add([source, self.src])
        self.wait(lambda: not w.task and w.info)
        first = w.base.prepared[1]
        self.assertFalse(first.body_done)
        w.cover_title.setText("溪山拾遺")
        self.wait(lambda: w.custom_slip is not None)
        self.assertIs(w.base.prepared[1], first)
        w.switches["cover"].click()
        self.wait(lambda: not w.turning and not w.title_box.isVisible())
        w.switches["cover"].click()
        self.wait(lambda: not w.turning and w.custom_slip is not None)
        w.tabs[1].click()
        w.edit_pages(body_pages("1,3，5-8,6-8"))
        self.wait(lambda: not w.turning)
        self.assertEqual([s for s, level in w.selected.edited.lines if level][:3], ["山居第1篇", "山居第3篇", "山居第8篇"])
        w.edit_pages("undo")
        self.wait(lambda: not w.turning)
        self.assertEqual(w.selected.edited.lines, load(source, lambda: None, True).lines)
        w.edit_pages(body_pages("1,3,5-8"))
        self.wait(lambda: not w.turning)
        w.queue.setCurrentRow(1)
        self.wait(lambda: w.info)
        self.assertEqual(w.cover_title.text(), "試排")
        self.assertFalse(w.cover_author.text() or w.custom_slip or w.selected.edited)
        w.queue.setCurrentRow(0)
        self.wait(lambda: w.info and w.custom_slip is not None)
        self.assertEqual(w.cover_title.text(), "溪山拾遺")
        w.configure(vermilion=True, traditional=True, half_rail=True, omit_copyright=True)
        self.wait(lambda: not w.turning)
        w.generate.click()
        self.wait(lambda: not w.task)
        self.assertTrue(w.selected.output, w.selected.error)
        pdf = w.selected.output.path
        self.assertTrue(pdf.name.startswith("山居集"))
        changed = export(pdf, self.out, Options(cover_title="山居雜錄"))
        with pdfium.PdfDocument(pdf) as a, pdfium.PdfDocument(changed.path) as b:
            self.assertIn("溪山拾遺", a[0].get_textpage().get_text_bounded())
            self.assertIn("山居雜錄", b[0].get_textpage().get_text_bounded())
            toc = [(n.get_title(), n.get_dest().get_index()) for n in a.get_toc()]
            self.assertEqual(toc, [(n.get_title(), n.get_dest().get_index()) for n in b.get_toc()])
            self.assertEqual([s for s, _ in toc[2:]], [f"山居第{i}篇" for i in [1, 3, *range(8, 17)]])
            for i in range(1, len(a)):
                self.assertEqual(a[i].get_textpage().get_text_bounded(), b[i].get_textpage().get_text_bounded())
        w.auto_title.click()
        self.assertIsNone(w.custom_slip)
        w.tabs[1].click()
        w.edit_pages("restore")
        self.wait(lambda: not w.turning)
        self.assertEqual(w.base.raw.lines[0][0], "序言")

    def test_remove_ranges_preserve_unselected_text(self):
        check = lambda: None
        s = "春風又綠江南岸。" * 1400
        self.src.write_text(s, encoding="utf8")
        raw = load(self.src, check, True)
        plan = Layout(raw, True, check, True, True)
        for invalid in ("", "-1", "3-1", "1,,2", "3.4", "0", "1-2-3"):
            with self.assertRaises(ValueError):
                body_pages(invalid)
        edited = remove_body_pages(raw, (raw, plan), body_pages("2,4-5,4,12"), False, check)
        self.assertFalse(plan.body_done)
        plan.extend(False, 999)
        text = "".join(run.text for i, page in enumerate(plan.content, 1) if i not in (2, 4, 5, 12)
                       for col in page.cols for run in col.runs)
        self.assertEqual(edited.lines, [(text, 0)])
        columns = BodyColumns((0, 9), (2, 2))
        partial = remove_body_pages(raw, (raw, plan), columns, False, check)
        retained = "".join(run.text for i, page in enumerate(plan.content) for j, col in enumerate(page.cols)
                           if not columns.start <= (i, j) <= columns.end for run in col.runs)
        self.assertEqual(partial.lines, [(retained, 0)])
        for bad in (BodyColumns((0, 0), (0, 11)), BodyColumns((0, 0), (plan.ready_body-1, len(plan.content[-1].cols)-1))):
            with self.assertRaises(ValueError):
                remove_body_pages(raw, (raw, plan), bad, False, check)
        for spec in ("1,999", f"1-{plan.ready_body}"):
            with self.assertRaises(ValueError):
                remove_body_pages(raw, (raw, plan), body_pages(spec), False, check)
        self.assertEqual(raw.lines, [(s, 0)])

    def test_pick_body_columns(self):
        w = self.w
        src = self.root / "行記.txt"
        rows = ["春日", "朝行。", "山中【山名清涼，一名青嶺。】有松。", *[f"林間第{i}亭。" for i in range(14)]]
        src.write_text("# " + "\n".join(rows), encoding="utf8")
        w.add([src, self.src])
        self.wait(lambda: not w.task and w.info)
        w.tabs[1].click()
        pick, hint, confirm = w.column_bars[0]
        pick.click()
        w.page_click(48, 150)
        w.page_click(462, 8)
        self.assertEqual(w.column_points, [])
        w.page_click(421+8, 200)
        w.page_click(421-8, 200)
        self.assertEqual(w.column_points, [(0, 2), (0, 2)])
        self.assertTrue(confirm.isEnabled())
        QTimer.singleShot(50, lambda: self.app.activeModalWidget().reject())
        confirm.click()
        self.assertIsNone(w.selected.edited)
        QTimer.singleShot(50, lambda: next(b for b in self.app.activeModalWidget().buttons()
                                           if self.app.activeModalWidget().buttonRole(b) == QMessageBox.DestructiveRole).click())
        confirm.click()
        self.wait(lambda: not w.turning)
        self.assertEqual([t for t, _ in w.selected.edited.lines], rows[:2]+rows[3:])
        w.edit_pages("undo")
        self.wait(lambda: not w.turning)
        w.configure(half_rail=True)
        self.wait(lambda: not w.turning)
        pick.click()
        w.turn(1)
        self.wait(lambda: not w.turning)
        w.page_click(453.25-41, 200)
        w.turn(-1)
        self.wait(lambda: not w.turning)
        w.page_click(506.75-9*41, 200)
        self.assertEqual(w.column_points, [(1, 1), (0, 9)])
        self.assertEqual(hint.text(), "第1页第10列 至 第2页第2列")
        w.edit_pages(BodyColumns(*sorted(w.column_points)))
        self.wait(lambda: not w.turning)
        self.assertEqual([t for t, _ in w.selected.edited.lines], rows[:9]+rows[13:])
        pick.click()
        w.configure(vermilion=True)
        self.wait(lambda: not w.turning)
        self.assertIsNone(w.column_points)
        self.assertEqual([t for t, _ in w.base.raw.lines], rows[:9]+rows[13:])
        pick.click()
        w.queue.setCurrentRow(1)
        self.wait(lambda: w.info)
        self.assertIsNone(w.column_points)
        self.assertIsNone(w.selected.edited)

    def test_epub_mixed_indexes_and_restarted_notes(self):
        src = self.root / "混排.epub"
        with ZipFile(src, "w") as z:
            z.writestr("META-INF/container.xml", '<container><rootfile full-path="book.opf"/></container>')
            z.writestr("book.opf", '<package><manifest><item id="x" href="x.html"/></manifest>'
                       '<spine><itemref idref="x"/></spine></package>')
            z.writestr("x.html", '<html><body><h1>目录</h1><p>CONTENTS</p><p><a href="#a">序</a></p>'
                       '<p><a href="#b">目录学</a></p><h1 id="a">序</h1><p>序文。</p><h1 id="b">目录学</h1>'
                       '<p>甲<span class="sup">[1]</span>。</p><p>[1] 释甲。</p>'
                       '<p>乙<span class="sup">[1]</span>。</p><p>[1] 释乙。</p>'
                       '<p>丙<sup>①</sup>。</p><p>①释丙。</p><p class="note">校记。</p><p>恢复正文。</p>'
                       '<p>目录</p><p>此为<a href="#a">序文</a>，并非链接列表。</p></body></html>')
        raw = load(src, lambda: None, True)
        parts, _ = articles(raw, True, lambda: None)
        self.assertEqual([a.title for a in parts], ["序", "目录学"])
        self.assertEqual([s for s, k in parts[1].body if k == "注釋"], ["[1] 释甲。", "[1] 释乙。", "①释丙。", "校记。"])
        self.assertIn(("恢复正文。", ""), parts[1].body)
        self.assertIn(("目录", ""), parts[1].body)

    def test_fit_preview_and_detail(self):
        w = self.w
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        w.custom_scheme.click()
        sizes = []

        def measure(view):
            self.app.processEvents()
            self.app.processEvents()
            size = view.pixmap().deviceIndependentSize()
            sizes.append((min(view.width()/550, view.height()/778), size.width(), size.height()))

        for dimensions in ((1050, 755), (930, 625)):
            w.resize(*dimensions)
            for i in (0, 1, 2):
                w.tabs[i].click()
                measure(w.proof)
            self.assertGreaterEqual(w.custom_box.height(), w.custom_box.minimumSizeHint().height())
        scroll_ranges = []
        def exercise():
            view = w.zoom_view
            try:
                for dimensions in ((830, 790), (600, 485)):
                    view.window().resize(*dimensions)
                    for i in (0, 1, 2):
                        w.zoom_tabs[i].click()
                        measure(view)
                        scroll_ranges.append((w.zoom_scroll.horizontalScrollBar().maximum(),
                                              w.zoom_scroll.verticalScrollBar().maximum()))
                w.zoom_detail.click()
                self.app.processEvents()
                scroll_ranges.append(w.zoom_scroll.verticalScrollBar().maximum())
                w.zoom_tabs[1].click()
                w.column_bars[1][0].click()
                measure(view)
                scroll_ranges.append(w.zoom_scroll.verticalScrollBar().maximum())
                size = view.pixmap().deviceIndependentSize()
                point = QPoint(round((view.width()-size.width())/2 + size.width()*503/550), view.height()//2)
                QTest.mouseClick(view, Qt.MouseButton.LeftButton, pos=point)
            finally:
                view.window().accept()
        QTimer.singleShot(30, exercise)
        w.zoom.click()
        self.assertEqual(len(sizes), 13)
        for scale, width, height in sizes:
            self.assertAlmostEqual(width, 550*scale, delta=1)
            self.assertAlmostEqual(height, 778*scale, delta=1)
        self.assertEqual(scroll_ranges[:6], [(0, 0)]*6)
        self.assertGreater(scroll_ranges[6], 0)
        self.assertEqual(scroll_ranges[7], 0)
        self.assertEqual(w.column_points, [(0, 0)])

    def test_paging(self):
        w = self.w
        long = self.root / "長篇.txt"
        long.write_text("".join(f"# 第{i}篇\n溪上晚舟明。\n" for i in range(27)), encoding="utf8")
        short = self.root / "短篇.txt"
        short.write_text("山雨初晴。", encoding="utf8")
        w.add([long, short])
        self.wait(lambda: not w.task and w.info)
        w.tabs[w.info.labels.index("目录")].click()
        prev, number, following = w.pagers[0]
        self.assertFalse(prev.isEnabled())
        self.assertEqual(number.text(), "1 / …")
        original = w.images[w.tab]
        following.click()
        self.wait(lambda: not w.turning)
        self.assertNotEqual(w.images[w.tab], original)
        self.assertEqual(number.text(), "2 / …")
        zoom = []

        def advance():
            image = w.zoom_view.pixmap().cacheKey()
            w.pagers[1][2].click()
            self.wait(lambda: not w.turning)
            zoom.extend([w.pagers[1][1].text(), w.pagers[1][2].isEnabled(),
                         image != w.zoom_view.pixmap().cacheKey()])
            w.zoom_view.window().accept()

        QTimer.singleShot(30, advance)
        w.zoom.click()
        self.assertEqual(zoom, ["3 / 3", False, True])
        self.assertEqual(number.text(), "3 / 3")
        prev.click()
        self.wait(lambda: not w.turning)
        w.tabs[1].click()
        body = w.ranges[1][0]
        following.click()
        self.wait(lambda: not w.turning)
        self.assertEqual(w.ranges[1][0], body + 1)
        w.tabs[2].click()
        self.assertEqual(number.text(), "2 / 3")
        prev.click()
        w.queue.setCurrentRow(1)
        self.wait(lambda: w.info and not w.turning)
        self.assertFalse(number.isVisible())
        for tab in (1, 2):
            w.tabs[tab].click()
            self.assertEqual(number.text(), "1 / 1")
            self.assertFalse(prev.isEnabled() or following.isEnabled())
        w.queue.setCurrentRow(0)
        self.wait(lambda: w.info)
        w.tabs[2].click()
        following.click()
        w.switches["cover"].click()
        self.wait(lambda: w.info and not w.turning)
        self.assertNotIn("封面", w.info.labels)
        w.tabs[1].click()
        self.assertEqual(number.text(), "1 / …")

    def test_keep_position(self):
        w = self.w
        self.src.write_text("".join(f"# 第{i}篇\n" + "明月出天山，蒼茫雲海間。" * 30 + "\n" for i in range(48)), encoding="utf8")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        first = w.progress
        self.assertFalse(first.index_done or first.body_done)
        w.tabs[2].click()
        for _ in range(first.index):
            w.turn(1)
            self.wait(lambda: not w.turning)
        self.assertEqual(first.body, w.progress.body)
        w.fonts.setCurrentIndex(w.fonts.findData("ming"))
        self.wait(lambda: not w.turning)
        self.assertEqual(w.tab, 2)
        w.tabs[1].click()
        for _ in range(first.body):
            w.turn(1)
            self.wait(lambda: not w.turning)
        self.assertGreater(w.progress.body, first.body)
        before = w.ranges.copy()
        image, cover, plan = w.images[1], w.images[0], w.worker.prepared[1]
        zoom = []

        def change():
            combo = w.zoom_view.window().findChild(QComboBox)
            for key in ("wenkai", "kai", "sung", "iansui", "huninn", "hei", "serif"):
                combo.setCurrentIndex(combo.findData(key))
            self.wait(lambda: not w.turning)
            zoom.append(w.zoom_view.isVisible() and not w.zoom_view.pixmap().isNull())
            w.zoom_view.window().accept()

        QTimer.singleShot(30, change)
        w.zoom.click()
        self.assertEqual(zoom, [True])
        self.assertIs(plan, w.worker.prepared[1])
        self.assertEqual(w.opt.face, "serif")
        self.assertEqual(w.fonts.currentData(), "serif")
        self.assertEqual(w.fonts.currentText(), FACES["serif"][0])
        self.assertEqual(w.ranges, before)
        self.assertEqual(w.tab, 1)
        self.assertNotEqual(image, w.images[1])
        self.assertIs(cover, w.images[0])
        w.generate.click()
        self.wait(lambda: not w.task)
        with pikepdf.open(w.selected.output.path) as doc:
            self.assertGreater(len(doc.pages), first.body + first.index + 1)
            self.assertIn("/InkSerifTC", doc.pages[-1].Resources.Font)

    def test_stream_matches_full(self):
        for lines in [[("明月出天山。" * 4500, 0)], [(f"第{i}篇", 1 if i % 16 == 0 else 2) for i in range(64)]]:
            book = Book("試排", lines=lines)
            plan = Layout(book, True, lambda: None, preview=True)
            full = Layout(book, True, lambda: None)
            self.assertFalse(plan.body_done and plan.index_done)
            while not plan.index_done:
                plan.extend(True, plan.ready_index)
            while not plan.body_done:
                plan.extend(False, plan.ready_body)
            self.assertEqual([p.cols for p in plan.content], [p.cols for p in full.body_pages(lambda: None)])
            self.assertEqual([[c.runs for c in plan.index_leaf(i).cols] for i in range(len(plan.index))],
                             [[c.runs for c in p.cols] for p in full.index])

    def test_numbered_works(self):
        book = Book("試集")
        for i in range(1, 71):
            book.add(f"第{i}卷\n卷{i}_1【山中】\n晴雲入遠山。\n卷{i}-2 【溪畔】\n溪上晚舟明。")
        book.add("卷七十一\n卷71_1【長歌】\n" + "萬里風雲。\n" * 28)
        full = Layout(book, True, lambda: None)
        self.assertGreater(len(full.content), 71)
        self.assertFalse(any(page.cols for page in full.content))
        self.assertEqual([(e.level, e.page) for e in full.menu[:6]],
                         [(1, 0), (2, 0), (2, 0), (1, 1), (2, 1), (2, 1)])
        plan = Layout(book, True, lambda: None, preview=True)
        self.assertFalse(plan.body_done)
        while not plan.body_done:
            plan.extend(False, plan.ready_body)
        pages = list(full.body_pages(lambda: None))
        self.assertEqual([p.cols for p in pages], [p.cols for p in plan.content])
        self.assertEqual(sum(r.text.count("萬里風雲") for p in pages for c in p.cols for r in c.runs), 28)
        self.src.write_text("\n".join(s for s, _ in book.lines), encoding="utf8")
        dest = export(self.src, self.out, Options())
        with pikepdf.open(dest.path) as doc, doc.open_outline() as outline:
            self.assertEqual(len(outline.root), 73)
            self.assertEqual([x.title for x in outline.root[3].children], ["卷2_1【山中】", "卷2-2 【溪畔】"])
            self.assertEqual(outline.root[-1].destination[0].objgen, doc.pages[71 + len(full.index)].objgen)

    def test_running_verse_boundaries(self):
        line = "風起山雲動，石間泉水清。"
        tail = "日斜林下靜，溪上晚舟明。"
        def columns(source, smart=True):
            book = Book("試集")
            book.add(source)
            plan = Layout(book, smart, lambda: None)
            return ["".join(r.text for r in c.runs) for p in plan.body_pages(lambda: None) for c in p.cols]

        poem = f"{line}\n{tail}"
        title = "卷2_1【山行】"
        source = f"第二卷\n{title}\n林小山\n題序：暮春。\n{poem}\n雨【原作雪】霽。\n卷2_2【溪畔】\n{poem}"
        self.assertEqual(columns(source), ["第二卷", title+"林小山", "題序：暮春。", line + tail,
                                           "雨【原作雪】霽。", "卷2_2【溪畔】", line + tail])
        self.assertNotIn(line + tail, columns(source, False))
        for prefix in [title, "第二卷\n## 山行", "# 詞\n## 山行", "# 文\n## 山行"]:
            self.assertNotIn(line + tail, columns(prefix + "\n" + poem))
        self.assertEqual(columns(f"第二卷\n{title}\n山中有水。\n石上有雲。")[-2:], ["山中有水。", "石上有雲。"])

    def test_vermilion_preview_and_export(self):
        w = self.w
        self.src.write_text("".join(f"# 第{i}章\n“山、川【異文，水也。】，皆美。”\n" for i in range(90)), encoding="utf8")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        self.assertTrue(w.punctuation[0].isChecked())
        w.tabs[2].click()
        w.turn(1)
        self.wait(lambda: not w.turning)
        w.tabs[1].click()
        for _ in range(w.progress.body):
            w.turn(1)
            self.wait(lambda: not w.turning)
        old = w.images[1]
        positions = [r[0] for r in w.ranges.values()]
        w.punctuation[1].click()
        w.punctuation[0].click()
        w.punctuation[1].click()
        self.wait(lambda: w.info and not w.turning)
        self.assertTrue(self.settings.value("vermilion", type=bool))
        self.assertEqual(w.tab, 1)
        self.assertEqual([r[0] for r in w.ranges.values()], positions)
        self.assertFalse(w.progress.body_done)
        self.assertNotEqual(old, w.images[1])
        w.generate.click()
        self.wait(lambda: not w.task)
        with pikepdf.open(w.selected.output.path) as doc:
            self.assertIn("/InkWood", doc.pages[-1].Resources.Font)
        w.punctuation[0].click()
        self.wait(lambda: w.info and not w.turning)
        self.assertEqual(old, w.images[1])
        self.assertIsNone(w.selected.output)

    def test_vermilion_breaks(self):
        book = Book("夜讀")
        text = "“松間山月明，石上清泉響。”客曰：“善哉！”"
        book.add("# 詩\n## 夜讀\n" + text + "\n# 文\n## 小記\n")
        for i in range(1, 26):
            book.add("“" + "山" * i + "【異文，或作川。】。”“雲、雨。”")
        plan = Layout(book, True, lambda: None, vermilion=True)
        cols = [c for p in plan.body_pages(lambda: None) for c in p.cols]
        self.assertIn(text, "".join(r.text for c in cols for r in c.runs))
        for c in cols:
            visible = "".join(r.text for r in c.runs if not r.invisible)
            self.assertFalse(visible.startswith(("。", "、", "，", "”")))
        self.assertTrue(all(r.end <= 713 for c in cols for r in c.runs))
        self.assertEqual(sum(len({r.offset for r in c.runs if r.offset and not r.invisible}) for c in cols), 50)

    def test_wood_titles_and_navigation(self):
        book = Book("試集")
        book.add("第五卷\n卷5_52【山中】\n林小山\n客曰：「《山中》有何樂？」\n"
                 "卷５＿５３ 【夜讀】林小山\n原文12_34【不改】。\n"
                 "卷九百\n卷900_18【江上，\n望月】\n清風明月。\n# 雜篇\n卷1_1【照錄】\n山雨。")
        for i in range(72):
            book.add(f"第{i+1}卷\n卷{i+1}_1【登樓】\n作者\n" + "山風……夜雨——清。" * 220)
        full = Layout(book, True, lambda: None, vermilion=True)
        preview = Layout(book, True, lambda: None, preview=True, vermilion=True)
        self.assertFalse(preview.body_done)
        self.assertEqual([e.title for e in full.menu[:7]], [
            "第五卷", "卷五·五十二　山中", "卷五·五十三　夜讀　林小山", "卷九百",
            "卷九百·十八　江上，望月", "雜篇", "卷1_1【照錄】"])
        while not preview.body_done:
            preview.extend(False, preview.ready_body)
        pages = list(full.body_pages(lambda: None))
        self.assertEqual([p.cols for p in pages], [p.cols for p in preview.content])
        visible = "".join(r.text for c in pages[0].cols for r in c.runs if not r.invisible)
        self.assertIn("山中林小山", visible)
        self.assertNotIn("卷5_52", visible)
        self.assertIn("原文12_34不改", visible)
        self.assertIn("原文12_34【不改】", "".join(r.text for c in pages[0].cols for r in c.runs))
        self.assertTrue(all(r.end <= 713.01 for page in pages for c in page.cols for r in c.runs))

    def test_wood_quotes_do_not_change_line_breaks(self):
        plain = """客曰：山、水，雲。讀《莊子》【甲，一作乙。】。甲乙丙丁。He's與John’s。"""
        quoted = """客曰：「『山』、水」，“雲”。讀《莊子》【‘甲’，一作“乙”。】。甲"乙"丙'丁'。He's與John’s。"""
        rows = prose(quoted * 12, wood=True)
        expected = prose(plain * 12, wood=True)
        self.assertEqual("".join(r.text for row in rows for r in row.runs), quoted * 12)
        self.assertEqual(len(rows), len(expected))
        for row, ref in zip(rows, expected):
            visible = [r for r in row.runs if not r.invisible]
            self.assertEqual("".join(r.text for r in visible), "".join(r.text for r in ref.runs if not r.invisible))
            self.assertNotIn(visible[0].text[0], "，。！？、")
            self.assertAlmostEqual(visible[-1].end, [r for r in ref.runs if not r.invisible][-1].end)
            self.assertTrue(all(r.end == r.y for r in row.runs if r.invisible))
            self.assertTrue(all(r.end <= 713.01 for r in row.runs))

    def test_wood_gloss_punctuation(self):
        for pair in ("（）", "()", "【】", "〔〕"):
            s = "柳下"+pair[0]+"此即舊時渡口"+pair[1]+"。忽有聲。"
            runs = prose(s, wood=True)[0].runs
            self.assertEqual("".join(r.text for r in runs), s)
            self.assertEqual("".join(r.text for r in runs if r.invisible), pair)
            right, left = [r for r in runs if r.offset and not r.invisible]
            self.assertEqual((right.text, left.text), ("此即舊", "時渡口"))
            self.assertEqual(right.y, left.y)
            self.assertAlmostEqual(runs[-1].y, max(right.end, left.end) + 2)
            self.assertFalse(any(r.invisible for r in prose(s)[0].runs))
        s = "客曰：「亭（舊名（聽雨），今題望雲）臨水」。"
        runs = [r for col in prose(s, wood=True) for r in col.runs]
        self.assertEqual("".join(r.text for r in runs if not r.invisible), "客曰：亭舊名聽雨今題望雲臨水。")
        self.assertEqual("".join(r.text for r in runs), s)

    def test_gloss_waves_span_both_lines_and_long_notes(self):
        for title in ("溪山、晚記", "山"*61+"，溪"*9):
            s = f"雨【《{title}》】，雲。"
            runs = [r for col in prose(s, wood=True) for r in col.runs]
            self.assertEqual("".join(r.text for r in runs), s)
            letters = "".join(c for c in title if c.isalpha())
            self.assertEqual("".join(r.text for r in runs if r.wave), letters)
            self.assertEqual({r.offset for r in runs if r.wave}, {8.1,-8.1})
            self.assertAlmostEqual(runs[-1].y, max(r.end for r in runs if r.wave)+2)
            self.assertFalse(any(r.wave for col in prose(s) for r in col.runs))
        rows = prose("山【……】水。", wood=True)
        self.assertEqual(rows[0].runs[0].end, rows[0].runs[-1].y)

    def test_gloss_stops_and_subtitle(self):
        title = "溪亭校記【舊題，別本作「水亭」。】"
        line = "溪畔有亭【《水經》云:「亭在橋西,柳、竹相映;舟來乎?可泊也!」】，夕照滿江。"
        self.src.write_text(f"# {title}\n{line}\n", encoding="utf8")
        book = load(self.src, lambda: None, True)
        full = Layout(book, True, lambda: None, vermilion=True)
        preview = Layout(book, True, lambda: None, preview=True, vermilion=True)
        page = next(iter(full.body_pages(lambda: None)))
        self.assertEqual(preview.content[0].cols, page.cols)
        for leaf in (page, full.index[0], preview.index_leaf(0)):
            tag = next(col for col in leaf.cols if any("舊題" in r.text for r in col.runs))
            self.assertIn(title, "".join(r.text for r in tag.runs))
            self.assertEqual("".join(r.text for r in tag.runs if r.wood and not r.invisible), "舊題，別本作水亭。")
            self.assertEqual("".join(r.text for r in tag.runs if r.invisible), "【「」】")
            self.assertTrue(all(r.end == r.y for r in tag.runs if r.invisible))
        for n in range(12,24):
            rows = prose("水"*n + "〔舊題﹐柳､竹﹔皆通｡〕，晚晴。", wood=True)
            runs = [r for row in rows for r in row.runs]
            self.assertEqual("".join(r.text for r in runs if r.invisible), "〔﹐､﹔｡〕")
            small = [r for r in runs if r.size == 14 and not r.invisible]
            self.assertEqual("".join(r.text for r in small), "舊題柳竹皆通")
            self.assertEqual(len({r.offset for r in small}), 2)
            plain = prose("水"*n + "〔舊題柳竹皆通〕，晚晴。", wood=True)
            self.assertEqual(len(rows),len(plain))
            self.assertAlmostEqual(rows[-1].runs[-1].y,plain[-1].runs[-1].y)
            self.assertTrue(all(r.end <= 713.01 for r in runs))
            self.assertFalse(any(row.runs[0].text.startswith("，") for row in rows))

    def test_brief_gloss(self):
        for wood in (False, True):
            for note, count in (("甲", 1), ("甲。", 1), ("江南", 2), ("一作潭", 2),
                                ("舊名聽雨", 2), ("舊名，望雲", 2), ("此即舊渡口", 2)):
                for n in range(14, 24):
                    s = "春"*n + "（" + note + "）。雨。"
                    cols = prose(s, wood=wood)
                    runs = [r for c in cols for r in c.runs]
                    self.assertEqual("".join(r.text for r in runs), s)
                    hidden = "（"+"".join(c for c in note if c in "，。")+"）" if wood else ""
                    self.assertEqual("".join(r.text for r in runs if r.invisible), hidden)
                    small = [r for r in runs if r.size == 14 and not r.invisible]
                    self.assertEqual(len({r.offset for r in small}), count)
                    self.assertTrue(all(any(ch.isalpha() for ch in r.text) for r in small))
                    self.assertEqual(sum({r.offset for r in small}), 0)
                    self.assertTrue(all(r.end <= 713.01 for r in runs))
                    self.assertFalse(any(c.runs[0].text.startswith("。") for c in cols))

    def test_rights_and_contents(self):
        w = self.w
        source = "# 版权页\n版权所有，侵权必究。\n\f# 目录\n第一卷\n第二卷\n第三卷\n第四卷\n"
        source += "".join(f"第{i}卷\n卷{i}_1【溪畔】\n林小山\n溪上晚舟明。\n" for i in "一二三四五六七八九十")
        source += "# 版权声明\n版权所有。\n这是正文中讨论版权的一段话。\n"
        self.src.write_text(source, encoding="utf8")
        raw = load(self.src, lambda: None, True)
        self.assertEqual(raw.skipped, 1)
        self.assertIn(("版权页", 1), raw.lines)
        kept = prepare_book(raw, False, lambda: None, True)
        self.assertEqual(kept.lines[0], ("第一卷", 1))
        self.assertIn(("版权声明", 1), kept.lines)
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        w.tabs[1].click()
        w.switches["omit_copyright"].click()
        self.wait(lambda: not w.turning)
        self.assertEqual(w.base.prepared[1].content[0].origin, kept.origins[0])
        w.tabs[2].click()
        w.turn(1)
        self.wait(lambda: not w.turning)

        def click(view, y):
            size = view.pixmap().deviceIndependentSize()
            pos = QPoint(round((view.width()-size.width())/2 + size.width()*175/550),
                         round((view.height()-size.height())/2 + size.height()*y/778))
            QTest.mouseClick(view, Qt.MouseButton.LeftButton, pos=pos)
            self.wait(lambda: not w.turning)

        click(w.proof, 165)
        self.assertEqual((w.tab, w.ranges[1][0], w.ranges[2][0]), (1, 9, 1))
        w.tabs[2].click()
        def zoom():
            click(w.zoom_view, 620)
            w.zoom_view.window().accept()
        QTimer.singleShot(20, zoom)
        w.zoom.click()
        self.assertEqual((w.tab, w.ranges[1][0], w.ranges[2][0]), (1, 9, 1))
        self.assertEqual(self.src.read_text(encoding="utf8"), source)

    def test_epub_front_matter_toggle(self):
        src = self.root / "选集.epub"
        pages = {
            "a": ("版权页", "<p>图书在版编目（CIP）数据</p><p>ISBN 978-7-1234-5678-9</p>"
                  "<p>中国版本图书馆CIP数据核字（2020）第123456号</p><p>印　次　第二次</p><p>定　价　15元</p>"),
            "b": ("目錄", '<ul><li><a href="c.html#p">前言</a></li><li><a href="d.html#q">溪上</a></li></ul>'),
            "c": ("序", '<h1 id="p">前言</h1><p>初至江南。</p>'),
            "d": ("文", '<h1 id="q">溪上</h1><p>烟雨空蒙。</p>'),
        }
        with ZipFile(src, "w") as z:
            z.writestr("META-INF/container.xml", '<container><rootfile full-path="book.opf"/></container>')
            manifest = "".join(f'<item id="{k}" href="{k}.html"/>' for k in pages)
            spine = "".join(f'<itemref idref="{k}"/>' for k in pages)
            z.writestr("book.opf", f"<package><manifest>{manifest}</manifest><spine>{spine}</spine></package>")
            for key, (title, body) in pages.items():
                z.writestr(f"{key}.html", f"<html><head><title>{title}</title></head><body>{body}</body></html>")
        w = self.w
        w.add([src])
        self.wait(lambda: not w.task and w.info)
        raw = w.base.raw
        self.assertEqual(raw.skipped, 1)
        self.assertEqual([s for s, _ in raw.lines].count("前言"), 1)
        w.tabs[1].click()
        for omit in (True, False):
            w.switches["omit_copyright"].click()
            self.wait(lambda: not w.turning)
            self.assertIs(w.base.raw, raw)
            self.assertEqual(w.base.prepared[0].lines[0][0], "前言" if omit else "图书在版编目（CIP）数据")
            self.assertEqual([s for s, rank in w.base.prepared[0].lines if rank], ["前言", "溪上"])

    def test_local_copyright_status(self):
        w = self.w
        self.src.write_text("# 版权页\n版权所有，侵权必究。\n\f# 前言\n" + "溪上晚舟明。\n" * 2100, encoding="utf8")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        w.tabs[1].click()
        w.switches["omit_copyright"].click()
        self.wait(lambda: not w.turning)
        self.assertIsNotNone(w.anchor)
        self.assertIn("已跳过 1", w.summary.text())
        self.assertIn(w.base.raw.copyright_notice, w.preview_warnings(w.info))
        w.turn(1)
        self.wait(lambda: not w.turning)
        self.assertIn("目录 1 项", w.summary.text())
        w.switches["omit_copyright"].click()
        self.wait(lambda: not w.turning)
        self.assertIn("已保留版权页", w.summary.text())
        self.assertNotIn(w.base.raw.copyright_notice, w.preview_warnings(w.info))

    def test_style_preferences(self):
        self.assertFalse(self.w.opt.vermilion or self.w.opt.half_rail)
        for old in ("vermilion", "wood"):
            self.close()
            self.settings.clear()
            self.settings.setValue(old, True)
            self.w = Window(settings=self.settings)
            self.wait(lambda: self.w.info)
            self.assertTrue(self.w.opt.vermilion)
            self.assertFalse(self.w.opt.half_rail or self.settings.contains("wood"))
        self.w.rails[1].click()
        self.wait(lambda: self.w.info and not self.w.turning)
        self.assertTrue(self.w.opt.vermilion and self.w.opt.half_rail)
        self.w.punctuation[0].click()
        self.wait(lambda: self.w.info and not self.w.turning)
        self.close()
        self.w = Window(settings=self.settings)
        self.wait(lambda: self.w.info)
        self.assertFalse(self.w.opt.vermilion)
        self.assertTrue(self.w.opt.half_rail)

    def test_compact_controls(self):
        w = self.w
        w.resize(930, 625)
        self.app.processEvents()
        omit = w.switches["omit_copyright"]
        self.assertIsInstance(omit, Switch)
        self.assertEqual(omit.size(), w.switches["smart"].size())
        self.assertFalse(omit.isChecked())
        self.assertEqual(omit.x(), w.switches["smart"].x())
        self.assertEqual(w.switches["traditional"].x(), w.switches["cover"].x())
        for item in [w.fonts, *w.punctuation, *w.rails, *w.switches.values(), w.generate, w.change]:
            self.assertTrue(item.isVisible() and item.parentWidget().rect().contains(item.geometry()))
        self.assertEqual(w.fonts.count(), len(FACES))
        w.fonts.setCurrentIndex(w.fonts.findData("genryu"))
        self.wait(lambda: not w.turning)
        omit.click()
        self.wait(lambda: not w.turning)
        for visible in (False, True):
            w.switches["cover"].click()
            self.wait(lambda: not w.turning)
            self.assertEqual(w.palette_box.isVisible(), visible)
            self.assertTrue(w.opt.omit_copyright)
        self.close()
        self.w = Window(settings=self.settings)
        self.wait(lambda: self.w.info)
        self.assertTrue(self.w.switches["omit_copyright"].isChecked())
        self.assertEqual(self.w.fonts.currentText(), FACES["genryu"][0])

    def test_wood_switch(self):
        w = self.w
        self.src.write_text("# 溪上問答\n客曰：「橋西有亭【舊名聽雨，今題望雲】臨水而立。」\n舟繫柳下（此即舊時渡口）。", encoding="utf8")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        w.tabs[1].click()
        w.punctuation[1].click()
        self.wait(lambda: w.info and not w.turning)
        self.assertTrue(self.settings.value("vermilion", type=bool))
        self.assertFalse(w.opt.half_rail)
        self.assertEqual(w.tab, 1)
        preview = w.images[1]
        w.generate.click()
        self.wait(lambda: not w.task)
        with pdfium.PdfDocument(w.selected.output.path) as doc:
            self.assertEqual(preview, raster(doc, 2))
        with pikepdf.open(w.selected.output.path) as doc:
            self.assertIn("/InkWood", doc.pages[-1].Resources.Font)
        def change():
            selectors = {c.accessibleName(): c for c in w.zoom_view.window().findChildren(QComboBox)}
            try:
                selectors["版心样式"].setCurrentIndex(1)
                selectors["标点样式"].setCurrentIndex(0)
                self.wait(lambda: w.info and not w.turning)
            finally:
                w.zoom_view.window().accept()

        QTimer.singleShot(30, change)
        w.zoom.click()
        self.assertTrue(w.rails[1].isChecked() and w.punctuation[0].isChecked())
        self.assertTrue(w.opt.half_rail)
        self.assertEqual(w.opt.punctuation, 0)

    def test_folded_rail_lazy_paging(self):
        w = self.w
        self.src.write_text("".join(f"第{i}卷\n山風明月，溪上輕舟。\n" for i in range(1, 81)),encoding="utf8")
        w.add([self.src])
        self.wait(lambda: not w.task and w.info)
        w.tabs[1].click()
        w.rails[1].click()
        self.wait(lambda: w.info and not w.turning)
        self.assertFalse(w.progress.body_done or w.progress.index_done)
        images = {0: w.images[1]}
        for _ in range(w.progress.body + 1):
            w.turn(1)
            self.wait(lambda: not w.turning)
        images[w.ranges[1][0]] = w.images[1]
        self.assertFalse(w.progress.index_done)
        w.tabs[2].click()
        w.turn(1)
        self.wait(lambda: not w.turning)
        w.tabs[1].click()
        w.turn(-1)
        self.wait(lambda: not w.turning)
        images[w.ranges[1][0]] = w.images[1]
        w.generate.click()
        self.wait(lambda: not w.task)
        with pdfium.PdfDocument(w.selected.output.path) as doc:
            self.assertEqual(len(doc),89)
            for i, image in images.items():
                self.assertEqual(image,raster(doc,9+i))

    def test_folded_rail_overview_and_wrapping(self):
        book = Book("詩集")
        for v in range(1, 5):
            book.add(f"第{v}卷\n")
            for i in range(1, 31):
                book.add(f"卷{v}_{i}【{'山水' * (i%18+1)}】\n" + "山風入遠林，溪上月初明。\n"*4)
        full = Layout(book, True, lambda: None, vermilion=True, half_rail=True)
        preview = Layout(book, True, lambda: None, preview=True, vermilion=True, half_rail=True)
        self.assertFalse(preview.index_done)
        self.assertEqual(preview.index_span, (len(full.index),full.index[-1].section))
        self.assertEqual(preview.folded_rail(len(preview.index)),full.folded_rail(len(full.index)))
        for i in range(1,len(full.index)+len(full.content),2):
            self.assertEqual(full.folded_rail(i)[1:],full.folded_rail(i-1)[1:])

    def test_volume_work_opening(self):
        line = "風起山雲動，石間泉水清。"
        for fill, length, name, expected in [(7, 8, "溪畔", 0), (8, 8, "溪畔", 1),
                                              (7, 4, "溪畔", 1), (7, 10, "溪畔" * 20, 1)]:
            with self.subTest(fill=fill, length=length, name=name):
                book = Book("試集")
                prefix = "第二卷\n卷2_1【山中】\n林小山\n" + "晴雲入遠山。\n" * fill
                book.add(prefix + f"卷2_2【{name}】\n石山\n" + (line + "\n") * length + "第三卷\n")
                full = Layout(book, True, lambda: None)
                preview = Layout(book, True, lambda: None, preview=True)
                self.assertEqual([p.cols for p in full.content], [p.cols for p in preview.content])
                self.assertEqual([e.page for e in full.menu], [0, 0, expected, 2])
                page = "".join(r.text for c in full.content[expected].cols for r in c.runs)
                self.assertIn(f"卷2_2【{name}】石山" + line * (length if expected else 1), page)
                self.assertEqual(len(full.content[0].cols), 2 + fill if expected else 11)
                self.assertEqual(Layout(book, False, lambda: None).menu[2].page, 1)

    def test_running_verse_preview(self):
        book = Book("試集")
        line = "風起山雲動，石間泉水清。"
        book.add("第二卷\n卷2_1【長歌】\n林小山\n" + (line + "\n") * 350)
        preview = Layout(book, True, lambda: None, preview=True)
        self.assertFalse(preview.body_done)
        while not preview.body_done:
            preview.extend(False, preview.ready_body)
        full = Layout(book, True, lambda: None)
        self.assertEqual([p.cols for p in preview.content], [p.cols for p in full.body_pages(lambda: None)])
        verse = [c.runs[0] for p in preview.content for c in p.cols if c.layer == "詩作"]
        self.assertEqual("".join(r.text for r in verse), line * 350)
        self.assertTrue(all(r.text[0] not in "，。" and 680 < r.end <= 713 for r in verse[:-1]))

    def test_drop_change_export(self):
        w = self.w
        mime = QMimeData()
        mime.setUrls([QUrl.fromLocalFile(str(p)) for p in (self.root, self.src)])
        for kind in (QDragEnterEvent, QDropEvent):
            event = kind(
                QPoint(30, 30),
                Qt.DropAction.CopyAction,
                mime,
                Qt.MouseButton.LeftButton,
                Qt.KeyboardModifier.NoModifier,
            )
            self.app.sendEvent(w, event)
            self.assertTrue(event.isAccepted())
        self.wait(lambda: not w.task and w.info and w.selected)
        self.assertEqual(len(w.jobs), 1)
        w.switches["traditional"].click()
        self.wait(lambda: w.info)
        self.assertEqual(w.info.pairs, 2)
        samples = set()
        for face, (_, name) in FACES.items():
            w.tabs[1].click()
            w.fonts.setCurrentIndex(w.fonts.findData(face))
            self.wait(lambda: not w.turning)
            self.assertTrue(w.tabs[1].isChecked())
            samples.add(bytes(w.images[1].constBits()))
            w.swatches["#276555"].click()
            self.assertEqual(w.proof.image.toImage().pixelColor(800, 800).name(), "#276555")
            w.generate.click()
            self.wait(lambda: not w.task)
            self.assertTrue(w.selected.output, w.selected.error)
            dest = w.selected.output.path
            with pikepdf.open(dest) as pdf:
                self.assertIn("/" + name, pdf.pages[2].Resources.Font)
                self.assertEqual(sum(len(p.Annots) - 2 for p in list(pdf.pages)[2:]), 4)
            with pdfium.PdfDocument(dest) as pdf:
                self.assertIn("明月幾時有", pdf[2].get_textpage().get_text_bounded())
                self.assertEqual(pdf[0].render().to_pil().getpixel((300, 300)), (39, 101, 85))
            if face in ("sung", "iansui", "huninn", "hei"):
                self.assertTrue(any("补排" in msg and "𠀀" in msg for msg in w.selected.output.warnings))
        self.assertEqual(len(samples), len(FACES))
        self.assertEqual(len(list(self.out.glob("*.pdf"))), len(FACES))
        self.assertEqual(self.settings.value("face"), "hei")
        self.assertEqual(self.settings.value("color"), "#276555")
        bare = export(dest, self.out, Options(cover=False))
        covered = export(bare.path, self.out, Options(color="#427E73"))
        with pdfium.PdfDocument(dest) as a, pdfium.PdfDocument(covered.path) as b:
            self.assertEqual(len(a), len(b))
            self.assertEqual(
                [(n.get_title(), n.get_dest().get_index()) for n in a.get_toc()],
                [(n.get_title(), n.get_dest().get_index()) for n in b.get_toc()],
            )
            for i in range(1, len(a)):
                self.assertEqual(
                    a[i].get_textpage().get_text_bounded(), b[i].get_textpage().get_text_bounded()
                )
        w.clear.click()
        self.assertFalse(w.jobs)
        self.assertTrue(dest.is_file())
        w.add([dest])
        self.wait(lambda: not w.task and w.info and w.info.existing)
        self.assertFalse(w.switches["omit_copyright"].isEnabled())
        self.assertFalse(w.fonts.isEnabled())
        self.assertTrue(w.switches["cover"].isEnabled())
        self.close()
        self.w = Window(settings=self.settings)
        self.wait(lambda: self.w.info)
        self.assertEqual(self.w.fonts.currentText(), "昭源黑體")

    def test_stop_retry_and_errors(self):
        invalid = self.root / "损坏.epub"
        invalid.write_bytes(b"bad zip")
        w = self.w
        w.add([self.src, invalid])
        self.wait(lambda: not w.task and w.info)
        w.generate.click()
        w.generate.click()
        self.wait(lambda: not w.task)
        self.assertFalse(list(self.out.iterdir()))
        w.generate.click()
        self.wait(lambda: not w.task)
        self.assertIn("损坏", w.jobs[1].error)
        self.assertTrue(w.jobs[0].output)
        w.generate.click()
        self.wait(lambda: not w.task)
        self.assertEqual(len(list(self.out.iterdir())), 1)


if __name__ == "__main__":
    unittest.main()
