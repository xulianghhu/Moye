"""Package a completed edition as page images and internal XHTML links."""

from ctypes import byref, c_int
from datetime import datetime, timezone
from html import escape
from math import ceil, floor
from uuid import uuid4
from zipfile import LargeZipFile, ZipFile

import pypdfium2.raw as raw
from lxml import etree


def destination(doc, dest):
    index = raw.FPDFDest_GetDestPageIndex(doc, dest) if dest else -1
    if not 0 <= index < len(doc):
        raise ValueError("成书的内部跳转目标无效，无法生成固定版 EPUB。")
    return index + 1


def navigation(doc, check):
    root = etree.Element("ol")
    stack = [root]
    for item in doc.get_toc(max_depth=32):
        check()
        level = item.level
        del stack[level + 1:]
        if level == len(stack):
            stack.append(etree.SubElement(stack[-1][-1], "ol"))
        n = destination(doc, item.get_dest())
        entry = etree.SubElement(stack[-1], "li")
        etree.SubElement(entry, "a", href=f"p{n}.xhtml").text = item.get_title()
    if not len(root):
        raise ValueError("成书缺少有效的导航，无法生成固定版 EPUB。")
    return etree.tostring(root, encoding="unicode")


def page_links(doc, page):
    pos, link, box = c_int(), raw.FPDF_LINK(), raw.FS_RECTF()
    while raw.FPDFLink_Enumerate(page, byref(pos), byref(link)):
        dest = raw.FPDFLink_GetDest(doc, link)
        if not dest:
            action = raw.FPDFLink_GetAction(link)
            if not action or raw.FPDFAction_GetType(action) != raw.PDFACTION_GOTO:
                continue
            dest = raw.FPDFAction_GetDest(doc, action)
        number = destination(doc, dest)
        if not raw.FPDFLink_GetAnnotRect(link, byref(box)):
            raise ValueError("成书的链接位置无效。")
        left, right = max(0, floor(2*box.left)), min(1100, ceil(2*box.right))
        top, bottom = max(0, 1556-ceil(2*box.top)), min(1556, 1556-floor(2*box.bottom))
        if left < right and top < bottom:
            yield (f'<a xlink:href="p{number}.xhtml"><title>前往第 {number} 页</title>'
                   f'<rect x="{left}" y="{top}" width="{right-left}" height="{bottom-top}" fill-opacity="0"/></a>')


def write_book(doc, archive, cover, check, progress):
    meta = doc.get_metadata_dict()
    title = escape(meta["Title"])
    author = escape(meta["Author"])
    creator = f"<dc:creator>{author}</dc:creator>" if author else ""
    archive.writestr("mimetype", "application/epub+zip")
    archive.writestr("META-INF/container.xml", """<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
    archive.writestr("nav.xhtml", f"""<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh">
<head><title>目錄</title></head><body><nav epub:type="toc"><h1>目錄</h1>{navigation(doc, check)}</nav></body></html>""")
    manifest, spine = [], []
    for i in range(len(doc)):
        check()
        n = i + 1
        if i % max(1, len(doc)//200) == 0:
            progress(0.5 + 0.49*i/len(doc), f"生成 EPUB {n} / {len(doc)} 页")
        page = doc[i]
        try:
            if page.get_bbox() != (0, 0, 550, 778) or page.get_rotation():
                raise ValueError(f"第 {n} 页不符合墨叶固定版尺寸。")
            links = "".join(page_links(doc, page))
            bitmap = page.render(scale=2)
            try:
                with archive.open(f"p{n}.png", "w") as stream:
                    bitmap.to_pil().save(stream, "PNG")
            finally:
                bitmap.close()
        finally:
            page.close()
        archive.writestr(f"p{n}.xhtml", f"""<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh"><head><title>第 {n} 页</title>
<meta name="viewport" content="width=1100, height=1556"/>
<style>html,body{{margin:0;padding:0;width:100%;height:100%}}svg{{display:block;width:100%;height:100%}}</style>
</head><body><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1100 1556" width="100%" height="100%">
<title>第 {n} 页</title><image xlink:href="p{n}.png" width="1100" height="1556"/>{links}</svg></body></html>""")
        prop = ' properties="cover-image"' if cover and i == 0 else ""
        manifest.append(f'<item id="im{n}" href="p{n}.png" media-type="image/png"{prop}/>')
        manifest.append(f'<item id="p{n}" href="p{n}.xhtml" media-type="application/xhtml+xml" properties="svg"/>')
        spine.append(f'<itemref idref="p{n}"/>')
    modified = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    archive.writestr("book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="uid">urn:uuid:{uuid4()}</dc:identifier><dc:language>zh</dc:language>
<dc:title>{title}</dc:title>{creator}<meta property="dcterms:modified">{modified}</meta>
<meta property="rendition:layout">pre-paginated</meta><meta property="rendition:spread">none</meta>
</metadata><manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
{''.join(manifest)}</manifest><spine page-progression-direction="rtl">{''.join(spine)}</spine></package>""")


def fixed_epub(doc, path, cover, check, progress):
    try:
        with ZipFile(path, "x", allowZip64=False) as archive:
            write_book(doc, archive, cover, check, progress)
    except LargeZipFile as exc:
        raise ValueError("固定版 EPUB 超过普通 ZIP 容量，请分册导出。") from exc
