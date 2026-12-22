"""墨叶 desktop UI. All PDFium work, including rasterisation, runs serially."""

import os
import sys
from dataclasses import dataclass, replace
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event

import pypdfium2 as pdfium
import pypdfium2.raw as pdfraw
from books import Book, BodyColumns, FORMATS, VERSION, body_pages, load, prepare_book, remove_body_pages, short_title
from printing import (
    COLORS,
    SCHEMES,
    DOCUMENT_ERRORS,
    FACES,
    RES,
    Options,
    Result,
    export,
    prepare,
    preview_leaf,
    preview_slip,
    preview_warnings,
    render,
)
from PySide6.QtCore import (
    QEvent,
    QLibraryInfo,
    QObject,
    QRect,
    QRectF,
    QSettings,
    QSignalBlocker,
    QSize,
    QStandardPaths,
    Qt,
    QThread,
    QTranslator,
    QUrl,
    Signal,
    Slot,
)
from PySide6.QtGui import (
    QColor,
    QDesktopServices,
    QFont,
    QIcon,
    QImage,
    QPainter,
    QPen,
    QPixmap,
    QShortcut,
)
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QComboBox,
    QColorDialog,
    QDialog,
    QInputDialog,
    QFileDialog,
    QFrame,
    QGraphicsDropShadowEffect,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QMenu,
    QMessageBox,
    QPlainTextEdit,
    QProgressBar,
    QPushButton,
    QScrollArea,
    QSizePolicy,
    QStackedWidget,
    QStyle,
    QStyledItemDelegate,
    QToolButton,
    QVBoxLayout,
    QWidget,
)

INK = "#1c4a42"
MUTED = "#5c645e"
SEAL = "#ad402c"
ALIGN = Qt.AlignmentFlag
STYLE = """
QWidget {color:#1e2926; font-size:13px;}
QWidget#left, QDialog, QMessageBox {background:white;}
QWidget#paper {background:#faf8f3;border-left:1px solid #deded8;}
QLabel {background:transparent;border:none;}
QComboBox QAbstractItemView {background:white;selection-background-color:#dfeae6;selection-color:#1c4a42;}
QComboBox QAbstractItemView::item {min-height:26px;padding:0 6px;}
QPushButton {color:#1c4a42;background:white;border:1px solid #dedfdd;border-radius:7px;
             padding:0 11px;min-height:29px;}
QPushButton:hover {background:#eff4f2;}
QPushButton:pressed {background:#dfeae6;}
QPushButton:focus {border-color:#659388;}
QPushButton:disabled {color:#98a09d;}
QPushButton#face {padding:0 2px;min-height:27px;}
QPushButton#tab {padding:0 9px;min-height:24px;border:none;background:#e9e8e3;border-radius:5px;}
QPushButton:checked, QPushButton#tab:checked, QPushButton#primary {
   color:white;background:#1c4a42;border:none;font-weight:600;}
QPushButton#primary {min-height:40px;padding:0 19px;font-size:14px;}
QPushButton#primary:hover {background:#276555;}
QPushButton#primary:disabled {background:#99b0a9;}
QPushButton#flat {border:none;background:transparent;padding:0;min-height:21px;}
QPushButton#flat:hover {color:#327763;text-decoration:underline;}
QToolButton {background:transparent;border:1px solid transparent;border-radius:5px;font-size:11px;}
QToolButton:hover {background:#eff4f2;}
QToolButton:checked {border-color:#1c4a42;color:#1c4a42;font-weight:600;}
QPushButton#drop {background:#fcfbf8;border:1px dashed #9cb6ad;border-radius:12px;}
QPushButton#drop:hover {background:#edf4f1;}
QListWidget {border:1px solid #e3e4e1;border-radius:10px;background:white;outline:none;padding:4px;}
QProgressBar {border:0;border-radius:2px;background:#d9dfdd;height:4px;}
QProgressBar::chunk {border-radius:2px;background:#276555;}
QPlainTextEdit {border:1px solid #e2e2dd;background:#faf8f3;padding:10px;}
"""


@dataclass
class Job:
    path: Path
    output: Result | None = None
    error: str = ""
    running: bool = False
    cover_title: str = ""
    cover_author: str | None = None
    edited: Book | None = None
    original: Book | None = None
    undo: Book | None = None

    @property
    def state(self):
        if self.running:
            return "转换中"
        if self.error:
            return "失败"
        if self.output:
            return "需核对" if self.output.warnings else "已完成"
        return "等待"


class Stopped(Exception):
    pass


def scan(paths, check):
    found, errors = {}, []

    def include(p):
        if p.suffix.lower() in FORMATS and not p.name.startswith(("~$", ".")):
            found.setdefault(p.resolve(), p)

    for p in paths:
        check()
        if p.is_file():
            include(p)
        elif p.is_dir():
            for root, dirs, files in os.walk(p, onerror=lambda e: errors.append(str(e))):
                check()
                dirs[:] = sorted(
                    d for d in dirs if not d.startswith(".") and not (Path(root) / d).is_junction()
                )
                for f in sorted(files):
                    include(Path(root) / f)
        else:
            errors.append(f"找不到 {p}")
    return list(found.values()), errors


def raster(doc, i, cover=False):
    page = doc[i]
    try:
        fill = (0, 0, 0, 0) if cover else (255, 255, 255, 255)
        bitmap = page.render(scale=2, fill_color=fill)
        try:
            im = bitmap.to_pil().convert("RGBA")
            return QImage(im.tobytes(), im.width, im.height, QImage.Format.Format_RGBA8888).copy()
        finally:
            bitmap.close()
    finally:
        page.close()


@dataclass(frozen=True)
class Progress:
    index: int
    body: int
    index_done: bool = True
    body_done: bool = True
    extra: tuple | None = None

    @classmethod
    def snapshot(cls, book, plan):
        if plan is None:
            return cls(book.start - int(book.cover), book.pages - book.start)
        samples = plan.samples()
        extra = (samples[2][0], samples[2][1] - len(plan.index)) if len(samples) > 2 else None
        return cls(plan.ready_index, plan.ready_body, plan.index_done, plan.body_done, extra)


@dataclass(frozen=True)
class Preview:
    path: Path
    raw: object
    prepared: tuple
    options: Options

    def matches(self, opt):
        old = self.options
        return (old.smart == opt.smart and old.traditional == opt.traditional and old.vermilion == opt.vermilion
                and (not self.raw.skipped or old.omit_copyright == opt.omit_copyright))


def edition_target(path, book, index, x, y):
    with pdfium.PdfDocument(path) as doc:
        page = doc[int(book.cover)+index]
        for ordinate in (778-y, 135):
            link = pdfraw.FPDFLink_GetLinkAtPoint(page, x, ordinate)
            if not link:
                return None
            dest = pdfraw.FPDFLink_GetDest(doc, link)
            if dest:
                i = pdfraw.FPDFDest_GetDestPageIndex(doc, dest)
                if book.start <= i < len(doc):
                    return i - book.start
    return None


class Worker(QObject):
    event = Signal(str, object, object)
    key = prepared = None

    def get(self, path, opt, check, progress, preview=False):
        stat = path.stat()
        key = (path, stat.st_size, stat.st_mtime_ns, opt.smart, opt.traditional, opt.vermilion, opt.half_rail, opt.omit_copyright)
        if preview or key != self.key:
            self.prepared = prepare(path, opt, check, progress, preview)
            self.key = key
        return self.prepared

    @Slot(str, object, object)
    def run(self, kind, stop, args):
        def check():
            if stop.is_set():
                raise Stopped()

        def send(name, data):
            self.event.emit(name, stop, data)

        try:
            check()
            if kind == "scan":
                send("files", scan(args, check))
            elif kind == "slip":
                book, opt = args
                data, warnings = preview_slip(book, opt, check)
                check()
                with pdfium.PdfDocument(data) as doc:
                    send("slip", (raster(doc, 0, True), warnings))
            elif kind in ("preview", "restore", "edit"):
                path, opt, base, positions, visible, anchor, delta, lifetime, edited, action = args
                raw = base.raw if base else edited or load(path, check, True)
                if kind == "edit":
                    if isinstance(action, (list, BodyColumns)):
                        raw = remove_body_pages(raw, base.prepared, action, opt.omit_copyright, check)
                        old = positions[False]
                        if isinstance(action, BodyColumns):
                            positions[False] = action.start[0]
                        else:
                            positions[False] -= sum(max(0, min(b, old) - a + 1) for a, b in action)
                    else:
                        raw = edited
                    base = None
                pending = None
                building = True

                def active():
                    if lifetime.is_set() or (building and stop.is_set()):
                        raise Stopped()

                if base:
                    prior = base.prepared[1]
                    prior.set_rail(opt.half_rail, check)
                    old = positions[False]
                    start = prior.content[old].origin
                    far = old >= 8 or anchor is not None or raw.origins[-1] > 80000 or len(raw.lines) > 2000
                    anchor = raw.retained(start if anchor is None else anchor, opt.omit_copyright)
                    if (far and visible == "封面" and opt.cover and opt.traditional == base.options.traditional
                            and opt.omit_copyright == base.options.omit_copyright):
                        send("local", (None, anchor, visible, None))
                        return
                    if (far and visible in ("正文", "诗词") and delta is None and opt.cover == base.options.cover
                            and (not base.matches(opt) or anchor != start)):
                        draft = raw.excerpt(anchor, opt.omit_copyright)
                        opening = None
                        if opt.cover and (opt.traditional != base.options.traditional
                                          or opt.omit_copyright != base.options.omit_copyright):
                            # Read the credit from the opening, not from the local excerpt.
                            opening = Book(raw.title, raw.author)
                            for i, line in enumerate(raw.lines):
                                if opt.omit_copyright and i in raw.excluded:
                                    continue
                                opening.lines.append(line)
                                if len(opening.lines) == 21:
                                    break
                            opening = prepare_book(opening, opt.traditional, check)
                        prepared = prepare(path, opt, check, lambda *_: None, True, draft)
                        plan = prepared[1]
                        plan.local_position = (prior.index_span[0] if prior.index_span else len(prior.index)) + old
                        with TemporaryDirectory() as folder:
                            file, i = preview_leaf(path, Path(folder) / "leaf.pdf", prepared, opt, len(plan.index), check, [])
                            with pdfium.PdfDocument(file) as doc:
                                send("local", (raster(doc, i), anchor, visible, opening))
                        return
                if base and base.matches(opt):
                    prepared = base.prepared
                else:
                    prepared = prepare(path, opt, active, lambda *_: None, True, raw)
                book, plan = prepared
                if kind == "edit":
                    plan.extend(False, positions[False])
                    plan.sample = min(positions[False], plan.ready_body - 1)
                if base:
                    plan.index_sample = (positions[True] if prior is plan else
                                         plan.index_page(prior.index_origin(positions[True]), check))
                    if prior is plan and anchor == start and delta is None:
                        plan.sample = old
                    elif far and visible not in ("正文", "诗词"):
                        pending = anchor
                        plan.sample = 0
                    else:
                        plan.sample = plan.body_page(anchor, delta or 0, check)
                building = False
                check()
                with TemporaryDirectory() as folder:
                    proof = Path(folder) / "preview.pdf"
                    info = render(path, proof, prepared, opt, True, check, lambda *_: None)
                    images = []
                    with pdfium.PdfDocument(proof) as doc:
                        for i, label in enumerate(info.labels):
                            check()
                            images.append(raster(doc, i, label == "封面"))
                    # Batch exports can evict the worker cache while this book stays selected.
                    self.prepared = prepared
                    self.key = None
                    send("pages", (info, images, opt.face, Progress.snapshot(book, plan),
                                   plan.sample if plan else 0, plan.index_sample if plan else 0,
                                   Preview(path, raw, prepared, opt), pending, action))
            elif kind == "paint":
                opt, positions, turn, previous, jump, base = args
                path, prepared = base.path, base.prepared
                book, plan = prepared
                if plan:
                    plan.set_rail(opt.half_rail, check)
                if jump:
                    target = (plan.target(positions[True], *jump, check) if plan else
                              edition_target(path, book, positions[True], *jump))
                    if target is None:
                        send("miss", None)
                        return
                    turn = False, target
                if turn and plan:
                    plan.extend(*turn)
                state = Progress.snapshot(book, plan)
                requests = dict(positions) if not turn else {turn[0]: turn[1]}
                if state.body != previous.body:
                    requests[True] = positions[True]
                if state.extra and (not turn or state.extra != previous.extra):
                    requests[None] = state.extra[1]
                images = {}
                warnings = preview_warnings(book, plan) if plan else None
                with TemporaryDirectory() as folder:
                    for toc, page in requests.items():
                        check()
                        offset = 0 if toc else len(plan.index) if plan else state.index
                        file, i = preview_leaf(path, Path(folder) / "leaf.pdf", prepared, opt, offset + page, check, warnings)
                        with pdfium.PdfDocument(file) as doc:
                            images[toc] = raster(doc, i)
                send("painted", (state, images, turn, warnings, jump))
            else:
                jobs, folder = args
                for i, (path, opt, edited) in enumerate(jobs):
                    check()
                    send("start", path)

                    def progress(value, text, i=i, path=path):
                        send(
                            "progress",
                            ((i + value) / len(jobs), f"{i + 1}/{len(jobs)} · {path.name} · {text}"),
                        )

                    try:
                        plan = prepare(path, opt, check, progress, raw=edited) if edited else self.get(path, opt, check, progress)
                        result = export(path, folder, opt, check, progress, plan)
                        send("result", (path, result, ""))
                    except Stopped:
                        raise
                    except DOCUMENT_ERRORS as exc:
                        send("result", (path, None, str(exc) or type(exc).__name__))
        except Stopped:
            pass
        except DOCUMENT_ERRORS as exc:
            send("error", str(exc) or type(exc).__name__)
        finally:
            send("finished", kind)


def label(s, size=13, color="#1e2926", bold=False):
    w = QLabel(s)
    w.setTextFormat(Qt.TextFormat.PlainText)
    w.setStyleSheet(f"font-size:{size}px;color:{color};font-weight:{600 if bold else 400};")
    return w


def button(s, action, style=""):
    w = QPushButton(s)
    w.setObjectName(style)
    w.setCursor(Qt.CursorShape.PointingHandCursor)
    w.clicked.connect(lambda: action())
    return w


def cover_icon(color, custom):
    icon = QPixmap(58, 42)
    icon.fill(Qt.GlobalColor.transparent)
    painter = QPainter(icon)
    painter.setRenderHint(QPainter.RenderHint.Antialiasing)
    painter.setPen(Qt.PenStyle.NoPen)
    painter.setBrush(QColor(color))
    painter.drawRoundedRect(0, 0, 58, 42, 6, 6)
    paper, ink = Options(color=color, custom_color=custom).slip_colors
    painter.setBrush(QColor(paper))
    painter.setPen(QColor(ink))
    painter.drawRect(8, 4, 10, 28)
    painter.end()
    return QIcon(icon)


def row(parent, *widgets, space=9):
    line = QHBoxLayout()
    line.setSpacing(space)
    for w in widgets:
        if w is None:
            line.addStretch()
        elif isinstance(w, int):
            line.addSpacing(w)
        else:
            line.addWidget(w)
    parent.addLayout(line)
    return line


class Switch(QCheckBox):
    def __init__(self, name, on):
        super().__init__()
        self.setChecked(on)
        self.setAccessibleName(name)
        self.setFixedSize(44, 22)
        self.setCursor(Qt.CursorShape.PointingHandCursor)

    def hitButton(self, pos):
        return self.rect().contains(pos)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        if not self.isEnabled():
            p.setOpacity(0.5)
        p.setPen(QPen(QColor("#72998f"), 1) if self.hasFocus() else Qt.PenStyle.NoPen)
        p.setBrush(QColor(INK if self.isChecked() else "#dededc"))
        p.drawRoundedRect(0, 1, 44, 20, 10, 10)
        p.setBrush(QColor("white"))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawRoundedRect(18 if self.isChecked() else 2, 3, 24, 16, 8, 8)


class Delegate(QStyledItemDelegate):
    def sizeHint(self, option, index):
        return QSize(100, 60)

    def paint(self, p, option, index):
        job = self.parent().window().jobs[index.row()]
        r = option.rect.adjusted(0, 1, 0, -2)
        p.save()
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setPen(Qt.PenStyle.NoPen)
        if option.state & QStyle.StateFlag.State_Selected:
            p.setBrush(QColor("#eaf0ed"))
            p.drawRoundedRect(r, 7, 7)
        p.setBrush(QColor("#dfe9e5"))
        p.drawRoundedRect(r.x() + 12, r.y() + 13, 43, 31, 6, 6)

        def draw(x, y, w, text, size, color, bold=False, center=False):
            f = QFont(option.font)
            f.setPixelSize(size)
            f.setBold(bold)
            p.setFont(f)
            p.setPen(QColor(color))
            s = p.fontMetrics().elidedText(text, Qt.TextElideMode.ElideMiddle, w)
            p.drawText(
                QRect(r.x() + x, r.y() + y, w, 22),
                ALIGN.AlignCenter if center else ALIGN.AlignVCenter | ALIGN.AlignLeft,
                s,
            )

        draw(12, 17, 43, job.path.suffix[1:].upper(), 10, INK, True, True)
        available = r.width() - 155
        draw(65, 7, available, job.path.name, 14, "#202a27", True)
        draw(
            65,
            29,
            available,
            job.error or (job.output.path.name if job.output else job.path.parent.name),
            11,
            SEAL if job.error else MUTED,
        )
        draw(
            r.width() - 85,
            17,
            48,
            job.state,
            12,
            SEAL if job.state in ("需核对", "失败") else MUTED,
            False,
            True,
        )
        draw(r.width() - 32, 17, 25, "×", 17, MUTED, False, True)
        p.restore()


class ClickablePage(QLabel):
    clicked = Signal(float, float)

    def mouseReleaseEvent(self, event):
        pix = self.pixmap()
        if event.button() != Qt.MouseButton.LeftButton or not pix or pix.isNull():
            return
        size = pix.deviceIndependentSize()
        x = event.position().x() - (self.width()-size.width())/2
        y = event.position().y() - (self.height()-size.height())/2
        if 0 <= x < size.width() and 0 <= y < size.height():
            self.clicked.emit(x*550/size.width(), y*778/size.height())


class Proof(ClickablePage):

    def __init__(self):
        super().__init__()
        self.setAlignment(ALIGN.AlignCenter)
        self.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Ignored)
        self.setWordWrap(True)
        self.setTextFormat(Qt.TextFormat.PlainText)
        self.image = None
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        shadow = QGraphicsDropShadowEffect(self)
        shadow.setBlurRadius(22)
        shadow.setOffset(0, 3)
        shadow.setColor(QColor(0, 0, 0, 57))
        self.setGraphicsEffect(shadow)

    def resizeEvent(self, event):
        self.redraw()

    def redraw(self):
        if self.image is not None and not self.size().isEmpty():
            scale = self.devicePixelRatioF()
            pix = self.image.scaled(
                self.size() * scale,
                Qt.AspectRatioMode.KeepAspectRatio,
                Qt.TransformationMode.SmoothTransformation,
            )
            pix.setDevicePixelRatio(scale)
            self.setPixmap(pix)

class Window(QWidget):
    request = Signal(str, object, object)

    def __init__(self, paths=(), settings=None):
        super().__init__()
        self.setWindowTitle("墨叶 · 古籍排印")
        self.setAcceptDrops(True)
        self.setMinimumSize(930, 625)
        self.resize(1050, min(755, self.screen().availableGeometry().height() - 60))
        self.setStyleSheet(STYLE)
        self.jobs, self.images = [], []
        self.info = self.task = None
        self.tab = 0
        self.ranges = {}
        self.base = self.anchor = self.local_opening = None
        self.turning = False
        self.zoom_view = None
        self.current = -1
        self.preview_stop = Event()
        self.paint_stop = Event()
        self.slip_stop = Event()
        self.custom_slip = None
        self.changing_face = False
        self.progress = None
        self.settings = settings or QSettings("Moye", "InkLeaf")
        get = self.settings.value
        folder = Path(get("directory", ""))
        if not get("directory") or not folder.is_dir():
            folder = Path(QStandardPaths.writableLocation(QStandardPaths.StandardLocation.DownloadLocation))
            if not folder.is_dir():
                folder = Path.home()
        self.folder = folder
        face = get("face", "kai")
        color = QColor(get("color", SCHEMES["松墨"][0]))
        if self.settings.contains("wood"):
            if get("wood", False, type=bool):
                self.settings.setValue("vermilion", True)
            self.settings.remove("wood")
        self.opt = Options(
            get("traditional", False, type=bool),
            get("smart", True, type=bool),
            get("cover", True, type=bool),
            face if face in FACES else "kai",
            color.name().upper() if color.isValid() else SCHEMES["松墨"][0],
            get("vermilion", False, type=bool),
            get("half_rail", False, type=bool),
            get("omit_copyright", False, type=bool),
            custom_color=color.isValid() and (get("solid", False, type=bool)
                                              or get("custom_color", self.settings.contains("color"), type=bool)),
        )
        self.thread = QThread(self)
        self.worker = Worker()
        self.worker.moveToThread(self.thread)
        self.request.connect(self.worker.run)
        self.worker.event.connect(self.receive)
        self.thread.finished.connect(self.worker.deleteLater)
        self.build()
        self.thread.start()
        self.controls()
        if paths:
            self.add(paths)
        else:
            self.preview()

    def build(self):
        layout = QHBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(0)

        def panel(name, margins, spacing):
            w = QWidget()
            w.setObjectName(name)
            layout.addWidget(w, 1)
            box = QVBoxLayout(w)
            box.setContentsMargins(*margins)
            box.setSpacing(spacing)
            return box

        self.settings_layout = left = panel("left", (24, 24, 24, 24), 10)
        left.parentWidget().setMaximumWidth(480)
        right = panel("paper", (20, 14, 20, 14), 9)
        icon = QLabel()
        icon.setPixmap(self.windowIcon().pixmap(52, 52))
        self.files = button("＋  添加文档", self.choose)
        self.files.setToolTip("选择多个文档（Ctrl+O）")
        self.directory = button("文件夹", self.choose_folder)
        self.directory.setToolTip("添加文件夹（Ctrl+Shift+O）")
        brand = QWidget()
        v = QVBoxLayout(brand)
        v.setContentsMargins(0, 0, 0, 0)
        v.setSpacing(1)
        v.addWidget(label("墨叶", 25, INK, True))
        v.addWidget(label("古籍竖排  ·  PDF / EPUB 固定版", 12, MUTED))
        row(left, icon, brand, None, self.directory, self.files)
        self.count = label("0", 12, MUTED)
        self.count.setStyleSheet("color:#5c645e;border-radius:9px;background:#f1f2f0;padding:1px 7px;")
        self.clear = button("清空", lambda: self.remove(None), "flat")
        self.clear.setToolTip("仅清空队列，不删除文件")
        row(left, label("转换队列", bold=True), self.count, None, self.clear)
        self.stack = QStackedWidget()
        self.stack.setMinimumHeight(100)
        left.addWidget(self.stack, 1)
        self.drop = button("", self.choose, "drop")
        self.drop.setToolTip("点击选择多个文档")
        self.drop.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        drop = QVBoxLayout(self.drop)
        drop.setSpacing(10)
        drop.addStretch()
        for s, size in (
            ("⇩", 32),
            ("拖入文档或文件夹", 16),
            ("EPUB  /  TXT  /  DOCX  /  文字版 PDF\nKindle：MOBI  /  AZW  /  AZW3（无 DRM）", 12),
        ):
            w = label(s, size, INK if size > 12 else MUTED)
            w.setAlignment(ALIGN.AlignCenter)
            w.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents)
            drop.addWidget(w, 0, ALIGN.AlignCenter)
        drop.addStretch()
        self.stack.addWidget(self.drop)
        self.queue = QListWidget()
        self.queue.setAcceptDrops(False)
        self.queue.setUniformItemSizes(True)
        self.queue.setItemDelegate(Delegate(self.queue))
        self.queue.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.queue.currentRowChanged.connect(self.select)
        self.queue.viewport().installEventFilter(self)
        self.queue.itemDoubleClicked.connect(lambda _: self.open_result())
        self.queue.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.queue.customContextMenuRequested.connect(self.menu)
        self.stack.addWidget(self.queue)
        self.switches = {}

        def switches(first, second):
            line = QHBoxLayout()
            line.setSpacing(20)
            for key, name, hint in (first, second):
                if key == second[0]:
                    divider = QFrame()
                    divider.setFixedSize(1, 16)
                    divider.setStyleSheet("background:#dededb;")
                    line.addWidget(divider)
                w = Switch(name, getattr(self.opt, key))
                w.setToolTip(hint)
                w.toggled.connect(lambda on, k=key: self.configure(**{k: on}))
                self.switches[key] = w
                caption = label(name, bold=True)
                caption.setBuddy(w)
                caption.setToolTip(hint)
                line.addWidget(caption, 1)
                line.addWidget(w)
            left.addLayout(line)

        def field(title):
            caption = label(title, bold=True)
            caption.setFixedWidth(42)
            return caption

        self.fonts = self.font_menu()
        self.fonts.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self.fonts.setMinimumHeight(29)
        row(left, field("字体"), self.fonts, space=6)

        def choices(title, labels, key, hint):
            buttons = []
            for active, text in enumerate(labels):
                w = button(text, lambda value=bool(active): self.configure(**{key: value}), "face")
                w.setToolTip(hint)
                w.setCheckable(True)
                w.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
                buttons.append(w)
            row(left, field(title), *buttons, space=6)
            return buttons

        self.punctuation = choices("标点", ("原有样式", "朱色句读"), "vermilion",
                                   "朱色句读：朱笔圈点，隐藏引号与夹注外括号，保留原文字层。")
        self.rails = choices("版心", ("完整版心", "半边版心"), "half_rail",
                             "半边版心：从目录起两面一叶，正面在左，反面在右。")
        divider = QFrame()
        divider.setFixedHeight(1)
        divider.setStyleSheet("background:#dededb;")
        left.addWidget(divider)
        switches(("smart", "智能排版", "识别诗词、署名、题序和评注，配对注号可双向跳转。"),
                 ("traditional", "简转繁", "本地使用 OpenCC 转为繁体，专名请核对。"))
        switches(("omit_copyright", "移除版权页", "仅在预览和导出中跳过可明确识别的独立版权页或章节，不改原件。"),
                 ("cover", "自动封面", "生成题签封面，关闭后从目录开始。"))
        self.title_box = QWidget()
        title_row = QHBoxLayout(self.title_box)
        title_row.setContentsMargins(0, 0, 0, 0)
        title_row.setSpacing(5)

        def cover_field(name, key, stretch):
            title_row.addWidget(label(name, bold=True))
            field = QLineEdit()
            field.setAccessibleName(name)
            field.setToolTip("清空可隐藏署名。点右侧箭头恢复自动识别。" if key == "cover_author"
                             else "只改当前书的封面，清空后恢复自动书名。")
            field.setStyleSheet("QLineEdit {border:1px solid #cfd7d3;border-radius:6px;padding:4px 7px;}"
                                "QLineEdit:focus {border-color:#276555;}")
            field.textChanged.connect(lambda text: self.edit_cover(key, text))
            field.editingFinished.connect(lambda: self.sync_cover_fields(force=field))
            title_row.addWidget(field, stretch)
            reset = button("↺", lambda: self.reset_cover(key, field), "flat")
            reset.setFixedWidth(22)
            reset.setStyleSheet("font-size:17px;")
            reset.setAccessibleName("恢复自动" + name)
            reset.setToolTip("恢复自动识别的" + name)
            title_row.addWidget(reset)
            return field, reset

        self.cover_title, self.auto_title = cover_field("封面标题", "cover_title", 3)
        title_row.addSpacing(6)
        self.cover_author, self.auto_author = cover_field("作者", "cover_author", 2)
        left.addWidget(self.title_box)
        self.palette_box = QWidget()
        colors = QVBoxLayout(self.palette_box)
        colors.setContentsMargins(0, 0, 0, 0)
        colors.setSpacing(5)
        palette = row(colors, field("配色"), space=5)
        self.custom_box = QWidget()
        classic = QHBoxLayout(self.custom_box)
        classic.setContentsMargins(0, 0, 0, 0)
        classic.setSpacing(5)
        classic.addWidget(field("底色"))
        def swatch(name, width=35):
            w = QToolButton()
            w.setFixedSize(width, 43)
            w.setText(name)
            w.setCheckable(True)
            w.setToolButtonStyle(Qt.ToolButtonStyle.ToolButtonTextUnderIcon)
            w.setIconSize(QSize(29, 21))
            w.setCursor(Qt.CursorShape.PointingHandCursor)
            return w

        self.swatches = {}
        for custom, layout, choices in ((False, palette, SCHEMES), (True, classic, COLORS)):
            for name, value in choices.items():
                color = value if custom else value[0]
                w = swatch(name)
                w.setIcon(cover_icon(color, custom))
                w.setToolTip(f"{name}  {color}")
                w.clicked.connect(lambda _, c=color, legacy=custom: self.recolor(c, legacy))
                layout.addWidget(w)
                self.swatches[color] = w
        self.custom_scheme = swatch("自定义", 47)
        self.custom_scheme.setToolTip("保留当前底色，改用白底题签，可自由取色")
        self.custom_scheme.clicked.connect(lambda: self.recolor(self.opt.color))
        palette.addWidget(self.custom_scheme)
        palette.addStretch()
        classic.addStretch()
        classic.addWidget(button("取色", self.custom, "flat"))
        self.chip = button("", self.custom)
        self.chip.setFixedSize(42, 22)
        self.chip.setAccessibleName("自定义封面底色")
        self.chip.setToolTip("选择任意底色")
        classic.addWidget(self.chip)
        colors.addWidget(self.custom_box)
        left.addWidget(self.palette_box)
        self.location = button("", lambda: self.open_path(self.folder), "flat")
        self.change = button("更改…", self.choose_output)
        self.output_format = QComboBox()
        self.output_format.setAccessibleName("输出格式")
        self.output_format.setToolTip("PDF 可检索；EPUB 以整页图片保留版式，需支持固定版的阅读器。")
        self.output_format.addItem("PDF", False)
        self.output_format.addItem("EPUB 固定版", True)
        self.output_format.currentIndexChanged.connect(self.choose_format)
        row(left, field("保存到"), self.location, None, self.change, self.output_format, space=6)
        line = QFrame()
        line.setFixedHeight(1)
        line.setStyleSheet("background:#dededb;")
        left.addWidget(line)
        self.status = label("", 12, MUTED)
        self.set_status("")
        self.status.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self.bar = QProgressBar()
        self.bar.setRange(0, 1000)
        self.bar.setTextVisible(False)
        self.bar.setFixedHeight(4)
        self.bar.hide()
        footer = QHBoxLayout()
        stack = QVBoxLayout()
        stack.setSpacing(5)
        stack.addWidget(self.status)
        stack.addWidget(self.bar)
        footer.addLayout(stack, 1)
        self.generate = button("生成 PDF", self.start_or_stop, "primary")
        footer.addWidget(self.generate)
        left.addLayout(footer)
        self.preview_title = label("排版示例", 16, bold=True)
        self.tabs = []
        for i in range(4):
            w = button("", lambda n=i: self.show_page(n), "tab")
            w.setCheckable(True)
            w.hide()
            self.tabs.append(w)
        self.zoom = button("⤢", self.enlarge, "flat")
        self.zoom.setToolTip("放大预览")
        self.zoom.setStyleSheet("font-size:19px;")
        self.zoom.hide()
        row(right, self.preview_title, None, *self.tabs, self.zoom, space=3)
        self.preview_title.setMinimumHeight(32)
        self.proof = Proof()
        self.proof.clicked.connect(self.page_click)
        right.addWidget(self.proof, 1)
        self.edit_buttons = []
        self.column_bars = []
        self.column_points = None
        self.pagers = [self.pager(right)]
        self.summary = label("", 12, MUTED)
        self.view = button("打开 PDF", self.open_result, "flat")
        self.details = button("详情", self.report, "flat")
        row(right, self.summary, None, self.view, self.details)
        for key, action in (
            ("Ctrl+O", self.choose),
            ("Ctrl+Shift+O", self.choose_folder),
            ("Delete", self.delete_selection),
            ("Ctrl+Return", self.start_or_stop),
            ("F1", lambda: self.open_path(Path(__file__).with_name("使用说明.txt"))),
        ):
            QShortcut(key, self, activated=action)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        compact = event.size().height() < 700
        inset = 14 if compact else 24
        self.settings_layout.setContentsMargins(24, inset, 24, inset)
        self.settings_layout.setSpacing(7 if compact else 10)

    @property
    def selected(self):
        return self.jobs[self.current] if 0 <= self.current < len(self.jobs) else None

    def message(self, s):
        QMessageBox.information(self, "墨叶", s)

    def set_status(self, s=""):
        s = s or ("固定版图片页，不支持正文搜索" if self.opt.epub else "重名自动编号，不覆盖原件")
        self.status.setToolTip(s)
        self.status.setText(
            self.status.fontMetrics().elidedText(
                s, Qt.TextElideMode.ElideMiddle, max(200, self.status.width())
            )
        )

    def controls(self):
        busy = self.task is not None
        self.update_pagers()
        for w in [
            self.files,
            self.directory,
            self.change,
            self.output_format,
            self.drop,
            self.palette_box,
            self.switches["cover"],
        ]:
            w.setEnabled(not busy)
        self.clear.setEnabled(bool(self.jobs) and not busy)
        fixed = self.info and self.info.existing and len(self.jobs) == 1
        for w in [self.fonts, *self.punctuation, *self.rails,
                  self.switches["smart"], self.switches["traditional"], self.switches["omit_copyright"]]:
            w.setEnabled(not busy and not fixed)
        self.count.setText(str(len(self.jobs)))
        self.stack.setCurrentIndex(int(bool(self.jobs)))
        self.queue.setEnabled(not busy)
        self.queue.viewport().update()
        self.location.setText(
            "▱  "
            + self.location.fontMetrics().elidedText(
                self.folder.name or str(self.folder), Qt.TextElideMode.ElideMiddle, 140
            )
        )
        self.location.setToolTip(str(self.folder))
        self.palette_box.setVisible(self.opt.cover)
        self.title_box.setVisible(self.opt.cover and self.selected is not None)
        self.title_box.setEnabled(not busy)
        self.auto_title.setEnabled(bool(self.selected and self.selected.cover_title))
        self.auto_author.setEnabled(bool(self.selected and self.selected.cover_author is not None))
        with QSignalBlocker(self.fonts):
            self.fonts.setCurrentIndex(self.fonts.findData(self.opt.face))
        for active, w in enumerate(self.punctuation):
            w.setChecked(active == self.opt.punctuation)
        for active, w in enumerate(self.rails):
            w.setChecked(active == self.opt.half_rail)
        self.custom_box.setVisible(self.opt.custom_color)
        self.custom_scheme.setChecked(self.opt.custom_color)
        for color, w in self.swatches.items():
            classic = color in COLORS.values()
            w.setChecked(color == self.opt.color and self.opt.custom_color == classic)
        if self.chip.property("color") != self.opt.color:
            self.custom_scheme.setIcon(cover_icon(self.opt.color, True))
            self.chip.setProperty("color", self.opt.color)
            self.chip.setToolTip(f"选择任意底色 · {self.opt.color}")
            self.chip.setStyleSheet(
                f"QPushButton {{background-color:{self.opt.color};border:2px solid #e7e8e5;border-radius:10px;min-height:18px;max-height:18px;padding:0;}}"
            )
        self.generate.setEnabled(
            bool(self.jobs) and self.task != "scan" and not (busy and self.stop.is_set())
        )
        if self.task == "batch":
            self.generate.setText("正在停止…" if self.stop.is_set() else "停止")
        else:
            self.generate.setText(
                ("重新生成 " if self.jobs and all(j.output for j in self.jobs) else "生成 ") + self.opt.format_name
            )
        self.bar.setVisible(self.task == "batch")
        job = self.selected
        self.preview_title.setText("版面预览" if job else "排版示例")
        self.view.setText("打开 " + self.opt.format_name)
        self.view.setVisible(bool(job and job.output))
        self.details.setVisible(bool(job))
        info = (job.output if job else None) or self.info
        rights = (info is self.info and self.anchor is not None and self.base.raw.skipped
                  and self.base.options.omit_copyright != self.opt.omit_copyright)
        self.summary.setText(
            "添加文档后，这里会显示实际排版"
            if not job
            else ""
            if not info
            else "成书仅调整封面 · 更改排版请导入原件"
            if info.existing
            else (f"已跳过 {self.base.raw.skipped} 个独立版权页或章节" if self.opt.omit_copyright else "已保留版权页")
            if rights
            else f"按需预览 · 正文已排 {self.progress.body} 页 · 目录 {info.entries} 项"
            if info is self.info and not (self.progress.index_done and self.progress.body_done)
            else f"{info.pages} 页  ·  {info.entries} 项目录"
        )
        n = len(self.preview_warnings(info)) if info else 0
        self.details.setText(f"需核对 {n} 项" if n else "详情")
        self.details.setStyleSheet(f"color:{SEAL if n else INK};")

    def reset(self):
        for j in self.jobs:
            j.output, j.error = None, ""
        for i, j in enumerate(self.jobs):
            self.queue.item(i).setToolTip(str(j.path))
        self.set_status()

    def choose_format(self):
        if not self.task:
            self.opt = replace(self.opt, epub=self.output_format.currentData())
            self.reset()
            self.controls()

    def configure(self, **options):
        if self.task:
            return
        if all(getattr(self.opt, key) == value for key, value in options.items()):
            self.controls()
            return
        self.cancel_columns()
        for name, value in options.items():
            self.settings.setValue(name, value)
        self.opt = replace(self.opt, **options)
        self.reset()
        if not self.info or (self.info.existing and "cover" in options):
            self.preview()
        elif self.info.existing:
            self.controls()
        elif not self.base.matches(self.opt) or self.anchor is not None or self.opt.cover != self.base.options.cover:
            self.restore()
        else:
            self.controls()
            self.repaint_pages()

    def delete_selection(self):
        for field in (self.cover_title, self.cover_author):
            if field.hasFocus():
                field.del_()
                return
        self.remove(self.current)

    def sync_cover_fields(self, force=None):
        job = self.selected
        book = self.local_opening or (self.base.prepared[0] if self.base and job else None)
        for field, manual, automatic in (
            (self.cover_title, job.cover_title if job else "", short_title(book.title) if book else ""),
            (self.cover_author, job.cover_author if job else "", book.author if book else ""),
        ):
            if field is not force and field.hasFocus() and field.isModified():
                continue
            text = automatic if manual is None or (field is self.cover_title and not manual) else manual
            if field.text() != text:
                with QSignalBlocker(field):
                    field.setText(text)
                    field.setCursorPosition(0)

    def reset_cover(self, key, field):
        self.edit_cover(key, None if key == "cover_author" else "")
        self.sync_cover_fields(force=field)

    def edit_cover(self, key, text):
        job = self.selected
        if not job or self.task or not self.opt.cover:
            return
        previous = getattr(job, key)
        value = "" if text is not None and not text.strip() else text
        setattr(job, key, value)
        if previous != value:
            job.output, job.error = None, ""
            self.queue.item(self.current).setToolTip(str(job.path))
            self.set_status()
            self.refresh_slip()
        if self.info and self.info.labels[0] == "封面":
            self.show_page(0, editing=True)
        self.controls()

    def refresh_slip(self):
        self.slip_stop.set()
        self.slip_stop = Event()
        job = self.selected
        changed = job and (job.cover_title or job.cover_author is not None)
        if not self.opt.cover or not self.base or not (changed or self.local_opening or
                                                       self.opt.slip_colors != self.base.options.slip_colors):
            self.custom_slip = None
            return
        options = replace(self.opt, cover_title=job.cover_title, cover_author=job.cover_author) if job else self.opt
        self.request.emit("slip", self.slip_stop, (self.local_opening or self.base.prepared[0], options))

    def recolor(self, color, custom=True):
        if self.task or not self.opt.cover:
            return
        updated = replace(self.opt, color=color, custom_color=custom)
        if updated != self.opt:
            self.opt = updated
            self.settings.remove("solid")
            for name in ("color", "custom_color"):
                self.settings.setValue(name, getattr(self.opt, name))
            self.reset()
            self.refresh_slip()
        self.controls()
        if self.images:
            self.show_page(0, editing=True)

    def custom(self):
        old = self.opt
        picker = QColorDialog(QColor(old.color), self)
        picker.setWindowTitle("自定义封面底色")
        picker.currentColorChanged.connect(lambda c: self.recolor(c.name().upper()))
        if not picker.exec():
            self.recolor(old.color, old.custom_color)
        else:
            self.recolor(picker.selectedColor().name().upper())
        picker.deleteLater()

    def choose(self):
        if not self.task:
            files, _ = QFileDialog.getOpenFileNames(self, "添加文档", "", "文档 (*.epub *.mobi *.azw *.azw3 *.txt *.docx *.pdf)")
            if files:
                self.add(files)

    def choose_folder(self):
        if not self.task and (s := QFileDialog.getExistingDirectory(self, "添加文件夹")):
            self.add([s])

    def choose_output(self):
        if s := QFileDialog.getExistingDirectory(self, f"选择 {self.opt.format_name} 输出目录", str(self.folder)):
            self.folder = Path(s)
            self.settings.setValue("directory", s)
            self.reset()
            self.controls()

    def dragEnterEvent(self, e):
        if not self.task and any(url.isLocalFile() for url in e.mimeData().urls()):
            e.acceptProposedAction()
            self.stack.setStyleSheet("QStackedWidget {border:2px dashed #276555; border-radius:12px;}")

    def dragLeaveEvent(self, e):
        self.stack.setStyleSheet("")

    def dropEvent(self, e):
        self.stack.setStyleSheet("")
        self.add([url.toLocalFile() for url in e.mimeData().urls() if url.isLocalFile()])
        e.acceptProposedAction()

    def add(self, paths):
        if self.task:
            return
        self.stop, self.task = Event(), "scan"
        self.set_status("正在查找文档…")
        self.controls()
        self.request.emit("scan", self.stop, [Path(p).absolute() for p in paths])

    def eventFilter(self, obj, event):
        if obj is self.queue.viewport() and event.type() == QEvent.Type.MouseButtonPress and not self.task:
            pos = event.position().toPoint()
            index = self.queue.indexAt(pos)
            if index.isValid() and self.queue.visualRect(index).right() - pos.x() < 34:
                self.remove(index.row())
                return True
        return super().eventFilter(obj, event)

    def remove(self, i):
        if self.task or not self.jobs:
            return
        self.queue.blockSignals(True)
        if i is None:
            self.jobs.clear()
            self.queue.clear()
        elif 0 <= i < len(self.jobs):
            self.queue.takeItem(i)
            self.jobs.pop(i)
        self.queue.blockSignals(False)
        self.set_status()
        self.select(self.queue.currentRow())

    def select(self, i):
        for field in (self.cover_title, self.cover_author):
            field.clearFocus()
        self.current = i
        self.preview()

    def restore(self, delta=None):
        self.paint_stop.set()
        self.paint_stop = Event()
        self.turning = self.changing_face = True
        positions = {self.info.labels[i] == "目录": row[0] for i, row in self.ranges.items()}
        self.controls()
        self.request.emit("restore", self.paint_stop, (self.base.path, self.opt, self.base, positions,
                          self.info.labels[self.tab], self.anchor, delta, self.preview_stop, None, None))

    def preview(self):
        self.column_points = None
        self.preview_stop.set()
        self.paint_stop.set()
        self.slip_stop.set()
        self.custom_slip = None
        self.preview_stop = Event()
        self.tab = 0
        self.base = self.anchor = self.local_opening = None
        self.sync_cover_fields()
        self.ranges.clear()
        self.turning = False
        self.changing_face = False
        if self.zoom_view:
            self.zoom_view.window().reject()
        self.images, self.info, self.proof.image = [], None, None
        self.proof.setText("正在读取并排印开篇…")
        for w in [*self.tabs, self.zoom]:
            w.hide()
        self.controls()
        source = self.selected.path if self.selected else RES / "江南小記.txt"
        self.request.emit("preview", self.preview_stop, (source, self.opt, None, {}, "", None, None, self.preview_stop,
                          self.selected.edited if self.selected else None, None))

    def show_page(self, i, editing=False):
        changed = self.tab != i
        if changed:
            self.column_points = None
        self.tab = i
        self.update_pagers()
        for n, w in enumerate(self.tabs):
            w.setChecked(n == i)
        image = self.images[i]
        if self.info.labels[i] == "封面":
            if self.custom_slip is not None:
                image = self.custom_slip[0]
            pix = QPixmap(image.size())
            pix.fill(QColor(self.opt.color))
            painter = QPainter(pix)
            painter.drawImage(0, 0, image)
            painter.end()
        else:
            pix = QPixmap.fromImage(image)
            if self.column_points and not self.turning and not self.task and self.anchor is None:
                page = self.ranges[i][0]
                start, end = min(self.column_points), max(self.column_points)
                painter = QPainter(pix)
                painter.scale(pix.width() / 550, pix.height() / 778)
                painter.setPen(QColor(INK))
                painter.setBrush(QColor(28, 74, 66, 46))
                for slot, center in self.base.prepared[1].body_columns(page).items():
                    if start <= (page, slot) <= end:
                        painter.drawRect(QRectF(center-20.5, 56, 41, 666))
                painter.end()
        self.proof.image = pix
        self.proof.redraw()
        if self.zoom_view:
            if changed:
                self.zoom_detail.setChecked(False)
            for n, tab in enumerate(self.zoom_tabs):
                tab.setVisible(n < len(self.info.labels))
                if n < len(self.info.labels):
                    tab.setText(self.info.labels[n])
                    tab.setChecked(n == i)
            self.zoom_view.image = pix
            self.zoom_view.redraw()
        if changed and self.anchor is not None and not self.task and not editing:
            self.restore()

    def pager(self, layout):
        prev = button("‹  上一页", lambda: self.turn(-1), "flat")
        number = label("", 13, MUTED)
        following = button("下一页  ›", lambda: self.turn(1), "flat")
        edit = button("删页 ▾", self.edit_menu, "flat")
        self.edit_buttons.append(edit)
        pick = button("选列删除", self.toggle_columns, "flat")
        pick.setToolTip("点选首尾两列，可翻页。局部试排会先定位到正式正文页。")
        row(layout, None, prev, number, following, pick, edit, None, space=12)
        hint = label("", 12, INK, True)
        confirm = button("确认删除…", self.confirm_columns, "flat")
        confirm.setStyleSheet(f"color:{SEAL};")
        row(layout, None, hint, confirm, None)
        self.column_bars.append((pick, hint, confirm))
        return prev, number, following

    def cancel_columns(self):
        if self.column_points is not None:
            self.column_points = None
            self.show_page(self.tab)

    def toggle_columns(self):
        if self.column_points is not None:
            self.cancel_columns()
        elif (not self.task and not self.turning and self.selected and self.tab in self.ranges
              and self.info.labels[self.tab] in ("正文", "诗词") and not self.info.existing):
            self.column_points = []
            if self.anchor is not None:
                self.restore(0)
            else:
                self.update_pagers()

    def confirm_columns(self):
        if not self.column_points or len(self.column_points) != 2 or self.turning or self.task:
            return
        selection = BodyColumns(*sorted(self.column_points))
        base = self.base
        box = QMessageBox(self.zoom_view.window() if self.zoom_view else self)
        box.setWindowTitle("墨叶")
        box.setText(f"删除正文{selection.label}？")
        box.setInformativeText("包含首尾列及栏内夹注。后文自动接排，不修改原文件，可撤销。")
        remove = box.addButton("删除", QMessageBox.ButtonRole.DestructiveRole)
        box.setDefaultButton(box.addButton("取消", QMessageBox.ButtonRole.RejectRole))
        box.exec()
        if box.clickedButton() == remove and self.base is base and sorted(self.column_points or []) == [selection.start, selection.end]:
            self.edit_pages(selection)

    def edit_menu(self):
        parent = self.zoom_view.window() if self.zoom_view else self
        if self.info.existing:
            QMessageBox.information(parent, "墨叶", "墨叶成书不能重排，请导入原始文档。")
            return
        menu = QMenu(parent)
        button = self.edit_buttons[-1]
        if self.anchor is not None:
            menu.addAction("先定位到正式正文页", lambda: self.restore(0))
        else:
            page = self.ranges[self.tab][0] + 1
            menu.addAction(f"删除当前页（正文第 {page} 页）", lambda: self.confirm_pages(parent, str(page)))
            menu.addAction("输入多个页码或范围…", lambda: self.confirm_pages(parent, ""))
            if self.selected.original:
                menu.addSeparator()
                undo = menu.addAction("撤销上次删除", lambda: self.edit_pages("undo"))
                undo.setEnabled(self.selected.undo is not None)
                menu.addAction("恢复全部正文", lambda: self.edit_pages("restore"))
        menu.exec(button.mapToGlobal(button.rect().bottomLeft()))
        menu.deleteLater()

    def confirm_pages(self, parent, text):
        if not text:
            text, ok = QInputDialog.getText(parent, "删除正文页", "按当前正文预览页码输入，例如 1,3,5-8。\n不含封面和墨叶生成的目录。",
                                            text=str(self.ranges[self.tab][0] + 1))
            if not ok:
                return
        try:
            ranges = body_pages(text)
        except ValueError as exc:
            QMessageBox.information(parent, "墨叶", str(exc))
            return
        label = ", ".join(str(a) if a == b else f"{a}-{b}" for a, b in ranges)
        total = sum(b - a + 1 for a, b in ranges)
        box = QMessageBox(parent)
        box.setWindowTitle("墨叶")
        box.setText(f"删除正文第 {label} 页的内容？")
        box.setInformativeText(f"共 {total} 页。后文自动接排，换样式和导出时仍生效。不修改原文件，可撤销。")
        remove = box.addButton("删除", QMessageBox.ButtonRole.DestructiveRole)
        box.setDefaultButton(box.addButton("取消", QMessageBox.ButtonRole.RejectRole))
        box.exec()
        if box.clickedButton() == remove:
            self.edit_pages(ranges)

    def edit_pages(self, action):
        if self.task or self.turning or not self.selected or self.info.existing or self.anchor is not None:
            return
        self.cancel_columns()
        self.paint_stop.set()
        self.paint_stop = Event()
        self.turning = True
        prior = self.selected.undo if action == "undo" else self.selected.original
        self.controls()
        self.request.emit("edit", self.paint_stop, (self.base.path, self.opt, self.base,
                          {False: self.ranges[self.tab][0]}, "", None, None, self.preview_stop, prior, action))

    def update_pagers(self):
        current = self.ranges.get(self.tab)
        ready = not self.turning and not self.task
        body = bool(current and self.selected and self.info.labels[self.tab] in ("正文", "诗词"))
        picking = self.column_points is not None
        for pick, hint, confirm in self.column_bars:
            pick.setVisible(body and not self.info.existing)
            pick.setEnabled(ready)
            pick.setText("取消选列" if picking else "选列删除")
            hint.setVisible(picking)
            confirm.setVisible(picking)
            if picking:
                points = self.column_points
                confirm.setEnabled(ready and len(points) == 2 and self.anchor is None)
                if self.anchor is not None:
                    hint.setText("正在定位正文页…")
                elif not points:
                    hint.setText("点选起始列，可翻页选择结束列")
                elif len(points) == 1:
                    hint.setText(BodyColumns(points[0], points[0]).label + " 起 · 请点结束列")
                else:
                    hint.setText(BodyColumns(*sorted(points)).label)
        for edit in self.edit_buttons:
            edit.setVisible(body and not picking)
            edit.setEnabled(ready)
        for prev, number, following in self.pagers:
            for widget in (prev, number, following):
                widget.setVisible(current is not None)
            if current:
                page, total, done = current
                local = self.anchor is not None and self.info.labels[self.tab] != "目录"
                prev.setEnabled(ready and (page > 0 or (local and self.anchor > 0)))
                following.setEnabled(ready and (local or not done or page + 1 < total))
                number.setText("局部试排" if local else f"{page + 1} / {total if done else '…'}")

    def turn(self, delta):
        if self.turning or self.task or self.tab not in self.ranges:
            return
        page, total, done = self.ranges[self.tab]
        if self.anchor is not None and self.info.labels[self.tab] != "目录":
            self.restore(delta)
            return
        if 0 <= page + delta < total + int(not done):
            self.repaint_pages((self.info.labels[self.tab] == "目录", page + delta))

    def page_click(self, x, y):
        if self.task or self.turning or not self.info:
            return
        if self.column_points is not None:
            if self.anchor is None and 56 <= y < 722:
                page = self.ranges[self.tab][0]
                for slot, center in self.base.prepared[1].body_columns(page).items():
                    if center-20.5 <= x < center+20.5:
                        if len(self.column_points) == 2:
                            self.column_points.clear()
                        self.column_points.append((page, slot))
                        self.show_page(self.tab)
                        break
            return
        if self.info.labels[self.tab] == "目录":
            self.repaint_pages(jump=(x, y))
        elif not self.zoom_view:
            self.enlarge()

    def repaint_pages(self, turn=None, jump=None):
        self.paint_stop.set()
        self.paint_stop = Event()
        self.turning = True
        self.changing_face = turn is None and jump is None
        positions = {self.info.labels[i] == "目录": row[0] for i, row in self.ranges.items()}
        self.update_pagers()
        self.request.emit("paint", self.paint_stop, (self.opt, positions, turn, self.progress, jump, self.base))

    def font_menu(self):
        fonts = QComboBox()
        fonts.setAccessibleName("字体")
        fonts.setToolTip("更换正文字体，保留当前阅读位置。封面题签不变。")
        for key, (title, _) in FACES.items():
            fonts.addItem(title, key)
        fonts.setCurrentIndex(fonts.findData(self.opt.face))
        fonts.currentIndexChanged.connect(lambda i: self.configure(face=fonts.itemData(i)))
        return fonts

    def set_zoom_detail(self, detail):
        self.zoom_detail.setText("适合整页" if detail else "放大细节")
        size = self.zoom_scroll.viewport().size()
        scale = max(1.4, 1.6 * min(size.width()/550, size.height()/778)) if detail else 0
        self.zoom_view.setMinimumSize(round(550*scale), round(778*scale))

    def enlarge(self):
        dialog = QDialog(self)
        dialog.setWindowTitle(self.selected.path.name if self.selected else "排版示例")
        dialog.resize(830, min(900, self.screen().availableGeometry().height() - 90))
        layout = QVBoxLayout(dialog)
        self.zoom_tabs = []
        for i in range(len(self.tabs)):
            tab = button("", lambda n=i: self.show_page(n), "tab")
            tab.setCheckable(True)
            self.zoom_tabs.append(tab)
        self.zoom_detail = QPushButton("放大细节")
        self.zoom_detail.setCheckable(True)
        self.zoom_detail.toggled.connect(self.set_zoom_detail)
        row(layout, *self.zoom_tabs, None, self.zoom_detail, space=3)
        self.zoom_scroll = scroll = QScrollArea()
        self.zoom_view = view = Proof()
        view.setGraphicsEffect(None)
        view.clicked.connect(self.page_click)
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setWidget(view)
        scroll.setAlignment(ALIGN.AlignCenter)
        layout.addWidget(scroll, 1)
        self.show_page(self.tab)
        self.pagers.append(self.pager(layout))
        self.update_pagers()
        fonts = self.font_menu()
        fonts.setVisible(not self.info.existing)
        fonts.setEnabled(not self.task)
        def selector(title, buttons, key):
            box = QComboBox()
            box.addItems([w.text() for w in buttons])
            box.setAccessibleName(title)
            box.setCurrentIndex(int(getattr(self.opt, key)))
            box.currentIndexChanged.connect(lambda i: self.configure(**{key: bool(i)}))
            box.setVisible(not self.info.existing)
            box.setEnabled(not self.task)
            return box

        marks = selector("标点样式", self.punctuation, "vermilion")
        rails = selector("版心样式", self.rails, "half_rail")
        row(layout, fonts, marks, rails, None, button("完成", dialog.accept))
        dialog.exec()
        self.pagers.pop()
        self.edit_buttons.pop()
        self.column_bars.pop()
        self.zoom_view = self.zoom_scroll = None
        self.zoom_tabs = self.zoom_detail = None
        dialog.deleteLater()

    def open_path(self, path):
        if not QDesktopServices.openUrl(QUrl.fromLocalFile(str(path))):
            self.message(f"无法打开 {path}，请确认文件仍在原处。")

    def open_result(self):
        if self.selected and self.selected.output:
            self.open_path(self.selected.output.path)

    def menu(self, pos):
        i = self.queue.indexAt(pos).row()
        if i < 0:
            return
        self.queue.setCurrentRow(i)
        menu = QMenu(self)
        menu.addAction("打开原件所在文件夹", lambda: self.open_path(self.selected.path.parent))
        if self.selected.output:
            menu.addAction("打开 " + self.opt.format_name, self.open_result)
            menu.addAction("打开输出文件夹", lambda: self.open_path(self.selected.output.path.parent))
        menu.addAction("从队列移除", lambda: self.remove(i))
        menu.exec(self.queue.viewport().mapToGlobal(pos))

    def preview_warnings(self, info):
        if info is not self.info:
            return info.warnings
        warnings = info.warnings + list(self.custom_slip[1] if self.custom_slip else info.slip_warnings)
        if self.anchor is None or not self.base.raw.skipped:
            return warnings
        notice = self.base.raw.copyright_notice
        return [w for w in warnings if w != notice] + ([notice] if self.opt.omit_copyright else [])

    def report(self):
        j = self.selected
        info = j.output or self.info
        lines = [f"原件　{j.path}"]
        if j.output:
            lines.append(f"输出　{j.output.path}")
        if j.error:
            lines.append(j.error)
        if info:
            if info.pairs:
                lines.append(f"已配对 {info.pairs} 组注号，点击朱色注号可往返原文和注释。")
            lines.extend(self.preview_warnings(info))
        if not j.output:
            lines.append("预览仅检查所示样页的缺字。导出后可查看全书结果。")
        if self.opt.traditional:
            lines.append("自动简转繁，专名与多义字请人工核对。")
        lines.append("仅重排文字。点击目录跳转，点击版心返回。")
        dialog = QDialog(self)
        dialog.setWindowTitle("排版详情")
        dialog.resize(540, 350)
        layout = QVBoxLayout(dialog)
        text = QPlainTextEdit("\n\n".join(lines))
        text.setReadOnly(True)
        layout.addWidget(text)
        row(layout, None, button("完成", dialog.accept))
        dialog.exec()
        dialog.deleteLater()

    def start_or_stop(self):
        if self.task == "batch":
            self.stop.set()
            self.controls()
        elif self.jobs and not self.task:
            self.cancel_columns()
            if all(j.output for j in self.jobs):
                self.reset()
            self.stop, self.task = Event(), "batch"
            self.bar.setValue(0)
            self.set_status("准备排版")
            self.controls()
            pending = [(j.path, replace(self.opt, cover_title=j.cover_title, cover_author=j.cover_author), j.edited)
                       for j in self.jobs if not j.output]
            self.request.emit("batch", self.stop, (pending, self.folder))

    @Slot(str, object, object)
    def receive(self, kind, token, data):
        if token is self.slip_stop and not token.is_set():
            if kind == "slip":
                self.custom_slip = data
                if self.tab == 0 and self.opt.cover:
                    self.show_page(0)
                self.controls()
            elif kind == "error":
                self.message(data)
            return
        if token is self.preview_stop or token is self.paint_stop:
            if token.is_set():
                return
            if kind == "local":
                image, self.anchor, visible, self.local_opening = data
                self.sync_cover_fields()
                self.refresh_slip()
                if image is not None:
                    self.images[self.info.labels.index(visible)] = image
                self.turning = self.changing_face = False
                if self.info.labels[self.tab] != visible:
                    self.restore()
                else:
                    self.show_page(self.tab)
                    self.controls()
            elif kind == "pages":
                label = self.info.labels[self.tab] if self.info else None
                previous = next((self.images[i] for i in self.ranges if self.info.labels[i] != "目录"), None)
                action = data[-1]
                if action is not None:
                    if self.task:
                        self.turning = False
                        self.controls()
                        self.message("队列正在处理，未修改正文。")
                        return
                    job = self.selected
                    if isinstance(action, (list, BodyColumns)):
                        job.original = job.original or self.base.raw
                        job.undo = self.base.raw
                    else:
                        job.undo = None
                        if action == "restore":
                            job.original = None
                    job.edited = data[6].raw
                    job.output, job.error = None, ""
                    self.set_status()
                (self.info, self.images, face, self.progress, sample, index_sample, self.base, self.anchor, _) = data
                self.local_opening = None
                self.sync_cover_fields()
                self.refresh_slip()
                self.turning = self.changing_face = False
                self.ranges.clear()
                for w in self.tabs:
                    w.hide()
                if label:
                    self.tab = self.info.labels.index(label) if label in self.info.labels else int(self.opt.cover)
                state = self.progress
                for i, s in enumerate(self.info.labels):
                    w = self.tabs[i]
                    if s == "目录":
                        self.ranges[i] = (index_sample, state.index, state.index_done)
                    elif s in ("正文", "诗词"):
                        self.ranges[i] = (sample, state.body, state.body_done)
                        if self.anchor is not None and previous is not None:
                            self.images[i] = previous
                    w.setText(s)
                    w.show()
                self.zoom.show()
                if self.tab >= len(self.images):
                    self.tab = int(self.opt.cover)
                if face != self.opt.face and not self.info.existing:
                    self.repaint_pages()
                else:
                    self.show_page(self.tab)
                self.controls()
            elif kind == "miss":
                self.turning = False
                self.update_pagers()
            elif kind == "painted":
                state, images, turn, warnings, jump = data
                if warnings is not None:
                    self.info.warnings = list(dict.fromkeys(warnings))
                self.progress = state
                self.turning = self.changing_face = False
                for i, (page, _, _) in self.ranges.items():
                    toc = self.info.labels[i] == "目录"
                    if turn and toc == turn[0]:
                        page = turn[1]
                        if jump:
                            self.anchor = None
                            self.tab = i
                            if self.zoom_view:
                                self.zoom_detail.setChecked(False)
                    if toc in images:
                        self.images[i] = images[toc]
                    self.ranges[i] = (page, state.index, state.index_done) if toc else (page, state.body, state.body_done)
                if None in images:
                    i = len(self.ranges) + int(self.opt.cover)
                    if i == len(self.images):
                        self.images.append(images[None])
                        self.info.labels.append(state.extra[0])
                    else:
                        self.images[i] = images[None]
                        self.info.labels[i] = state.extra[0]
                    self.tabs[i].setText(state.extra[0])
                    self.tabs[i].show()
                self.info.pages = state.index + state.body + int(self.opt.cover)
                self.show_page(self.tab)
                self.controls()
            elif kind == "error" and self.turning:
                self.turning = self.changing_face = False
                self.cancel_columns()
                self.update_pagers()
                QMessageBox.information(self.zoom_view.window() if self.zoom_view else self, "墨叶", data)
            elif kind == "error":
                if self.zoom_view:
                    self.zoom_view.window().reject()
                self.proof.setText(data)
            return
        if not self.task or token is not self.stop:
            return
        if kind == "files":
            files, errors = data
            known = {j.path.resolve() for j in self.jobs}
            before = len(self.jobs)
            for p in files:
                if p.resolve() not in known:
                    self.jobs.append(Job(p))
                    item = QListWidgetItem(p.name)
                    item.setToolTip(str(p))
                    self.queue.addItem(item)
            if before < len(self.jobs):
                self.queue.setCurrentRow(before)
            elif not errors:
                errors.append(
                    "这些文档已在队列中。"
                    if files
                    else "请选择 EPUB、无 DRM 的 MOBI / AZW / AZW3、TXT、DOCX 或文字版 PDF。"
                )
            if errors:
                self.message("\n".join(errors[:6]))
        elif kind == "start":
            job = next(j for j in self.jobs if j.path == data)
            job.running, job.error = True, ""
            self.queue.scrollToItem(self.queue.item(self.jobs.index(job)))
        elif kind == "progress":
            self.bar.setValue(round(data[0] * 1000))
            self.set_status(data[1])
            return
        elif kind == "result":
            path, output, error = data
            job = next(j for j in self.jobs if j.path == path)
            job.output, job.error, job.running = output, error, False
            self.queue.item(self.jobs.index(job)).setToolTip(error or str(output.path))
        elif kind == "error":
            self.message(data)
        elif kind == "finished":
            self.task = None
            if data == "batch":
                for j in self.jobs:
                    j.running = False
                done = sum(bool(j.output) for j in self.jobs)
                errors = sum(bool(j.error) for j in self.jobs)
                self.set_status(
                    ("已停止 · " if token.is_set() else "")
                    + f"已生成 {done} 份 {self.opt.format_name}"
                    + (f" · {errors} 份失败" if errors else "")
                )
            else:
                self.set_status()
                if not self.images and not self.jobs:
                    self.preview()
        self.controls()

    def closeEvent(self, event):
        if self.task:
            self.stop.set()
            self.set_status("正在停止，已完成的文件会保留。停止后可退出。")
            self.controls()
            event.ignore()
            return
        self.preview_stop.set()
        self.paint_stop.set()
        self.slip_stop.set()
        self.thread.quit()
        self.thread.wait()
        self.settings.sync()
        event.accept()


def main():
    app = QApplication(sys.argv[:1])
    app.setStyle("Fusion")
    app.styleHints().setColorScheme(Qt.ColorScheme.Light)
    translation = QTranslator(app)
    if translation.load("qtbase_zh_CN", QLibraryInfo.path(QLibraryInfo.LibraryPath.TranslationsPath)):
        app.installTranslator(translation)
    app.setApplicationName("墨叶")
    app.setApplicationVersion(VERSION)
    app.setWindowIcon(QIcon(str(Path(__file__).with_name("Moye.ico"))))
    if sys.platform == "win32":
        app.setFont(QFont("Microsoft YaHei UI", 10))
    window = Window(sys.argv[1:])
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
