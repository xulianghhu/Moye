use super::{names::Names, proof::Correction, LayoutError, LayoutSession};
use moye_model::{Annotation, Block, FlowSettings, NoteAnchor, Page, SourcePosition, SourceRange};
use std::borrow::Cow;
use std::ops::{Range, RangeInclusive};

#[derive(Default)]
pub(super) struct Edits {
    undo: Option<Deletion>,
    earlier: Vec<Deletion>,
    pub corrections: Vec<Correction>,
}

struct Deletion {
    preceding: Vec<Correction>,
    names: Names,
    flow: FlowSettings,
    annotations: Vec<Annotation>,
    anchors: Vec<NoteAnchor>,
    illustrations: crate::illustrations::Removed,
    blocks: Vec<(usize, Block)>,
    units: Vec<(usize, usize)>,
    // Pre-edit block number, byte offset in the surviving text.
    fragments: Vec<(SourcePosition, String)>,
}

impl LayoutSession {
    pub fn remove(&mut self, index: usize, column: Option<u16>) -> Result<(), LayoutError> {
        match column {
            Some(c) => self.remove_columns((index, c), (index, c)),
            None => self.remove_pages(std::iter::once(index..=index)),
        }
    }

    /// Inclusive (page, column) endpoints in either order, both zero-based.
    pub fn remove_columns(
        &mut self,
        start: (usize, u16),
        end: (usize, u16),
    ) -> Result<(), LayoutError> {
        if start.1.max(end.1) >= self.options.columns {
            return Err(LayoutError::InvalidColumn);
        }
        let (first, last) = (start.min(end), start.max(end));
        self.delete(|layout| {
            let mut page = layout.page(first.0).ok_or(LayoutError::InvalidPage)?;
            let mut span = column_span(&page, first.1)?;
            if first != last {
                if first.0 != last.0 {
                    page = layout.page(last.0).ok_or(LayoutError::InvalidPage)?;
                }
                span.end = column_span(&page, last.1)?.end;
            }
            Ok(vec![span])
        })
    }

    /// Resolve the union against the current pagination, without rendering skipped pages.
    pub fn remove_pages(
        &mut self,
        ranges: impl IntoIterator<Item = RangeInclusive<usize>>,
    ) -> Result<(), LayoutError> {
        let mut ranges: Vec<_> = ranges.into_iter().collect();
        if ranges.is_empty() || ranges.iter().any(RangeInclusive::is_empty) {
            return Err(LayoutError::InvalidPageRange);
        }
        ranges.sort_unstable_by_key(|r| *r.start());
        self.delete(|layout| {
            let mut spans: Vec<Range<SourcePosition>> = Vec::new();
            for range in ranges {
                while layout.starts.len() - 1 <= *range.end() {
                    layout.advance(false).ok_or(LayoutError::InvalidPage)?;
                }
                let start = layout.starts[*range.start()];
                let end = layout.starts[*range.end() + 1];
                if layout.standalone_plate(*range.start()) || layout.standalone_plate(*range.end())
                {
                    return Err(LayoutError::InvalidPageRange);
                }
                if start == end {
                    return Err(LayoutError::EmptyFace);
                }
                if let Some(prev) = spans.last_mut().filter(|s| s.end >= start) {
                    prev.end = prev.end.max(end);
                } else {
                    spans.push(start..end);
                }
            }
            Ok(spans)
        })
    }

    fn delete(
        &mut self,
        select: impl FnOnce(&mut Self) -> Result<Vec<Range<SourcePosition>>, LayoutError>,
    ) -> Result<(), LayoutError> {
        // A failed edit must not expose pages visited while checking its endpoints.
        let known = self.starts.len();
        let samples = self.samples;
        let spans = select(self);
        self.starts.truncate(known);
        self.samples = samples;
        let mut cuts = Vec::new();
        for Range { start, end } in spans? {
            let limit = end.block + usize::from(end.byte != 0);
            for i in start.block..limit {
                let cut = self.source_range(SourceRange {
                    block: i,
                    start: if i == start.block { start.byte } else { 0 },
                    end: if i == end.block {
                        end.byte
                    } else {
                        self.document.blocks[i].text.len()
                    },
                });
                if self.source_document().blocks[cut.block]
                    .text
                    .get(cut.start..cut.end)
                    .is_none()
                {
                    return Err(LayoutError::SourceMismatch);
                }
                cuts.push(cut);
            }
        }
        let visible = self.document.blocks.len();
        let (blocks, units) = self.source_blocks_mut();
        let mut deletion = Deletion::apply(blocks, units, visible, &cuts)?;
        deletion.preceding = std::mem::take(&mut self.edits.corrections);
        deletion.names = self.names.cut(&deletion.blocks, &cuts);
        deletion.flow = self.flow.clone();
        crate::rules::cut(&mut self.flow, &deletion.blocks, &cuts);
        deletion.annotations = self.annotations.cut(&deletion.blocks, &cuts);
        deletion.illustrations = self.illustrations.cut(&deletion.blocks, &cuts);
        if !self.note_anchors.is_empty() {
            let mut shift = after_cut(&deletion.blocks, &cuts);
            self.note_anchors.retain_mut(|anchor| {
                if let Some(position) = shift(anchor.source) {
                    move_anchor(anchor, position);
                    true
                } else {
                    deletion.anchors.push(*anchor);
                    false
                }
            });
        }
        // A partial cut can join two fragments into a new note marker or
        // grapheme. Reject rather than leaving a start inside a single cell.
        if !self.flow.starts.is_empty() {
            for group in deletion.fragments.chunk_by(|a, b| a.0.block == b.0.block) {
                let old = group[0].0.block;
                let block = old - deletion.blocks.partition_point(|(i, _)| *i < old);
                if let Err(error) = self.validate_block_starts(block) {
                    deletion.revert(self);
                    return Err(error);
                }
            }
        }
        if let Some(previous) = self.edits.undo.replace(deletion) {
            self.edits.earlier.push(previous);
        }
        self.refresh_document();
        Ok(())
    }
}

fn move_anchor(anchor: &mut NoteAnchor, position: SourcePosition) {
    let s = &mut anchor.source;
    s.block = position.block;
    s.end = position.byte + (s.end - s.start);
    s.start = position.byte;
}

// Consume source-ordered annotations with the same sorted cuts as the text.
// A cut anywhere inside a marker invalidates the entire linked spelling.
pub(super) fn after_cut<'a>(
    blocks: &'a [(usize, Block)],
    cuts: &'a [SourceRange],
) -> impl FnMut(SourceRange) -> Option<SourcePosition> + 'a {
    let mut cuts = cuts.iter().peekable();
    let mut shift = 0;
    let mut previous = None;
    move |SourceRange { block, start, end }| {
        if previous != Some(block) {
            shift = 0;
            previous = Some(block);
        }
        while let Some(cut) = cuts.next_if(|c| (c.block, c.end) <= (block, start)) {
            if cut.block == block {
                shift += cut.end - cut.start;
            }
        }
        let whole = blocks.partition_point(|(i, _)| *i < block);
        if blocks.get(whole).is_some_and(|(i, _)| *i == block)
            || cuts
                .peek()
                .is_some_and(|c| c.block == block && c.start < end)
        {
            None
        } else {
            Some(SourcePosition {
                block: block - whole,
                byte: start - shift,
            })
        }
    }
}

pub(super) fn after_restore<'a>(
    blocks: &'a [(usize, Block)],
    fragments: &'a [(SourcePosition, String)],
) -> impl FnMut(SourcePosition) -> SourcePosition + 'a {
    let mut fragments = fragments.iter().peekable();
    let mut whole = 0;
    let mut shift = 0;
    let mut previous = None;
    move |pos| {
        while blocks
            .get(whole)
            .is_some_and(|(i, _)| *i <= pos.block + whole)
        {
            whole += 1;
        }
        let block = pos.block + whole;
        if previous != Some(block) {
            shift = 0;
            previous = Some(block);
        }
        while let Some((at, s)) =
            fragments.next_if(|(at, _)| (at.block, at.byte) <= (block, pos.byte))
        {
            if at.block == block {
                shift += s.len();
            }
        }
        SourcePosition {
            block,
            byte: pos.byte + shift,
        }
    }
}

impl LayoutSession {
    /// Resolve a surviving manuscript anchor against this session's opening
    /// text, without restoring the book, moving pagination or cloning a draft.
    pub fn opening_paragraph(
        &self,
        mut at: SourcePosition,
    ) -> Result<(SourcePosition, Cow<'_, str>), LayoutError> {
        self.printed_position(at, false)?;
        let current = &self
            .source_document()
            .blocks
            .get(at.block)
            .ok_or(LayoutError::InvalidSource)?
            .text;
        if at.byte >= current.len() || !current.is_char_boundary(at.byte) {
            return Err(LayoutError::InvalidSource);
        }
        let mut text = Cow::Borrowed(current.as_str());
        let mut corrections = &self.edits.corrections;
        let mut deletions = self
            .edits
            .undo
            .iter()
            .chain(self.edits.earlier.iter().rev());
        loop {
            for change in corrections.iter().rev() {
                if let Correction::Proof {
                    range,
                    original: Some(old),
                    ..
                } = change
                {
                    if range.block != at.block {
                        continue;
                    }
                    if at.byte >= range.end {
                        at.byte = at.byte - range.end + range.start + old.len();
                    } else if at.byte >= range.start {
                        // A replacement may have no one-to-one character mapping.
                        at.byte = range.start;
                    }
                    text.to_mut().replace_range(range.start..range.end, old);
                }
            }
            let Some(cut) = deletions.next() else {
                return Ok((at, text));
            };
            // Entry i was removed just before surviving index (old_index - i).
            let (mut lo, mut hi) = (0, cut.blocks.len());
            while lo < hi {
                let mid = (lo + hi) / 2;
                if cut.blocks[mid].0 - mid <= at.block {
                    lo = mid + 1;
                } else {
                    hi = mid;
                }
            }
            at.block += lo;
            let start = cut.fragments.partition_point(|(p, _)| p.block < at.block);
            let end = cut.fragments.partition_point(|(p, _)| p.block <= at.block);
            if start < end {
                let group = &cut.fragments[start..end];
                at.byte += group
                    .iter()
                    .take_while(|(p, _)| p.byte <= at.byte)
                    .map(|(_, s)| s.len())
                    .sum::<usize>();
                restore_fragments(text.to_mut(), group);
            }
            corrections = &cut.preceding;
        }
    }

    pub fn can_undo(&self) -> bool {
        !self.edits.corrections.is_empty() || self.edits.undo.is_some()
    }

    pub fn can_restore(&self) -> bool {
        self.can_undo() || !self.edits.earlier.is_empty()
    }

    pub fn undo(&mut self) -> Result<(), LayoutError> {
        if let Some(change) = self.edits.corrections.pop() {
            if change.revert(self) {
                self.refresh_document();
            }
        } else {
            let deletion = self.edits.undo.take().ok_or(LayoutError::NothingToUndo)?;
            deletion.revert(self);
            self.refresh_document();
        }
        Ok(())
    }

    /// Replay only removed text, newest first; never reopen the source file.
    pub fn restore(&mut self) -> Result<(), LayoutError> {
        if !self.can_restore() {
            return Err(LayoutError::NothingToRestore);
        }
        loop {
            while let Some(change) = self.edits.corrections.pop() {
                change.revert(self);
            }
            let Some(deletion) = self.edits.undo.take().or_else(|| self.edits.earlier.pop()) else {
                break;
            };
            deletion.revert(self);
        }
        self.refresh_document();
        Ok(())
    }
}

fn column_span(page: &Page, column: u16) -> Result<Range<SourcePosition>, LayoutError> {
    let mut glyphs = page.glyphs.iter().filter(|g| g.column == column);
    // Only visible columns can be endpoints, but the cut includes both gloss
    // lanes and every hidden mark before and after the visible characters.
    if !glyphs
        .clone()
        .any(|g| !g.hidden && !g.text.trim().is_empty())
    {
        return Err(LayoutError::InvalidColumn);
    }
    let first = glyphs.next().unwrap().source;
    let last = glyphs.next_back().map_or(first, |g| g.source);
    Ok(SourcePosition {
        block: first.block,
        byte: first.start,
    }..SourcePosition {
        block: last.block,
        byte: last.end,
    })
}

fn extract<T>(items: &mut Vec<T>, whole: &[usize]) -> Vec<(usize, T)> {
    if whole.is_empty() || items.is_empty() {
        return Vec::new();
    }
    let mut removed = Vec::with_capacity(whole.len());
    let mut indices = whole.iter().copied().peekable();
    *items = std::mem::take(items)
        .into_iter()
        .enumerate()
        .filter_map(|(i, item)| {
            if indices.next_if_eq(&i).is_some() {
                removed.push((i, item));
                None
            } else {
                Some(item)
            }
        })
        .collect();
    removed
}

fn reinsert<T>(items: &mut Vec<T>, removed: Vec<(usize, T)>) {
    if removed.is_empty() {
        return;
    }
    let mut restored = Vec::with_capacity(items.len() + removed.len());
    let mut kept = items.drain(..);
    for (index, item) in removed {
        restored.extend(kept.by_ref().take(index - restored.len()));
        restored.push(item);
    }
    restored.extend(kept);
    *items = restored;
}

impl Deletion {
    fn apply(
        blocks: &mut Vec<Block>,
        units: &mut Vec<usize>,
        visible: usize,
        cuts: &[SourceRange],
    ) -> Result<Self, LayoutError> {
        // Several disjoint page ranges can cut the same paragraph. Check all
        // surviving gaps before modifying any text or taking the undo record.
        let mut whole = Vec::new();
        let mut partial = Vec::new();
        for group in cuts.chunk_by(|a, b| a.block == b.block) {
            let index = group[0].block;
            let text = &blocks[index].text;
            let mut from = 0;
            let blank = group.iter().all(|cut| {
                let empty = text[from..cut.start].trim_start().is_empty();
                from = cut.end;
                empty
            }) && text[from..].trim_start().is_empty();
            if blank {
                whole.push(index);
            } else {
                partial.push(group);
            }
        }
        if whole.len() == visible {
            return Err(LayoutError::WouldEmptyDocument);
        }

        let mut fragments = Vec::new();
        for group in partial {
            let block = group[0].block;
            let text = &mut blocks[block].text;
            let start = group[0].start;
            let mut from = start;
            let mut kept = String::new();
            for cut in group {
                kept.push_str(&text[from..cut.start]);
                let pos = SourcePosition {
                    block,
                    byte: start + kept.len(),
                };
                fragments.push((pos, text[cut.start..cut.end].to_owned()));
                from = cut.end;
            }
            text.replace_range(start..from, &kept);
        }

        Ok(Self {
            preceding: Vec::new(),
            names: Names::default(),
            flow: FlowSettings::default(),
            annotations: Vec::new(),
            anchors: Vec::new(),
            illustrations: Default::default(),
            blocks: extract(blocks, &whole),
            units: extract(units, &whole),
            fragments,
        })
    }

    fn revert(self, layout: &mut LayoutSession) {
        layout.edits.corrections = self.preceding;
        layout.flow = FlowSettings {
            canon_only: layout.flow.canon_only,
            ..self.flow
        };
        layout
            .annotations
            .restore(self.annotations, &self.blocks, &self.fragments);
        layout
            .illustrations
            .restore(self.illustrations, &self.blocks, &self.fragments);
        layout
            .names
            .restore(self.names, &self.blocks, &self.fragments);
        if !layout.note_anchors.is_empty() {
            let mut shift = after_restore(&self.blocks, &self.fragments);
            for anchor in &mut layout.note_anchors {
                let position = shift(SourcePosition {
                    block: anchor.source.block,
                    byte: anchor.source.start,
                });
                move_anchor(anchor, position);
            }
        }
        if !self.anchors.is_empty() {
            layout.note_anchors.extend(self.anchors);
            layout
                .note_anchors
                .sort_unstable_by_key(|a| (a.source.block, a.source.start));
        }
        let (blocks, units) = layout.source_blocks_mut();
        reinsert(blocks, self.blocks);
        reinsert(units, self.units);
        for group in self.fragments.chunk_by(|a, b| a.0.block == b.0.block) {
            restore_fragments(&mut blocks[group[0].0.block].text, group);
        }
    }
}

fn restore_fragments(text: &mut String, group: &[(SourcePosition, String)]) {
    let start = group[0].0.byte;
    let mut from = start;
    let mut restored = String::new();
    for (pos, fragment) in group {
        restored.push_str(&text[from..pos.byte]);
        restored.push_str(fragment);
        from = pos.byte;
    }
    text.replace_range(start..from, &restored);
}

#[cfg(test)]
mod tests {
    use super::*;
    use moye_model::{Document, LayoutOptions};

    #[test]
    fn opening_text_reverses_interleaved_corrections_and_whole_and_partial_cuts() {
        let opening = format!("原，{}尾。", "溪".repeat(80));
        let mut layout = LayoutSession::new(
            Document {
                blocks: vec![
                    Block::paragraph("序"),
                    Block::paragraph("序"),
                    Block::paragraph(&opening),
                ],
                ..Default::default()
            },
            LayoutOptions {
                columns: 1,
                ..Default::default()
            },
        )
        .unwrap();
        let first = |block| SourceRange {
            block,
            start: 0,
            end: 3,
        };
        layout.replace(first(2), "原", "新𠀀文").unwrap();
        layout.remove_pages(std::iter::once(0..=1)).unwrap();
        layout.replace(first(0), "新", "校訂").unwrap();
        layout.remove(0, Some(0)).unwrap();
        let check = |layout: &LayoutSession, block: usize| {
            let current = &layout.source_document().blocks[block].text;
            let (at, text) = layout
                .opening_paragraph(SourcePosition {
                    block,
                    byte: current.find('尾').unwrap(),
                })
                .unwrap();
            assert_eq!(
                at,
                SourcePosition {
                    block: 2,
                    byte: opening.find('尾').unwrap()
                }
            );
            assert_eq!(text, opening);
        };
        let progress = layout.progress();
        check(&layout, 0);
        assert_eq!(layout.progress(), progress);
        layout.undo().unwrap();
        check(&layout, 0);
        layout.undo().unwrap();
        check(&layout, 0);
        layout.restore().unwrap();
        check(&layout, 2);
        assert!(!layout.can_restore());
    }
}
