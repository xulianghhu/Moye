//! A layout session owns one document and retains page boundaries, not a book
//! of expanded glyphs. Preview, navigation and export use the same page path.

mod annotation;
mod edit;
mod flow;
mod grid;
mod illustrations;
mod markup;
mod names;
mod notes;
mod proof;
mod rules;
mod source;
mod study;
#[cfg(test)]
mod tests;
mod typography;

use flow::{Column, Plan};
pub use markup::volume_heading;
use moye_model::{
    BlockKind, Document, FlowSettings, LayoutOptions, LayoutProgress, NoteAnchor, Page,
    SourcePosition, StartRule,
};
use std::cell::OnceCell;
use std::fmt;
use std::ops::Range;
use study::{Context, Layer};
use typography::{Style, BODY};

#[derive(Debug, PartialEq, Eq)]
pub enum LayoutError {
    EmptyDocument,
    InvalidBlock(usize),
    InvalidCopyrightRanges,
    NoVisibleContent,
    InvalidOptions,
    InvalidSource,
    InvalidName,
    InvalidAnnotation,
    AnnotationConflict,
    InvalidCorrection,
    InvalidIllustration,
    InvalidImage,
    ImageLimit,
    StaleSelection,
    ProtectedMarker,
    PartialName,
    InvalidFlow,
    PartialFlow,
    EmptyCanon,
    HiddenSource,
    SourceMismatch,
    InvalidPage,
    EmptyFace,
    InvalidPageRange,
    InvalidColumn,
    WouldEmptyDocument,
    NothingToUndo,
    NothingToRestore,
}

impl fmt::Display for LayoutError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyDocument => f.write_str("文档没有可排版的段落"),
            Self::InvalidBlock(i) => write!(f, "段落 {i} 的文字或标题层级无效"),
            Self::InvalidCopyrightRanges => f.write_str("独立版权单元的段落范围无效"),
            Self::NoVisibleContent => f.write_str("跳过独立版权页后没有可排版的文字，请关闭此选项"),
            Self::InvalidOptions => f.write_str("栏数、字号、栏宽、天头地脚、刻本行格或版框无效"),
            Self::InvalidSource => f.write_str("原文位置必须指向段落内的 UTF-8 字符起点"),
            Self::InvalidIllustration => f.write_str("原叶或图版的锚点、卷叶、图题、栏数或资源无效"),
            Self::InvalidImage => f.write_str("图像损坏或格式不符，请选择 PNG、JPEG 静态图片"),
            Self::ImageLimit => f.write_str("图版超限：单图 12 MiB、长边 8192、1200 万像素，整书最多 128 图、含撤销资源共 64 MiB"),
            Self::InvalidName => {
                f.write_str("请在同一段内选取完整的人名或地名，不含空格、标点或注号")
            }
            Self::InvalidAnnotation => {
                f.write_str("请选择完整的原文，眉批限 32 字、总评限 64 字，均须为非空单行文字")
            }
            Self::AnnotationConflict => {
                f.write_str("选区跨越已有评点边界，请分别选取或先移除原评点")
            }
            Self::InvalidCorrection => f.write_str(
                "请选取完整的字，替换为不同的单行文字（最多 128 个字素），不能与相邻字合并",
            ),
            Self::StaleSelection => f.write_str("所选原文已改变，请重新选字"),
            Self::ProtectedMarker => f.write_str("不能改写有链接的注号，请在注号前后分别选字"),
            Self::PartialName => f.write_str("变长改字时请将已标线的专名与其余文字分开校改"),
            Self::InvalidFlow => f.write_str("行款或分层位置无效，标题不能设为经、注、疏"),
            Self::PartialFlow => f.write_str("变长校改跨越了行款起点，请在起点前后分别改字"),
            Self::EmptyCanon => {
                f.write_str("隐藏注疏后没有可排版的文字，请保留经文或切回经注疏合读")
            }
            Self::HiddenSource => f.write_str("此处原文已在当前排版中隐藏"),
            Self::SourceMismatch => {
                f.write_str("简转繁无法与原文逐字对应，未更改文稿，请关闭简转繁后重试")
            }
            Self::InvalidPage => f.write_str("要删除的页面不存在"),
            Self::EmptyFace => f.write_str("空面没有可删除的正文，请调整下一面的行款"),
            Self::InvalidPageRange => f.write_str("请指定至少一个从小到大的正文页码范围"),
            Self::InvalidColumn => f.write_str("该页没有要删除的栏"),
            Self::WouldEmptyDocument => f.write_str("不能删除全部正文"),
            Self::NothingToUndo => f.write_str("没有可撤销的操作"),
            Self::NothingToRestore => f.write_str("没有需要恢复的正文"),
        }
    }
}

impl std::error::Error for LayoutError {}

fn validate_options(options: LayoutOptions) -> Result<(), LayoutError> {
    if !(1..=16).contains(&options.columns)
        || !(12.0..=36.0).contains(&options.font_size)
        || options.font_size * f32::from(options.columns) > 451.0
        || !(50..=100).contains(&options.top_margin)
        || !(50..=100).contains(&options.bottom_margin)
        || !matches!(options.grid_rows, 0 | 10..=46)
        || options.single_frame && options.side_double
    {
        return Err(LayoutError::InvalidOptions);
    }
    Ok(())
}

/// First visible sample on a body page, in printable document coordinates.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SamplePage {
    pub index: usize,
    pub source: SourcePosition,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SamplePages {
    pub checked_pages: usize,
    pub notes: Option<SamplePage>,
    pub gloss: Option<SamplePage>,
    pub poetry: Option<SamplePage>,
}

pub struct LayoutSession {
    document: Document,
    source: Option<source::Source>,
    source_s2t: bool,
    // Parallel to the edited manuscript only for imports with identified units.
    // Zero denotes ordinary text. Adjacent units keep distinct positive IDs.
    copyright_units: Vec<usize>,
    options: LayoutOptions,
    chapter_flow: bool,
    contents: bool,
    has_subheadings: bool,
    starts: Vec<SourcePosition>,
    samples: SamplePages,
    blocks: Vec<Context>,
    rail_sections: OnceCell<Vec<usize>>,
    note_anchors: Vec<NoteAnchor>,
    notes: notes::Notes,
    names: names::Names,
    flow: FlowSettings,
    starts_in_print: Vec<(SourcePosition, StartRule)>,
    first_verso: bool,
    annotations: annotation::Annotations,
    illustrations: illustrations::Illustrations,
    edits: edit::Edits,
}

impl LayoutSession {
    /// Isolate trial pagination and visibility changes from the editor. Only
    /// immutable image bytes are shared; the undo log stays with its owner.
    pub fn preview_copy(&self) -> Result<Self, LayoutError> {
        let mut preview = Self::new_imported_with_notes(
            self.source_document().clone(),
            self.options,
            self.chapter_flow,
            self.copyright_ranges(),
            self.source_s2t,
            self.note_anchors.clone(),
        )?;
        if self.flow != FlowSettings::default() {
            preview.load_flow_settings(self.flow.clone())?;
        }
        preview.names.0.clone_from(&self.names.0);
        preview.load_annotations(self.annotations().to_vec())?;
        preview.show_annotations(self.annotations_visible());
        preview.illustrations = self.illustrations.clone();
        preview.reset_pagination();
        Ok(preview)
    }

    pub fn new(document: Document, options: LayoutOptions) -> Result<Self, LayoutError> {
        Self::new_with_chapter_flow(document, options, false)
    }

    /// Display titles have already been classified and converted. Each is
    /// independent of the next; only a level-one heading starts a new page.
    pub fn new_contents(document: Document, options: LayoutOptions) -> Result<Self, LayoutError> {
        let mut session = Self::new(
            document,
            LayoutOptions {
                smart: false,
                traditional: false,
                punctuation: match options.punctuation {
                    moye_model::Punctuation::Plain => moye_model::Punctuation::Original,
                    other => other,
                },
                ..options
            },
        )?;
        session.contents = true;
        Ok(session)
    }

    /// Opt into continuous top-level articles for flat collections. The
    /// original constructor preserves an explicit page break at every H1.
    pub fn new_with_chapter_flow(
        document: Document,
        options: LayoutOptions,
        chapter_flow: bool,
    ) -> Result<Self, LayoutError> {
        Self::new_with_copyright_ranges(document, options, chapter_flow, Vec::new())
    }

    /// Each range denotes one independent unit in the final imported blocks,
    /// in ascending order. Never infer a unit from a match in body text.
    pub fn new_with_copyright_ranges(
        document: Document,
        options: LayoutOptions,
        chapter_flow: bool,
        ranges: Vec<Range<usize>>,
    ) -> Result<Self, LayoutError> {
        Self::new_imported(document, options, chapter_flow, ranges, false)
    }

    /// `source_s2t` describes the imported spelling, not the user's preference.
    /// Set it only for a verified, previously converted printing.
    pub fn new_imported(
        document: Document,
        options: LayoutOptions,
        chapter_flow: bool,
        ranges: Vec<Range<usize>>,
        source_s2t: bool,
    ) -> Result<Self, LayoutError> {
        Self::new_imported_with_notes(
            document,
            options,
            chapter_flow,
            ranges,
            source_s2t,
            Vec::new(),
        )
    }

    /// Note anchors are sorted, non-overlapping ranges in the editable source.
    pub fn new_imported_with_notes(
        document: Document,
        options: LayoutOptions,
        chapter_flow: bool,
        ranges: Vec<Range<usize>>,
        source_s2t: bool,
        note_anchors: Vec<NoteAnchor>,
    ) -> Result<Self, LayoutError> {
        validate_options(options)?;
        if document.blocks.is_empty() {
            return Err(LayoutError::EmptyDocument);
        }
        for (i, b) in document.blocks.iter().enumerate() {
            let valid_level = match b.kind {
                BlockKind::Heading => (1..=6).contains(&b.level),
                _ => b.level == 0,
            };
            if !valid_level || b.text.trim_start().is_empty() || b.text.contains(['\r', '\n']) {
                return Err(LayoutError::InvalidBlock(i));
            }
        }
        let mut last = (0, 0);
        for anchor in &note_anchors {
            let span = anchor.source;
            if (span.block, span.start) < last
                || document
                    .blocks
                    .get(span.block)
                    .and_then(|b| b.text.get(span.start..span.end))
                    .is_none_or(|s| moye_model::note_markers(s).next() != Some(0..s.len()))
            {
                return Err(LayoutError::InvalidSource);
            }
            last = (span.block, span.end);
        }
        let mut copyright_units = Vec::new();
        if !ranges.is_empty() {
            copyright_units.resize(document.blocks.len(), 0);
            let mut end = 0;
            for (id, range) in ranges.into_iter().enumerate() {
                if range.start < end || range.is_empty() || range.end > document.blocks.len() {
                    return Err(LayoutError::InvalidCopyrightRanges);
                }
                end = range.end;
                copyright_units[range].fill(id + 1);
            }
        }
        let mut session = Self {
            blocks: Vec::with_capacity(document.blocks.len()),
            document,
            source: None,
            source_s2t,
            copyright_units,
            options,
            chapter_flow,
            contents: false,
            has_subheadings: false,
            starts: vec![SourcePosition::default()],
            samples: SamplePages::default(),
            rail_sections: OnceCell::new(),
            note_anchors,
            notes: notes::Notes::default(),
            names: names::Names::default(),
            flow: FlowSettings::default(),
            starts_in_print: Vec::new(),
            first_verso: false,
            annotations: annotation::Annotations::default(),
            illustrations: illustrations::Illustrations::default(),
            edits: edit::Edits::default(),
        };
        session.prepare(options)?;
        Ok(session)
    }

    fn reset_pagination(&mut self) {
        self.starts.truncate(1);
        self.illustrations.standalone_pages.clear();
        self.samples = SamplePages::default();
        self.rail_sections.take();
    }

    fn reindex(&mut self) {
        self.annotations.ends.take();
        self.reset_pagination();
        let study = self.study();
        study::index(&self.document, &mut self.blocks, study);
        self.has_subheadings = self.blocks.iter().any(|b| b.level > 1);
        self.notes = if self.options.smart {
            notes::Notes::scan(self)
        } else {
            notes::Notes::default()
        };
        if study {
            study::classify(&self.document, &mut self.blocks, &self.notes);
        }
        self.index_flow();
    }

    fn study(&self) -> bool {
        self.chapter_flow && self.options.smart
    }

    pub fn chapter_flow(&self) -> bool {
        self.chapter_flow
    }

    /// Check the current printing without advancing page boundaries or
    /// retaining plans for unread paragraphs.
    pub fn has_poetry(&self) -> bool {
        self.blocks
            .iter()
            .enumerate()
            .any(|(i, context)| match context.layer {
                Layer::Verse | Layer::Lyric | Layer::RunningVerse => true,
                Layer::Plain if context.level == 0 => {
                    let kind = context
                        .plan
                        .get()
                        .map_or_else(|| Plan::new(self, i).style.kind, |plan| plan.style.kind);
                    matches!(kind, BlockKind::Verse | BlockKind::Lyric)
                }
                _ => false,
            })
    }

    /// The current printable document. Page and outline positions address this text.
    pub fn document(&self) -> &Document {
        &self.document
    }

    pub fn options(&self) -> LayoutOptions {
        self.options
    }

    pub fn reconfigure(&mut self, options: LayoutOptions) -> Result<(), LayoutError> {
        validate_options(options)?;
        if options.traditional != self.options.traditional
            || (!self.copyright_units.is_empty()
                && options.omit_copyright != self.options.omit_copyright)
        {
            self.prepare(options)?;
        } else if options.smart != self.options.smart {
            self.options = options;
            self.reindex();
        } else if options != self.options {
            self.options = options;
            self.reset_pagination();
            for block in &mut self.blocks {
                block.plan.take();
            }
        }
        Ok(())
    }

    pub fn progress(&self) -> LayoutProgress {
        let ready_pages = self.starts.len() - 1;
        let done = self.starts[ready_pages].block == self.document.blocks.len();
        LayoutProgress {
            ready_pages,
            total_pages: done.then_some(ready_pages),
        }
    }

    /// Include measured pages and probe at most the first eight body pages.
    /// The local cursor never publishes a boundary to navigation or progress.
    pub fn sample_pages(&mut self) -> SamplePages {
        let ready = self.starts.len() - 1;
        if !self.contents && self.samples.checked_pages == ready {
            let mut cursor = self.starts[ready];
            for index in ready..8 {
                if cursor.block == self.document.blocks.len() {
                    break;
                }
                cursor = self.compose(index, cursor, false).1;
            }
        }
        self.samples
    }

    /// Zero-based. Only advance through the requested page. A request past
    /// the last page returns None and makes the total known.
    pub fn page(&mut self, index: usize) -> Option<Page> {
        while self.starts.len() - 1 < index {
            self.advance(false)?;
        }
        if self.starts.len() - 1 == index {
            return self.advance(true);
        }
        let (page, end) = self.compose(index, self.starts[index], true);
        debug_assert_eq!(end, self.starts[index + 1]);
        Some(page)
    }

    fn advance(&mut self, render: bool) -> Option<Page> {
        let index = self.starts.len() - 1;
        if self.starts[index].block == self.document.blocks.len() {
            return None;
        }
        let (page, end) = self.compose(index, self.starts[index], render);
        debug_assert!(
            end > self.starts[index]
                || (end == self.starts[index]
                    && (self.leaf_gap(index, end) || self.standalone_plate(index)))
        );
        self.starts.push(end);
        Some(page)
    }

    pub fn pages(&mut self) -> impl Iterator<Item = Page> + '_ {
        (0..).map_while(|index| self.page(index))
    }

    /// Look up an anchor without advancing the page frontier. The last
    /// boundary starts an unmeasured page, so it is not itself ready.
    pub fn locate_if_ready(&self, source: SourcePosition) -> Result<Option<usize>, LayoutError> {
        let Some(block) = self.document.blocks.get(source.block) else {
            return Err(LayoutError::InvalidSource);
        };
        if source.byte >= block.text.len() || !block.text.is_char_boundary(source.byte) {
            return Err(LayoutError::InvalidSource);
        }
        let end = self.starts.partition_point(|&start| start <= source);
        Ok((end < self.starts.len()).then_some(end - 1))
    }

    pub fn locate(&mut self, source: SourcePosition) -> Result<usize, LayoutError> {
        self.locate_with(source, || Ok(()))
    }

    /// A distant contents or note target may require measuring many pages.
    /// Stop between pages without discarding any completed boundaries.
    pub fn locate_with<E: From<LayoutError>>(
        &mut self,
        source: SourcePosition,
        mut check: impl FnMut() -> Result<(), E>,
    ) -> Result<usize, E> {
        if let Some(index) = self.locate_if_ready(source)? {
            return Ok(index);
        }
        loop {
            check()?;
            let page = self.advance(false).ok_or(LayoutError::InvalidSource)?;
            if source < self.starts[page.index + 1] {
                return Ok(page.index);
            }
        }
    }

    fn plan(&self, block: usize) -> &Plan {
        self.blocks[block]
            .plan
            .get_or_init(|| Plan::new(self, block))
    }

    // The same column walk drives lookahead, skipped pages and actual glyphs.
    // Join runs geometrically; the source cursor always stays in the input.
    fn column(
        &self,
        mut source: SourcePosition,
        scratch: &mut Column,
        mut emit: impl FnMut(usize, BlockKind, Layer, &Column),
    ) -> SourcePosition {
        let mut initial = None;
        loop {
            let block = source.block;
            let context = &self.blocks[block];
            let text = &self.document.blocks[block].text;
            let plan = self.plan(block);
            let layer = context.layer_at(source.byte);
            let mut style = plan.style;
            let mut limit = text.len();
            if let Some(tail) = context.tail {
                if source.byte < tail.get() {
                    limit = tail.get();
                } else {
                    style = Style::editorial(layer, self.options, false);
                    if source.byte == tail.get() && initial.is_none() {
                        initial = Some(style.first);
                    }
                }
            }
            if let Some(next) = self.next_start(source) {
                limit = limit.min(next);
            }
            let rule = self.start_rule(source);
            if rule != StartRule::Auto {
                initial = None;
            }
            match rule {
                StartRule::Auto => {}
                StartRule::Lower => {
                    style.first = f32::from(self.options.top_margin) + 2.0 * self.body_pitch();
                    style.top = style.first;
                }
                _ => style.top = style.first,
            }
            let end = plan.column(&text[..limit], source.byte, style, layer, initial, scratch);
            if end == source.byte
                || (initial.is_some()
                    && source.byte == 0
                    && context.continuation
                    && layer == Layer::Notes
                    && end < limit)
            {
                return source;
            }
            emit(block, style.kind, layer, scratch);
            source.byte = end;
            if end < limit {
                return source;
            }
            if end == text.len() {
                source.block += 1;
                source.byte = 0;
            }
            let Some(next) = self.blocks.get(source.block) else {
                return source;
            };
            if self.start_rule(source) != StartRule::Auto
                || (source.byte == 0 && next.keep_next)
                || self.plate_before(source).is_some()
            {
                return source;
            }
            initial = match (layer, next.layer_at(source.byte)) {
                (Layer::Category, Layer::Title) => None,
                (_, Layer::Byline) => Some(scratch.bottom() + 24.0 * self.options.font_size / BODY),
                (Layer::RunningVerse, Layer::RunningVerse) if next.continuation => {
                    Some(scratch.bottom())
                }
                (Layer::Notes, Layer::Notes) if next.continuation => {
                    Some(scratch.bottom() + 1.1 * style.size)
                }
                _ => return source,
            };
        }
    }

    fn forces_page(&self, source: SourcePosition) -> bool {
        let block = &self.document.blocks[source.block];
        matches!(self.start_rule(source), StartRule::Page | StartRule::Leaf)
            || (source.byte == 0
                || self.blocks[source.block]
                    .tail
                    .is_some_and(|t| t.get() == source.byte))
                && block.kind == BlockKind::Heading
                && self.blocks[source.block].level == 1
                && (!self.chapter_flow
                    || self.has_subheadings
                    || markup::volume_heading(&block.text))
    }

    fn break_before(&self, source: SourcePosition, remaining: u16, scratch: &mut Column) -> bool {
        let blocks = &self.document.blocks;
        let block = source.block;
        let current = &blocks[block];
        let context = &self.blocks[block];
        if self.forces_page(source) {
            return true;
        }
        let layer = context.layer_at(source.byte);
        if source.byte != 0 && !context.tail.is_some_and(|at| at.get() == source.byte) {
            return false;
        }
        let heading = current.kind == BlockKind::Heading;
        if self.contents {
            return false;
        }
        if source.byte == 0 && block != 0 && self.blocks[block - 1].keep_next {
            return false;
        }
        if self.keep_break(source, remaining, scratch) {
            return true;
        }
        let advance = |at, scratch: &mut Column| self.column(at, scratch, |_, _, _, _| {});
        if remaining == 1 && layer.label().is_some() && !context.continuation {
            let end = advance(source, scratch);
            return self
                .blocks
                .get(end.block)
                .is_some_and(|c| c.layer_at(end.byte) == layer);
        }
        if !heading
            && (remaining > 1
                || context.continuation
                || (block > 0
                    && (blocks[block - 1].kind == BlockKind::Heading
                        || self.blocks[block - 1].layer == Layer::Byline)))
        {
            return false;
        }
        if heading && block + 1 == blocks.len() {
            return self.chapter_flow && remaining == 1;
        }
        let mut body = source;
        let mut room = remaining;
        if heading {
            loop {
                if room == 1 {
                    return true;
                }
                room -= 1;
                if !self.chapter_flow {
                    body.block += 1;
                    break;
                }
                body = advance(body, scratch);
                if body.byte == 0 {
                    break;
                }
            }
            while self
                .blocks
                .get(body.block)
                .is_some_and(|c| c.layer == Layer::Prelude)
            {
                if room == 1 {
                    return true;
                }
                body = advance(body, scratch);
                room -= 1;
            }
        }
        let Some(next) = blocks.get(body.block) else {
            return false;
        };
        if room != 1 || next.kind == BlockKind::Heading {
            return false;
        }
        // Probe at most two opening columns. Keep short works intact, but
        // allow the first column of a longer work to use the remaining slot.
        if layer == Layer::Work {
            let finished =
                |at: SourcePosition| self.blocks.get(at.block).is_none_or(|c| c.level > 0);
            let end = advance(body, scratch);
            return !finished(end) && finished(advance(end, scratch));
        }
        if next.text.len() > 2048
            || !matches!(
                self.plan(body.block).style.kind,
                BlockKind::Verse | BlockKind::Lyric
            )
        {
            return false;
        }
        let end = advance(body, scratch);
        if end.block == body.block {
            return advance(end, scratch).block != body.block;
        }
        self.study()
            && self.blocks.get(end.block).is_some_and(|c| {
                matches!(c.layer, Layer::Verse | Layer::Lyric)
                    && advance(end, scratch).block != end.block
            })
    }

    fn compose(
        &mut self,
        index: usize,
        mut source: SourcePosition,
        render: bool,
    ) -> (Page, SourcePosition) {
        let mut samples = self.samples;
        let check_samples = !self.contents && index == samples.checked_pages;
        let mut page = Page {
            index,
            width: 550.0,
            height: 778.0,
            glyphs: Vec::new(),
            plates: Vec::new(),
        };
        let step = 451.0 / f32::from(self.options.columns);
        let edge = match (self.options.half_rail, index % 2) {
            (false, _) => 523.5,
            (true, 0) => 473.75,
            (true, _) => 527.25,
        };
        let mut scratch = Column::default();
        let mut column = 0;
        while column < self.options.columns {
            // A blank verso and a standalone plate can precede the same text.
            // Once the plate has consumed the recto, neither may fire again.
            let after_plate = column == 0 && index > 0 && self.standalone_plate(index - 1);
            if source.block == self.document.blocks.len()
                || (column == 0 && !after_plate && self.leaf_gap(index, source))
            {
                break;
            }
            if column > 0 && self.break_before(source, self.options.columns - column, &mut scratch)
            {
                break;
            }
            if let Some(plate) = self.plate_before(source).filter(|_| !after_plate) {
                let standalone = plate.columns == 0 || plate.columns >= self.options.columns;
                let span = if standalone {
                    self.options.columns
                } else {
                    plate.columns
                };
                if column > 0 && column + span >= self.options.columns {
                    break;
                }
                if render {
                    page.plates
                        .push(self.position_plate(plate, column, span, edge, step));
                }
                if standalone {
                    self.illustrations.standalone_pages.insert(index);
                    break;
                }
                column += span;
            }
            source = self.column(source, &mut scratch, |block, kind, layer, cells| {
                if check_samples {
                    cells.record_samples(&mut samples, block, kind, layer);
                }
                if render {
                    let x = edge - (f32::from(column) + 0.5) * step;
                    page.glyphs.extend(cells.glyphs(
                        &self.document.blocks[block].text,
                        block,
                        kind,
                        column,
                        x,
                    ));
                }
            });
            column += 1;
        }
        if check_samples {
            samples.checked_pages += 1;
            self.samples = samples;
        }
        if render {
            self.mark_names(&mut page);
        }
        (page, source)
    }
}
