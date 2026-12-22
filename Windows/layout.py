"""The 550 × 778 point InkLeaf grid, with origins measured from the top."""

import re
import unicodedata
from collections import Counter, defaultdict
from copy import copy
from dataclasses import dataclass, field, replace
from itertools import pairwise
from typing import NamedTuple

TOP, BOTTOM = 65, 713
LABELS = {"題序", "段意", "說明", "集評", "注釋"}
POEMS = {"詞作", "詩作", "連排詩"}
GENRES = {
    s: genre
    for genre, words in (
        ("詞", "詞 词 詞選 词选 詞集 词集 宋詞 宋词"),
        ("詩", "詩 诗 詩選 诗选 詩集 诗集 唐詩 唐诗"),
        ("文", "文 散文 古文 文選 文选"),
    )
    for s in words.split()
}
MARK = re.compile(
    r"\[[0-9]{1,3}\]|\([0-9]{1,3}\)|〔[0-9]{1,3}〕|［[0-9]{1,3}］|（[0-9]{1,3}）|【[0-9]{1,3}】"
)
NO_START = "，。！？；：、）】》”’〕〉〗」』,.;:?!"
NO_END = "（【《“‘〔〈〖「『"
WIDTHS = dict.fromkeys("【】（）()《》〈〉「」『』“”‘’〔〕〖〗：,.:;·．", 730 / 1024)
WIDTHS.update(dict.fromkeys("，。、", 320 / 1024))
QUOTES = frozenset("「」『』“”‘’﹁﹂﹃﹄〝〞〟«»‹›\"'＂＇")
RED_STOPS = {c: value / 1024 for group, value in (
    ("。｡．﹒︒.！﹗︕!？﹖︖?", 176), ("，﹐︐,", 200), ("、､﹑︑", 168), ("：﹕︓:；﹔︔;", 232),
) for c in group}
WOOD_NO_START = NO_START + "".join(RED_STOPS)
WOOD = RED_STOPS | {c: value / 1024 for group, value in (
    ("…—", 528), ("《》", 288),
    ("【】（）()〔〕", 352),
) for c in group}
WOOD_WIDTHS = WIDTHS | WOOD
NUM = "[〇零一二三四五六七八九十百千兩两0-9０-９]"
WORK = re.compile(rf"^卷\s*{NUM}+\s*[_＿－-]\s*{NUM}+\s*【")
VOLUME = re.compile(rf"^(?:第\s*{NUM}+\s*卷|卷[之第]?\s*(?:{NUM}|[上中下])+)(?:$|[\s：:·]+[^。！？；]{{1,40}}$)")


def use_stop(c, previous):
    return not (c in ".,:;!?" and previous.isascii() and previous.isalnum())


def advance(c, wood, previous=""):
    widths = WOOD_WIDTHS if wood and use_stop(c, previous) else WIDTHS
    return widths.get(c, 1)


def units(s, wood=False):
    if not wood:
        return sum(WIDTHS.get(c, 1) for c in s)
    return sum(advance(c, True, s[i-1] if i else "") for i, c in enumerate(s))


def number(n):
    digits = "〇一二三四五六七八九"
    if n < 10 or n >= 100:
        return "".join(digits[int(d)] for d in str(n))
    return (digits[n // 10] if n >= 20 else "") + "十" + (digits[n % 10] if n % 10 else "")


def numeral(raw):
    if not raw.isdecimal():
        return raw
    n = int(raw)
    text, zero = "", False
    for power, unit in ((1000, "千"), (100, "百"), (10, "十"), (1, "")):
        d = n // power % 10
        if not d:
            zero = bool(text)
            continue
        if zero:
            text += "零"
            zero = False
        if not (power == 10 and d == 1 and not text):
            text += number(d)
        text += unit
    return text or "零"


HAN = r"\u3400-\u9fff\uf900-\ufaff\U00020000-\U000323af"
SERIAL = r"([0-9０-９]{1,4}|[〇零一二三四五六七八九十百千兩两]+)"
IMPRINT = re.compile(
    rf"卷\s*{SERIAL}\s*[_＿－-]\s*{SERIAL}\s*【([^【】]+)】\s*([{HAN}][{HAN}\ue000-\uf8ffa-zA-Z0-9]{{0,9}})?"
)


@dataclass
class Imprint:
    prefix: str
    title: str
    byline: str
    label: str

    @classmethod
    def parse(cls, text, links):
        match = IMPRINT.fullmatch(text)
        if not match or not match[3].strip() or any(m[0] in links for m in MARK.finditer(text)):
            return None
        vol, item, title, author = match.groups("")
        label = f"卷{numeral(vol)}·{numeral(item)}　{title}" + ("　" + author if author else "")
        return cls(text[:match.start(3)], title, author, label)


def couplets(s):
    if len(s) < 24 or "【" in s or "（" in s:
        return []
    lines = re.findall(r"[^，。！？；]{5,7}[，。！？；]", s)
    if (
        len(lines) >= 4
        and not len(lines) % 2
        and len(lines[0]) in (6, 8)
        and all(len(x) == len(lines[0]) for x in lines)
        and "".join(lines) == s
    ):
        return [a + b for a, b in zip(lines[::2], lines[1::2])]
    return []


@dataclass
class Article:
    title: str = ""
    level: int = 0
    genre: str = ""
    volume: str = ""
    body: list = field(default_factory=list)
    links: dict = field(default_factory=dict)
    volume_work: bool = False
    imprint: Imprint | None = None
    origin: int = 0
    byline: str = ""
    inline_author: bool = False
    structured_notes: bool = False

    def clean(self, s):
        return MARK.sub(lambda m: "" if m[0] in self.links else m[0], s).strip() if self.links else s


def pair_notes(parts, check):
    pending, splits = defaultdict(list), defaultdict(list)
    count = 0

    def match(name, hits):
        nonlocal count
        if len(hits) != 2 or not hits[0][3] or not hits[1][4]:
            return False
        a, b = hits[0][0], hits[1][0]
        if name in parts[a].links or name in parts[b].links:
            return False
        parts[a].links[name] = parts[b].links[name] = count
        splits[b, hits[1][1]].append(hits[1][2])
        count += 1
        return True

    for i, art in enumerate(parts):
        check()
        local = defaultdict(list)
        for j, (s, _) in enumerate([(art.title, "")] + art.body, -1):
            for m in MARK.finditer(s):
                left, right = m.span()
                define = (
                    j >= 0
                    and (left == 0 or s[left - 1] in "。！？）”」』")
                    and right < len(s)
                    and s[right] not in "，。；？！、"
                )
                local[m[0]].append((i, j, left, j < 0 or left > 0, define))
        for name, hits in local.items():
            if not match(name, hits):
                pending[name].extend(hits)
    for name, hits in pending.items():
        if len(hits) == 2:
            a, b = hits[0][0], hits[1][0]
            if b > a and (
                parts[b].title in {"註釋", "注釋", "注释", "尾注", "註解", "注解"}
                or all(x.level > 1 and not x.genre for x in parts[a + 1 : b + 1])
            ):
                match(name, hits)
    for i, art in enumerate(parts):
        body = []
        for j, (s, kind) in enumerate(art.body):
            offsets = sorted(splits.get((i, j), [])) + [len(s)]
            if offsets[0]:
                body.append((s[: offsets[0]], kind))
            body.extend((s[a:b], "注釋") for a, b in pairwise(offsets))
        art.body = body
    return count


def explicit(s):
    if s.startswith(("——", "原注：")):
        return "出處"
    for label, terms in (
        ("說明", "說明 说明 賞析 赏析 解說 解说"),
        ("集評", "集評 集评 評語 评语"),
        ("題序", "題序 题序 小序"),
        ("段意", "段意"),
        ("注釋", "注釋 註釋 注释"),
    ):
        stem = s.lstrip("【〔")
        for term in terms.split():
            if stem == term or stem.startswith(term) and stem[len(term)] in "：:】〕":
                return label
    return ""


def classify(art):
    started = after = False
    poem = art.genre in {"詞", "詩"}
    last = max((i for i, (s, k) in enumerate(art.body) if k != "注釋" and s != art.clean(s)), default=0)
    prev, body = "", []
    for i, (s, kind) in enumerate(art.body):
        p = art.clean(s)
        ref = p != s
        cite = all(c in p[:42] for c in "《》：")
        if kind == "注釋":
            after = True
        elif label := explicit(s):
            kind = label
        elif prev == "注釋" and art.links and not ref and not poem and not art.structured_notes:
            kind = "注釋"
        elif poem and not after:
            punct = bool(re.search("[，。！？；]", p))
            if (not i and len(p) <= 18 and not punct and len(art.body) > 1 and not
                    (len(p) in (4, 5, 7) and len(re.split("[，。！？；]", art.body[1][0], 1)[0]) == len(p))):
                kind = "小題"
            elif (
                not i
                and len(art.body) > 1
                and (
                    art.clean(art.title).endswith("序")
                    or p.endswith(
                        ("此詞。", "此词。", "此詩。", "此诗。", "時作。", "时作。", "為作。", "为作。")
                    )
                )
            ):
                kind = "題序"
            elif started and (
                cite or art.links and not ref and (len(p) > 26 or p.startswith(("這首", "这首")))
            ):
                kind = "集評" if cite else "說明"
            elif ref or len(p) < 240 and punct:
                kind, started = art.genre + "作", True
        elif art.genre == "文" and art.links:
            if not ref and (
                p.startswith(("以上", "此段", "末記", "末记")) or p.endswith(("結束全篇。", "结束全篇。"))
            ):
                kind = "段意"
            elif ref or i < last:
                kind, started = "原文", True
            elif cite or prev == "集評":
                kind = "集評"
            elif started and len(p) > 50:
                kind = "說明"
        elif after and art.links:
            if cite or prev == "集評":
                kind = "集評"
            elif prev != "注釋":
                kind = "說明"
        if not kind and not art.genre and couplets(p):
            kind = "詩作"
        if kind in {"出處", "說明", "集評"}:
            after = True
        if kind in POEMS and "——" in s:
            a, _, b = s.partition("——")
            body.extend([(a, kind), ("——" + b, "出處")])
            after = True
        elif kind == "詞作":
            body.extend((v, kind) for v in s.split())
        else:
            body.append((s, kind))
        prev = kind
    art.body = body


def join_verse(body):
    # Require a metrical run, not just short lines or punctuation. Preserve
    # separately marked material and never look across a work boundary.
    result = []
    start = meter = phrases = 0

    def finish(end):
        nonlocal start, meter, phrases
        if phrases >= 4 and any("，" in s for s, _ in body[start:end]):
            result.append(("".join(s for s, _ in body[start:end]), "連排詩"))
        else:
            result.extend(body[start:end])
        start, meter, phrases = end, 0, 0

    for i, (s, kind) in enumerate(body):
        parts = re.split("[，。！？；]", s)
        width = len(parts[0])
        if (kind not in ("", "詩作") or len(parts) == 1 or width not in (4, 5, 7)
                or len(parts[-1]) > 1 or any(len(part) != width for part in parts[:-1])
                or re.search(r"[^，。！？；□\u3400-\u9fff\uf900-\ufaff\U00020000-\U000323af]", s)):
            finish(i)
            result.append((s, kind))
            start = i + 1
            continue
        if meter != width:
            finish(i)
        meter = width
        phrases += len(parts) - 1
        if parts[-1]:
            finish(i + 1)
    finish(len(body))
    return result


def articles(book, smart, check, wood=False):
    parts = []
    for i, (s, level) in enumerate(book.lines):
        origin = book.origins[i] if book.origins else 0
        if level:
            parts.append(Article(s, level, origin=origin))
        else:
            if not parts:
                parts.append(Article(origin=origin))
            note = i in book.note_rows
            parts[-1].structured_notes |= note
            parts[-1].body.append((s, "注釋" if note else ""))
    if not smart:
        return parts, 0
    result, genre, parent, nested = [], book.initial_genre, int(bool(book.initial_genre)), False
    for i, a in enumerate(parts):
        prev = result[-1] if result else None
        if VOLUME.match(a.title) or (not i and a.title == book.title and len(parts) > 1 and VOLUME.match(parts[1].title)):
            genre, parent = "", 0
        elif a.title in GENRES:
            genre, parent, nested = GENRES[a.title], a.level, False
        elif parent:
            if (
                (nested and a.level <= parent)
                or a.title in {"序", "前言", "後記", "后记", "跋", "索引"}
                or a.title.startswith(("附錄", "附录"))
            ):
                genre, parent = "", 0
            elif prev and prev.title in GENRES and a.level > parent:
                nested = True
        a.genre = genre
        if prev and not prev.body and a.level and not VOLUME.match(a.title) and not WORK.match(a.title):
            if prev.title in GENRES and a.title not in GENRES:
                a.volume = result.pop().title
            elif MARK.fullmatch(prev.title):
                a.title, a.level, a.volume = result.pop().title + a.title, prev.level, prev.volume
            elif genre == "詞" and a.level > 1 and MARK.search(prev.title) and len(a.title) <= 16:
                a.body.insert(0, (a.title, ""))
                a.title, a.level, a.volume = result.pop().title, prev.level, prev.volume
        if parent and a.title not in GENRES:
            a.level = max(a.level, parent + 1)
        result.append(a)
    count = pair_notes(result, check)
    in_volume = book.initial_volume
    for a in result:
        check()
        if a.level == 1:
            in_volume = bool(VOLUME.match(a.title))
        if in_volume and not a.genre and WORK.match(a.title):
            a.volume_work = True
            if "】" not in a.title and a.body and not a.body[0][1] and len(a.body[0][0]) <= 120:
                if Imprint.parse(a.title + a.body[0][0], a.links):
                    a.title += a.body.pop(0)[0]
            edition = Imprint.parse(a.title, a.links)
            if wood:
                a.imprint = edition
            if edition and edition.byline:
                a.byline, a.inline_author = edition.byline, True
        classify(a)
        if a.volume_work and "】" in a.title:
            a.body = join_verse(a.body)
        if (not a.inline_author and a.title and len(a.body) > 1 and a.body[0][1] in ("", "小題")
                and (a.volume_work or a.genre in ("詞", "詩") or not a.genre and any(k in POEMS for _, k in a.body))):
            name = a.body[0][0]
            labelled = re.fullmatch(rf"(?:作者|詞|词|詩|诗)[：:]\s*[{HAN}]{{2,8}}", name)
            short = re.fullmatch(rf"[{HAN}]{{2,3}}", name) and len(re.split("[，。！？；]", a.body[1][0], maxsplit=1)[0]) != len(name)
            if labelled or short and (a.volume_work or any(k in POEMS for _, k in a.body)):
                a.byline = name
    return result, count


@dataclass(slots=True)
class Run:
    text: str
    y: float
    size: float
    offset: float = 0
    link: int | None = None
    definition: bool = False
    accent: bool = False
    wood: bool = False
    invisible: bool = False
    quote: bool = False
    wave: bool = False

    @property
    def end(self):
        if self.quote:
            return self.y
        return self.y + (
            units(self.text, self.wood) * self.size * 1.035 if self.link is None else max(17, self.size * 0.68)
        )


def column_right(half_rail, verso):
    return (506.75 if verso else 453.25) if half_rail else 503


@dataclass(slots=True)
class Column:
    runs: list = field(default_factory=list)
    layer: str = ""
    stamp: bool = False
    target: int | None = None
    section: int | None = None
    page_label: bool = False


@dataclass
class Page:
    section: str
    cols: list = field(default_factory=list)
    back: int = 0
    saved_layer: str = ""
    origin: int = 0

    @property
    def rail_layer(self):
        return self.saved_layer or next((col.layer for col in self.cols if col.layer), "")


@dataclass
class Entry:
    title: str
    level: int
    page: int
    sub: str = ""
    hidden: bool = False


def tokens(s):
    pairs = dict(zip("【（(〔", "】）)〕"))
    start, stack = 0, []
    for i, c in enumerate(s):
        if c in pairs:
            if not stack:
                left = i
            stack.append(pairs[c])
        elif stack and c == stack[-1]:
            stack.pop()
            if not stack:
                if left > start:
                    yield s[start:left], False
                yield s[left : i + 1], True
                start = i + 1
    if start < len(s):
        yield s[start:], False


def title_note(part):
    return part.startswith("【") and len(part) > 2 and not (part[1:-1].isascii() and part[1:-1].isdigit())


def quotations(s, title=False):
    brackets = title and "【" in s and not WORK.match(s)
    if not brackets and QUOTES.isdisjoint(s):
        return None
    hidden, pending = set(), {}
    if brackets:
        start = 0
        for part, note in tokens(s):
            if note and title_note(part):
                hidden.update((start, start+len(part)-1))
            start += len(part)

    def word(i):
        return 0 <= i < len(s) and s[i].isalnum() and not re.fullmatch(rf"[{HAN}]", s[i])

    for i,c in enumerate(s):
        if c not in QUOTES or (c in "'’＇" and word(i-1) and word(i+1)):
            continue
        if c in "\"'＂＇":
            if c in pending:
                hidden.update((pending.pop(c), i))
            elif not word(i-1):
                pending[c] = i
        elif c != "’" or not word(i-1) or "‘" in pending:
            if c == "‘":
                pending[c] = i
            if c == "’":
                pending.pop("‘", None)
            hidden.add(i)
    if not hidden:
        return None
    marks, visible = defaultdict(list), []
    for i,c in enumerate(s):
        if i in hidden:
            marks[len(visible)].append(c)
        else:
            visible.append(c)
    return "".join(visible), marks


def restore_quotes(rows, marks):
    # Reinsert searchable, zero-advance text only after breaking the visible text.
    pending = iter(marks)
    at = next(pending)
    offset = 0
    for row in rows:
        runs = []
        for run in row.runs:
            stop = offset + len(run.text)
            while at is not None and at <= stop:
                if at > offset:
                    head = replace(run, text=run.text[:at-offset])
                    runs.append(head)
                    run = replace(run, text=run.text[at-offset:], y=head.end)
                    offset = at
                runs.append(Run("".join(marks[at]), run.y, run.size, run.offset, invisible=True, quote=True))
                at = next(pending, None)
            if run.text:
                runs.append(run)
            offset = stop
        row.runs = runs
    return rows


def heading(s, level, index=False, limit=BOTTOM, wood=False):
    quoted = quotations(s) if wood else None
    if quoted:
        s, marks = quoted
        if not s:
            return restore_quotes([Column([Run("", TOP, 28)])], marks)
    y = TOP if level == 1 else (157 if index else 96)
    size = 30 if level == 1 else (26 if index else 28)
    parts = [(s, False)] if WORK.match(s) else list(tokens(s))
    parts = [(t[1:-1], note, True) if wood and note and title_note(t) else (t, note, False) for t,note in parts]
    total = sum(units(t, wood and note) * (0.55 if note else 1) for t, note, _ in parts)
    size = max(18, min(size, (limit - y) / (max(1, total) * 1.035)))
    rows, cursor = [Column()], y
    for t, note, bare in parts:
        sz = size * (0.55 if note else 1)
        styled = wood and note
        length = units(t, styled) * sz * 1.035
        if note and length <= limit - y and cursor + length > limit + 0.01:
            rows.append(Column())
            cursor = y
        if bare:
            rows[-1].runs.append(Run("【", cursor, sz, invisible=True, quote=True))
        pos, start = cursor, 0
        for i, c in enumerate(t):
            step = advance(c, styled, t[i-1] if i else "") * sz * 1.035
            if cursor + step > limit + 0.01:
                if i > start:
                    rows[-1].runs.append(Run(t[start:i], pos, sz, wood=styled))
                rows.append(Column())
                pos, cursor, start = y, y, i
            cursor += step
        rows[-1].runs.append(Run(t[start:], pos, sz, wood=styled))
        if bare:
            rows[-1].runs.append(Run("】", cursor, sz, invisible=True, quote=True))
    return restore_quotes(rows, marks) if quoted else rows


def index_label(s, subtitle, wood):
    quoted = quotations(s, title=True) if wood else None
    if quoted:
        s, marks = quoted
    size = min(17 if subtitle else 28, (144 if subtitle else 420) / (max(1, units(s, wood)) * 1.035))
    run = Run(s, 438 if subtitle else 114, size, wood=wood)
    return restore_quotes([Column([run])], marks)[0].runs if quoted else [run]


def prose(s, continued=False, running_verse=False, wood=False, filtered=False):
    if wood and not filtered and (quoted := quotations(s)):
        visible, marks = quoted
        rows = prose(visible, continued, running_verse, wood, True) if visible else [Column([Run("", TOP, 28)])]
        return restore_quotes(rows, marks)
    if not continued and not running_verse and (pairs := couplets(s)):
        return [c for p in pairs for c in prose(p, wood=wood, filtered=filtered)]
    no_start = WOOD_NO_START if wood else NO_START
    size = 28 if running_verse else 29.5
    pitch = size * 1.035
    parts = list(tokens(s))
    count = sum(sum(not unicodedata.category(c).startswith("P") for c in t) if wood and note else len(t)
                for t, note in parts)
    cursor = TOP if continued or running_verse or count <= 24 and "【" not in s and "（" not in s else TOP + pitch
    layer = "詩作" if running_verse else ""
    rows, col = [], Column(layer=layer)

    def flush():
        nonlocal cursor, col
        if col.runs:
            rows.append(col)
        col, cursor = Column(layer=layer), TOP

    for index, (t, note) in enumerate(parts):
        if note:
            following = parts[index + 1][0] if index + 1 < len(parts) else ""
            reserve = 0
            for c in following:
                if c not in no_start:
                    break
                reserve += units(c, wood) * pitch
            groups = list(gloss_atoms(t, wood))
            for j, pair in enumerate(groups):
                h = height(pair, size, wood)
                if cursor + h + (reserve if j + 1 == len(groups) else 0) > BOTTOM:
                    flush()
                col.runs.extend(pair.at(cursor))
                cursor += h
            continue
        i = 0
        while i < len(t):
            j, used = i, 0
            while j < len(t):
                step = advance(t[j], wood, t[j-1] if j > i else "") * pitch
                if cursor + used + step > BOTTOM:
                    break
                used += step
                j += 1
            if j == i:
                flush()
                continue
            if j < len(t):
                def forbidden(k):
                    return t[k] in no_start or t[k - 1] in NO_END or (wood and t[k] in "…—" and t[k-1] == t[k])

                while j > i + 1 and forbidden(j):
                    j -= 1
                if j == i + 1 and col.runs and forbidden(j):
                    flush()
                    continue
            col.runs.append(Run(t[i:j], cursor, size, wood=wood))
            cursor = col.runs[-1].end
            i = j
            if i < len(t):
                flush()
    flush()
    return rows


class Gloss(NamedTuple):
    text: str
    runs: list[Run]

    def at(self, y):
        return [replace(r, y=r.y+y) for r in self.runs]


def gloss_atoms(text, wood=False):
    # Balance visible characters, but keep source ranges for PDF reading order.
    hidden = [wood and unicodedata.category(c).startswith("P") for c in text]
    visible = [i for i, hide in enumerate(hidden) if not hide]
    if not visible:
        yield Gloss(text, [Run(text, 0, 14, invisible=True, quote=True)])
        return
    titles = set()
    if wood:
        for match in re.finditer("《([^《》]+)》", text):
            titles.update(range(*match.span(1)))

    def boundary(n):
        return 0 if n == 0 else len(text) if n == len(visible) else visible[n]

    def line(start, stop, x):
        runs, y = [], 0
        while start < stop:
            hide, wave = hidden[start], start in titles
            end = start+1
            while end < stop and hidden[end] == hide and (end in titles) == wave:
                end += 1
            run = Run(text[start:end], y, 14, x, wood=wood, invisible=hide, quote=hide, wave=wave and not hide)
            runs.append(run)
            y, start = run.end, end
        return runs

    def legal(j):
        return wood or j == len(text) or (text[j] not in NO_START + ")" and text[j - 1] not in NO_END + "(")

    i = 0
    while i < len(visible):
        end = min(len(visible), i + 60)
        while end > i + 2 and not legal(end):
            end -= 1
        mid = (i + end + 1) // 2
        choices = range(max(i + 1, end - 36), min(end, i + 37))
        split = min(filter(legal, choices), key=lambda j: abs(j - mid), default=end if end - i <= 36 else mid)
        lo, mid, hi = boundary(i), boundary(split), boundary(end)
        yield Gloss(text[lo:hi], line(lo, mid, 0 if mid == hi else 8.1) + line(mid, hi, -8.1))
        i = end


def atoms(s, links, glosses=False, wood=False):
    result, start = [], 0

    def add(text):
        if glosses:
            for part, note in tokens(text):
                result.extend(gloss_atoms(part, wood) if note else part)
        else:
            result.extend(text)

    for m in MARK.finditer(s):
        if m[0] in links:
            add(s[start : m.start()])
            result.append(m[0])
            start = m.end()
    add(s[start:])
    return result


def height(c, size, wood=False, previous=""):
    if isinstance(c, Gloss):
        end = max(r.end for r in c.runs)
        return end + (2 if wood else 1) if end else 0
    return max(17, size * 0.68) if len(c) > 1 else advance(c, wood, previous) * size * 1.035


def flow(a, links, kind, size, first, normal=TOP, stamp=False, wood=False, filtered=False):
    if wood and not filtered:
        quoted = quotations("".join(c.text if isinstance(c, Gloss) else c for c in a), title=kind == "小題")
        if quoted:
            visible, marks = quoted
            filtered_atoms = atoms(visible, links, any(isinstance(c, Gloss) for c in a), wood=True)
            rows = (flow(filtered_atoms, links, kind, size, first, normal, stamp, True, True)
                    if visible else [Column([Run("", first, size)], layer=kind)])
            return restore_quotes(rows, marks)
    # Minimise bad breaks over the whole stanza, rather than leaving a short tail.
    n, poem = len(a), kind in POEMS
    cuts, scores = [0] * n, [0] * (n + 1)
    heights = [height(c, size, wood, a[i-1][-1] if i and isinstance(a[i-1], str) else "") for i,c in enumerate(a)]
    no_start = WOOD_NO_START if wood else NO_START
    for i in range(n - 1, -1, -1):
        space, h, best = BOTTOM - (normal if i else first), 0, float("inf")
        for j in range(i, n):
            h += heights[j]
            if h > space + 0.01:
                break
            end, c = j + 1, a[j].text[0] if isinstance(a[j], Gloss) else a[j][0]
            if end < n and ((isinstance(a[end], str) and (len(a[end]) > 1 or a[end] in no_start))
                            or (isinstance(a[j], str) and c in NO_END)):
                continue
            if wood and end < n and c in "…—" and a[end] == c:
                continue
            penalty = (
                0
                if end == n or c in "。！？；"
                else ((1 if poem else 0.32) if c in "，、：" else (25 if poem else 0.85))
            )
            if poem:
                ragged = ((h - 480) / 225) ** 2
            elif end == n:
                ragged = 3 if i and h < size * 3 else 0
            else:
                ragged = 0.09 * ((space - h) / size) ** 2
            cost = scores[end] + penalty + ragged + (1.65 if poem else 4)
            if cost < best:
                best, cuts[i] = cost, end
        if not cuts[i]:
            cuts[i], best = i + 1, scores[i + 1] + 100
        scores[i] = best
    rows, i = [], 0
    while i < n:
        row = Column(layer=kind, stamp=not i and stamp)
        end, y = cuts[i], normal if i else first
        while i < end:
            start = i
            i += 1
            if isinstance(a[start], Gloss):
                row.runs.extend(a[start].at(y))
                y += heights[start]
                continue
            if len(a[start]) == 1:
                while i < end and len(a[i]) == 1:
                    i += 1
            r = Run(
                "".join(a[start:i]),
                y,
                size,
                link=links.get(a[start]),
                definition=kind == "注釋" and not start,
                wood=wood,
            )
            row.runs.append(r)
            y = r.end
        rows.append(row)
    return rows


def compose(art, check, prev="", carry=None, wood=False):
    cols = [carry] if carry else []
    links = art.links
    author = art.byline if art.title else ""
    limit = BOTTOM - (30 + units(author)*17*1.035 if author else 0)
    if art.title:
        if edition := art.imprint:
            cols = heading(edition.title, art.level, limit=limit-10, wood=True)
            length = units(edition.prefix) * 1.035
            small = min(8, 30/length)
            cols[0].runs.insert(0, Run(edition.prefix, 96-length*small, small, invisible=True))
            cols[-1].runs.append(Run("】", cols[-1].runs[-1].end, 8, invisible=True))
        elif art.genre or art.clean(art.title) != art.title:
            tag = art.title.endswith("【有序】")
            raw = art.title[:-4] if tag else art.title
            marked = quotations(raw, title=True) if wood else None
            a = atoms(marked[0] if marked else raw, links)
            y = max(128, TOP + units(art.volume) * 24 + 16) if art.volume else 92
            size = 31
            hidden = quotations("【有序】", title=True) if wood and tag else None
            label = Run(hidden[0] if hidden else "【有序】", 0, 16.5, wood=wood)
            while size > 18 and sum(height(c, size) for c in a) > limit - y - (label.end if wood else 66) * tag:
                size -= 0.5
            cols = flow(a, links, "", size, y, wood=wood, filtered=wood)
            if marked:
                cols = restore_quotes(cols or [Column([Run("", y, size)])], marked[1])
            if tag:
                label.y = cols[-1].runs[-1].end if cols else y
                if not cols or label.end > BOTTOM:
                    cols.append(Column())
                    label.y = y
                cols[-1].runs.extend(restore_quotes([Column([label])], hidden[1])[0].runs if hidden else [label])
            if art.volume:
                cols[0].runs.insert(0, Run(art.volume, TOP, 23, accent=True))
        else:
            title = art.title.removesuffix(author) if art.inline_author else art.title
            cols = heading(title, art.level, limit=limit, wood=wood)
        if author:
            last = cols[-1].runs[-1]
            if last.end > limit and last.link is None and len(last.text) > 2:
                tail = replace(last, text=last.text[-2:], y=96)
                last.text = last.text[:-2]
                cols.append(Column([tail]))
            y = cols[-1].runs[-1].end
            if y > limit:
                cols.append(Column())
                y = 72
            cols[-1].runs.append(Run(author, y+24, 17))
    for j, (s, kind) in enumerate(art.body):
        check()
        stamp = kind in LABELS and prev != kind
        prev = kind
        if not j and author and not art.inline_author:
            continue
        if kind == "連排詩" or not kind and art.clean(s) == s:
            cols.extend(prose(s, running_verse=kind == "連排詩", wood=wood))
            continue
        if wood and kind in ("", "詩作", "詞作", "原文") and any(c in s for c in "【（(〔"):
            mixed = atoms(s, links, glosses=True, wood=wood)
            if any(isinstance(c, Gloss) for c in mixed):
                size = 28 if kind in POEMS else 29.5
                y = TOP + (11 if kind == "詞作" else 0)
                cols.extend(flow(mixed, links, kind, size, y + (0 if kind == "詩作" else size), y, wood=wood))
                continue
        # Match straight quotes across verse lines before dividing the stanza.
        quoted = quotations(s) if wood and kind == "詩作" else None
        a = atoms(quoted[0] if quoted else s, links)
        if kind == "小題" and cols:
            y = cols[-1].runs[-1].end + 24
            if y + sum(height(c, 20) for c in a) <= BOTTOM:
                cols[-1].runs.extend(flow(a, links, kind, 20, y, wood=wood)[0].runs)
                continue
        if kind == "詩作":
            lines = []
            start = end = 0
            while end < len(a):
                end += 1
                if end < len(a) and a[end - 1] not in "。！？":
                    continue
                if wood:
                    while end < len(a) and (len(a[end]) > 1 or a[end] in NO_START):
                        end += 1
                lines.extend(flow(a[start:end], links, kind, 28, TOP, wood=wood, filtered=wood))
                start = end
            if quoted and not lines:
                lines = [Column([Run("", TOP, 28)], layer=kind)]
            cols.extend(restore_quotes(lines, quoted[1]) if quoted else lines)
            continue
        size = {
            "詞作": 28,
            "注釋": 22,
            "出處": 20,
            "小題": 20,
            "段意": 21,
            "集評": 22.7,
            "題序": 22.7,
            "說明": 23.8,
        }.get(kind, 26.5)
        y = TOP + {"詞作": 11, "段意": 20}.get(kind, 0)
        first = y + (58 if stamp else {"注釋": 0, "出處": 48}.get(kind, size))
        join = False
        if kind == "注釋" and not stamp and cols:
            start = cols[-1].runs[-1].end + size * 1.1
            length = sum(height(c, size) for c in a)
            if start + length <= BOTTOM or (start < BOTTOM - 12 * size and length > BOTTOM - TOP):
                first, join = start, True
        rows = flow(a, links, kind, size, first, y, stamp, wood)
        if join and rows:
            cols[-1].runs.extend(rows.pop(0).runs)
        cols.extend(rows)
    lyric = [i for i, c in enumerate(cols) if c.layer == "詞作"]
    if (lyric and lyric[-1] >= 11 and lyric[0] < 6 and len(lyric) == lyric[-1] - lyric[0] + 1
            and not any(r.size == 14 for i in lyric for r in cols[i].runs)):
        for size in range(27, 23, -1):
            rows = [
                r
                for s, k in art.body
                if k == "詞作"
                for r in flow(atoms(s, links), links, k, size, TOP + 11 + size, TOP + 11, wood=wood)
            ]
            if lyric[0] + len(rows) <= 11:
                cols[lyric[0] : lyric[-1] + 1] = rows
                break
    return cols


def pieces(a, wood=False):
    i = offset = 0
    while i < len(a.body):
        first = not i and not offset
        previous = a.body[i][1] if offset else a.body[i - 1][1] if i else ""
        continued = bool(offset)
        provisional = False
        body, budget = [], 1024
        while i < len(a.body) and budget > 0 and len(body) < 32:
            text, layer = a.body[i]
            if len(text) > 1536 or offset:
                if body and layer != "連排詩" and not (first and a.volume_work and not layer and not a.links):
                    break
                s = text[offset : offset + 1536]
                provisional = offset + len(s) < len(text)
                if provisional and layer == "詩作":
                    stop = max(s.rfind(c) for c in "。！？")
                    if stop >= 0:
                        while wood and stop + 1 < len(s) and s[stop + 1] in NO_START:
                            stop += 1
                        s = s[:stop + 1]
                        provisional = False
                elif provisional and (layer == "連排詩" or not layer and not a.links):
                    rows = prose(s, continued, running_verse=layer == "連排詩", wood=wood)
                    used = safe = depth = 0
                    for col in rows[:-2]:
                        for run in col.runs:
                            for c in run.text:
                                if c in "【（(〔":
                                    depth += 1
                                if c in "】）)〕":
                                    depth = max(0, depth - 1)
                                used += 1
                        if not depth:
                            safe = used
                    if safe:
                        s = s[:safe]
                        provisional = False
                body.append((s, layer))
                offset += len(s)
                if offset == len(text):
                    i += 1
                    offset = 0
                break
            body.append((text, layer))
            budget -= len(text)
            i += 1
        piece = replace(a, title=a.title if first else "", volume=a.volume if first else "", body=body)
        yield piece, provisional, previous, continued
    if not a.body:
        yield a, False, "", False


def opening_columns(rows):
    # Include wrapped title and byline, then one body column or the whole short poem.
    title_end = None
    for i, row in enumerate(rows[:11]):
        text = "".join(r.text for r in row.runs)
        if title_end is None:
            if "】" in text:
                title_end = i
            continue
        if row.layer in POEMS or (not row.layer and (i > title_end + 1 or any(c in text for c in "，。！？；"))):
            return len(rows) if len(rows) - i <= 2 else i + 1
    return min(11, len(rows))


class Layout:
    def __init__(self, book, smart, check, preview=False, vermilion=False, half_rail=False):
        parts, self.pairs = articles(book, smart, check, vermilion)
        nested = any(a.level > 1 for a in parts)
        names = Counter(a.clean(a.title) for a in parts)
        self.content, self.entries = [], []
        self.cost = 0
        self.replay = None
        self.poem = self.notes = self.dual = None
        self.preview = preview
        self.wood = vermilion
        self.half_rail = half_rail
        self.index_span = None
        self.index_sample = 0
        self.local_position = None
        self.provisional = None
        self.body_done = self.index_done = not preview
        if preview:
            self.origins = [a.origin for a in parts]
            self.starts = {}
            self.menu = []
            for i, a in enumerate(parts):
                check()
                self.menu.extend(self.headings(a, names, i))
            if not self.menu:
                self.menu.append(Entry(book.title, 1, 0))
            self.numbered = smart and (self.pairs or any(k in POEMS for a in parts for _, k in a.body))
            self.index = []
            self._index = self.index_pages(check)
            self._body = self.compose_parts(parts, nested, names, check)
            self.extend(True, 0)
            if half_rail and not self.index_done:
                self.index_span = self.measure_index(check)
            self.extend(False, 0)
            self.sample = 0
            return
        self.title = book.title
        settings = parts, nested, names
        for _ in self.batches(settings, check):
            pass
        if len(self.content) > 64:
            self.replay = settings
        self.menu = [e for e in self.entries if not e.hidden]
        self.make_index(smart and (self.pairs or self.poem is not None))
        self.sample = self.representative()

    def batches(self, settings, check):
        # Retain page coordinates for links; the last page can still accept a new article.
        flushed = 0
        for _ in self.compose_parts(*settings, check):
            if len(self.content) - flushed > 64:
                while flushed < len(self.content) - 1:
                    page = self.content[flushed]
                    self.content[flushed] = Page(page.section, saved_layer=page.rail_layer if self.half_rail else "")
                    yield page
                    flushed += 1
        for i in range(flushed, len(self.content)):
            page = self.content[i]
            if flushed:
                self.content[i] = Page(page.section, saved_layer=page.rail_layer if self.half_rail else "")
            yield page
        if not self.entries:
            self.entries.append(Entry(self.title, 1, 0))

    def body_pages(self, check):
        if self.replay is None:
            yield from self.content
            return
        writer = copy(self)
        writer.content, writer.entries, writer.cost = [], [], 0
        for i, page in enumerate(writer.batches(self.replay, check)):
            if i >= len(self.content):
                raise ValueError("两次排版页数不一致。")
            page.back = self.content[i].back
            yield page
        if len(writer.content) != len(self.content) or writer.entries != self.entries:
            raise ValueError("两次排版的页数或目录不一致。")

    @staticmethod
    def headings(a, names, page):
        if a.volume:
            yield Entry(a.volume, max(1, a.level - 1), page)
        if a.level:
            label = a.clean(a.title) or a.title
            sub = next((s for s, k in a.body if k == "小題"), "")
            if not sub and names[label] > 1:
                first = next((s for s, k in a.body if k in POEMS), "")
                sub = re.split("[，。！？；、]", a.clean(first))[0][:9]
            yield Entry(a.imprint.label if a.imprint else label, a.level, page, a.clean(sub))

    def compose_parts(self, parts, nested, names, check):
        section = "正文"
        for ordinal, a in enumerate(parts):
            check()
            major = a.level == 1 or a.volume
            enhanced = a.genre or a.links
            label = a.clean(a.title) or a.title
            if major or (enhanced and not a.imprint):
                section = label
            chunks = pieces(a, self.wood) if self.preview else iter([(a, False, "", False)])
            piece, provisional, _, _ = next(chunks)
            if provisional and self.provisional is None:
                self.provisional = ordinal
            rows = compose(piece, check, wood=self.wood)
            work = WORK.match(a.title)
            if a.volume_work:
                keep = opening_columns(rows)
            elif work:
                keep = len(rows) if len(rows) <= 11 else min(11, len(heading(a.title, a.level)) + 2)
            else:
                keep = max((i + 1 for i, c in enumerate(rows) if c.layer in POEMS), default=0)
            left = 11 - len(self.content[-1].cols) if self.content else 0
            if (
                not left
                or (major and (nested or VOLUME.match(a.title)))
                or (not work and enhanced and a.level and len(rows) > 11)
                or left < keep <= 11
                or (not work and a.level and left <= 1)
            ):
                self.content.append(Page(section))
            page = len(self.content) - 1
            if self.preview:
                self.starts[ordinal] = page
                self.source_offset = a.origin
            else:
                self.entries.extend(self.headings(a, names, page))
            seen = set()
            self.append_rows(rows, a, section, seen)
            yield
            for piece, provisional, prev, continued in chunks:
                if provisional and self.provisional is None:
                    self.provisional = ordinal
                check()
                carry = None
                if not continued and prev == "注釋" and piece.body[0][1] == prev:
                    carry = self.content[-1].cols.pop()
                if continued and not piece.body[0][1] and not a.links:
                    rows = prose(piece.body[0][0], True, wood=self.wood)
                else:
                    rows = compose(piece, check, prev, carry, self.wood)
                self.append_rows(rows, a, section, seen)
                yield

    def append_rows(self, rows, a, section, seen):
        for i, row in enumerate(rows):
            used = len(self.content[-1].cols)
            if used == 11 or (
                used == 10 and row.stamp and i + 1 < len(rows) and rows[i + 1].layer == row.layer
            ):
                self.content.append(Page(section))
            page = len(self.content) - 1
            if row.layer in POEMS and self.poem is None:
                self.poem = page
            if row.layer == "注釋" and self.notes is None and self.poem is not None:
                self.notes = page
            if self.dual is None and any(r.size == 14 for r in row.runs):
                self.dual = page
            if row.stamp and a.level and row.layer not in seen:
                seen.add(row.layer)
                self.entries.append(Entry(row.layer, a.level + 1, page, hidden=True))
            if self.preview:
                if not self.content[-1].cols:
                    self.content[-1].origin = self.source_offset
                self.source_offset += sum(len(r.text) for r in row.runs)
            self.content[-1].cols.append(row)
        self.cost += sum(256 + 128 * len(row.runs) for row in rows)
        navigation = (len(self.entries) + (len(self.menu) if self.preview else 0) + self.pairs) * 2048
        if self.cost + navigation + len(self.content) * 8192 > 1024**3:
            raise ValueError("版面、目录和注释的综合资源估算超过安全预算，请分卷处理。")

    @property
    def ready_body(self):
        return len(self.content) - int(not self.body_done)

    @property
    def ready_index(self):
        return len(self.index) - int(not self.index_done)

    def extend(self, toc, requested):
        # Never expose a trailing page that can still accept more columns.
        if toc and requested >= self.ready_index:
            while not self.index_done and self.ready_index < requested + 2:
                try:
                    self.index.append(next(self._index))
                except StopIteration:
                    self.index_done = True
        if not toc and requested >= self.ready_body:
            goal = max(max(0, self.ready_body) + 8, requested + 1)
            while not self.body_done and self.ready_body < goal:
                try:
                    next(self._body)
                except StopIteration:
                    self.body_done = True

    def set_rail(self, half, check):
        if half and self.index_span is None and not self.index_done:
            self.index_span = self.measure_index(check)
        self.half_rail = half

    def index_origin(self, page):
        if page:
            return next((self.origins[c.target] for c in self.index[page].cols if c.target is not None), None)

    def index_page(self, origin, check):
        if origin is None:
            return 0
        page = int(self.overview)
        while True:
            check()
            self.extend(True, page)
            if page >= self.ready_index:
                return self.ready_index - 1
            if any(c.target is not None and self.origins[c.target] >= origin for c in self.index[page].cols):
                return page
            page += 1

    def body_page(self, origin, delta, check):
        while not self.body_done and self.content[-1].origin <= origin:
            check()
            self.extend(False, self.ready_body)
        page = next((i for i in range(self.ready_body - 1, -1, -1) if self.content[i].origin <= origin), 0)
        page = max(0, page + delta)
        self.extend(False, page)
        return min(page, self.ready_body - 1)

    def body_columns(self, page):
        if not 0 <= page < self.ready_body:
            return {}
        position = (self.index_span[0] if self.index_span else len(self.index)) + page
        right = column_right(self.half_rail, position % 2)
        return {i: right - 41 * i for i, col in enumerate(self.content[page].cols)
                if any(not r.invisible and r.text.strip() for r in col.runs)}

    def target(self, page, x, y, check):
        if not 0 <= page < self.ready_index or not 56 <= y <= 722:
            return None
        right = column_right(self.half_rail, page % 2)
        slot = round((right-x)/41)
        if not 0 <= slot < len(self.index[page].cols) or abs(x-(right-41*slot)) > 20:
            return None
        ordinal = self.index[page].cols[slot].target
        if ordinal is None:
            return None
        while ordinal not in self.starts and not self.body_done:
            check()
            self.extend(False, self.ready_body)
        if ordinal not in self.starts:
            raise ValueError("目录条目无法定位到正文。")
        target = self.starts[ordinal]
        self.extend(False, target)
        return target

    def measure_index(self, check):
        # Count slots only. Normal titles fit one column at the minimum size.
        roots = sum(e.level == 1 for e in self.menu)
        overview = self.numbered and len(self.menu) > 22 and 2 <= roots <= 10 and self.menu[0].level == 1
        pages, used, last = 1, 1, "目錄"
        for i, e in enumerate(self.menu):
            check()
            if overview and e.level == 1:
                if i + 1 >= len(self.menu) or self.menu[i + 1].level == 1:
                    continue
                pages += 1
                used, last = 0, e.title
            limit = (420 if e.sub else 580) if self.numbered else BOTTOM
            capacity = int((limit - (TOP if e.level == 1 else 157)) / (18 * 1.035))
            used += 1 if len(e.title) <= capacity else len(heading(e.title, e.level, True, limit, wood=self.wood))
            pages += (used - 1) // 11
            used = (used - 1) % 11 + 1
        return pages, last

    def folded_rail(self, i):
        body = i - len(self.index)
        span, last = self.index_span or (len(self.index), self.index[-1].section)
        position = i if body < 0 else span + body
        verso = position % 2
        if body < 0:
            recto = self.index[i - verso]
        elif body < verso:
            recto = Page(last)
        else:
            recto = self.content[body - verso]
        return verso, recto.section, recto.rail_layer, position // 2 + 1

    def index_pages(self, check):
        page = Page("目錄", [Column([Run("目錄", 96, 31)])])
        roots = [e for e in self.menu if e.level == 1]
        overview = self.numbered and len(self.menu) > 22 and 2 <= len(roots) <= 10 and self.menu[0].level == 1
        self.overview = overview
        if overview:
            for e in roots:
                page.cols.append(Column(index_label(e.title, False, self.wood), target=e.page, page_label=True))
        for i, e in enumerate(self.menu):
            check()
            if overview and e.level == 1:
                if i + 1 >= len(self.menu) or self.menu[i + 1].level == 1:
                    continue
                yield page
                page = Page(e.title)
            rows = heading(e.title, e.level, True, (420 if e.sub else 580) if self.numbered else BOTTOM, wood=self.wood)
            for j, row in enumerate(rows):
                if len(page.cols) == 11:
                    yield page
                    page = Page(page.section)
                if self.numbered and j == len(rows) - 1:
                    if e.sub:
                        row.runs.extend(index_label(e.sub, True, self.wood))
                    row.page_label = True
                row.target = e.page
                page.cols.append(row)
        yield page

    def index_leaf(self, i):
        page = self.index[i]
        if not self.preview or not self.numbered:
            return page
        cols = []
        for col in page.cols:
            if col.page_label:
                start = self.starts.get(col.target)
                if self.provisional is not None and col.target > self.provisional:
                    start = None
                text = "待排" if start is None else number(start + 1)
                col = replace(col, runs=col.runs + [Run(text, 611, 16, accent=True)])
            cols.append(col)
        return replace(page, cols=cols)

    def make_index(self, numbered):
        self.index = [Page("目錄", [Column([Run("目錄", 96, 31)])])]
        roots = sum(e.level == 1 for e in self.menu)
        overview = numbered and len(self.menu) > 22 and 2 <= roots <= 10 and self.menu[0].level == 1
        backs = {}
        for i, e in enumerate(self.menu):
            if overview and e.level == 1:
                children = i + 1 < len(self.menu) and self.menu[i + 1].level > 1
                col = Column(
                    index_label(e.title, False, self.wood) + [Run(number(e.page + 1), 611, 16, accent=True)], target=e.page
                )
                self.index[0].cols.append(col)
                if not children:
                    backs[e.page] = 0
                    continue
                col.section = len(self.index)
                self.index.append(Page(e.title))
            rows = heading(e.title, e.level, True, (420 if e.sub else 580) if numbered else BOTTOM, wood=self.wood)
            for j, row in enumerate(rows):
                if len(self.index[-1].cols) == 11:
                    self.index.append(Page(self.index[-1].section))
                if j == 0:
                    backs[e.page] = len(self.index) - 1
                if numbered and j == len(rows) - 1:
                    if e.sub:
                        row.runs.extend(index_label(e.sub, True, self.wood))
                    row.runs.append(Run(number(e.page + 1), 611, 16, accent=True))
                row.target = e.page
                self.index[-1].cols.append(row)
        back = 0
        for i, page in enumerate(self.content):
            page.back = back = backs.get(i, back)

    def representative(self):
        return (
            self.poem
            if self.poem is not None
            else next((i for i, p in enumerate(self.content[:12]) if len(p.cols) >= 4), 0)
        )
    def samples(self):
        poem = self.poem is not None and self.poem < self.ready_body
        result = [("诗词" if poem else "正文", len(self.index) + self.sample), ("目录", self.index_sample)]
        for label, page in [("注释", self.notes), ("夹注", self.dual)]:
            if page is not None and page < self.ready_body and page != self.sample:
                result.append((label, len(self.index) + page))
                break
        return result
