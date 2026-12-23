"""Compare the live ABI with measurements from the 1.5.2 typesetter."""

import json
import unittest

from accept_typography import columns
from moye_abi import ROOT
from test_abi import LayoutCase

REFERENCE = json.loads((ROOT / "tests/fixtures/layout-1.5.2.json").read_text(encoding="utf-8"))


class LegacyComparison(LayoutCase):
    def test_heading_origin_and_size(self):
        for case in REFERENCE["headings"]:
            text, level = case["text"], case["level"]
            with self.subTest(level=level):
                blocks = [{"text": text, "kind": "heading", "level": level}]
                with self.bridge.session(document={"blocks": blocks}) as opened:
                    page, = self.checked_pages(opened["session"], blocks)
                first = page["glyphs"][0]
                self.assertEqual([first["x"], first["y"], first["font_size"]], case["first"])

    def test_prose_breaks_and_bottoms(self):
        for case in REFERENCE["prose"]:
            text = case["text"]
            with self.subTest(text=text):
                pages = self.render(text)
                self.assertEqual(list(columns(pages)), case["columns"])
                last = pages[-1]["glyphs"][-1]
                self.assertAlmostEqual(last["y"] + last["advance"], case["bottom"], delta=0.01)


if __name__ == "__main__":
    unittest.main()
