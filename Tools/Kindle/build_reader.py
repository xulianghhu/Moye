"""Build the separate LGPL reader and ship its complete corresponding source."""
import argparse
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent


def build(output):
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.suffix == ".exe":
        compiler = [sys.executable, "-m", "ziglang", "cc", "-target", "x86_64-windows-gnu", "-s"]
    else:
        compiler = ["clang", "-target", "arm64-apple-macos13.0"]
    with TemporaryDirectory() as tmp:
        with ZipFile(HERE / "libmobi-0.12.zip") as library:
            library.extractall(tmp)
        src = Path(tmp) / "src"
        subprocess.run([
            *compiler, "-Os", "-std=gnu11", "-DUSE_XMLWRITER", "-DUSE_MINIZ",
            "-Wno-macro-redefined", "-Wno-unused-value", "-DMINIZ_NO_STDIO", "-DMINIZ_NO_TIME",
            "-DMINIZ_NO_ZLIB_COMPATIBLE_NAMES", "-I", src, HERE / "reader.c",
            *sorted(src.glob("*.c")), "-o", output,
        ], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--sources", type=Path)
    args = parser.parse_args()
    build(args.output)
    if args.sources:
        args.sources.mkdir(parents=True, exist_ok=True)
        for filename in ("reader.c", "build_reader.py", "libmobi-0.12.zip", "NOTICE.txt"):
            shutil.copyfile(HERE / filename, args.sources / filename)
        for filename in ("GPL-3.0.txt", "LGPL-3.0.txt"):
            shutil.copyfile(HERE.parent.parent / "Windows" / filename, args.sources / filename)
