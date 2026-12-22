"""Assemble the portable Windows x64 desktop, on Windows, macOS, or Linux."""

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen
from zipfile import ZIP_DEFLATED, ZipFile

SRC = Path(__file__).resolve().parent
ROOT = SRC.parent
PYTHON = "https://api.nuget.org/v3-flatcontainer/python/3.13.9/python.3.13.9.nupkg"
DIGEST = "ea7541c98f77b6f344460b88db6e677573069979bcbf0ba18747cc2c125aba25"
QT = {
    "Qt6Core.dll",
    "Qt6Gui.dll",
    "Qt6Widgets.dll",
    "QtCore.pyd",
    "QtGui.pyd",
    "QtWidgets.pyd",
    "pyside6.abi3.dll",
    "__init__.py",
    "_config.py",
    "_git_pyside_version.py",
    "plugins/platforms/qwindows.dll",
    "plugins/imageformats/qico.dll",
    "translations/qtbase_zh_CN.qm",
}
VC = {"msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "vcruntime140.dll", "vcruntime140_1.dll"}
FONTS = [
    "InkLeaf", "InkLeafExt", "InkColumnOne", "InkRiverTC", "InkCloudTC", "InkVermilion", "InkSerifTC",
    "InkHarborSerif", "InkHerb", "InkPearl", "InkHarborSans", "InkStops", "InkWood",
]


def run(*args):
    subprocess.run([sys.executable, "-m", *args], cwd=SRC, check=True)


def dependencies(cache):
    cache.mkdir(parents=True, exist_ok=True)
    py = cache / "python.nupkg"
    if not py.exists():
        with urlopen(PYTHON, timeout=120) as response, py.open("xb") as f:
            shutil.copyfileobj(response, f)
    if hashlib.sha256(py.read_bytes()).hexdigest() != DIGEST:
        raise ValueError(f"CPython 校验失败，请检查缓存文件：{py}")
    wheels = cache / "wheels"
    expected = {s.split("sha256:")[1] for s in (SRC / "windows.lock").read_text().splitlines() if s}

    def local():
        return {hashlib.sha256(f.read_bytes()).hexdigest(): f for f in wheels.glob("*.whl")}

    found = local()
    if expected - found.keys():
        run(
            "pip",
            "download",
            "--only-binary=:all:",
            "--platform",
            "win_amd64",
            "--python-version",
            "3.13",
            "--implementation",
            "cp",
            "--abi",
            "cp313",
            "--require-hashes",
            "-q",
            "-r",
            "windows.lock",
            "-d",
            wheels,
        )
        found = local()
    return py, sorted(found[h] for h in expected)


def unpack(runtime, py, wheels):
    def copy(z, member, dest):
        dest.parent.mkdir(exist_ok=True, parents=True)
        dest.write_bytes(z.read(member))

    with ZipFile(py) as z:
        for key in z.namelist():
            path = key.removeprefix("tools/")
            if (
                not key.startswith("tools/")
                or key.endswith(("/", ".exe", ".ini", ".pyc"))
                or path.startswith(("Lib/site-packages/", "Lib/ensurepip/"))
            ):
                continue
            if path in {"python3.dll", "python313.dll", "LICENSE.txt"} or path.startswith(("DLLs/", "Lib/")):
                copy(z, key, runtime / path)
    for wheel in wheels:
        with ZipFile(wheel) as z:
            for key in z.namelist():
                if key.endswith(("/", ".exe", ".pyc", ".lib", ".pyi")) or "__pycache__" in key:
                    continue
                if key.startswith("PySide6/"):
                    path = key.removeprefix("PySide6/")
                    if path in VC:
                        copy(z, key, runtime / path)
                        continue
                    if path not in QT and not path.startswith("support/"):
                        continue
                if (
                    key.startswith("shiboken6/")
                    and key.endswith(".dll")
                    and not key.endswith("shiboken6.abi3.dll")
                ):
                    continue
                copy(z, key, runtime / "packages" / key)
    (runtime / "python313._pth").write_text(".\nLib\nDLLs\npackages\n../Windows\n", encoding="ascii")


def build(cache, output):
    py, wheels = dependencies(cache)
    output.parent.mkdir(exist_ok=True, parents=True)
    with TemporaryDirectory(dir=output.parent) as tmp:
        root = Path(tmp) / "Moye"
        root.mkdir()
        resource = Path(tmp) / "Moye.res"
        run("ziglang", "rc", "--", "Moye.rc", resource)
        run(
            "ziglang",
            "cc",
            "-target",
            "x86_64-windows-gnu",
            "-Os",
            "-s",
            "-municode",
            "-Wl,--subsystem,windows",
            "launcher.c",
            resource,
            "-luser32",
            "-lshell32",
            "-o",
            root / "Moye.exe",
        )
        unpack(root / "runtime", py, wheels)
        subprocess.run([
            sys.executable, ROOT / "Tools/Kindle/build_reader.py", root / "Windows/KindleReader.exe",
            "--sources", root / "Resources/Kindle",
        ], check=True)
        for directory, names in [
            (
                "Resources",
                [s + ".ttf" for s in FONTS]
                + [
                    "OFL.txt",
                    "Adobe-OFL.txt",
                    "GenRyu-OFL.txt",
                    "IMing-IPA.txt",
                    "LXGW-OFL.txt",
                    "Zhuque-OFL.txt",
                    "ChironSung-OFL.txt",
                    "Iansui-OFL.txt",
                    "Huninn-OFL.txt",
                    "ChironHei-OFL.txt",
                    "字体来源.txt",
                    "江南小記.txt",
                ],
            ),
            (
                "Windows",
                [
                    "main.py",
                    "books.py",
                    "desktop.py",
                    "layout.py",
                    "printing.py",
                    "fixed_epub.py",
                    "Moye.ico",
                    "GPL-3.0.txt",
                    "LGPL-3.0.txt",
                    "HarfBuzz.txt",
                    "使用说明.txt",
                    "第三方许可.txt",
                ],
            ),
        ]:
            (root / directory).mkdir(exist_ok=True)
            for name in names:
                shutil.copyfile(ROOT / directory / name, root / directory / name)
        shutil.copyfile(SRC / "使用说明.txt", root / "使用说明.txt")
        product = Path(tmp) / "portable.zip"
        with ZipFile(product, "w", ZIP_DEFLATED, compresslevel=6) as z:
            for f in sorted(root.rglob("*")):
                if f.is_file():
                    z.write(f, f.relative_to(Path(tmp)))
        with ZipFile(product) as z:
            if invalid := z.testzip():
                raise ValueError(f"ZIP 校验失败：{invalid}")
            required = {
                "Moye/Moye.exe",
                "Moye/runtime/Lib/encodings/__init__.py",
                "Moye/runtime/python313.dll",
                "Moye/Windows/main.py",
                "Moye/Windows/fixed_epub.py",
                "Moye/Windows/KindleReader.exe",
                "Moye/Resources/Kindle/libmobi-0.12.zip",
                "Moye/Resources/Kindle/NOTICE.txt",
                "Moye/runtime/packages/pypdfium2_raw/pdfium.dll",
                "Moye/runtime/packages/opencc/clib/share/opencc/s2t.json",
            }
            required.update("Moye/runtime/packages/PySide6/" + name for name in QT)
            required.update("Moye/runtime/" + name for name in VC)
            required.update("Moye/Resources/" + name + ".ttf" for name in FONTS)
            if missing := required - set(z.namelist()):
                raise ValueError(f"缺少运行组件：{sorted(missing)}")
            launcher = z.read("Moye/Moye.exe")
            pe = int.from_bytes(launcher[60:64], "little")
            if launcher[pe : pe + 6] != b"PE\0\0\x64\x86" or launcher[pe + 92 : pe + 94] != b"\x02\0":
                raise ValueError("启动器不是 Windows x64 GUI 程序。")
        product.replace(output)
    print(output, output.stat().st_size, hashlib.sha256(output.read_bytes()).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", type=Path, default=Path.home() / ".cache" / "moye-win64")
    parser.add_argument("--output", type=Path, default=ROOT / "dist" / "墨叶-1.5.2-Windows-x64.zip")
    args = parser.parse_args()
    build(args.cache.resolve(), args.output.resolve())
