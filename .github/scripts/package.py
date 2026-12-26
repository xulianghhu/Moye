"""Verify the Flutter release bundle before publishing a trial archive."""

import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
from urllib.parse import unquote
from zipfile import ZipFile

TEXTURES = {
    "covers": ("cangqing", "yuebai", "jiangyun", "zhuye"),
    "papers": ("xuan", "bamboo", "aged", "qingshan", "sajin", "xuetao", "songhua",
               "suzhu", "yanqing", "bailuo", "zhusu"),
}


def require_file(path):
    if not path.is_file() or not path.stat().st_size:
        raise SystemExit(f"Missing or empty file: {path}")


def verify_textures(binary, name, copies=1):
    # Full-size JPEGs live in Rust, not flutter_assets. A cached bridge with
    # new Flutter swatches is not a complete bundle.
    for folder, labels in TEXTURES.items():
        for label in labels:
            path = Path("resources") / folder / f"{label}.jpg"
            require_file(path)
            if binary.count(path.read_bytes()) != copies:
                raise SystemExit(f"Expected {copies} embedded copies of {path} in {name}")
    print(f"Verified {sum(map(len, TEXTURES.values()))} embedded textures in {name}")


def verify_assets(names, read):
    # Flutter percent-encodes non-ASCII asset keys on some platforms.
    assets = {}
    samples = {}
    for name in names:
        if "/flutter_assets/assets/book/" in name:
            assets[unquote(name.split("/")[-1])] = name
        elif "/flutter_assets/assets/" in name and not name.endswith("/"):
            key = name.split("/flutter_assets/assets/")[-1]
            if key.split("/")[0] in TEXTURES:
                samples[key] = name
    thumbnails = {f"{folder}/{label}.png" for folder, labels in TEXTURES.items() for label in labels}
    if set(samples) != thumbnails:
        raise SystemExit(f"Missing or unexpected texture thumbnails: {sorted(set(samples) ^ thumbnails)}")
    for name, path in samples.items():
        source = Path("app/assets") / name
        require_file(source)
        if read(path) != source.read_bytes():
            raise SystemExit(f"Different texture thumbnail: {name}")
    prepared = Path("app/assets/book")
    fonts = list(Path("resources/fonts").glob("*.ttf"))
    expected = [*fonts, *Path("resources/licenses").glob("*.txt"),
                Path("engine/licenses/THIRD-PARTY.txt"), Path("resources/icons/InkLeaf.png"),
                *(prepared / font.with_suffix(".bin").name for font in fonts)]
    stale = {name for name in assets if name.endswith((".ttf", ".bin", "-OFL.txt"))} - {
        source.name for source in expected
    }
    if stale:
        raise SystemExit(f"Unexpected cached font assets: {sorted(stale)}")
    for source in expected:
        require_file(source)
        if source.name not in assets or read(assets[source.name]) != source.read_bytes():
            raise SystemExit(f"Missing or different asset: {source.name}")
    print(f"Verified {len(fonts)} fonts, {len(samples)} texture thumbnails and {len(expected) - len(fonts)} other assets")


def verify_zip(path, platform, root):
    program = {
        "macos": "moye.app/Contents/MacOS/moye",
        "windows": "moye.exe",
        "linux": "bundle/moye",
        "android": path.with_suffix(".apk").name,
        "ios": "Runner.app/Runner",
    }[platform]
    with ZipFile(path) as archive:
        if any(name.lower().endswith((".zip", ".tar.gz")) for name in archive.namelist()):
            raise SystemExit("Unexpected nested archive")
        entry = archive.getinfo(program)
        if not entry.file_size:
            raise SystemExit(f"Empty program: {program}")
        if platform == "android":
            if archive.namelist() != [program] or archive.read(entry) != root.read_bytes():
                raise SystemExit("Expected a single, unchanged APK")
        elif platform != "windows":
            if not entry.external_attr >> 16 & stat.S_IXUSR:
                raise SystemExit(f"Not executable: {program}")
            for link in root.rglob("*"):
                if link.is_symlink():
                    info = archive.getinfo(link.relative_to(root.parent).as_posix())
                    if not stat.S_ISLNK(info.external_attr >> 16) or archive.read(info) != os.fsencode(os.readlink(link)):
                        raise SystemExit(f"Changed symbolic link: {link}")


def main(platform):
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if sha != os.environ["SOURCE_SHA"]:
        raise SystemExit("Checkout does not match the requested commit")
    manifest = Path("app/pubspec.yaml").read_text(encoding="utf-8")
    version = re.search(r"^version:\s+([\d.]+)\+(\d+)$", manifest, re.M)
    if not version:
        raise SystemExit("Expected version: x.y.z+build in app/pubspec.yaml")
    builds = Path("app/build")
    bundle, label = {
        "macos": ("macos/Build/Products/Release/moye.app", "macOS"),
        "windows": ("windows/x64/runner/Release", "Windows-x64"),
        "linux": ("linux/x64/release/bundle", "Linux-x64"),
        "android": ("app/outputs/flutter-apk/app-release.apk", "Android-test"),
        "ios": ("ios/iphoneos/Runner.app", "iOS-arm64-unsigned"),
    }[platform]
    root = builds / bundle
    out = Path("dist") / f"Moye-{version[1]}-{version[2]}-Trial-{label}-{sha[:8]}.zip"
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
                bridge = f"lib/{abi}/libmoye_bridge.so"
                verify_textures(apk.read(bridge), bridge)
            verify_assets(apk.namelist(), apk.read)
        with ZipFile(out, "x") as archive:
            archive.write(root, out.with_suffix(".apk").name)
    else:
        verify_assets((p.as_posix() for p in root.rglob("*") if p.is_file()),
                      lambda name: Path(name).read_bytes())
        bridge = root / {
            "linux": "lib/libmoye_bridge.so",
            "windows": "moye_bridge.dll",
            "macos": "Contents/Frameworks/libmoye_bridge.dylib",
            "ios": "Runner",
        }[platform]
        require_file(bridge)
        verify_textures(bridge.read_bytes(), bridge, 2 if platform == "macos" else 1)
        if platform == "linux":
            require_file(root / "moye")
            subprocess.run(["zip", "-qry", out.resolve(), root.name], cwd=root.parent, check=True)
        elif platform == "windows":
            require_file(root / "moye.exe")
            shutil.make_archive(str(out.with_suffix("")), "zip", root)
        else:
            if platform == "macos":
                require_file(root / "Contents/MacOS/moye")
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
    verify_zip(out, platform, root)
    with out.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    line = f"{digest}  {out.name}"
    checksum.write_text(line + "\n", encoding="ascii", newline="\n")
    print(line)
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(f"### {platform} · SHA-256\n\n```\n{line}\n```\n")
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(f"zip={out.as_posix()}\n")


if __name__ == "__main__":
    main(sys.argv[1])
