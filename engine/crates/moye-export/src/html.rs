use crate::epub::{page_link, svg_page, xml, Svg};
use crate::fonts::Fonts;
use crate::{
    title, BookLink, BookPart, Bookmark, ExportControl, ExportStage, ImageBook, Output,
    Publication, Result,
};
use base64::{display::Base64Display, engine::general_purpose::STANDARD};
use flate2::{write::ZlibEncoder, Compression};
use std::fs::File;
use std::io::{self, BufWriter, Write};

fn begin(out: &mut Output<'_>, title: &str, author: &str) -> Result<u128> {
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(io::Error::other)?;
    let nonce = u128::from_be_bytes(bytes);
    writeln!(
        out,
        r#"<!doctype html>
<html lang="zh"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'; script-src 'nonce-{nonce:032x}'">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{}</title><meta name="author" content="{}">
<style>{}</style>"#,
        xml(title)?,
        xml(author)?,
        include_str!("html/reader.css")
    )?;
    Ok(nonce)
}

fn navigation(out: &mut Output<'_>, entries: &[Bookmark], control: &ExportControl) -> Result<()> {
    write!(out, "<ol>")?;
    for entry in entries {
        control.check()?;
        let n = entry.page + 1;
        write!(out, r##"<li><a href="#p{n}"##)?;
        if let Some(source) = entry.source {
            write!(out, "-b{}", source.block)?;
            if source.byte != 0 {
                write!(out, "-{}", source.byte)?;
            }
        }
        write!(
            out,
            r#""><span>{}</span><small>{n}</small></a>"#,
            xml(&entry.title)?
        )?;
        if !entry.children.is_empty() {
            navigation(out, &entry.children, control)?;
        }
        write!(out, "</li>")?;
    }
    write!(out, "</ol>")?;
    Ok(())
}

fn finish(
    out: &mut Output<'_>,
    nonce: u128,
    cover: bool,
    annotations: bool,
    pages: usize,
    bookmarks: &[Bookmark],
    control: &ExportControl,
) -> Result<usize> {
    control.stage(ExportStage::Finishing)?;
    let toggle = if annotations {
        r#"<button id="annotations" aria-pressed="true" title="隐藏评点">评点</button>"#
    } else {
        ""
    };
    writeln!(
        out,
        r#"</head><body data-pages="{pages}" data-cover="{}">
{}
<dialog id="toc" aria-labelledby="toc-title">
<div><h2 id="toc-title">目录</h2><button id="close" aria-label="关闭目录">×</button></div>
<nav aria-label="书签">"#,
        usize::from(cover),
        include_str!("html/reader.html").replace("<!--annotations-->", toggle)
    )?;
    navigation(out, bookmarks, control)?;
    writeln!(
        out,
        r#"</nav></dialog>
<script nonce="{nonce:032x}">{}</script>
</body></html>"#,
        include_str!("html/reader.js")
    )?;
    out.flush()?;
    Ok(pages)
}

pub(super) fn write(
    publication: &mut Publication<'_>,
    out: &mut Output<'_>,
    fonts: &mut Fonts,
) -> Result<usize> {
    let control = publication.control;
    let body = publication.body_start;
    let nonce = begin(
        out,
        title(publication.session),
        &publication.session.document().author,
    )?;
    if let Some(jpeg) = publication.paper().jpeg_base64() {
        writeln!(out, "<style>.leaf svg[data-paper]{{background:url(data:image/jpeg;base64,{jpeg}) center/100% 100% no-repeat}}</style>")?;
    }
    if let Some(jpeg) = publication.cover_texture() {
        writeln!(out, "<style>.leaf svg.moye-cover{{background:url(data:image/jpeg;base64,{}) center/100% 100% no-repeat}}</style>", Base64Display::new(jpeg, &STANDARD))?;
    }
    let mut annotations = false;
    for id in publication.session.printed_assets() {
        control.check()?;
        let data = publication
            .session
            .plate_asset(id)
            .ok_or(crate::ExportError::Invalid("缺少图版资源"))?;
        writeln!(
            out,
            r#"<script id="plate-{id}" type="image/jpeg">{}</script>"#,
            Base64Display::new(data, &STANDARD)
        )?;
    }
    let pages = publication.pages(|sheet, session| {
        annotations |= !sheet.annotations.is_empty();
        // Each inert data block is independently decodable. Neither the writer
        // nor the viewer needs an expanded tree of the entire book.
        let data = svg_page(sheet, session, body, fonts, control, Svg::Inline)?;
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(&data)?;
        let compressed = encoder.finish()?;
        writeln!(
            out,
            r#"<script id="leaf{}" type="application/zlib">{}</script>"#,
            sheet.index + 1,
            Base64Display::new(&compressed, &STANDARD)
        )?;
        Ok(())
    })?;
    control.stage(ExportStage::Fonts)?;
    for face in fonts.used() {
        control.check()?;
        let subset = face.subset()?;
        control.check()?;
        writeln!(
            out,
            "<style>@font-face{{font-family:{};src:url(data:font/ttf;base64,{}) format('truetype')}}</style>",
            face.name,
            Base64Display::new(&subset, &STANDARD)
        )?;
    }
    finish(
        out,
        nonce,
        publication.contents_start != 0,
        annotations,
        pages,
        &publication.bookmarks,
        control,
    )
}

impl ImageBook<'_> {
    /// Keep the original double-resolution pixels and the source hit boxes in points.
    pub fn write_html_with_control<'a>(
        &self,
        file: &File,
        outline: impl IntoIterator<Item = (u8, &'a str, usize)>,
        control: &ExportControl,
        page: impl FnMut(BookPart, usize) -> Result<(Vec<u8>, Vec<BookLink>)>,
    ) -> Result<usize> {
        let mut out = BufWriter::new(file);
        let nonce = begin(&mut out, self.title, self.author)?;
        let bookmarks = self.pages(outline, control, page, |n, png, links| {
            write!(
                out,
                r#"<script id="leaf{n}" type="image/svg+xml"><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100%" height="100%" viewBox="0 0 550 778"><title>第 {n} 页</title><image width="550" height="778" xlink:href="data:image/png;base64,{}"/>"#,
                Base64Display::new(png, &STANDARD)
            )?;
            for link in links {
                page_link(&mut out, link, Svg::Inline)?;
            }
            writeln!(out, "</svg></script>")?;
            Ok(())
        })?;
        finish(
            &mut out,
            nonce,
            self.cover,
            false,
            self.count()?,
            &bookmarks,
            control,
        )
    }
}
