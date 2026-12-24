"""Verify the Flutter release bundle before publishing a trial archive."""

import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from urllib.parse import unquote
from zipfile import ZipFile


def require_file(path):
    if not path.is_file() or not path.stat().st_size:
        raise SystemExit(f"Missing or empty file: {path}")


def verify_assets(names, read):
    # Flutter percent-encodes non-ASCII asset keys on some platforms.
    assets = {unquote(name.split("/")[-1]): name for name in names
              if "/flutter_assets/assets/book/" in name}
    prepared = Path("app/assets/book")
    fonts = list(Path("resources/fonts").glob("*.ttf"))
    expected = [*fonts, *Path("resources/licenses").glob("*.txt"),
                Path("engine/licenses/THIRD-PARTY.txt"), Path("resources/icons/InkLeaf.png"),
                *(prepared / font.with_suffix(".bin").name for font in fonts)]
    for source in expected:
        require_file(source)
        if source.name not in assets or read(assets[source.name]) != source.read_bytes():
            raise SystemExit(f"Missing or different asset: {source.name}")
    print(f"Verified {len(fonts)} fonts and {len(expected) - len(fonts)} other assets")


def main(platform):
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if sha != os.environ["SOURCE_SHA"]:
        raise SystemExit("Checkout does not match the requested commit")
    manifest = Path("app/pubspec.yaml").read_text(encoding="utf-8")
    version = re.search(r"^version:\s+([\d.]+)\+(\d+)$", manifest, re.M)
    if not version:
        raise SystemExit("Expected version: x.y.z+build in app/pubspec.yaml")
    builds = Path("app/build")
    bundle, label, ext = {
        "macos": ("macos/Build/Products/Release/moye.app", "macOS", ".zip"),
        "windows": ("windows/x64/runner/Release", "Windows-x64", ".zip"),
        "linux": ("linux/x64/release/bundle", "Linux-x64", ".tar.gz"),
        "android": ("app/outputs/flutter-apk/app-release.apk", "Android-test", ".apk"),
        "ios": ("ios/iphoneos/Runner.app", "iOS-arm64-unsigned", ".zip"),
    }[platform]
    root = builds / bundle
    out = Path("dist") / f"Moye-{version[1]}-{version[2]}-Trial-{label}-{sha[:8]}{ext}"
    out.parent.mkdir(exist_ok=True)
    checksum = out.with_name(out.name + ".sha256")
    if out.exists() or checksum.exists():
        raise SystemExit(f"Refusing to replace {out} or its checksum")

    if platform == "android":
        with ZipFile(root) as apk:
            for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
                for lib in ("libmoye_bridge.so", "libapp.so"):
                    if not apk.getinfo(f"lib/{abi}/{lib}").file_size:
                        raise SystemExit(f"Empty {abi}/{lib}")
            verify_assets(apk.namelist(), apk.read)
        shutil.copyfile(root, out)
    else:
        verify_assets((p.as_posix() for p in root.rglob("*") if p.is_file()),
                      lambda name: Path(name).read_bytes())
        if platform == "linux":
            require_file(root / "moye")
            require_file(root / "lib/libmoye_bridge.so")
            subprocess.run(["tar", "-czf", out, "-C", root.parent, root.name], check=True)
        elif platform == "windows":
            require_file(root / "moye.exe")
            require_file(root / "moye_bridge.dll")
            shutil.make_archive(str(out.with_suffix("")), "zip", root)
        else:
            if platform == "macos":
                require_file(root / "Contents/MacOS/moye")
                require_file(root / "Contents/Frameworks/libmoye_bridge.dylib")
                for binary in ("MacOS/moye", "Frameworks/libmoye_bridge.dylib", "Frameworks/App.framework/App"):
                    subprocess.run(["xcrun", "lipo", root / "Contents" / binary,
                                    "-verify_arch", "arm64", "x86_64"], check=True)
                subprocess.run(["codesign", "--verify", "--deep", "--strict", root], check=True)
            else:
                subprocess.run(["xcrun", "lipo", root / "Runner", "-verify_arch", "arm64"], check=True)
                symbols = subprocess.check_output(["xcrun", "nm", "-gU", root / "Runner"], text=True)
                for symbol in ("_moye_abi_version", "_moye_request", "_moye_free"):
                    if symbol not in symbols.split():
                        raise SystemExit(f"Missing iOS bridge symbol: {symbol}")
            subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", root, out], check=True)

    require_file(out)
    with out.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    checksum.write_text(f"{digest}  {out.name}\n", encoding="ascii", newline="\n")
    print(checksum.read_text(encoding="ascii"))


if __name__ == "__main__":
    main(sys.argv[1])
