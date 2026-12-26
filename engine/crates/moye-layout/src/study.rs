//! Classify editorial structure without rewriting the manuscript. A heading,
//! its credit and a metrical run can share a column, but never a source range.

use crate::{
    flow::Plan,
    markup::{volume_heading, work_parts, Markup},
    notes::{Endpoint, Notes},
    typography::{couplets, genre, ideograph, meter, BODY, PITCH},
    LayoutSession,
};
use moye_model::{
    Block, BlockKind, Document, Glyph, Lane, OutlineEntry, Page, Punctuation, ReadingLayer, Stamp,
};
use std::{borrow::Cow, cell::OnceCell, num::NonZeroUsize};
use unicode_segmentation::UnicodeSegmentation;

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) enum Layer {
    #[default]
    Plain,
    Category,
    Title,
    Work,
    Byline,
    RunningVerse,
    Verse,
    Lyric,
    Cited,
    Prelude,
    Summary,
    Explanation,
    Review,
    Notes,
    Source,
}

impl Layer {
    pub fn label(self) -> Option<&'static str> {
        match self {
            Self::Prelude => Some("題序"),
            Self::Summary => Some("段意"),
            Self::Explanation => Some("說明"),
            Self::Review => Some("集評"),
            Self::Notes => Some("注釋"),
            _ => None,
        }
    }

    fn rail_label(self, kind: BlockKind) -> Option<&'static str> {
        match (self, kind) {
            (_, BlockKind::Verse) => Some("詩作"),
            (_, BlockKind::Lyric) => Some("詞作"),
            (Self::Source, _) => Some("出處"),
            (Self::Plain, BlockKind::Note) => Self::Notes.label(),
            _ => self.label(),
        }
    }

    fn explicit(s: &str) -> Option<Self> {
        if s.starts_with("——") || s.starts_with("原注：") {
            return Some(Self::Source);
        }
        let stem = s.strip_prefix(['【', '〔']).unwrap_or(s);
        let name = match stem.char_indices().nth(2) {
            Some((end, '：' | ':' | '】' | '〕')) => &stem[..end],
            None => stem,
            _ => return None,
        };
        match name {
            "題序" | "题序" | "小序" => Some(Self::Prelude),
            "段意" => Some(Self::Summary),
            "說明" | "说明" | "賞析" | "赏析" | "解說" | "解说" => {
                Some(Self::Explanation)
            }
            "集評" | "集评" | "評語" | "评语" => Some(Self::Review),
            "注釋" | "註釋" | "注释" => Some(Self::Notes),
            _ => None,
        }
    }
}

#[derive(Default)]
pub(super) struct Context {
    pub plan: OnceCell<Plan>,
    pub reading: ReadingLayer,
    pub keep_next: bool,
    pub genre: Option<BlockKind>,
    pub level: u8,
    pub layer: Layer,
    pub continuation: bool,
    // An inline byline, or the first definition following prose in this block.
    pub tail: Option<NonZeroUsize>,
}

impl Context {
    pub fn layer_at(&self, byte: usize) -> Layer {
        if self.tail.is_some_and(|at| byte >= at.get()) {
            if self.layer == Layer::Work {
                Layer::Byline
            } else {
                Layer::Notes
            }
        } else {
            self.layer
        }
    }

    fn stamp(&self, byte: usize) -> Option<&'static str> {
        if byte == 0 && !self.continuation || self.tail.is_some_and(|at| byte == at.get()) {
            self.layer_at(byte).label()
        } else {
            None
        }
    }
}

pub(super) fn index(document: &Document, contexts: &mut Vec<Context>, study: bool) {
    contexts.clear();
    let mut parent = None;
    let mut volume = false;
    for (i, block) in document.blocks.iter().enumerate() {
        let mut level = block.level;
        let mut layer = Layer::Plain;
        if block.kind == BlockKind::Heading {
            let title = block.text.as_str();
            let is_volume = study && volume_heading(title);
            let category = genre(title);
            let follows_category = study
                && i > 0
                && contexts[i - 1].level > 0
                && document.blocks[i - 1].text.chars().take(4).count() <= 3
                && genre(&document.blocks[i - 1].text).is_some();
            if is_volume {
                parent = None;
            } else if let Some(kind) = category {
                parent = Some((level, kind));
            } else if parent.is_some_and(|(rank, _)| {
                level <= rank && !(follows_category && level == rank && level < 6)
            }) || matches!(title, "跋" | "序" | "前言" | "後記" | "后记" | "索引")
                || title.starts_with("附錄")
                || title.starts_with("附录")
            {
                parent = None;
            }
            if study && volume && parent.is_none() && Imprint::parse(title).is_some() {
                level = level.max(2);
                layer = Layer::Work;
            } else if level == 1 {
                volume = is_volume;
            }
            if study && parent.is_some() && category.is_none() {
                layer = Layer::Title;
                if follows_category {
                    level = level.max(contexts[i - 1].level + 1);
                    contexts[i - 1].layer = Layer::Category;
                }
            }
        }
        contexts.push(Context {
            genre: parent.map(|(_, kind)| kind),
            layer,
            level,
            ..Default::default()
        });
    }
}

struct Imprint<'a> {
    volume: &'a str,
    number: &'a str,
    title: &'a str,
    author: &'a str,
}

impl<'a> Imprint<'a> {
    fn parse(text: &'a str) -> Option<Self> {
        let (volume, number, rest) = work_parts(text)?;
        for part in [volume, number] {
            let digits = part.chars().filter(|c| digit(*c).is_some()).count();
            if digits > 4 || digits != 0 && digits != part.chars().count() {
                return None;
            }
        }
        let (title, author) = rest.split_once('】')?;
        if title.trim().is_empty() || title.contains('【') {
            return None;
        }
        let trimmed = author.trim_start();
        if author.len() - trimmed.len() > 12 {
            return None;
        }
        let author = trimmed;
        if !author.is_empty()
            && (!author.starts_with(ideograph)
                || author.chars().take(11).count() > 10
                || !author.chars().all(|c| {
                    ideograph(c)
                        || c.is_ascii_alphanumeric()
                        || matches!(c, '\u{e000}'..='\u{f8ff}')
                }))
        {
            return None;
        }
        Some(Self {
            volume,
            number,
            title,
            author,
        })
    }

    fn label(&self) -> String {
        let mut label = format!(
            "卷{}·{}　{}",
            numeral(self.volume),
            numeral(self.number),
            self.title
        );
        if !self.author.is_empty() {
            label.push('　');
            label.push_str(self.author);
        }
        label
    }
}

fn digit(c: char) -> Option<usize> {
    match c {
        '0'..='9' => Some(c as usize - '0' as usize),
        '０'..='９' => Some(c as usize - '０' as usize),
        _ => None,
    }
}

fn numeral(raw: &str) -> String {
    const DIGITS: [char; 10] = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
    let Some(n) = raw.chars().try_fold(0, |n, c| Some(n * 10 + digit(c)?)) else {
        return raw.to_owned();
    };
    if n == 0 {
        return "零".into();
    }
    let mut result = String::new();
    let mut zero = false;
    for (place, unit) in [(1000, "千"), (100, "百"), (10, "十"), (1, "")] {
        let d = n / place % 10;
        if d == 0 {
            zero = !result.is_empty();
            continue;
        }
        if zero {
            result.push('零');
            zero = false;
        }
        if !(place == 10 && d == 1 && result.is_empty()) {
            result.push(DIGITS[d]);
        }
        result.push_str(unit);
    }
    result
}

fn byline(name: &str, following: &Block, work: bool, poem: bool) -> bool {
    if name.chars().take(15).count() > 14 {
        return false;
    }
    if let Some((label, author)) = name.split_once(['：', ':']) {
        let author = author.trim_start();
        return (work || poem)
            && matches!(label, "作者" | "詩" | "诗" | "詞" | "词")
            && (2..=8).contains(&author.chars().count())
            && author.chars().all(ideograph);
    }
    let n = name.chars().take(4).count();
    (2..=3).contains(&n)
        && name.chars().all(ideograph)
        && following
            .text
            .chars()
            .take_while(|c| !"，。！？；".contains(*c))
            .take(n + 1)
            .count()
            != n
        && (work || poem || couplets(following.text.chars()))
}

pub(super) fn classify(document: &Document, contexts: &mut [Context], notes: &Notes) {
    let blocks = &document.blocks;
    let mut previous = Layer::Plain;
    let mut after_work = false;
    for (i, (b, context)) in blocks.iter().zip(contexts.iter_mut()).enumerate() {
        let endpoints = notes.in_block(i);
        if b.kind == BlockKind::Heading {
            if !endpoints.is_empty() {
                context.layer = Layer::Title;
            } else if context.layer == Layer::Work {
                let work = Imprint::parse(&b.text).unwrap();
                if !work.author.is_empty() {
                    context.tail = NonZeroUsize::new(b.text.len() - work.author.len());
                }
            }
            previous = Layer::Plain;
            after_work = false;
            continue;
        }
        let definition = endpoints
            .iter()
            .find(|e| e.definition)
            .map(|e| e.source.start);
        let s = b.text.as_str();
        context.layer = match b.kind {
            BlockKind::Note => Layer::Notes,
            BlockKind::Verse => Layer::Verse,
            BlockKind::Lyric => Layer::Lyric,
            _ if definition == Some(0) => Layer::Notes,
            _ => Layer::explicit(s).unwrap_or_else(|| {
                if let Some(genre) = context.genre {
                    if !after_work
                        && (!endpoints.is_empty()
                            || s.len() < 960 && s.contains(['，', '。', '！', '？', '；']))
                    {
                        return if genre == BlockKind::Lyric {
                            Layer::Lyric
                        } else {
                            Layer::Verse
                        };
                    }
                }
                if endpoints.is_empty() {
                    Layer::Plain
                } else {
                    Layer::Cited
                }
            }),
        };
        if context.layer != Layer::Notes {
            context.tail = definition.and_then(NonZeroUsize::new);
        }
        context.continuation = previous == context.layer && previous.label().is_some();
        previous = context.layer_at(s.len());
        after_work |= matches!(
            previous,
            Layer::Explanation | Layer::Review | Layer::Notes | Layer::Source
        );
    }

    for (i, _) in blocks
        .iter()
        .enumerate()
        .filter(|(_, b)| b.kind == BlockKind::Heading)
    {
        let work = contexts[i].layer == Layer::Work;
        if contexts[i].tail.is_none()
            && i + 2 < blocks.len()
            && contexts[i + 1].layer == Layer::Plain
            && blocks[i + 2].level == 0
            && byline(
                &blocks[i + 1].text,
                &blocks[i + 2],
                work,
                matches!(contexts[i + 2].layer, Layer::Lyric | Layer::Verse),
            )
        {
            contexts[i + 1].layer = Layer::Byline;
        }
        if work {
            let mut end = i + 1;
            while end < blocks.len() && blocks[end].level == 0 {
                end += 1;
            }
            join_verse(&blocks[i + 1..end], &mut contexts[i + 1..end]);
        }
    }
}

// Only a contiguous run of one metre inside a confirmed work may flow
// across paragraph boundaries. The first paragraph starts a fresh column.
fn join_verse(blocks: &[Block], contexts: &mut [Context]) {
    let mut start = 0;
    while start < blocks.len() {
        let mut end = start;
        let (mut width, mut phrases, mut comma) = (0, 0, false);
        while end < blocks.len() && contexts[end].layer == Layer::Plain {
            let Some((length, count)) = meter(blocks[end].text.chars()) else {
                break;
            };
            if length != width && end != start {
                break;
            }
            width = length;
            phrases += count;
            comma |= blocks[end].text.contains('，');
            end += 1;
        }
        if phrases >= 4 && comma {
            for (j, context) in contexts[start..end].iter_mut().enumerate() {
                context.layer = Layer::RunningVerse;
                context.continuation = j > 0;
            }
        }
        start = end.max(start + 1);
    }
}

fn clean_title<'a>(text: &'a str, endpoints: &[Endpoint], marks: Option<&Markup>) -> Cow<'a, str> {
    if endpoints.is_empty() && marks.is_none() {
        return Cow::Borrowed(text);
    }
    let mut label = String::with_capacity(text.len());
    let mut append = |start, end| {
        let part = &text[start..end];
        if let Some(marks) = marks {
            for (byte, g) in part.grapheme_indices(true) {
                if !marks.hidden_mark(text, start + byte, g.chars().next().unwrap()) {
                    label.push_str(g);
                }
            }
        } else {
            label.push_str(part);
        }
    };
    let mut at = 0;
    for e in endpoints {
        append(at, e.source.start);
        at = e.source.end;
    }
    append(at, text.len());
    if !endpoints.is_empty() {
        label.truncate(label.trim_end().len());
    }
    if label.trim().is_empty() {
        Cow::Borrowed(text)
    } else {
        Cow::Owned(label)
    }
}

impl LayoutSession {
    // Store only heading offsets, and only for sessions with a printed rail.
    // A note elsewhere in the article can qualify its title before that page is laid out.
    fn rail_headings(&self) -> Vec<usize> {
        let mut headings = self
            .blocks
            .iter()
            .enumerate()
            .filter(|(_, c)| c.level > 0)
            .peekable();
        let mut sections = Vec::new();
        while let Some((i, c)) = headings.next() {
            let end = headings.peek().map_or(self.blocks.len(), |&(j, _)| j);
            let imprint =
                c.layer == Layer::Work && self.options.punctuation == Punctuation::Vermilion;
            if c.level == 1
                || self.study()
                    && (c.genre.is_some() || !imprint && !self.notes.in_blocks(i..end).is_empty())
            {
                sections.push(i);
            }
        }
        sections
    }

    /// Use the opening article for the title, but the first non-plain column
    /// anywhere on this body page for the red label, including continuations.
    pub fn rail(&self, page: &Page) -> (Cow<'_, str>, Option<&'static str>) {
        let Some(first_block) = page.glyphs.first().map(|g| g.source.block).or_else(|| {
            self.page_start(page.index)
                .filter(|_| !page.plates.is_empty())
                .map(|s| s.block)
        }) else {
            return (Cow::Borrowed("正文"), None);
        };
        let layer = page
            .glyphs
            .chunk_by(|a, b| a.column == b.column)
            .find_map(|column| {
                let g = &column[0];
                let context = self.blocks.get(g.source.block)?;
                match context.reading {
                    ReadingLayer::Auto => context.layer_at(g.source.start).rail_label(g.kind),
                    ReadingLayer::Canon => Some("經"),
                    ReadingLayer::Gloss => Some("注"),
                    ReadingLayer::Commentary => Some("疏"),
                }
            });
        let headings = self.rail_sections.get_or_init(|| self.rail_headings());
        let n = headings.partition_point(|&i| i <= first_block);
        let Some(&heading) = headings[..n].last() else {
            return (Cow::Borrowed("正文"), layer);
        };
        // A genre and its work share one title column. The byline is not part of the title.
        let heading = heading + usize::from(self.blocks[heading].layer == Layer::Category);
        let text = &self.document.blocks[heading].text;
        let endpoints = if self.study() {
            self.notes.in_block(heading)
        } else {
            &[]
        };
        let marks = (self.options.punctuation == Punctuation::Vermilion && text.contains('【'))
            .then(|| self.plan(heading).markup());
        (clean_title(text, endpoints, marks), layer)
    }

    /// Navigation labels, including non-printing editorial landmarks.
    /// No page number or glyph needs to be computed to build the list.
    pub fn outline(&self) -> Vec<OutlineEntry> {
        if !self.study() {
            return self.document.outline();
        }
        let mut entries = Vec::new();
        let mut seen = Vec::new();
        let mut parent = 0;
        for (block, context) in self.blocks.iter().enumerate() {
            if context.level != 0 {
                let text = clean_title(
                    &self.document.blocks[block].text,
                    self.notes.in_block(block),
                    None,
                );
                let mut title = if context.layer == Layer::Work
                    && self.options.punctuation == Punctuation::Vermilion
                {
                    Imprint::parse(&text).map_or_else(|| text.to_string(), |work| work.label())
                } else {
                    text.into_owned()
                };
                if context.genre.is_some()
                    && self
                        .blocks
                        .get(block + 1)
                        .is_some_and(|c| c.layer == Layer::Byline)
                {
                    title.push('·');
                    title.push_str(&self.document.blocks[block + 1].text);
                }
                parent = context.level;
                seen.clear();
                entries.push(OutlineEntry {
                    block,
                    byte: 0,
                    level: parent,
                    title,
                    bookmark_only: false,
                });
            } else if parent > 0 {
                for byte in std::iter::once(0).chain(context.tail.map(NonZeroUsize::get)) {
                    if let Some(label) = context.stamp(byte).filter(|label| !seen.contains(label)) {
                        seen.push(label);
                        entries.push(OutlineEntry {
                            block,
                            byte,
                            level: (parent + 1).min(6),
                            title: label.into(),
                            bookmark_only: true,
                        });
                    }
                }
            }
        }
        entries
    }

    /// Derive the seal from the supplied (possibly imposed) page. Never
    /// insert decorative text into a selectable column of the manuscript.
    pub fn stamps(&self, page: &Page) -> Vec<Stamp> {
        let mut stamps = Vec::new();
        if !self.study() {
            return stamps;
        }
        let factor = self.options.font_size / BODY;
        let top = f32::from(self.options.top_margin);
        for column in page.glyphs.chunk_by(|a, b| a.column == b.column) {
            let g = &column[0];
            let Some(label) = self
                .blocks
                .get(g.source.block)
                .and_then(|c| c.stamp(g.source.start))
            else {
                continue;
            };
            let marker = self
                .notes
                .in_block(g.source.block)
                .iter()
                .find(|e| e.source.start == g.source.start);
            let center = marker.map_or(g.x, |e| {
                let last = column.partition_point(|c| {
                    c.source.block == g.source.block && c.source.end <= e.source.end
                });
                (g.x + column[last.saturating_sub(1)].x) * 0.5
            });
            let size = 15.5 * factor;
            let glyphs = label
                .chars()
                .enumerate()
                .map(|(i, c)| Glyph {
                    text: c.to_string(),
                    source: g.source,
                    column: g.column,
                    x: center,
                    y: top + 6.0 * factor + i as f32 * size * PITCH,
                    advance: size * PITCH,
                    font_size: size,
                    kind: BlockKind::Note,
                    lane: Lane::Main,
                    wood: false,
                    upright: false,
                    vermilion: true,
                    hidden: false,
                    wave: false,
                    name_line: false,
                })
                .collect();
            stamps.push(Stamp {
                x: center - 11.0 * factor,
                y: top,
                width: 22.0 * factor,
                height: 44.0 * factor,
                stroke_width: 0.8 * factor,
                glyphs,
            });
        }
        stamps
    }
}
