use super::{names::Names, proof::Correction, LayoutError, LayoutSession};
use moye_model::{Block, NoteAnchor, Page, SourcePosition, SourceRange};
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
    anchors: Vec<NoteAnchor>,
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
            anchors: Vec::new(),
            blocks: extract(blocks, &whole),
            units: extract(units, &whole),
            fragments,
        })
    }

    fn revert(self, layout: &mut LayoutSession) {
        layout.edits.corrections = self.preceding;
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
            let first = group[0].0;
            let text = &mut blocks[first.block].text;
            let mut from = first.byte;
            let mut restored = String::new();
            for (pos, fragment) in group {
                restored.push_str(&text[from..pos.byte]);
                restored.push_str(fragment);
                from = pos.byte;
            }
            text.replace_range(first.byte..from, &restored);
        }
    }
}
