//! Single-sided right-bound leaves. The PDF origin for drawing is the bottom
//! of the fold: positive x is the recto and negative x is the verso.
use super::{draw, outline, page_resources, Pdf};
use crate::book::number;
use crate::cover::{inscription, letters, rail_titles};
use crate::{
    automatic_slip, drawing, write_new_file_with_control, BodyPaper, BookOptions, BookPart,
    Bookmark, Cover, ExportControl, ExportError, ExportResult, ExportStage, Fonts, Result, Sheet,
    INCOMPLETE_NOTES,
};
use moye_layout::LayoutSession;
use moye_model::{LayoutOptions, Page};
use pdf_writer::{Content, Name, Rect, Ref, TextStr};
use plan::{Booklet, Plan};
use serde::Deserialize;
use std::io::{BufWriter, Write};
use std::path::Path;

mod plan;

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Binding {
    pub paper: PrintPaper,
    /// None means one booklet per volume. One leaf is one folded sheet.
    pub max_leaves: Option<u16>,
    pub colophon: bool,
}

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PrintPaper {
    A4,
    A3,
}

impl PrintPaper {
    fn size(self) -> (f32, f32) {
        let (width, height) = match self {
            Self::A4 => (297., 210.),
            Self::A3 => (420., 297.),
        };
        (width * 72. / 25.4, height * 72. / 25.4)
    }

    fn transform(self) -> [f32; 6] {
        let (w, h) = self.size();
        let scale = (w / 1100.).min(h / 778.);
        [scale, 0., 0., scale, w / 2., (h - 778. * scale) / 2.]
    }
}

/// Move the column grid, not the glyph order. The source page may have a
/// full rail or either half rail, independently of the printed leaf parity.
fn align(page: &mut Page, options: LayoutOptions, back: bool) {
    let old_right = match (options.half_rail, page.index % 2) {
        (false, _) => 523.5,
        (true, 0) => 473.75,
        _ => 527.25,
    };
    let shift = if back { -22.75 } else { 473.75 } - old_right;
    page.shift_columns(shift);
}

fn leaf(session: &LayoutSession, part: BookPart, mut front: Page, back: Option<Page>) -> Sheet {
    let options = session.options();
    align(&mut front, options, false);
    let folded = LayoutOptions {
        half_rail: true,
        ..options
    };
    let mut frame = drawing::frame(&front, folded, false, part);
    let back_plates = back.as_ref().map_or(&[][..], |page| page.plates.as_slice());
    let independent_rules = !front.plates.is_empty() || !back_plates.is_empty();
    // Join the two outside frames across the fold. There is only one pair
    // of fish tails and one inscription, even on an unpaired last page.
    frame.rules.retain(|&((x, _), (u, _), _)| x != u || x >= 0.);
    for i in 0..frame.rules.len() {
        let ((x, y), (u, v), weight) = frame.rules[i];
        if x != u {
            frame.rules[i] = ((-u, y), (u, v), weight);
        } else if x > 0. && !independent_rules {
            // The black mouth lies on the fold itself, so draw it only once.
            frame.rules.push(((-x, y), (-u, v), weight));
        }
    }
    if independent_rules {
        // The two halves may have different spans, including an empty verso.
        let verso = drawing::frame_with_plates(&front, folded, true, part, back_plates);
        for ((x, y), (u, v), weight) in verso.rules {
            if x == u && x < front.width {
                frame
                    .rules
                    .push(((x - front.width, y), (u - front.width, v), weight));
            }
        }
    }
    let body = part == BookPart::Body;
    let mut sheet = Sheet {
        index: 0,
        part,
        paper: BodyPaper::None,
        frame: Some(frame),
        cover: None,
        stamps: if body { session.stamps(&front) } else { vec![] },
        annotations: crate::annotation::layer(session, part, &front),
        page: front,
        decorations: vec![],
        links: vec![],
        notes: vec![],
        landmarks: vec![],
    };
    if let Some(mut back) = back {
        align(&mut back, options, true);
        if body {
            sheet.stamps.extend(session.stamps(&back));
            let ink = crate::annotation::layer(session, part, &back);
            sheet.annotations.marks.extend(ink.marks);
            sheet.annotations.glyphs.extend(ink.glyphs);
        }
        sheet.page.glyphs.extend(back.glyphs);
        sheet.page.plates.extend(back.plates);
    }
    if body {
        sheet.notes = session.note_links(&sheet.page);
        sheet.decorations.extend(crate::plate_captions(&sheet.page));
    }
    sheet
}

fn pair(session: &mut LayoutSession, first: usize, end: usize, part: BookPart) -> Result<Sheet> {
    let mut read = |i| {
        session
            .page(i)
            .ok_or(ExportError::Invalid("线装分册页界与当前排版不符"))
    };
    let front = read(first)?;
    let back = (first + 1 < end).then(|| read(first + 1)).transpose()?;
    Ok(leaf(session, part, front, back))
}

fn rail(
    sheet: &mut Sheet,
    layout: LayoutOptions,
    title: &str,
    booklet: &str,
    section: &str,
    folio: usize,
) {
    let glyphs = &mut sheet.decorations;
    rail_titles(glyphs, layout, title, section, 0.);
    inscription(glyphs, booklet, 2, 0., 464., 13., 52.);
    inscription(glyphs, &number(folio), 3, 0., 530., 14., 74.);
}

impl Booklet {
    fn contents(&mut self, i: usize) -> Result<Sheet> {
        let mut sheet = pair(&mut self.index, i, self.index_pages, BookPart::Contents)?;
        // Both halves can have column zero; use the final physical column
        // centre, not a column ordinal. Only label a wrapped title once.
        for g in &sheet.page.glyphs {
            let block = g.source.block;
            if block == 0 || g.source.end != self.index.document().blocks[block].text.len() {
                continue;
            }
            let (folio, back) = self.targets[block - 1];
            let label = format!("{}{}", number(folio), if back { '背' } else { '正' });
            let size = (98. / (label.chars().count() as f32 * 1.035)).min(16.);
            sheet
                .decorations
                .extend(letters(&label, block, g.x, 611., size).map(|mut g| {
                    g.vermilion = true;
                    g
                }));
        }
        Ok(sheet)
    }
}

fn title_leaf(
    cover: &Cover,
    booklet: &str,
    volumes: &str,
    colophon: Option<(&str, usize, usize)>,
) -> Sheet {
    let mut cover = cover.clone();
    let mut page = cover.page();
    if let Some((title, body, total)) = colophon {
        cover.x = 107.;
        cover.y = 166.;
        cover.width = 282.;
        cover.height = 446.;
        page.glyphs.clear();
        for (i, text) in [
            title,
            booklet,
            &format!("正文{}葉", number(body)),
            &format!("本冊共{}葉", number(total)),
            "墨葉排印",
        ]
        .iter()
        .enumerate()
        {
            inscription(
                &mut page.glyphs,
                text,
                i,
                352. - 52. * i as f32,
                206.,
                26.,
                360.,
            );
        }
    } else {
        inscription(&mut page.glyphs, booklet, 2, 194., 79., 29., 202.);
        inscription(&mut page.glyphs, volumes, 3, 241., 79., 22., 416.);
    }
    Sheet {
        index: 0,
        part: BookPart::Cover,
        paper: BodyPaper::None,
        page,
        frame: None,
        cover: Some(cover),
        decorations: vec![],
        links: vec![],
        notes: vec![],
        stamps: vec![],
        annotations: Default::default(),
        landmarks: vec![],
    }
}

/// Write all booklets as sequential, bookmarked print ranges. The body
/// count is in source pages; the PDF page count is in physical sheets.
pub fn export_thread_bound(
    session: &mut LayoutSession,
    path: &Path,
    fonts_dir: &Path,
    book: &BookOptions,
    binding: Binding,
    control: &ExportControl,
) -> Result<(ExportResult, usize)> {
    write_new_file_with_control(path, control, |file| {
        let mut out = BufWriter::new(file);
        let mut press = Press::new(&mut out, control, binding.paper)?;
        let slip = automatic_slip(session.document());
        let mut cover = Cover::new(&slip, book)?;
        // Printed on the user's stock; no background texture or solid ink flood.
        cover.texture = None;
        cover.rgb = 0xffffff;
        cover.paper = 0xffffff;
        cover.ink = 0x231f20;
        let mut fonts = Fonts::new(fonts_dir, book.face)?;
        if book.supplement {
            fonts.enable_supplements();
        }
        let plan = Plan::new(session, control)?;
        let mut start = 0;
        let mut endpoints = 0;
        while start + 1 < plan.starts.len() {
            control.check()?;
            let mut booklet = plan.next(start, binding, control)?;
            let name = format!("第{}冊", number(press.bookmarks.len() + 1));
            let volumes = plan.volume_label(&booklet.body);
            let first = press.pages.len();
            let label = format!(
                "{} {} · PDF {}–{}",
                name,
                volumes,
                first + 1,
                first + booklet.leaves
            );
            let mut mark = Bookmark::front(&label, first);
            press.print(&title_leaf(&cover, &name, &volumes, None), &mut fonts)?;
            mark.children
                .push(Bookmark::front("目錄", press.pages.len()));
            for i in (0..booklet.index_pages).step_by(2) {
                let mut sheet = booklet.contents(i)?;
                rail(
                    &mut sheet,
                    session.options(),
                    &slip.title,
                    &name,
                    "目錄",
                    i / 2 + 1,
                );
                press.print(&sheet, &mut fonts)?;
            }
            mark.children
                .push(Bookmark::front("正文", press.pages.len()));
            for i in booklet.body.clone() {
                let mut sheet = pair(session, plan.starts[i], plan.starts[i + 1], BookPart::Body)?;
                let (section, _) = session.rail(&sheet.page);
                rail(
                    &mut sheet,
                    session.options(),
                    &slip.title,
                    &name,
                    &section,
                    i - start + 1,
                );
                endpoints += sheet.notes.len();
                press.print(&sheet, &mut fonts)?;
            }
            if binding.colophon {
                mark.children
                    .push(Bookmark::front("牌記", press.pages.len()));
                let counts = (slip.title.as_str(), booklet.body.len(), booklet.leaves);
                press.print(
                    &title_leaf(&cover, &name, &volumes, Some(counts)),
                    &mut fonts,
                )?;
            }
            press.bookmarks.push(mark);
            start = booklet.body.end;
        }
        if endpoints != session.note_pairs() * 2 {
            return Err(INCOMPLETE_NOTES);
        }
        let count = press.bookmarks.len();
        let pages = press.finish(&fonts, session)?;
        out.flush()?;
        Ok((
            ExportResult {
                pages,
                body_pages: plan.starts.last().copied(),
                warnings: fonts.warnings(),
            },
            count,
        ))
    })
}

struct Press<'a> {
    pdf: Pdf<'a>,
    paper: PrintPaper,
    root: Ref,
    resources: Ref,
    pages: Vec<Ref>,
    groups: Vec<Ref>,
    bookmarks: Vec<Bookmark>,
}

impl<'a> Press<'a> {
    fn new(out: &'a mut dyn Write, control: &'a ExportControl, paper: PrintPaper) -> Result<Self> {
        let mut pdf = Pdf::new(out, false, control)?;
        Ok(Self {
            root: pdf.reserve()?,
            resources: pdf.reserve()?,
            pdf,
            paper,
            pages: vec![],
            groups: vec![],
            bookmarks: vec![],
        })
    }

    const GROUP: usize = 512;

    fn print(&mut self, sheet: &Sheet, fonts: &mut Fonts) -> Result<()> {
        self.pdf.control.stage(sheet.part.into())?;
        let (w, h) = self.paper.size();
        let mut c = Content::new();
        c.transform(self.paper.transform());
        draw(&mut c, sheet, fonts)?;
        c.set_stroke_gray(0.5).set_line_width(0.7);
        for y in [26., 742.] {
            c.move_to(0., y).line_to(0., y + 10.).stroke();
        }
        let stream = self.pdf.stream(&c.finish(), false)?;
        let group = self.pages.len() / Self::GROUP;
        if group == self.groups.len() {
            if group >= 8191 {
                return Err(ExportError::TooLarge);
            }
            self.groups.push(self.pdf.reserve()?);
        }
        let id = self.pdf.reserve()?;
        self.pdf.object(id, |chunk| {
            chunk
                .page(id)
                .parent(self.groups[group])
                .media_box(Rect::new(0., 0., w, h))
                .contents(stream)
                .pair(Name(b"Resources"), self.resources);
        })?;
        self.pages.push(id);
        self.pdf.control.written(self.pages.len(), None)
    }

    fn finish(mut self, fonts: &Fonts, session: &LayoutSession) -> Result<usize> {
        let title = crate::title(session);
        let author = &session.document().author;
        let count = self.pages.len();
        for (&group, kids) in self.groups.iter().zip(self.pages.chunks(Self::GROUP)) {
            self.pdf.object(group, |chunk| {
                chunk
                    .pages(group)
                    .parent(self.root)
                    .count(kids.len() as i32)
                    .kids(kids.iter().copied());
            })?;
        }
        self.pdf.object(self.root, |chunk| {
            chunk.pages(self.root).kids(self.groups).count(count as i32);
        })?;
        self.pdf.control.stage(ExportStage::Fonts)?;
        page_resources(
            &mut self.pdf,
            self.resources,
            fonts,
            BodyPaper::None,
            Some(session),
            None,
        )?;
        self.pdf.control.stage(ExportStage::Finishing)?;
        let outlines = self.pdf.reserve()?;
        let (first, last, entries) =
            outline(&mut self.pdf, outlines, &self.bookmarks, &self.pages)?;
        self.pdf.object(outlines, |chunk| {
            chunk
                .outline(outlines)
                .first(first)
                .last(last)
                .count(entries);
        })?;
        let info = self.pdf.reserve()?;
        let instructions = format!(
            "{:?} 横向 · 单面 · 实际大小 · 逐张字面朝外对折 · 折口在左，右侧装订",
            self.paper
        );
        self.pdf.object(info, |chunk| {
            chunk
                .indirect(info)
                .dict()
                .pair(Name(b"Title"), TextStr(title))
                .pair(Name(b"Author"), TextStr(author))
                .pair(Name(b"Subject"), TextStr(&instructions))
                .pair(Name(b"Creator"), TextStr("墨叶 · Rust"));
        })?;
        let catalog = self.pdf.reserve()?;
        self.pdf.object(catalog, |chunk| {
            let mut dict = chunk.indirect(catalog).dict();
            dict.pair(Name(b"Type"), Name(b"Catalog"))
                .pair(Name(b"Pages"), self.root)
                .pair(Name(b"Outlines"), outlines)
                .pair(Name(b"PageMode"), Name(b"UseOutlines"));
            dict.insert(Name(b"ViewerPreferences"))
                .dict()
                .pair(Name(b"PrintScaling"), Name(b"None"))
                .pair(Name(b"Duplex"), Name(b"Simplex"))
                .pair(Name(b"PickTrayByPDFSize"), true);
        })?;
        self.pdf.finish(catalog, info)?;
        Ok(count)
    }
}

#[cfg(test)]
mod tests;
