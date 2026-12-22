"""Generate independent, unprotected Kindle fixtures with calibre (development only)."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory
from zipfile import ZipFile
import sys


def samples(folder, calibre):
    folder.mkdir(parents=True, exist_ok=True)
    epub = folder.parent / "溪山小記.epub"
    texts = [
        ("版权页", "版权所有，侵权必究。"),
        ("卷一", "暮春初霽，循石徑入山。雲從樹杪起，時聞松間泉響。"),
        ("溪橋", "溪橋東畔，老柳臨波。風過長堤【一作短堤】，落花逐水。"
                 "舟人繫纜於石，笑指青山深處，謂余曰，雨後泉清，可試新茶。"
                 "過橋數十步，見竹籬茅舍，門前有白鷺，見人不驚。"),
        ("夜泊", "日暮維舟，遠山漸暗。江上月明，沙洲如雪，兩岸漁燈相映。"),
        ("卷二", "明晨出谷，回望群峰，皆在煙雨中。"),
    ]
    with ZipFile(epub, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", '<container><rootfiles><rootfile full-path="book.opf" '
                   'media-type="application/oebps-package+xml"/></rootfiles></container>')
        items, spine, toc = "", "", ""
        for i, (title, text) in enumerate(texts):
            items += f'<item id="p{i}" href="{i}.xhtml" media-type="application/xhtml+xml"/>'
            spine += f'<itemref idref="p{i}"/>'
            tag = "h2" if i in (2, 3) else "h1"
            z.writestr(f"{i}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title>'
                       f'</head><body><{tag} id="s{i}">{title}</{tag}><p>{text}</p></body></html>')
            toc += (f'<navPoint id="n{i}" playOrder="{i+1}"><navLabel><text>{title}</text></navLabel>'
                    f'<content src="{i}.xhtml#s{i}"/>')
            if i != 1:
                toc += "</navPoint>"
            if i == 3:
                toc += "</navPoint>"
        z.writestr("book.opf", '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="id" version="2.0">'
                   '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>溪山小記</dc:title>'
                   '<dc:creator>林小舟</dc:creator><dc:language>zh-TW</dc:language>'
                   '<dc:identifier id="id">moye-test</dc:identifier></metadata><manifest>'
                   f'{items}<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>'
                   f'<spine toc="ncx">{spine}</spine></package>')
        z.writestr("toc.ncx", '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
                   f'<docTitle><text>溪山小記</text></docTitle><navMap>{toc}</navMap></ncx>')
    for name, options in [
        ("溪山小記·舊版.mobi", ["--mobi-file-type=old", "--mobi-toc-at-start"]),
        ("溪山小記·合訂.azw", ["--mobi-file-type=both", "--dont-compress"]),
        ("溪山小記·新版.azw3", []),
    ]:
        path = folder / name
        target = path.with_suffix(".mobi") if path.suffix == ".azw" else path
        run([calibre, epub, target, "--output-profile=kindle", "--language=zh", *options], check=True)
        if path != target:
            target.replace(path)
        data = path.read_bytes()
        offset = int.from_bytes(data[78:82], "big")
        assert data[60:68] == b"BOOKMOBI" and data[offset+12:offset+14] == b"\0\0"
        assert (b"BOUNDARY" in data) == (path.suffix == ".azw")
        assert (int.from_bytes(data[offset+36:offset+40], "big") == 8) == (path.suffix == ".azw3")


def verify(folder, command):
    import pymupdf

    original = {f: f.read_bytes() for f in folder.iterdir()}
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        for omit in (False, True):
            dest = root / str(omit)
            dest.mkdir()
            run([*command, "--export", "--vermilion", *(["--omit-copyright"] if omit else []),
                 dest, folder, next(iter(original))], check=True)
            assert len(list(dest.iterdir())) == 3
            for source in original:
                with pymupdf.open(next(dest.glob(source.stem + "*.pdf"))) as pdf:
                    assert pdf.metadata["title"] == "溪山小記" and "林小舟" in pdf[0].get_text()
                    toc = pdf.get_toc()[2:]
                    assert [t[1] for t in toc] == ([] if omit else ["版权页"]) + ["卷一", "溪橋", "夜泊", "卷二"], toc
                    if source.suffix != ".mobi":
                        assert [t[0] for t in toc[-4:]] == [1, 2, 2, 1]
                    assert [a["page"]+1 for a in pdf[1].get_links()[:-2]] == [t[2] for t in toc]
                    assert "明晨出谷" in "".join(pdf[toc[-1][2]-1].get_text().split())
                    text = "".join("".join(p.get_text().split()) for p in list(pdf)[2:])
                    assert text.count("版权所有") == int(not omit)
                    assert text.count("溪橋東畔") == text.count("暮春初霽") == text.count("日暮維舟") == 1
                    assert "一作短堤" in text and "TableofContents" not in text
        broken, out = root / "bad", root / "out"
        broken.mkdir()
        out.mkdir()
        for path, data in original.items():
            first = int.from_bytes(data[78:82], "big")
            (broken / ("损坏" + path.suffix)).write_bytes(data[:first+8])
            (broken / ("保护" + path.suffix)).write_bytes(data[:first+12]+b"\0\2"+data[first+14:])
            if path.suffix == ".azw":
                start = data.index(b"BOUNDARY") + 8
                assert data[start+16:start+20] == b"MOBI"
                (broken / "副本保护.azw").write_bytes(data[:start+12]+b"\0\1"+data[start+14:])
        (broken / "其他.azw3").write_bytes(b"not bookmobi" * 100)
        result = run([*command, "--export", out, broken], capture_output=True, text=True)
        assert result.returncode == 1 and not list(out.iterdir()), result
        assert result.stdout.count("DRM 保护") == 4 and "不支持此 Kindle" in result.stdout, result.stdout
        assert all(f.read_bytes() == data for f, data in original.items())
        print("Kindle PASS")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        books = Path(tmp) / "文稿"
        samples(books, sys.argv[1])
        verify(books, sys.argv[2:])
