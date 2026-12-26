//! Rebind verified Moye PDFs. No layout session, editable text, or inferred
//! chapter breaks: the original PDF is the source of every non-cover page.

mod pdf;
mod render;

pub use render::{render, Bitmap, EditionSession, RenderScale};

use moye_export::{
    automatic_slip, cover_pdf_with_control, write_new_file_with_control, BookLink, BookOptions,
    BookPart, BookPreview, Cover, CoverSlip, ExportControl, ExportError, ExportResult, ExportStage,
    ImageBook,
};
use moye_import::{EditionBookmark, PdfEdition};
use moye_model::{Document, LayoutProgress, Page};
use serde::Serialize;
use std::path::Path;

pub const READ_ONLY_NOTICE: &str =
    "已识别墨叶成书，仅调整封面。正文、目录、字体和标点沿用原版，不重排、不转换或过滤。";

#[derive(Serialize)]
pub struct EditionInfo {
    pub had_cover: bool,
    pub contents_pages: usize,
    pub body_pages: usize,
    pub can_render: bool,
    pub can_export_epub: bool,
    pub automatic_slip: CoverSlip,
    pub outline: Vec<EditionBookmark>,
}

#[derive(Serialize)]
pub struct EditionPage {
    #[serde(flatten)]
    pub preview: BookPreview,
    pub automatic_slip: CoverSlip,
    pub original_index: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bitmap: Option<Bitmap>,
}

fn slip(source: &PdfEdition) -> CoverSlip {
    automatic_slip(&Document {
        title: source.title().into(),
        author: source.credit(),
        blocks: Vec::new(),
    })
}

pub fn info(source: &PdfEdition) -> EditionInfo {
    let can_render = render::available();
    EditionInfo {
        had_cover: source.contents_start() == 1,
        contents_pages: source.body_start() - source.contents_start(),
        body_pages: source.links().len() - source.body_start(),
        can_render,
        can_export_epub: can_render
            && source.links().len() - source.contents_start() <= ImageBook::MAX_PAGES,
        automatic_slip: slip(source),
        outline: source.outline().to_vec(),
    }
}

pub fn progress(source: &PdfEdition) -> LayoutProgress {
    known(source.links().len() - source.body_start())
}

fn known(count: usize) -> LayoutProgress {
    LayoutProgress {
        ready_pages: count,
        total_pages: Some(count),
    }
}

pub fn preview(
    source: &PdfEdition,
    part: BookPart,
    index: usize,
    book: Option<&BookOptions>,
) -> Result<EditionPage, ExportError> {
    let automatic_slip = slip(source);
    if let (BookPart::Cover, Some(book)) = (part, book) {
        let cover = book
            .cover
            .then(|| Cover::new(&automatic_slip, book))
            .transpose()?;
        return Ok(EditionPage {
            preview: BookPreview::cover(cover.as_ref(), index),
            automatic_slip,
            original_index: None,
            bitmap: None,
        });
    }
    let (start, end) = bounds(source, part);
    let original_index = (index < end - start).then(|| start + index);
    Ok(EditionPage {
        preview: BookPreview {
            part,
            paper: Default::default(),
            page: original_index.map(|_| Page {
                index,
                width: 550.,
                height: 778.,
                glyphs: Vec::new(),
                plates: Vec::new(),
            }),
            progress: known(end - start),
            cover: None,
            decorations: Vec::new(),
            links: original_index.map(|i| links(source, i)).unwrap_or_default(),
            pending_links: None,
            verso: false,
        },
        automatic_slip,
        original_index,
        bitmap: None,
    })
}

fn bounds(source: &PdfEdition, part: BookPart) -> (usize, usize) {
    match part {
        BookPart::Cover => (0, source.contents_start()),
        BookPart::Contents => (source.contents_start(), source.body_start()),
        BookPart::Body => (source.body_start(), source.links().len()),
    }
}

fn links(source: &PdfEdition, index: usize) -> Vec<BookLink> {
    source.links()[index]
        .iter()
        .map(|link| {
            let part = if link.target >= source.body_start() {
                BookPart::Body
            } else {
                BookPart::Contents
            };
            BookLink {
                x: link.x,
                y: link.y,
                width: link.width,
                height: link.height,
                part,
                index: link.target - bounds(source, part).0,
            }
        })
        .collect()
}

pub fn export_pdf(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult, ExportError> {
    export_pdf_with_control(source, path, fonts_dir, book, &ExportControl::default())
}

pub fn export_pdf_with_control(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
    control: &ExportControl,
) -> Result<ExportResult, ExportError> {
    write_new_file_with_control(path, control, |file| {
        let pages = source.links().len() - source.contents_start() + usize::from(book.cover);
        control.written(0, Some(pages))?;
        let mut unchanged = !book.cover && source.contents_start() == 0;
        let (cover, warnings) = if book.cover {
            control.stage(ExportStage::Cover)?;
            let cover = Cover::new(&slip(source), book)?;
            let (data, mut warnings) = cover_pdf_with_control(&cover, fonts_dir, control)?;
            control.check()?;
            // Quartz writes the byline first; other producers write it last.
            // A previous custom slip can have the same /Title and /Author.
            if book.title.is_none()
                && book.author.is_none()
                && warnings.is_empty()
                && source.cover_text().is_some_and(|text| {
                    text.strip_prefix(&cover.title) == Some(&cover.author)
                        || text.strip_prefix(&cover.author) == Some(&cover.title)
                })
                && render::available()
            {
                match render::same_cover(source, &data) {
                    Ok(same) => unchanged = same,
                    Err(e) => warnings.push(format!("未能比对原封面，已重绘题签：{e}")),
                }
            }
            (Some(data), warnings)
        } else {
            (None, Vec::new())
        };
        if unchanged {
            pdf::copy(source, file, control)?;
        } else {
            pdf::write(source, file, cover.as_deref(), control)?;
        }
        Ok(ExportResult {
            pages,
            body_pages: Some(source.links().len() - source.body_start()),
            warnings,
        })
    })
}

/// Keep the verified page order and navigation. Only the requested title
/// leaf is newly drawn; there is no editable text layer in this output.
pub fn export_epub(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult, ExportError> {
    export_epub_with_control(source, path, fonts_dir, book, &ExportControl::default())
}

pub fn export_epub_with_control(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
    control: &ExportControl,
) -> Result<ExportResult, ExportError> {
    export_images(source, path, fonts_dir, book, control, ImageFormat::Epub)
}

/// One offline HTML reader containing the original pages, not an inferred manuscript.
pub fn export_html(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult, ExportError> {
    export_html_with_control(source, path, fonts_dir, book, &ExportControl::default())
}

pub fn export_html_with_control(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
    control: &ExportControl,
) -> Result<ExportResult, ExportError> {
    export_images(source, path, fonts_dir, book, control, ImageFormat::Html)
}

enum ImageFormat {
    Epub,
    Html,
}

fn export_images(
    source: &PdfEdition,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
    control: &ExportControl,
    format: ImageFormat,
) -> Result<ExportResult, ExportError> {
    write_new_file_with_control(path, control, |file| {
        let pages = source.links().len() - source.contents_start() + usize::from(book.cover);
        control.written(0, Some(pages))?;
        let document = render::Renderer::from_edition(source)?;
        let edition = ImageBook {
            title: source.title(),
            author: source.author(),
            cover: book.cover,
            contents_pages: source.body_start() - source.contents_start(),
            body_pages: source.links().len() - source.body_start(),
        };
        let outline = source
            .outline()
            .iter()
            .map(|e| (e.level, e.title.as_str(), e.index));
        let mut warnings = Vec::new();
        let page = |part, index| {
            if part == BookPart::Cover {
                let cover = Cover::new(&slip(source), book)?;
                let (pdf, messages) = cover_pdf_with_control(&cover, fonts_dir, control)?;
                control.check()?;
                warnings = messages;
                let leaf = render::Renderer::new(&pdf, 1)?;
                let picture = render::bitmap(&leaf, 0, RenderScale::Double)?;
                return Ok((picture.png, BookPreview::cover(Some(&cover), 0).links));
            }
            let original = bounds(source, part).0 + index;
            let picture = render::bitmap(&document, original, RenderScale::Double)?;
            Ok((picture.png, links(source, original)))
        };
        let pages = match format {
            ImageFormat::Epub => edition.write_with_control(file, outline, control, page),
            ImageFormat::Html => edition.write_html_with_control(file, outline, control, page),
        }?;
        Ok(ExportResult {
            pages,
            body_pages: Some(edition.body_pages),
            warnings,
        })
    })
}
