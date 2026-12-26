use crate::{typography::legal_break, LayoutSession};
use moye_model::{
    Annotation, AnnotationKind, AnnotationLayer, AnnotationMark, BlockKind, Glyph, Ink, Lane,
    MarkShape, Page, SourcePosition,
};
use unicode_segmentation::UnicodeSegmentation;

impl LayoutSession {
    // The end of a work is the last printable source byte before the next
    // heading, not the bottom of the leaf on which the author selected text.
    pub(super) fn summary_ends(&self) -> &[(SourcePosition, usize)] {
        self.annotations.ends.get_or_init(|| {
            let blocks = &self.source_document().blocks;
            self.annotations()
                .iter()
                .enumerate()
                .filter_map(|(i, a)| {
                    let start = a.range.block;
                    if a.kind != AnnotationKind::Summary || !self.annotation_visible_block(start) {
                        return None;
                    }
                    let block = (start + 1..blocks.len())
                        .take_while(|&b| blocks[b].kind != BlockKind::Heading)
                        .filter(|&b| self.annotation_visible_block(b))
                        .last()
                        .unwrap_or(start);
                    Some((
                        SourcePosition {
                            block,
                            byte: blocks[block].text.len(),
                        },
                        i,
                    ))
                })
                .collect()
        })
    }

    /// Call on one final imposed leaf, before joining the two halves for print.
    pub fn annotation_layer(&self, page: &Page) -> AnnotationLayer {
        let mut layer = AnnotationLayer::default();
        let Some(first) = page
            .glyphs
            .first()
            .filter(|_| !self.annotations().is_empty())
        else {
            return layer;
        };
        let sources: Vec<_> = page
            .glyphs
            .iter()
            .map(|g| self.source_range(g.source))
            .collect();
        let from = sources[0];
        let to = sources.last().unwrap();
        let mut brows = Vec::new();
        let mut summaries = Vec::new();
        let start = self
            .annotations()
            .partition_point(|a| a.range.block < from.block);
        for a in &self.annotations()[start..] {
            let r = a.range;
            if (r.block, r.start) >= (to.block, to.end) {
                break;
            }
            if (r.block, r.end) <= (from.block, from.start) {
                continue;
            }
            let n = sources.partition_point(|g| (g.block, g.end) <= (r.block, r.start));
            if sources[n].block != r.block {
                continue;
            }
            let shape = match a.kind {
                AnnotationKind::Brow => {
                    if sources[n].start == r.start {
                        brows.push((a, &page.glyphs[n]));
                    }
                    continue;
                }
                AnnotationKind::Summary => continue,
                AnnotationKind::Circle => MarkShape::Circle,
                AnnotationKind::Dot => MarkShape::Dot,
                AnnotationKind::Sideline => MarkShape::Sideline,
            };
            for (g, s) in page.glyphs[n..].iter().zip(&sources[n..]) {
                if s.block != r.block || s.start >= r.end {
                    break;
                }
                if g.hidden || g.advance <= 0.0 || g.text.trim().is_empty() {
                    continue;
                }
                let size = g.font_size;
                let (rx, ry) = match shape {
                    MarkShape::Sideline => (size * 0.038, g.advance * 0.39),
                    MarkShape::Circle | MarkShape::Dot => {
                        let radius = (size
                            * if matches!(shape, MarkShape::Circle) {
                                0.082
                            } else {
                                0.065
                            })
                        .min(g.advance * 0.3);
                        (radius, radius)
                    }
                };
                // Keep a double-marked title's right-hand name line clear.
                let x = g.x + size * if g.wave && g.name_line { 0.41 } else { 0.515 };
                layer.marks.push(AnnotationMark {
                    shape,
                    ink: a.ink,
                    x,
                    y: g.y + g.advance / 2.0,
                    rx,
                    ry,
                });
            }
        }
        let ends = self.summary_ends();
        let e = ends.partition_point(|(p, _)| (p.block, p.byte) <= (from.block, from.start));
        for &(p, i) in &ends[e..] {
            if (p.block, p.byte) > (to.block, to.end) {
                break;
            }
            let n = sources.partition_point(|g| (g.block, g.end) < (p.block, p.byte));
            summaries.push((&self.annotations()[i], &page.glyphs[n]));
        }
        let right =
            first.x + (f32::from(first.column) + 0.5) * 451.0 / f32::from(self.options.columns);
        margin(&mut layer, &brows, right, self.options.top_margin, None);
        margin(
            &mut layer,
            &summaries,
            right,
            self.options.bottom_margin,
            Some(page.height),
        );
        layer
    }
}

fn runs(text: &str, rows: usize) -> Vec<&str> {
    let mut rest = text;
    let mut lines = Vec::new();
    while let Some((limit, _)) = rest.grapheme_indices(true).nth(rows) {
        let split = rest[..limit]
            .grapheme_indices(true)
            .map(|(i, g)| i + g.len())
            .rfind(|&i| {
                legal_break(
                    rest[..i].chars().next_back().unwrap(),
                    rest[i..].chars().next().unwrap(),
                )
            })
            .unwrap_or(limit);
        let (line, tail) = rest.split_at(split);
        lines.push(line);
        rest = tail;
    }
    lines.push(rest);
    lines
}

// Reserve space for all subsequent comments before aligning to a column.
// Dense pages first wrap into more vertical runs and then reduce the type.
fn margin(
    layer: &mut AnnotationLayer,
    notes: &[(&Annotation, &Glyph)],
    right: f32,
    margin: u8,
    bottom: Option<f32>,
) {
    if notes.is_empty() {
        return;
    }
    // Leave room for the outer rule (15.5 pt) and the edge of the sheet.
    let height = f32::from(margin) - 29.0;
    let mut rows = (height / 14.0).round().max(2.0) as usize;
    let (lines, pitch, mut remaining) = loop {
        let lines: Vec<_> = notes.iter().map(|(a, _)| runs(&a.text, rows)).collect();
        let columns = lines.iter().map(|l| l.len() as f32 + 0.6).sum::<f32>();
        let pitch = (height / rows as f32).min(414.0 / columns);
        if (height / pitch).floor() as usize <= rows || lines.iter().all(|l| l.len() == 1) {
            break (lines, pitch, columns * pitch);
        }
        rows += 1;
    };
    let left = right - 432.0;
    let mut edge = right - 18.0;
    let top = bottom.map_or(11.0, |h| h - 11.0 - height);
    for (&(a, anchor), runs) in notes.iter().zip(lines) {
        let width = (runs.len() as f32 + 0.6) * pitch;
        let x = (anchor.x + pitch * 0.5).max(left + remaining).min(edge) - pitch * 0.5;
        for (col, run) in runs.into_iter().enumerate() {
            for (row, text) in run.graphemes(true).enumerate() {
                layer.glyphs.push(Glyph {
                    text: text.to_owned(),
                    source: a.range,
                    column: anchor.column,
                    x: x - col as f32 * pitch,
                    y: top + row as f32 * pitch,
                    advance: pitch,
                    font_size: pitch * 0.9,
                    kind: BlockKind::Note,
                    lane: Lane::Main,
                    wood: false,
                    upright: false,
                    vermilion: a.ink == Ink::Vermilion,
                    hidden: false,
                    wave: false,
                    name_line: false,
                });
            }
        }
        edge = x + pitch * 0.5 - width;
        remaining -= width;
    }
}
