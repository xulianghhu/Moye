"""Independent PDF regression checks. Requires PyMuPDF, only for development."""
import sys
import subprocess
import xml.etree.ElementTree as ET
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
            <item id="a" href="text/a.xhtml"/></manifest><spine><itemref idref="nav"/><itemref idref="a"/><itemref idref="b"/></spine></package>''')
        f.writestr("OPS/toc.xhtml",'''<html xmlns:epub="http://www.idpf.org/2007/ops"><body><h1>目錄</h1><nav epub:type="toc"><ol>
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
                           ("zhuque","InkVermilion"), ("serif","InkSerifTC"),
                           ("sung","InkHarborSerif"), ("iansui","InkHerb"),
                           ("huninn","InkPearl"), ("hei","InkHarborSans")]:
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

def numbered_works(command, tmp):
    src = Path(tmp)/"詩集.epub"
    out = Path(tmp)/"volumes"
    out.mkdir()
    with ZipFile(src, "w") as f:
        f.writestr("mimetype", "application/epub+zip")
        f.writestr("META-INF/container.xml", '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>')
        f.writestr("book.opf", '''<package><metadata><title>詩集</title></metadata><manifest>
            <item id="front" href="titlepage.xhtml"/><item id="a" href="a.xhtml"/>
            <item id="nav" href="nav.xhtml" properties="nav"/></manifest>
            <spine><itemref idref="front"/><itemref idref="a"/></spine></package>''')
        f.writestr("titlepage.xhtml", "<html><body><h1>詩集</h1><h2>林小山編纂</h2></body></html>")
        f.writestr("nav.xhtml", '<html><body><nav><ol><li><a href="a.xhtml">卷二</a></li></ol></nav></body></html>')
        f.writestr("a.xhtml", "<html><body><p>序文。</p><p>第二卷</p>"
                   "<h1>卷2_1【山中】</h1><p>晴雲入遠山。</p><p>卷2-2 【溪畔】</p><p>溪上晚舟明。</p>"
                   "<p>卷三</p><p>卷3_1【長歌】</p>" + "<p>萬里風雲。</p>" * 750 + "</body></html>")
    subprocess.run(command + [str(out), str(src)], check=True)
    with pdf.open(next(out.glob("*.pdf"))) as d:
        assert len(d) > 64
        assert d.get_toc()[2:] == [[1,"詩集",3],[1,"第二卷",4],[2,"卷2_1【山中】",4],
                                    [2,"卷2-2 【溪畔】",4],[1,"卷三",5],[2,"卷3_1【長歌】",5]], d.get_toc()
        assert [a["page"] for a in d[1].get_links()[:-2]] == [2,3,3,3,4,4]
        text = lambda page: "".join(page.get_text(clip=pdf.Rect(72,45,531,728)).split())
        assert text(d[2]) == "詩集林小山編纂序文。"
        assert text(d[3]) == "第二卷卷2_1【山中】晴雲入遠山。卷2-2【溪畔】溪上晚舟明。"
        assert "".join(text(d[i]) for i in range(4,len(d))) == "卷三卷3_1【長歌】" + "萬里風雲。" * 750

def running_verse(command, tmp):
    src = Path(tmp)/"山行.txt"
    out = Path(tmp)/"running"
    out.mkdir()
    first = "風起山雲動，石間泉水清。"
    last = "日斜林下靜，溪上晚舟明。"
    src.write_text(f"第二卷\n卷2_1【山行】\n林小山\n{first}\n{last}\n卷2_2【長歌】\n" + (first+"\n")*180, encoding="utf8")
    subprocess.run(command + [str(out), str(src)], check=True)
    with pdf.open(next(out.glob("*.pdf"))) as d:
        assert d.get_toc()[2:] == [[1,"第二卷",3],[2,"卷2_1【山行】",3],[2,"卷2_2【長歌】",3]]
        p = d[2]
        a, b, c = [p.search_for(t)[0] for t in ("林小山", "風起山雲動", "日斜林下靜")]
        assert a.x0 > b.x0 and abs(b.x0-c.x0)<1 and c.y0 > b.y1
        body = "".join("".join(d[i].get_text(clip=pdf.Rect(72,45,531,728)).split()) for i in range(2,len(d)))
        assert body == "第二卷卷2_1【山行】林小山"+first+last+"卷2_2【長歌】"+first*180

def volume_opening(command, tmp):
    out = Path(tmp)/"opening"
    out.mkdir()
    line = "風起山雲動，石間泉水清。"
    for fill, length, name, expected in [(7,10,"溪畔",3),(8,10,"溪畔",4),
                                         (7,4,"溪畔",4),(7,10,"溪畔"*20,4)]:
        src = Path(tmp)/f"山中{fill}-{length}-{len(name)}.txt"
        prefix = "第二卷\n卷2_1【山中】\n林小山\n" + "晴雲入遠山。\n"*fill
        second = f"卷2_2【{name}】\n石山\n" + (line+"\n")*length
        src.write_text(prefix+second+"第三卷\n",encoding="utf8")
        subprocess.run(command+[str(out),str(src)],check=True)
        with pdf.open(next(out.glob(src.stem+"*.pdf"))) as d:
            assert [e[2] for e in d.get_toc()[2:]] == [3,3,expected,5]
            assert d[1].get_links()[2]["page"] == expected-1
            pages = ["".join(d[i].get_text(clip=pdf.Rect(72,45,531,728)).split()) for i in (2,3)]
            assert "".join(pages) == "".join((prefix+second).split())
            assert f"卷2_2【{name}】石山"+line*(length if expected==4 else 1) in pages[expected-3]

def vermilion(command, tmp):
    src = Path(tmp)/"夜讀.txt"
    verse = "“松間山月明，石上清泉響。”客曰：“善哉！”"
    prose = "山、川[1]，皆美。【異文，或作水。】客曰：“見‘山水’二字，當憶此夕。”"
    src.write_text(f"# 詩\n## 夜讀\n{verse}\n# 文\n## 小記\n{prose}\n[1]水也。\n",encoding="utf8")
    for red in (False,True):
        out = Path(tmp)/("red" if red else "original")
        out.mkdir()
        subprocess.run(command+["--font=ming"]+["--vermilion"]*red+[str(out),str(src)],check=True)
        with pdf.open(next(out.glob("*.pdf"))) as d:
            spans = [s for p in list(d)[2:] for s in p.get_texttrace()]
            text = "".join(chr(c[0]) for s in spans for c in s["chars"] if c[2][0] > 72)
            assert verse in text and prose in text,text
            marks = [s for s in spans if "InkWood" in s["font"] and s["type"] == 0]
            assert "".join(chr(c[0]) for s in marks for c in s["chars"]) == (
                "".join(c for c in text.replace("【異文，或作水。】","") if c in "，。、：；！？") if red else "")
            assert all(s["color"][0] > 2*s["color"][2] for s in marks)
            links = [(i,a["page"]) for i,p in enumerate(d) if i>=2 for a in p.get_links()[:-2]]
            assert len(links)==2 and links[0]==links[1][::-1]
            assert [a["page"]+1 for a in d[1].get_links()[:-2]] == [e[2] for e in d.get_toc()[2:] if e[0]<=2]
            if red:
                hidden = "".join(chr(c[0]) for s in spans if s["type"] == 3 for c in s["chars"])
                assert "“”“”" in hidden and "“‘’”" in hidden

def woodcut(command, tmp):
    src = Path(tmp)/"刻本試集.txt"
    out = Path(tmp)/"wood"
    out.mkdir()
    line = "客曰：「《山中》有何樂？」見山、川；善哉！……歸——家。【一作鄉，舊鈔本。】"
    src.write_text("第五卷\n卷5_52【山中】\n林小山\n"+line+"\n卷５＿５３ 【夜讀】林小山\n"
                   "原文12_34【不改】。\n卷九百\n卷900_18【江上，\n望月】\n清風明月。\n"
                   "# 雜篇\n卷1_1【照錄】\n山雨。\n",encoding="utf8")
    subprocess.run(command+["--font=ming","--wood",str(out),str(src)],check=True)
    with pdf.open(next(out.glob("*.pdf"))) as doc:
        toc = doc.get_toc()[2:]
        assert [e[1] for e in toc] == ["第五卷","卷五·五十二　山中","卷五·五十三　夜讀　林小山",
                                       "卷九百","卷九百·十八　江上，望月","雜篇","卷1_1【照錄】"],toc
        assert [a["page"]+1 for a in doc[1].get_links()[:-2]] == [e[2] for e in toc]
        page = doc[toc[1][2]-1]
        assert page.search_for("卷5_52")
        spans = page.get_texttrace()
        def text(visible):
            return "".join(chr(c[0]) for t in spans if not visible or t["type"]!=3
                           for c in t["chars"] if c[2][0] > 72)
        assert "卷5_52【山中】林小山"+line in text(False),text(False)
        assert "卷5_52" not in text(True) and "山中林小山" in text(True)
        assert "原文12_34【不改】" in text(False) and "原文12_34不改" in text(True)
        assert any("InkWood" in t["font"] for t in spans)
        assert page.search_for("林小山")[0].y0 > page.search_for("山中")[0].y0

    src = Path(tmp)/"引號.txt"
    line = "客問曰：「子知『魚之樂』乎？」見桃、李，讀《莊子》【‘一’作“二”。】。"
    latin = """甲"乙"丙'丁'。He's與John’s。"""
    long = "「" + "山水"*30 + "」，又曰：『雲』。"
    notes = "舟繫柳下（此即舊時渡口）。橋西有亭(舊名聽雨，今題望雲)臨水而立。"
    src.write_text("# 引號（選）\n"+line+"\n"+latin+"\n"+long+"\n"+notes+"\n",encoding="utf8")
    subprocess.run(command+["--vermilion",str(out),str(src)],check=True)
    with pdf.open(next(out.glob("引號*.pdf"))) as doc:
        page = doc[2]
        spans = page.get_texttrace()
        assert line+latin+long+notes in text(False),text(False)
        assert "引號（選）客問曰：子知魚之樂乎？見桃、李，讀莊子一作二。甲乙丙丁。He's與John’s。" in text(True)
        assert "柳下此即舊時渡口。橋西有亭舊名聽雨今題望雲臨水而立。" in text(True)
        assert page.search_for("（此即舊") and page.search_for("望雲)")
        assert page.search_for("『魚之樂』") and page.search_for("《莊子》")
        assert not any(c in text(True) for c in "「」『』“”‘\"")
        assert all(t["type"] == 3 or t["chars"][0][2][1] > 70 or
                   chr(t["chars"][0][0]) not in "、，。！？" for t in spans)

def gloss_stops(command, tmp):
    title = "溪亭校記【舊題，別本作「水亭」。】"
    line = "溪畔有亭【《水經》云:「亭在橋西,柳、竹相映;舟來乎?可泊也!」】，夕照滿江。"
    other = "雨〔一作雲﹐又作霧﹔皆通｡〕。山（《溪山、晚記》）。"
    src = Path(tmp)/"溪亭校記.txt"
    src.write_text(f"# {title}\n{line}\n{other}\n",encoding="utf8")
    for red in (False,True):
        out = Path(tmp)/f"gloss-{red}"
        out.mkdir()
        subprocess.run(command+["--vermilion"]*red+[str(out),str(src)],check=True)
        with pdf.open(next(out.glob("*.pdf"))) as doc:
            assert doc.get_toc()[2][1] == title
            for i in (1,2):
                page = doc[i]
                chars = [(chr(c[0]),s) for s in page.get_texttrace() for c in s["chars"] if c[2][0] > 72]
                text = "".join(c for c,s in chars)
                assert title in text and (i == 1 or line+other in text),text
                if not red:
                    assert not any("InkWood" in s["font"] for c,s in chars)
                    continue
                offset = text.index(title)
                for j in (4,len(title)-1):
                    s = chars[offset+j][1]
                    assert s["type"] == 3 and s["size"] < 18
                assert all(c not in "【】" or s["type"] == 3 for c,s in chars)
                assert abs(chars[offset+4][1]["chars"][0][2][1]-chars[offset+5][1]["chars"][0][2][1]) < .01
                if i == 1:
                    continue
                small = [(c,s) for c,s in chars if abs(s["size"]-14) < .01]
                assert "".join(c for c,s in small if s["type"] == 0) == "水經云亭在橋西柳竹相映舟來乎可泊也一作雲又作霧皆通溪山晚記"
                assert "".join(c for c,s in small if s["type"] == 3) == "【《》:「,、;?!」】〔﹐﹔｡〕（《、》）"
                waves = [p for p in page.get_drawings() if p["items"][0][0] == "c" and p["rect"].x0 > 72]
                assert len(waves) == 3 and all(abs(p["rect"].height - 28.98) < .1 for p in waves)
                assert any(c == "，" and s["size"] > 25 and "InkWood" in s["font"] for c,s in chars)
                assert page.search_for("亭在橋西") and page.search_for("溪亭校記")

def folded(command, tmp):
    src = Path(tmp)/"折頁.txt"
    src.write_text("".join(f"第{i}卷\n山風明月，溪上輕舟。\n" for i in range(1, 81)),encoding="utf8")
    for cover, red in ((True,True),(True,False),(False,False)):
        out = Path(tmp)/f"fold-{cover}-{red}"
        out.mkdir()
        flags = ["--half-rail"] + ["--vermilion"]*red + ["--no-cover"]*(not cover)
        subprocess.run(command+flags+[str(out),str(src)],check=True)
        with pdf.open(next(out.glob("*.pdf"))) as doc:
            base = int(cover)
            entries = doc.get_toc()[base+1:]
            start = entries[0][2]-1
            assert len(entries)==80 and start-base==8
            assert [t[2]-1 for t in entries] == list(range(start,len(doc)))
            assert [a["page"] for i in range(base,start) for a in doc[i].get_links()[:-2]] == list(range(start,len(doc)))
            for i in range(base,len(doc)):
                page = doc[i]
                verso = (i-base)%2
                rail = [(c[0],c[2][1]) for t in page.get_texttrace() for c in t["chars"] if c[2][0] == 550*verso]
                assert rail
                if verso:
                    assert rail == recto
                else:
                    recto = rail
                links = page.get_links()
                assert links[-2]["page"] == base
                assert links[-1]["from"].x0 == (527.25 if verso else 0)
                if i >= start:
                    assert page.search_for("山風明月")
                    assert any("InkWood" in t["font"] for t in page.get_texttrace()) == red
                    assert links[-1]["page"] == base+(i-start+1)//11
                if i in (start,start+1):
                    x = 549 if verso else 0
                    patch = page.get_pixmap(clip=pdf.Rect(x,0,x+1,778))
                    assert max(patch.pixel(0,160)) < 90 and min(patch.pixel(0,260)) > 245

def rights_and_gloss(command, tmp):
    src = Path(tmp)/"溪亭.txt"
    source = ("# 版权页\n版权所有，侵权必究。\n\f# 目录\n春溪\n晓行\n小桥\n松径\n"
              "# 春溪\n亭【舊名聽雨】，橋（舊名，望雲）。水（此即舊渡口）清。\n"
              "舟（船）泊溪（江南），池【一作潭】深。\n"
              "# 晓行\n溪山如畫。\n# 小桥\n石橋在西。\n# 松径\n這段正文提到版权，不应删除。\n")
    src.write_text(source, encoding="utf8")
    for cover in (True, False):
        for half in (True, False):
            out = Path(tmp)/f"rights-{cover}-{half}"
            out.mkdir()
            flags = ["--omit-copyright"] + ["--no-cover"]*(not cover) + ["--half-rail"]*half + ["--vermilion"]*cover
            subprocess.run(command+flags+[str(out), str(src)], check=True)
            with pdf.open(next(out.glob("*.pdf"))) as doc:
                index = int(cover)
                toc = doc.get_toc()[index+1:]
                assert [r[1] for r in toc] == ["春溪","晓行","小桥","松径"], toc
                assert [r[2] for r in toc] == [l["page"]+1 for l in doc[index].get_links()[:-2]]
                page = doc[index+1]
                text = "".join("".join(p.get_text().split()) for p in doc)
                assert "版权所有" not in text and "正文提到版权" in text
                characters = [(chr(c[0]), c[2][0]) for t in page.get_texttrace() if t["type"] != 3 for c in t["chars"]]
                coord = lambda s: next(x for char,x in characters if char == s)
                assert abs(coord("舊")-coord("雨")) > 10 and abs(coord("聽")-coord("雨")) < 1
                assert abs(coord("舟")-coord("船")) < 1
                assert abs(coord("江")-coord("南")) > 10 and abs(coord("作")-coord("潭")) > 10
                assert abs(coord("此")-coord("口")) > 10
                assert ("（" in [c for c,_ in characters]) != cover
    assert src.read_text(encoding="utf8") == source

def epub_front_matter(command, tmp):
    source = Path(tmp)/"山水集.epub"
    cip = ("<p>图书在版编目（CIP）数据</p><p>山水集/林小山著.—北京：示例出版社，2020</p>"
           "<p>（山水丛书）</p><p>ISBN 978-7-1234-5678-9</p><p>Ⅰ.①山… Ⅱ.①林… Ⅲ.①游记</p>"
           "<p>中国版本图书馆CIP数据核字（2020）第123456号</p>"
           "<p><b>责任编辑</b>　甲</p><p>出版发行　示例出版社</p><p>定　价　25元</p>"
           "<p>如有印装质量问题，请与本社调换。电话：010-12345678</p>")
    pages = {
        "a": ("版权页", cip),
        "b": ("目录", '<ul><li id="start"><a href="c.html#pref">前言</a>'
              '<ul><li><a href="d.html#river">江上<span>一篇</span></a></li></ul></li></ul>'),
        "c": ("未知", '<h1 id="pref">前言</h1><p>山中访友，舟过小桥。</p>'),
        "d": ("未知", '<h2 id="river">江上</h2><p>春水初生[1]。</p><p>[1]旧作秋水。</p>'),
        "e": ("版权页", cip + '<p>本章考察古代出版制度。</p>'),
        "f": ("目录", '<p>此为<a href="c.html">原序</a></p><p>另见<a href="d.html">正文</a></p>'),
    }
    with ZipFile(source, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", '<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>')
        manifest = "".join(f'<item id="{k}" href="{k}.html"/>' for k in pages)
        spine = "".join(f'<itemref idref="{k}"/>' for k in pages)
        z.writestr("OPS/book.opf", '<package><metadata><title>山水集</title></metadata><manifest>'
                   f'{manifest}<item id="n" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>'
                   f'<spine>{spine}</spine><guide><reference type="toc" href="b.html#start"/></guide></package>')
        z.writestr("OPS/toc.ncx", '<ncx><navMap>' + "".join(
            f'<navPoint><navLabel><text>{title}</text></navLabel><content src="{key}.html"/></navPoint>'
            for key,title in zip("abcd",["版权页","目录","前言","江上"])) + '</navMap></ncx>')
        for key,(title,body) in pages.items():
            z.writestr(f"OPS/{key}.html",f"<html><head><title>{title}</title></head><body>{body}</body></html>")
    for omit in (False,True):
        out = Path(tmp)/f"cip-{omit}"
        out.mkdir()
        subprocess.run(command + ["--omit-copyright"]*omit + [str(out),str(source)], check=True)
        with pdf.open(next(out.glob("*.pdf"))) as doc:
            toc = [entry for entry in doc.get_toc()[2:] if entry[1] != "注釋"]
            assert [entry[1] for entry in toc] == ["图书在版编目（CIP）数据"]*(not omit)+["前言","江上"], toc
            assert [entry[2] for entry in toc] == [link["page"]+1 for link in doc[1].get_links()[:-2]]
            body = "".join("".join(p.get_text().split()) for p in list(doc)[2:])
            assert body.count("ISBN") == 2-int(omit) and "江上一篇" not in body
            assert all(s in body for s in ("山中访友","旧作秋水","本章考察古代出版制度","此为原序","另见正文"))

def mixed_epub(command, tmp):
    src = Path(tmp)/"江村志.epub"
    rights = ("<h1>版权信息</h1><p>River Village by Lee</p><p>Copyright © 2009 by Lee</p>"
              "<p>著作权合同登记号：图字01-2020-123号</p><p>书　名　江村志</p><p>译　者　李某</p>"
              "<p>ISBN 978-7-1234-5678-9</p><p>意见反馈微信：river</p>")
    pages = [rights, '<h1>目录</h1><p>CONTENTS</p><p><a href="#pre">序</a></p><p><a href="#main">目录学</a></p>'
             '<h1 id="pre">序</h1><p>岁时有记。</p><h1 id="main">目录学</h1>'
             '<p>甲<span class="sup">[1]</span>。</p><p>[1] 溪畔。</p>'
             '<p>乙<span class="sup">[1]</span>。</p><p>[1] 桥边。</p>'
             '<p>丙<sup>①</sup>。</p><p>①集解。</p><p class="note">校记。</p><p>舟过山前。</p>',
             rights+"<p>本节专论旧籍出版。</p>"]
    with ZipFile(src, "w") as z:
        z.writestr("META-INF/container.xml", '<container><rootfile full-path="book.opf"/></container>')
        manifest = "".join(f'<item id="x{i}" href="x{i}.html"/>' for i in range(len(pages)))
        spine = "".join(f'<itemref idref="x{i}"/>' for i in range(len(pages)))
        z.writestr("book.opf", f"<package><manifest>{manifest}</manifest><spine>{spine}</spine></package>")
        for i, body in enumerate(pages):
            z.writestr(f"x{i}.html", f"<html><body>{body}</body></html>")
    for omit in (False, True):
        out = Path(tmp)/f"mixed-{omit}"
        out.mkdir()
        subprocess.run(command + ["--vermilion"] + ["--omit-copyright"]*omit + [str(out),str(src)], check=True)
        with pdf.open(next(out.glob("*.pdf"))) as doc:
            text = "".join("".join(p.get_text().split()) for p in list(doc)[2:])
            assert text.count("ISBN") == 2-int(omit) and "CONTENTS" not in text
            assert all(s in text for s in ("目录学","岁时有记","本节专论旧籍出版"))
            sizes = {chr(c[0]): round(t["size"], 1) for p in list(doc)[2:] for t in p.get_texttrace() for c in t["chars"]}
            assert all(sizes[c] == 22 for c in "溪桥集校") and all(sizes[c] == 29.5 for c in "甲乙丙舟"), sizes

def fixed_epub(command, tmp):
    src = Path(tmp)/"春山 & 秋水.txt"
    src.write_text("作者：林小山\n# 詩\n## 山行[1]【有序】\n風起山雲動，石間泉水清。\n[1]山路。\n"
                   "# 雜記\n" + "溪水【一作春水】初平，晚雲歸岫。\n"*28)
    out = Path(tmp)/"fixed"
    out.mkdir()
    for flags in ([],["--epub"],["--epub"]):
        subprocess.run(command+flags+["--vermilion",str(out),str(src)],check=True)
    path = next(out.glob("*.pdf"))
    assert sorted(p.suffix for p in out.iterdir()) == [".epub",".epub",".pdf"]
    with ZipFile(path.with_suffix(".epub")) as z, pdf.open(path) as doc:
        first = z.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == 0 and not first.extra
        assert z.read(first) == b"application/epub+zip" and z.testzip() is None
        opf = ET.fromstring(z.read("book.opf"))
        assert opf.find(".//{*}title").text == src.stem
        spine = opf.find("{*}spine")
        assert spine.get("page-progression-direction") == "rtl" and len(spine) == len(doc)
        nav = ET.fromstring(z.read("nav.xhtml"))
        assert [(a.text,a.get("href")) for a in nav.iterfind(".//{*}a")] == [
            (label,f"p{page}.xhtml") for _,label,page in doc.get_toc()]
        for i,page in enumerate(doc,1):
            html = ET.fromstring(z.read(f"p{i}.xhtml"))
            assert html.find(".//{*}meta").get("content") == "width=1100, height=1556"
            links = list(html.iterfind(".//{*}a"))
            assert len(links) == len(page.get_links())
            for a,link in zip(links,page.get_links()):
                assert a.get("{http://www.w3.org/1999/xlink}href") == f'p{link["page"]+1}.xhtml'
                rect = a.find("{*}rect")
                x,y,w,h = [int(rect.get(k)) for k in ("x","y","width","height")]
                assert all(abs(v-2*c) < 1.01 for v,c in zip((x,y,x+w,y+h),link["from"]))
            png = pdf.Pixmap(z.read(f"p{i}.png"))
            assert (png.width,png.height) == (1100,1556)
            assert png.pixel(5,5) != (255,255,255) if i == 1 else png.pixel(44,200)[0] < 128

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
                assert all(abs(a-b) <= 1 for a,b in zip(rgb,(19,65,60))),rgb
                assert all(abs(a-b) <= 1 for a,b in zip(d[0].get_pixmap().pixel(60,62),(246,241,220)))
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
        numbered_works(cmd[:2],tmp)
        running_verse(cmd[:2],tmp)
        volume_opening(cmd[:2],tmp)
        vermilion(cmd[:2],tmp)
        woodcut(cmd[:2],tmp)
        gloss_stops(cmd[:2],tmp)
        folded(cmd[:2],tmp)
        rights_and_gloss(cmd[:2],tmp)
        epub_front_matter(cmd[:2],tmp)
        mixed_epub(cmd[:2],tmp)
        fixed_epub(cmd[:2],tmp)
        print("PASS")

if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
