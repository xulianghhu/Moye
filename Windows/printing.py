"""Searchable vertical PDF writer shared by preview and export."""

import os
import re
import shutil
import zlib
from io import BytesIO
from collections import defaultdict
from dataclasses import dataclass
from functools import lru_cache
from itertools import chain, groupby
from math import ceil
from pathlib import Path
from uuid import uuid4

import pikepdf as pdf
import pypdfium2 as pdfium
import uharfbuzz as hb
from books import CREATOR, VERSION, Edition, load, prepare_book, short_title
from fixed_epub import fixed_epub
from layout import Layout, Run, WOOD, QUOTES, RED_STOPS, advance, column_right, number, quotations, units, use_stop
from lxml import etree
from pikepdf import Array, Name
from pikepdf import Dictionary as Dict

VERMILION = ".722 .196 .141 rg"
DOCUMENT_ERRORS = (
    OSError,
    ValueError,
    LookupError,
    RuntimeError,
    OverflowError,
    TypeError,
    pdf.PikepdfError,
    hb.HarfBuzzError,
    etree.Error,
)

RES = Path(__file__).resolve().parents[1] / "Resources"
FACES = {
    "kai": ("全字齊楷", "InkLeaf"),
    "ming": ("一點明體", "InkColumnOne"),
    "genryu": ("源流明體 TC · 丹版", "InkRiverTC"),
    "wenkai": ("霞鶩文楷 TC", "InkCloudTC"),
    "zhuque": ("朱雀仿宋", "InkVermilion"),
    "serif": ("思源宋體 TC", "InkSerifTC"),
    "sung": ("昭源宋體", "InkHarborSerif"),
    "iansui": ("芫荽", "InkHerb"),
    "huninn": ("粉圓", "InkPearl"),
    "hei": ("昭源黑體", "InkHarborSans"),
}
SCHEMES = {
    "玄金": ("#222529", "#E7C285", "#111418"),
    "松墨": ("#13413C", "#F6F1DC", "#092D2B"),
    "靛青": ("#2A446B", "#F7EDD3", "#182E52"),
    "紫檀": ("#6C3141", "#F8E3C5", "#501F31"),
    "青瓷": ("#A9CFC2", "#14403C", "#FFFCEE"),
    "宣朱": ("#F6EDDB", "#B93424", "#FFF9E6"),
    "朱砂": ("#C33E2C", "#FCEDCA", "#91271E"),
}
COLORS = {
    "湖蓝": "#2F74BA",
    "朱砂": "#B83232",
    "松绿": "#276555",
    "黛青": "#263F59",
    "绛紫": "#70425D",
    "赭石": "#98552D",
}
RED = ".59 .15 .09 rg"
FRAME = (
    """q .15 G .15 g 3 w 21.5 51 507 676 re S 1 w 26.5 56 497 666 re S .45 w
27 622.5 m 72.5 622.5 l 72.5 613.5 l 49.75 598.5 l 27 613.5 l h f
27 155.5 m 72.5 155.5 l 72.5 164.5 l 49.75 179.5 l 27 164.5 l h f
"""
    + " ".join(f"{x} 56 m {x} 722 l S" for x in (72.5 + 41 * i for i in range(11)))
    + " Q"
)


@dataclass(frozen=True)
class Options:
    traditional: bool = False
    smart: bool = True
    cover: bool = True
    face: str = "kai"
    color: str = SCHEMES["松墨"][0]
    vermilion: bool = False
    half_rail: bool = False
    omit_copyright: bool = False
    cover_title: str = ""
    cover_author: str | None = None
    custom_color: bool = False
    epub: bool = False

    @property
    def format_name(self):
        return "EPUB" if self.epub else "PDF"

    @property
    def slip_colors(self):
        if not self.custom_color:
            for background, paper, ink in SCHEMES.values():
                if self.color == background:
                    return paper, ink
        return "#FFFFFF", "#231F20"

    @property
    def punctuation(self):
        return int(self.vermilion)


@dataclass
class Result:
    pages: int
    entries: int
    pairs: int
    warnings: list
    labels: list
    path: Path | None = None
    existing: bool = False
    slip_warnings: tuple = ()


@lru_cache(maxsize=4)
def font(name):
    # Read bytes through pathlib so non-ASCII installation paths work on Windows.
    return hb.Font(hb.Face((RES / (name + ".ttf")).read_bytes()))


def cmap(doc, chars, length=4):
    lines = [
        "/CIDInit /ProcSet findresource begin 12 dict begin begincmap",
        "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
        "/CMapName /Adobe-Identity-UCS def /CMapType 2 def",
        f"1 begincodespacerange <{'0' * length}> <{'F' * length}> endcodespacerange",
    ]
    items = list(chars.items())
    for i in range(0, len(items), 100):
        group = items[i : i + 100]
        lines.append(f"{len(group)} beginbfchar")
        lines.extend(f"<{code:0{length}X}> <{s.encode('utf-16be').hex()}>" for s, code in group)
        lines.append("endbfchar")
    lines.append("endcmap CMapName currentdict /CMap defineresource pop end end")
    return doc.make_stream("\n".join(lines).encode())


def embed(doc, name, chars):
    face = font(name).face
    selection = hb.SubsetInput()
    selection.unicode_set.update([ord(c) for c in chars])
    plan = hb.SubsetPlan(face, selection)
    data = plan.execute().blob.data
    stream = doc.make_stream(data)
    stream.Length1 = len(data)
    alias = Name("/MOYEAA+" + name + "-Regular")
    desc = doc.make_indirect(
        Dict(
            Type=Name.FontDescriptor,
            FontName=alias,
            Flags=4,
            FontBBox=[-250, -750, 1250, 750],
            ItalicAngle=0,
            Ascent=500,
            Descent=-500,
            CapHeight=500,
            StemV=80,
            FontFile2=stream,
        )
    )
    # One CID per input codepoint, even where several variants share one outline.
    gids = plan.old_to_new_glyph_mapping
    mapping = bytearray(2)
    widths = []
    for c in chars:
        mapping.extend(gids[font(name).get_nominal_glyph(ord(c))].to_bytes(2, "big"))
        widths.append(0 if name == "InkWood" and c in QUOTES else units(c, name == "InkWood") * 1035)
    cid = doc.make_indirect(
        Dict(
            Type=Name.Font,
            Subtype=Name.CIDFontType2,
            BaseFont=alias,
            CIDSystemInfo=Dict(Registry="Adobe", Ordering="Identity", Supplement=0),
            FontDescriptor=desc,
            CIDToGIDMap=doc.make_stream(bytes(mapping)),
            W=[1, widths],
        )
    )
    return doc.make_indirect(
        Dict(
            Type=Name.Font,
            Subtype=Name.Type0,
            BaseFont=alias,
            Encoding=Name("/Identity-H"),
            DescendantFonts=[cid],
            ToUnicode=cmap(doc, chars),
        )
    )


class Pen:
    """Convert the two decorative seal glyphs to paths, outside the text layer."""

    def __init__(self):
        self.ops = []

    def moveTo(self, p):
        self.ops.append(f"{p[0]:g} {p[1]:g} m")
        self.last = p

    def lineTo(self, p):
        self.ops.append(f"{p[0]:g} {p[1]:g} l")
        self.last = p

    def qCurveTo(self, c, p):
        a, b = [tuple((2 * x + y) / 3 for x, y in zip(c, pt)) for pt in (self.last, p)]
        self.curveTo(a, b, p)

    def curveTo(self, a, b, p):
        self.ops.append("%g %g %g %g %g %g c" % (a + b + p))
        self.last = p

    def closePath(self):
        self.ops.append("h")


def link(doc, page, rect, target):
    if "/Annots" not in page:
        page.Annots = Array()
    page.Annots.append(
        doc.make_indirect(
            Dict(
                Type=Name.Annot,
                Subtype=Name.Link,
                Rect=rect,
                Border=[0, 0, 0],
                Dest=[target.obj, Name.Fit],
            )
        )
    )


class Printer:
    def __init__(self, doc, opt):
        self.doc, self.opt = doc, opt
        # Repeated doc.pages[i] lookups can materialize the entire QPDF page list.
        self.pages = []
        self.chars = defaultdict(dict)
        self.missing, self.fallback = set(), set()
        self.cache = {}
        self.fonts = doc.make_indirect(Dict())
        self.anchors = defaultdict(list)
        self.seals = {}

    def glyph(self, c, cover=False, wood=False, quote=False):
        if (quote and c in QUOTES) or ((wood or quote) and c in WOOD):
            if not font("InkWood").get_nominal_glyph(ord(c)):
                raise ValueError("朱色句读字库不完整，请重新解压应用。")
            codes = self.chars["InkWood"]
            return "InkWood", f"{codes.setdefault(c, len(codes) + 1):04X}"
        preferred = (
            not cover
            and self.opt.face != "kai"
            and (0x3400 <= ord(c) <= 0x9FFF or 0xF900 <= ord(c) <= 0xFAFF or 0x20000 <= ord(c) <= 0x323AF)
        )
        key = c, preferred
        if key in self.cache:
            return self.cache[key]
        name = FACES[self.opt.face][1] if preferred else "InkLeaf"
        if not font(name).get_nominal_glyph(ord(c)) or c == "\ufffd":
            name = next(
                (n for n in ("InkLeaf", "InkLeafExt") if c != "\ufffd" and font(n).get_nominal_glyph(ord(c))),
                None,
            )
            if name is None:
                self.missing.add(f"U+{ord(c):04X}")
                name, c = "InkLeaf", "□"
            elif preferred:
                self.fallback.add(c)
        codes = self.chars[name]
        code = codes.setdefault(c, len(codes) + 1)
        self.cache[key] = name, f"{code:04X}"
        return self.cache[key]

    def finish(self, warnings, check):
        for name, chars in self.chars.items():
            check()
            if name.startswith("Marker"):
                self.fonts["/" + name] = self.doc.make_indirect(
                    Dict(
                        Type=Name.Font,
                        Subtype=Name.Type1,
                        BaseFont=Name.Helvetica,
                        Encoding=Name.WinAnsiEncoding,
                        ToUnicode=cmap(self.doc, chars, 2),
                    )
                )
            else:
                self.fonts["/" + name] = embed(self.doc, name, chars)
        if self.fallback:
            warnings.append(
                f"{FACES[self.opt.face][0]} 缺少 {len(self.fallback)} 种汉字，已用全字齊楷补排：{''.join(sorted(self.fallback)[:12])}。"
            )
        if self.missing:
            warnings.append(
                f"可用字库缺少 {len(self.missing)} 种字形，已标为 □，未猜补：{'、'.join(sorted(self.missing)[:16])}。"
            )

    def start(self, page, initial):
        self.page = page
        self.ops = [initial]
        page.Resources = Dict(Font=self.fonts)

    def end(self):
        data = zlib.compress("\n".join(self.ops).encode("ascii"), level=3)
        self.page.Contents = self.doc.make_stream(data, Filter=Name.FlateDecode)

    def wave(self, x, cursor, length, size):
        origin = x - .554*size
        steps = max(1, round(4*length/size))
        step = length/steps
        self.ops.append(f"q .41 G {.021*size:.4f} w {origin:.4f} {778-cursor:.4f} m")
        for j in range(steps):
            start = 778-cursor-step*j
            cx = origin + (.064 if j%2 == 0 else -.064)*size*2/3
            self.ops.append(f"{cx:.4f} {start-step/3:.4f} {cx:.4f} {start-step*2/3:.4f} {origin:.4f} {start-step:.4f} c")
        self.ops.append("S Q")

    def book_marks(self, x, r):
        hidden = set()
        cursor, index = r.y, 0
        for m in re.finditer("《([^《》]+)》", r.text):
            hidden.update((m.start(), m.end()-1))
            cursor += units(r.text[index:m.start()+1], True) * r.size * 1.035
            length = units(m[1], True) * r.size * 1.035
            self.wave(x, cursor, length, r.size)
            index = m.end()
            cursor += length + units("》", True)*r.size*1.035
        return hidden

    def draw(self, x, r, cover=False):
        x += r.offset
        if r.link is not None:
            s = r.text
            name = "Marker" + str(ord(s[0]))
            visible = ("(" + s[1:-1] + ")") if s[0] in "(（" else ("[" + s[1:-1] + "]")
            self.chars[name].update(zip(s, map(ord, visible)))
            width = (len(s) - 2) * 0.556 + (0.666 if visible[0] == "(" else 0.556)
            size = min(14, 33 / width)
            self.ops.append(
                f"q {RED} BT /{name} {size:.4f} Tf {x - size * width / 2:.4f} {778 - (r.y + r.end) / 2 - size * 0.3:.4f} Td <{visible.encode().hex()}> Tj ET Q"
            )
            self.anchors[r.link].append((self.page, (x - 18, 778 - r.end, x + 18, 778 - r.y), r.definition))
            return
        if r.wave:
            self.wave(x, r.y, r.end-r.y, r.size)
        hidden = self.book_marks(x, r) if r.wood and not r.invisible and "《" in r.text else ()
        if r.accent or r.wood:
            self.ops.append("q " + (".149 .141 .129 rg" if r.wood else RED))
        cursor = r.y

        def glyphs():
            for i,c in enumerate(r.text):
                prev = r.text[i-1] if i else ""
                wood = r.wood and use_stop(c, prev)
                name, code = self.glyph(c, cover, wood, r.quote) if not c.isspace() else ("", "")
                color = ""
                if name == "InkWood":
                    color = VERMILION if c in RED_STOPS else ".41 g"
                yield (name, color, r.invisible or i in hidden), code, advance(c, wood)

        for (name, color, invisible), group in groupby(glyphs(), lambda item: item[0]):
            start = cursor
            codes = []
            for _, code, width in group:
                codes.append(code)
                cursor += width * r.size * 1.035
            if name:
                if color or invisible:
                    self.ops.append("q " + color)
                mode = "3 Tr " if invisible else ""
                self.ops.append(
                    f"BT {mode}/{name} 1 Tf 0 {-r.size:.6f} {r.size:.6f} 0 {x:.5f} {778 - start:.5f} Tm <{''.join(codes)}> Tj ET"
                )
                if color or invisible:
                    self.ops.append("Q")
        if r.accent or r.wood:
            self.ops.append("Q")

    def stamp(self, x, label):
        self.ops.append(f"q {RED} .59 .15 .09 RG .8 w {x - 11} 669 22 44 re S")
        for j, c in enumerate(label):
            name, _ = self.glyph(c)
            f = font(name)
            if (name, c) not in self.seals:
                pen = Pen()
                f.draw_glyph_with_pen(f.get_nominal_glyph(ord(c)), pen)
                self.seals[name, c] = " ".join(pen.ops)
            scale = 15.5 / f.face.upem
            self.ops.append(
                f"q 0 {-scale:.8f} {scale:.8f} 0 {x} {707 - j * 16.0425} cm {self.seals[name, c]} f Q"
            )
        self.ops.append("Q")

    def cover(self, page, title, author, preview):
        title = self.opt.cover_title.strip() or title
        if self.opt.cover_author is not None:
            author = self.opt.cover_author.strip()
        def rgb(color):
            return " ".join(f"{v / 255:.7f}" for v in bytes.fromhex(color[1:]))

        self.start(page, "" if preview else rgb(self.opt.color) + " rg 0 0 550 778 re f")
        short = len(title) <= 3 and not author
        w, h, top = (76, 294, 94) if short else (95, 472, 79)
        paper, ink = self.opt.slip_colors
        self.ops.append(f"{rgb(paper)} rg {rgb(ink)} RG 1.8 w 54 {722 - h} {w} {h} re B")
        self.ops.append(f"{rgb(ink)} rg")
        limit = 56 + h - 24
        if author:
            size = min(25, 120 / (1.035 * units(author)))
            y = limit - size * 1.035 * units(author)
            self.draw(54 + w / 2, Run(author, y, size), True)
            limit = y - 34
        space = limit - top
        count = min(4, max(1, ceil(units(title) * 21 / space)))
        length, slot = ceil(len(title) / count), (w - 12) / count
        size = min(55, slot * 0.9, space / (max(1, length) * 1.035))
        for j in range(count):
            s = title[j * length : (j + 1) * length]
            x = 54 + w - 6 - (j + 0.5) * slot
            if short:
                for i, c in enumerate(s):
                    self.draw(x, Run(c, top + i * min(74, space / length), size), True)
            else:
                self.draw(x, Run(s, top, size), True)
        self.end()

    def leaf(self, page, leaf, title, i, plan, preview):
        index = len(plan.index)
        center, verso = 49.75, False
        section, layer = leaf.section, leaf.rail_layer
        folio = i + 1 if i < index else i - index + 1
        frame = FRAME
        if self.opt.half_rail:
            verso, section, layer, folio = plan.folded_rail(i)
            if plan.local_position is not None:
                verso, section, layer = plan.local_position % 2, leaf.section, leaf.rail_layer
            center = 550 if verso else 0
            # Only the frame changes sides; the text is never reflected.
            matrix = "-1 0 0 1 599.75 0" if verso else "1 0 0 1 -49.75 0"
            frame = f"q {matrix} cm {FRAME} Q"
        right = column_right(self.opt.half_rail, verso)
        self.start(page, frame)
        base = int(self.opt.cover)
        for j, col in enumerate(leaf.cols):
            x = right - 41 * j
            if col.stamp:
                self.stamp(x, col.layer)
            for run in col.runs:
                self.draw(x, run)
            if not preview and col.target is not None:
                if col.section is not None:
                    link(self.doc, page, [x - 20, 192, x + 20, 722], self.pages[base + col.section])
                link(
                    self.doc,
                    page,
                    [x - 20, 56, x + 20, 722 if col.section is None else 192],
                    self.pages[base + index + col.target],
                )

        def rail(s, y, size, space):
            if self.opt.vermilion and "【" in s and (quoted := quotations(s, title=True)):
                s = quoted[0]
            mid = (len(s) + 1) // 2
            split = not self.opt.half_rail and units(s) * 10 > space and len(s) > 1
            parts = [s[:mid], s[mid:]] if split else [s]
            scale = min(16 if split else size, space / (max(1, max(map(units, parts))) * 1.035))
            for x, part in zip([59, 40.5] if split else [center], parts):
                self.draw(x, Run(part, y, scale))

        rail(title, 198, 21.5, 135)
        rail(section, 350, 14, 105)
        if layer:
            self.draw(center, Run(layer, 466, 13, accent=True))
        if plan.local_position is None:
            rail(number(folio), 516, 13, 74)
        self.end()

    def navigate(self, plan, check):
        base = int(self.opt.cover)
        if len(self.anchors) != plan.pairs:
            raise ValueError("注号与注释数量不符，请核对原文或关闭智能排版。")
        markers = defaultdict(list)
        for hits in self.anchors.values():
            if len(hits) != 2 or hits[0][2] == hits[1][2]:
                raise ValueError("注号无法唯一配对，请核对原文或关闭智能排版。")
            for (page, rect, _), (target, _, _) in zip(hits, reversed(hits)):
                markers[page.objgen].append((rect, target))
        for i, leaf in enumerate(chain(plan.index, plan.content)):
            check()
            page = self.pages[i + base]
            for rect, dest in sorted(markers.get(page.objgen, ()), key=lambda m: (-m[0][0], -m[0][3])):
                link(self.doc, page, rect, dest)
            left, right = (27, 72)
            if self.opt.half_rail:
                left, right = (527.25, 550) if i % 2 else (0, 22.75)
            link(self.doc, page, [left, 440, right, 623], self.pages[base])
            link(self.doc, page, [left, 155, right, 440], self.pages[base + leaf.back])
        with self.doc.open_outline(max_depth=32) as outline:
            if base:
                outline.root.append(pdf.OutlineItem("封面", 0))
                link(self.doc, self.pages[0], [0, 0, 550, 778], self.pages[1])
            outline.root.append(pdf.OutlineItem("目錄", base))
            stack = [(0, outline.root)]
            for e in plan.entries:
                check()
                item = pdf.OutlineItem(
                    e.title + ("·" + e.sub if e.sub else ""),
                    Array([self.pages[base + len(plan.index) + e.page].obj, Name.Fit]),
                )
                while stack[-1][0] >= e.level:
                    stack.pop()
                stack[-1][1].append(item)
                stack.append((e.level, item.children))


def prepare(source, opt, check, progress, preview=False, raw=None):
    check()
    progress(0.01, "读取文档")
    raw = raw or load(source, check, preview or opt.omit_copyright)
    book = prepare_book(raw, opt.traditional, check, opt.omit_copyright)
    progress(0.15, "编排版面")
    return book, None if isinstance(book, Edition) else Layout(book, opt.smart, check, preview, opt.vermilion, opt.half_rail)


def preview_slip(book, opt, check):
    warnings = []
    with pdf.Pdf.new() as doc:
        printer = Printer(doc, opt)
        printer.cover(doc.add_blank_page(page_size=(550, 778)), short_title(book.title), book.author, True)
        printer.finish(warnings, check)
        data = BytesIO()
        doc.save(data)
        return data.getvalue(), warnings


def edition(source, dest, book, opt, preview, check):
    start = int(book.cover)
    result = Result(
        book.pages - start + int(opt.cover),
        book.entries,
        book.pairs,
        ["已识别墨叶成书，仅调整封面。换字体或标点、重排或简转繁请选原始文档。"],
        (["封面"] if opt.cover else []) + ["目录", "正文"],
        existing=True,
    )
    if not preview and book.cover == opt.cover:
        same = not opt.cover
        if opt.cover and not opt.cover_title.strip() and opt.cover_author is None:
            with pdfium.PdfDocument(source) as d:
                image = d[0].render(scale=2).to_pil()
                paper, ink = opt.slip_colors
                def matches(x, y, expected):
                    rgb = image.getpixel((2*x, 2*y))[:3]
                    return all(abs(a-b) <= 1 for a, b in zip(rgb, bytes.fromhex(expected[1:])))

                original = "".join(d[0].get_textpage().get_text_bounded().split())
                title = "".join(short_title(book.title).split())
                author = book.author or ""
                same = (original in (author + title, title + author)
                        and matches(300, 300, opt.color) and matches(60, 62, paper)
                        and matches(54, 62, ink))
        if same:
            shutil.copyfile(source, dest)
            return result
    with pdf.open(source) as original, pdf.Pdf.new() as sample:
        doc = sample if preview else original
        if preview:
            for i in (start, book.start):
                sample.pages.append(original.pages[i])
                if "/Annots" in sample.pages[-1]:
                    del sample.pages[-1].Annots
        elif not doc.allow.modify_assembly:
            raise ValueError("文档不允许增删页面，无法调整封面。")
        elif book.cover:
            with doc.open_outline(max_depth=32) as outline:
                outline.root.pop(0)
            del doc.pages[0]
        if opt.cover:
            page = doc.add_blank_page(page_size=(550, 778))
            doc.pages.insert(0, page)
            del doc.pages[-1]
            printer = Printer(doc, opt)
            printer.cover(doc.pages[0], short_title(book.title), book.author, preview)
            warnings = []
            printer.finish(warnings, check)
            if preview:
                result.slip_warnings = tuple(warnings)
            else:
                result.warnings.extend(warnings)
            if not preview:
                link(doc, doc.pages[0], [0, 0, 550, 778], doc.pages[1])
                with doc.open_outline(max_depth=32) as outline:
                    outline.root.insert(0, pdf.OutlineItem("封面", 0))
        check()
        doc.save(dest)
    return result


def preview_warnings(book, plan):
    warnings = book.warnings.copy()
    if plan.provisional is not None:
        warnings.append("超长段落已分段预览，断行和页码请以完整导出为准。")
    return warnings


def preview_leaf(source, dest, prepared, opt, i, check, warnings):
    book, plan = prepared
    if isinstance(book, Edition):
        return source, int(book.cover) + i
    index = len(plan.index)
    leaf = plan.index_leaf(i) if i < index else plan.content[i - index]
    with pdf.Pdf.new() as doc:
        printer = Printer(doc, opt)
        page = doc.add_blank_page(page_size=(550, 778))
        printer.leaf(page, leaf, short_title(book.title), i, plan, True)
        printer.finish(warnings, check)
        check()
        doc.save(dest)
    return dest, 0


def render(source, dest, prepared, opt, preview, check, progress):
    book, plan = prepared
    if isinstance(book, Edition):
        progress(0.45, "调整封面")
        return edition(source, dest, book, opt, preview, check)
    if not preview and plan.preview:
        plan = Layout(book, opt.smart, check, vermilion=opt.vermilion, half_rail=opt.half_rail)
    title = short_title(book.title)
    total = len(plan.index) + len(plan.content)
    samples = plan.samples()
    count = len(samples) if preview else total
    labels = (["封面"] if opt.cover else []) + [s for s, _ in samples]
    warnings = preview_warnings(book, plan) if preview else book.warnings.copy()
    slip_warnings = []
    with pdf.Pdf.new() as doc:
        doc.docinfo.Title = book.title
        doc.docinfo.Creator = f"{CREATOR} {VERSION}"
        if book.author:
            doc.docinfo.Author = book.author
        printer = Printer(doc, opt)
        for i in range(count + int(opt.cover)):
            check()
            printer.pages.append(doc.add_blank_page(page_size=(550, 778)))
        if opt.cover:
            slip = Printer(doc, opt) if preview else printer
            slip.cover(printer.pages[0], title, book.author, preview)
            if preview:
                slip.finish(slip_warnings, check)
        if preview:
            pages = ((i, plan.index_leaf(i) if i < len(plan.index) else plan.content[i - len(plan.index)])
                     for _, i in samples)
        else:
            pages = enumerate(chain(plan.index, plan.body_pages(check)))
        for j, (i, leaf) in enumerate(pages):
            check()
            if j % max(1, count // 100) == 0:
                progress(0.25 + 0.65 * j / count, f"写入 {j + 1} / {count} 页")
            printer.leaf(printer.pages[j + int(opt.cover)], leaf, title, i, plan, preview)
        if not preview:
            printer.navigate(plan, check)
        progress(0.92, "嵌入字形")
        printer.finish(warnings, check)
        check()
        doc.save(dest)
    return Result(total + int(opt.cover), len(plan.menu), plan.pairs, warnings, labels, slip_warnings=tuple(slip_warnings))


def export(source, folder, opt, check=lambda: None, progress=lambda *_: None, prepared=None):
    temp = folder / ("." + uuid4().hex + ".pdf")
    product = temp.with_suffix(".epub") if opt.epub else temp
    try:
        writing = (lambda value, message: progress(0.5*value, message)) if opt.epub else progress
        result = render(
            source, temp, prepared or prepare(source, opt, check, writing), opt, False, check, writing
        )
        with pdfium.PdfDocument(temp) as proof:
            if len(proof) != result.pages:
                raise ValueError("PDF 页数不符，未保存成品。")
            if opt.epub:
                fixed_epub(proof, product, opt.cover, check, progress)
        check()
        suffix = (
            ("題簽版" if opt.cover else "無封面")
            if result.existing
            else ("繁體豎排" if opt.traditional else "豎排")
        )
        stem = source.stem.encode()[:212].decode("utf-8", "ignore") + "・" + suffix
        for i in range(1, 10000):
            dest = folder / (stem + ("" if i == 1 else f" ({i})") + product.suffix)
            try:
                if os.name == "nt":
                    product.rename(dest)  # MoveFileEx without REPLACE_EXISTING
                else:
                    os.link(product, dest)
            except FileExistsError:
                continue
            result.path = dest
            return result
        raise ValueError("同名文件过多，请选择其他输出目录。")
    finally:
        temp.unlink(missing_ok=True)
        if opt.epub:
            product.unlink(missing_ok=True)
