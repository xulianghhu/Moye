"""Offline browser checks. Build the release bridge and use the Playwright setup in docs/testing.md."""

import os
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "tests"))
from moye_abi import Bridge


class ReaderTests(unittest.TestCase):
    def test_text_pages(self):
        self.check_book(False)

    def test_preserved_pages(self):
        self.check_book(True)

    def check_book(self, preserved):
        bridge = Bridge()
        draft = {"title": "山窗", "blocks": [{"text": "雨歇過溪橋，山窗聞細泉。" * 100}]}
        with TemporaryDirectory() as tmp, sync_playwright() as driver:
            path = Path(tmp) / "山窗.html"
            source = path.with_suffix(".pdf") if preserved else path
            with bridge.session(document=draft, options={"half_rail": True}) as opened:
                result = bridge.export(opened["session"], source, book={})
                self.assertGreaterEqual(result["pages"], 5)
            if preserved:
                with bridge.session("open_file", path=str(source), allow_edition=True) as edition:
                    if not edition["edition"]["can_render"]:
                        self.skipTest("Original-page renderer unavailable")
                    bridge.export(edition["session"], path, book={})
            channel = os.environ.get("MOYE_BROWSER_CHANNEL")
            with closing(driver.chromium.launch(channel=channel)) as browser:
                page = browser.new_page(offline=True, has_touch=True, reduced_motion="no-preference")
                page.set_default_timeout(5000)
                page.goto(path.as_uri())
                self.check_gestures(page)

    def check_gestures(self, page):
        def visible():
            return page.locator("#stage .leaf").evaluate_all("nodes => nodes.map(n => n.id)")

        def settled(*pages):
            page.locator(f"#book > #p{pages[0]}:first-child:nth-last-child({len(pages)})").wait_for()
            self.assertEqual(visible(), [f"p{i}" for i in pages])
            self.assertEqual(page.locator("#notice").text_content(), "")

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


if __name__ == "__main__":
    unittest.main()
