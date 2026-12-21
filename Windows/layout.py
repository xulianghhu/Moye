"""The 550 × 778 point InkLeaf grid, with origins measured from the top."""

import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field, replace
from itertools import pairwise

TOP, BOTTOM = 65, 713
LABELS = {"題序", "段意", "說明", "集評", "注釋"}
POEMS = {"詞作", "詩作"}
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


def units(s):
    return sum(WIDTHS.get(c, 1) for c in s)


def number(n):
    digits = "〇一二三四五六七八九"
    if n < 10 or n >= 100:
        return "".join(digits[int(d)] for d in str(n))
    return (digits[n // 10] if n >= 20 else "") + "十" + (digits[n % 10] if n % 10 else "")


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
        for j, (s, _) in enumerate(art.body):
            offsets = sorted(splits.get((i, j), [])) + [len(s)]
            if offsets[0]:
                body.append((s[: offsets[0]], ""))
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
        elif prev == "注釋" and art.links and not ref and not poem:
            kind = "注釋"
        elif poem and not after:
            punct = bool(re.search("[，。！？；]", p))
            if not i and len(p) <= 18 and not punct and len(art.body) > 1:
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


def articles(book, smart, check):
    parts = []
    for s, level in book.lines:
        if level:
            parts.append(Article(s, level))
        else:
            if not parts:
                parts.append(Article())
            parts[-1].body.append((s, ""))
    if not smart:
        return parts, 0
    result, genre, parent, nested = [], "", 0, False
    for a in parts:
        prev = result[-1] if result else None
        if a.title in GENRES:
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
        if prev and not prev.body and a.level:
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
    for a in result:
        check()
        classify(a)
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

    @property
    def end(self):
        return self.y + (
            units(self.text) * self.size * 1.035 if self.link is None else max(17, self.size * 0.68)
        )


@dataclass(slots=True)
class Column:
    runs: list = field(default_factory=list)
    layer: str = ""
    stamp: bool = False
    target: int | None = None
    section: int | None = None


@dataclass
class Page:
    section: str
    cols: list = field(default_factory=list)
    back: int = 0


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


def heading(s, level, index=False, limit=BOTTOM):
    y = TOP if level == 1 else (157 if index else 96)
    size = 30 if level == 1 else (26 if index else 28)
    parts = list(tokens(s))
    total = sum(units(t) * (0.55 if note else 1) for t, note in parts)
    size = max(18, min(size, (limit - y) / (max(1, total) * 1.035)))
    rows, cursor = [Column()], y
    for t, note in parts:
        sz = size * (0.55 if note else 1)
        length = units(t) * sz * 1.035
        if note and length <= limit - y and cursor + length > limit + 0.01:
            rows.append(Column())
            cursor = y
        pos, start = cursor, 0
        for i, c in enumerate(t):
            if cursor + units(c) * sz * 1.035 > limit + 0.01:
                if i > start:
                    rows[-1].runs.append(Run(t[start:i], pos, sz))
                rows.append(Column())
                pos, cursor, start = y, y, i
            cursor += units(c) * sz * 1.035
        rows[-1].runs.append(Run(t[start:], pos, sz))
    return rows


def prose(s, continued=False):
    if not continued and (pairs := couplets(s)):
        return [c for p in pairs for c in prose(p)]
    step = 14 * 1.035
    pitch = 29.5 * 1.035
    cursor = TOP if continued or len(s) <= 24 and "【" not in s and "（" not in s else TOP + pitch
    rows, col = [], Column()

    def flush():
        nonlocal cursor, col
        if col.runs:
            rows.append(col)
        col, cursor = Column(), TOP

    for t, note in tokens(s):
        i = 0
        while i < len(t):
            if note:
                cap, full = int((BOTTOM - cursor) / step), int((BOTTOM - TOP) / step)
                if cap < 2 or 2 * cap < len(t) - i <= 2 * full:
                    flush()
                    cap = full
                j = min(len(t), i + 2 * cap)
                if len(t) - j == 1:
                    j -= 2
                mid = (i + j + 1) // 2
                a, b = Run(t[i:mid], cursor, 14, 8.1), Run(t[mid:j], cursor, 14, -8.1)
                col.runs.extend([a, b])
                cursor = max(a.end, b.end) + 1
            else:
                j, used = i, 0
                while j < len(t) and cursor + used + WIDTHS.get(t[j], 1) * pitch <= BOTTOM:
                    used += WIDTHS.get(t[j], 1) * pitch
                    j += 1
                if j == i:
                    flush()
                    continue
                if j < len(t):
                    while j > i + 1 and (t[j] in NO_START or t[j - 1] in NO_END):
                        j -= 1
                    if j == i + 1 and col.runs and (t[i] in NO_END or t[j] in NO_START):
                        flush()
                        continue
                col.runs.append(Run(t[i:j], cursor, 29.5))
                cursor = col.runs[-1].end
            i = j
            if i < len(t):
                flush()
    flush()
    return rows


def atoms(s, links):
    result, start = [], 0
    for m in MARK.finditer(s):
        if m[0] in links:
            result.extend(s[start : m.start()])
            result.append(m[0])
            start = m.end()
    result.extend(s[start:])
    return result


def height(c, size):
    return max(17, size * 0.68) if len(c) > 1 else WIDTHS.get(c, 1) * size * 1.035


def flow(a, links, kind, size, first, normal=TOP, stamp=False):
    # Minimise bad breaks over the whole stanza, rather than leaving a short tail.
    n, poem = len(a), kind in POEMS
    cuts, scores = [0] * n, [0] * (n + 1)
    heights = [height(c, size) for c in a]
    for i in range(n - 1, -1, -1):
        space, h, best = BOTTOM - (normal if i else first), 0, float("inf")
        for j in range(i, n):
            h += heights[j]
            if h > space + 0.01:
                break
            end, c = j + 1, a[j][0]
            if end < n and (len(a[end]) > 1 or a[end] in NO_START or c in NO_END):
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
            if len(a[start]) == 1:
                while i < end and len(a[i]) == 1:
                    i += 1
            r = Run(
                "".join(a[start:i]),
                y,
                size,
                link=links.get(a[start]),
                definition=kind == "注釋" and not start,
            )
            row.runs.append(r)
            y = r.end
        rows.append(row)
    return rows


def compose(art, check, prev="", carry=None):
    cols = [carry] if carry else []
    links = art.links
    if art.title:
        if art.genre or art.clean(art.title) != art.title:
            tag = art.title.endswith("【有序】")
            a = atoms(art.title[:-4] if tag else art.title, links)
            y = max(128, TOP + units(art.volume) * 24 + 16) if art.volume else 92
            size = 31
            while size > 18 and sum(height(c, size) for c in a) > BOTTOM - y - 66 * tag:
                size -= 0.5
            cols = flow(a, links, "", size, y)
            if tag:
                r = Run("【有序】", cols[-1].runs[-1].end if cols else y, 16.5)
                if not cols or r.end > BOTTOM:
                    cols.append(Column())
                    r.y = y
                cols[-1].runs.append(r)
            if art.volume:
                cols[0].runs.insert(0, Run(art.volume, TOP, 23, accent=True))
        else:
            cols = heading(art.title, art.level)
    for s, kind in art.body:
        check()
        stamp = kind in LABELS and prev != kind
        prev = kind
        if not kind and art.clean(s) == s:
            cols.extend(prose(s))
            continue
        a = atoms(s, links)
        if kind == "小題" and cols:
            y = cols[-1].runs[-1].end + 24
            if y + sum(height(c, 20) for c in a) <= BOTTOM:
                cols[-1].runs.extend(flow(a, links, kind, 20, y)[0].runs)
                continue
        if kind == "詩作":
            start = 0
            for i, c in enumerate(a):
                if c in "。！？" or i == len(a) - 1:
                    cols.extend(flow(a[start : i + 1], links, kind, 28, TOP))
                    start = i + 1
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
        rows = flow(a, links, kind, size, first, y, stamp)
        if join and rows:
            cols[-1].runs.extend(rows.pop(0).runs)
        cols.extend(rows)
    lyric = [i for i, c in enumerate(cols) if c.layer == "詞作"]
    if lyric and lyric[-1] >= 11 and lyric[0] < 6 and len(lyric) == lyric[-1] - lyric[0] + 1:
        for size in range(27, 23, -1):
            rows = [
                r
                for s, k in art.body
                if k == "詞作"
                for r in flow(atoms(s, links), links, k, size, TOP + 11 + size, TOP + 11)
            ]
            if lyric[0] + len(rows) <= 11:
                cols[lyric[0] : lyric[-1] + 1] = rows
                break
    return cols


def pieces(a):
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
                if body:
                    break
                s = text[offset : offset + 1536]
                provisional = offset + len(s) < len(text)
                if provisional and layer == "詩作":
                    stop = max(s.rfind(c) for c in "。！？")
                    if stop >= 0:
                        s = s[:stop + 1]
                        provisional = False
                elif provisional and not layer and not a.links:
                    rows = prose(s, continued)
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


class Layout:
    def __init__(self, book, smart, check, preview=False):
        parts, self.pairs = articles(book, smart, check)
        nested = any(a.level > 1 for a in parts)
        names = Counter(a.clean(a.title) for a in parts)
        self.content, self.entries = [], []
        self.poem = self.notes = self.dual = None
        self.preview = preview
        self.provisional = None
        self.body_done = self.index_done = not preview
        if preview:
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
            self.extend(False, 0)
            self.sample = min(self.representative(), self.ready_body - 1)
            return
        for _ in self.compose_parts(parts, nested, names, check):
            pass
        if not self.entries:
            self.entries.append(Entry(book.title, 1, 0))
        self.menu = [e for e in self.entries if not e.hidden]
        self.make_index(smart and (self.pairs or self.poem is not None))
        self.sample = self.representative()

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
            yield Entry(label, a.level, page, a.clean(sub))

    def compose_parts(self, parts, nested, names, check):
        section = "正文"
        for ordinal, a in enumerate(parts):
            check()
            major = a.level == 1 or a.volume
            enhanced = a.genre or a.links
            label = a.clean(a.title) or a.title
            if major or enhanced:
                section = label
            chunks = pieces(a) if self.preview else iter([(a, False, "", False)])
            piece, provisional, _, _ = next(chunks)
            if provisional and self.provisional is None:
                self.provisional = ordinal
            rows = compose(piece, check)
            keep = max((i + 1 for i, c in enumerate(rows) if c.layer in POEMS), default=0)
            left = 11 - len(self.content[-1].cols) if self.content else 0
            if (
                not left
                or major
                and nested
                or enhanced
                and a.level
                and len(rows) > 11
                or left < keep <= 11
                or a.level
                and left <= 1
            ):
                self.content.append(Page(section))
            page = len(self.content) - 1
            if self.preview:
                self.starts[ordinal] = page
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
                    rows = prose(piece.body[0][0], True)
                else:
                    rows = compose(piece, check, prev, carry)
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
            if self.dual is None and any(r.offset for r in row.runs):
                self.dual = page
            if row.stamp and a.level and row.layer not in seen:
                seen.add(row.layer)
                self.entries.append(Entry(row.layer, a.level + 1, page, hidden=True))
            self.content[-1].cols.append(row)
        if len(self.content) > 40000 or len(self.entries) > 80000:
            raise ValueError("页数或目录过多，请分卷处理。")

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

    def index_pages(self, check):
        page = Page("目錄", [Column([Run("目錄", 96, 31)])])
        roots = [e for e in self.menu if e.level == 1]
        overview = self.numbered and len(self.menu) > 22 and 2 <= len(roots) <= 10 and self.menu[0].level == 1
        if overview:
            for e in roots:
                size = min(28, 420 / (max(1, units(e.title)) * 1.035))
                page.cols.append(Column([Run(e.title, 114, size)], target=e.page))
        for i, e in enumerate(self.menu):
            check()
            if overview and e.level == 1:
                if i + 1 >= len(self.menu) or self.menu[i + 1].level == 1:
                    continue
                yield page
                page = Page(e.title)
            rows = heading(e.title, e.level, True, (420 if e.sub else 580) if self.numbered else BOTTOM)
            for j, row in enumerate(rows):
                if len(page.cols) == 11:
                    yield page
                    page = Page(page.section)
                if self.numbered and j == len(rows) - 1:
                    if e.sub:
                        row.runs.append(Run(e.sub, 438, min(17, 144 / (max(1, units(e.sub)) * 1.035))))
                    row.target = e.page
                page.cols.append(row)
        yield page

    def index_leaf(self, i):
        page = self.index[i]
        if not self.preview or not self.numbered:
            return page
        cols = []
        for col in page.cols:
            if col.target is not None:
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
                size = min(28, 420 / (max(1, units(e.title)) * 1.035))
                col = Column(
                    [Run(e.title, 114, size), Run(number(e.page + 1), 611, 16, accent=True)], target=e.page
                )
                self.index[0].cols.append(col)
                if not children:
                    backs[e.page] = 0
                    continue
                col.section = len(self.index)
                self.index.append(Page(e.title))
            rows = heading(e.title, e.level, True, (420 if e.sub else 580) if numbered else BOTTOM)
            for j, row in enumerate(rows):
                if len(self.index[-1].cols) == 11:
                    self.index.append(Page(self.index[-1].section))
                if j == 0:
                    backs[e.page] = len(self.index) - 1
                if numbered and j == len(rows) - 1:
                    if e.sub:
                        row.runs.append(Run(e.sub, 438, min(17, 144 / (max(1, units(e.sub)) * 1.035))))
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
        result = [("诗词" if poem else "正文", len(self.index) + self.sample), ("目录", 0)]
        for label, page in [("注释", self.notes), ("夹注", self.dual)]:
            if page is not None and page < self.ready_body and page != self.sample:
                result.append((label, len(self.index) + page))
                break
        return result
