"""ABI v1 and layout invariants that apply to both the baseline and v2."""

import unittest

from moye_abi import Bridge, BridgeError


class LayoutCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bridge = Bridge()

    def check_error(self, code, function, *args, **kwargs):
        with self.assertRaises(BridgeError) as caught:
            function(*args, **kwargs)
        self.assertEqual(caught.exception.code, code, str(caught.exception))

    def checked_pages(self, session, blocks, columns=11):
        # Compare every range to the next bytes of the input, including hidden marks.
        source = [b["text"].encode("utf-8") for b in blocks]
        block = offset = index = 0
        while block < len(source):
            response = self.bridge.request("page", session=session, index=index)
            page = response["page"]
            self.assertIsNotNone(page, (index, block, offset))
            progress = response["progress"]
            self.assertGreater(progress["ready_pages"], index)
            self.assertIn(progress["total_pages"], (None, progress["ready_pages"]))
            self.assertEqual((page["index"], page["width"], page["height"]), (index, 550, 778))
            self.assertTrue(page["glyphs"], f"empty page {index}")
            column = 0
            for glyph in page["glyphs"]:
                data = glyph["text"].encode("utf-8")
                self.assertTrue(data)
                self.assertLess(block, len(source))
                end = offset + len(data)
                self.assertEqual(glyph["source"], {"block": block, "start": offset, "end": end})
                self.assertEqual(data, source[block][offset:end])
                if end == len(source[block]):
                    block, offset = block + 1, 0
                else:
                    offset = end

                self.assertTrue(column <= glyph["column"] < columns, glyph)
                column = glyph["column"]
                self.assertTrue(0 < glyph["x"] < page["width"], glyph)
                self.assertGreaterEqual(glyph["y"], 65)
                self.assertGreaterEqual(glyph["advance"], 0)
                self.assertLessEqual(glyph["y"] + glyph["advance"], 713.01, glyph)
                self.assertGreater(glyph["font_size"], 0)
                self.assertIn(glyph["lane"], ("main", "gloss_right", "gloss_left"))
                self.assertIn(glyph["kind"], ("paragraph", "heading", "verse", "lyric", "note"))
                for flag in ("hidden", "vermilion", "wave"):
                    self.assertIs(type(glyph[flag]), bool)
            anchors = [page["glyphs"][0], page["glyphs"][-1]]
            hidden = next((g for g in page["glyphs"] if g["hidden"]), None)
            if hidden is not None:
                anchors.append(hidden)
            for glyph in anchors:
                pos = glyph["source"]
                located = self.bridge.request("locate", session=session,
                                              source={"block": pos["block"], "byte": pos["start"]})
                self.assertEqual(located["index"], index)
            yield page
            index += 1
        eof = self.bridge.request("page", session=session, index=index)
        self.assertIsNone(eof["page"])
        self.assertEqual(eof["progress"], {"ready_pages": index, "total_pages": index})

    def render(self, text, kind="paragraph", **options):
        blocks = [{"text": text, "kind": kind}]
        with self.bridge.session(document={"blocks": blocks}, options=options) as opened:
            return list(self.checked_pages(opened["session"], blocks, options.get("columns", 11)))


class AbiTests(LayoutCase):
    def test_right_to_left_grid_and_alternating_rail(self):
        blocks = [{"text": "山川水月"} for _ in range(23)]
        for half, centers in [(False, [503] * 3), (True, [453.25, 506.75, 453.25])]:
            with self.subTest(half_rail=half), self.bridge.session(
                document={"blocks": blocks}, options={"half_rail": half}
            ) as opened:
                self.assertEqual(opened["outline"], [])
                pages = list(self.checked_pages(opened["session"], blocks))
                self.assertEqual([len(p["glyphs"]) for p in pages], [44, 44, 4])
                for page, right in zip(pages, centers):
                    for i, glyph in enumerate(page["glyphs"]):
                        column, row = divmod(i, 4)
                        self.assertEqual(glyph["column"], column)
                        self.assertEqual(glyph["lane"], "main")
                        self.assertAlmostEqual(glyph["x"], right - 41 * column, delta=0.01)
                        self.assertAlmostEqual(glyph["y"], 65 + row * 30.5325, delta=0.01)
                        self.assertAlmostEqual(glyph["advance"], 30.5325, delta=0.001)
                        self.assertAlmostEqual(glyph["font_size"], 29.5)

    def test_graphemes_and_utf8_positions(self):
        clusters = ["甲", "𠀀", "e\u0301", "木\U000e0100", "👩‍💻", "乙"] * 7
        text = "".join(clusters)
        blocks = [{"text": text}]
        with self.bridge.session(document={"blocks": blocks}, options={"columns": 1}) as opened:
            session = opened["session"]
            actual = [g["text"] for p in self.checked_pages(session, blocks, 1) for g in p["glyphs"]]
            self.assertEqual(actual, clusters)
            byte = len("甲𠀀e".encode())
            result = self.bridge.request("locate", session=session, source={"block": 0, "byte": byte})
            self.assertEqual(result["index"], 0)  # a scalar boundary inside e + combining accent
            for b, offset in [(0, 1), (0, 4), (0, len(text.encode())), (1, 0)]:
                self.check_error("invalid_source", self.bridge.request, "locate", session=session,
                                 source={"block": b, "byte": offset})

    def test_explicit_blocks_and_outline_destinations(self):
        blocks = [
            {"kind": "heading", "level": 1, "text": "卷一"},
            {"kind": "verse", "text": "春雨過江南，花香入客衫。"},
            {"kind": "heading", "level": 2, "text": "秋夜"},
            {"kind": "lyric", "text": "月色清如水，庭前桂影疏。"},
            {"kind": "note", "text": "一作庭間。"},
        ]
        for smart in (False, True):
            with self.subTest(smart=smart), self.bridge.session(
                document={"blocks": blocks}, options={"columns": 1, "smart": smart}
            ) as opened:
                self.assertEqual(opened["outline"], [
                    {"block": 0, "level": 1, "title": "卷一"},
                    {"block": 2, "level": 2, "title": "秋夜"},
                ])
                session = opened["session"]
                destination = self.bridge.request("locate", session=session, source={"block": 2, "byte": 0})
                self.assertGreater(destination["index"], 0)
                pages = list(self.checked_pages(session, blocks, 1))
                self.assertEqual(pages[destination["index"]]["glyphs"][0]["source"]["block"], 2)
                for page in pages:
                    for glyph in page["glyphs"]:
                        self.assertEqual(glyph["kind"], blocks[glyph["source"]["block"]]["kind"])

    def test_lazy_navigation_and_reconfiguration(self):
        doc = {"blocks": [{"text": "東風𠀀山川" * 120}]}
        initial = {"ready_pages": 0, "total_pages": None}
        options = {"columns": 1, "font_size": 36, "half_rail": True}
        with self.bridge.session(document=doc, options=options) as opened:
            self.assertEqual(opened["progress"], initial)
            session = opened["session"]
            call = self.bridge.request
            self.assertEqual(call("progress", session=session)["progress"], initial)
            result = call("page", session=session, index=3)
            self.assertEqual(result["progress"], {"ready_pages": 4, "total_pages": None})
            self.assertEqual(call("page", session=session, index=0)["progress"], result["progress"])
            anchor = result["page"]["glyphs"][0]["source"]
            source = {"block": anchor["block"], "byte": anchor["start"]}
            self.assertEqual(call("locate", session=session, source=source)["index"], 3)

            self.check_error("invalid_options", call, "configure", session=session,
                             options={"columns": 16, "font_size": 29.5})
            self.assertEqual(call("progress", session=session)["progress"], result["progress"])
            self.assertEqual(call("page", session=session, index=3), result)
            self.assertEqual(call("configure", session=session, options={})["progress"], initial)
            new = call("locate", session=session, source=source)
            self.assertEqual(new["index"], 0)
            page = call("page", session=session, index=new["index"])["page"]
            self.assertIn(anchor, [g["source"] for g in page["glyphs"]])
            with self.bridge.session(document=doc) as fresh:
                self.assertNotEqual(fresh["session"], session)
                self.assertEqual(call("page", session=fresh["session"], index=0)["page"], page)
            end = call("page", session=session, index=9999)
            self.assertIsNone(end["page"])
            self.assertEqual(end["progress"]["total_pages"], end["progress"]["ready_pages"])
            self.assertEqual(call("page", session=session, index=0)["page"], page)

    def test_vermilion_keeps_decimal_time_and_latin_punctuation(self):
        text = "甲，3.14、12:30及A,B。"
        for style, red in [("original", ""), ("vermilion", "，、。")]:
            glyphs = self.render(text, punctuation=style)[0]["glyphs"]
            self.assertEqual("".join(g["text"] for g in glyphs if g["vermilion"]), red)
            self.assertFalse(any(g["hidden"] for g in glyphs))

    def test_unavoidable_breaks_still_consume_source(self):
        pages = self.render("山" + "，》" * 120 + "水", columns=1, font_size=36)
        self.assertGreater(len(pages), 1)

    def test_borrowed_length_errors_and_closed_handle(self):
        raw = self.bridge.raw
        for data in (None, b"", b"\xff", b"{", b'{"op":"invalid"}', b'{"op":"page","session":1,"index":-1}'):
            self.check_error("invalid_request", raw, data)
        data = '{"op":"open","document":{"blocks":[{"text":"甲\\u0000𠀀"}]}}'.encode()
        self.check_error("invalid_request", raw, data + b"\0")
        opened = raw(data + b"not part of request", len(data))
        session = opened["session"]
        try:
            page = self.bridge.request("page", session=session, index=0)["page"]
            self.assertEqual("".join(g["text"] for g in page["glyphs"]), "甲\0𠀀")
        finally:
            self.assertEqual(self.bridge.request("close", session=session), {})
        for op in ("progress", "close"):
            self.check_error("unknown_session", self.bridge.request, op, session=session)
        self.check_error("unknown_session", self.bridge.request, "page", session=session, index=0)

    def test_reject_invalid_documents_and_options(self):
        for blocks in ([], [{"text": "　 "}], [{"text": "甲\n乙"}], [{"text": "甲\r乙"}],
                       [{"text": "甲", "level": 1}], [{"text": "甲", "kind": "heading"}],
                       [{"text": "甲", "kind": "heading", "level": 7}]):
            self.check_error("invalid_document", self.bridge.request, "open", document={"blocks": blocks})
        doc = {"blocks": [{"text": "甲"}]}
        for options in ({"columns": 0}, {"columns": 17}, {"font_size": 11.9},
                        {"font_size": 36.1}, {"columns": 13, "font_size": 35}):
            self.check_error("invalid_options", self.bridge.request, "open", document=doc, options=options)
        self.check_error("invalid_request", self.bridge.request, "open", document=doc,
                         options={"fontSize": 29.5})
        self.render("甲乙", columns=16, font_size=28.1875)  # exactly 451 pt


if __name__ == "__main__":
    unittest.main()
