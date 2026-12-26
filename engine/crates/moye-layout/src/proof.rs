//! In-place corrections are addressed in the unconverted, edited manuscript.
use crate::{typography::proof_stop, LayoutError, LayoutSession};
use moye_model::{FlowChoice, Lane, Page, Punctuation, SourcePosition, SourceRange};
use unicode_segmentation::{GraphemeCursor, UnicodeSegmentation};

pub(super) enum Correction {
    Proof {
        range: SourceRange,
        original: Option<String>,
        marks: Vec<usize>,
        annotations: Vec<(usize, SourceRange)>,
        illustration: Option<crate::illustrations::Change>,
    },
    Flow(SourceRange, FlowChoice),
    Annotation(crate::annotation::Change),
    Illustration(SourceRange, crate::illustrations::Change),
}

pub(super) fn boundary(text: &str, byte: usize) -> bool {
    GraphemeCursor::new(byte, text.len(), true).is_boundary(text, 0) == Ok(true)
}

impl LayoutSession {
    /// Indices in the printed page, before source ranges are mapped back to
    /// the manuscript. A hidden lyric break is not a punctuation mark.
    pub fn proof_stops(&self, page: &Page) -> Vec<usize> {
        let style = self.options.punctuation;
        if self.contents || style == Punctuation::Original {
            return Vec::new();
        }
        page.glyphs
            .iter()
            .enumerate()
            .filter(|(_, g)| g.hidden && g.advance == 0.0)
            .filter(|(_, g)| style == Punctuation::Plain || g.lane != Lane::Main)
            .filter_map(|(i, g)| {
                let SourceRange { block, start, end } = g.source;
                let text = &self.document.blocks.get(block)?.text;
                let c = text.get(start..end)?.chars().next()?;
                proof_stop(text, start, c).then_some(i)
            })
            .collect()
    }

    pub(super) fn check_selection(
        &self,
        range: SourceRange,
        expected: &str,
    ) -> Result<(), LayoutError> {
        let SourceRange { block, start, end } = range;
        let text = &self
            .source_document()
            .blocks
            .get(block)
            .ok_or(LayoutError::InvalidSource)?
            .text;
        if text.get(start..end).ok_or(LayoutError::InvalidSource)? != expected {
            return Err(LayoutError::StaleSelection);
        }
        if self.contents || expected.is_empty() || !boundary(text, start) || !boundary(text, end) {
            return Err(LayoutError::InvalidCorrection);
        }
        if self.flow.hidden(block)
            || self.options.omit_copyright
                && self.copyright_units.get(block).is_some_and(|&id| id != 0)
        {
            return Err(LayoutError::HiddenSource);
        }
        Ok(())
    }

    fn marked_bytes(&self, range: SourceRange) -> Vec<usize> {
        let pos = |byte| SourcePosition {
            block: range.block,
            byte,
        };
        self.names
            .0
            .range(pos(range.start)..pos(range.end))
            .map(|p| p.byte)
            .collect()
    }

    pub fn mark_name(
        &mut self,
        range: SourceRange,
        expected: &str,
        enabled: bool,
    ) -> Result<(), LayoutError> {
        self.check_selection(range, expected)?;
        let marks = self.marked_bytes(range);
        self.set_name(range, enabled)?;
        if marks != self.marked_bytes(range) {
            self.edits.corrections.push(Correction::Proof {
                range,
                original: None,
                marks,
                annotations: Vec::new(),
                illustration: None,
            });
        }
        Ok(())
    }

    pub fn replace(
        &mut self,
        range: SourceRange,
        expected: &str,
        replacement: &str,
    ) -> Result<(), LayoutError> {
        self.check_selection(range, expected)?;
        let SourceRange { block, start, end } = range;
        if replacement == expected
            || replacement.trim().is_empty()
            || replacement.chars().any(|c| {
                c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{fffe}' | '\u{ffff}')
            })
            || [expected, replacement]
                .iter()
                .any(|s| s.graphemes(true).nth(128).is_some())
        {
            return Err(LayoutError::InvalidCorrection);
        }
        let touched = |s: SourceRange| s.block == block && s.start < end && start < s.end;
        let i = self
            .note_anchors
            .partition_point(|a| (a.source.block, a.source.end) <= (block, start));
        if self.note_anchors.get(i).is_some_and(|a| touched(a.source)) {
            return Err(LayoutError::ProtectedMarker);
        }
        let marks = self.marked_bytes(range);
        let revised = SourceRange {
            end: start + replacement.len(),
            ..range
        };
        let mut next = Vec::new();
        if !marks.is_empty() {
            let all = marks.len() == expected.graphemes(true).count();
            let old: Vec<_> = expected
                .grapheme_indices(true)
                .map(|(at, _)| start + at)
                .collect();
            let same_count = replacement.graphemes(true).count() == old.len();
            if !all && !same_count {
                return Err(LayoutError::PartialName);
            }
            for (i, (at, g)) in replacement.grapheme_indices(true).enumerate() {
                if (all || marks.binary_search(&old[i]).is_ok())
                    && (g.chars().next().unwrap().is_alphabetic() || matches!(g, "·" | "・"))
                {
                    next.push(start + at);
                }
            }
        }
        let text = &mut self.source_blocks_mut().0[block].text;
        text.replace_range(start..end, replacement);
        if !boundary(text, start) || !boundary(text, revised.end) {
            text.replace_range(start..revised.end, expected);
            return Err(LayoutError::InvalidCorrection);
        }
        let mut annotations = self
            .revised_annotations(range, expected, replacement)
            .inspect_err(|_| {
                self.source_blocks_mut().0[block]
                    .text
                    .replace_range(start..revised.end, expected);
            })?;
        if let Err(error) =
            crate::rules::replace_starts(&mut self.flow, range, expected, replacement)
        {
            self.source_blocks_mut().0[block]
                .text
                .replace_range(start..revised.end, expected);
            return Err(error);
        }
        if let Err(error) = self.validate_block_starts(block) {
            crate::rules::replace_starts(&mut self.flow, revised, replacement, expected)
                .expect("validated forward correction has an inverse");
            self.source_blocks_mut().0[block]
                .text
                .replace_range(start..revised.end, expected);
            return Err(error);
        }
        self.annotations.shift(range, revised.end, &mut annotations);
        self.shift_annotations(range, revised.end, next);
        self.edits.corrections.push(Correction::Proof {
            range: revised,
            original: Some(expected.to_owned()),
            marks,
            annotations,
            illustration: self.illustrations.replace(range, revised.end),
        });
        self.refresh_document();
        Ok(())
    }

    fn shift_annotations(&mut self, range: SourceRange, new_end: usize, marks: Vec<usize>) {
        let SourceRange { block, start, end } = range;
        let pos = |byte| SourcePosition { block, byte };
        let shift = |at: usize| at - end + new_end;
        if !self.names.0.is_empty() {
            let tail = self.names.0.split_off(&pos(start));
            self.names.0.extend(tail.into_iter().filter_map(|p| {
                if p.block != block {
                    Some(p)
                } else if p.byte >= end {
                    Some(pos(shift(p.byte)))
                } else {
                    None
                }
            }));
        }
        self.names.0.extend(marks.into_iter().map(pos));
        if new_end != end {
            let i = self
                .note_anchors
                .partition_point(|a| (a.source.block, a.source.start) < (block, end));
            for a in self.note_anchors[i..]
                .iter_mut()
                .take_while(|a| a.source.block == block)
            {
                a.source.start = shift(a.source.start);
                a.source.end = shift(a.source.end);
            }
        }
    }

    /// Only the inverse patch, not the whole book, is needed by the draft editor.
    pub fn pending_correction(&self) -> Option<(SourceRange, Option<&str>)> {
        self.edits.corrections.last().map(|c| match c {
            Correction::Proof {
                range, original, ..
            } => (*range, original.as_deref()),
            Correction::Flow(range, _) | Correction::Illustration(range, _) => (*range, None),
            Correction::Annotation(change) => (change.range, None),
        })
    }

    pub fn pending_annotation(&self) -> bool {
        matches!(
            self.edits.corrections.last(),
            Some(Correction::Annotation(_))
        )
    }

    pub fn pending_flow(&self) -> bool {
        matches!(self.edits.corrections.last(), Some(Correction::Flow(..)))
    }

    pub fn pending_illustration(&self) -> Option<&'static str> {
        match self.edits.corrections.last()? {
            Correction::Illustration(_, change) => Some(change.kind()),
            _ => None,
        }
    }
}

impl Correction {
    pub fn revert(self, layout: &mut LayoutSession) -> bool {
        let (range, original, marks, mut annotations, illustration) = match self {
            Correction::Illustration(_, change) => {
                layout.illustrations.revert(change);
                layout.reset_pagination();
                return false;
            }
            Correction::Flow(range, choice) => {
                layout.put_flow(range, choice);
                return true;
            }
            Correction::Annotation(change) => {
                change.revert(layout);
                return false;
            }
            Correction::Proof {
                range,
                original,
                marks,
                annotations,
                illustration,
            } => (range, original, marks, annotations, illustration),
        };
        let SourceRange { block, start, end } = range;
        if let Some(change) = illustration {
            layout.illustrations.revert(change);
        }
        let mut new_end = end;
        if let Some(old) = &original {
            let revised = layout.source_document().blocks[block].text[start..end].to_owned();
            crate::rules::replace_starts(&mut layout.flow, range, &revised, old)
                .expect("validated forward correction has an inverse");
            layout.source_blocks_mut().0[block]
                .text
                .replace_range(start..end, old);
            new_end = start + old.len();
            layout.annotations.shift(range, new_end, &mut annotations);
        }
        layout.shift_annotations(range, new_end, marks);
        original.is_some()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use moye_model::{Block, Document, LayoutOptions, NoteAnchor};

    #[test]
    fn corrections_follow_bytes_through_names_links_deletions_and_reflow() {
        let raw = Document {
            blocks: vec![
                Block::heading(1, "卷一"),
                Block::paragraph("㓆元稹與元稹[1]。"),
                Block::heading(1, "卷二"),
                Block::paragraph("[1]名。"),
            ],
            ..Default::default()
        };
        let range = |start, end| SourceRange {
            block: 1,
            start,
            end,
        };
        let anchors = vec![
            NoteAnchor {
                source: range(18, 21),
                pair: Some(1),
                definition: false,
            },
            NoteAnchor {
                source: SourceRange {
                    block: 3,
                    start: 0,
                    end: 3,
                },
                pair: Some(1),
                definition: true,
            },
        ];
        let options = LayoutOptions {
            traditional: true,
            ..Default::default()
        };
        let mut book = LayoutSession::new_imported_with_notes(
            raw.clone(),
            options,
            true,
            vec![],
            false,
            anchors.clone(),
        )
        .unwrap();
        let marked = |book: &mut LayoutSession| {
            book.pages()
                .flat_map(|p| p.glyphs)
                .filter(|g| g.name_line)
                .map(|g| g.text)
                .collect::<String>()
        };
        book.mark_name(range(12, 18), "元稹", true).unwrap();
        book.replace(range(3, 9), "元稹", "元微之").unwrap();
        assert_eq!(book.source_document().blocks[1].text, "㓆元微之與元稹[1]。");
        assert_eq!(marked(&mut book), "元稹");
        assert_eq!(book.note_pairs(), 1);
        assert_eq!(book.note_anchors[0].source, range(21, 24));
        assert_eq!(
            book.replace(range(21, 24), "[1]", "[2]"),
            Err(LayoutError::ProtectedMarker)
        );
        book.replace(range(15, 21), "元稹", "元稹公").unwrap();
        assert_eq!(marked(&mut book), "元稹公");
        book.remove(0, Some(0)).unwrap();
        book.undo().unwrap();
        book.reconfigure(LayoutOptions {
            columns: 1,
            ..Default::default()
        })
        .unwrap();
        book.undo().unwrap();
        assert_eq!(marked(&mut book), "元稹");
        book.undo().unwrap();
        assert_eq!(book.source_document(), &raw);
        assert_eq!(book.note_anchors, anchors);
        book.undo().unwrap();
        assert_eq!(marked(&mut book), "");
        assert!(!book.can_restore());
        book.replace(range(0, 3), "㓆", "山").unwrap();
        book.remove(0, None).unwrap();
        book.mark_name(
            SourceRange {
                block: 0,
                start: 0,
                end: 3,
            },
            "山",
            true,
        )
        .unwrap();
        book.restore().unwrap();
        assert_eq!(book.source_document(), &raw);
        assert_eq!(book.note_anchors, anchors);
        assert_eq!(marked(&mut book), "");
    }

    #[test]
    fn reject_stale_and_split_clusters_without_touching_pending_undo() {
        let mut book = LayoutSession::new(
            Document {
                blocks: vec![Block::heading(2, "甲山\u{e0100}。")],
                ..Default::default()
            },
            LayoutOptions::default(),
        )
        .unwrap();
        let at = |start, end| SourceRange {
            block: 0,
            start,
            end,
        };
        book.replace(at(10, 13), "。", "！").unwrap();
        let before = book.page(0).unwrap();
        for (range, expected, next) in [
            (at(3, 6), "山", "人"),
            (at(3, 10), "山\u{e0100}", "\u{301}"),
            (at(0, 3), "乙", "丙"),
            (at(0, 3), "甲", "\n"),
            (at(0, 4), "甲", "乙"),
        ] {
            assert!(book.replace(range, expected, next).is_err());
            assert_eq!(book.page(0).unwrap(), before);
        }
        assert_eq!(book.outline()[0].title, "甲山\u{e0100}！");
        book.undo().unwrap();
        assert_eq!(book.outline()[0].level, 2);
        assert_eq!(book.outline()[0].title, "甲山\u{e0100}。");
    }
}
