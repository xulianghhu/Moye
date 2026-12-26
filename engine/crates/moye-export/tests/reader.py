"""Offline browser checks. Build the release bridge and use the Playwright setup in docs/testing.md."""

import os
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "tests"))
from moye_abi import Bridge


class ReaderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bridge = Bridge()
        cls.driver = sync_playwright().start()
        cls.addClassCleanup(cls.driver.stop)
        cls.browser = cls.driver.chromium.launch(channel=os.environ.get("MOYE_BROWSER_CHANNEL"))
        cls.addClassCleanup(cls.browser.close)

    def setUp(self):
        self.page = self.browser.new_page(offline=True, has_touch=True, reduced_motion="no-preference")
        self.addCleanup(self.page.context.close)
        self.page.set_default_timeout(5000)
        self.errors = []
        self.page.on("pageerror", lambda e: self.errors.append(str(e)))

    def tearDown(self):
        self.assertEqual(self.errors, [])

    def open_book(self, draft, *, book=None, preserved=False, **options):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = Path(tmp.name) / "山窗.html"
        source = path.with_suffix(".pdf") if preserved else path
        with self.bridge.session(document=draft, options=options, chapter_flow=True) as opened:
            result = self.bridge.export(opened["session"], source, **({} if book is None else {"book": book}))
        if preserved:
            with self.bridge.session("open_file", path=str(source), allow_edition=True) as edition:
                if not edition["edition"]["can_render"]:
                    self.skipTest("Original-page renderer unavailable")
                self.bridge.export(edition["session"], path, book=book)
        self.page.goto(path.as_uri())
        self.total = result["pages"]
        self.assertEqual(self.page.locator("script[id^=leaf]").count(), self.total)

    def settled(self, *pages):
        page = self.page
        page.locator(f"#book > #p{pages[0]}:first-child:nth-last-child({len(pages)})").wait_for()
        leaves = page.locator("#stage .leaf").evaluate_all(
            "nodes => nodes.map(n => [n.id, n.getBoundingClientRect().x])")
        self.assertEqual([leaf[0] for leaf in leaves], [f"p{i}" for i in pages])
        if len(pages) == 2:
            self.assertGreater(leaves[0][1], leaves[1][1])
        self.assertEqual(page.locator(".turn").count(), 0)
        self.assertEqual(page.locator("#notice").text_content(), "")
        self.assertIn(int(page.locator("#seek").input_value()), pages)
        self.assertEqual(page.locator("#folio").text_content(),
                         f"{'–'.join(map(str, pages))} / {self.total}")
        self.assertEqual(page.locator("#previous").is_disabled(), pages[0] == 1)
        self.assertEqual(page.locator("#next").is_disabled(), pages[-1] == self.total)

    def test_first_last_and_short_books(self):
        page = self.page
        page.emulate_media(reduced_motion="reduce")
        # One column per page; even the one-line index occupies two pages.
        for cover, spreads in [
            (None, [(1,)]),
            (None, [(1,), (2,)]),
            (False, [(1,), (2, 3), (4,)]),
            (True, [(1,), (2,), (3, 4)]),
            (True, [(1,), (2,), (3, 4), (5,)]),
            (False, [(1,), (2, 3), (4, 5)]),
        ]:
            with self.subTest(cover=cover, spreads=spreads):
                body = spreads[-1][-1] - (0 if cover is None else 2 + int(cover))
                self.open_book({"blocks": [{"text": "松"}] * body}, columns=1,
                               book=None if cover is None else {"cover": cover})
                self.settled(*((1,) if cover or self.total == 1 else (1, 2)))
                page.get_by_role("button", name="线装", exact=True).click()
                self.settled(*spreads[0])
                for group in spreads[1:]:
                    page.keyboard.press("PageDown")
                    self.settled(*group)
                page.keyboard.press("ArrowLeft")
                self.settled(*spreads[-1])
                for group in reversed(spreads[:-1]):
                    page.keyboard.press("PageUp")
                    self.settled(*group)
                page.keyboard.press("ArrowRight")
                self.settled(1)

    def test_rebind_keeps_selected_page_and_note_anchor(self):
        page = self.page
        page.emulate_media(reduced_motion="reduce")
        draft = {"title": "溪亭聽雨讀書小記" * 8, "blocks": [
            {"kind": "heading", "level": 1, "text": "序"}, {"text": "事見後注[7]。"},
            *[{"text": "臨溪有亭。"} for _ in range(25)],
            {"kind": "heading", "level": 1, "text": "註釋"}, {"text": "[7]舊渡口。"},
        ]}
        self.open_book(draft, half_rail=True, book={})
        self.settled(1)
        page.click("#contents")
        page.click('#toc a[href="#p3-b0"]')
        self.settled(2, 3)
        page.click("#larger")
        page.focus("#thread")
        page.keyboard.press("Space")
        self.settled(3, 4)
        self.assertEqual(page.locator("#seek").input_value(), "3")
        self.assertEqual(page.locator("#scale").text_content(), "125%")
        self.assertEqual(page.locator("#p3-b0 text.target").count(), 1)
        page.click("#contents")
        self.assertEqual(page.locator('#toc [aria-current]').get_attribute("href"), "#p3-b0")
        page.keyboard.press("Escape")
        page.click("#scale")
        page.click('#p3 a[id*="-n"] rect')
        self.settled(5)
        page.click("#butterfly")
        self.settled(4, 5)
        self.assertEqual(page.locator('#p5 a.target[id*="-n"]').count(), 1)
        page.click("#p5 a.target rect")
        self.settled(2, 3)
        page.click("#thread")
        self.settled(3, 4)
        page.click("#spread")
        self.settled(3)
        self.assertTrue(page.is_disabled("#thread"))
        for width in [320, 820, 821, 1024]:
            page.set_viewport_size({"width": width, "height": 810})
            self.assertEqual(page.is_visible("#binding"), width > 820)
            self.assertTrue(page.evaluate("document.body.scrollWidth === innerWidth"))
            self.assertLessEqual(page.locator("#full").bounding_box()["x"] + 36, width)
            self.settled(3)
        page.click("#spread")
        self.settled(3, 4)
        self.assertEqual(page.locator("#thread").get_attribute("aria-pressed"), "true")
        self.assertEqual(page.locator('#p3 a.target[id*="-n"]').count(), 1)
        page.locator("#seek").evaluate("e => { e.value=4; e.dispatchEvent(new Event('change')); }")
        page.click("#butterfly")
        self.settled(4, 5)
        self.assertEqual(page.locator("#seek").input_value(), "4")
        self.assertEqual(page.locator(".target").count(), 0)

    def test_rebind_preserves_full_rail_and_fullscreen(self):
        page = self.page
        self.open_book({"blocks": [{"text": "竹"}] * 15}, columns=3, book={"cover": False})
        self.settled(1, 2)
        original = page.locator("#p2 svg").evaluate("svg => svg.outerHTML")
        page.locator("#seek").evaluate("e => { e.value=2; e.dispatchEvent(new Event('change')); }")
        if page.is_enabled("#full"):
            page.click("#full")
            page.wait_for_function("!!document.fullscreenElement")
        page.click("#thread")
        self.settled(2, 3)
        self.assertEqual(page.locator("#p2 svg").evaluate("svg => svg.outerHTML"), original)
        if page.is_enabled("#full"):
            page.keyboard.press("f")
            page.wait_for_function("!document.fullscreenElement")
            self.settled(2, 3)

    def test_switch_during_decode_and_turn(self):
        page = self.page
        self.open_book({"blocks": [{"text": "雨"}] * 6}, columns=1, half_rail=True)
        self.settled(1, 2)
        page.click("#thread")
        self.settled(1)
        page.keyboard.press("ArrowLeft")
        page.locator(".front #p1").wait_for()
        self.assertEqual(page.locator(".back #p2").count(), 1)
        page.click("#butterfly")
        self.settled(1, 2)
        self.assertEqual(page.locator("#seek").input_value(), "2")
        # Delay the new partner. A switch back must invalidate this decode
        # even though the currently mounted pair is already the right one.
        page.evaluate("""() => {
          const read = Response.prototype.text;
          Response.prototype.text = function() {
            Response.prototype.text = read;
            return new Promise(resolve => {
              window.release = async () => resolve(await read.call(this));
            });
          };
        }""")
        page.click("#thread")
        page.wait_for_function("!!window.release")
        page.click("#butterfly")
        page.evaluate("() => window.release()")
        self.assertEqual(page.locator("#butterfly").get_attribute("aria-pressed"), "true")
        self.settled(1, 2)
        page.click("#thread")
        self.settled(2, 3)
        page.keyboard.press("End")
        self.settled(6)
        page.keyboard.press("ArrowRight")
        page.locator(".front #p6").wait_for()
        self.assertEqual(page.locator(".back #p5").count(), 1)
        self.settled(4, 5)

    def test_only_one_folded_leaf_turns_its_actual_reverse(self):
        self.open_book({"blocks": [{"text": "首"}, {"text": "末"}]}, columns=1, half_rail=True)
        self.settled(1, 2)
        self.page.click("#thread")
        self.settled(1)
        for key, front, back in [("ArrowLeft", 1, 2), ("ArrowRight", 2, 1)]:
            self.page.keyboard.press(key)
            self.page.locator(f".front #p{front}").wait_for()
            self.assertEqual(self.page.locator(f".back #p{back}").count(), 1)
            self.settled(back)

    def test_text_pages(self):
        self.check_book(False)

    def test_preserved_pages(self):
        self.check_book(True)

    def check_book(self, preserved):
        draft = {"title": "山窗", "blocks": [{"text": "雨歇過溪橋，山窗聞細泉。" * 100}]}
        self.open_book(draft, half_rail=True, book={}, preserved=preserved)
        self.assertGreaterEqual(self.total, 6)
        self.check_gestures(self.page)

    def check_gestures(self, page):
        def visible():
            return page.locator("#stage .leaf").evaluate_all("nodes => nodes.map(n => n.id)")

        settled = self.settled
        settled(1)
        page.keyboard.press("ArrowLeft")
        settled(2, 3)
        left = page.locator("#p3").bounding_box()
        right = page.locator("#p2").bounding_box()
        self.assertAlmostEqual(left["x"] + left["width"], right["x"], delta=0.1)
        x, y = left["x"] + 10, left["y"] + left["height"] * 0.8
        for retract in (True, False):
            page.mouse.move(x, y)
            page.mouse.down()
            page.mouse.move(x + 120, y, steps=3)
            page.locator("#stage #p5").wait_for()
            self.assertCountEqual(visible(), ["p2", "p3", "p4", "p5"])
            self.assertEqual(page.locator("#seek").input_value(), "2")
            back = page.locator("#p4")
            start = back.bounding_box()["x"]
            page.mouse.move(x + left["width"], y, steps=4)
            self.assertGreater(back.bounding_box()["x"], start)
            self.assertAlmostEqual(page.locator("#p2").bounding_box()["x"], right["x"], delta=0.1)
            if retract:
                page.mouse.move(x + 25, y)
            page.mouse.up()
            if retract:
                settled(2, 3)
            else:
                settled(4, 5)

        page.keyboard.press("ArrowRight")
        settled(2, 3)
        third = page.locator("#p3 svg").evaluate("node => node.outerHTML")
        page.click("#thread")
        settled(3, 4)
        self.assertEqual(page.locator("#p3 svg").evaluate("node => node.outerHTML"), third)
        page.mouse.move(x, y)
        page.mouse.down()
        page.mouse.move(x + 120, y, steps=3)
        page.locator(".front #p4").wait_for()
        self.assertEqual(page.locator(".back #p5").count(), 1)
        page.mouse.move(x + 22, y)
        page.mouse.up()
        settled(3, 4)
        # The same free-edge area must still jump to the index on a click.
        page.mouse.click(x, y)
        settled(2)
        page.keyboard.press("ArrowLeft")
        settled(3, 4)
        page.set_viewport_size({"width": 390, "height": 844})
        settled(3)
        # Touch starts on an SVG child, which implicitly captures the pointer.
        touch = page.context.new_cdp_session(page)
        for pos in (280, 215, 142, 90):
            touch.send("Input.dispatchTouchEvent", {
                "type": "touchStart" if pos == 280 else "touchMove",
                "touchPoints": [{"id": 1, "x": pos, "y": 410}],
            })
        page.locator("#stage #p4").wait_for()
        self.assertCountEqual(visible(), ["p3", "p4"])
        touch.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
        settled(4)
        page.set_viewport_size({"width": 1280, "height": 720})
        settled(3, 4)
        self.assertEqual(page.locator("#seek").input_value(), "4")
        page.keyboard.press("ArrowLeft")
        settled(5, 6)
        page.keyboard.press("ArrowRight")
        settled(3, 4)


if __name__ == "__main__":
    unittest.main()
