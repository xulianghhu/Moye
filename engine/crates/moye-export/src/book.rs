use crate::cover::{inscription, letters, rail_titles};
use crate::{
    automatic_slip, plate_captions, title, BodyFace, Cover, CoverScheme, ExportControl,
    ExportError, Result,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use moye_layout::LayoutSession;
use moye_model::{Block, Document, Glyph, LayoutOptions, LayoutProgress, Page, SourcePosition};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BodyPaper {
    #[default]
    None,
    Xuan,
    Bamboo,
    Aged,
    #[serde(alias = "celadon")]
    Qingshan,
    #[serde(alias = "hemp")]
    Sajin,
    Xuetao,
    Songhua,
    Suzhu,
    Yanqing,
    Bailuo,
    Zhusu,
}

impl BodyPaper {
    pub fn is_none(&self) -> bool {
        *self == Self::None
    }

    // Keep one copy of each texture per architecture, as for CoverScheme::jpeg.
    #[inline(never)]
    pub(super) fn jpeg(self) -> Option<&'static [u8]> {
        Some(match self {
            Self::None => return None,
            Self::Xuan => include_bytes!("../../../../resources/papers/xuan.jpg"),
            Self::Bamboo => include_bytes!("../../../../resources/papers/bamboo.jpg"),
            Self::Aged => include_bytes!("../../../../resources/papers/aged.jpg"),
            Self::Qingshan => include_bytes!("../../../../resources/papers/qingshan.jpg"),
            Self::Sajin => include_bytes!("../../../../resources/papers/sajin.jpg"),
            Self::Xuetao => include_bytes!("../../../../resources/papers/xuetao.jpg"),
            Self::Songhua => include_bytes!("../../../../resources/papers/songhua.jpg"),
            Self::Suzhu => include_bytes!("../../../../resources/papers/suzhu.jpg"),
            Self::Yanqing => include_bytes!("../../../../resources/papers/yanqing.jpg"),
            Self::Bailuo => include_bytes!("../../../../resources/papers/bailuo.jpg"),
            Self::Zhusu => include_bytes!("../../../../resources/papers/zhusu.jpg"),
        })
    }

    /// Shared by the offline reader and hosts requesting a texture once per style.
    pub fn jpeg_base64(self) -> Option<String> {
        self.jpeg().map(|data| STANDARD.encode(data))
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct BookOptions {
    pub face: BodyFace,
    /// Try the remaining bundled Han faces only after both Kai fonts miss.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub supplement: bool,
    #[serde(skip_serializing_if = "BodyPaper::is_none")]
    pub paper: BodyPaper,
    pub cover: bool,
    pub scheme: CoverScheme,
    /// Custom 0xRRGGBB background with a white slip, overriding the preset.
    pub rgb: Option<u32>,
    pub title: Option<String>,
    /// None follows the original credit; an empty string hides it on the slip.
    pub author: Option<String>,
}

impl Default for BookOptions {
    fn default() -> Self {
        Self {
            face: BodyFace::default(),
            supplement: false,
            paper: BodyPaper::None,
            cover: true,
            scheme: CoverScheme::default(),
            rgb: None,
            title: None,
            author: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BookPart {
    Cover,
    Contents,
    Body,
}

/// Clickable rectangle in top-left page coordinates, targeting a local page.
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct BookLink {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub part: BookPart,
    pub index: usize,
}

/// A contents column (or the folio below a volume name) awaiting its body page.
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct PendingBookLink {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub target: SourcePosition,
}

/// A page's source offsets and progress are local to its part. Only Body
/// refers to the editable document. Never include decorations in selections.
#[derive(Debug, Serialize)]
pub struct BookPreview {
    pub part: BookPart,
    #[serde(skip_serializing_if = "BodyPaper::is_none")]
    pub paper: BodyPaper,
    pub page: Option<Page>,
    pub progress: LayoutProgress,
    pub cover: Option<Cover>,
    pub decorations: Vec<Glyph>,
    pub links: Vec<BookLink>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pending_links: Option<Vec<PendingBookLink>>,
    /// True for a folded page with the exposed half of the rail on the right.
    pub verso: bool,
}

impl BookPreview {
    pub(super) fn new(part: BookPart, page: Option<Page>, progress: LayoutProgress) -> Self {
        Self {
            part,
            paper: BodyPaper::None,
            page,
            progress,
            cover: None,
            decorations: Vec::new(),
            links: Vec::new(),
            pending_links: None,
            verso: false,
        }
    }

    pub fn cover(cover: Option<&Cover>, index: usize) -> Self {
        let count = usize::from(cover.is_some());
        let mut view = Self::new(
            BookPart::Cover,
            None,
            LayoutProgress {
                ready_pages: count,
                total_pages: Some(count),
            },
        );
        if let Some(cover) = cover.filter(|_| index == 0) {
            let page = cover.page();
            view.links.push(BookLink {
                x: 0.0,
                y: 0.0,
                width: page.width,
                height: page.height,
                part: BookPart::Contents,
                index: 0,
            });
            view.cover = Some(cover.clone());
            view.page = Some(page);
        }
        view
    }
}

struct Overview {
    /// Printable ordinal and label of each volume, including standalone roots.
    titles: Vec<(usize, String)>,
    /// Detail block to printed ordinal. Block zero is the contents heading.
    /// Standalone volumes occur only on the overview, leaving gaps here.
    ordinals: Vec<usize>,
}

/// Reuse within one unchanged session. Discard on edit, undo, reconfigure
/// or changed book options. No expanded body or contents pages are cached.
/// Contents block zero is the heading; every other block is the one-based
/// printable outline ordinal, even when repeated on a volume overview.
pub struct BookPlan {
    layout: LayoutOptions,
    leaf_breaks: bool,
    pub(super) paper: BodyPaper,
    blocks: usize,
    running_title: String,
    pub(super) cover: Option<Cover>,
    contents: LayoutSession,
    targets: Vec<SourcePosition>,
    overview: Option<Overview>,
}

impl BookPlan {
    pub fn new(session: &LayoutSession, options: &BookOptions) -> Result<Self> {
        let document = session.document();
        let slip = automatic_slip(document);
        let cover = options
            .cover
            .then(|| Cover::new(&slip, options))
            .transpose()?;
        let layout = session.options();
        let columns = usize::from(layout.columns);
        let mut entries = session.outline();
        entries.retain(|e| !e.bookmark_only);
        let sections = entries.iter().filter(|e| e.level == 1).count();
        let mut overview = (layout.smart
            && entries.len() > 2 * columns
            && entries.first().is_some_and(|e| e.level == 1)
            && (2..columns).contains(&sections)
            // The optional overview has a single page and one split link per
            // volume. Use the ordinary wrapping index if a name cannot fit.
            && entries.iter().filter(|e| e.level == 1).all(|e| {
                letters(&e.title, 0, 0.0, 114.0, 28.0).all(|g| g.y + g.advance <= 586.0)
            })
            && (session.note_pairs() > 0 || session.has_poetry()))
        .then(|| Overview {
            titles: Vec::with_capacity(sections),
            ordinals: vec![0],
        });
        let mut targets = Vec::with_capacity(entries.len());
        let mut blocks = vec![Block::paragraph("　目錄")];
        let mut entries = entries.into_iter().peekable();
        while let Some(entry) = entries.next() {
            targets.push(SourcePosition {
                block: entry.block,
                byte: entry.byte,
            });
            if let Some(overview) = &mut overview {
                if entry.level == 1 {
                    overview.titles.push((targets.len(), entry.title.clone()));
                    if entries.peek().is_none_or(|next| next.level == 1) {
                        continue;
                    }
                }
                overview.ordinals.push(targets.len());
            }
            blocks.push(match entry.level {
                1 if overview.is_some() => Block::heading(1, entry.title),
                1 => Block::paragraph(entry.title),
                level => {
                    let indent = "　".repeat(usize::from(level));
                    Block::heading(level, format!("{indent}{}", entry.title))
                }
            });
        }
        if targets.is_empty() {
            targets.push(SourcePosition::default());
            blocks.push(Block::paragraph(title(session)));
        }
        let contents = LayoutSession::new_contents(
            Document {
                blocks,
                ..Default::default()
            },
            layout,
        )?;
        Ok(Self {
            layout,
            leaf_breaks: session.has_leaf_breaks(),
            paper: options.paper,
            blocks: document.blocks.len(),
            running_title: slip.title,
            cover,
            contents,
            targets,
            overview,
        })
    }

    pub(super) fn cover_pages(&self) -> usize {
        usize::from(self.cover.is_some())
    }

    pub(super) fn contents_pages(&mut self, control: &ExportControl) -> Result<usize> {
        if let Some(total) = self.contents.progress().total_pages {
            return Ok(total);
        }

        // Advancing to the last source byte measures only contents boundaries.
        let block = self.contents.document().blocks.len() - 1;
        let text = &self.contents.document().blocks[block].text;
        let byte = text.char_indices().next_back().unwrap().0;
        Ok(self
            .contents
            .locate_with(SourcePosition { block, byte }, || control.check())?
            + 1)
    }

    /// Resolve physical parity before a source lookup, not after fetching a
    /// page. A different cover never changes the number of preceding faces.
    pub fn align_body(&mut self, session: &mut LayoutSession) -> Result<()> {
        self.align_body_with(session, &ExportControl::default())
    }

    fn align_body_with(
        &mut self,
        session: &mut LayoutSession,
        control: &ExportControl,
    ) -> Result<()> {
        if self.leaf_breaks {
            session.set_first_verso(self.contents_pages(control)? % 2 == 1);
        }
        Ok(())
    }

    fn contents_position(&self, ordinal: usize) -> Option<SourcePosition> {
        if ordinal == 0 {
            return None;
        }
        let block = match &self.overview {
            Some(overview) => overview.ordinals.binary_search(&ordinal).ok()?,
            None => ordinal,
        };
        Some(SourcePosition { block, byte: 0 })
    }

    fn contents_section(&self, index: usize) -> Result<&str> {
        if let Some(overview) = &self.overview {
            for (ordinal, title) in overview.titles.iter().rev() {
                if let Some(at) = self.contents_position(*ordinal) {
                    if self
                        .contents
                        .locate_if_ready(at)?
                        .is_some_and(|p| p <= index)
                    {
                        return Ok(title);
                    }
                }
            }
        }
        Ok("目錄")
    }

    pub fn page(
        &mut self,
        session: &mut LayoutSession,
        part: BookPart,
        index: usize,
    ) -> Result<BookPreview> {
        self.preview(session, part, index, false)
    }

    /// Deferred contents only consult already measured body pages. Resolve a
    /// pending target with `session.locate` on activation, then request it again.
    pub fn preview(
        &mut self,
        session: &mut LayoutSession,
        part: BookPart,
        index: usize,
        defer_targets: bool,
    ) -> Result<BookPreview> {
        self.page_with_control(
            session,
            part,
            index,
            defer_targets,
            &ExportControl::default(),
        )
    }

    pub(super) fn page_with_control(
        &mut self,
        session: &mut LayoutSession,
        part: BookPart,
        index: usize,
        defer_targets: bool,
        control: &ExportControl,
    ) -> Result<BookPreview> {
        if self.layout != session.options() || self.blocks != session.document().blocks.len() {
            return Err(ExportError::Invalid("正文或排版参数已改变，请重建成书预览"));
        }
        self.align_body_with(session, control)?;
        let mut preview = match part {
            BookPart::Cover => return Ok(BookPreview::cover(self.cover.as_ref(), index)),
            BookPart::Contents => {
                let mut view =
                    BookPreview::new(part, self.contents.page(index), self.contents.progress());
                view.pending_links = defer_targets.then(Vec::new);
                self.contents_columns(session, &mut view, control)?;
                view.progress = self.contents.progress();
                view
            }
            BookPart::Body => BookPreview::new(part, session.page(index), session.progress()),
        };
        let Some(page) = &mut preview.page else {
            return Ok(preview);
        };
        preview.paper = self.paper;
        let folded = self.layout.half_rail;
        // A cover is separate. The last recto of the index may be the first
        // leaf of the body. Translate only the column origins, never the text.
        let position = if folded && part == BookPart::Body {
            self.contents_pages(control)? + index
        } else {
            index
        };
        let verso = folded && position % 2 == 1;
        preview.verso = verso;
        if folded && position % 2 != index % 2 {
            let shift = if verso { 53.5 } else { -53.5 };
            page.shift_columns(shift);
        }

        let mut back = 0;
        let (section, layer) = if part == BookPart::Body {
            preview.decorations.extend(plate_captions(page));
            let end = session
                .page_start(index + 1)
                .ok_or(ExportError::Invalid("缺少正文页界"))?;
            let ordinal = self.targets.partition_point(|&target| {
                target < end || (session.standalone_plate(index) && target == end)
            });
            if let Some(at) = self.contents_position(ordinal) {
                back = self.contents.locate(at)?;
            }
            if verso && index == 0 {
                (self.contents_section(position - 1)?.into(), None)
            } else if verso {
                let recto = session.page(index - 1).unwrap();
                session.rail(&recto)
            } else {
                session.rail(page)
            }
        } else {
            (
                self.contents_section(index - usize::from(verso))?.into(),
                None,
            )
        };
        let (center, x, width) = if !folded {
            (49.75, 27.0, 45.0)
        } else if verso {
            (page.width, page.width - 22.75, 22.75)
        } else {
            (0.0, 0.0, 22.75)
        };
        let folio = if folded { position / 2 + 1 } else { index + 1 };
        rail_titles(
            &mut preview.decorations,
            self.layout,
            &self.running_title,
            &section,
            center,
        );
        if let Some(label) = layer {
            preview
                .decorations
                .extend(letters(label, 3, center, 466.0, 13.0).map(|mut g| {
                    g.vermilion = true;
                    g
                }));
        }
        inscription(
            &mut preview.decorations,
            &number(folio),
            2,
            center,
            516.0,
            13.0,
            74.0,
        );
        for (y, height, index) in [(155.0, 183.0, 0), (338.0, 285.0, back)] {
            preview.links.push(BookLink {
                x,
                y,
                width,
                height,
                part: BookPart::Contents,
                index,
            });
        }
        Ok(preview)
    }

    fn contents_columns(
        &mut self,
        session: &mut LayoutSession,
        preview: &mut BookPreview,
        control: &ExportControl,
    ) -> Result<()> {
        let Some(page) = &mut preview.page else {
            return Ok(());
        };
        let step = 451.0 / f32::from(self.layout.columns);
        let right = match (self.layout.half_rail, page.index % 2) {
            (false, _) => 523.5,
            (true, 0) => 473.75,
            _ => 527.25,
        };
        let center = |column: u16| right - (f32::from(column) + 0.5) * step;
        let front = self.overview.as_ref().filter(|_| page.index == 0);
        if let Some(overview) = front {
            for (i, (ordinal, title)) in overview.titles.iter().enumerate() {
                let column = (i + 1) as u16;
                page.glyphs
                    .extend(letters(title, *ordinal, center(column), 114.0, 28.0).map(
                        |mut glyph| {
                            glyph.column = column;
                            glyph
                        },
                    ));
            }
        }
        for column in page.glyphs.chunk_by_mut(|a, b| a.column == b.column) {
            let block = column[0].source.block;
            if block == 0 {
                continue;
            }
            let entry = if let Some(details) = self.overview.as_ref().filter(|_| page.index > 0) {
                let ordinal = details.ordinals[block];
                for glyph in &mut *column {
                    glyph.source.block = ordinal;
                }
                ordinal
            } else {
                block
            };
            let target = self.targets[entry - 1];
            let center = center(column[0].column);
            let width = step - 1.0;
            let x = center - width / 2.0;
            let (y, height) = if let Some(at) = front.and_then(|_| self.contents_position(entry)) {
                preview.links.push(BookLink {
                    x,
                    y: 56.0,
                    width,
                    height: 530.0,
                    part: BookPart::Contents,
                    index: self.contents.locate(at)?,
                });
                (586.0, 136.0)
            } else {
                (56.0, 666.0)
            };
            let index = if let Some(pending) = &mut preview.pending_links {
                let known = session.locate_if_ready(target)?;
                if known.is_none() {
                    pending.push(PendingBookLink {
                        x,
                        y,
                        width,
                        height,
                        target,
                    });
                }
                known
            } else {
                Some(session.locate_with(target, || control.check())?)
            };
            if let Some(index) = index {
                preview.links.push(BookLink {
                    x,
                    y,
                    width,
                    height,
                    part: BookPart::Body,
                    index,
                });
            }
            // Wrapped entries link from every column but carry one body page
            // number, on the final column only. Never shrink the source page.
            if front.is_none()
                && column.last().unwrap().source.end
                    != self.contents.document().blocks[block].text.len()
            {
                continue;
            }
            let label = index.map_or_else(|| "待排".to_owned(), |i| number(i + 1));
            let size = (100.0 / (label.chars().count() as f32 * 1.035)).min(16.0);
            preview
                .decorations
                .extend(letters(&label, entry, center, 611.0, size).map(|mut g| {
                    // Keep small red numerals on the same half-point grid in PDF and SVG.
                    g.y = (g.y * 2.0).round() / 2.0;
                    g.vermilion = true;
                    g
                }));
        }
        Ok(())
    }
}

pub(super) fn number(n: usize) -> String {
    const DIGITS: [char; 10] = ['〇', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
    if (10..100).contains(&n) {
        let mut s = String::new();
        if n >= 20 {
            s.push(DIGITS[n / 10]);
        }
        s.push('十');
        if n % 10 != 0 {
            s.push(DIGITS[n % 10]);
        }
        s
    } else {
        n.to_string()
            .bytes()
            .map(|b| DIGITS[usize::from(b - b'0')])
            .collect()
    }
}

#[test]
fn contents_keep_the_same_size_and_pitch_across_column_and_page_breaks() {
    for (level, capacity) in [(1, 17), (2, 15)] {
        let doc = Document {
            blocks: [1, capacity, capacity + 1, 64]
                .map(|n| Block::heading(level, "嶺".repeat(n)))
                .into(),
            ..Default::default()
        };
        let mut session = LayoutSession::new(
            doc,
            LayoutOptions {
                columns: 2,
                ..Default::default()
            },
        )
        .unwrap();
        let mut plan = BookPlan::new(&session, &BookOptions::default()).unwrap();
        let mut sizes = Vec::new();
        let mut columns = [0; 4];
        let mut labels = [0; 4];
        for index in 0.. {
            let view = plan.page(&mut session, BookPart::Contents, index).unwrap();
            let Some(page) = view.page else { break };
            for group in page.glyphs.chunk_by(|a, b| a.column == b.column) {
                let first = &group[0];
                let Some(entry) = first.source.block.checked_sub(1) else {
                    continue;
                };
                columns[entry] += 1;
                assert!(group.iter().all(|g| g.y + g.advance <= 595.001));
                sizes.extend(
                    group
                        .iter()
                        .filter(|g| g.text == "嶺")
                        .map(|g| (g.font_size, g.advance)),
                );
                let target = session.locate(plan.targets[entry]).unwrap();
                assert!(view.links.iter().any(|l| l.part == BookPart::Body
                    && l.index == target
                    && (l.x..l.x + l.width).contains(&first.x)));
                let label: String = view
                    .decorations
                    .iter()
                    .filter(|g| g.vermilion && g.x == first.x)
                    .map(|g| g.text.as_str())
                    .collect();
                if !label.is_empty() {
                    assert_eq!(label, number(target + 1));
                    assert_eq!(
                        group.last().unwrap().source.end,
                        plan.contents.document().blocks[entry + 1].text.len()
                    );
                    labels[entry] += 1;
                }
            }
        }
        assert_eq!(sizes.len(), 2 * capacity + 66);
        assert!(sizes.iter().all(|s| s == &sizes[0]));
        assert_eq!(columns, [1, 1, 2, 4]);
        assert_eq!(labels, [1; 4]);
    }
}

#[test]
fn wrapped_contents_link_every_column_but_label_only_the_last() {
    let doc = Document {
        blocks: vec![Block::heading(1, "山".repeat(62)), Block::paragraph("水。")],
        ..Default::default()
    };
    let mut session = LayoutSession::new(
        doc,
        LayoutOptions {
            columns: 2,
            ..Default::default()
        },
    )
    .unwrap();
    let mut plan = BookPlan::new(&session, &BookOptions::default()).unwrap();
    let mut hits = 0;
    let mut labels = String::new();
    for index in 0.. {
        let view = plan
            .preview(&mut session, BookPart::Contents, index, true)
            .unwrap();
        let pending = view.pending_links.unwrap();
        let Some(page) = view.page else {
            assert!(pending.is_empty());
            break;
        };
        let columns = page
            .glyphs
            .chunk_by(|a, b| a.column == b.column)
            .filter(|column| column[0].source.block != 0);
        assert_eq!(columns.count(), pending.len());
        assert!(pending
            .iter()
            .all(|p| p.target == SourcePosition::default()));
        hits += pending.len();
        labels.extend(
            view.decorations
                .iter()
                .filter(|g| g.vermilion)
                .map(|g| g.text.as_str()),
        );
    }
    assert!(hits > 2);
    assert_eq!(labels, "待排");
    assert_eq!(session.progress().ready_pages, 0);
    let exact = plan.page(&mut session, BookPart::Contents, 0).unwrap();
    assert!(exact.pending_links.is_none());
    assert_eq!(exact.links[0].part, BookPart::Body);
    assert_eq!(exact.links[0].index, 0);
    assert_eq!(session.progress().ready_pages, 1);
}

#[test]
fn folded_volume_index_keeps_wrapped_titles_and_standalone_roots_addressable() {
    let long = "𠀀\u{e0100}".repeat(140);
    let doc = Document {
        blocks: vec![
            Block::heading(1, "同卷"),
            Block::heading(2, &long),
            Block::paragraph("風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。"),
            Block::heading(2, "末篇"),
            Block::heading(1, "獨卷"),
            Block::paragraph("單篇。"),
            Block::heading(1, "同卷"),
            Block::heading(2, "甲"),
            Block::heading(2, "乙"),
            Block::heading(2, "丙"),
            Block::heading(2, "丁"),
        ],
        ..Default::default()
    };
    let options = LayoutOptions {
        half_rail: true,
        columns: 4,
        ..Default::default()
    };
    let mut session = LayoutSession::new_with_chapter_flow(doc, options, true).unwrap();
    let book = BookOptions {
        paper: BodyPaper::Xuan,
        ..Default::default()
    };
    let mut plan = BookPlan::new(&session, &book).unwrap();
    let front = plan
        .preview(&mut session, BookPart::Contents, 0, true)
        .unwrap();
    assert_eq!(front.paper, book.paper);
    let pending = front.pending_links.unwrap();
    assert_eq!(
        front.links.iter().map(|l| l.index).collect::<Vec<_>>(),
        [1, 4, 0, 0]
    );
    assert_eq!(
        pending.iter().map(|l| l.target.block).collect::<Vec<_>>(),
        [0, 4, 6]
    );
    assert_eq!((pending[1].y, pending[1].height), (56., 666.));
    let mut ordinals = Vec::new();
    let mut wrapped = String::new();
    for index in 1..=5 {
        let view = plan
            .preview(&mut session, BookPart::Contents, index, true)
            .unwrap();
        assert_eq!(view.paper, book.paper);
        let page = view.page.unwrap();
        let mut links = view.pending_links.unwrap().into_iter();
        for column in page.glyphs.chunk_by(|a, b| a.column == b.column) {
            let link = links.next().unwrap();
            let block = column[0].source.block;
            assert_eq!(link.target.block, [0, 1, 3, 4, 6, 7, 8, 9, 10][block - 1]);
            ordinals.push(block);
            if block == 2 {
                for g in column {
                    assert_eq!(g.font_size, 28.0);
                    assert_eq!(g.source.start, wrapped.len());
                    wrapped.push_str(&g.text);
                }
            }
        }
        assert!(links.next().is_none());
    }
    assert_eq!(ordinals, [1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 5, 6, 7, 8, 9]);
    assert_eq!(wrapped, format!("　　{long}"));
    assert_eq!(session.progress().ready_pages, 0);
    let first = plan.page(&mut session, BookPart::Body, 0).unwrap();
    assert_eq!(first.paper, book.paper);
    assert!(!first.verso);
    let section: String = first
        .decorations
        .iter()
        .filter(|g| g.source.block == 1)
        .map(|g| g.text.as_str())
        .collect();
    assert_eq!(section, "同卷");
    for (target, back) in [
        (pending[1].target, 0),
        (pending[2].target, 4),
        (SourcePosition { block: 10, byte: 0 }, 5),
    ] {
        let index = session.locate(target).unwrap();
        let body = plan.page(&mut session, BookPart::Body, index).unwrap();
        assert_eq!(body.links[1].index, back);
    }
}

#[test]
fn overview_requires_current_evidence_and_room_for_every_volume() {
    let mut blocks: Vec<_> = [1, 2, 2, 2, 1, 2, 2]
        .map(|level| Block::heading(level, "同題"))
        .into();
    blocks.push(Block::paragraph("孤注[1]。"));
    blocks.push(Block {
        kind: moye_model::BlockKind::Verse,
        ..Block::paragraph("溪水清。")
    });
    let mut session = LayoutSession::new(
        Document {
            blocks,
            ..Default::default()
        },
        LayoutOptions::default(),
    )
    .unwrap();
    let grouped = |s: &mut LayoutSession| {
        BookPlan::new(s, &BookOptions::default())
            .unwrap()
            .preview(s, BookPart::Contents, 0, true)
            .unwrap()
            .links
            .iter()
            .any(|l| l.part == BookPart::Contents && l.index > 0)
    };
    for (columns, smart, expected) in [(2, true, false), (3, false, false), (3, true, true)] {
        session
            .reconfigure(LayoutOptions {
                columns,
                smart,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(grouped(&mut session), expected);
        assert_eq!(session.progress().ready_pages, 0);
    }
    let index = session
        .locate(SourcePosition { block: 8, byte: 0 })
        .unwrap();
    let column = session.page(index).unwrap().glyphs.last().unwrap().column;
    session.remove(index, Some(column)).unwrap();
    assert!(!grouped(&mut session));
    session.undo().unwrap();
    assert!(grouped(&mut session));
    let mut document = session.document().clone();
    document.blocks[0].text = "山".repeat(18);
    let mut session = LayoutSession::new(document, session.options()).unwrap();
    assert!(!grouped(&mut session));
}
