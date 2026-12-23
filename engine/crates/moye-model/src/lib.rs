//! Shared document and positioned page data. No renderer or FFI dependencies.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Document {
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub author: String,
    pub blocks: Vec<Block>,
}

impl Document {
    pub fn outline(&self) -> Vec<OutlineEntry> {
        self.blocks
            .iter()
            .enumerate()
            .filter(|(_, b)| b.kind == BlockKind::Heading)
            .map(|(block, b)| OutlineEntry {
                block,
                byte: 0,
                level: b.level,
                title: b.text.clone(),
                bookmark_only: false,
            })
            .collect()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BlockKind {
    #[default]
    Paragraph,
    Heading,
    Verse,
    Lyric,
    Note,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Block {
    pub text: String,
    #[serde(default)]
    pub kind: BlockKind,
    /// Heading depth (1..=6), zero for all other kinds.
    #[serde(default)]
    pub level: u8,
}

impl Block {
    pub fn paragraph(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            kind: BlockKind::Paragraph,
            level: 0,
        }
    }

    pub fn heading(level: u8, text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            kind: BlockKind::Heading,
            level,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutlineEntry {
    pub block: usize,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub byte: usize,
    pub level: u8,
    pub title: String,
    /// Editorial landmarks belong in navigation, not the printed contents.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub bookmark_only: bool,
}

fn is_zero(value: &usize) -> bool {
    *value == 0
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SourcePosition {
    pub block: usize,
    /// UTF-8 byte offset within `Document.blocks[block].text`.
    pub byte: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceRange {
    pub block: usize,
    /// Half-open UTF-8 byte range in one block.
    pub start: usize,
    pub end: usize,
}

/// Hit box on the supplied body page, with the peer in source coordinates.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct NoteLink {
    pub source: SourceRange,
    pub target: SourcePosition,
    pub definition: bool,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Punctuation {
    #[default]
    Original,
    Vermilion,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct LayoutOptions {
    pub columns: u16,
    pub font_size: f32,
    pub punctuation: Punctuation,
    pub half_rail: bool,
    pub smart: bool,
    pub traditional: bool,
    pub omit_copyright: bool,
}

impl Default for LayoutOptions {
    fn default() -> Self {
        Self {
            columns: 11,
            font_size: 29.5,
            punctuation: Punctuation::Original,
            half_rail: false,
            smart: true,
            traditional: false,
            omit_copyright: false,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Lane {
    Main,
    GlossRight,
    GlossLeft,
}

/// A positioned grapheme, not a platform font glyph ID. x is its horizontal
/// centre, y is its top. Invisible text still participates in reading order.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Glyph {
    pub text: String,
    pub source: SourceRange,
    pub column: u16,
    pub x: f32,
    pub y: f32,
    pub advance: f32,
    pub font_size: f32,
    pub kind: BlockKind,
    pub lane: Lane,
    /// Prefer the InkWood face independently of the mark's colour.
    #[serde(default)]
    pub wood: bool,
    /// Use the prepared outline as-is instead of the usual clockwise turn.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub upright: bool,
    pub vermilion: bool,
    pub hidden: bool,
    pub wave: bool,
}

/// An editorial seal. Its glyphs are ornaments, not extra manuscript text.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Stamp {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub stroke_width: f32,
    pub glyphs: Vec<Glyph>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Page {
    pub index: usize,
    pub width: f32,
    pub height: f32,
    pub glyphs: Vec<Glyph>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LayoutProgress {
    pub ready_pages: usize,
    pub total_pages: Option<usize>,
}
