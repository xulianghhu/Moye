//! Manual starts belong to a grapheme, while reading layers and keeps belong
//! to the entire paragraph. Only the derived index uses printing coordinates.
use crate::{edit::after_cut, proof, study::Layer, typography::PITCH, LayoutError, LayoutSession};
use moye_model::{
    Block, BlockKind, FlowChoice, FlowSettings, ParagraphFlow, ReadingLayer, SourcePosition,
    SourceRange, StartRule,
};
use unicode_segmentation::UnicodeSegmentation;

#[cfg(test)]
mod tests;

fn update<K: Ord, V: Default + PartialEq>(items: &mut Vec<(K, V)>, key: K, value: V) {
    match (
        items.binary_search_by(|(k, _)| k.cmp(&key)),
        value == V::default(),
    ) {
        (Ok(i), true) => {
            items.remove(i);
        }
        (Ok(i), false) => items[i].1 = value,
        (Err(i), false) => items.insert(i, (key, value)),
        (Err(_), true) => {}
    }
}

fn start_at(items: &[(SourcePosition, StartRule)], at: SourcePosition) -> StartRule {
    items
        .binary_search_by_key(&at, |&(p, _)| p)
        .map_or(StartRule::Auto, |i| items[i].1)
}

impl LayoutSession {
    pub(super) fn body_pitch(&self) -> f32 {
        self.grid_pitch().unwrap_or(self.options.font_size * PITCH)
    }

    pub fn flow_settings(&self) -> &FlowSettings {
        &self.flow
    }

    fn validate_start(&self, at: SourcePosition) -> Result<(), LayoutError> {
        let block = self
            .source_document()
            .blocks
            .get(at.block)
            .ok_or(LayoutError::InvalidSource)?;
        if at.byte >= block.text.len()
            || !block.text.is_char_boundary(at.byte)
            || !proof::boundary(&block.text, at.byte)
        {
            return Err(LayoutError::InvalidSource);
        }
        // A horizontal marker cannot straddle columns. At most four scalars
        // on either side can belong to one bracketed, three-digit marker.
        let left = block.text[..at.byte]
            .char_indices()
            .rev()
            .nth(3)
            .map_or(0, |(i, _)| i);
        let right = block.text[at.byte..]
            .char_indices()
            .nth(4)
            .map_or(block.text.len(), |(i, _)| at.byte + i);
        if moye_model::note_markers(&block.text[left..right])
            .any(|r| r.start + left < at.byte && at.byte < r.end + left)
        {
            return Err(LayoutError::ProtectedMarker);
        }
        Ok(())
    }

    pub(super) fn validate_block_starts(&self, block: usize) -> Result<(), LayoutError> {
        let starts = &self.flow.starts;
        let first = starts.partition_point(|(at, _)| at.block < block);
        for &(at, _) in starts[first..]
            .iter()
            .take_while(|(at, _)| at.block == block)
        {
            self.validate_start(at)?;
        }
        Ok(())
    }

    fn validate_paragraph(&self, block: usize, rule: ParagraphFlow) -> Result<(), LayoutError> {
        let b = self
            .source_document()
            .blocks
            .get(block)
            .ok_or(LayoutError::InvalidSource)?;
        if b.kind == BlockKind::Heading && rule.layer != ReadingLayer::Auto {
            return Err(LayoutError::InvalidFlow);
        }
        Ok(())
    }

    /// Restore validated settings when opening a manuscript, not as an edit.
    pub fn load_flow_settings(&mut self, settings: FlowSettings) -> Result<(), LayoutError> {
        if self.contents || self.can_restore() {
            return Err(LayoutError::InvalidFlow);
        }
        let mut last = None;
        for &(at, rule) in &settings.starts {
            if rule == StartRule::Auto || last.is_some_and(|p| p >= at) {
                return Err(LayoutError::InvalidFlow);
            }
            self.validate_start(at)?;
            last = Some(at);
        }
        let mut last = None;
        for &(block, rule) in &settings.paragraphs {
            if rule == ParagraphFlow::default() || last.is_some_and(|b| b >= block) {
                return Err(LayoutError::InvalidFlow);
            }
            self.validate_paragraph(block, rule)?;
            last = Some(block);
        }
        let old = std::mem::replace(&mut self.flow, settings);
        if let Err(error) = self.prepare(self.options) {
            self.flow = old;
            return Err(error);
        }
        Ok(())
    }

    pub fn flow_choice(
        &self,
        range: SourceRange,
        expected: &str,
    ) -> Result<FlowChoice, LayoutError> {
        self.check_selection(range, expected)?;
        let at = SourcePosition {
            block: range.block,
            byte: range.start,
        };
        Ok(FlowChoice {
            start: start_at(&self.flow.starts, at),
            paragraph: self.flow.paragraph(range.block),
        })
    }

    pub(super) fn put_flow(&mut self, range: SourceRange, choice: FlowChoice) {
        let at = SourcePosition {
            block: range.block,
            byte: range.start,
        };
        update(&mut self.flow.starts, at, choice.start);
        update(&mut self.flow.paragraphs, range.block, choice.paragraph);
    }

    pub fn set_flow(
        &mut self,
        range: SourceRange,
        expected: &str,
        choice: FlowChoice,
    ) -> Result<(), LayoutError> {
        let old = self.flow_choice(range, expected)?;
        if choice == old {
            return Ok(());
        }
        if choice.start != StartRule::Auto {
            self.validate_start(SourcePosition {
                block: range.block,
                byte: range.start,
            })?;
        }
        self.validate_paragraph(range.block, choice.paragraph)?;
        self.put_flow(range, choice);
        if self.flow.hidden(range.block) {
            if let Err(error) = self.prepare(self.options) {
                self.put_flow(range, old);
                return Err(error);
            }
        } else {
            self.reindex();
        }
        self.edits
            .corrections
            .push(proof::Correction::Flow(range, old));
        Ok(())
    }

    pub fn set_canon_only(&mut self, enabled: bool) -> Result<(), LayoutError> {
        let old = self.flow.canon_only;
        if enabled != old {
            self.flow.canon_only = enabled;
            if let Err(error) = self.prepare(self.options) {
                self.flow.canon_only = old;
                return Err(error);
            }
        }
        Ok(())
    }

    pub(super) fn index_flow(&mut self) {
        self.starts_in_print.clear();
        for &(at, rule) in &self.flow.starts {
            if let Ok(p) = self.printed_position(at, false) {
                self.starts_in_print.push((p, rule));
            }
        }
        for &(block, rule) in &self.flow.paragraphs {
            let Ok(p) = self.printed_position(SourcePosition { block, byte: 0 }, false) else {
                continue;
            };
            let context = &mut self.blocks[p.block];
            context.keep_next = rule.keep_next;
            if rule.layer == ReadingLayer::Auto {
                continue;
            }
            context.reading = rule.layer;
            context.tail = None;
            context.continuation = false;
            context.layer = Layer::Plain;
            if let Some(next) = self.blocks.get_mut(p.block + 1) {
                next.continuation = false;
            }
        }
    }

    pub(super) fn start_rule(&self, source: SourcePosition) -> StartRule {
        start_at(&self.starts_in_print, source)
    }

    pub(super) fn next_start(&self, source: SourcePosition) -> Option<usize> {
        let i = self.starts_in_print.partition_point(|&(p, _)| p <= source);
        let (at, _) = self.starts_in_print.get(i)?;
        (at.block == source.block).then_some(at.byte)
    }

    pub fn has_leaf_breaks(&self) -> bool {
        self.starts_in_print
            .iter()
            .any(|&(_, r)| r == StartRule::Leaf)
    }

    /// Includes the frontier after measured pages. A repeated start represents
    /// a reserved face, not a second copy of the following source character.
    pub fn page_start(&self, index: usize) -> Option<SourcePosition> {
        self.starts.get(index).copied()
    }

    pub fn starts_leaf(&self, index: usize) -> bool {
        (index == 0 || !self.standalone_plate(index - 1))
            && self
                .page_start(index)
                .is_some_and(|p| self.start_rule(p) == StartRule::Leaf)
    }

    /// A book counts its printed contents but not the separate cover.
    pub fn set_first_verso(&mut self, verso: bool) {
        if self.first_verso != verso {
            self.first_verso = verso;
            if self.has_leaf_breaks() {
                self.reset_pagination();
            }
        }
    }

    pub(super) fn leaf_gap(&self, index: usize, source: SourcePosition) -> bool {
        (index % 2 == 1) != self.first_verso && self.start_rule(source) == StartRule::Leaf
    }

    // Probe at most one fresh page, not the entire next paragraph. If a pair
    // is too long, try to keep at least the following opening column.
    pub(super) fn keep_break(
        &self,
        source: SourcePosition,
        remaining: u16,
        scratch: &mut crate::Column,
    ) -> bool {
        let next = source.block + 1;
        if source.byte != 0 || !self.blocks[source.block].keep_next || next == self.blocks.len() {
            return false;
        }
        let mut at = source;
        let mut last = next;
        // A chain longer than a page is a soft constraint, not a reason to
        // scan the rest of the book. Keep the first pair where possible.
        while last + 1 < self.blocks.len()
            && self.blocks[last].keep_next
            && last - source.block < usize::from(self.options.columns)
        {
            last += 1;
        }
        let mut pair = None;
        let mut opening = None;
        for room in 1..=self.options.columns {
            if at != source && self.forces_page(at) {
                break;
            }
            at = self.column(at, scratch, |_, _, _, _| {});
            if at.block > last {
                return room > remaining;
            }
            if at.block > next {
                pair.get_or_insert(room);
            }
            if at.block == next && at.byte > 0 {
                opening.get_or_insert(room);
            }
        }
        pair.or(opening).is_some_and(|n| n > remaining)
    }
}

/// An interior start can follow a one-for-one correction by grapheme ordinal.
/// Do not guess which side of a new word it belongs to on a length change.
pub(super) fn replace_starts(
    settings: &mut FlowSettings,
    range: SourceRange,
    old: &str,
    new: &str,
) -> Result<(), LayoutError> {
    let SourceRange { block, start, end } = range;
    let starts = &mut settings.starts;
    let first = starts.partition_point(|(p, _)| (p.block, p.byte) <= (block, start));
    let rest = &mut starts[first..];
    let interior = rest.partition_point(|(p, _)| (p.block, p.byte) < (block, end));
    if interior != 0 {
        let old: Vec<_> = old.grapheme_indices(true).map(|(i, _)| i).collect();
        let new: Vec<_> = new.grapheme_indices(true).map(|(i, _)| i).collect();
        if old.len() != new.len() {
            return Err(LayoutError::PartialFlow);
        }
        for (p, _) in &mut rest[..interior] {
            p.byte = start + new[old.binary_search(&(p.byte - start)).unwrap()];
        }
    }
    for (p, _) in rest[interior..]
        .iter_mut()
        .take_while(|(p, _)| p.block == block)
    {
        p.byte = p.byte - end + start + new.len();
    }
    Ok(())
}

pub(super) fn cut(settings: &mut FlowSettings, blocks: &[(usize, Block)], cuts: &[SourceRange]) {
    let mut shift = after_cut(blocks, cuts);
    settings.starts.retain_mut(|(p, _)| {
        if let Some(at) = shift(SourceRange {
            block: p.block,
            start: p.byte,
            end: p.byte + 1,
        }) {
            *p = at;
            true
        } else {
            false
        }
    });
    settings.paragraphs.retain_mut(|(block, _)| {
        let removed = blocks.partition_point(|(b, _)| b < block);
        if blocks.get(removed).is_some_and(|(b, _)| b == block) {
            return false;
        }
        *block -= removed;
        true
    });
}
