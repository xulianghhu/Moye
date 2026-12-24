"""Build InkWood.ttf. Each codepoint has a separate glyph for PDF extraction."""
from pathlib import Path
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen


def mark(c):
    pen = TTGlyphPen(None)

    def circle(down, right, radius):
        d = abs(radius)
        pen.moveTo((down+radius, right))
        for x, y, u, v in [(radius,d,0,d),(-radius,d,-radius,0),(-radius,-d,0,-d),(radius,-d,radius,0)]:
            pen.qCurveTo((down+x,right+y),(down+u,right+v))
        pen.closePath()

    def line(points):
        pen.moveTo(points[0])
        for p in points[1:]:
            pen.lineTo(p)
        pen.closePath()

    if c in "。！？":
        circle(69, 528, 82)
        circle(69, 528, -46)
        advance = 176
    elif c == "，":
        pen.moveTo((162,479))
        pen.qCurveTo((116,543),(85,537))
        pen.qCurveTo((98,464),(32,469))
        pen.qCurveTo((-27,473),(-23,534))
        pen.qCurveTo((-19,594),(56,592))
        pen.qCurveTo((131,587),(178,490))
        pen.closePath()
        advance = 200
    elif c == "、":
        pen.moveTo((1,449))
        pen.qCurveTo((21,552),(86,594))
        pen.qCurveTo((145,623),(142,553))
        pen.qCurveTo((139,520),(1,449))
        pen.closePath()
        advance = 168
    elif c in "：；":
        for pos in (39, 184):
            circle(pos, 528, 42)
        advance = 232
    elif c == "…":
        for pos in (88, 264, 440):
            circle(pos, 0, 35)
        advance = 528
    elif c == "—":
        line([(0,-12),(0,12),(552,12),(552,-12)])
        advance = 528
    elif c in "《》":
        advance = 288
        sign = 1 if c=="《" else -1
        for pos in (101, 187):
            line([(pos+sign*x,y) for x,y in [(0,-212),(-84,0),(0,212),(22,212),(-58,0),(22,-212)]])
    elif c in "「」『』“”‘’﹁﹂﹃﹄〝〞〟«»‹›\"'＂＇":
        # Separate, non-empty glyphs with zero advance in PDF invisible text mode.
        circle(12,0,10)
        advance = 0
    else:
        advance = 352
        sign = 1 if c in "【（(〔" else -1
        pen.moveTo((176+sign*95,-337))
        pen.qCurveTo((176-sign*212,0),(176+sign*95,337))
        pen.lineTo((176+sign*114,325))
        pen.qCurveTo((176-sign*152,0),(176+sign*114,-325))
        pen.closePath()
    g = pen.glyph()
    g.recalcBounds(None)
    return g, advance


glyphs = {".notdef": TTGlyphPen(None).glyph()}
metrics = {".notdef": (1024,0)}
cmap = {}
variants = {c: group[0] for group in (
    "。｡．﹒︒.", "！﹗︕!", "？﹖︖?", "，﹐︐,", "、､﹑︑", "：﹕︓:", "；﹔︔;",
) for c in group[1:]}
for c in "。！？，、：；…—《》「」『』“”‘’﹁﹂﹃﹄〝〞〟«»‹›\"'＂＇【】（）()〔〕" + "".join(variants):
    name = f"uni{ord(c):04X}"
    cmap[ord(c)] = name
    glyphs[name], width = mark(variants.get(c, c))
    metrics[name] = (width,glyphs[name].xMin)
builder = FontBuilder(1024,isTTF=True)
builder.setupGlyphOrder(list(glyphs))
builder.setupCharacterMap(cmap)
builder.setupGlyf(glyphs)
builder.setupHorizontalMetrics(metrics)
builder.setupHorizontalHeader(ascent=512,descent=-512)
builder.setupNameTable(dict(familyName="InkWood",styleName="Regular",fullName="InkWood Regular",
                            psName="InkWood-Regular",uniqueFontIdentifier="InkWood-1"))
builder.setupOS2(sTypoAscender=512,sTypoDescender=-512,usWinAscent=700,usWinDescent=512,fsType=0)
builder.setupPost()
builder.setupMaxp()
builder.font["head"].created = builder.font["head"].modified = 3850070400
builder.font.recalcTimestamp = False
builder.save(Path(__file__).resolve().parents[1] / "resources/fonts/InkWood.ttf")
