use super::{Glyph, SourceRange};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AnnotationKind {
    Circle,
    Dot,
    Sideline,
    Brow,
    Summary,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Ink {
    Vermilion,
    Black,
}

/// Only the manuscript anchor and the author's ink belong to the saved work.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Annotation {
    pub range: SourceRange,
    pub kind: AnnotationKind,
    pub ink: Ink,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub text: String,
}

#[derive(Clone, Copy, Debug, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MarkShape {
    Circle,
    Dot,
    Sideline,
}

/// Centre, horizontal radius and vertical radius, in final sheet points.
#[derive(Clone, Copy, Debug, Serialize)]
pub struct AnnotationMark {
    pub shape: MarkShape,
    pub ink: Ink,
    pub x: f32,
    pub y: f32,
    pub rx: f32,
    pub ry: f32,
}

#[derive(Default, Debug, Serialize)]
pub struct AnnotationLayer {
    pub marks: Vec<AnnotationMark>,
    pub glyphs: Vec<Glyph>,
}

impl AnnotationLayer {
    pub fn is_empty(&self) -> bool {
        self.marks.is_empty() && self.glyphs.is_empty()
    }
}
