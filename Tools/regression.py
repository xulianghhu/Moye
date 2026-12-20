"""Independent PDF regression checks. Requires PyMuPDF, only for development."""
import sys
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile
import pymupdf as pdf

def samples(folder):
    folder.mkdir(exist_ok=True)
    (folder/"文稿").mkdir(exist_ok=True)
    (folder/"文稿/诗稿.txt").write_text("# 卷一\n## 山中\n【有序】\n风起山云动，石间泉水清。日斜林下静，溪上晚舟明。\n古树【此处原作老树，据别本改。】迎春绿，溪桥映月明。\n𠀀")
    with ZipFile(folder/"别集.epub","w") as f:
        f.writestr("mimetype","application/epub+zip")
        f.writestr("META-INF/container.xml",'<container><rootfiles><rootfile full-path="OPS/content.opf"/></rootfiles></container>')
        f.writestr("OPS/content.opf",'''<package xmlns="http://www.idpf.org/2007/opf"><metadata><title>山水別集</title><creator>林小山</creator></metadata>
            <manifest><item id="nav" href="toc.xhtml" properties="nav"/><item id="b" href="text/b.xhtml"/>
            <item id="a" href="text/a.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>''')
        f.writestr("OPS/toc.xhtml",'''<html xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>
        <li><a href="text/a.xhtml#q">清晨</a><ol><li><a href="text/a.xhtml#p">晨景</a></li></ol></li>
        <li><a href="text/b.xhtml">暮色</a></li></ol></nav></body></html>''')
        f.writestr("OPS/text/a.xhtml",'<html><body><div id="q">清晨</div><p><span id="p">晨景</span></p><p>山雨初晴<br/>日照松林</p></body></html>')
        f.writestr("OPS/text/b.xhtml",'<html><body><h1>暮色</h1><p>晚霞映水</p></body></html>')
    with ZipFile(folder/"山居笔记.docx","w") as f:
        f.writestr("[Content_Types].xml",'''<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>''')
        f.writestr("_rels/.rels",'''<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>''')
        f.writestr("word/document.xml",'''<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>山居</w:t></w:r></w:p>
        <w:p><w:r><w:t>窗前竹影</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r><w:r><w:t>斜入书房</w:t></w:r></w:p>
        </w:body></w:document>''')
        f.writestr("word/footnotes.xml",'''<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:footnote w:id="2"><w:p><w:r><w:t>一作松影</w:t></w:r></w:p></w:footnote></w:footnotes>''')
    with pdf.open() as d:
        for title,text in [("序言","云开月出，湖面如镜。"),("夜渡","风过小桥，白鹭飞来。")]:
            p = d.new_page()
            p.insert_text((80,96),title+"\n"+text,fontname="china-s",fontsize=18)
        d.set_toc([[1,"序言",1],[1,"夜渡",2]])
        d.save(folder/"湖上行舟.pdf")

def smart_layout(app, tmp):
    src = Path(tmp)/"湖畔試排（選本） (校訂版).txt"
    out = Path(tmp)/"proof"
    out.mkdir()
    src.write_text("# 詞\n## 試調[1]\n河堤柳色新，湖上春風早[2]。 遠岸有歸舟，斜陽過野橋。\n"
                   "說明：試寫湖畔日暮。\n集評：末句尤佳。\n[1]詞調。\n[2]春日之風。\n"
                   "# 詩\n## 山行[1]【有序】\n題序：春日遊山，偶有所感。\n"
                   "風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。\n[1]山路。\n"
                   "# 雜記\n短文[3]，此處不作詩詞。另記[3]，其後又見[3]。\n")
    cmd = [str(app/"Contents/MacOS/InkLeaf"),"--export"]
    subprocess.run(cmd+["--no-cover",str(out),str(src)],check=True)
    with pdf.open(next(out.glob("*.pdf"))) as d:
        assert d.metadata["title"] == src.stem
        for page in d:
            rail = page.get_text(clip=pdf.Rect(27,185,72,340))
            assert "".join(rail.split()) == "湖畔試排",rail
        toc=d.get_toc()
        assert [t[1] for t in toc if t[0]==1]==["目錄","詞","詩","雜記"],toc
        assert {"說明","集評","注釋","題序","山行【有序】"}.issubset({t[1] for t in toc})
        marks=[]
        for i in range(toc[1][2]-1,len(d)):
            page=d[i]
            ls=page.get_links()[:-2]
            numbers=[s for b in page.get_text("dict")["blocks"] for l in b["lines"] for s in l["spans"]
                     if s["text"] in ("[1]","[2]","[3]") and s["color"]>>16 > (s["color"] & 255)]
            assert len(numbers)==len(ls)
            marks.extend((s["text"],i,a["page"]) for s,a in zip(numbers,ls))
        assert len(marks)==6 and all((name,b,a) in marks and name!="[3]" for name,a,b in marks)
        page=d[next(t[2] for t in toc if t[1]=="試調")-1]
        a,b=[page.search_for(k)[0] for k in ("河堤柳色新","遠岸有歸舟")]
        assert a.x0>b.x0 and abs(a.y0-b.y0)<1
        assert "短文[3]" in "".join(d[-1].get_text().split())
    def export(name, source, flags=()):
        dest = Path(tmp)/name
        dest.mkdir()
        subprocess.run(cmd+list(flags)+[str(dest),str(source)],check=True)
        return next(dest.glob("*.pdf"))
    bare = next(out.glob("*.pdf"))
    covered = export("added",bare)
    assert export("again",covered).read_bytes() == covered.read_bytes()
    removed = export("removed",covered,["--no-cover"])
    for path,shift in [(covered,1),(removed,0)]:
        with pdf.open(bare) as a, pdf.open(path) as b:
            assert len(b) == len(a)+shift
            assert b.get_toc()[shift:] == [[n,s,i+shift] for n,s,i in a.get_toc()]
            if shift:
                assert "".join(b[0].get_text().split()) == "湖畔試排"
                assert b[0].get_links()[0]["page"] == 1
            for i,page in enumerate(a):
                other=b[i+shift]
                assert page.get_text() == other.get_text()
                assert sorted(l["page"]+shift for l in page.get_links()) == sorted(l["page"] for l in other.get_links())
    long_title = "山川風物四時花木鳥獸蟲魚圖說補遺及歷代詩文評注合編"
    raw = Path(tmp)/(long_title+"（選本） (來源)・繁體豎排.txt")
    raw.write_text("作者：未知\n# 卷一\n山中記。")
    with pdf.open(export("long",raw)) as book:
        assert "".join(book[0].get_text().split()) == long_title
        boxes = [word[:4] for word in book[0].get_text("words")]
        assert len({int(x) for x,_,_,_ in boxes}) >= 2
        assert all(pdf.Rect(54,56,149,528).contains(pdf.Rect(box)) for box in boxes)

def typefaces(app, tmp, src, originals):
    cmd = [str(app/"Contents/MacOS/InkLeaf"), "--export"]
    aliases = Path(tmp)/"異體.txt"
    aliases.write_text("# 詞\n## 水調歌頭\n明月幾時有[1]，把酒問青天。\n[1]原注。\n# 字例\n万萬东東俞兪清淸閒𠀀\n")
    for option, family in [("ming","InkColumnOne"), ("genryu","InkRiverTC"), ("wenkai","InkCloudTC"),
                           ("zhuque","InkVermilion"), ("serif","InkSerifTC")]:
        out = Path(tmp)/option
        out.mkdir()
        res = subprocess.run(cmd+["--font="+option,"--traditional",str(out),str(src)],check=True,capture_output=True,text=True)
        if option != "ming":
            assert "补排" in res.stdout, res.stdout
        assert len(list(out.glob("*.pdf"))) == len(originals)
        for original in originals:
            with pdf.open(original) as base, pdf.open(out/original.name) as d:
                assert d.get_toc() == base.get_toc()
                assert d[0].get_pixmap().samples == base[0].get_pixmap().samples
                assert any(family in f[3] for f in d[2].get_fonts())
                assert d[2].get_pixmap().samples != base[2].get_pixmap().samples
                for i,page in enumerate(d):
                    assert "".join(page.get_text().split()) == "".join(base[i].get_text().split()), (option,original,i)
                    assert [a["page"] for a in page.get_links()] == [a["page"] for a in base[i].get_links()]
        subprocess.run(cmd+["--font="+option,str(out),str(aliases)],check=True)
        with pdf.open(next(out.glob("異體*.pdf"))) as d:
            assert d[2].search_for("明月幾時有")
            assert "万萬东東俞兪清淸閒𠀀" in "".join(d[-1].get_text().split()),d[-1].get_text()
            links = [(i,l["page"]) for i in range(2,len(d)) for l in d[i].get_links()[:-2]]
            assert len(links) == 2 and links[0] == links[1][::-1], links

def run(app):
    with TemporaryDirectory() as tmp:
        src = Path(tmp)/"in"
        dest = Path(tmp)/"out"
        dest.mkdir()
        samples(src)
        cmd = [str(app/"Contents/MacOS/InkLeaf"),"--export","--traditional",str(dest),str(src)]
        subprocess.run(cmd,check=True)
        files = sorted(dest.glob("*.pdf"))
        assert len(files) == 4,files
        original = {f:f.read_bytes() for f in files}
        for f in files:
            with pdf.open(f) as d:
                assert d.get_toc()[:2] == [[1,"封面",1],[1,"目錄",2]]
                rgb = d[0].get_pixmap().pixel(300,300)
                assert all(abs(a-b) <= 1 for a,b in zip(rgb,(47,116,186))),rgb
                assert d[0].get_links()[0]["page"] == 1
                assert d[1].get_links()[0]["page"] == 2
                assert d[-1].get_links()[0]["page"] == 1
                text = "".join(p.get_text() for p in d).replace("\n","")
                if f.name.startswith("别集"):
                    assert d.get_toc()[2:] == [[1,"清晨",3],[2,"晨景",3],[1,"暮色",4]],d.get_toc()
                    assert "林小山" in d[0].get_text() and "山水別集" in d[0].get_text()
                    assert text.index("山雨初晴") < text.index("晚霞映水")
                if f.name.startswith("诗稿"):
                    assert "山中【有序】" in text and "風起山雲動" in text and "𠀀" in text,text
                    first = d[2].search_for("風起山雲動")[0]
                    second = d[2].search_for("日斜林下靜")[0]
                    assert first.x0 > second.x0 and abs(first.y0-second.y0) < 1
                if f.name.startswith("山居"):
                    assert "窗前竹影【一作松影】斜入書房" in text,text
                if f.name.startswith("湖上"):
                    assert "雲開月出" in text and len(d.get_toc()) == 4,text
        typefaces(app,tmp,src,original)
        with pdf.open() as d:
            d.new_page().draw_rect((10,10,90,90))
            d.save(src/"扫描.pdf")
            d.save(src/"加密.pdf",encryption=pdf.PDF_ENCRYPT_AES_256,owner_pw="testing",user_pw="sample")
        (src/"损坏.epub").write_bytes(b"not an archive")
        result = subprocess.run(cmd,capture_output=True,text=True)
        print(result.stdout)
        assert result.returncode == 1 and all(k in result.stdout for k in ["扫描件","已加密","损坏"])
        assert len(list(dest.iterdir())) == 8 and all(f.read_bytes() == data for f,data in original.items())
        smart_layout(app,tmp)
        print("PASS")

if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
