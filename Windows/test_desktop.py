"""Run on the desktop with Python 3.13, or with QT_QPA_PLATFORM=offscreen."""

import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic, sleep

import pikepdf
import pypdfium2 as pdfium
from desktop import Window
from books import Book
from layout import Layout
from printing import FACES, Options, export
from PySide6.QtCore import QMimeData, QPoint, QSettings, Qt, QTimer, QUrl
from PySide6.QtGui import QDragEnterEvent, QDropEvent, QIcon
from PySide6.QtWidgets import QApplication, QComboBox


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
        self.wait(lambda: w.info)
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
        w.faces["ming"].click()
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
            for key in ("wenkai", "kai", "serif"):
                combo.setCurrentIndex(combo.findData(key))
            self.wait(lambda: not w.turning)
            zoom.append(w.zoom_view.isVisible() and not w.zoom_view.pixmap().isNull())
            w.zoom_view.window().accept()

        QTimer.singleShot(30, change)
        w.zoom.click()
        self.assertEqual(zoom, [True])
        self.assertIs(plan, w.worker.prepared[1])
        self.assertEqual(w.opt.face, "serif")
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
            self.assertEqual([p.cols for p in plan.content], [p.cols for p in full.content])
            self.assertEqual([[c.runs for c in plan.index_leaf(i).cols] for i in range(len(plan.index))],
                             [[c.runs for c in p.cols] for p in full.index])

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
            w.faces[face].click()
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
        self.assertEqual(len(samples), 6)
        self.assertEqual(len(list(self.out.glob("*.pdf"))), 6)
        self.assertEqual(self.settings.value("face"), "serif")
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
