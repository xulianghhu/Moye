use crate::{BookOptions, ExportError, Result};
use moye_model::{BlockKind, Document, Glyph, Lane, LayoutOptions, Page, SourceRange};
use regex_lite::Regex;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use unicode_segmentation::UnicodeSegmentation;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CoverScheme {
    Gold,
    #[default]
    Pine,
    Indigo,
    Sandalwood,
    Celadon,
    Paper,
    Cinnabar,
    Cangqing,
    Yuebai,
    Jiangyun,
    Zhuye,
}

impl CoverScheme {
    // Inlining can embed the full JPEGs in each caller's codegen unit.
    #[inline(never)]
    pub fn jpeg(self) -> Option<&'static [u8]> {
        Some(match self {
            Self::Cangqing => include_bytes!("../../../../resources/covers/cangqing.jpg"),
            Self::Yuebai => include_bytes!("../../../../resources/covers/yuebai.jpg"),
            Self::Jiangyun => include_bytes!("../../../../resources/covers/jiangyun.jpg"),
            Self::Zhuye => include_bytes!("../../../../resources/covers/zhuye.jpg"),
            _ => return None,
        })
    }

    fn colors(self) -> (u32, u32, u32) {
        match self {
            Self::Gold => (0x222529, 0xE7C285, 0x111418),
            Self::Pine => (0x13413C, 0xF6F1DC, 0x092D2B),
            Self::Indigo => (0x2A446B, 0xF7EDD3, 0x182E52),
            Self::Sandalwood => (0x6C3141, 0xF8E3C5, 0x501F31),
            Self::Celadon => (0xA9CFC2, 0x14403C, 0xFFFCEE),
            Self::Paper => (0xF6EDDB, 0xB93424, 0xFFF9E6),
            Self::Cinnabar => (0xC33E2C, 0xFCEDCA, 0x91271E),
            Self::Cangqing => (0x1C3555, 0xFAEFD7, 0x231F16),
            Self::Yuebai => (0xB9D3D6, 0xFAEFD7, 0x231F16),
            Self::Jiangyun => (0x962E3C, 0xFAEFD7, 0x231F16),
            Self::Zhuye => (0x135347, 0xFAEFD7, 0x231F16),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct CoverSlip {
    pub title: String,
    pub author: String,
}

/// The source credit, before any per-book edits. Never changes the metadata.
pub fn automatic_slip(document: &Document) -> CoverSlip {
    let title = document.title.trim();
    let title = if title.is_empty() {
        document
            .blocks
            .iter()
            .find(|b| b.kind == BlockKind::Heading)
            .map_or("正文", |b| b.text.trim())
    } else {
        title
    };
    CoverSlip {
        title: display_title(title),
        author: document.author.trim().to_owned(),
    }
}

fn display_title(source: &str) -> String {
    static PREFIX: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}-").unwrap());
    static SUFFIX: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:[・·_-](?:繁體豎排|繁体竖排|豎排|竖排|書籤目錄版|书签目录版|題簽版|题签版|無封面|无封面)(?:\s*\([0-9]+\))?|[\[【](?:校訂版|校订版|精校版|電子版|电子版|掃描版|扫描版|EPUB|PDF|TXT|DOCX|z-lib[^\]】]*)[\]】])+$").unwrap()
    });
    let mut title = source;
    if let Some(id) = PREFIX.find(title) {
        title = title[id.end()..].trim();
    }
    if let Some(suffix) = SUFFIX.find(title) {
        title = title[..suffix.start()].trim();
    }
    if title.is_empty() {
        title = source;
    }
    let mut visible = without_notes(title);
    let mut main = main_title(&visible);
    if main.is_empty() {
        // A name may itself be wrapped, e.g. （山行記）（校訂本）.
        visible = without_notes(
            title.trim_start_matches(|c: char| c.is_whitespace() || c == '《' || OPEN.contains(c)),
        );
        main = main_title(&visible);
    }
    if main.is_empty() { "正文" } else { main }.to_owned()
}

const OPEN: &str = "（(【[［〔〖{｛﹙﹝";
const CLOSE: &str = "）)】]］〕〗}｝﹚﹞";

fn without_notes(title: &str) -> String {
    // Resume after a balanced note, but discard an unclosed trailing note
    // even when its last nested pair was complete.
    let mut visible = String::new();
    let mut depth = 0usize;
    for c in title.chars() {
        if OPEN.contains(c) {
            depth += 1;
        } else if CLOSE.contains(c) {
            depth = depth.saturating_sub(1);
        } else if depth == 0 && !(c.is_whitespace() && visible.ends_with(char::is_whitespace)) {
            visible.push(c);
        }
    }
    visible
}

fn main_title(text: &str) -> &str {
    let mut title = text.trim();
    for (i, c) in title.char_indices() {
        if !matches!(c, ':' | '：' | '—' | '–' | '―' | '-' | '－') {
            continue;
        }
        let before = &title[..i];
        let after = &title[i + c.len_utf8()..];
        if before.ends_with(char::is_numeric) && after.starts_with(char::is_numeric) {
            continue;
        }
        let spaced =
            before.ends_with(char::is_whitespace) && after.starts_with(char::is_whitespace);
        if matches!(c, '-' | '－') && !after.starts_with(c) && !spaced {
            continue;
        }
        title = before.trim_end();
        break;
    }
    // The subtitle can be inside or outside 《》. Keep citations such as
    // 《詩經》與《楚辭》 intact.
    let inner = title.trim_start_matches('《').trim_end_matches('》');
    if !inner.contains(['《', '》']) {
        return inner.trim();
    }
    title
}

/// Opaque sRGB colors (0xRRGGBB) and the framed slip's rectangle in points.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Cover {
    pub title: String,
    pub author: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub texture: Option<CoverScheme>,
    pub rgb: u32,
    pub paper: u32,
    pub ink: u32,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub stroke_width: f32,
}

// Unmarked, pre-rotated InkLeaf advances for the slip and running inscriptions.
fn unit(cluster: &str) -> f32 {
    match cluster {
        "，" | "。" | "、" => 320.0 / 1024.0,
        _ if "【】（）()《》〈〉「」『』“”‘’〔〕〖〗：,.:;·．".contains(cluster) => {
            730.0 / 1024.0
        }
        _ => 1.0,
    }
}

fn units(text: &str) -> f32 {
    text.graphemes(true).map(unit).sum()
}

pub(super) fn letters(
    text: &str,
    block: usize,
    x: f32,
    mut y: f32,
    size: f32,
) -> impl Iterator<Item = Glyph> + '_ {
    text.grapheme_indices(true).map(move |(start, s)| {
        let advance = unit(s) * size * 1.035;
        let glyph = Glyph {
            text: s.to_owned(),
            source: SourceRange {
                block,
                start,
                end: start + s.len(),
            },
            column: 0,
            x,
            y,
            advance,
            font_size: size,
            kind: BlockKind::Paragraph,
            lane: Lane::Main,
            wood: false,
            upright: false,
            vermilion: false,
            hidden: false,
            wave: false,
            name_line: false,
        };
        y += advance;
        glyph
    })
}

impl Cover {
    pub fn new(slip: &CoverSlip, options: &BookOptions) -> Result<Self> {
        let (rgb, paper, ink) = match options.rgb {
            None => options.scheme.colors(),
            Some(rgb @ 0..=0xFFFFFF) => (rgb, 0xFFFFFF, 0x231F20),
            Some(_) => return Err(ExportError::Invalid("封面颜色须为 24 位 RGB")),
        };
        let title = options
            .title
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&slip.title);
        let author = options
            .author
            .as_deref()
            .map(str::trim)
            .unwrap_or(&slip.author);
        if title.trim().is_empty() {
            return Err(ExportError::Invalid("题签缺少书名"));
        }
        for field in [title, author] {
            if field.len() > 4096 || field.chars().any(char::is_control) {
                return Err(ExportError::Invalid("题签文字过长或含有控制字符"));
            }
        }
        Ok(Self {
            title: title.into(),
            author: author.into(),
            texture: (options.rgb.is_none() && options.scheme.jpeg().is_some())
                .then_some(options.scheme),
            rgb,
            paper,
            ink,
            x: 54.0,
            y: 56.0,
            width: 95.0,
            height: 472.0,
            stroke_width: 1.8,
        })
    }

    pub(super) fn page(&self) -> Page {
        let top = self.y + 23.0;
        let mut bottom = self.y + self.height - 24.0;
        let mut byline = Vec::new();
        if !self.author.is_empty() {
            let length = 1.035 * units(&self.author);
            let size = (120.0 / length).min(25.0);
            bottom -= size * length;
            byline.extend(letters(
                &self.author,
                1,
                self.x + self.width / 2.0,
                bottom,
                size,
            ));
            bottom -= 34.0;
        }
        let space = bottom - top;
        let columns = (units(&self.title) * 21.0 / space).ceil().clamp(1.0, 4.0) as usize;
        let count = self.title.graphemes(true).count();
        let length = count.div_ceil(columns);
        let slot = (self.width - 12.0) / columns as f32;
        let size = (space / (length as f32 * 1.035)).min(slot * 0.9).min(55.0);
        // Reserve one extra gap above the title and one between letters.
        // Taper to normal pitch at seven clusters; never take space from the byline.
        let gap = (7usize.saturating_sub(count) as f32 * 0.09 * size)
            .min((space / length as f32 - size * 1.035).max(0.0));
        let top = top + gap;
        let mut glyphs = Vec::new();
        let mut y = top;
        for (i, mut g) in letters(&self.title, 0, 0.0, top, size).enumerate() {
            if i % length == 0 {
                y = top;
            }
            g.column = (i / length) as u16;
            g.x = self.x + self.width - 6.0 - (f32::from(g.column) + 0.5) * slot;
            g.y = y;
            if gap > 0.0
                && g.text.starts_with(char::is_alphanumeric)
                && self.title[g.source.end..].starts_with(char::is_alphanumeric)
            {
                g.advance += gap;
            }
            y += g.advance;
            glyphs.push(g);
        }
        glyphs.extend(byline);
        Page {
            index: 0,
            width: 550.0,
            height: 778.0,
            glyphs,
            plates: Vec::new(),
        }
    }
}

pub(super) fn rail_titles(
    glyphs: &mut Vec<Glyph>,
    layout: LayoutOptions,
    title: &str,
    section: &str,
    center: f32,
) {
    let engraved = layout.grid_rows != 0 || layout.black_mouth || layout.side_double;
    for (text, block, y, size, space) in
        [(title, 0, 198., 21.5, 135.), (section, 1, 350., 14., 105.)]
    {
        if !engraved {
            inscription(glyphs, text, block, center, y, size, space);
            continue;
        }
        // Compose the complete rail first, then cut it at the fold. Only the
        // running inscription may be abbreviated; leave the real title intact.
        let capacity = 2 * (space / (10_f32 * 1.035)).floor() as usize;
        let shortened = text
            .grapheme_indices(true)
            .nth(capacity - 1)
            .filter(|(at, g)| at + g.len() < text.len())
            .map(|(at, _)| format!("{}…", &text[..at]));
        let text = shortened.as_deref().unwrap_or(text);
        let start = glyphs.len();
        inscription(glyphs, text, block, 49.75, y, size, space);
        for g in &mut glyphs[start..] {
            g.x += center - 49.75;
        }
    }
}

pub(super) fn inscription(
    glyphs: &mut Vec<Glyph>,
    text: &str,
    block: usize,
    center: f32,
    y: f32,
    size: f32,
    space: f32,
) {
    let length = text.graphemes(true).count();
    let split = center == 49.75 && length > 1 && units(text) * 10.0 > space;
    if split {
        let mid = text
            .grapheme_indices(true)
            .nth(length.div_ceil(2))
            .unwrap()
            .0;
        let (right, left) = text.split_at(mid);
        let size = (space / (units(right).max(units(left)) * 1.035)).min(16.0);
        glyphs.extend(letters(right, block, 59.0, y, size));
        glyphs.extend(letters(left, block, 40.5, y, size).map(|mut g| {
            g.source.start += mid;
            g.source.end += mid;
            g.column = 1;
            g
        }));
    } else {
        glyphs.extend(letters(
            text,
            block,
            center,
            y,
            size.min(space / (units(text).max(1.0) * 1.035)),
        ));
    }
}
