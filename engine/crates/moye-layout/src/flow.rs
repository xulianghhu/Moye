use crate::markup::{volume_heading, work_parts, Imprint, Markup, EMPTY};
use crate::study::Layer;
use crate::typography::{
    genre, legal_break, measure, plain_stop, punctuation, title_note, Ink, Style, BODY, PITCH,
};
use crate::{LayoutSession, SamplePage, SamplePages};
use moye_model::{
    BlockKind, Glyph, Lane, LayoutOptions, Punctuation, ReadingLayer, SourcePosition, SourceRange,
};
use std::ops::Range;
use unicode_segmentation::UnicodeSegmentation;

pub(super) struct Plan {
    pub style: Style,
    marks: Option<Box<Markup>>,
    options: LayoutOptions,
}

/// A column's scratch space contains byte offsets, never owned strings. Only
/// the requested page needs to copy graphemes into externally visible glyphs.
#[derive(Default)]
pub(super) struct Column(Vec<Cell>);

struct Cell {
    start: usize,
    end: usize,
    c: char,
    offset: f32,
    y: f32,
    size: f32,
    advance: f32,
    lane: Lane,
    upright: bool,
    hidden: bool,
    ink: Ink,
    wave: bool,
}

impl Column {
    pub fn bottom(&self) -> f32 {
        let last = self.0.last().unwrap();
        last.y + last.advance
    }

    pub fn record_samples(
        &self,
        samples: &mut SamplePages,
        block: usize,
        kind: BlockKind,
        layer: Layer,
    ) {
        let first = |gloss| {
            self.0
                .iter()
                .find(|c| (c.lane != Lane::Main) == gloss && !c.hidden && !c.c.is_whitespace())
                .map(|cell| SamplePage {
                    index: samples.checked_pages,
                    source: SourcePosition {
                        block,
                        byte: cell.start,
                    },
                })
        };
        if samples.gloss.is_none() {
            samples.gloss = first(true);
        }
        match (kind, layer) {
            // Other editorial layers also use note type, but aren't annotations.
            (BlockKind::Note, Layer::Plain | Layer::Notes) if samples.notes.is_none() => {
                samples.notes = first(false);
            }
            (BlockKind::Verse | BlockKind::Lyric, _) if samples.poetry.is_none() => {
                samples.poetry = first(false);
            }
            _ => {}
        }
    }

    pub fn glyphs<'a>(
        &'a self,
        text: &'a str,
        block: usize,
        kind: BlockKind,
        column: u16,
        x: f32,
    ) -> impl Iterator<Item = Glyph> + 'a {
        self.0.iter().map(move |cell| Glyph {
            text: text[cell.start..cell.end].to_owned(),
            source: SourceRange {
                block,
                start: cell.start,
                end: cell.end,
            },
            column,
            x: x + cell.offset,
            y: cell.y,
            advance: cell.advance,
            font_size: cell.size,
            kind,
            lane: cell.lane,
            upright: cell.upright,
            wood: matches!(cell.ink, Ink::Wood | Ink::Red),
            vermilion: matches!(cell.ink, Ink::Red | Ink::Accent),
            hidden: cell.hidden,
            wave: cell.wave,
            name_line: false,
        })
    }
}

impl Plan {
    pub fn markup(&self) -> &Markup {
        self.marks.as_deref().unwrap_or(&EMPTY)
    }

    pub fn new(layout: &LayoutSession, index: usize) -> Self {
        let block = &layout.document.blocks[index];
        let options = layout.options;
        let layer = layout.blocks[index].layer;
        let wood = options.punctuation == Punctuation::Vermilion;
        let reading = layout.blocks[index].reading;
        let glosses = reading == ReadingLayer::Auto
            && !layout.contents
            && block.kind != BlockKind::Note
            && layer.label().is_none()
            && layer != Layer::Source;
        let mut marks = Markup::scan(
            block,
            wood,
            layout.notes.in_block(index),
            layout.chapter_flow,
            glosses,
        );
        if reading == ReadingLayer::Gloss {
            let marks = marks.get_or_insert_with(Box::default);
            // Preserve linked markers as indivisible horizontal runs.
            let mut at = 0;
            for marker in &marks.markers {
                if at < marker.start {
                    marks.notes.push(at..marker.start);
                }
                at = marker.end;
            }
            if at < block.text.len() {
                marks.notes.push(at..block.text.len());
            }
        }
        if layer == Layer::Work && wood {
            marks.get_or_insert_with(Box::default).imprint =
                Some(Imprint::new(&block.text, options.font_size / BODY));
        }
        if options.title_wave
            && !layout.contents
            && block.kind == BlockKind::Heading
            && !volume_heading(&block.text)
            && genre(&block.text).is_none()
        {
            let text = &block.text;
            let title = if let Some((_, _, rest)) = work_parts(text) {
                rest.split_once('】').map(|(name, _)| {
                    let start = text.len() - rest.len();
                    start..start + name.len()
                })
            } else {
                Some(0..text.len())
            };
            marks.get_or_insert_with(Box::default).heading = title;
        }
        let markup = marks.as_deref().unwrap_or(&EMPTY);
        Self {
            style: Style::new(layout, index, markup),
            marks,
            options,
        }
    }

    // A paired marker occupies one horizontal box, but every original
    // grapheme remains independently searchable and addressable.
    fn marker(
        &self,
        text: &str,
        span: Range<usize>,
        y: f32,
        style: Style,
        cells: &mut Vec<Cell>,
    ) -> f32 {
        let scale = style.grid.map_or(self.options.font_size, |_| style.size) / BODY;
        let height = style
            .grid
            .map_or((17.0 * scale).max(style.size * 0.68), |g| g.pitch);
        // Snap the small red type to the shared PDF/SVG half-point grid,
        // taking the inset out of the box, not the following line's pitch.
        let top = (y * 2.0).ceil() * 0.5;
        let width = (451.0 / f32::from(self.options.columns) - 3.0).min(33.0 * scale);
        let label = &text[span.clone()];
        let count = label.chars().count() as f32;
        let step = width / count;
        let size = (14.0 * scale).min(if label.is_ascii() { 1.2 * step } else { step });
        // InkLeaf's vertical forms were quarter-turned in font preparation.
        // Only the brackets need to keep that turn; digits and [] do not.
        let vertical_form = label.starts_with(['(', '（', '〔', '【']);
        let step = if vertical_form { size * 0.6 } else { step };
        for (i, (byte, c)) in label.char_indices().enumerate() {
            let start = span.start + byte;
            cells.push(Cell {
                start,
                end: start + c.len_utf8(),
                c,
                offset: (i as f32 + 0.5 - count * 0.5) * step,
                y: top,
                size,
                advance: height - (top - y),
                lane: Lane::Main,
                upright: vertical_form && !c.is_ascii_digit(),
                hidden: false,
                ink: Ink::Accent,
                wave: false,
            });
        }
        height
    }

    fn gloss(
        &self,
        text: &str,
        range: Range<usize>,
        y: f32,
        style: Style,
        cells: &mut Vec<Cell>,
    ) -> f32 {
        let wood = self.options.punctuation == Punctuation::Vermilion;
        let grid = style.grid;
        let body_size = grid.map_or(self.options.font_size, |_| style.size);
        let scale = (body_size / BODY).min(451.0 / f32::from(self.options.columns) / 30.2);
        let size = 14.0 * scale;
        let pad = if wood { 2.0 } else { 1.0 } * scale;
        let available = style.limit - style.first;
        let capacity = match grid {
            Some(grid) => 2 * (available / grid.pitch).round() as usize,
            None => ((available - pad) / (size * PITCH)).floor() as usize,
        }
        .min(36);
        let limit = (capacity * 2).min(60);
        let begin = cells.len();
        let mut visible = Vec::with_capacity(limit + 1);
        for (offset, cluster) in text[range.start..].grapheme_indices(true) {
            let start = range.start + offset;
            if start >= range.end {
                break;
            }
            let c = cluster.chars().next().unwrap();
            let hidden = wood && punctuation(c)
                || self.options.punctuation == Punctuation::Plain && plain_stop(text, start, c);
            if !hidden {
                visible.push(cells.len());
            }
            cells.push(Cell {
                start,
                end: start + cluster.len(),
                c,
                offset: 0.0,
                y,
                size,
                advance: if hidden {
                    0.0
                } else if let Some(grid) = grid {
                    grid.pitch * 0.5
                } else {
                    measure(c, None, self.options.punctuation).0 * size * PITCH
                },
                lane: Lane::GlossRight,
                upright: false,
                hidden,
                ink: if hidden && wood { Ink::Wood } else { Ink::Text },
                wave: wood && !hidden && self.marks.as_ref().is_some_and(|m| m.wave(start)),
            });
            if visible.len() > limit {
                break;
            }
        }
        if visible.is_empty() {
            return 0.0;
        }
        // Keep the trailing punctuation on its line. Balance *visible* units,
        // including a one-cell annotation with no legal interior break.
        let legal = |i: usize| {
            i == visible.len() || legal_break(cells[visible[i - 1]].c, cells[visible[i]].c)
        };
        let mut count = visible.len().min(limit);
        while count > 2 && !legal(count) {
            count -= 1;
        }
        let midpoint = count.div_ceil(2);
        let split = (1..count)
            .filter(|&i| i <= capacity && count - i <= capacity && legal(i))
            .min_by_key(|&i| i.abs_diff(midpoint))
            .unwrap_or(if count <= capacity { count } else { midpoint });
        if count < visible.len() {
            cells.truncate(visible[count]);
        }
        let middle = if split == count {
            cells.len()
        } else {
            visible[split]
        };
        let (right, left) = cells[begin..].split_at_mut(middle - begin);
        let shift = if left.is_empty() { 0.0 } else { 8.1 * scale };
        let place = |line: &mut [Cell], lane, offset| {
            let mut height = 0.0;
            for cell in line {
                cell.lane = lane;
                cell.offset = offset;
                cell.y = y + height;
                height += cell.advance;
            }
            height
        };
        let right = place(right, Lane::GlossRight, shift);
        let left = place(left, Lane::GlossLeft, -shift);
        let height = right.max(left);
        grid.map_or(height + pad, |g| g.gloss_height(height))
    }

    /// Return the exclusive UTF-8 end. A gloss pair is a single break unit:
    /// if its following stop does not fit, the pair moves with the stop.
    pub fn column(
        &self,
        text: &str,
        start: usize,
        style: Style,
        layer: Layer,
        initial: Option<f32>,
        column: &mut Column,
    ) -> usize {
        let cells = &mut column.0;
        cells.clear();
        let wood = self.options.punctuation == Punctuation::Vermilion;
        let marks = self.markup();
        let mut note_index = marks.notes.partition_point(|r| r.end <= start);
        let mut marker_index = marks.markers.partition_point(|r| r.end <= start);
        let mut at = start;
        let stanza = style.kind == BlockKind::Lyric && text[..start].ends_with(char::is_whitespace);
        let mut y = initial.unwrap_or(if at == 0 || stanza {
            style.first
        } else {
            style.top
        });
        let mut previous = None;
        let mut last_break = None;
        let mut phrase_break = None;
        let mut end_phrase = false;
        let mut phrases = 0;
        while at < text.len() {
            let before = cells.len();
            let note = marks
                .notes
                .get(note_index)
                .filter(|r| r.start <= at && layer != Layer::Notes);
            let marker = marks.markers.get(marker_index).filter(|r| r.start == at);
            let (height, symbol) = if let Some(span) = marker {
                marker_index += 1;
                (
                    self.marker(text, span.clone(), y, style, cells),
                    Some('\u{fffc}'),
                )
            } else if let Some(range) = note.filter(|_| style.kind != BlockKind::Heading) {
                let height = self.gloss(text, at..range.end.min(text.len()), y, style, cells);
                (height, (height > 0.0).then_some('\u{fffc}'))
            } else {
                let cluster = text[at..].graphemes(true).next().unwrap();
                let c = cluster.chars().next().unwrap();
                let stanza = style.kind == BlockKind::Lyric && c.is_whitespace();
                let imprint = marks
                    .imprint
                    .as_ref()
                    .filter(|m| layer == Layer::Work && !m.name.contains(&at));
                let removed = stanza || wood && marks.hidden_mark(text, at, c);
                // In proportional flow the invisible ends of a book line
                // retain their measured widths and participate in kinsoku.
                let plain =
                    self.options.punctuation == Punctuation::Plain && plain_stop(text, at, c);
                let hidden =
                    removed || plain || imprint.is_some() || wood && marks.book_mark(at, c);
                let size = if let Some(m) = imprint {
                    if at < m.name.start {
                        m.prefix_size
                    } else {
                        8.0 * self.options.font_size / BODY
                    }
                } else if note.is_some() {
                    style.size * title_note(layer)
                } else if hidden && style.kind == BlockKind::Heading {
                    // A restored quote belongs to the preceding title run.
                    cells.last().map_or(style.size, |last| last.size)
                } else {
                    style.size
                };
                let stops = if style.kind == BlockKind::Heading && note.is_none() {
                    Punctuation::Original
                } else {
                    self.options.punctuation
                };
                let (width, ink) = measure(c, previous, stops);
                // A hidden stop still delimits a verse or a couplet.
                let advance = if let Some(grid) = style.grid {
                    if hidden {
                        0.0
                    } else {
                        grid.pitch
                    }
                } else if removed || plain {
                    0.0
                } else {
                    width * PITCH * size
                };
                cells.push(Cell {
                    start: at,
                    end: at + cluster.len(),
                    c,
                    offset: 0.0,
                    y,
                    size,
                    advance,
                    lane: Lane::Main,
                    upright: false,
                    hidden,
                    ink: if layer == Layer::Category {
                        Ink::Accent
                    } else if removed && !stanza {
                        Ink::Wood
                    } else {
                        ink
                    },
                    wave: !hidden
                        && (wood && marks.wave(at)
                            || note.is_none()
                                && layer != Layer::Byline
                                && marks.heading.as_ref().is_some_and(|r| r.contains(&at))
                                && !c.is_whitespace()
                                && !punctuation(c)),
                });
                if stanza && previous.is_some() {
                    end_phrase = true;
                }
                let skip_break = removed || hidden && style.grid.is_some();
                (advance, (!skip_break).then_some(c))
            };
            if let (Some(left), Some(right)) = (previous, symbol) {
                if marker.is_none() && legal_break(left, right) {
                    if end_phrase {
                        cells.truncate(before);
                        return at;
                    }
                    last_break = Some((at, before));
                    if layer != Layer::RunningVerse
                        && matches!(style.kind, BlockKind::Lyric | BlockKind::Verse)
                        && "，。、：；！？".contains(left)
                        && y > style.top + (style.limit - style.top) * 0.6
                    {
                        phrase_break = last_break;
                    }
                }
            }
            if y + height > style.limit + 0.001 {
                // Even a pathological sequence of forbidden stops must progress.
                let (next, keep) = phrase_break.or(last_break).unwrap_or((at, before));
                debug_assert!(next > start || initial.is_some());
                cells.truncate(keep);
                return next;
            }
            if let Some(c) = symbol {
                previous = Some(c);
                if style.paired && "，。！？；".contains(c) {
                    phrases += 1;
                    end_phrase = phrases == 2;
                } else if style.kind == BlockKind::Verse
                    && layer != Layer::RunningVerse
                    && "。！？".contains(c)
                {
                    end_phrase = true;
                }
            }
            y += height;
            if let Some(grid) = style.grid {
                y = grid.snap(y);
            }
            at = cells.last().unwrap().end;
            while marks.notes.get(note_index).is_some_and(|r| at >= r.end) {
                note_index += 1;
            }
        }
        at
    }
}
