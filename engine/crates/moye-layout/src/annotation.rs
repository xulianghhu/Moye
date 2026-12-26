//! Editable ink is indexed by the manuscript, never by a rendered page.
mod paint;
#[cfg(test)]
mod tests;

use crate::{edit, proof, LayoutError, LayoutSession};
use moye_model::{Annotation, AnnotationKind, Block, BlockKind, SourcePosition, SourceRange};
use std::cell::OnceCell;
use unicode_segmentation::UnicodeSegmentation;

#[derive(Default)]
pub(super) struct Annotations {
    items: Vec<Annotation>,
    pub ends: OnceCell<Vec<(SourcePosition, usize)>>,
    hidden: bool,
}

fn slot(kind: AnnotationKind) -> usize {
    match kind {
        AnnotationKind::Circle | AnnotationKind::Dot | AnnotationKind::Sideline => 0,
        AnnotationKind::Brow => 1,
        AnnotationKind::Summary => 2,
    }
}

fn key(a: &Annotation) -> (usize, usize, usize) {
    (a.range.block, a.range.start, slot(a.kind))
}

fn validate(a: &Annotation, blocks: &[Block]) -> Result<(), LayoutError> {
    let SourceRange { block, start, end } = a.range;
    let text = &blocks.get(block).ok_or(LayoutError::InvalidSource)?.text;
    let selected = text.get(start..end).ok_or(LayoutError::InvalidSource)?;
    let max = match a.kind {
        AnnotationKind::Brow => 32,
        AnnotationKind::Summary => 64,
        _ => 0,
    };
    if selected.trim().is_empty()
        || !proof::boundary(text, start)
        || !proof::boundary(text, end)
        || (max > 0 && a.text.trim().is_empty())
        || a.text.graphemes(true).nth(max).is_some()
        || a.text.chars().any(|c| {
            c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{fffe}' | '\u{ffff}')
        })
    {
        return Err(LayoutError::InvalidAnnotation);
    }
    Ok(())
}

pub(super) struct Change {
    index: usize,
    old: Option<Annotation>,
    inserted: bool,
    pub range: SourceRange,
}

impl Change {
    pub fn revert(self, layout: &mut LayoutSession) {
        let annotations = &mut layout.annotations;
        if self.inserted {
            annotations.items.remove(self.index);
        }
        if let Some(old) = self.old {
            annotations.items.insert(self.index, old);
        }
        annotations.ends.take();
    }
}

impl LayoutSession {
    pub fn annotations(&self) -> &[Annotation] {
        &self.annotations.items
    }

    /// Restore the initial ink for a newly opened manuscript, not an edit.
    pub fn load_annotations(&mut self, mut items: Vec<Annotation>) -> Result<(), LayoutError> {
        if self.contents || self.can_restore() {
            return Err(LayoutError::InvalidAnnotation);
        }
        items.sort_by_key(key);
        let mut ends = [(0, 0); 3];
        for a in &items {
            validate(a, &self.source_document().blocks)?;
            let end = &mut ends[slot(a.kind)];
            if *end > (a.range.block, a.range.start) {
                return Err(LayoutError::AnnotationConflict);
            }
            *end = (a.range.block, a.range.end);
        }
        self.annotations.items = items;
        self.annotations.ends.take();
        Ok(())
    }

    pub fn annotations_visible(&self) -> bool {
        !self.annotations.hidden
    }

    pub fn show_annotations(&mut self, show: bool) {
        self.annotations.hidden = !show;
    }

    fn annotation_visible_block(&self, block: usize) -> bool {
        !self.flow.hidden(block)
            && (!self.options.omit_copyright
                || self.copyright_units.get(block).is_none_or(|&u| u == 0))
    }

    // A section follows explicit manuscript headings, independent of smart
    // typography. A summary can be reopened from any word in that section.
    fn matching(&self, range: SourceRange, layer: usize) -> Option<usize> {
        let items = self.annotations();
        let start = items.partition_point(|a| a.range.block < range.block);
        let hit = (start..items.len())
            .take_while(|&i| {
                (items[i].range.block, items[i].range.start) < (range.block, range.end)
            })
            .find(|&i| slot(items[i].kind) == layer && items[i].range.end > range.start);
        if layer != slot(AnnotationKind::Summary) || hit.is_some() {
            return hit;
        }
        let ends = self.summary_ends();
        let (_, i) = ends.get(ends.partition_point(|(p, _)| p.block < range.block))?;
        let anchor = items[*i].range.block;
        let different = anchor > range.block
            && self.source_document().blocks[range.block + 1..=anchor]
                .iter()
                .any(|b| b.kind == BlockKind::Heading);
        (!different).then_some(*i)
    }

    pub fn annotations_at(
        &self,
        range: SourceRange,
        expected: &str,
    ) -> Result<Vec<Annotation>, LayoutError> {
        self.check_selection(range, expected)?;
        Ok((0..3)
            .filter_map(|layer| self.matching(range, layer))
            .map(|i| self.annotations()[i].clone())
            .collect())
    }

    pub fn annotate(
        &mut self,
        mut item: Annotation,
        expected: &str,
        remove: bool,
    ) -> Result<(), LayoutError> {
        let range = item.range;
        self.check_selection(range, expected)?;
        let layer = slot(item.kind);
        let found = self.matching(range, layer);
        if let Some(i) = found {
            let old = &self.annotations()[i];
            if item.kind != AnnotationKind::Summary
                && (old.range.start > range.start || old.range.end < range.end)
            {
                return Err(LayoutError::AnnotationConflict);
            }
            item.range = old.range;
            if !remove && *old == item {
                return Ok(());
            }
        } else if remove {
            return Err(LayoutError::StaleSelection);
        }
        if !remove {
            validate(&item, &self.source_document().blocks)?;
        }
        let items = &mut self.annotations.items;
        if items.is_empty() {
            self.annotations.hidden = false;
        }
        let index = found.unwrap_or_else(|| items.partition_point(|a| key(a) < key(&item)));
        let old = found.map(|i| items.remove(i));
        if !remove {
            items.insert(index, item);
        }
        self.annotations.ends.take();
        self.edits
            .corrections
            .push(proof::Correction::Annotation(Change {
                index,
                old,
                inserted: !remove,
                range,
            }));
        Ok(())
    }

    /// Map internal boundaries by grapheme only for a one-to-one replacement.
    /// Moving both external boundaries is unambiguous even if the count changes.
    pub(super) fn revised_annotations(
        &self,
        range: SourceRange,
        before: &str,
        after: &str,
    ) -> Result<Vec<(usize, SourceRange)>, LayoutError> {
        let SourceRange { block, start, end } = range;
        let text = &self.source_document().blocks[block].text;
        let mut internal = Vec::new();
        let first = self
            .annotations()
            .partition_point(|a| a.range.block < block);
        for (i, a) in self
            .annotations()
            .iter()
            .enumerate()
            .skip(first)
            .take_while(|(_, a)| a.range.block == block && a.range.start < end)
        {
            let r = a.range;
            if r.end <= start {
                continue;
            }
            let map = |at| {
                if at <= start {
                    return Ok(at);
                }
                if at >= end {
                    return Ok(at - end + start + after.len());
                }
                if before.graphemes(true).count() != after.graphemes(true).count() {
                    return Err(LayoutError::AnnotationConflict);
                }
                let n = before[..at - start].graphemes(true).count();
                Ok(start
                    + after
                        .grapheme_indices(true)
                        .nth(n)
                        .ok_or(LayoutError::AnnotationConflict)?
                        .0)
            };
            let new = SourceRange {
                block,
                start: map(r.start)?,
                end: map(r.end)?,
            };
            if text[new.start..new.end].trim().is_empty()
                || !proof::boundary(text, new.start)
                || !proof::boundary(text, new.end)
            {
                return Err(LayoutError::AnnotationConflict);
            }
            internal.push((i, new));
        }
        Ok(internal)
    }
}

impl Annotations {
    pub fn shift(
        &mut self,
        range: SourceRange,
        new_end: usize,
        internal: &mut [(usize, SourceRange)],
    ) {
        let SourceRange { block, end, .. } = range;
        let first = self
            .items
            .partition_point(|a| (a.range.block, a.range.start) < (block, end));
        for a in self.items[first..]
            .iter_mut()
            .take_while(|a| a.range.block == block)
        {
            a.range.start = a.range.start - end + new_end;
            a.range.end = a.range.end - end + new_end;
        }
        for (i, new) in internal {
            std::mem::swap(&mut self.items[*i].range, new);
        }
    }

    pub fn cut(&mut self, blocks: &[(usize, Block)], cuts: &[SourceRange]) -> Vec<Annotation> {
        let mut removed = Vec::new();
        let mut shift = edit::after_cut(blocks, cuts);
        self.items = std::mem::take(&mut self.items)
            .into_iter()
            .filter_map(|mut a| {
                if let Some(at) = shift(a.range) {
                    move_to(&mut a, at);
                    Some(a)
                } else {
                    removed.push(a);
                    None
                }
            })
            .collect();
        removed
    }

    pub fn restore(
        &mut self,
        removed: Vec<Annotation>,
        blocks: &[(usize, Block)],
        fragments: &[(SourcePosition, String)],
    ) {
        let mut shift = edit::after_restore(blocks, fragments);
        for a in &mut self.items {
            let at = shift(SourcePosition {
                block: a.range.block,
                byte: a.range.start,
            });
            move_to(a, at);
        }
        if !removed.is_empty() {
            self.items.extend(removed);
            self.items.sort_by_key(key);
        }
    }
}

fn move_to(a: &mut Annotation, at: SourcePosition) {
    a.range.block = at.block;
    a.range.end = at.byte + (a.range.end - a.range.start);
    a.range.start = at.byte;
}
