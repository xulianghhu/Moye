use crate::drawing::{name_line, wave, Frame};
use crate::fonts::Fonts;
use crate::{
    title, BookLink, BookPart, Bookmark, ExportControl, ExportError, ExportStage, ImageBook,
    Output, Publication, Result, Sheet,
};
use chrono::{DateTime, SecondsFormat, Utc};
use flate2::{Crc, CrcWriter};
use moye_layout::LayoutSession;
use moye_model::BlockKind;
use quick_xml::escape::escape;
use skrifa::outline::pen::SvgPen;
use std::borrow::Cow;
use std::fs::File;
use std::io::{self, BufWriter, Seek, Write};
use std::time::SystemTime;
use zip::{write::SimpleFileOptions, CompressionMethod, ZipWriter};

const CONTAINER: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;

pub(super) fn xml(s: &str) -> Result<Cow<'_, str>> {
    if s.chars().any(|c| matches!(c, '\0'..='\u{8}' | '\u{b}' | '\u{c}' | '\u{e}'..='\u{1f}' | '\u{fffe}' | '\u{ffff}')) {
        return Err(ExportError::Invalid("原文含有 XML 不允许的字符"));
    }
    Ok(escape(s))
}

fn ornaments(out: &mut impl Write, frame: &Frame) -> Result<()> {
    write!(out, r##"<g stroke="#262626">"##)?;
    for &((x, y), (u, v), width) in &frame.rules {
        write!(
            out,
            r#"<path d="M{x} {y} L{u} {v}" stroke-width="{width}"/>"#
        )?;
    }
    write!(out, "</g>")?;
    for fish in &frame.fish {
        write!(out, r##"<polygon fill="#262626" points=""##)?;
        for (x, y) in fish {
            write!(out, "{x},{y} ")?;
        }
        write!(out, "\"/>")?;
    }
    Ok(())
}

fn end_link(out: &mut impl Write, x: f32, y: f32, width: f32, height: f32) -> Result<()> {
    write!(
        out,
        r#"<rect x="{x}" y="{y}" width="{width}" height="{height}" fill-opacity="0" pointer-events="all"/></a>"#
    )?;
    Ok(())
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Svg {
    Spine,
    Inline,
}

pub(super) fn page_link(out: &mut impl Write, area: &BookLink, mode: Svg) -> Result<()> {
    let n = area.index + 1;
    let href = match mode {
        Svg::Spine => format!("p{n}.xhtml"),
        Svg::Inline => format!("#p{n}"),
    };
    write!(out, r#"<a xlink:href="{href}"><title>第 {n} 页</title>"#)?;
    end_link(out, area.x, area.y, area.width, area.height)
}

pub(super) fn svg_page(
    sheet: &Sheet,
    session: &mut LayoutSession,
    body_start: usize,
    fonts: &mut Fonts,
    control: &ExportControl,
    mode: Svg,
) -> Result<Vec<u8>> {
    let doc = session.document();
    let page = &sheet.page;
    let mut out = Vec::with_capacity(2500 + page.glyphs.len() * 84);
    let (n, w, h) = (sheet.index + 1, page.width, page.height);
    // Two consecutive pages in a spread can contain the same block.
    let prefix = match mode {
        Svg::Inline => format!("p{n}-"),
        Svg::Spine => {
            write!(
                out,
                r#"<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh" lang="zh">
<head><title>第 {n} 页</title><meta name="viewport" content="width={w}, height={h}"/>
<link rel="stylesheet" type="text/css" href="book.css"/></head>
<body>"#
            )?;
            String::new()
        }
    };
    let marker = match sheet.part {
        BookPart::Cover => r#" class="moye-cover""#,
        BookPart::Contents => r#" class="moye-contents""#,
        BookPart::Body if session.s2t_applied() => r#" class="moye-s2t""#,
        BookPart::Body => "",
    };
    let ink = sheet.cover.as_ref().map_or(0x262421, |c| c.ink);
    // Inherit the primary family to avoid repeating a font attribute on
    // millions of Han characters. Fallbacks remain explicit per grapheme.
    let family = fonts.family(sheet.part);
    let paper = if mode == Svg::Inline && !sheet.paper.is_none() {
        r#" data-paper="true""#
    } else {
        ""
    };
    write!(
        out,
        r##"<svg{marker}{paper} xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100%" height="100%" viewBox="0 0 {w} {h}" font-family="{family}" fill="#{ink:06x}">
<title>第 {n} 页</title>"##
    )?;
    if mode == Svg::Spine && !sheet.paper.is_none() {
        write!(
            out,
            r#"<g class="moye-decoration" aria-hidden="true" pointer-events="none"><image width="{w}" height="{h}" xlink:href="paper.jpg"/></g>"#
        )?;
    }
    if let Some(cover) = &sheet.cover {
        if cover.texture.is_some() {
            if mode == Svg::Spine {
                write!(
                    out,
                    r#"<image width="{w}" height="{h}" preserveAspectRatio="none" xlink:href="cloth.jpg"/>"#
                )?;
            }
        } else {
            write!(
                out,
                r##"<rect width="{w}" height="{h}" fill="#{:06x}"/>"##,
                cover.rgb
            )?;
        }
        write!(
            out,
            r##"<rect x="{}" y="{}" width="{}" height="{}" fill="#{:06x}" stroke="#{ink:06x}" stroke-width="{}"/>"##,
            cover.x, cover.y, cover.width, cover.height, cover.paper, cover.stroke_width
        )?;
    }
    if let Some(frame) = &sheet.frame {
        ornaments(&mut out, frame)?;
    }
    for p in &page.plates {
        let id = &p.plate.asset;
        let resource = match mode {
            Svg::Spine => format!(r#"xlink:href="plate-{id}.jpg""#),
            Svg::Inline => format!(r#"data-plate="{id}""#),
        };
        write!(
            out,
            r#"<g class="moye-decoration"><image x="{}" y="{}" width="{}" height="{}" {resource}/></g>"#,
            p.x, p.y, p.width, p.height
        )?;
    }
    let mut landmarks = sheet.landmarks.iter().copied().peekable();
    let mut block = None;
    let mut block_size = 0.0;
    for (i, g) in page.glyphs.iter().chain(&sheet.decorations).enumerate() {
        if i == page.glyphs.len() {
            if block.is_some() {
                write!(out, "</g>")?;
            }
            write!(out, r#"<g class="moye-decoration">"#)?;
            block_size = 0.0;
        } else if i < page.glyphs.len()
            && sheet.part == BookPart::Body
            && block != Some(g.source.block)
        {
            if block.is_some() {
                write!(out, "</g>")?;
            }
            let index = g.source.block;
            block = Some(index);
            block_size = g.font_size;
            // A block can span several page documents. Keep its original
            // identity and kind, not a guess based on font size or TOC depth.
            let source = &doc.blocks[index];
            let class = match source.kind {
                BlockKind::Paragraph | BlockKind::Heading => "",
                BlockKind::Verse => " verse",
                BlockKind::Lyric => " lyric",
                BlockKind::Note => " note",
            };
            write!(
                out,
                r#"<g id="{prefix}b{index}" class="moye-block{class}" font-size="{block_size}""#
            )?;
            if source.kind == BlockKind::Heading {
                write!(out, r#" role="heading" aria-level="{}""#, source.level)?;
            }
            write!(out, ">")?;
        }
        let letter = fonts.letter(g, sheet.part)?;
        let size = g.font_size;
        if letter.placeholder {
            write!(
                out,
                r##"<rect x="{}" y="{}" width="{2}" height="{2}" fill="none" stroke="#{ink:06x}" stroke-width="{3}"/>"##,
                g.x - size * 0.36,
                g.y + size * 0.14,
                size * 0.72,
                size * 0.035
            )?;
        }
        if g.wave && !g.hidden {
            write!(
                out,
                r##"<path fill="none" stroke="#696969" stroke-width="{}" d=""##,
                0.021 * size
            )?;
            for [(x, y), (a, b), (c, d), (e, f)] in wave(g) {
                write!(out, "M{x} {y} C{a} {b} {c} {d} {e} {f}")?;
            }
            write!(out, "\"/>")?;
        }
        if g.name_line && !g.hidden {
            let ((x, y), (u, v)) = name_line(g);
            write!(
                out,
                r##"<path fill="none" stroke="#696969" stroke-width="{}" d="M{x} {y} L{u} {v}"/>"##,
                0.021 * size
            )?;
        }
        let (x, y, angle) = if g.upright {
            let (x, y) = crate::upright_origin(g);
            (x, y, 0)
        } else {
            (g.x, g.y, 90)
        };
        // A reader's fallback font could otherwise display a different IVS
        // or extra marks. Retain the full cluster in the invisible text layer.
        let base_only = !letter.invisible
            && crate::display_form(&g.text).is_some_and(|(_, uncertain)| uncertain);
        if base_only {
            let mut path = SvgPen::with_precision(2);
            fonts.outline(g, sheet.part, &mut path)?;
            let color = if g.vermilion { 0xb83224 } else { ink };
            write!(
                out,
                r##"<path aria-hidden="true" fill="#{color:06x}" transform="translate({x} {y}) rotate({angle}) scale(1 -1)" d="{path}"/>"##
            )?;
        }
        write!(
            out,
            r#"<text transform="translate({x} {y}) rotate({angle})""#
        )?;
        // Keep navigation in spine and document order, including when two
        // entries land at different bytes of the same editable group.
        if landmarks.next_if_eq(&i).is_some() {
            write!(
                out,
                r#" id="{prefix}b{}-{}""#,
                g.source.block, g.source.start
            )?;
        }
        if size != block_size {
            write!(out, r#" font-size="{size}""#)?;
        }
        if letter.font != family {
            write!(out, r#" font-family="{}""#, letter.font)?;
        }
        if g.vermilion {
            write!(out, r##" fill="#b83224""##)?;
        } else if letter.font == "InkWood" {
            write!(out, r##" fill="#696969""##)?;
        }
        if letter.invisible || base_only {
            write!(out, r#" opacity="0""#)?;
        }
        write!(out, ">{}</text>", xml(&g.text)?)?;
    }
    if block.is_some() || !sheet.decorations.is_empty() {
        write!(out, "</g>")?;
    }
    for stamp in &sheet.stamps {
        write!(
            out,
            r##"<g class="moye-decoration moye-stamp" aria-hidden="true" pointer-events="none" fill="#b83224"><rect x="{}" y="{}" width="{}" height="{}" fill="none" stroke="#b83224" stroke-width="{}"/>"##,
            stamp.x, stamp.y, stamp.width, stamp.height, stamp.stroke_width
        )?;
        let mut path = SvgPen::with_precision(2);
        for g in &stamp.glyphs {
            path.clear();
            fonts.ornament(g, &mut path)?;
            write!(
                out,
                r#"<path transform="translate({} {}) rotate(90) scale(1 -1)" d="{path}"/>"#,
                g.x, g.y
            )?;
        }
        write!(out, "</g>")?;
    }
    crate::annotation::svg(&mut out, &sheet.annotations, fonts)?;
    // Anchor the transparent hit boxes, not copies of the source text.
    for note in &sheet.notes {
        let n = body_start + session.locate_with(note.target, || control.check())? + 1;
        let label = if note.definition {
            "返回原文"
        } else {
            "查看注释"
        };
        let target = match mode {
            Svg::Spine => format!("p{n}.xhtml#"),
            Svg::Inline => format!("#p{n}-"),
        };
        write!(
            out,
            r#"<a id="{prefix}n{}-{}" xlink:href="{target}n{}-{}"><title>{label} · 第 {n} 页</title>"#,
            note.source.block, note.source.start, note.target.block, note.target.byte
        )?;
        end_link(&mut out, note.x, note.y, note.width, note.height)?;
    }
    for area in &sheet.links {
        page_link(&mut out, area, mode)?;
    }
    write!(out, "</svg>")?;
    if mode == Svg::Spine {
        write!(out, "</body></html>")?;
    }
    Ok(out)
}

fn links(out: &mut impl Write, entries: &[Bookmark]) -> Result<()> {
    write!(out, "<ol>")?;
    for entry in entries {
        write!(out, r#"<li><a href="p{}.xhtml"#, entry.page + 1)?;
        if let Some(pos) = entry.source {
            write!(out, "#b{}", pos.block)?;
            if pos.byte != 0 {
                write!(out, "-{}", pos.byte)?;
            }
        }
        write!(out, r#"">{}</a>"#, xml(&entry.title)?)?;
        if !entry.children.is_empty() {
            links(out, &entry.children)?;
        }
        write!(out, "</li>")?;
    }
    write!(out, "</ol>")?;
    Ok(())
}

enum Assets<'a> {
    Text {
        fonts: &'a Fonts,
        s2t: Option<Crc>,
        paper: bool,
        cloth: bool,
        plates: &'a std::collections::BTreeSet<&'a str>,
    },
    Images {
        cover: bool,
    },
}

fn package(
    out: &mut impl Write,
    title: &str,
    author: &str,
    assets: Assets<'_>,
    count: usize,
) -> Result<()> {
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(io::Error::other)?;
    let id = u128::from_be_bytes(bytes);
    let modified =
        DateTime::<Utc>::from(SystemTime::now()).to_rfc3339_opts(SecondsFormat::Secs, true);
    let prefix = if matches!(assets, Assets::Text { s2t: Some(_), .. }) {
        r##" prefix="moye: https://github.com/xulianghhu/Moye#""##
    } else {
        ""
    };
    let mut header = CrcWriter::new(out);
    write!(
        header,
        r#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid"{prefix}>
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="uid">moye-{id:032x}</dc:identifier><dc:language>zh</dc:language>
<dc:title>{}</dc:title>"#,
        xml(title)?
    )?;
    if !author.is_empty() {
        write!(header, "<dc:creator>{}</dc:creator>", xml(author)?)?;
    }
    write!(
        header,
        r#"<meta property="dcterms:modified">{modified}</meta>
<meta property="rendition:layout">pre-paginated</meta><meta property="rendition:spread">none</meta>
"#
    )?;
    if let Assets::Text {
        s2t: Some(pages), ..
    } = &assets
    {
        // Bind the spelling to the actual metadata and ordered spine, without
        // retaining rendered pages or writing a second copy of the manuscript.
        let mut check = Crc::new();
        check.combine(header.crc());
        check.combine(pages);
        writeln!(
            header,
            r#"<meta property="moye:conversion">s2t-v1:{:08x}</meta>"#,
            check.sum()
        )?;
    }
    let out = header.into_inner();
    write!(
        out,
        r#"</metadata><manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
<item id="style" href="book.css" media-type="text/css"/>"#
    )?;
    if let Assets::Text {
        fonts,
        paper,
        cloth,
        plates,
        ..
    } = assets
    {
        for id in plates {
            write!(
                out,
                r#"<item id="plate-{id}" href="plate-{id}.jpg" media-type="image/jpeg"/>"#
            )?;
        }
        if paper {
            write!(
                out,
                r#"<item id="paper" href="paper.jpg" media-type="image/jpeg"/>"#
            )?;
        }
        if cloth {
            write!(
                out,
                r#"<item id="cloth" href="cloth.jpg" media-type="image/jpeg"/>"#
            )?;
        }
        for face in fonts.used() {
            write!(
                out,
                r#"<item id="{0}" href="{0}.ttf" media-type="font/ttf"/>"#,
                face.name
            )?;
        }
    }
    for n in 1..=count {
        if let Assets::Images { cover } = assets {
            let property = if cover && n == 1 {
                r#" properties="cover-image""#
            } else {
                ""
            };
            write!(
                out,
                r#"<item id="im{n}" href="p{n}.png" media-type="image/png"{property}/>"#
            )?;
        }
        write!(
            out,
            r#"<item id="p{n}" href="p{n}.xhtml" media-type="application/xhtml+xml" properties="svg"/>"#
        )?;
    }
    write!(
        out,
        r#"</manifest><spine page-progression-direction="rtl">"#
    )?;
    for n in 1..=count {
        write!(out, r#"<itemref idref="p{n}"/>"#)?;
    }
    write!(out, "</spine></package>")?;
    Ok(())
}

fn compressed() -> SimpleFileOptions {
    SimpleFileOptions::default()
        .compression_method(CompressionMethod::Deflated)
        .compression_level(Some(3))
}

fn stored() -> SimpleFileOptions {
    SimpleFileOptions::default().compression_method(CompressionMethod::Stored)
}

fn archive<W: Write + Seek>(out: W) -> Result<ZipWriter<W>> {
    let mut zip = ZipWriter::new(out);
    zip.start_file("mimetype", stored())?;
    zip.write_all(b"application/epub+zip")?;
    zip.start_file("META-INF/container.xml", compressed())?;
    zip.write_all(CONTAINER.as_bytes())?;
    Ok(zip)
}

const STYLE: &[u8] = b"html,body,svg{display:block;margin:0;padding:0;width:100%;height:100%}";

pub(super) fn write(
    publication: &mut Publication<'_>,
    out: &mut Output<'_>,
    fonts: &mut Fonts,
) -> Result<usize> {
    let mut zip = archive(out)?;
    let compressed = compressed();
    let body_start = publication.body_start;
    let control = publication.control;
    let paper = publication.paper().jpeg();
    let cloth = publication.cover_texture();
    let plate_count = publication.session.printed_assets().len();
    let mut s2t = publication.session.s2t_applied().then(Crc::new);
    let count = publication.pages(|sheet, session| {
        // Leave room in the classic ZIP directory for metadata and font files.
        let data = svg_page(sheet, session, body_start, fonts, control, Svg::Spine)?;
        if sheet.index
            + 1
            + 5
            + plate_count
            + usize::from(paper.is_some())
            + usize::from(cloth.is_some())
            + fonts.used().count()
            >= usize::from(u16::MAX)
        {
            return Err(ExportError::TooLarge);
        }
        if let Some(check) = &mut s2t {
            check.update(&data);
        }
        zip.start_file(format!("p{}.xhtml", sheet.index + 1), compressed)?;
        zip.write_all(&data)?;
        Ok(())
    })?;
    let plates = publication.session.printed_assets();
    for id in &plates {
        control.check()?;
        zip.start_file(format!("plate-{id}.jpg"), stored())?;
        zip.write_all(
            publication
                .session
                .plate_asset(id)
                .ok_or(ExportError::Invalid("缺少图版资源"))?,
        )?;
    }
    if let Some(bytes) = paper {
        zip.start_file("paper.jpg", stored())?;
        zip.write_all(bytes)?;
    }
    if let Some(bytes) = cloth {
        zip.start_file("cloth.jpg", stored())?;
        zip.write_all(bytes)?;
    }
    control.stage(ExportStage::Fonts)?;
    zip.start_file("book.css", compressed)?;
    zip.write_all(STYLE)?;
    zip.write_all(b"text{white-space:pre;text-rendering:geometricPrecision}\n")?;
    if publication.session.note_pairs() > 0 {
        zip.write_all(b"a:target rect{stroke:#b83224;stroke-width:1}\n")?;
    }
    if publication.session.chapter_flow() {
        zip.write_all(b"text:target{stroke:#b83224;stroke-width:0.5}\n")?;
    }
    for face in fonts.used() {
        writeln!(
            zip,
            "@font-face{{font-family:'{0}';src:url('{0}.ttf') format('truetype')}}",
            face.name
        )?;
    }
    for face in fonts.used() {
        control.check()?;
        let data = face.subset()?;
        control.check()?;
        zip.start_file(format!("{}.ttf", face.name), compressed)?;
        zip.write_all(&data)?;
    }
    finish(
        zip,
        title(publication.session),
        &publication.session.document().author,
        Assets::Text {
            fonts,
            s2t,
            paper: paper.is_some(),
            cloth: cloth.is_some(),
            plates: &plates,
        },
        &publication.bookmarks,
        count,
        control,
    )
}

fn finish<W: Write + Seek>(
    mut zip: ZipWriter<W>,
    title: &str,
    author: &str,
    assets: Assets<'_>,
    bookmarks: &[Bookmark],
    count: usize,
    control: &ExportControl,
) -> Result<usize> {
    control.stage(ExportStage::Finishing)?;
    zip.start_file("nav.xhtml", compressed())?;
    {
        let mut nav = BufWriter::new(&mut zip);
        write!(
            nav,
            r#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh" lang="zh">
<head><title>目錄</title></head><body><nav epub:type="toc"><h1>目錄</h1>"#
        )?;
        links(&mut nav, bookmarks)?;
        write!(nav, "</nav></body></html>")?;
        nav.flush()?;
    }
    control.check()?;
    zip.start_file("book.opf", compressed())?;
    {
        let mut opf = BufWriter::new(&mut zip);
        package(&mut opf, title, author, assets, count)?;
        opf.flush()?;
    }
    control.check()?;
    let mut out = zip.finish()?;
    out.flush()?;
    if out.stream_position()? >= u64::from(u32::MAX) {
        return Err(ExportError::TooLarge);
    }
    Ok(count)
}

impl ImageBook<'_> {
    // Two entries per page, five book-wide entries, no ZIP64 sentinel.
    pub const MAX_PAGES: usize = (u16::MAX as usize - 6) / 2;

    /// Supply one 1100 × 1556 PNG at a time and its hit boxes in 550 × 778 pt.
    pub fn write<'a>(
        &self,
        file: &File,
        outline: impl IntoIterator<Item = (u8, &'a str, usize)>,
        page: impl FnMut(BookPart, usize) -> Result<(Vec<u8>, Vec<BookLink>)>,
    ) -> Result<usize> {
        self.write_with_control(file, outline, &ExportControl::default(), page)
    }

    pub fn write_with_control<'a>(
        &self,
        file: &File,
        outline: impl IntoIterator<Item = (u8, &'a str, usize)>,
        control: &ExportControl,
        page: impl FnMut(BookPart, usize) -> Result<(Vec<u8>, Vec<BookLink>)>,
    ) -> Result<usize> {
        let count = self.count()?;
        if count > Self::MAX_PAGES {
            return Err(ExportError::TooLarge);
        }
        let mut zip = archive(BufWriter::new(file))?;
        zip.start_file("book.css", compressed())?;
        zip.write_all(STYLE)?;
        let mut bytes = 0u64;
        let bookmarks = self.pages(outline, control, page, |n, png, links| {
            bytes += png.len() as u64;
            if bytes >= u64::from(u32::MAX) {
                return Err(ExportError::TooLarge);
            }
            zip.start_file(format!("p{n}.png"), stored())?;
            zip.write_all(png)?;
            zip.start_file(format!("p{n}.xhtml"), compressed())?;
            write!(
                zip,
                r#"<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh" lang="zh">
<head><title>第 {n} 页</title><meta name="viewport" content="width=1100, height=1556"/>
<link rel="stylesheet" type="text/css" href="book.css"/></head>
<body><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100%" height="100%" viewBox="0 0 1100 1556">
<title>第 {n} 页</title><image xlink:href="p{n}.png" width="1100" height="1556"/>"#
            )?;
            for mut area in links.iter().copied() {
                // Like the original fixed edition, enclose every fractional
                // point rectangle in whole pixels rather than shrinking it.
                let x = (2. * area.x).floor();
                let y = (2. * area.y).floor();
                area.width = (2. * (area.x + area.width)).ceil() - x;
                area.height = (2. * (area.y + area.height)).ceil() - y;
                area.x = x;
                area.y = y;
                page_link(&mut zip, &area, Svg::Spine)?;
            }
            zip.write_all(b"</svg></body></html>")?;
            Ok(())
        })?;
        finish(
            zip,
            self.title,
            self.author,
            Assets::Images { cover: self.cover },
            &bookmarks,
            count,
            control,
        )
    }
}
