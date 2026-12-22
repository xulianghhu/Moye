"""Prepare optional vertical faces. See Resources/字体来源.txt for upstream versions."""
from copy import deepcopy
from pathlib import Path
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

faces = {
    "ming": ("I.Ming-8.10.ttf", "I.Ming-Regular", "InkColumnOne", "IMing-IPA.txt"),
    "genryu": ("GenRyuMin2TC-R.otf", "GenRyuMin2TC-R", "InkRiverTC", "GenRyu-OFL.txt"),
    "wenkai": ("LXGWWenKaiTC-Regular.ttf", "LXGWWenKaiTC-Regular", "InkCloudTC", "LXGW-OFL.txt"),
    "zhuque": ("ZhuqueFangsong-Regular.ttf", "ZhuqueFangsong-Regular", "InkVermilion", "Zhuque-OFL.txt"),
    "serif": ("SourceHanSerifTC-Regular.otf", "SourceHanSerifTC-Regular", "InkSerifTC", "Adobe-OFL.txt"),
    "sung": ("ChironSungHK-Regular.ttf", "ChironSungHK-Regular", "InkHarborSerif", "ChironSung-OFL.txt"),
    "iansui": ("Iansui-Regular.ttf", "Iansui-Regular", "InkHerb", "Iansui-OFL.txt"),
    "huninn": ("Huninn-Regular.ttf", "Huninn-Regular", "InkPearl", "Huninn-OFL.txt"),
    "hei": ("ChironHeiHK-Regular.ttf", "ChironHeiHK-Regular", "InkHarborSans", "ChironHei-OFL.txt"),
}

def build(folder, key):
    filename, expected, family, license_file = faces[key]
    font = TTFont(folder/filename)
    if font["name"].getDebugName(6) != expected:
        raise ValueError(f"Wrong face: expected {expected}")
    # Web subsets may have the same PostScript name as the desktop face.
    if len(font.getBestCmap()) < 10000:
        raise ValueError(f"Expected a complete desktop font, not a subset: {filename}")
    out = Path(__file__).resolve().parents[1]/"Resources"
    em = font["head"].unitsPerEm
    mid = (font["OS/2"].sTypoAscender + font["OS/2"].sTypoDescender) // 2
    glyphset = font.getGlyphSet()
    glyphs = {".notdef": TTGlyphPen(None).glyph()}
    cmap, originals = {}, {}
    metrics = {".notdef": (em, 0)}
    for cp, name in sorted(font.getBestCmap().items()):
        dest = f"u{cp:05X}"
        # Separate aliases let Quartz write an unambiguous PDF ToUnicode map.
        if name in originals:
            pen = TTGlyphPen(glyphs)
            pen.addComponent(originals[name], (1, 0, 0, 1, 0, 0))
            g = pen.glyph()
            left = metrics[originals[name]][1]
        else:
            if "glyf" in font:
                g = deepcopy(font["glyf"][name])
                if g.isComposite():
                    coords, ends, flags = g.getCoordinates(font["glyf"])
                    g.coordinates, g.endPtsOfContours, g.flags = coords, ends, flags
                    g.numberOfContours = len(ends)
                    del g.components
                if not g.numberOfContours:
                    continue
                g.removeHinting()
                g.coordinates.transform(((0, 1), (-1, 0)))
                g.coordinates.translate((mid + em//2, -em//2))
                g.coordinates.toInt()
            else:
                pen = TTGlyphPen(None)
                quadratic = Cu2QuPen(pen, max_err=em/2000, reverse_direction=True)
                glyphset[name].draw(TransformPen(quadratic, (0, 1, -1, 0, mid+em//2, -em//2)))
                g = pen.glyph()
                if not g.numberOfContours:
                    continue
            g.recalcBounds(None)
            if g.xMin < 0 or g.xMax > em:
                g.coordinates.translate((min(max(0, -g.xMin), em-g.xMax), 0))
                g.recalcBounds(None)
            originals[name] = dest
            left = g.xMin
        glyphs[dest] = g
        metrics[dest] = em, left
        cmap[cp] = dest
    fb = FontBuilder(em, isTTF=True)
    fb.setupGlyphOrder(list(glyphs))
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=em//2, descent=-em//2)
    license_text = (out/license_file).read_text()
    credit = font["name"].getDebugName(0) or license_text.split("\n\n")[0]
    fb.setupNameTable(dict(familyName=family, styleName="Regular", fullName=family+" Regular",
                           psName=family+"-Regular", uniqueFontIdentifier=family+"-1",
                           copyright=credit, licenseDescription=license_text))
    fb.setupOS2(sTypoAscender=em//2, sTypoDescender=-em//2, usWinAscent=em, usWinDescent=em, fsType=0)
    fb.setupPost(keepGlyphNames=False)
    fb.setupMaxp()
    path = out/(family+".ttf")
    fb.save(path)
    assert TTFont(path).getBestCmap().keys() == cmap.keys()
    print(key, len(cmap), "nonempty mappings,", len(originals), "distinct outlines")

if __name__ == "__main__":
    for face in sys.argv[2:] or faces:
        build(Path(sys.argv[1]), face)
