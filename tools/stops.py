"""Regenerate the three original side marks with fontTools (not needed to build)."""
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen


def mark(c):
    pen = TTGlyphPen(None)

    # In the PDF's clockwise text matrix, x advances down and y points right.
    # Leave room for the left half of a paired gloss and for repeated marks.
    def pt(x, y):
        return 51 + y, 535 + x

    if c == "。":
        for r in (92, -52):
            d = abs(r)
            pen.moveTo(pt(r, 0))
            for x, y, u, v in [(r, d, 0, d), (-r, d, -r, 0), (-r, -d, 0, -d), (r, -d, r, 0)]:
                pen.qCurveTo(pt(x, y), pt(u, v))
            pen.closePath()
    elif c == "，":
        pen.moveTo(pt(-68, 95))
        pen.qCurveTo(pt(12, 45), pt(6, 15))
        pen.qCurveTo(pt(-72, 33), pt(-68, -43))
        pen.qCurveTo(pt(-64, -111), pt(10, -100))
        pen.qCurveTo(pt(85, -91), pt(69, -17))
        pen.qCurveTo(pt(55, 71), pt(-55, 115))
        pen.closePath()
    else:
        pen.moveTo(pt(-83, -61))
        pen.qCurveTo(pt(31, -31), pt(69, 30))
        pen.qCurveTo(pt(97, 84), pt(27, 79))
        pen.qCurveTo(pt(-8, 76), pt(-83, -61))
        pen.closePath()
    glyph = pen.glyph()
    glyph.recalcBounds(None)
    return glyph


glyphs = {".notdef": TTGlyphPen(None).glyph()}
cmap = {ord(c): f"uni{ord(c):04X}" for c in "，。、"}
glyphs.update({key: mark(chr(cp)) for cp, key in cmap.items()})
font = FontBuilder(1024, isTTF=True)
font.setupGlyphOrder(list(glyphs))
font.setupCharacterMap(cmap)
font.setupGlyf(glyphs)
font.setupHorizontalMetrics({k: (320, getattr(g, "xMin", 0)) for k, g in glyphs.items()})
font.setupHorizontalHeader(ascent=512, descent=-512)
font.setupNameTable(dict(familyName="InkStops", styleName="Regular", fullName="InkStops Regular",
                         psName="InkStops-Regular", uniqueFontIdentifier="InkStops-1"))
font.setupOS2(sTypoAscender=512, sTypoDescender=-512, usWinAscent=700, usWinDescent=512, fsType=0)
font.setupPost()
font.setupMaxp()
font.font["head"].created = font.font["head"].modified = 3850070400
font.font.recalcTimestamp = False
font.save(Path(__file__).resolve().parents[1] / "tests/fixtures/InkStops.ttf")
