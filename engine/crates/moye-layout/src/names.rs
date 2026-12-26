//! A name belongs to one occurrence in the original, never to a spelling.
use crate::{edit, LayoutError, LayoutSession};
use moye_model::{Block, Page, SourcePosition, SourceRange};
use std::collections::BTreeSet;
use unicode_segmentation::{GraphemeCursor, UnicodeSegmentation};

#[derive(Default)]
pub(super) struct Names(pub(super) BTreeSet<SourcePosition>);

impl LayoutSession {
    pub fn name_positions(&self) -> impl Iterator<Item = SourcePosition> + '_ {
        self.names.0.iter().copied()
    }

    pub fn load_names(&mut self, positions: Vec<SourcePosition>) -> Result<(), LayoutError> {
        let mut names = Names::default();
        for pos in positions {
            let text = &self
                .source_document()
                .blocks
                .get(pos.block)
                .ok_or(LayoutError::InvalidSource)?
                .text;
            let glyph = text
                .get(pos.byte..)
                .and_then(|tail| tail.graphemes(true).next())
                .ok_or(LayoutError::InvalidSource)?;
            if !Self::valid_name(glyph)
                || GraphemeCursor::new(pos.byte, text.len(), true).is_boundary(text, 0) != Ok(true)
                || !names.0.insert(pos)
            {
                return Err(LayoutError::InvalidName);
            }
        }
        self.names = names;
        Ok(())
    }

    /// Mark or clear complete graphemes in one source block. This is an ink
    /// change only: anchors, page boundaries and note pairs remain valid.
    pub fn set_name(&mut self, range: SourceRange, enabled: bool) -> Result<(), LayoutError> {
        let SourceRange { block, start, end } = range;
        let text = &self
            .source_document()
            .blocks
            .get(block)
            .ok_or(LayoutError::InvalidSource)?
            .text;
        let selected = text.get(start..end).ok_or(LayoutError::InvalidSource)?;
        let boundary =
            |at| GraphemeCursor::new(at, text.len(), true).is_boundary(text, 0) == Ok(true);
        if selected.is_empty()
            || !boundary(start)
            || !boundary(end)
            || enabled && !selected.graphemes(true).all(Self::valid_name)
        {
            return Err(LayoutError::InvalidName);
        }
        let positions = selected
            .grapheme_indices(true)
            .map(|(i, _)| SourcePosition {
                block,
                byte: start + i,
            })
            .collect::<Vec<_>>();
        for pos in positions {
            if enabled {
                self.names.0.insert(pos);
            } else {
                self.names.0.remove(&pos);
            }
        }
        Ok(())
    }

    fn valid_name(glyph: &str) -> bool {
        glyph.chars().next().is_some_and(char::is_alphabetic) || matches!(glyph, "·" | "・")
    }

    pub(super) fn mark_names(&self, page: &mut Page) {
        if self.names.0.is_empty() {
            return;
        }
        for g in &mut page.glyphs {
            let pos = self.source_position(SourcePosition {
                block: g.source.block,
                byte: g.source.start,
            });
            g.name_line = !g.hidden && self.names.0.contains(&pos);
        }
    }
}

impl Names {
    // Consume the same sorted cuts as the text transaction. Keep only removed
    // marks in the undo record so later edits to surviving names are retained.
    pub fn cut(&mut self, blocks: &[(usize, Block)], cuts: &[SourceRange]) -> Self {
        let mut removed = Self::default();
        let mut shift = edit::after_cut(blocks, cuts);
        for pos in std::mem::take(&mut self.0) {
            if let Some(kept) = shift(SourceRange {
                block: pos.block,
                start: pos.byte,
                end: pos.byte + 1,
            }) {
                self.0.insert(kept);
            } else {
                removed.0.insert(pos);
            }
        }
        removed
    }

    pub fn restore(
        &mut self,
        removed: Self,
        blocks: &[(usize, Block)],
        fragments: &[(SourcePosition, String)],
    ) {
        let kept = std::mem::replace(&mut self.0, removed.0);
        self.0
            .extend(kept.into_iter().map(edit::after_restore(blocks, fragments)));
    }
}
