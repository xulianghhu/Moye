//! Page-at-a-time output for the rotated InkLeaf typefaces. The layout
//! session remains available for preview and navigation after an export.
//!
//! Pass a new file path and a directory containing `InkLeaf.ttf`. The optional
//! `InkLeafExt.ttf` supplies missing characters and `InkWood.ttf` supplies
//! vermilion punctuation. Fonts must allow subsetting. Missing glyphs get
//! visible boxes and warnings; their original text remains searchable.
//!
//! `export_pdf` / `export_epub` / `export_html` write just the body. `export_book_pdf` /
//! `export_book_epub` / `export_book_html` use the same [`BookPlan`] as a host preview, adding a
//! title slip, a printable index and running inscriptions. The target is
//! never replaced, even if another process creates it during export.
//!
//! A host can deserialize `{}` for a full edition, or e.g.
//! `{"cover":true,"scheme":"pine","rgb":1193046,"title":"選讀校本","author":"","face":"ming"}`.
//! `rgb` overrides the scheme with a custom background and white slip.
//! `null` or omitted title/author restores the automatic slip; an empty
//! author hides the credit. The embedded title and creator remain unchanged.
//!
//! Build `BookPlan::new(&session, &book)` once per unchanged document and
//! configuration. `plan.page(&mut session, part, index)` addresses `cover`,
//! `contents` and `body` separately from zero. A missing page is `null`.
//! Render `page.glyphs` followed by `decorations`; use `verso` for the frame,
//! not the body page's parity. Link rectangles are in the same top-left pt
//! coordinates. Only `body` glyphs carry editable source positions.
//! `ExportResult.pages` includes the cover and contents; `body_pages` does not.
//! In both modes paired notes link to their exact peer in the body. Preview
//! hosts can call `session.note_links(&page)` on the final body page; only
//! resolve `target` with `locate` when the user activates the link.
//! Navigation follows `session.outline()`, including non-printing landmarks.
//! Editorial seals use the imposed page coordinates and glyph outlines, not
//! selectable text or additional source blocks.
//!
//! `book.face` defaults to `kai` (InkLeaf). The other choices and `.ttf` names
//! are `ming` (InkColumnOne), `wenkai` (InkCloudTC),
//! `zhuque` (InkVermilion), `serif` (InkSerifTC) and
//! `hei` (InkHarborSans).
//! Outside the cover the selected face is preferred for Han characters, including
//! contents and running inscriptions. Absent fonts and missing Han glyphs
//! fall back to InkLeaf then InkLeafExt with a warning. Damaged or restricted
//! files are errors. `wood` selects InkWood independently of `vermilion`.

mod annotation;
mod book;
mod control;
mod cover;
mod drawing;
mod epub;
mod fonts;
mod html;
mod image;
mod pdf;

// The prepared InkLeaf bracket cell is 730/1024 em with a centred baseline.
fn upright_origin(g: &Glyph) -> (f32, f32) {
    (
        g.x - g.font_size * (365.0 / 1024.0),
        g.y + g.font_size * 0.5,
    )
}

pub use book::{BodyPaper, BookLink, BookOptions, BookPart, BookPlan, BookPreview};
pub use control::{ExportControl, ExportProgress, ExportStage};
pub use cover::{automatic_slip, Cover, CoverScheme, CoverSlip};
use drawing::Frame;
use fonts::Fonts;
pub use fonts::{display_form, BodyFace};
pub use image::ImageBook;
use moye_layout::{LayoutError, LayoutSession};
use moye_model::{Glyph, NoteLink, OutlineEntry, Page, SourcePosition, Stamp};
pub use pdf::thread_bound::{export_thread_bound, Binding, PrintPaper};
pub use pdf::{cover_pdf, cover_pdf_with_control};
use serde::Serialize;
use std::fs::File;
use std::io::{self, BufWriter, Write};
use std::path::Path;
use tempfile::NamedTempFile;
use thiserror::Error;

#[derive(Debug, Serialize)]
pub struct ExportResult {
    pub pages: usize,
    /// Present only for complete books. `pages` always counts physical pages.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body_pages: Option<usize>,
    pub warnings: Vec<String>,
}

#[derive(Debug, Error)]
pub enum ExportError {
    #[error("已停止生成，未保存本次成品")]
    Cancelled,
    #[error("目标已存在，请选择其他文件名；原件未修改")]
    AlreadyExists,
    #[error("读写导出文件失败：{0}")]
    Io(#[from] io::Error),
    #[error("EPUB 压缩包写入失败：{0}")]
    Zip(#[from] zip::result::ZipError),
    #[error("目录定位失败：{0}")]
    Layout(#[from] LayoutError),
    #[error("无法读取字体 {name}.ttf：{source}")]
    ReadFont {
        name: &'static str,
        source: io::Error,
    },
    #[error("字体 {0}.ttf 无效或不允许嵌入子集")]
    InvalidFont(&'static str),
    #[error("字体子集生成失败：{0}")]
    Subset(#[from] skera::SubsetError),
    #[error("超出目标格式的容量限制，请分卷导出")]
    TooLarge,
    #[error("{0}")]
    Invalid(&'static str),
}

type Result<T> = std::result::Result<T, ExportError>;
type Output<'a> = BufWriter<&'a File>;
const INCOMPLETE_NOTES: ExportError =
    ExportError::Invalid("注号与注释无法一一对应，请核对原文或关闭智能排版");
const MISSING_BOOKMARK: ExportError = ExportError::Invalid("书签未对应到正文中的原文位置");

/// Write a searchable PDF with embedded TrueType subsets and chapter bookmarks.
pub fn export_pdf(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
) -> Result<ExportResult> {
    export_pdf_with_control(session, path, fonts_dir, None, &ExportControl::default())
}

/// Write an EPUB 3 fixed-layout book with positioned SVG text and a navigation document.
pub fn export_epub(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
) -> Result<ExportResult> {
    export_epub_with_control(session, path, fonts_dir, None, &ExportControl::default())
}

/// Write a single offline HTML reader with embedded SVG pages and fonts.
pub fn export_html(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
) -> Result<ExportResult> {
    export_html_with_control(session, path, fonts_dir, None, &ExportControl::default())
}

/// Write the complete edition with a linked, printable table of contents.
pub fn export_book_pdf(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult> {
    export_pdf_with_control(
        session,
        path,
        fonts_dir,
        Some(book),
        &ExportControl::default(),
    )
}

/// Write the complete edition as re-importable fixed-layout SVG text pages.
pub fn export_book_epub(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult> {
    export_epub_with_control(
        session,
        path,
        fonts_dir,
        Some(book),
        &ExportControl::default(),
    )
}

/// Write the complete edition as a single offline HTML flipbook.
pub fn export_book_html(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
) -> Result<ExportResult> {
    export_html_with_control(
        session,
        path,
        fonts_dir,
        Some(book),
        &ExportControl::default(),
    )
}

pub fn export_pdf_with_control(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: Option<&BookOptions>,
    control: &ExportControl,
) -> Result<ExportResult> {
    export(session, path, fonts_dir, book, control, pdf::write)
}

pub fn export_epub_with_control(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: Option<&BookOptions>,
    control: &ExportControl,
) -> Result<ExportResult> {
    export(session, path, fonts_dir, book, control, epub::write)
}

pub fn export_html_with_control(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: Option<&BookOptions>,
    control: &ExportControl,
) -> Result<ExportResult> {
    export(session, path, fonts_dir, book, control, html::write)
}

fn export(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    options: Option<&BookOptions>,
    control: &ExportControl,
    write: fn(&mut Publication<'_>, &mut Output<'_>, &mut Fonts) -> Result<usize>,
) -> Result<ExportResult> {
    write_new_file_with_control(path, control, |file| {
        let mut publication = Publication::new(session, options, control)?;
        control.written(0, publication.total_pages())?;
        let face = options.map_or(BodyFace::default(), |o| o.face);
        let mut fonts = Fonts::new(fonts_dir, face)?;
        if options.is_some_and(|o| o.supplement) {
            fonts.enable_supplements();
        }
        let mut output = BufWriter::new(file);
        let pages = write(&mut publication, &mut output, &mut fonts)?;
        output.flush()?;
        Ok(ExportResult {
            pages,
            body_pages: options.map(|_| pages - publication.body_start),
            warnings: fonts.warnings(),
        })
    })
}

/// Share the same-directory, no-clobber publication boundary with fixed editions.
pub fn write_new_file<T>(path: &Path, write: impl FnOnce(&File) -> Result<T>) -> Result<T> {
    write_new_file_with_control(path, &ExportControl::default(), write)
}

pub fn write_new_file_with_control<T>(
    path: &Path,
    control: &ExportControl,
    write: impl FnOnce(&File) -> Result<T>,
) -> Result<T> {
    control.check()?;
    match path.symlink_metadata() {
        Ok(_) => return Err(ExportError::AlreadyExists),
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.into()),
    }
    let dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let temp = NamedTempFile::new_in(dir)?;
    let result = write(temp.as_file())?;
    control.stage(ExportStage::Finishing)?;
    temp.as_file().sync_all()?;
    // The initial check is for fast feedback. Only the final no-clobber
    // operation protects an original created concurrently during export.
    control.stage(ExportStage::Publishing)?;
    temp.persist_noclobber(path)
        .map_err(|e| match e.error.kind() {
            io::ErrorKind::AlreadyExists => ExportError::AlreadyExists,
            _ => ExportError::Io(e.error),
        })?;
    Ok(result)
}

struct Sheet {
    index: usize,
    part: BookPart,
    paper: BodyPaper,
    page: Page,
    frame: Option<Frame>,
    cover: Option<Cover>,
    decorations: Vec<Glyph>,
    links: Vec<BookLink>,
    notes: Vec<NoteLink>,
    stamps: Vec<Stamp>,
    annotations: moye_model::AnnotationLayer,
    landmarks: Vec<usize>,
}

fn plate_captions(page: &Page) -> impl Iterator<Item = Glyph> + '_ {
    page.plates.iter().flat_map(|p| {
        cover::letters(
            &p.plate.caption,
            0,
            p.caption_x,
            p.caption_y,
            p.caption_size,
        )
    })
}

struct Publication<'a> {
    session: &'a mut LayoutSession,
    control: &'a ExportControl,
    plan: Option<BookPlan>,
    contents_start: usize,
    body_start: usize,
    bookmarks: Vec<Bookmark>,
}

impl<'a> Publication<'a> {
    fn paper(&self) -> BodyPaper {
        self.plan.as_ref().map_or(BodyPaper::None, |p| p.paper)
    }

    fn cover_texture(&self) -> Option<&'static [u8]> {
        self.plan.as_ref()?.cover.as_ref()?.texture?.jpeg()
    }

    fn new(
        session: &'a mut LayoutSession,
        options: Option<&BookOptions>,
        control: &'a ExportControl,
    ) -> Result<Self> {
        let mut plan = options.map(|o| BookPlan::new(session, o)).transpose()?;
        let contents_start = plan.as_ref().map_or(0, BookPlan::cover_pages);
        let body_start = contents_start
            + match &mut plan {
                Some(book) => book.contents_pages(control)?,
                None => 0,
            };
        if plan.is_some() && session.has_leaf_breaks() {
            session.set_first_verso((body_start - contents_start) % 2 == 1);
        }
        Ok(Self {
            session,
            control,
            plan,
            contents_start,
            body_start,
            bookmarks: Vec::new(),
        })
    }

    fn total_pages(&self) -> Option<usize> {
        self.session
            .progress()
            .total_pages
            .map(|n| self.body_start + n)
    }

    fn pages(
        &mut self,
        mut emit: impl FnMut(&Sheet, &mut LayoutSession) -> Result<()>,
    ) -> Result<usize> {
        self.control.check()?;
        let layout = self.session.options();
        let mut headings = self.session.outline().into_iter().peekable();
        let mut placed = Vec::new();
        let mut count = 0;
        let mut endpoints = 0;
        for part in [BookPart::Cover, BookPart::Contents, BookPart::Body] {
            if (part == BookPart::Cover && self.contents_start == 0)
                || (part == BookPart::Contents && self.plan.is_none())
            {
                continue;
            }
            self.control.stage(part.into())?;
            for index in 0.. {
                let mut view = if let Some(plan) = &mut self.plan {
                    plan.page_with_control(self.session, part, index, false, self.control)?
                } else {
                    let page = self.session.page(index);
                    let mut view = BookPreview::new(part, page, self.session.progress());
                    view.verso = layout.half_rail && index % 2 == 1;
                    view
                };
                let Some(page) = view.page else { break };
                self.control.check()?;
                // Only body glyphs have source addresses in this session.
                // Use their final positions after any folded-rail translation.
                let (notes, stamps, landmarks) = if part == BookPart::Body {
                    let landmarks = place_bookmarks(
                        &page,
                        count,
                        self.session.chapter_flow(),
                        &mut headings,
                        &mut placed,
                    )?;
                    (
                        self.session.note_links(&page),
                        self.session.stamps(&page),
                        landmarks,
                    )
                } else {
                    (Vec::new(), Vec::new(), Vec::new())
                };
                endpoints += notes.len();
                let frame = (part != BookPart::Cover)
                    .then(|| drawing::frame(&page, layout, view.verso, part));
                if self.plan.is_none() {
                    view.decorations.extend(plate_captions(&page));
                    let has_next = view.progress.total_pages != Some(index + 1);
                    view.links = frame.as_ref().unwrap().neighbors(&page, has_next);
                }
                // The host uses part-local targets. The file formats use
                // physical destinations, converted exactly once at emission.
                for link in &mut view.links {
                    link.index += match link.part {
                        BookPart::Cover => 0,
                        BookPart::Contents => self.contents_start,
                        BookPart::Body => self.body_start,
                    };
                }
                emit(
                    &Sheet {
                        index: count,
                        part,
                        paper: view.paper,
                        annotations: annotation::layer(self.session, part, &page),
                        page,
                        frame,
                        cover: view.cover,
                        decorations: view.decorations,
                        links: view.links,
                        notes,
                        stamps,
                        landmarks,
                    },
                    self.session,
                )?;
                count += 1;
                self.control.written(count, self.total_pages())?;
            }
        }
        if count <= self.body_start {
            return Err(ExportError::Invalid("没有可导出的页面"));
        }
        if endpoints != self.session.note_pairs() * 2 {
            return Err(INCOMPLETE_NOTES);
        }
        if headings.peek().is_some() {
            return Err(MISSING_BOOKMARK);
        }
        if self.contents_start > 0 {
            self.bookmarks.push(Bookmark::front("封面", 0));
        }
        if self.plan.is_some() {
            self.bookmarks
                .push(Bookmark::front("目錄", self.contents_start));
        }
        if placed.is_empty() {
            // Like the printed contents, the fallback bookmark must skip a
            // leading blank verso or full-page plate and land on the text.
            let first = self.session.locate(SourcePosition::default())?;
            self.bookmarks.push(Bookmark {
                title: title(self.session).to_owned(),
                page: self.body_start + first,
                bookmark_only: false,
                source: Some(SourcePosition::default()),
                spot: None,
                children: Vec::new(),
            });
        } else {
            self.bookmarks
                .extend(children(&mut placed.into_iter().peekable(), 0));
        }
        Ok(count)
    }
}

fn title(session: &LayoutSession) -> &str {
    let title = session.document().title.trim();
    if title.is_empty() {
        "正文"
    } else {
        title
    }
}

struct Bookmark {
    title: String,
    page: usize,
    bookmark_only: bool,
    source: Option<SourcePosition>,
    spot: Option<(f32, f32)>,
    children: Vec<Bookmark>,
}

impl Bookmark {
    fn front(title: &str, page: usize) -> Self {
        Self {
            title: title.into(),
            page,
            bookmark_only: false,
            source: None,
            spot: None,
            children: Vec::new(),
        }
    }
}

// Match the ordered source positions to the final glyphs as each page is
// emitted. A title may be a generated label, not a substring of the block.
fn place_bookmarks(
    page: &Page,
    physical: usize,
    chapter_flow: bool,
    headings: &mut std::iter::Peekable<std::vec::IntoIter<OutlineEntry>>,
    placed: &mut Vec<(u8, Bookmark)>,
) -> Result<Vec<usize>> {
    let mut landmarks = Vec::new();
    while let Some(entry) = headings.peek() {
        let key = (entry.block, entry.byte);
        let index = page
            .glyphs
            .partition_point(|g| (g.source.block, g.source.start) < key);
        let Some(g) = page.glyphs.get(index) else {
            break;
        };
        if (g.source.block, g.source.start) != key {
            return Err(MISSING_BOOKMARK);
        }
        if entry.byte != 0 {
            landmarks.push(index);
        }
        let entry = headings.next().unwrap();
        placed.push((
            entry.level,
            Bookmark {
                title: entry.title,
                page: physical,
                bookmark_only: entry.bookmark_only,
                source: Some(SourcePosition {
                    block: entry.block,
                    byte: entry.byte,
                }),
                spot: chapter_flow.then_some((g.x, page.height - g.y)),
                children: Vec::new(),
            },
        ));
    }
    Ok(landmarks)
}

fn children(
    headings: &mut std::iter::Peekable<std::vec::IntoIter<(u8, Bookmark)>>,
    parent_level: u8,
) -> Vec<Bookmark> {
    let mut entries = Vec::new();
    while let Some((level, mut entry)) = headings.next_if(|(level, _)| *level > parent_level) {
        entry.children = children(headings, level);
        entries.push(entry);
    }
    entries
}
