"""墨叶 desktop UI. All PDFium work, including rasterisation, runs serially."""

import os
import sys
from dataclasses import dataclass, replace
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event

import pypdfium2 as pdfium
import pypdfium2.raw as pdfraw
from books import FORMATS, VERSION, load
from printing import (
    COLORS,
    DOCUMENT_ERRORS,
    FACES,
    RES,
    Options,
    Result,
    export,
    prepare,
    preview_leaf,
    preview_warnings,
    render,
)
from PySide6.QtCore import (
    QEvent,
    QLibraryInfo,
    QObject,
    QRect,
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
    QFileDialog,
    QFrame,
    QGraphicsDropShadowEffect,
    QHBoxLayout,
    QLabel,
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
            elif kind in ("preview", "restore"):
                path, opt, base, positions, visible, anchor, delta, lifetime = args
                raw = base.raw if base else load(path, check, True)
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
                        send("local", (None, anchor, visible))
                        return
                    if (far and visible in ("正文", "诗词") and delta is None and opt.cover == base.options.cover
                            and (not base.matches(opt) or anchor != start)):
                        draft = raw.excerpt(anchor, opt.omit_copyright)
                        prepared = prepare(path, opt, check, lambda *_: None, True, draft)
                        plan = prepared[1]
                        plan.local_position = (prior.index_span[0] if prior.index_span else len(prior.index)) + old
                        with TemporaryDirectory() as folder:
                            file, i = preview_leaf(path, Path(folder) / "leaf.pdf", prepared, opt, len(plan.index), check, [])
                            with pdfium.PdfDocument(file) as doc:
                                send("local", (raster(doc, i), anchor, visible))
                        return
                if base and base.matches(opt):
                    prepared = base.prepared
                else:
                    prepared = prepare(path, opt, active, lambda *_: None, True, raw)
                book, plan = prepared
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
                                   Preview(path, raw, prepared, opt), pending))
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
                jobs, opt, folder = args
                for i, path in enumerate(jobs):
                    check()
                    send("start", path)

                    def progress(value, text, i=i, path=path):
                        send(
                            "progress",
                            ((i + value) / len(jobs), f"{i + 1}/{len(jobs)} · {path.name} · {text}"),
                        )

                    try:
                        plan = self.get(path, opt, check, progress)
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
        self.base = self.anchor = None
        self.turning = False
        self.zoom_view = None
        self.current = -1
        self.preview_stop = Event()
        self.paint_stop = Event()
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
        color = QColor(get("color", COLORS["湖蓝"]))
        if self.settings.contains("wood"):
            if get("wood", False, type=bool):
                self.settings.setValue("vermilion", True)
            self.settings.remove("wood")
        self.opt = Options(
            get("traditional", False, type=bool),
            get("smart", True, type=bool),
            get("cover", True, type=bool),
            face if face in FACES else "kai",
            color.name().upper() if color.isValid() else COLORS["湖蓝"],
            get("vermilion", False, type=bool),
            get("half_rail", False, type=bool),
            get("omit_copyright", False, type=bool),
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

        left = panel("left", (24, 24, 24, 24), 10)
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
        v.addWidget(label("古籍竖排  ·  本地生成 PDF", 12, MUTED))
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
                 ("cover", "自动封面", "生成彩底白签封面，关闭后从目录开始。"))
        self.palette_box = QWidget()
        palette = QHBoxLayout(self.palette_box)
        palette.setContentsMargins(0, 0, 0, 0)
        palette.setSpacing(6)
        palette.addWidget(field("底色"))
        self.swatches = {}
        for name, color in COLORS.items():
            w = button("", lambda c=color: self.recolor(c))
            w.setFixedSize(26, 26)
            w.setAccessibleName(name)
            w.setToolTip(name)
            palette.addWidget(w)
            self.swatches[color] = w
        self.chosen = label("", 11, MUTED)
        palette.addWidget(self.chosen)
        palette.addStretch()
        palette.addWidget(button("自定义", self.custom, "flat"))
        self.chip = button("", self.custom)
        self.chip.setFixedSize(44, 22)
        self.chip.setAccessibleName("自定义封面底色")
        palette.addWidget(self.chip)
        left.addWidget(self.palette_box)
        self.location = button("", lambda: self.open_path(self.folder), "flat")
        self.change = button("更改…", self.choose_output)
        row(left, field("保存到"), self.location, None, self.change, space=6)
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
        self.pagers = [self.pager(right)]
        self.summary = label("", 12, MUTED)
        self.view = button("打开 PDF", self.open_result, "flat")
        self.details = button("详情", self.report, "flat")
        row(right, self.summary, None, self.view, self.details)
        for key, action in (
            ("Ctrl+O", self.choose),
            ("Ctrl+Shift+O", self.choose_folder),
            ("Delete", lambda: self.remove(self.current)),
            ("Ctrl+Return", self.start_or_stop),
            ("F1", lambda: self.open_path(Path(__file__).with_name("使用说明.txt"))),
        ):
            QShortcut(key, self, activated=action)

    @property
    def selected(self):
        return self.jobs[self.current] if 0 <= self.current < len(self.jobs) else None

    def message(self, s):
        QMessageBox.information(self, "墨叶", s)

    def set_status(self, s=""):
        s = s or "重名自动编号，不覆盖原件"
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
                self.folder.name or str(self.folder), Qt.TextElideMode.ElideMiddle, 245
            )
        )
        self.location.setToolTip(str(self.folder))
        self.palette_box.setVisible(self.opt.cover)
        with QSignalBlocker(self.fonts):
            self.fonts.setCurrentIndex(self.fonts.findData(self.opt.face))
        for active, w in enumerate(self.punctuation):
            w.setChecked(active == self.opt.punctuation)
        for active, w in enumerate(self.rails):
            w.setChecked(active == self.opt.half_rail)
        for color, w in self.swatches.items():
            w.setText("✓" if color == self.opt.color else "")
            w.setStyleSheet(
                f"QPushButton {{background-color:{color};border:1px solid white;border-radius:12px;color:white;padding:0px;min-height:24px;max-height:24px;min-width:24px;font-weight:bold;}}"
            )
        self.chosen.setText(next((n for n, c in COLORS.items() if c == self.opt.color), self.opt.color))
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
                "全部重新生成" if self.jobs and all(j.output for j in self.jobs) else "生成 PDF"
            )
        self.bar.setVisible(self.task == "batch")
        job = self.selected
        self.preview_title.setText("版面预览" if job else "排版示例")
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

    def configure(self, **options):
        if self.task:
            return
        if all(getattr(self.opt, key) == value for key, value in options.items()):
            self.controls()
            return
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

    def recolor(self, color):
        if self.task or not self.opt.cover:
            return
        if color != self.opt.color:
            self.settings.setValue("color", color)
            self.opt = replace(self.opt, color=color)
            self.reset()
        self.controls()
        if self.images:
            self.show_page(0)

    def custom(self):
        old = self.opt.color
        picker = QColorDialog(QColor(old), self)
        picker.setWindowTitle("自定义封面底色")
        picker.currentColorChanged.connect(lambda c: self.recolor(c.name().upper()))
        if not picker.exec():
            self.recolor(old)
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
        if s := QFileDialog.getExistingDirectory(self, "选择 PDF 输出目录", str(self.folder)):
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
        self.current = i
        self.preview()

    def restore(self, delta=None):
        self.paint_stop.set()
        self.paint_stop = Event()
        self.turning = self.changing_face = True
        positions = {self.info.labels[i] == "目录": row[0] for i, row in self.ranges.items()}
        self.controls()
        self.request.emit("restore", self.paint_stop, (self.base.path, self.opt, self.base, positions,
                          self.info.labels[self.tab], self.anchor, delta, self.preview_stop))

    def preview(self):
        self.preview_stop.set()
        self.paint_stop.set()
        self.preview_stop = Event()
        self.tab = 0
        self.base = self.anchor = None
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
        self.request.emit("preview", self.preview_stop, (source, self.opt, None, {}, "", None, None, self.preview_stop))

    def show_page(self, i):
        changed = self.tab != i
        self.tab = i
        self.update_pagers()
        for n, w in enumerate(self.tabs):
            w.setChecked(n == i)
        image = self.images[i]
        if self.info.labels[i] == "封面":
            pix = QPixmap(image.size())
            pix.fill(QColor(self.opt.color))
            painter = QPainter(pix)
            painter.drawImage(0, 0, image)
            painter.end()
        else:
            pix = QPixmap.fromImage(image)
        self.proof.image = pix
        self.proof.redraw()
        if self.zoom_view:
            self.zoom_view.setPixmap(pix.scaledToWidth(770, Qt.TransformationMode.SmoothTransformation))
            self.zoom_view.adjustSize()
            if changed:
                self.zoom_scroll.verticalScrollBar().setValue(0)
        if changed and self.anchor is not None and not self.task:
            self.restore()

    def pager(self, layout):
        prev = button("‹  上一页", lambda: self.turn(-1), "flat")
        number = label("", 13, MUTED)
        following = button("下一页  ›", lambda: self.turn(1), "flat")
        row(layout, None, prev, number, following, None, space=16)
        return prev, number, following

    def update_pagers(self):
        current = self.ranges.get(self.tab)
        ready = not self.turning and not self.task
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

    def enlarge(self):
        dialog = QDialog(self)
        dialog.setWindowTitle(self.selected.path.name if self.selected else "排版示例")
        dialog.resize(830, min(900, self.screen().availableGeometry().height() - 90))
        layout = QVBoxLayout(dialog)
        self.zoom_scroll = scroll = QScrollArea()
        self.zoom_view = view = ClickablePage()
        view.clicked.connect(self.page_click)
        self.show_page(self.tab)
        scroll.setWidget(view)
        scroll.setAlignment(ALIGN.AlignCenter)
        layout.addWidget(scroll)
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
        self.zoom_view = self.zoom_scroll = None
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
            menu.addAction("打开 PDF", self.open_result)
            menu.addAction("打开输出文件夹", lambda: self.open_path(self.selected.output.path.parent))
        menu.addAction("从队列移除", lambda: self.remove(i))
        menu.exec(self.queue.viewport().mapToGlobal(pos))

    def preview_warnings(self, info):
        if info is not self.info or self.anchor is None or not self.base.raw.skipped:
            return info.warnings
        notice = self.base.raw.copyright_notice
        return [w for w in info.warnings if w != notice] + ([notice] if self.opt.omit_copyright else [])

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
                lines.append(f"已配对 {info.pairs} 组注号，点击 PDF 中的朱色注号可往返原文和注释。")
            lines.extend(self.preview_warnings(info))
        if not j.output:
            lines.append("预览仅检查所示样页的缺字。生成 PDF 后可查看全书结果。")
        if self.opt.traditional:
            lines.append("自动简转繁，专名与多义字请人工核对。")
        lines.append("仅重排文字。点击 PDF 目录跳转，点击版心返回。")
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
            if all(j.output for j in self.jobs):
                self.reset()
            self.stop, self.task = Event(), "batch"
            self.bar.setValue(0)
            self.set_status("准备排版")
            self.controls()
            self.request.emit(
                "batch", self.stop, ([j.path for j in self.jobs if not j.output], self.opt, self.folder)
            )

    @Slot(str, object, object)
    def receive(self, kind, token, data):
        if token is self.preview_stop or token is self.paint_stop:
            if token.is_set():
                return
            if kind == "local":
                image, self.anchor, visible = data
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
                (self.info, self.images, face, self.progress, sample, index_sample, self.base, self.anchor) = data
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
                self.update_pagers()
                self.message(data)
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
                    + f"已生成 {done} 份 PDF"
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
