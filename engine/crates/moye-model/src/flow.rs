use crate::SourcePosition;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StartRule {
    #[default]
    Auto,
    Column,
    Lower,
    Page,
    Leaf,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReadingLayer {
    #[default]
    Auto,
    Canon,
    Gloss,
    Commentary,
}

impl ReadingLayer {
    pub fn is_commentary(self) -> bool {
        matches!(self, Self::Gloss | Self::Commentary)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ParagraphFlow {
    pub layer: ReadingLayer,
    pub keep_next: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FlowChoice {
    pub start: StartRule,
    pub paragraph: ParagraphFlow,
}

/// Sparse, strictly ordered manuscript positions, never printed page numbers.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FlowSettings {
    pub starts: Vec<(SourcePosition, StartRule)>,
    pub paragraphs: Vec<(usize, ParagraphFlow)>,
    pub canon_only: bool,
}

impl FlowSettings {
    pub fn paragraph(&self, block: usize) -> ParagraphFlow {
        self.paragraphs
            .binary_search_by_key(&block, |&(b, _)| b)
            .map_or_else(|_| ParagraphFlow::default(), |i| self.paragraphs[i].1)
    }

    pub fn hidden(&self, block: usize) -> bool {
        self.canon_only && self.paragraph(block).layer.is_commentary()
    }
}
