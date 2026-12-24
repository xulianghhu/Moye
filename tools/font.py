"""Optional regeneration: python3 font.py /path/to/@xiao-xue-seng/tw-kai-aligned"""
from pathlib import Path
import sys
from copy import deepcopy
from fontTools.ttLib import TTFont
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

src = Path(sys.argv[1])
resources = Path(__file__).resolve().parents[1] / "resources"
vertical = dict(zip("【】（）()《》〈〉「」『』“”‘’〔〕〖〗：", "︻︼︵︶︵︶︽︾︿﹀﹁﹂﹃﹄﹁﹂﹃﹄︹︺︻︼︰", strict=True))
notice = ("InkLeaf Columns: rotated and re-spaced derivative of TW-Kai-Aligned 1.002, "
          "based on TW-Kai 11508.01. (c) 2026 Ministry of Digital Affairs. "
          "Copyright (c) 2026, xiao-xue-seng. Licensed under the SIL OFL 1.1.")
license_text = notice + "\n\n" + (src / "LICENSE").read_text(encoding="utf-8")
(resources / "licenses" / "OFL.txt").write_text(license_text, encoding="utf-8")

def build(folder, family):
    forms = {}
    for file in sorted((src / folder).glob("*.woff2")):
        f = TTFont(file)
        assert f["head"].unitsPerEm == 1024
        for cp, name in f.getBestCmap().items():
            if (folder == "ext-b" and cp < 65536) or 0xE000 <= cp <= 0xF8FF or cp >= 0xF0000:
                continue
            g = f["glyf"][name]
            if g.numberOfContours > 0:
                g.removeHinting()
                forms[chr(cp)] = (g, f["hmtx"][name][0])
    assert len(forms) > 20000
    glyphs = {".notdef": TTGlyphPen(None).glyph()}
    metrics = {".notdef": (1024, 0)}
    cmap = {}
    for c in sorted(set(forms) | (set(vertical) if folder == "base" else set())):
        raw, advance = forms[vertical.get(c, c)]
        g = deepcopy(raw)
        coords = g.coordinates
        cx, cy = (g.xMin + g.xMax) / 2, (g.yMin + g.yMax) / 2
        width = 1024
        if c in "，。、":
            width = 320
            coords.translate((792-cx, 750-cy))
        elif c in vertical or c in ",.:;·．":
            width = 730
            coords.translate((512-cx, 910-width/2-cy))
        elif c in "…—－─-":
            coords.transform(((0,-1),(1,0)))
            coords.translate((512-cy, 398+cx))
        else:
            coords.translate(((1024-advance)/2, 0))
        # A PDF text run advances down the page after a clockwise quarter-turn.
        coords.transform(((0,1),(-1,0)))
        coords.translate((910,-512))
        coords.toInt()
        g.recalcBounds(None)
        key = "u%05X" % ord(c)
        glyphs[key] = g
        metrics[key] = width, g.xMin
        cmap[ord(c)] = key
    fb = FontBuilder(1024, isTTF=True)
    fb.setupGlyphOrder(list(glyphs))
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=512, descent=-512)
    fb.setupNameTable(dict(familyName=family, styleName="Regular", fullName=family+" Regular",
                           psName=family+"-Regular", uniqueFontIdentifier=family+"-1",
                           copyright=notice, licenseDescription=license_text))
    fb.setupOS2(sTypoAscender=512, sTypoDescender=-512, usWinAscent=1024, usWinDescent=1024, fsType=0)
    fb.setupPost(keepGlyphNames=False)
    fb.setupMaxp()
    fb.save(resources / "fonts" / (family + ".ttf"))
    print(family, len(cmap), flush=True)

build("base", "InkLeaf")
build("ext-b", "InkLeafExt")
