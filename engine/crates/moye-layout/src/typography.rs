use crate::grid::BodyGrid;
use crate::markup::{Imprint, Markup};
use crate::study::Layer;
use crate::LayoutSession;
use moye_model::{Block, BlockKind, LayoutOptions, Punctuation, ReadingLayer};
use unicode_general_category::{get_general_category, GeneralCategory::*};
use unicode_segmentation::UnicodeSegmentation;

pub(super) const TOP: f32 = 65.0;
pub(super) const PITCH: f32 = 1.035;
pub(super) const BODY: f32 = 29.5;
pub(super) const TITLE_NOTE: f32 = 0.55;

pub(super) fn punctuation(c: char) -> bool {
    matches!(
        get_general_category(c),
        ConnectorPunctuation
            | DashPunctuation
            | OpenPunctuation
            | ClosePunctuation
            | InitialPunctuation
            | FinalPunctuation
            | OtherPunctuation
    )
}

// Do not erase the separator in e.g. 3.14, 12:30 or an English contraction.
pub(super) fn plain_stop(text: &str, at: usize, c: char) -> bool {
    punctuation(c)
        && !(matches!(c, '.' | ',' | ':' | '-' | '_' | '/' | '\'' | '’')
            && text[..at].ends_with(|p: char| p.is_ascii_alphanumeric())
            && text[at + c.len_utf8()..].starts_with(|p: char| p.is_ascii_alphanumeric()))
}

// Hidden quotes and paired delimiters can encode title or gloss structure.
pub(super) fn proof_stop(text: &str, at: usize, c: char) -> bool {
    matches!(get_general_category(c), OtherPunctuation | DashPunctuation)
        && !matches!(c, '"' | '\'' | '＂' | '＇')
        && plain_stop(text, at, c)
}

fn red_width(c: char) -> Option<u16> {
    match c {
        '。' | '｡' | '．' | '﹒' | '︒' | '.' | '！' | '﹗' | '︕' | '!' | '？' | '﹖' | '︖'
        | '?' => Some(176),
        '，' | '﹐' | '︐' | ',' => Some(200),
        '、' | '､' | '﹑' | '︑' => Some(168),
        '：' | '﹕' | '︓' | ':' | '；' | '﹔' | '︔' | ';' => Some(232),
        _ => None,
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Ink {
    Text,
    Wood,
    Red,
    Accent,
}

/// Use the same typecase for the 1024-unit advance and the renderer's face.
pub(super) fn measure(c: char, prev: Option<char>, style: Punctuation) -> (f32, Ink) {
    let latin = ".,:;!?".contains(c) && prev.is_some_and(|p| p.is_ascii_alphanumeric());
    let wood = style == Punctuation::Vermilion && !latin;
    if wood {
        if let Some(width) = red_width(c) {
            return (f32::from(width) / 1024.0, Ink::Red);
        }
    }
    let (width, ink) = match c {
        '…' | '—' if wood => (528, Ink::Wood),
        '《' | '》' if wood => (288, Ink::Wood),
        '【' | '】' | '（' | '）' | '(' | ')' | '〔' | '〕' if wood => (352, Ink::Wood),
        '，' | '。' | '、' => (320, Ink::Text),
        _ if "【】（）()《》〈〉「」『』“”‘’〔〕〖〗：,.:;·．".contains(c) => {
            (730, Ink::Text)
        }
        _ => (1024, Ink::Text),
    };
    (width as f32 / 1024.0, ink)
}

pub(super) fn legal_break(left: char, right: char) -> bool {
    !("（(【《“‘〔〈〖「『".contains(left)
        || "）)】》”’〕〉〗」』".contains(right)
        || red_width(right).is_some()
        || (left == right && matches!(left, '…' | '—')))
}

pub(super) fn genre(title: &str) -> Option<BlockKind> {
    match title.trim() {
        "詩" | "诗" | "詩選" | "诗选" | "詩集" | "诗集" | "唐詩" | "唐诗" => {
            Some(BlockKind::Verse)
        }
        "詞" | "词" | "詞選" | "词选" | "詞集" | "词集" | "宋詞" | "宋词" => {
            Some(BlockKind::Lyric)
        }
        _ => None,
    }
}

pub(super) fn ideograph(c: char) -> bool {
    matches!(c, '\u{3400}'..='\u{9fff}' | '\u{f900}'..='\u{faff}' | '\u{20000}'..='\u{323af}')
}

pub(super) fn meter(chars: impl Iterator<Item = char>) -> Option<(usize, usize)> {
    let mut meter = 0;
    let mut count = 0;
    let mut phrases = 0;
    for c in chars {
        if "，。！？；".contains(c) {
            if !matches!(count, 4 | 5 | 7) || (meter != 0 && count != meter) {
                return None;
            }
            meter = count;
            count = 0;
            phrases += 1;
        } else if count == 7 || !(ideograph(c) || c == '□') {
            return None;
        } else {
            count += 1;
        }
    }
    (count == 0 && phrases > 0).then_some((meter, phrases))
}

pub(super) fn couplets(chars: impl Iterator<Item = char>) -> bool {
    matches!(meter(chars), Some((5 | 7, n)) if n >= 4 && n % 2 == 0)
}

fn classify(
    block: &Block,
    hint: Option<BlockKind>,
    smart: bool,
    visible: impl Iterator<Item = char>,
) -> (BlockKind, bool) {
    if !smart || block.kind != BlockKind::Paragraph {
        return (block.kind, false);
    }
    if let Some(kind) = hint {
        if block.text.len() < 960 && block.text.contains(['，', '。', '！', '？', '；']) {
            return (kind, false);
        }
    }
    if couplets(visible) {
        (BlockKind::Verse, true)
    } else {
        (BlockKind::Paragraph, false)
    }
}

fn units(text: &str) -> f32 {
    text.graphemes(true)
        .map(|g| measure(g.chars().next().unwrap(), None, Punctuation::Original).0)
        .sum()
}

impl Imprint {
    pub fn new(text: &str, factor: f32) -> Self {
        let start = text.find('【').unwrap() + '【'.len_utf8();
        let end = text.find('】').unwrap();
        let width = units(&text[..start]) * PITCH;
        let prefix_size = (30.0 / width).min(8.0 * factor);
        Self {
            name: start..end,
            prefix_size,
            prefix_height: width * prefix_size,
        }
    }
}

#[derive(Clone, Copy)]
pub(super) struct Style {
    pub grid: Option<BodyGrid>,
    pub kind: BlockKind,
    pub paired: bool,
    pub size: f32,
    pub first: f32,
    pub top: f32,
    pub limit: f32,
}

impl Style {
    pub fn editorial(layer: Layer, options: LayoutOptions, continuation: bool) -> Self {
        let factor = options.font_size / BODY;
        let size = factor
            * match layer {
                Layer::Byline => 17.0,
                Layer::Prelude | Layer::Review => 22.7,
                Layer::Summary => 21.0,
                Layer::Explanation => 23.8,
                Layer::Notes => 22.0,
                Layer::Source => 20.0,
                Layer::Cited => 26.5,
                _ => unreachable!(),
            };
        let mut top = f32::from(options.top_margin);
        if layer == Layer::Summary {
            top += 20.0 * factor;
        }
        let first = top
            + if layer.label().is_some() && !continuation {
                58.0 * factor
            } else {
                match layer {
                    Layer::Notes => 0.0,
                    Layer::Byline => 31.0,
                    Layer::Source => 48.0 * factor,
                    _ => size,
                }
            };
        let kind = match layer {
            Layer::Byline => BlockKind::Heading,
            Layer::Cited => BlockKind::Paragraph,
            _ => BlockKind::Note,
        };
        Self {
            grid: None,
            kind,
            paired: false,
            size,
            first,
            top,
            limit: 778.0 - f32::from(options.bottom_margin),
        }
    }

    pub fn new(layout: &LayoutSession, index: usize, marks: &Markup) -> Self {
        let block = &layout.document.blocks[index];
        let context = &layout.blocks[index];
        let layer = context.layer;
        let options = layout.options;
        if layout.contents {
            // Reserve the folio before measuring breaks, including continuation
            // columns. Body title fitting and paragraph indents do not apply.
            let (top, size) = match context.level {
                0 => (TOP, options.font_size),
                1 => (TOP, 30.0 * options.font_size / BODY),
                _ => (96.0, 28.0 * options.font_size / BODY),
            };
            return Self {
                grid: None,
                kind: block.kind,
                paired: false,
                size: size.min(451.0 / f32::from(options.columns)),
                first: top,
                top,
                limit: 595.0,
            };
        }
        if context.reading != ReadingLayer::Auto {
            let mut top = f32::from(options.top_margin);
            let grid = layout.grid_pitch().map(|pitch| BodyGrid { top, pitch });
            if context.reading == ReadingLayer::Commentary {
                top += 2.0 * layout.body_pitch();
            }
            return Self {
                grid,
                kind: if context.reading == ReadingLayer::Gloss {
                    BlockKind::Note
                } else {
                    BlockKind::Paragraph
                },
                paired: false,
                size: grid.map_or(options.font_size, |g| g.type_size(options.font_size)),
                first: top,
                top,
                limit: 778.0 - f32::from(options.bottom_margin),
            };
        }
        if layer.label().is_some() || matches!(layer, Layer::Cited | Layer::Byline | Layer::Source)
        {
            return Self::editorial(layer, options, context.continuation);
        }
        let wood = options.punctuation == Punctuation::Vermilion;
        let text = &block.text[..context.tail.map_or(block.text.len(), |at| at.get())];
        let visible = || {
            text.grapheme_indices(true).filter_map(|(byte, cluster)| {
                let c = cluster.chars().next().unwrap();
                (!wood || !marks.hidden_mark(text, byte, c)).then_some((byte, c))
            })
        };
        let (kind, paired) = match layer {
            Layer::RunningVerse | Layer::Verse => (BlockKind::Verse, false),
            Layer::Lyric => (BlockKind::Lyric, false),
            _ => classify(
                block,
                context.genre.filter(|_| !layout.study()),
                options.smart,
                visible().map(|(_, c)| c),
            ),
        };
        let factor = options.font_size / BODY;
        let mut top = f32::from(options.top_margin);
        let mut first = top;
        let mut limit = 778.0 - f32::from(options.bottom_margin);
        if kind == BlockKind::Paragraph {
            if let Some(pitch) = layout.grid_pitch() {
                let grid = BodyGrid { top, pitch };
                return Self {
                    grid: Some(grid),
                    kind,
                    paired,
                    size: grid.type_size(options.font_size),
                    first,
                    top,
                    limit,
                };
            }
        }
        let mut size = match kind {
            BlockKind::Heading if layer == Layer::Category => 23.0 * factor,
            BlockKind::Heading => {
                let nominal = if layer == Layer::Title {
                    if index > 0 && layout.blocks[index - 1].layer == Layer::Category {
                        let category = &layout.document.blocks[index - 1].text;
                        top += ((units(category) * 24.0 + 16.0) * factor).max(63.0);
                    } else {
                        top += 27.0;
                    }
                    31.0
                } else if context.level == 1 {
                    30.0
                } else {
                    top += 31.0;
                    28.0
                };
                first = top;
                let author = context.tail.map(|at| &block.text[at.get()..]).or_else(|| {
                    layout
                        .blocks
                        .get(index + 1)
                        .filter(|c| c.layer == Layer::Byline)
                        .map(|_| layout.document.blocks[index + 1].text.as_str())
                });
                if let Some(name) = author {
                    limit -= (30.0 + units(name) * 17.0 * PITCH) * factor;
                }
                if let Some(imprint) = &marks.imprint {
                    first -= imprint.prefix_height;
                }
                let mut previous = None;
                let units: f32 = visible()
                    .filter(|(at, _)| marks.imprint.as_ref().is_none_or(|m| m.name.contains(at)))
                    .filter(|&(at, c)| {
                        options.punctuation != Punctuation::Plain || !plain_stop(text, at, c)
                    })
                    .map(|(byte, c)| {
                        let width = if marks.in_note(byte) {
                            title_note(layer) * measure(c, previous, options.punctuation).0
                        } else {
                            measure(c, previous, Punctuation::Original).0
                        };
                        previous = Some(c);
                        width
                    })
                    .sum();
                let reserve = if marks.imprint.is_some() {
                    10.0 * factor
                } else {
                    0.0
                };
                (nominal * factor)
                    .min(((limit - top - reserve) / (units.max(1.0) * PITCH)).max(18.0 * factor))
            }
            BlockKind::Verse if paired && !layout.study() => options.font_size,
            BlockKind::Verse => 28.0 * factor,
            BlockKind::Lyric => {
                top += 11.0 * factor;
                first = top + 28.0 * factor;
                28.0 * factor
            }
            BlockKind::Note => 22.0 * factor,
            BlockKind::Paragraph => {
                if marks
                    .notes
                    .iter()
                    .any(|r| block.text[r.start..].starts_with(['【', '（']))
                    || visible()
                        .filter(|&(at, c)| {
                            options.punctuation != Punctuation::Plain || !plain_stop(text, at, c)
                        })
                        .filter(|&(byte, c)| !wood || !punctuation(c) || !marks.in_note(byte))
                        .nth(24)
                        .is_some()
                {
                    first += options.font_size * PITCH;
                }
                options.font_size
            }
        };
        size = size.min(451.0 / f32::from(options.columns));
        Self {
            grid: None,
            kind,
            paired,
            size,
            first,
            top,
            limit,
        }
    }
}

pub(super) fn title_note(layer: Layer) -> f32 {
    if layer == Layer::Title {
        16.5 / 31.0
    } else {
        TITLE_NOTE
    }
}
