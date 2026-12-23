"""Regenerate the titled master and Flutter desktop icons. Not needed at build time."""
from pathlib import Path

import pymupdf
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from PIL import Image


root = Path(__file__).resolve().parents[1]
assets = root / "resources"
base = Image.open(assets / "icons/design/D-玄金.png").convert("RGBA")
face = TTFont(assets / "fonts/InkLeaf.ttf")
glyphs = face.getGlyphSet()
paths = []
for char, center in zip("墨葉", (304, 419)):
    name = face.getBestCmap()[ord(char)]
    g = face["glyf"][name]
    # The bundled typeface is rotated for vertical PDF writing. Its y maps to
    # screen x and x to screen y, centered in the original 101 x 253 label.
    scale = min(83 / (g.yMax-g.yMin), 94 / (g.xMax-g.xMin))
    x = 350.5 - scale*(g.yMin+g.yMax)/2
    y = center - scale*(g.xMin+g.xMax)/2
    pen = SVGPathPen(glyphs, ntos=lambda v: f"{v:.3f}")
    glyphs[name].draw(TransformPen(pen, (0,scale,scale,0,x,y)))
    paths.append(f'<path d="{pen.getCommands()}"/>')

title = '<g fill="#fbe3ad" stroke="#fbe3ad" stroke-width="1" stroke-linejoin="round">' + "".join(paths) + "</g>"
svg = '<svg xmlns="http://www.w3.org/2000/svg" width="101" height="253" viewBox="300 235 101 253">' + title + "</svg>"
with pymupdf.open(stream=svg.encode(), filetype="svg") as doc:
    pix = doc[0].get_pixmap(matrix=pymupdf.Matrix(4,4), alpha=True)
    label = Image.frombytes("RGBa", (pix.width,pix.height), pix.samples).convert("RGBA")
base.alpha_composite(label.resize((101,253), Image.Resampling.LANCZOS), (300,235))
base.save(assets / "icons/InkLeaf.png")
base.save(root / "app/windows/runner/resources/app_icon.ico",
          sizes=[(n, n) for n in (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)])
mac = root / "app/macos/Runner/Assets.xcassets/AppIcon.appiconset"
for size in (16, 32, 64, 128, 256, 512, 1024):
    base.resize((size, size), Image.Resampling.LANCZOS).save(mac / f"app_icon_{size}.png")
