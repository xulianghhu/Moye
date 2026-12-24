"""Fine typography gates. Run explicitly; the basic engine does not pass these."""

from itertools import groupby
import unittest

from test_abi import LayoutCase


def columns(pages):
    for page in pages:
        for _, group in groupby(page["glyphs"], key=lambda g: g["column"]):
            yield "".join(g["text"] for g in group)


class TypographyTests(LayoutCase):
    def test_original_stop_advances(self):
        glyphs = self.render("山，川。水、雲")[0]["glyphs"]
        for i in (1, 3, 5):
            mark, following = glyphs[i:i + 2]
            with self.subTest(mark=mark["text"]):
                step = 29.5 * 1.035 * 320 / 1024
                self.assertAlmostEqual(mark["advance"], step, delta=0.001)
                self.assertAlmostEqual(following["y"] - mark["y"], step, delta=0.001)

    def test_kinsoku_across_columns_and_pages(self):
        for text in ("山" * 21 + "，水", "山" * 21 + "》水", "山" * 20 + "《春》"):
            for count in (1, 11):
                with self.subTest(text=text, columns=count):
                    lines = list(columns(self.render(text, columns=count)))
                    self.assertGreater(len(lines), 1)
                    for before, after in zip(lines, lines[1:]):
                        self.assertNotIn(after[0], "，》", lines)
                        self.assertNotEqual(before[-1], "《", lines)

    def test_balanced_glosses(self):
        for pair in ("【】", "（）", "()", "〔〕"):
            text = f"柳下{pair[0]}此即舊時渡口{pair[1]}。"
            for style in ("original", "vermilion"):
                with self.subTest(pair=pair, style=style):
                    glyphs = self.render(text, punctuation=style, smart=False)[0]["glyphs"]
                    hidden = "".join(g["text"] for g in glyphs if g["hidden"])
                    self.assertEqual(hidden, pair if style == "vermilion" else "")
                    main = glyphs[0]
                    note = [g for g in glyphs if g["text"] in "此即舊時渡口"]
                    right = [g for g in note if g["lane"] == "gloss_right"]
                    left = [g for g in note if g["lane"] == "gloss_left"]
                    self.assertEqual("".join(g["text"] for g in right), "此即舊")
                    self.assertEqual("".join(g["text"] for g in left), "時渡口")
                    for g in note:
                        self.assertEqual(g["column"], main["column"])
                        self.assertLess(g["font_size"], main["font_size"])
                    self.assertGreater(min(g["x"] for g in right), main["x"])
                    self.assertLess(max(g["x"] for g in left), main["x"])
                    if style == "vermilion":
                        self.assertAlmostEqual(right[0]["y"], left[0]["y"], delta=0.01)
                    bottom = max(g["y"] + g["advance"] for g in note)
                    self.assertGreaterEqual(glyphs[-1]["y"] + 0.01, bottom)

    def test_hidden_gloss_punctuation_and_book_waves(self):
        text = "雨〔《溪山、晚記》〕，雲。"
        glyphs = self.render(text, punctuation="vermilion")[0]["glyphs"]
        self.assertEqual("".join(g["text"] for g in glyphs if g["hidden"]), "〔《、》〕")
        waves = [g for g in glyphs if g["wave"]]
        self.assertEqual("".join(g["text"] for g in waves), "溪山晚記")
        self.assertEqual({g["lane"] for g in waves}, {"gloss_left", "gloss_right"})
        red = "".join(g["text"] for g in glyphs if g["vermilion"] and not g["hidden"])
        self.assertEqual(red, "，。")

    def test_long_gloss_has_legal_splits(self):
        text = "雨【" + "山川，林泉。溪亭，曉月。" * 20 + "】，雲。"
        pages = self.render(text, columns=1)
        self.assertGreater(len(pages), 1)
        for page in pages:
            for lane, run in groupby(page["glyphs"], key=lambda g: g["lane"]):
                part = "".join(g["text"] for g in run)
                if lane == "main":
                    self.assertTrue(set(part) <= set("雨【】，雲。"), part)
                else:
                    self.assertNotIn(part[0], "，。】", part)
                    self.assertNotEqual(part[-1], "【", part)
            self.assertNotIn(page["glyphs"][0]["text"], "，。】")

    def test_explicit_verse_preserves_couplets_without_heuristics(self):
        pair = ["風起山雲動，石間泉水清。", "日斜林下靜，溪上晚舟明。"]
        pages = self.render("".join(pair), kind="verse", smart=False)
        self.assertEqual(list(columns(pages)), pair)


if __name__ == "__main__":
    unittest.main()
