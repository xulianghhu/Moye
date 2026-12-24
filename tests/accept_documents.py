"""End-to-end file and editing gates for the integrated ABI v1 bridge."""

from contextlib import closing
from io import BytesIO
import os
from pathlib import Path
import posixpath
import re
from tempfile import TemporaryDirectory
import unittest
from urllib.parse import quote, unquote, urldefrag, urlsplit
import xml.etree.ElementTree as ET
from zipfile import ZIP_STORED, ZipFile

from moye_abi import ROOT
from test_abi import LayoutCase


BOOK = {
    "title": "春山 & 秋水",
    "author": "林小山",
    "blocks": [
        {"kind": "heading", "level": 1, "text": "卷一"},
        {"text": "春雨過江南，花香入客衫。"},
        {"kind": "heading", "level": 2, "text": "秋夜"},
        {"text": "柳下【此即舊時渡口】，秋風起。"},
        {"kind": "heading", "level": 1, "text": "卷二"},
        {"text": "一舟橫古渡，雙燕繞青巖。"},
    ],
}
SAMPLE = ROOT / "resources" / "samples" / "江南小記.txt"
SAMPLE_OUTLINE = [
    {"block": 0, "level": 1, "title": "江南小記"},
    {"block": 1, "level": 2, "title": "春日遊園【有序】"},
    {"block": 5, "level": 2, "title": "秋夜"},
]


def sample_book(path=SAMPLE):
    lines = path.read_text(encoding="utf-8").splitlines()
    blocks = [{"text": line.lstrip("# ")} for line in lines if line]
    for entry in SAMPLE_OUTLINE:
        blocks[entry["block"]].update(kind="heading", level=entry["level"])
    return {"title": path.stem, "author": "", "blocks": blocks}


def member(base, href):
    return posixpath.normpath(posixpath.join(posixpath.dirname(base), unquote(href)))


def nav_entries(ol, level=1):
    for li in ol.findall("{*}li"):
        link = li.find("{*}a")
        yield level, "".join(link.itertext()).strip(), link.attrib["href"]
        nested = li.find("{*}ol")
        if nested is not None:
            yield from nav_entries(nested, level + 1)


def reading_text(element):
    for node in element.iter():
        if node.tag.rsplit("}", 1)[-1] in ("title", "desc", "defs", "style", "script"):
            node.clear()
    return "".join(part for part in element.itertext() if part.strip())


def pdf_links(page):
    # /Fit destinations can appear as named links with a one-based page string.
    link = page.first_link
    while link is not None:
        if link.is_external:
            raise ValueError(f"Unexpected external link on page {page.number + 1}")
        yield page.parent.resolve_link(link.uri)[0], link.rect
        link = link.next


def render_page(browser, archive, media, name, viewport, scale, points):
    from PIL import Image

    def serve(route):
        url = urlsplit(route.request.url)
        key = unquote(url.path.lstrip("/"))
        if url.netloc != "epub.invalid" or key not in media:
            return route.abort()
        route.fulfill(body=archive.read(key), content_type=media[key])

    # Resolve CSS, embedded fonts and images from this archive only. No book scripts.
    with closing(browser.new_page(viewport=viewport, device_scale_factor=scale, offline=True,
                                  java_script_enabled=False, service_workers="block")) as page:
        page.route("**/*", serve)
        page.goto("https://epub.invalid/" + quote(name))
        fonts = page.evaluate("""document.fonts.ready.then(faces =>
            [...faces].filter(f => f.status === 'loaded').map(f => f.family))""")
        hits = page.evaluate("""points => points.map(([x, y]) => {
            const a = document.elementFromPoint(x, y)?.closest('a');
            return a && (a.getAttribute('href') || a.getAttributeNS('http://www.w3.org/1999/xlink', 'href'));
        })""", points)
        return Image.open(BytesIO(page.screenshot())).convert("RGB"), hits, set(fonts)


def vermilion_mask(image):
    from PIL import ImageChops

    # Use the same red > 2 * blue criterion as for the PDF drawing commands.
    red, _, blue = image.split()
    excess = ImageChops.subtract(red, ImageChops.add(blue, blue))
    return excess.point(lambda v: 255 if v else 0)


def ink_error(reference, actual):
    from PIL import ImageChops, ImageStat

    # Normalise by ink, not page area: a mostly empty page must not pass as a blank image.
    ink = sum(ImageStat.Stat(ImageChops.invert(reference)).sum)
    if not ink:
        raise ValueError("No ink in reference region")
    return sum(ImageStat.Stat(ImageChops.difference(reference, actual)).sum) / ink


class DocumentCase(LayoutCase):
    def export_book(self, session, book, columns, *paths):
        preview = self.bridge.request("page", session=session, index=0)["page"]
        results = [self.bridge.export(session, path) for path in paths]
        pages = list(self.checked_pages(session, book["blocks"], columns))
        self.assertGreater(len(pages), 1)
        self.assertEqual(pages[0], preview)
        for result in results:
            self.assertEqual(result["warnings"], [])
            self.assertEqual(result["pages"], len(pages))
        toc = []
        for block, item in enumerate(book["blocks"]):
            if item.get("kind") == "heading":
                pos = self.bridge.request("locate", session=session, source={"block": block, "byte": 0})
                toc.append([item["level"], item["text"], pos["index"] + 1])
        return pages, toc

    def export_pair(self, session, book, columns, pdf):
        epub = pdf.with_suffix(".epub")
        pages, toc = self.export_book(session, book, columns, pdf, epub)
        self.check_epub(epub, pages, toc, pdf, book)
        return pages

    def check_pdf(self, path, pages, toc, book=BOOK):
        import pymupdf

        with pymupdf.open(path) as pdf:
            self.assertEqual(pdf.metadata["title"], book["title"])
            self.assertEqual(pdf.metadata["author"], book["author"])
            self.assertEqual(pdf.get_toc(), toc)
            self.assertEqual(len(pdf), len(pages))
            fonts = set()
            for page, expected in zip(pdf, pages):
                self.assertEqual((page.rect.width, page.rect.height), (expected["width"], expected["height"]))
                fonts.update(font[0] for font in page.get_fonts())
                links = list(pdf_links(page))
                neighbors = [n for n in (page.number - 1, page.number + 1) if 0 <= n < len(pdf)]
                self.assertCountEqual([target for target, _ in links], neighbors, page.number)
                for target, rect in links:
                    self.assertTrue(not rect.is_empty and rect in page.rect, rect)
                    self.assertEqual(rect.y1 < page.rect.height / 2, target < page.number, rect)
                # The drawing sequence includes invisible PDF text (3 Tr), unlike a screenshot.
                trace = [(chr(c[0]), c[2], span)
                         for span in page.get_texttrace() for c in span["chars"]]
                glyphs = expected["glyphs"]
                self.assertEqual([(c, span["type"] == 3) for c, _, span in trace],
                                 [(c, g["hidden"]) for g in glyphs for c in g["text"]])
                offset = 0
                for glyph in glyphs:
                    char, origin, span = trace[offset]
                    self.assertAlmostEqual(origin[0], glyph["x"], delta=0.1)
                    self.assertAlmostEqual(origin[1], glyph["y"], delta=0.1)
                    self.assertAlmostEqual(span["size"], glyph["font_size"], delta=0.1)
                    if not glyph["hidden"]:
                        color = span["color"]
                        self.assertEqual(color[0] > 2 * color[-1], glyph["vermilion"], glyph)
                        if char in "𠀀𠮷":
                            self.assertIn("InkLeafExt", span["font"])
                        if glyph["kind"] == "heading" and char in "《》，":
                            self.assertEqual("InkWood" in span["font"], glyph["wood"], glyph)
                    offset += len(glyph["text"])
                self.assertEqual("".join(page.get_text().split()), "".join(g["text"] for g in glyphs))
            self.assertTrue(fonts)
            for xref in fonts:
                self.assertTrue(pdf.extract_font(xref)[-1], f"Font {xref} is not embedded")

    def check_page(self, browser, archive, media, files, page, reference):
        from PIL import Image, ImageChops, ImageFilter
        import pymupdf

        name = files[page["index"]]
        html = ET.fromstring(archive.read(name))
        meta = html.find(".//{*}meta[@name='viewport']")
        self.assertIsNotNone(meta, name)
        viewport = {k: int(v) for k, v in re.findall(r"(width|height)\s*=\s*(\d+)", meta.attrib["content"])}
        self.assertEqual(set(viewport), {"width", "height"}, name)
        self.assertGreater(min(viewport.values()), 0, name)
        self.assertEqual(viewport["width"] * page["height"], viewport["height"] * page["width"], name)
        ratio = viewport["width"] / page["width"]
        links = list(pdf_links(reference))
        points = [list((rect.tl + rect.br) * (ratio / 2)) for _, rect in links]
        actual, hits, fonts = render_page(browser, archive, media, name, viewport, 2 / ratio, points)
        for (target, _), href in zip(links, hits):
            self.assertTrue(href, f"{name}: missing link to {files[target]}")
            self.assertEqual(member(name, urldefrag(href).url), files[target], name)
        pix = reference.get_pixmap(matrix=pymupdf.Matrix(2, 2))
        expected = Image.frombytes("RGB", (pix.width, pix.height), pix.samples)
        self.assertEqual(actual.size, expected.size, name)

        body = html.find("{*}body")
        self.assertIsNotNone(body, name)
        text = reading_text(body)
        if text:
            self.assertEqual(text, "".join(g["text"] for g in page["glyphs"]), name)
            visible = {s["font"].partition("-")[0] for s in reference.get_texttrace() if s["type"] != 3}
            self.assertLessEqual(visible, fonts, name)
        else:
            # The original fixed edition carries the page as an image, not selectable text.
            images = body.findall(".//{*}image") + body.findall(".//{*}img")
            self.assertTrue(images, f"{name}: neither body text nor page image")
            full_resolution = False
            for image in images:
                href = image.get("src") or image.get("href") or image.get("{http://www.w3.org/1999/xlink}href")
                self.assertTrue(href, name)
                resource = member(name, href)
                self.assertTrue(media[resource].startswith("image/"), resource)
                with Image.open(BytesIO(archive.read(resource))) as bitmap:
                    full_resolution |= bitmap.width >= pix.width and bitmap.height >= pix.height
                    bitmap.verify()
            self.assertTrue(full_resolution, f"{name}: missing full-resolution page image")

        # A single grey stop can pass the RGB error limit. Match red ink within one pixel both ways.
        pdf_red, epub_red = map(vermilion_mask, (expected, actual))
        for ink, other in ((pdf_red, epub_red), (epub_red, pdf_red)):
            if ink.getbbox():
                unmatched = ImageChops.subtract(ink, other.filter(ImageFilter.MaxFilter(3)))
                self.assertIsNone(unmatched.getbbox(), f"{name}: vermilion differs from PDF")

        expected, actual = [im.filter(ImageFilter.GaussianBlur(1)) for im in (expected, actual)]
        self.assertLess(ink_error(expected, actual), 0.25, name)
        for g in page["glyphs"]:
            if g["hidden"] or g["text"].isspace():
                continue
            x, y, size = 2 * g["x"], 2 * g["y"], g["font_size"]
            # A folded rail shows only the half of each glyph inside this page.
            box = (max(0, round(x - size)), round(y), min(expected.width, round(x + size)), round(y + 2 * g["advance"]))
            self.assertLess(ink_error(expected.crop(box), actual.crop(box)), 0.75, (name, g))

    def epub_contents(self, archive, page_count, book):
        first = archive.infolist()[0]
        self.assertEqual((first.filename, first.compress_type, first.extra), ("mimetype", ZIP_STORED, b""))
        self.assertEqual(archive.read(first), b"application/epub+zip")
        self.assertIsNone(archive.testzip())
        container = ET.fromstring(archive.read("META-INF/container.xml"))
        package = container.find(".//{*}rootfile").attrib["full-path"]
        opf = ET.fromstring(archive.read(package))
        self.assertTrue(opf.attrib["version"].startswith("3."))
        self.assertEqual(opf.findtext(".//{*}title"), book["title"])
        self.assertEqual(opf.findtext(".//{*}creator", ""), book["author"])
        self.assertEqual(opf.findtext(".//{*}meta[@property='rendition:layout']"), "pre-paginated")
        manifest = opf.findall("{*}manifest/{*}item")
        items = {m.attrib["id"]: member(package, m.attrib["href"]) for m in manifest}
        self.assertEqual(len(items), len(manifest))
        self.assertTrue(set(items.values()) <= set(archive.namelist()))
        spine = opf.find("{*}spine")
        self.assertEqual(spine.get("page-progression-direction"), "rtl")
        files = [items[ref.attrib["idref"]] for ref in spine.findall("{*}itemref")]
        self.assertEqual(len(files), page_count)
        self.assertEqual(len(set(files)), len(files))
        nav_path, = [items[m.attrib["id"]] for m in manifest if "nav" in m.get("properties", "").split()]
        nav = ET.fromstring(archive.read(nav_path))
        toc_nav, = [n for n in nav.iterfind(".//{*}nav")
                    if "toc" in n.get("{http://www.idpf.org/2007/ops}type", "").split()]
        media = {items[m.attrib["id"]]: m.attrib["media-type"] for m in manifest}
        return files, media, nav_path, nav_entries(toc_nav.find("{*}ol"))

    def check_epub(self, path, pages, toc, reference, book=BOOK):
        from playwright.sync_api import sync_playwright
        import pymupdf

        self.check_pdf(reference, pages, toc, book)
        with ZipFile(path) as archive:
            files, media, nav_path, entries = self.epub_contents(archive, len(pages), book)
            actual = []
            for level, title, href in entries:
                target, anchor = urldefrag(href)
                document = member(nav_path, target)
                root = ET.fromstring(archive.read(document))
                if anchor:
                    matches = [node for node in root.iter() if node.get("id") == unquote(anchor)]
                    self.assertEqual(len(matches), 1, href)
                    self.assertEqual(reading_text(matches[0]), title, href)
                else:
                    # Page-only links cannot distinguish two headings on a text page.
                    body = root.find("{*}body")
                    self.assertIsNotNone(body, href)
                    text = reading_text(body)
                    if text:
                        self.assertTrue(text.startswith(title), (href, title))
                actual.append([level, title, files.index(document) + 1])
            self.assertEqual(actual, toc)
            with pymupdf.open(reference) as pdf, sync_playwright() as driver:
                channel = os.environ.get("MOYE_BROWSER_CHANNEL")
                with closing(driver.chromium.launch(channel=channel)) as browser:
                    for page, ref in zip(pages, pdf):
                        self.check_page(browser, archive, media, files, page, ref)


class DocumentTests(DocumentCase):
    def test_open_file_text_and_outline(self):
        book = sample_book()
        with TemporaryDirectory() as tmp:
            other = Path(tmp) / SAMPLE.name
            lines = SAMPLE.read_text(encoding="utf-8").splitlines()
            other.write_bytes(("\r\n".join(lines) + "\r\n").encode("utf-16"))
            for src in (SAMPLE, other):
                with self.subTest(src=src), self.bridge.session(
                    "open_file", path=str(src), options={"columns": 2, "smart": False}
                ) as opened:
                    self.assertNotIn("can_undo", opened)
                    self.assertEqual(opened["title"], book["title"])
                    self.assertEqual(opened["author"], book["author"])
                    self.assertEqual(opened["warnings"], [])
                    self.assertEqual(opened["outline"], SAMPLE_OUTLINE)
                    self.assertEqual(opened["progress"], {"ready_pages": 0, "total_pages": None})
                    pages = list(self.checked_pages(opened["session"], book["blocks"], 2))
                    self.assertGreater(len(pages), 1)

    def test_missing_file_is_not_an_empty_book(self):
        with self.bridge.session("open_file", path=str(SAMPLE), options={}) as opened:
            with TemporaryDirectory() as tmp:
                self.check_error("import_failed", self.bridge.request, "open_file",
                                 path=str(Path(tmp) / "不存在.txt"), options={})
            current = self.bridge.request("progress", session=opened["session"])
            self.assertEqual(current["progress"], opened["progress"])

    def test_pdf(self):
        options = {"columns": 2, "smart": False, "punctuation": "vermilion"}
        with TemporaryDirectory() as tmp, self.bridge.session(document=BOOK, options=options) as opened:
            self.assertNotIn("can_undo", opened)
            path = Path(tmp) / "春山 & 秋水.pdf"
            pages, toc = self.export_book(opened["session"], BOOK, 2, path)
            self.check_pdf(path, pages, toc)
            original = path.read_bytes()
            self.check_error("already_exists", self.bridge.export, opened["session"], path)
            self.assertEqual(path.read_bytes(), original)

    def test_epub(self):
        options = {"columns": 2, "smart": False, "punctuation": "original"}
        with TemporaryDirectory() as tmp, self.bridge.session(document=BOOK, options=options) as opened:
            path = Path(tmp) / "春山 & 秋水.epub"
            reference = path.with_suffix(".pdf")
            pages, toc = self.export_book(opened["session"], BOOK, 2, path, reference)
            self.check_epub(path, pages, toc, reference)

    def test_imported_book_exports(self):
        options = {"columns": 3, "half_rail": True, "punctuation": "vermilion"}
        with TemporaryDirectory() as tmp, self.bridge.session(
            "open_file", path=str(SAMPLE), options=options
        ) as opened:
            self.assertEqual(opened["warnings"], [])
            self.export_pair(opened["session"], sample_book(), 3, Path(tmp) / "江南小記.pdf")


class EditingTests(DocumentCase):
    def check_edit(self, opened, operation, outline, **fields):
        session = opened["session"]
        result = self.bridge.request(operation, session=session, **fields)
        for field in ("session", "title", "author", "warnings"):
            self.assertEqual(result[field], opened[field])
        self.assertIs(result["can_undo"], operation == "remove")
        self.assertEqual(result["outline"], outline)
        self.assertEqual(result["progress"], {"ready_pages": 0, "total_pages": None})
        self.assertEqual(result["progress"], self.bridge.request("progress", session=session)["progress"])

    def test_remove_column_export_reconfigure_undo(self):
        text = SAMPLE.read_text(encoding="utf-8").replace("園西有橋", "園西有𠀀").replace("柳影", "𠮷影")
        original = text.replace("\n", "\r\n").encode("utf-8")
        options = {"columns": 3, "half_rail": True, "punctuation": "vermilion"}
        with TemporaryDirectory() as tmp:
            src = Path(tmp) / SAMPLE.name
            src.write_bytes(original)
            book = sample_book(src)
            with self.bridge.session("open_file", path=str(src), options=options) as opened:
                session = opened["session"]
                first = next(self.checked_pages(session, book["blocks"], 3))
                column = [g for g in first["glyphs"] if g["column"] == 2]
                self.assertEqual({g["source"]["block"] for g in column}, {2})
                self.assertEqual({g["lane"] for g in column}, {"main", "gloss_right", "gloss_left"})
                self.assertEqual("".join(g["text"] for g in column if g["hidden"]), "【，。】")
                removed = "".join(g["text"] for g in column)
                self.assertIn("𠀀", removed)
                blocks = book["blocks"].copy()
                self.assertTrue(blocks[2]["text"].startswith(removed))
                blocks[2] = {"text": blocks[2]["text"].removeprefix(removed)}
                self.assertIn("𠮷", blocks[2]["text"])

                self.check_edit(opened, "remove", SAMPLE_OUTLINE, index=0, column=2)
                edited = self.export_pair(session, {**book, "blocks": blocks}, 3, Path(tmp) / "删栏.pdf")
                self.assertEqual(src.read_bytes(), original)
                reflow = {"columns": 2, "font_size": 28, "punctuation": "vermilion"}
                self.bridge.request("configure", session=session, options=reflow)
                self.assertNotEqual(list(self.checked_pages(session, blocks, 2)), edited)
                self.check_edit(opened, "undo", SAMPLE_OUTLINE)
                restored = self.export_pair(session, book, 2, Path(tmp) / "复原.pdf")
                with self.bridge.session(document=book, options=reflow) as fresh:
                    self.assertEqual(restored, list(self.checked_pages(fresh["session"], book["blocks"], 2)))
            self.assertEqual(src.read_bytes(), original)

    def test_remove_last_page_and_reject_invalid_edits(self):
        original = "# 引言\n煙雨。\n# 卷首\n春風。\n# 卷末□\n".encode("utf-8")
        blocks = [{"text": t} for t in ("引言", "煙雨。", "卷首", "春風。", "卷末□")]
        outline = [{"block": 0, "level": 1, "title": "卷首"}, {"block": 2, "level": 1, "title": "卷末□"}]
        with TemporaryDirectory() as tmp:
            src = Path(tmp) / "校本.txt"
            src.write_bytes(original)
            with self.bridge.session("open_file", path=str(src), options={"columns": 2}) as opened:
                session = opened["session"]
                self.assertTrue(opened["warnings"])
                self.assertEqual(len(list(self.checked_pages(session, blocks, 2))), 3)
                self.check_edit(opened, "remove", outline, index=0)
                before = list(self.checked_pages(session, blocks[2:], 2))
                self.assertEqual(len(before), 2)
                self.check_error("invalid_request", self.bridge.request, "remove", session=session,
                                 index=1, column=None)
                self.check_error("invalid_column", self.bridge.request, "remove", session=session,
                                 index=1, column=1)
                self.assertEqual(self.bridge.request("progress", session=session)["progress"],
                                 {"ready_pages": 2, "total_pages": 2})
                self.check_edit(opened, "remove", outline[:1], index=1)
                for code, fields in (("invalid_page", {"index": 1}),
                                     ("invalid_column", {"index": 0, "column": 2}),
                                     ("would_empty_document", {"index": 0})):
                    with self.subTest(fields=fields):
                        self.check_error(code, self.bridge.request, "remove", session=session, **fields)
                        progress = self.bridge.request("progress", session=session)["progress"]
                        self.assertEqual(progress, opened["progress"])
                self.assertEqual(list(self.checked_pages(session, blocks[2:4], 2)), before[:1])
                self.check_edit(opened, "undo", outline)
                self.check_error("nothing_to_undo", self.bridge.request, "undo", session=session)
                self.assertEqual(list(self.checked_pages(session, blocks[2:], 2)), before)
            self.assertEqual(src.read_bytes(), original)

    def test_wood_heading_and_vermilion_are_independent(self):
        book = sample_book()
        book["blocks"][0]["text"] = "《江南》，春【見《水經》，舊本】"
        options = {"columns": 3, "half_rail": True, "punctuation": "vermilion"}
        with TemporaryDirectory() as tmp, self.bridge.session(document=book, options=options) as opened:
            session = opened["session"]
            first = next(self.checked_pages(session, book["blocks"], 3))
            heading = [g for g in first["glyphs"] if g["source"]["block"] == 0]
            for g in heading:
                self.assertIs(type(g["wood"]), bool)
            marks = [(g["text"], g["wood"], g["vermilion"]) for g in heading if g["text"] in "《》，"]
            self.assertEqual(marks, [
                ("《", False, False), ("》", False, False), ("，", False, False),
                ("《", True, False), ("》", True, False), ("，", True, True),
            ])
            self.export_pair(session, book, 3, Path(tmp) / "题注.pdf")


class BatchAndFlowTests(DocumentCase):
    def test_chapter_flow_exports_before_and_after_disjoint_page_removal(self):
        titles = [f"第{n}章" for n in range(1, 26)]
        with TemporaryDirectory() as tmp:
            src = Path(tmp) / "長目錄.txt"
            src.write_text("\n".join(f"# {t}\n正文{t}。" for t in titles), encoding="utf-8")
            args = {"path": str(src), "options": {"smart": False}}
            with self.bridge.session("open_file", **args) as separate:
                last = self.bridge.request("locate", session=separate["session"], source={"block": 48, "byte": 0})
                self.assertEqual(last["index"], 24)

            with self.bridge.session("open_file", chapter_flow=True, **args) as opened:
                session = opened["session"]

                def check(result, retained, name):
                    blocks = []
                    for title in retained:
                        blocks.extend([{"kind": "heading", "level": 1, "text": title}, {"text": f"正文{title}。"}])
                    book = {"title": src.stem, "author": "", "blocks": blocks}
                    self.assertEqual(result["session"], session)
                    self.assertEqual(result["outline"], [
                        {"block": 2 * i, "level": 1, "title": t} for i, t in enumerate(retained)
                    ])
                    pdf = Path(tmp) / f"{name}.pdf"
                    epub = pdf.with_suffix(".epub")
                    pages, toc = self.export_book(session, book, 11, pdf, epub)
                    self.assertEqual([p["glyphs"][0]["source"]["block"] for p in pages],
                                     list(range(0, len(blocks), 10)))
                    self.assertEqual(toc, [[1, t, i // 5 + 1] for i, t in enumerate(retained)])
                    self.check_epub(epub, pages, toc, pdf, book)

                check(opened, titles, "接排")
                edited = self.bridge.request("remove_pages", session=session,
                                             ranges=[{"start": 3, "end": 3}, {"start": 1, "end": 1}])
                check(edited, titles[:5] + titles[10:15] + titles[20:], "删页")

    def test_undo_proofs_keeps_reverse_selection_deleted_until_restore(self):
        blocks = [{"kind": "heading", "level": 1, "text": "校本"}, {"text": "春山。"}, {"text": "秋水。"},
                  {"text": "校樣一，付印前刪去此列。"}, {"text": "校樣二，付印前刪去此列。"}]
        blocks.extend({"text": f"次第{n}行，𠮷影。"} for n in range(1, 21))
        book = {"title": "校勘用本", "author": "", "blocks": blocks}
        options = {"half_rail": True, "punctuation": "vermilion"}
        with TemporaryDirectory() as tmp, self.bridge.session(document=book, options=options) as opened:
            session = opened["session"]
            original = list(self.checked_pages(session, blocks))
            # One block per column: from page 2, column 2 back through page 1, column 10.
            self.bridge.request("remove_columns", session=session, start={"index": 1, "column": 1},
                                end={"index": 0, "column": 9})
            remaining = blocks[:9] + blocks[13:]
            before = list(self.checked_pages(session, remaining))
            removed = self.bridge.request("remove_columns", session=session, start={"index": 0, "column": 3},
                                          end={"index": 0, "column": 4})
            self.assertIs(removed["can_undo"], True)
            self.assertIs(removed["can_restore"], True)
            edited = {**book, "blocks": remaining[:3] + remaining[5:]}
            pages = self.export_pair(session, edited, 11, Path(tmp) / "删校样.pdf")
            progress = self.bridge.request("progress", session=session)
            self.check_error("invalid_page", self.bridge.request, "remove_pages", session=session,
                             ranges=[{"start": 0, "end": 0}, {"start": len(pages), "end": len(pages)}])
            self.assertEqual(self.bridge.request("progress", session=session), progress)
            self.assertEqual(list(self.checked_pages(session, edited["blocks"])), pages)
            undone = self.bridge.request("undo", session=session)
            self.assertIs(undone["can_undo"], False)
            self.assertIs(undone["can_restore"], True)
            self.assertEqual(list(self.checked_pages(session, remaining)), before)
            self.check_error("nothing_to_undo", self.bridge.request, "undo", session=session)
            restored = self.bridge.request("restore", session=session)
            self.assertIs(restored["can_undo"], False)
            self.assertIs(restored["can_restore"], False)
            self.assertEqual(self.export_pair(session, book, 11, Path(tmp) / "恢复.pdf"), original)


class BookTests(DocumentCase):
    def check_note_page(self, page, view, smart, text):
        import pymupdf

        notes = view["note_links"]
        links = [a for a in page.get_links() if a["kind"] == pymupdf.LINK_GOTO and a["page"] == page.number]
        self.assertEqual((view["note_pairs"], len(notes), len(links)), (1, 2, 2) if smart else (0, 0, 0))
        # Padding the link rectangles by even 1 pt can hide a broken text selection.
        with self.subTest(readback="selection"):
            self.assertEqual([page.get_textbox(a["from"]) for a in links], ["[1]"] * len(notes))
        with self.subTest(readback="search"):
            hits = page.search_for("[1]")
            self.assertEqual(len(hits), 2)
            for link in links:
                self.assertEqual(sum((h.tl + h.br) / 2 in link["from"] for h in hits), 1)

        body = view["page"]["glyphs"]
        self.assertEqual("".join(g["text"] for g in body), text)
        half_pitch = {}
        for note, other in zip(notes, reversed(notes)):
            target = other["source"]
            self.assertEqual(note["target"], {"block": target["block"], "byte": target["start"]})
            center = (note["x"] + note["width"] / 2, note["y"] + note["height"] / 2)
            link, = [a for a in links if center in a["from"]]
            box = link["from"]
            for value, key in zip((box.x0, box.y0, box.width, box.height), ("x", "y", "width", "height")):
                self.assertAlmostEqual(value, note[key], delta=0.01)
            self.assertLess((link["to"] - pymupdf.Point(other["x"], other["y"])).norm(), 0.01)

            src = note["source"]
            indices = [i for i, g in enumerate(body) if g["source"]["block"] == src["block"]
                       and src["start"] <= g["source"]["start"] < src["end"]]
            self.assertEqual("".join(body[i]["text"] for i in indices), "[1]")
            pitch = body[indices[1]]["x"] - body[indices[0]]["x"]
            half_pitch.update(dict.fromkeys(indices, pitch / 2))

        glyphs = body + view["decorations"]
        trace = [(c, s["dir"]) for s in page.get_texttrace() for c in s["chars"]]
        self.assertEqual("".join(chr(c[0]) for c, _ in trace), "".join(g["text"] for g in glyphs))
        for i, ((char, direction), g) in enumerate(zip(trace, glyphs)):
            x, y = char[2]
            if direction == (1, 0):
                # Only paired markers use left/baseline instead of centre/top.
                self.assertIn(i, half_pitch)
                x, y = x + half_pitch[i], y - half_pitch[i]
            else:
                self.assertEqual(direction, (0, 1))
            self.assertAlmostEqual(x, g["x"], delta=0.1)
            self.assertAlmostEqual(y, g["y"], delta=0.1)

    def test_pdf_note_selection_search_and_targets(self):
        import pymupdf

        text = "小記[1]。\n[1]風清。\n"
        with TemporaryDirectory() as tmp:
            src = Path(tmp) / "短箋.txt"
            src.write_text(text, encoding="utf-8")
            for smart in (True, False):
                with self.subTest(smart=smart), self.bridge.session(
                    "open_file", path=str(src), chapter_flow=True, options={"smart": smart}
                ) as opened:
                    session = opened["session"]
                    view = self.bridge.request("book_page", session=session, part="body", index=0, book={})
                    path = Path(tmp) / f"短箋-{smart}.pdf"
                    result = self.bridge.export(session, path, book={})
                    self.assertEqual(result["warnings"], [])
                    with pymupdf.open(path) as pdf:
                        self.assertEqual((result["pages"], result["body_pages"], len(pdf)), (3, 1, 3))
                        self.check_note_page(pdf[2], view, smart, text.replace("\n", ""))

    def check_physical_pages(self, browser, pdf, opened, views, toc, front):
        import pymupdf

        offsets = {"contents": 1, "body": front}
        with pymupdf.open(pdf) as doc, ZipFile(pdf.with_suffix(".epub")) as archive:
            self.assertEqual(len(doc), len(views))
            for field in ("title", "author"):
                self.assertEqual(doc.metadata[field], opened[field])
            self.assertEqual(doc.get_toc(), toc)
            files, media, nav, entries = self.epub_contents(archive, len(views), opened)
            self.assertEqual([[level, title, files.index(member(nav, urldefrag(href).url)) + 1]
                              for level, title, href in entries], toc)
            for view, page in zip(views, doc):
                links = list(pdf_links(page))
                self.assertEqual(len(links), len(view["links"]))
                for a in view["links"]:
                    center = (a["x"] + a["width"] / 2, a["y"] + a["height"] / 2)
                    self.assertEqual([n for n, rect in links if center in rect], [offsets[a["part"]] + a["index"]])
                glyphs = view["page"]["glyphs"] + view["decorations"]
                trace = [c for span in page.get_texttrace() for c in span["chars"]]
                self.assertEqual("".join(chr(c[0]) for c in trace), "".join(g["text"] for g in glyphs))
                self.assertAlmostEqual(trace[0][2][0], glyphs[0]["x"], delta=0.1)
                # reading_text excludes whitespace-only XML nodes such as the index indent.
                physical = dict(view["page"], index=page.number, glyphs=[g for g in glyphs if not g["text"].isspace()])
                self.check_page(browser, archive, media, files, physical, page)

    def test_rebuild_contents_and_folded_rail_after_deleting_last_chapter(self):
        from playwright.sync_api import sync_playwright

        titles = [f"第{i}章" for i in range(1, 12)]
        lines = [line for t in titles for line in (f"# {t}", f"正文{t}。")]
        lines.insert(1, "作者：王羲之等")
        settings = {"chapter_flow": True, "options": {"half_rail": True, "punctuation": "vermilion"}}
        with TemporaryDirectory() as tmp, sync_playwright() as driver:
            src = Path(tmp) / "校樣.txt"
            src.write_text("\n".join(lines), encoding="utf-8")
            channel = os.environ.get("MOYE_BROWSER_CHANNEL")
            with closing(driver.chromium.launch(channel=channel)) as browser, self.bridge.session(
                "open_file", path=str(src), **settings
            ) as opened:
                session = opened["session"]
                self.assertEqual((opened["title"], opened["author"]), ("校樣", "王羲之等"))
                for chapters, contents, body, x, book in (
                    (11, 2, 3, 453.25, {"title": "選讀校本", "author": ""}),
                    (10, 1, 2, 506.75, {}),
                ):
                    if chapters == 10:
                        self.bridge.request("remove", session=session, index=2)
                    front = 1 + contents
                    views = [self.bridge.request("book_page", session=session, part=part, index=i, book=book)
                             for part, count in (("cover", 1), ("contents", contents), ("body", body))
                             for i in range(count)]
                    slip = views[0]["cover"]
                    self.assertEqual((slip["title"], slip["author"]),
                                     ("選讀校本", "") if book else ("校樣", "王羲之等"))
                    self.assertEqual(views[front]["page"]["glyphs"][0]["x"], x)
                    self.assertEqual([a["index"] for v in views[1:front] for a in v["links"] if a["part"] == "body"],
                                     [i // 5 for i in range(chapters)])
                    self.assertEqual([(a["part"], a["index"]) for a in sorted(views[-1]["links"], key=lambda a: a["y"])],
                                     [("contents", 0), ("contents", contents - 1)])

                    pdf = Path(tmp) / f"{chapters}.pdf"
                    epub = pdf.with_suffix(".epub")
                    for path in (pdf, epub):
                        result = self.bridge.export(session, path, book=book)
                        self.assertEqual((result["pages"], result["body_pages"]), (front + body, body))
                        self.assertEqual(result["warnings"], [])
                    toc = [[1, "封面", 1], [1, "目錄", 2]]
                    toc.extend([1, t, front + 1 + i // 5] for i, t in enumerate(titles[:chapters]))
                    self.check_physical_pages(browser, pdf, opened, views, toc, front)
                    with self.bridge.session("open_file", path=str(epub), **settings) as back:
                        self.assertEqual((back["title"], back["author"]), ("校樣", "王羲之等"))
                        self.assertEqual([h["title"] for h in back["outline"]], titles[:chapters])
                        for i in range(body + 1):
                            original = self.bridge.request("page", session=session, index=i)["page"]
                            restored = self.bridge.request("page", session=back["session"], index=i)["page"]
                            self.assertEqual(restored, original)


if __name__ == "__main__":
    unittest.main()
