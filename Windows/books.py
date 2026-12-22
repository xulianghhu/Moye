"""Offline importers. Lines are kept in reading order, with a zero-based body rank."""

import posixpath
import re
import subprocess
import sys
import tempfile
import time
import unicodedata
from bisect import bisect_right
from collections import defaultdict
from dataclasses import dataclass, field, replace
from functools import cache
from pathlib import Path
from urllib.parse import unquote
from zipfile import BadZipFile, ZipFile

import opencc
import pikepdf
import pypdfium2 as pdfium
from layout import GENRES, VOLUME, WORK, units
from lxml import etree as xml

KINDLE = {".mobi", ".azw", ".azw3"}
FORMATS = {".txt", ".epub", ".docx", ".pdf"} | KINDLE
CREATOR = "墨叶 · 古籍排印"
VERSION = "1.5.2"
BYLINE = re.compile(r"^(?:作者|編者|编者|主編|主编)[：:]|(?:編纂|编纂|纂修|編著|编著|主編|主编|編選|编选|校注|選注|选注|撰|著|編|编)$")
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


COPYRIGHT_TITLES = {
    "版权", "版權", "版权页", "版權頁", "版权信息", "版權信息", "版權資訊", "版权声明", "版權聲明",
    "copyright", "copyrightpage", "copyrightinformation",
}
NOTICE = re.compile(
    r"(?:版权所有|版權所有|侵[权權]必究|保留所有[权權]利|allrightsreserved)[，,。.!！、；;·©]*"
    r"(?:侵[权權]必究|翻印必究|不得翻印|保留所有[权權]利)?[。.!！]*"
    r"|(?:copyright[:：]?©?|©)(?:[12][0-9]{3}|by)[^。！？]{0,96}[。.]?"
    r"|(?:未经|未經)(?:作者|出版者|出版社|本社|版[权權]人)?(?:许可|許可|授权|授權|同意)[,，]?"
    r"(?:不得|禁止|严禁|嚴禁)[^。！？]{1,70}。?"
)
IMPRINT_FIELD = re.compile(
    r"(?:书名|書名|作者|著者|译者|譯者|编者|編者|出版(?:社|者|日期|时间|時間|发行|發行)?|发行|發行|"
    r"印刷|印次|版次|定价|定價|开本|開本|字数|字數|责任编辑|責任編輯|版[权權](?:所有者|方|人|所有)|"
    r"publisher|author|publishedby)[:：][^。！？!?]{1,80}"
)
CIP_DETAILS = re.compile(
    r"[^。！？]{1,100}出版社[，,]\d{4}(?:[.年]\d{1,2}月?)?|[（(][^。！？]{1,64}[）)]|"
    r"ⅰ[.．、].*ⅱ[.．、].*ⅲ[.．、].*|如有印装质量问题[，,][^。！？]{1,50}调换。?(?:电话[:：][0-9-]+)?"
)
CIP_FIELD = re.compile(
    r"(?:责任编辑|装帧设计|责任印制|出版发行|社\s*址|邮政编码|网\s*址|印\s*刷|经\s*销|字\s*数|开\s*本|"
    r"印\s*张|印\s*数|版\s*次|印\s*次|书\s*号|定\s*价)[\s:：]+[^。！？!?]{1,80}"
)


def compact(s):
    return "".join(s.split()).lower()


INDEX_TITLES = {"目录", "目錄", "总目录", "總目錄", "contents", "tableofcontents"}
TRANSLATION_REGISTRATION = re.compile(r"著作权合同登记号[:：]?图字[:：]?[0-9-]+号")
TRANSLATION_DETAIL = re.compile(
    r"(?:关注我们的微[博信]|意见反馈微信)[:：]@?[\w.-]{1,50}|"
    r"(?:(?:simplified|traditional)chineseeditioncopyright©?\d{4}by|thiseditionarrangedwith|through)[a-z&.,'’-]{2,140}"
)


@dataclass
class Book:
    title: str
    author: str = ""
    lines: list = field(default_factory=list)
    warnings: list = field(default_factory=list)
    images: bool = False
    omit_copyright: bool = False
    boundaries: list = field(default_factory=lambda: [0])
    copyright_starts: set = field(default_factory=set)
    excluded: set = field(default_factory=set)
    skipped: int = 0
    origins: list = field(default_factory=list)
    initial_genre: str = ""
    initial_volume: bool = False
    note_rows: set = field(default_factory=set)

    @property
    def copyright_notice(self):
        return f"已跳过 {self.skipped} 个独立版权页或章节，原文件未修改。"

    def retained(self, origin, omit):
        start = max(0, bisect_right(self.origins, origin) - 1)
        if not omit or start not in self.excluded:
            return origin
        for candidates in (range(start, len(self.lines)), range(start - 1, -1, -1)):
            for i in candidates:
                if i not in self.excluded:
                    return self.origins[i]
        raise ValueError("移除版权页后没有可排版的文字，请取消勾选。")

    def excerpt(self, anchor, omit):
        start = max(0, bisect_right(self.origins, anchor) - 1)
        while (start and not self.lines[start][1] and anchor - self.origins[start - 1] < 160
               and not (omit and start - 1 in self.excluded)):
            start -= 1
        draft = Book(self.title, self.author)
        for i in range(start - 1, -1, -1):
            text, rank = self.lines[i]
            if rank == 1:
                draft.initial_genre = GENRES.get(text, "")
                draft.initial_volume = bool(VOLUME.match(text))
                break
        budget = 1200
        for i in range(start, len(self.lines)):
            if omit and i in self.excluded:
                continue
            text, rank = self.lines[i]
            offset = anchor - self.origins[i] if i == start and not rank and anchor - self.origins[i] >= 160 else 0
            part = text[offset:offset + budget]
            if part:
                if i in self.note_rows:
                    draft.note_rows.add(len(draft.lines))
                draft.lines.append((part, rank))
                draft.origins.append(self.origins[i] + offset)
            budget -= len(part)
            if not budget or len(draft.lines) == 80:
                break
        return draft

    def remove_printed_index(self):
        i = next((i for i, (s, _) in enumerate(self.lines[:24])
                  if compact(s) in ("目录", "目錄", "contents", "tableofcontents")), None)
        if i is None:
            return
        names = []
        for j in range(i+1, min(len(self.lines), i+4098)):
            s, level = self.lines[j]
            if level and len(names) >= 2 and s == names[0]:
                headings = (t for t, rank in self.lines[j:] if rank)
                if all(name in headings for name in names):
                    def shifted(n):
                        return n if n <= i else max(i, n-(j-i))
                    self.boundaries = sorted({shifted(n) for n in self.boundaries})
                    self.copyright_starts = {shifted(n) for n in self.copyright_starts if not i <= n < j}
                    self.note_rows = {shifted(n) for n in self.note_rows if not i <= n < j}
                    del self.lines[i:j]
                return
            if len(s.encode()) > 300 or re.search("[。！？；]", s):
                return
            names.append(re.sub(r"(?:[.…·]{2,}|\s{2,})\s*[0-9０-９]+$", "", s).strip())

    def page_break(self, copyright=False):
        if not self.omit_copyright:
            return
        if self.boundaries[-1] != len(self.lines):
            self.boundaries.append(len(self.lines))
        if copyright:
            self.copyright_starts.add(len(self.lines))

    def paged_text(self, raw, level=0):
        if not self.omit_copyright or "\f" not in raw:
            return self.add(raw, level)
        for i, part in enumerate(raw.split("\f")):
            if i:
                self.page_break()
            self.add(part, level)

    def identify_copyright(self, pdf, check):
        def titled(i):
            s = self.lines[i][0]
            return len(s.encode()) < 100 and compact(s) in COPYRIGHT_TITLES

        def rights(a, b):
            if b - a > 48:
                return False
            named = titled(a) or a in self.copyright_starts
            cip = named and re.fullmatch(r"图书在版编目[（(]cip[）)]数据", compact(self.lines[a][0]))
            translation = named and any(len(s) < 240 and TRANSLATION_REGISTRATION.fullmatch(compact(s))
                                        for s, _ in self.lines[a:b])
            legal = isbn = registration = False
            fields = 0
            for i in range(a, b):
                raw = self.lines[i][0]
                if len(raw.encode()) > 480:
                    return False
                if i == a and (titled(i) or cip):
                    continue
                s = compact(raw)
                if cip and re.fullmatch(r"中国版本图书馆cip数据核字[（(]\d{4}[）)]第\d+号", s):
                    registration = True
                elif cip and CIP_DETAILS.fullmatch(s):
                    continue
                elif cip and CIP_FIELD.fullmatch(raw):
                    fields += 1
                elif NOTICE.fullmatch(s):
                    legal = True
                elif re.fullmatch(r"isbn(?:-1[03])?[:：]?[0-9][0-9x-]{8,21}", s):
                    isbn = True
                elif IMPRINT_FIELD.fullmatch(s):
                    fields += 1
                elif translation and re.fullmatch(r"(?:书\s*名|作\s*者|译\s*者|责任编辑|出版发行)\s+[^。！？!?]{1,80}", raw):
                    fields += 1
                elif translation and (TRANSLATION_REGISTRATION.fullmatch(s) or TRANSLATION_DETAIL.fullmatch(s)
                                      or (i == a + 1 and re.fullmatch(r"(?i)[a-z][a-z0-9 ,:.'’&-]{1,100} by [a-z .’'-]+", raw))):
                    continue
                elif s != compact(self.title) and not re.fullmatch(r"[0-9]{1,4}", s):
                    return False
            if cip:
                return registration and isbn and fields >= 2
            if translation:
                return legal and isbn and fields >= 2
            return (legal or isbn or fields >= 2) if named else legal and (isbn or fields >= 2)

        self.page_break()
        remove = set()
        count = 0
        for a, b in zip(self.boundaries, self.boundaries[1:]):
            check()
            if rights(a, b):
                remove.update(range(a, b))
                count += 1
            elif not pdf:
                start = a if titled(a) or a in self.copyright_starts else None
                for i in range(a + 1, b + 1):
                    if i < b and not self.lines[i][1]:
                        continue
                    if start is not None and rights(start, i):
                        remove.update(range(start, i))
                        count += 1
                    start = i if i < b and (titled(i) or i in self.copyright_starts) else None
        self.excluded, self.skipped = remove, count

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
            if not rank and len(s.encode()) < 240 and (m := re.match(r"^(#{1,6}) (.+)", s)):
                s, rank = m[2].strip(), len(m[1])
            if WORK.match(s):
                rank = 2
            elif VOLUME.match(s) or (not rank and len(s.encode()) < 240 and CHAPTER.match(s)):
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

    def parse(self, path, html=False, kindle=False):
        item = self.files.get(path)
        if item is None:
            raise ValueError(f"缺少文件：{path}")
        if item.flag_bits & 1:
            raise ValueError("文档已加密，无法提取正文。")
        self.total += item.file_size
        if self.total > 128 * MIB or item.file_size > 48 * MIB:
            raise ValueError("解压后的文本过大，请分卷处理。")
        data = self.archive.read(item)
        if kindle:
            try:
                data.decode("utf-8")
            except UnicodeDecodeError as exc:
                raise ValueError("Kindle 正文编码无效，无法可靠提取文字。") from exc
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
            return " " if k == "tab" else "\f" if attr(e, "type") == "page" else "\n"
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
        if book.omit_copyright and any(attr(n, "val") not in ("false", "0", "off")
                                       for n in p.findall("./{*}pPr/{*}pageBreakBefore")):
            book.page_break()
        book.paged_text("".join(map(collect, p)), outline(p) or styles.get(style) or heading(style))


def resolve(base, ref):
    path, _, anchor = ref.partition("#")
    path = (
        posixpath.normpath(posixpath.join(posixpath.dirname(base), unquote(path))).lstrip("/")
        if path
        else base
    )
    return unicodedata.normalize("NFC", path + ("#" + unquote(anchor) if anchor else ""))


def chapter(book, body, annotated_edition=False):
    rows, anchors, buf = [], [], []
    level, link = 0, ""
    linked_text = None
    references, previous = set(), set()
    following_style = None
    note_block = False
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
        nonlocal link, linked_text, references, previous
        s = "".join(buf).strip()
        if s:
            rows.append((s, level, tuple(anchors), link if linked_text == s else "", note_block))
            previous, references = references, set()
            anchors.clear()
        buf.clear()
        link = ""
        linked_text = None

    def walk(e, pre=False):
        nonlocal level, link, linked_text, note_block, following_style
        k = tag(e).lower()
        if k in ("head", "script", "style", "noscript", "rp") or "hidden" in e.attrib:
            return
        if k == "nav" and ("toc" in attr(e, "type").split() or attr(e, "role") == "doc-toc"):
            flush()
            if 0 < len(rows) <= 4 and compact(rows[-1][0]) in ("目录", "目錄", "contents", "tableofcontents"):
                rows.pop()
            return
        if k in ("svg", "img", "image", "object"):
            book.images = True
            return
        if k in blocks:
            flush()
        saved_note = note_block
        css = attr(e, "class")
        if k == "sup" or k == "span" and css == "sup":
            if re.fullmatch(r"\[\d{1,3}\]|[①-⑳]", text(e)):
                references.add(text(e))
        if k in blocks and (css in {"footnote", "endnote", "note"} or attr(e, "type") in {"footnote", "endnote"}
                            or annotated_edition and k == "div" and css in {"ref", "ref2"}
                            or attr(e, "role") in {"doc-footnote", "doc-endnote"}):
            note_block = True
        if k == "p":
            # A reference can restart at [1] or ① in every paragraph.
            prefix = text(e)[:12]
            matched = any(prefix.startswith(mark) for mark in previous)
            continued = following_style and css in (following_style + "-np", following_style + "-last-np")
            if matched or continued or prefix.startswith(("【集解】", "【索隐】", "【索隱】", "【正义】", "【正義】")):
                note_block = True
            if not continued or css.endswith("-last-np"):
                following_style = None
            if matched and css.endswith("-first-np"):
                following_style = css.removesuffix("-first-np")
        elif k in blocks and k.startswith("h"):
            following_style = None
        if key := attr(e, "id") or attr(e, "name"):
            anchors.append(key)
        if k == "a" and "://" not in attr(e, "href"):
            link = attr(e, "href")
            if link:
                linked_text = text(e)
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
        inline_reference = (k == "span" and css == "text-1" and not note_block and not level and not len(e)
                            and tag(e.getparent()) == "p" and "".join(buf).strip()
                            and (annotated_edition or text(e).startswith(("详《", "詳《", "见《", "見《", "旧注：", "舊注：", "按："))))
        wrap = (
            k == "rt" or inline_reference or k == "span" and css in {"note", "annotation", "jiazhu", "夹注", "夾注"}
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
        note_block = saved_note

    walk(body)
    flush()
    return rows


def kindle_book(book, path, check):
    helper = Path(__file__).with_name("KindleReader.exe" if sys.platform == "win32" else "KindleReader")
    if not helper.is_file():
        raise ValueError("缺少 Kindle 导入组件，请重新解压完整应用。")
    with path.open("rb") as source, tempfile.TemporaryFile() as result:
        check()
        with subprocess.Popen([helper], stdin=source, stdout=result, stderr=subprocess.DEVNULL,
                              creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)) as job:
            limit = time.monotonic() + 90
            try:
                while job.poll() is None:
                    check()
                    if time.monotonic() > limit:
                        raise ValueError("Kindle 解析超时，请检查文件或分卷处理。")
                    time.sleep(0.03)
            finally:
                if job.poll() is None:
                    job.kill()
        if job.returncode:
            raise ValueError({
                3: "Kindle 电子书已加密或受 DRM 保护，仅支持无 DRM 文件。",
                4: "不支持此 Kindle 变体。请使用无 DRM 的 MOBI7 或 KF8 文字书。",
                5: "Kindle 文件或解压文本过大，请分卷处理。",
                6: "无法写出 Kindle 临时文件，请检查可用空间。",
            }.get(job.returncode, "Kindle 文件损坏或结构不完整，无法读取。"))
        try:
            with ZipFile(result) as z:
                epub(book, Archive(z), check, kindle=True)
        except BadZipFile as exc:
            raise ValueError("Kindle 解析结果不完整。") from exc


def epub(book, archive, check, kindle=False):
    container = archive.parse("META-INF/container.xml")
    base = next((attr(e, "full-path") for e in nodes(container, "rootfile")), "")
    root = archive.parse(base)
    book.title = next((text(t) for t in nodes(root, "title") if text(t)), book.title)
    authors = [text(e) for e in nodes(root, "creator") if attr(e, "role", "aut") == "aut"]
    if len(authors) == 1:
        book.author = credit(authors[0])
    manifest, toc, used = {}, {}, set()
    roots, volumes = {}, {}
    pending_volume = None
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
                        key = resolve(path, href)
                        depth = 1 + sum(tag(n) == "navPoint" for n in e.iterancestors())
                        if depth == 1 and any(tag(n) == "navPoint" for n in e):
                            roots[key] = name
                        toc[key] = name, depth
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
    spine_files = set(spine)
    guide_indexes = {resolve(base, attr(ref, "href")).partition("#")[0] for ref in nodes(root, "reference")
                     if attr(ref, "type") == "toc" and attr(ref, "href")}
    commentary_styles = set()
    for path in spine:
        check()
        if path in volumes:
            pending_volume = volumes[path]
        doc = archive.parse(path, True, kindle=kindle)
        body = next(nodes(doc, "body"), None)
        if body is None:
            raise ValueError(f"EPUB 章节缺少正文：{path}")
        images = book.images
        annotated_edition = False
        if any(tag(el).startswith("h") and attr(el, "class").startswith("heading-0") for el in body):
            styles = {resolve(path, attr(el, "href")) for el in nodes(doc, "link") if attr(el, "rel") == "stylesheet"}
            if any(tag(el) == "div" and attr(el, "class") in {"ref", "ref2"} for el in body):
                commentary_styles.update(styles)
            annotated_edition = bool(styles & commentary_styles)
        rows = chapter(book, body, annotated_edition)
        if kindle:
            # A MOBI7 file can put its linked index after the prose, in the same HTML part.
            anchors = {path + "#" + anchor for row in rows for anchor in row[2]}
            for i in reversed(range(len(rows))):
                if len(rows[i][0]) >= 64 or compact(rows[i][0]) not in ("目录", "目錄", "contents", "tableofcontents"):
                    continue
                j, targets = i + 1, []
                while j < len(rows) and rows[j][3]:
                    key = resolve(path, rows[j][3])
                    target = key.partition("#")[0]
                    if not (key in anchors if target == path else target in spine_files):
                        break
                    targets.append(key)
                    j += 1
                if len(set(targets)) >= 2 and (j == len(rows) or not rows[j][3]):
                    for key, row in zip(targets, rows[i+1:j]):
                        toc.setdefault(key, (row[0], 1))
                    del rows[i:j]
            if not rows:
                used.add(path)
                continue
        labels = {compact(text(t)) for t in doc.findall("./{*}head/{*}title")}
        if path in toc:
            labels.add(compact(toc[path][0]))
        # Allow consecutive bilingual headings. Only whole-line links into the
        # spine count; prose with a note link must end the navigation block.
        named = path in guide_indexes or labels.intersection(INDEX_TITLES)
        first = next((i for i, row in enumerate(rows[:4]) if compact(row[0]) in INDEX_TITLES), None)
        if not kindle and (first is not None or named):
            begin = first if first is not None else 0
            links = begin
            while links < len(rows) and compact(rows[links][0]) in INDEX_TITLES:
                links += 1
            end = links
            targets = []
            anchors = {path + "#" + a for row in rows for a in row[2]}
            while end < len(rows) and rows[end][3]:
                key = resolve(path, rows[end][3])
                file = key.partition("#")[0]
                if not (key in anchors if file == path else file in spine_files):
                    break
                targets.append(key)
                end += 1
            if len(set(targets)) >= 2 and (first is not None or end == len(rows)):
                for key, row in zip(targets, rows[links:end]):
                    file = key.partition("#")[0]
                    if compact(rows[begin][0]) in ("总目录", "總目錄") and roots.get(key) == row[0]:
                        volumes[file] = row[0]
                    if key not in toc and file not in toc:
                        toc[key] = row[0], 1
                used.update(path + "#" + a for row in rows[begin:end] for a in row[2])
                del rows[begin:end]
                if path in toc and compact(toc[path][0]) in INDEX_TITLES:
                    used.add(path)
                if not rows:
                    used.add(path)
                    book.images = images
                    continue
        if rows:
            book.page_break("copyright-page" in attr(body, "type").split() or attr(body, "role") == "doc-copyright"
                            or bool(labels & COPYRIGHT_TITLES))
        if not rows and re.search("cover|titlepage", path, re.IGNORECASE):
            book.images = images
        # Root, cover and index may share one NCX destination. Carry the
        # volume across empty covers and removed indexes to its first text.
        if path in volumes:
            used.update(k for k in roots if k.partition("#")[0] == path)
        if rows and pending_volume:
            if rows[0][0] != pending_volume:
                book.add(pending_volume, 1)
            pending_volume = None
        file_target = 0
        if path in toc and VOLUME.match(toc[path][0]):
            file_target = next((j for j in range(min(len(rows), 6)) if VOLUME.match(rows[j][0])), 0)
        front = re.search("cover|titlepage", path, re.IGNORECASE) or (path == spine[0] and rows and rows[0][0] == book.title)
        for i, (s, rank, ids, _, note) in enumerate(rows):
            keys = [path + "#" + a for a in ids] + ([path] if i == file_target and path not in used else [])
            matches = [k for k in keys if k in toc]
            used.update(matches)
            if front and i < 6 and rank and len(s) <= 64 and BYLINE.search(s):
                book.add(s)
                continue
            if matches:
                label, depth = toc[matches[0]]
                if not rank and len(s) > max(48, len(label) + 10) and not s.startswith(label):
                    book.add(label, depth)
                else:
                    rank = depth
            start = len(book.lines)
            book.add(s, rank)
            if note:
                book.note_rows.update(j for j in range(start, len(book.lines)) if not book.lines[j][1])
            if volumes and len(book.lines) > start and book.lines[-1][1] == 1 and s != volumes.get(path):
                book.lines[-1] = book.lines[-1][0], 2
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
                book.omit_copyright = False
                legacy(book, doc, headings, check)
                return
            if creator in {CREATOR + " " + v for v in ("1.1", "1.1.1", "1.2", "1.3", "1.4", "1.5", "1.5.1", VERSION, "1.6")}:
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
                        a.get("/Subtype") == "/Link" and float(a.Rect[2]) - float(a.Rect[0]) >= 35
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
                        a.get("/Subtype") == "/Link" and float(a.Rect[2]) - float(a.Rect[0]) >= 30
                        and float(a.Rect[3]) - float(a.Rect[1]) < 150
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
                book.page_break()
                for line in parts:
                    book.add(*line)
            if blank:
                book.warnings.append(f"跳过 {len(blank)} 页无文字页面（页码：{'、'.join(blank[:8])}）。")
            book.warnings.append("按 PDF 文字层重排，请核对分栏、换行、页眉和书签位置。")


@cache
def converter():
    return opencc.OpenCC(str(Path(opencc.__file__).parent / "clib" / "share" / "opencc" / "s2t.json"))


def load(path: Path, check, inspect_copyright):
    book = Book(path.stem, omit_copyright=inspect_copyright)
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
        book.paged_text(s)
    elif ext in KINDLE:
        kindle_book(book, path, check)
    elif ext in (".epub", ".docx"):
        try:
            with ZipFile(path) as archive:
                (epub if ext == ".epub" else word)(book, Archive(archive), check)
        except BadZipFile as exc:
            raise ValueError("文档压缩包损坏或受密码保护。") from exc
    else:
        raise ValueError("只支持 EPUB、无 DRM 的 MOBI / AZW / AZW3、TXT、DOCX 和文字版 PDF。")
    if not book.lines:
        raise ValueError("未找到可提取的文字。扫描件请先做 OCR。")
    if sum(len(s.encode()) for s, _ in book.lines) >= 32 * MIB:
        raise ValueError("文档过大，请分卷处理。")
    book.remove_printed_index()
    if book.omit_copyright:
        book.identify_copyright(ext == ".pdf", check)
    offset = 0
    for s, _ in book.lines:
        book.origins.append(offset)
        offset += len(s)
    return book


def body_pages(value):
    ranges = []
    for field in value.replace("，", ",").split(","):
        m = re.fullmatch(r"\s*([0-9]{1,7})(?:\s*-\s*([0-9]{1,7}))?\s*", field)
        if not m or not 1 <= int(m[1]) <= int(m[2] or m[1]) <= 1_000_000:
            raise ValueError("请输入正文页码，例如 1,3,5-8。页码从 1 开始，范围须从小到大。")
        ranges.append((int(m[1]), int(m[2] or m[1])))
    merged = []
    for a, b in sorted(ranges):
        if merged and merged[-1][1] + 1 >= a:
            merged[-1] = merged[-1][0], max(merged[-1][1], b)
        else:
            merged.append((a, b))
    return merged


@dataclass(frozen=True)
class BodyColumns:
    start: tuple[int, int]
    end: tuple[int, int]

    @property
    def label(self):
        def name(point):
            return f"第{point[0]+1}页第{point[1]+1}列"
        return name(self.start) if self.start == self.end else f"{name(self.start)} 至 {name(self.end)}"


def remove_body_pages(raw, prepared, ranges, omit, check):
    book, plan = prepared
    columns = ranges if isinstance(ranges, BodyColumns) else None
    if columns:
        if columns.start > columns.end or any(slot not in plan.body_columns(page)
                                               for page, slot in (columns.start, columns.end)):
            raise ValueError("选区已失效，未删除。请重新选择正文列。")
        ranges = [(columns.start[0]+1, columns.end[0]+1)]
    last = ranges[-1][1]
    plan.extend(False, last - 1)
    if last > plan.ready_body:
        raise ValueError(f"页码超出范围，正文共 {plan.ready_body} 页。未删除任何内容。")
    # Match all runs in order, not by searching for a page's text or by
    # using approximate navigation offsets. Keep original (unconverted) rows.
    source = ((i, j, c) for i, (s, _) in enumerate(book.lines) for j, c in enumerate(s) if not c.isspace())
    mismatch = "该页排版与原文不能精确对应，未删除。请切回原有样式或关闭简转繁后重试。"
    cuts = defaultdict(list)
    group = 0
    for number in range(1, last + 1):
        check()
        if number > ranges[group][1]:
            group += 1
        for slot, col in enumerate(plan.content[number - 1].cols):
            point = number - 1, slot
            if columns and point > columns.end:
                break
            remove = point >= columns.start if columns else number >= ranges[group][0]
            for run in col.runs:
                for c in run.text:
                    if c.isspace():
                        continue
                    i, j, char = next(source, (None, None, None))
                    if char != c:
                        raise ValueError(mismatch)
                    if remove:
                        spans = cuts[book.origins[i]]
                        if spans and spans[-1][1] == group:
                            spans[-1][2] = j + 1
                        else:
                            spans.append([j, group, j + 1, len(book.lines[i][0])])
    if not cuts:
        raise ValueError(mismatch)
    result = replace(raw, lines=[], origins=[], excluded=set(), note_rows=set())
    position = 0
    for i, (s, rank) in enumerate(raw.lines):
        if not i % 256:
            check()
        spans = cuts.get(raw.origins[i])
        if spans:
            if len(s) != spans[0][3]:
                raise ValueError(mismatch)
            head, kept = 0, []
            for start, _, end, _ in spans:
                kept.append(s[head:start])
                head = end
            s = ("".join(kept) + s[head:]).strip()
            if not s:
                continue
        if i in raw.note_rows:
            result.note_rows.add(len(result.lines))
        if i in raw.excluded:
            result.excluded.add(len(result.lines))
        result.lines.append((s, rank))
        result.origins.append(position)
        position += len(s)
    if not result.lines or omit and len(result.excluded) == len(result.lines):
        raise ValueError("不能删除全部正文，至少保留一页内容。")
    if not result.excluded:
        result.skipped = 0
    return result


def prepare_book(raw, traditional, check, omit_copyright=False):
    if isinstance(raw, Edition):
        return raw
    book = replace(raw, lines=raw.lines.copy(), warnings=raw.warnings.copy())
    if omit_copyright and raw.skipped:
        book.note_rows = {j for j, i in enumerate(i for i in range(len(raw.lines)) if i not in raw.excluded)
                          if i in raw.note_rows}
        book.lines = [line for i, line in enumerate(raw.lines) if i not in raw.excluded]
        book.origins = [n for i, n in enumerate(raw.origins) if i not in raw.excluded]
        if not book.lines:
            raise ValueError("移除版权页后没有可排版的文字，请取消勾选。")
        book.warnings.append(raw.copyright_notice)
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


def read(path: Path, traditional, check, omit_copyright=False):
    return prepare_book(load(path, check, omit_copyright), traditional, check, omit_copyright)
