//! The printable view borrows its identity from the editable manuscript, not
//! from a reverse conversion. Unprocessed sessions keep just one document.

use super::{LayoutError, LayoutSession};
use moye_model::{
    Block, Document, FlowSettings, LayoutOptions, NoteAnchor, SourcePosition, SourceRange,
};
use std::ops::Range;
use std::sync::LazyLock;
use zhhz::{dict::group_longest_prefix, Dict};

// OpenCC S2T uses the first matching dictionary, even if a lower-priority
// dictionary would have a longer match at the same position.
static S2T: LazyLock<Option<[Dict; 3]>> = LazyLock::new(|| {
    Some([
        dictionary("STPhrases_GeneratedFromRegionalPhrases")?,
        dictionary("STPhrases")?,
        dictionary("STCharacters")?,
    ])
});

fn dictionary(name: &str) -> Option<Dict> {
    let data = zhhz::data::dict_text_patched(name)?;
    // Validate each match: a contraction and an expansion must never cancel
    // out in the same paragraph and silently move an edit.
    for line in data
        .lines()
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
    {
        let (key, values) = line.split_once('\t')?;
        let value = values.split_whitespace().next()?;
        if key.chars().count() != value.chars().count() {
            return None;
        }
    }
    Some(Dict::from_text(&data))
}

fn convert(dict: &[Dict], mut text: &str) -> String {
    let mut output = String::with_capacity(text.len());
    while !text.is_empty() {
        if let Some((len, value)) = group_longest_prefix(dict, text) {
            output.push_str(value);
            text = &text[len..];
        } else {
            let c = text.chars().next().unwrap();
            output.push(c);
            text = &text[c.len_utf8()..];
        }
    }
    output
}

struct Shift {
    block: usize,
    original: usize,
    printed: usize,
}

pub(super) struct Source {
    document: Document,
    dict: Option<&'static [Dict]>,
    shifts: Vec<Shift>,
    visible: Vec<usize>,
    skipped: usize,
}

impl Source {
    fn render(&mut self, units: &[usize], flow: &FlowSettings) -> Document {
        let render_text = |text: &str| {
            self.dict
                .map_or_else(|| text.to_owned(), |d| convert(d, text))
        };
        self.shifts.clear();
        self.visible.clear();
        self.skipped = 0;
        let mut last_unit = 0;
        let mut blocks = Vec::with_capacity(self.document.blocks.len());
        for (block, input) in self.document.blocks.iter().enumerate() {
            if !units.is_empty() {
                let unit = units[block];
                if unit != 0 {
                    if unit != last_unit {
                        self.skipped += 1;
                        last_unit = unit;
                    }
                    continue;
                }
            }
            if flow.hidden(block) {
                continue;
            }
            if !units.is_empty() || flow.canon_only {
                self.visible.push(block);
            }
            let text = render_text(&input.text);
            if text != input.text {
                // Only a change of UTF-8 width needs an entry. Record the
                // boundary *after* that scalar, including inside a phrase.
                for ((i, a), (j, b)) in input.text.char_indices().zip(text.char_indices()) {
                    if a.len_utf8() != b.len_utf8() {
                        self.shifts.push(Shift {
                            block,
                            original: i + a.len_utf8(),
                            printed: j + b.len_utf8(),
                        });
                    }
                }
            }
            blocks.push(Block { text, ..*input });
        }
        Document {
            title: render_text(&self.document.title),
            author: render_text(&self.document.author),
            blocks,
        }
    }

    fn offset(
        &self,
        block: usize,
        byte: usize,
        from: fn(&Shift) -> usize,
        to: fn(&Shift) -> usize,
    ) -> usize {
        let n = self
            .shifts
            .partition_point(|s| (s.block, from(s)) <= (block, byte));
        match self.shifts[..n].last() {
            Some(s) if s.block == block => to(s) + (byte - from(s)),
            _ => byte,
        }
    }
}

impl LayoutSession {
    pub(super) fn prepare(&mut self, options: LayoutOptions) -> Result<(), LayoutError> {
        let filter = options.omit_copyright && !self.copyright_units.is_empty();
        if filter && !self.copyright_units.contains(&0) {
            return Err(LayoutError::NoVisibleContent);
        }
        if self.flow.canon_only
            && !(0..self.source_document().blocks.len())
                .any(|b| (!filter || self.copyright_units[b] == 0) && !self.flow.hidden(b))
        {
            return Err(LayoutError::EmptyCanon);
        }
        let dict = if options.traditional && !self.source_s2t {
            Some(S2T.as_ref().ok_or(LayoutError::SourceMismatch)?.as_slice())
        } else {
            None
        };
        if dict.is_some() || filter || self.flow.canon_only {
            let source = self.source.get_or_insert_with(|| Source {
                document: std::mem::take(&mut self.document),
                dict,
                shifts: Vec::new(),
                visible: Vec::new(),
                skipped: 0,
            });
            source.dict = dict;
        } else if let Some(source) = self.source.take() {
            self.document = source.document;
        }
        self.options = options;
        self.refresh_document();
        Ok(())
    }

    pub(super) fn refresh_document(&mut self) {
        if let Some(source) = &mut self.source {
            let units = if self.options.omit_copyright {
                self.copyright_units.as_slice()
            } else {
                &[]
            };
            self.document = source.render(units, &self.flow);
            // Undo can restore the only visible paragraph to a hidden layer.
            // In that case reopen the combined view rather than lose the text.
            if self.document.blocks.is_empty() && self.flow.canon_only {
                self.flow.canon_only = false;
                self.document = source.render(units, &self.flow);
            }
        }
        self.reindex();
    }

    pub fn skipped_copyright_units(&self) -> usize {
        self.source.as_ref().map_or(0, |source| source.skipped)
    }

    /// A reprint retains the conversion even if the switch is now off.
    pub fn s2t_applied(&self) -> bool {
        self.source_s2t || self.options.traditional
    }

    pub fn traditional_notice(&self) -> Option<&'static str> {
        self.options.traditional.then_some(if self.source_s2t {
            "原稿已简转繁，沿用书中用字，未重复转换。"
        } else {
            "已使用本地词典简转繁，请核对专名与多义字。"
        })
    }

    /// The current edits in their original spelling, before presentation changes.
    pub fn source_document(&self) -> &Document {
        self.source.as_ref().map_or(&self.document, |s| &s.document)
    }

    pub fn source_s2t(&self) -> bool {
        self.source_s2t
    }

    pub fn note_anchors(&self) -> &[NoteAnchor] {
        &self.note_anchors
    }

    /// Rebuild independent units after cuts, even when the filter is off.
    pub fn copyright_ranges(&self) -> Vec<Range<usize>> {
        let mut ranges = Vec::new();
        let mut start = 0;
        for unit in self.copyright_units.chunk_by(|a, b| a == b) {
            let end = start + unit.len();
            if unit[0] != 0 {
                ranges.push(start..end);
            }
            start = end;
        }
        ranges
    }

    pub(super) fn source_blocks_mut(&mut self) -> (&mut Vec<Block>, &mut Vec<usize>) {
        let blocks = self
            .source
            .as_mut()
            .map_or(&mut self.document.blocks, |s| &mut s.document.blocks);
        (blocks, &mut self.copyright_units)
    }

    /// Translate a glyph or outline anchor from the printable view to the manuscript.
    pub fn source_position(&self, mut position: SourcePosition) -> SourcePosition {
        if let Some(source) = &self.source {
            if !source.visible.is_empty() {
                // The page frontier may also be the one-past-the-end block.
                position.block = if position.block == source.visible.len() {
                    source.document.blocks.len()
                } else {
                    source.visible[position.block]
                };
            }
            position.byte =
                source.offset(position.block, position.byte, |s| s.printed, |s| s.original);
        }
        position
    }

    /// Translate both boundaries; a glyph can change UTF-8 width.
    pub fn source_range(&self, range: SourceRange) -> SourceRange {
        let at = |byte| {
            self.source_position(SourcePosition {
                block: range.block,
                byte,
            })
        };
        let start = at(range.start);
        SourceRange {
            block: start.block,
            start: start.byte,
            end: at(range.end).byte,
        }
    }

    pub(super) fn printed_position(
        &self,
        mut position: SourcePosition,
        retain: bool,
    ) -> Result<SourcePosition, LayoutError> {
        if let Some(source) = &self.source {
            let Some(block) = source.document.blocks.get(position.block) else {
                return Err(LayoutError::InvalidSource);
            };
            if position.byte >= block.text.len() || !block.text.is_char_boundary(position.byte) {
                return Err(LayoutError::InvalidSource);
            }
            position.byte =
                source.offset(position.block, position.byte, |s| s.original, |s| s.printed);
            if !source.visible.is_empty() {
                position.block = match source.visible.binary_search(&position.block) {
                    Ok(index) => index,
                    Err(index) if retain => {
                        // The insertion point is the next visible block. At EOF
                        // the previous block is the last one in the view.
                        position.byte = 0;
                        index.min(source.visible.len() - 1)
                    }
                    Err(_) => return Err(LayoutError::HiddenSource),
                };
            }
        }
        Ok(position)
    }

    /// Strict lookup for navigation and edits; never redirect a hidden anchor.
    pub fn locate_source(&mut self, position: SourcePosition) -> Result<usize, LayoutError> {
        self.locate(self.printed_position(position, false)?)
    }

    /// Restore the reading position after reconfiguration, in manuscript coordinates.
    pub fn locate_retained(
        &mut self,
        position: SourcePosition,
    ) -> Result<(usize, SourcePosition), LayoutError> {
        let printed = self.printed_position(position, true)?;
        Ok((self.locate(printed)?, self.source_position(printed)))
    }
}
