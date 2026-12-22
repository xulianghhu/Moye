"""Entry point for the embedded interpreter and local development."""

import os
import sys
import traceback
from pathlib import Path


def batch(args):
    import argparse

    from desktop import scan
    from printing import DOCUMENT_ERRORS, FACES, Options, export

    parser = argparse.ArgumentParser()
    parser.add_argument("--epub", action="store_true")
    parser.add_argument("--traditional", action="store_true")
    parser.add_argument("--no-cover", action="store_true")
    parser.add_argument("--vermilion", action="store_true")
    parser.add_argument("--wood", dest="vermilion", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--half-rail", action="store_true")
    parser.add_argument("--omit-copyright", action="store_true")
    parser.add_argument("--font", default="kai", choices=list(FACES))
    parser.add_argument("folder", type=Path)
    parser.add_argument("paths", type=Path, nargs="+")
    cfg = parser.parse_args(args)
    files, errors = scan(cfg.paths, lambda: None)
    opt = Options(cfg.traditional, cover=not cfg.no_cover, face=cfg.font, vermilion=cfg.vermilion,
                  half_rail=cfg.half_rail, omit_copyright=cfg.omit_copyright, epub=cfg.epub)
    for path in files:
        try:
            result = export(path, cfg.folder, opt)
            print(result.path.name, result.pages, "页", result.entries, "条目录", *result.warnings)
        except DOCUMENT_ERRORS as exc:
            errors.append(f"{path.name}：{exc}")
    for error in errors:
        print(error)
    return int(bool(errors) or not files)


def start():
    qt = Path(__file__).resolve().parents[1] / "runtime" / "packages" / "PySide6"
    if sys.platform == "win32" and qt.is_dir():
        os.environ["QT_PLUGIN_PATH"] = str(qt / "plugins")
        os.environ["QT_QPA_PLATFORM_PLUGIN_PATH"] = str(qt / "plugins" / "platforms")
        os.environ["QT_QPA_PLATFORM"] = "windows"
        with os.add_dll_directory(str(qt)):
            return launch()
    return launch()


def launch():
    if sys.argv[1:2] == ["--export"]:
        return batch(sys.argv[2:])
    from desktop import main

    return main()


if __name__ == "__main__":
    try:
        sys.exit(start())
    except Exception:
        if sys.platform != "win32" or sys.stderr is not None:
            raise
        import ctypes

        ctypes.windll.user32.MessageBoxW(
            None, "请完整解压墨叶后再运行。\n\n" + traceback.format_exc()[-1800:], "墨叶启动失败", 16
        )
        sys.exit(1)
