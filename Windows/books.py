"""Offline importers. Lines are kept in reading order, with a zero-based body rank."""

import posixpath
import re
import unicodedata
from collections import defaultdict
from dataclasses import dataclass, field
from functools import cache
from pathlib import Path
from urllib.parse import unquote
from zipfile import BadZipFile, ZipFile

import opencc
import pikepdf
import pypdfium2 as pdfium
from layout import units
from lxml import etree as xml

FORMATS = {".txt", ".epub", ".docx", ".pdf"}
CREATOR = "墨叶 · 古籍排印"
VERSION = "1.5"
MIB = 1024 * 1024
CHAPTER = re.compile(
    r"^(第[〇零一二三四五六七八九十百千两兩0-9]+[卷章回部篇節节]|卷[之第]?[〇零一二三四五六七八九十百千上下中0-9]+|序言$|前言$|後記$|后记$|附錄$|附录$|.{1,32}【有序】$)[^。！？；]*$"
)


def short_title(source):
    name = re.sub(r"(?i)^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}-", "", source.strip())
    name = re.sub(
        r"(?:\s*[・·_-](?:繁體豎排|繁体竖排|豎排|竖排|書籤目錄版|书签目录版|題簽版|题签版|無封面|无封面)(?:\s*\(\d+\))?)+$",
        "",
        name,
    )
    name = re.sub(
        r"(?i)\s*[\[【](?:校訂版|校订版|精校版|電子版|电子版|掃描版|扫描版|EPUB|PDF|TXT|DOCX|z-lib[^\]】]*)[\]】]$",
        "",
        name,
    ).strip()
    while name.endswith((")", "）")):
        depth = 0
        for i in range(len(name) - 1, -1, -1):
            depth += (name[i] in ")）") - (name[i] in "(（")
            if depth == 0:
                break
        if not i or depth:
            break
        name = name[:i].rstrip()
    if name.startswith("《") and name.endswith("》"):
        name = name[1:-1].strip()
    return name or source


def credit(value):
    s = "".join(value.split())
    if s not in {
        "未知",
        "作者不詳",
        "作者不详",
        "佚名",
        "不詳",
        "不详",
        "無名氏",
        "无名氏",
        "匿名",
        "作者",
    } and re.fullmatch(
        r"[\u3400-\u9fff]{2,8}(?:選注|选注|編著|编著|編選|编选|校注|譯注|译注|著|撰|編|编)?", s
    ):
        return s
    return ""


@dataclass
class Book:
    title: str
    author: str = ""
    lines: list = field(default_factory=list)
    warnings: list = field(default_factory=list)
    images: bool = False

    def add(self, raw, level=0):
        for line in raw.splitlines():
            s = line.strip().strip("\ufeff\u200b").strip()
            if not s:
                continue
            rank = level
            if s == "【有序】" and self.lines:
                prev, n = self.lines[-1]
                if n or len(prev) <= 30:
                    self.lines[-1] = prev + s, n or max(level, 1)
                    continue
            if not rank and len(s.encode()) < 240:
                if m := re.match(r"^(#{1,6}) (.+)", s):
                    s, rank = m[2].strip(), len(m[1])
                elif CHAPTER.match(s):
                    rank = 1
            if s:
                self.lines.append((s, rank))
            if len(self.lines) >= 300000:
                raise ValueError("段落过多，请分卷处理。")


@dataclass
class Edition:
    title: str
    author: str
    cover: bool
    start: int
    pages: int
    entries: int
    pairs: int


def tag(e):
    return e.tag.split("}")[-1] if isinstance(e.tag, str) else ""


def attr(e, key, default=""):
    return next((v for k, v in e.attrib.items() if k.split("}")[-1].split(":")[-1] == key), default)


def nodes(root, name):
    return root.iter("{*}" + name)


def text(e):
    return "".join(e.itertext()).strip()


class Archive:
    def __init__(self, archive):
        self.archive = archive
        self.files = {unicodedata.normalize("NFC", f.filename): f for f in archive.infolist()}
        self.total = 0
        if len(archive.infolist()) > 50000:
            raise ValueError("压缩包条目过多，请分卷处理。")

    def parse(self, path, html=False):
        item = self.files.get(path)
        if item is None:
            raise ValueError(f"缺少文件：{path}")
        if item.flag_bits & 1:
            raise ValueError("文档已加密，无法提取正文。")
        self.total += item.file_size
        if self.total > 128 * MIB or item.file_size > 48 * MIB:
            raise ValueError("解压后的文本过大，请分卷处理。")
        data = self.archive.read(item)
        if b"<!ENTITY" in data:
            raise ValueError("不支持自定义 XML 实体。")
        try:
            return xml.fromstring(
                data, xml.XMLParser(no_network=True, resolve_entities=False, remove_comments=True)
            )
        except xml.XMLSyntaxError as exc:
            if not html:
                raise ValueError(f"XML 无法解析：{path}") from exc
            return xml.fromstring(
                data, xml.HTMLParser(no_network=True, encoding="utf-8", remove_comments=True)
            )


def word(book, archive, check):
    def heading(name):
        match = re.fullmatch(r"(?:title|heading|标题|標題)([1-9]?)", name.replace(" ", "").lower())
        return int(match[1] or 1) if match else 0

    def outline(e):
        val = next((attr(n, "val") for n in e.findall("./{*}pPr/{*}outlineLvl")), "")
        return int(val) + 1 if val in "012345678" and len(val) == 1 else 0

    styles, notes = {}, {}
    if "word/styles.xml" in archive.files:
        for e in nodes(archive.parse("word/styles.xml"), "style"):
            key = attr(e, "styleId")
            styles[key] = outline(e) or heading(next((attr(n, "val") for n in nodes(e, "name")), key))
    for kind in ("footnote", "endnote"):
        path = f"word/{kind}s.xml"
        if path in archive.files:
            for e in nodes(archive.parse(path), kind):
                notes[kind + "Reference", attr(e, "id")] = "".join(t.text or "" for t in nodes(e, "t"))

    def collect(e):
        k = tag(e)
        if k == "t":
            return e.text or ""
        if k in ("br", "cr", "tab"):
            return " " if k == "tab" else "\n"
        if k in ("footnoteReference", "endnoteReference"):
            note = notes.get((k, attr(e, "id")))
            if note:
                return f"【{note}】"
            book.warnings.append(f"未定位到脚注或尾注 {attr(e, 'id')}。")
            return ""
        if k in ("pPr", "p", "del", "drawing", "pict"):
            book.images |= k in ("drawing", "pict")
            return ""
        return "".join(map(collect, e))

    for p in nodes(archive.parse("word/document.xml"), "p"):
        check()
        style = next((attr(n, "val") for n in p.findall("./{*}pPr/{*}pStyle")), "")
        book.add("".join(map(collect, p)), outline(p) or styles.get(style) or heading(style))


def resolve(base, ref):
    path, _, anchor = ref.partition("#")
    path = (
        posixpath.normpath(posixpath.join(posixpath.dirname(base), unquote(path))).lstrip("/")
        if path
        else base
    )
    return unicodedata.normalize("NFC", path + ("#" + unquote(anchor) if anchor else ""))


def chapter(book, body):
    rows, anchors, buf = [], [], []
    level, link = 0, ""
    blocks = {
        "div",
        "section",
        "article",
        "header",
        "footer",
        "aside",
        "p",
        "li",
        "dt",
        "dd",
        "blockquote",
        "pre",
        "tr",
        "td",
        "br",
        "hr",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
    }

    def flush():
        nonlocal link
        s = "".join(buf).strip()
        if s:
            rows.append((s, level, tuple(anchors), link))
            anchors.clear()
        buf.clear()
        link = ""

    def walk(e, pre=False):
        nonlocal level, link
        k = tag(e).lower()
        if (
            k in ("head", "script", "style", "noscript", "rp")
            or "hidden" in e.attrib
            or (k == "nav" and "toc" in attr(e, "type"))
        ):
            return
        if k in ("svg", "img", "image", "object"):
            book.images = True
            return
        if k in blocks:
            flush()
        if key := attr(e, "id") or attr(e, "name"):
            anchors.append(key)
        if k == "a" and "://" not in attr(e, "href"):
            link = attr(e, "href")
        saved = level
        if re.fullmatch("h[1-6]", k):
            level = int(k[1])
        elif attr(e, "role") == "heading":
            n = attr(e, "aria-level")
            level = int(n) if re.fullmatch("[1-9]", n) else 1
        if k == "aside" or "noteref" in attr(e, "type"):
            warning = "外链脚注按原书出现顺序保留，未自动合并。"
            if warning not in book.warnings:
                book.warnings.append(warning)
        wrap = (
            k == "rt" or k == "span" and attr(e, "class") in {"note", "annotation", "jiazhu", "夹注", "夾注"}
        ) and not text(e).startswith("【")
        pre |= k == "pre"

        def add(s):
            if s:
                buf.append(s if pre or not re.search(r"[\r\n\t]", s) else " ".join(s.split()))

        if wrap:
            buf.append("【")
        add(e.text)
        for child in e:
            walk(child, pre)
            add(child.tail)
        if wrap:
            buf.append("】")
        if k in blocks:
            flush()
        level = saved

    walk(body)
    flush()
    return rows


def epub(book, archive, check):
    container = archive.parse("META-INF/container.xml")
    base = next((attr(e, "full-path") for e in nodes(container, "rootfile")), "")
    root = archive.parse(base)
    book.title = next((text(t) for t in nodes(root, "title") if text(t)), book.title)
    authors = [text(e) for e in nodes(root, "creator") if attr(e, "role", "aut") == "aut"]
    if len(authors) == 1:
        book.author = credit(authors[0])
    manifest, toc, used = {}, {}, set()
    nav = ncx = None
    for e in nodes(root, "item"):
        path = resolve(base, attr(e, "href"))
        manifest[attr(e, "id")] = path
        if "nav" in attr(e, "properties").split():
            nav = path
        if attr(e, "media-type") == "application/x-dtbncx+xml":
            ncx = path
    spine = [manifest.get(attr(e, "idref")) for e in nodes(root, "itemref")]
    if not spine or not all(spine):
        raise ValueError("EPUB 阅读顺序缺失或指向不存在的章节。")
    if "META-INF/encryption.xml" in archive.files and any(
        resolve("", attr(e, "URI")) in spine
        for e in nodes(archive.parse("META-INF/encryption.xml"), "CipherReference")
    ):
        raise ValueError("EPUB 正文已加密，无法排版。")
    for path in filter(None, (ncx, nav)):
        try:
            doc = archive.parse(path, path == nav)
            if path == ncx:
                for e in nodes(doc, "navPoint"):
                    href = next((attr(n, "src") for n in e if tag(n) == "content"), "")
                    name = next((text(n) for n in e if tag(n) == "navLabel"), "")
                    if href and name:
                        toc[resolve(path, href)] = (
                            name,
                            1 + sum(tag(n) == "navPoint" for n in e.iterancestors()),
                        )
            else:
                groups = sorted(nodes(doc, "nav"), key=lambda e: "toc" not in attr(e, "type"))
                if groups:
                    for e in nodes(groups[0], "a"):
                        if attr(e, "href") and text(e):
                            toc[resolve(path, attr(e, "href"))] = (
                                text(e),
                                max(1, sum(tag(n) == "li" for n in e.iterancestors())),
                            )
        except (ValueError, xml.XMLSyntaxError) as exc:
            book.warnings.append(f"目录文件 {path} 无法读取，改用正文标题：{exc}")
    for path in spine:
        check()
        body = next(nodes(archive.parse(path, True), "body"), None)
        if body is None:
            raise ValueError(f"EPUB 章节缺少正文：{path}")
        images = book.images
        rows = chapter(book, body)
        if not rows and re.search("cover|titlepage", path, re.IGNORECASE):
            book.images = images
        start = 0
        for i, row in enumerate(rows[:4]):
            if row[0].replace(" ", "") not in ("目录", "目錄", "Contents"):
                continue
            end = i + 1
            while end < len(rows) and rows[end][3]:
                key = resolve(path, rows[end][3])
                item = toc.get(key.split("#")[0])
                toc.setdefault(key, item if item and item[0] == rows[end][0] else (rows[end][0], 1))
                end += 1
            if end > i + 2:
                for s, rank, *_ in rows[:i]:
                    if s != book.title:
                        book.add(s, rank)
                start = end
            break
        for i, (s, rank, ids, _) in enumerate(rows[start:]):
            keys = [path + "#" + a for a in ids] + ([] if i else [path])
            matches = [k for k in keys if k in toc]
            used.update(matches)
            if matches:
                label, depth = toc[matches[0]]
                if not rank and len(s) > max(48, len(label) + 10) and not s.startswith(label):
                    book.add(label, depth)
                else:
                    rank = depth
            book.add(s, rank)
    if missed := len(toc.keys() - used):
        book.warnings.append(f"有 {missed} 个原目录目标未匹配，已按可识别的正文结构重建。")


def legacy(book, doc, headings, check):
    # Glyphs in 1.0 are rotated. Reading the content stream avoids PDF viewers
    # reordering brackets, annotation numbers and punctuation by bounding box.
    first = 0
    while first < len(doc.pages) and any(
        float(a.Rect[0]) > 72 and float(a.Rect[3]) - float(a.Rect[1]) > 650
        for a in doc.pages[first].get("/Annots", [])
    ):
        first += 1
    if not first or first > min((k for k in headings if k > 0), default=-1):
        raise ValueError("无法确认旧版墨叶目录范围，请使用原始文档。")
    maps, unmatched, last = {}, 0, 0
    for pn in range(first, len(doc.pages)):
        check()
        page = doc.pages[pn]
        lanes, codes = [], {}
        for args, op in pikepdf.parse_content_stream(page, "cm Tf TJ Tj"):
            if str(op) == "cm":
                size, x, y = float(args[2]), float(args[4]), 778 - float(args[5])
            elif str(op) == "Tf":
                cmap = page.Resources.Font[args[0]].ToUnicode
                if cmap.objgen not in maps:
                    table = {}
                    for block in re.findall(rb"beginbfrange(.*?)endbfrange", cmap.read_bytes(), re.DOTALL):
                        for a, b, c in re.findall(rb"<(\w{2})>\s*<(\w{2})>\s*<(\w{4,8})>", block):
                            for j in range(int(a, 16), int(b, 16) + 1):
                                table[j] = (
                                    (int(c, 16) + j - int(a, 16))
                                    .to_bytes(len(c) // 2, "big")
                                    .decode("utf-16be")
                                )
                    maps[cmap.objgen] = table
                codes = maps[cmap.objgen]
            elif abs(x - 49.75) > 1:
                col = round((503 - x) / 41)
                if not (0 <= col <= 10 and 0 < size <= 40):
                    raise ValueError(f"第 {pn + 1} 页栏位异常，请使用原始电子书。")
                if not lanes or lanes[-1][0] != col:
                    lanes.append([col, y, y, ""])
                for part in args[0] if str(op) == "TJ" else args:
                    if isinstance(part, pikepdf.String):
                        s = "".join(codes[j] for j in bytes(part))
                    else:
                        s = " " if float(part) < -650 else ""
                    lanes[-1][3] += s
                    y += units(s) * 1.035 * size
                    lanes[-1][2] = max(lanes[-1][2], y)
        if not lanes:
            raise ValueError(f"无法还原旧版 PDF 第 {pn + 1} 页。")
        pending = list(headings[pn])
        i = 0
        while i < len(lanes):
            _, y, bottom, s = lanes[i]
            if pending:
                name, _ = pending[0]
                candidate, end = s.strip(), i + 1
                while end < len(lanes) and len(candidate) < len(name) and name.startswith(candidate):
                    candidate += lanes[end][3].strip()
                    end += 1
                if candidate == name:
                    book.lines.append(pending.pop(0))
                    i, last = end, 0
                    continue
            if (
                not book.lines
                or book.lines[-1][1]
                or y >= 90
                or (last < 645 and s[:1] not in "（(，。！？；”]")
            ):
                book.lines.append((s, 0))
            else:
                book.lines[-1] = book.lines[-1][0] + s, 0
            last, i = bottom, i + 1
        unmatched += len(pending)
    if unmatched:
        book.warnings.append(f"有 {unmatched} 个书签未与正文标题对齐，已保留原文。")


def read_pdf(book, path, check):
    try:
        doc = pikepdf.open(path)
    except (pikepdf.PasswordError, pikepdf.PdfError) as exc:
        raise ValueError("PDF 已加密或损坏，无法读取。") from exc
    with doc:
        if doc.is_encrypted or not doc.allow.extract:
            raise ValueError("PDF 已加密或禁止复制，无法提取文字。")
        with pdfium.PdfDocument(path) as pdf:
            meta = pdf.get_metadata_dict()
            book.title = meta["Title"].strip() or book.title
            creator = meta["Creator"]
            headings, roots = defaultdict(list), []
            for node in pdf.get_toc(max_depth=12):
                dest = node.get_dest()
                name = node.get_title().strip()
                if dest and name and 0 <= dest.get_index() < len(pdf):
                    headings[dest.get_index()].append((name, node.level + 1))
                    if not node.level:
                        roots.append((name, dest.get_index()))
            if creator == CREATOR and roots[:1] == [("目錄", 0)]:
                legacy(book, doc, headings, check)
                return
            if creator in {CREATOR + " " + v for v in ("1.1", "1.1.1", "1.2", "1.3", "1.4", "1.5", "1.6")}:
                cover = roots[:1] == [("封面", 0)]
                index = int(cover)
                if (
                    len(roots) < index + 2
                    or roots[index] != ("目錄", index)
                    or roots[index + 1][1] <= index
                    or not meta["Title"].strip()
                ):
                    raise ValueError("无法确认墨叶成书的目录，请使用原始文档。")
                start = roots[index + 1][1]
                # Before the first bookmark there may be unbookmarked body pages.
                while start > index + 1:
                    check()
                    if any(
                        a.get("/Subtype") == "/Link" and float(a.Rect[0]) > 72
                        and float(a.Rect[3]) - float(a.Rect[1]) > 500
                        for a in doc.pages[start - 1].get("/Annots", [])
                    ):
                        break
                    start -= 1
                count = sum(
                    not (rank > 1 and title in {"題序", "段意", "說明", "集評", "注釋"})
                    for group in headings.values()
                    for title, rank in group
                )
                ends = 0
                for i in range(start, len(pdf)):
                    check()
                    ends += sum(
                        a.get("/Subtype") == "/Link" and float(a.Rect[0]) > 72
                        for a in doc.pages[i].get("/Annots", [])
                    )
                return Edition(
                    book.title, credit(meta["Author"]), cover, start, len(pdf), count - index - 1, ends // 2
                )
            blank = []
            for i in range(len(pdf)):
                check()
                page = pdf[i]
                raw = page.get_textpage().get_text_bounded().strip()
                page.close()
                if not raw:
                    blank.append(str(i + 1))
                    continue
                parts = [(s.strip(), 0) for s in raw.splitlines()]
                offset = 0
                for name, level in headings[i]:
                    j = next((j for j in range(offset, len(parts)) if parts[j][0] == name), None)
                    if j is None:
                        parts.insert(offset, (name, level))
                        j = offset
                    else:
                        parts[j] = name, level
                    offset = j + 1
                for line in parts:
                    book.add(*line)
            if blank:
                book.warnings.append(f"跳过 {len(blank)} 页无文字页面（页码：{'、'.join(blank[:8])}）。")
            book.warnings.append("按 PDF 文字层重排，请核对分栏、换行、页眉和书签位置。")


@cache
def converter():
    return opencc.OpenCC(str(Path(opencc.__file__).parent / "clib" / "share" / "opencc" / "s2t.json"))


def read(path: Path, traditional, check):
    book = Book(path.stem)
    ext = path.suffix.lower()
    if ext == ".pdf":
        if edition := read_pdf(book, path, check):
            return edition
    elif ext == ".txt":
        if path.stat().st_size > 32 * MIB:
            raise ValueError("TXT 超过 32 MiB，请分卷处理。")
        data = path.read_bytes()
        try:
            s = data.decode("utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig")
            if "\0" in s:
                raise UnicodeError()
        except UnicodeError as exc:
            raise ValueError("请将 TXT 另存为 UTF-8 或带 BOM 的 UTF-16。") from exc
        book.add(s)
    elif ext in (".epub", ".docx"):
        try:
            with ZipFile(path) as archive:
                (epub if ext == ".epub" else word)(book, Archive(archive), check)
        except BadZipFile as exc:
            raise ValueError("文档压缩包损坏或受密码保护。") from exc
    else:
        raise ValueError("只支持 EPUB、TXT、DOCX 和文字版 PDF。")
    if not book.lines:
        raise ValueError("未找到可提取的文字。扫描件请先做 OCR。")
    if sum(len(s.encode()) for s, _ in book.lines) >= 32 * MIB:
        raise ValueError("文档过大，请分卷处理。")
    if book.images:
        book.warnings.append("检测到插图或嵌入对象，仅提取文字，图片中的字未识别。")
    if any("□" in s for s, _ in book.lines):
        book.warnings.append("原文已有 □ 占位符，已照录，未补字。")
    if traditional:
        convert = converter().convert
        book.title, book.author = convert(book.title), convert(book.author)
        for i, (s, level) in enumerate(book.lines):
            if not i % 100:
                check()
            book.lines[i] = convert(s), level
    if not any(level for _, level in book.lines):
        book.warnings.append("未识别到章节，目录仅列书名。可用「# 标题」标记 TXT 章节。")
    names = set()
    for i, (s, _) in enumerate(book.lines[:20]):
        if m := re.match(r"作者\s*[:：]\s*(.+)", s):
            role = book.lines[i + 1][0] if i + 1 < len(book.lines) else ""
            names.add(
                credit(
                    m[1]
                    + (
                        role
                        if role in ("選注", "选注", "編著", "编著", "編選", "编选", "校注", "譯注", "译注")
                        else ""
                    )
                )
            )
    if len(names) == 1:
        book.author = names.pop() or book.author
    return book
