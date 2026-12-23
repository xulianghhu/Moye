"""One fresh process per long-book measurement. Output: one JSON object per run."""

import argparse
import hashlib
import json
import multiprocessing
from pathlib import Path
import platform
import runpy
import sys
from tempfile import TemporaryDirectory
from time import perf_counter
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from moye_abi import Bridge


SIZES = (100_000, 1_000_000, 3_000_000)
SAMPLE = "春日遊園東風拂過小橋，桃花映水。柳下【此即舊時渡口】溪聲清，山色隔岸，曉雲歸岫。"


def blocks(size):
    paragraph = SAMPLE * 25
    chapter = [
        {"text": paragraph[:4], "kind": "heading", "level": 1},
        {"text": paragraph[4:]},
    ] + [{"text": paragraph}] * 9
    result = chapter * (size // 10_000)
    if sum(len(b["text"]) for b in result) != size:
        raise ValueError("Unexpected corpus size")
    return result


def peak_mib():
    if sys.platform == "win32":
        import psutil
        peak = psutil.Process().memory_info().peak_wset
    elif sys.platform in ("darwin", "linux"):
        import resource
        peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        if sys.platform == "linux":
            peak *= 1024
    else:
        raise RuntimeError("No peak RSS measurement for " + sys.platform)
    if peak <= 0:
        raise RuntimeError("No process high-water mark available")
    return round(peak / 1024**2, 2)


def consume(text, offset, size):
    start = offset % len(SAMPLE)
    end = start + len(text)
    expected = (SAMPLE * (end // len(SAMPLE) + 1))[start:end]
    if not text or text != expected or offset + len(text) > size:
        raise ValueError(f"Missing or incorrect text at character {offset}")
    return offset + len(text)


def measure_abi(mode, size, source):
    bridge = Bridge()
    doc = {"title": "江南小記", "blocks": source}
    last = {"block": len(source) - 1, "byte": len(source[-1]["text"][:-1].encode("utf-8"))}
    with TemporaryDirectory() as tmp:
        opened_at = perf_counter()
        with bridge.session(document=doc, options={"smart": False}) as opened:
            session = opened["session"]
            response = bridge.request("page", session=session, index=0)
            first = perf_counter()
            if (opened["progress"] != {"ready_pages": 0, "total_pages": None}
                    or response["progress"] != {"ready_pages": 1, "total_pages": None}):
                raise ValueError("First page must not require pagination of the book")
            page = response["page"]
            if page["index"] != 0:
                raise ValueError("Wrong first page")
            offset = consume("".join(g["text"] for g in page["glyphs"]), 0, size)
            del page, response
            stats = {"first_ms": round((first - opened_at) * 1000, 3), "first_ready": 1,
                     "first_peak_mib": peak_mib()}
            start = perf_counter()
            if mode == "pages":
                pages = 1
                while offset < size:
                    page = bridge.request("page", session=session, index=pages)["page"]
                    if page is None or page["index"] != pages:
                        raise ValueError(f"Missing page {pages}")
                    offset = consume("".join(g["text"] for g in page["glyphs"]), offset, size)
                    del page
                    pages += 1
            elif mode == "seek":
                pages = bridge.request("locate", session=session, source=last)["index"] + 1
            else:
                path = Path(tmp) / ("book." + mode)
                result = bridge.export(session, path)
                if result["warnings"]:
                    raise ValueError(result["warnings"])
                pages = result["pages"]
                stats["output_bytes"] = path.stat().st_size
            end = perf_counter()
            stats.update(work_ms=round((end - start) * 1000, 3), pages=pages,
                         total_ms=round((end - opened_at) * 1000, 3), peak_mib=peak_mib())
            eof = bridge.request("page", session=session, index=pages)
            expected = {"page": None, "progress": {"ready_pages": pages, "total_pages": pages}}
            if "note_pairs" in eof or "note_links" in eof:
                if type(eof.get("note_pairs")) is not int:
                    raise ValueError("Expected integer note_pairs at EOF")
                expected.update(note_pairs=0, note_links=[])
            if eof != expected:
                raise ValueError(f"Unexpected EOF after {pages} pages: {eof!r}")
            final = bridge.request("page", session=session, index=pages - 1)["page"]["glyphs"][-1]
            if (final["source"]["block"], final["source"]["start"]) != (last["block"], last["byte"]):
                raise ValueError("Final source anchor does not match")
            return stats


def measure_legacy(size, source, path):
    reference = json.loads((ROOT / "tests/fixtures/layout-1.5.2.json").read_text(encoding="utf-8"))
    if hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest() != reference["layout_sha256"]:
        raise ValueError(f"{path} does not match the 1.5.2 layout at {reference['revision']}")
    Layout = runpy.run_path(str(path))["Layout"]

    # Project just the in-memory Book fields read by Layout with smart=False.
    book = SimpleNamespace(title="江南小記", origins=[], note_rows=set(),
                           lines=[(b["text"], b.get("level", 0)) for b in source])

    def text(page):
        return "".join(r.text for col in page.cols for r in col.runs)

    opened_at = perf_counter()
    preview = Layout(book, False, lambda: None, preview=True)
    first = perf_counter()
    consume(text(preview.content[0]), 0, size)
    stats = {"first_ms": round((first - opened_at) * 1000, 3), "first_ready": preview.ready_body,
             "first_peak_mib": peak_mib()}
    del preview
    start = perf_counter()
    layout = Layout(book, False, lambda: None)
    offset = 0
    for page in layout.body_pages(lambda: None):
        offset = consume(text(page), offset, size)
    if offset != size:
        raise ValueError(f"Legacy output ended at character {offset}")
    end = perf_counter()
    stats.update(work_ms=round((end - start) * 1000, 3), pages=len(layout.content),
                 total_ms=round((end - opened_at) * 1000, 3), peak_mib=peak_mib())
    expected = reference["long_book"]
    if stats["first_ready"] != expected["first_ready"] or stats["pages"] != expected["pages"][str(size)]:
        raise ValueError(f"Unexpected 1.5.2 pagination: {stats}")
    return stats


def run(mode, size, legacy_layout):
    source = blocks(size)
    stats = measure_legacy(size, source, legacy_layout) if mode == "legacy" else measure_abi(mode, size, source)
    print(json.dumps({"mode": mode, "characters": size, "os": sys.platform,
                      "arch": platform.machine(), "python": platform.python_version(), **stats}),
          flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("pages", "seek", "legacy", "pdf", "epub"))
    parser.add_argument("--sizes", nargs="+", type=int, choices=SIZES, default=SIZES)
    parser.add_argument("--legacy-layout", type=Path, help="Trusted 1.5.2 layout.py, only for legacy mode")
    args = parser.parse_args()
    if args.mode == "legacy":
        if sys.version_info < (3, 10) or not args.legacy_layout or not args.legacy_layout.is_file():
            parser.error("legacy requires Python 3.10+ and --legacy-layout /path/to/1.5.2/layout.py")
    elif args.legacy_layout is not None:
        parser.error("--legacy-layout is only valid with legacy")
    for size in args.sizes:
        worker = multiprocessing.get_context("spawn").Process(target=run, args=(args.mode, size, args.legacy_layout))
        worker.start()
        worker.join()
        if worker.exitcode:
            raise SystemExit(worker.exitcode)
