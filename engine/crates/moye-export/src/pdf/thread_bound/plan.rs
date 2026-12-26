use super::Binding;
use crate::{ExportControl, ExportError, Result};
use moye_layout::{volume_heading, LayoutSession};
use moye_model::{Block, Document, LayoutOptions, SourcePosition};
use std::ops::Range;

struct Entry {
    title: String,
    level: u8,
    leaf: usize,
    back: bool,
}

pub(super) struct Plan {
    /// Body page index of every recto, followed by the exclusive end.
    pub starts: Vec<usize>,
    entries: Vec<Entry>,
    volumes: Vec<usize>,
    layout: LayoutOptions,
}

pub(super) struct Booklet {
    pub body: Range<usize>,
    pub index: LayoutSession,
    pub targets: Vec<(usize, bool)>,
    pub index_pages: usize,
    pub leaves: usize,
}

fn pages(session: &mut LayoutSession, control: &ExportControl) -> Result<usize> {
    if let Some(n) = session.progress().total_pages {
        return Ok(n);
    }
    let block = session.document().blocks.len() - 1;
    let text = &session.document().blocks[block].text;
    let byte = text.char_indices().next_back().unwrap().0;
    Ok(session.locate_with(SourcePosition { block, byte }, || control.check())? + 1)
}

impl Plan {
    pub fn new(session: &mut LayoutSession, control: &ExportControl) -> Result<Self> {
        let total = pages(session, control)?;
        let mut plan = Self {
            starts: vec![],
            entries: vec![],
            volumes: vec![],
            layout: session.options(),
        };
        let mut start = 0;
        let manual = session.has_leaf_breaks();
        // A booklet starts each volume on a recto independently of the
        // digital contents. Re-pair faces, never the already positioned text.
        let mut add_faces = |session: &LayoutSession,
                             starts: &mut Vec<usize>,
                             end: usize,
                             force_recto: bool| {
            for i in start..end {
                let leaf = manual && session.starts_leaf(i);
                if leaf
                    && !session.standalone_plate(i)
                    && session.page_start(i) == session.page_start(i + 1)
                {
                    continue;
                }
                if leaf || (force_recto && i + 1 == end) || starts.last().is_none_or(|p| i >= p + 2)
                {
                    starts.push(i);
                }
            }
            start = end;
        };
        for entry in session.outline().into_iter().filter(|e| !e.bookmark_only) {
            control.check()?;
            let at = session.locate(SourcePosition {
                block: entry.block,
                byte: entry.byte,
            })?;
            // The layout engine starts these headings on fresh pages. Do not
            // mistake same-level chapters or numbered works for new volumes.
            let volume =
                entry.level == 1 && volume_heading(&session.document().blocks[entry.block].text);
            add_faces(session, &mut plan.starts, at + 1, volume);
            if volume {
                plan.volumes.push(plan.entries.len());
            }
            let leaf = plan.starts.len() - 1;
            plan.entries.push(Entry {
                title: entry.title,
                level: entry.level,
                leaf,
                back: at != plan.starts[leaf],
            });
        }
        add_faces(session, &mut plan.starts, total, false);
        plan.starts.push(total);
        Ok(plan)
    }

    pub fn volume_label(&self, range: &Range<usize>) -> String {
        let before = |at| self.volumes.partition_point(|&i| self.entries[i].leaf < at);
        let stop = before(range.end);
        if stop == 0 {
            return if self.volumes.is_empty() {
                String::new()
            } else {
                "卷前".into()
            };
        }
        let last = &self.entries[self.volumes[stop - 1]];
        let first = &self.entries[self.volumes[before(range.start + 1).saturating_sub(1)]];
        let mut label = first.title.clone();
        if range.start > first.leaf {
            label.push_str("（續）");
        }
        if first.leaf != last.leaf {
            label.push('至');
            label.push_str(&last.title);
        }
        label
    }

    fn booklet(
        &self,
        body: Range<usize>,
        colophon: bool,
        control: &ExportControl,
    ) -> Result<Booklet> {
        let before = |at| self.entries.partition_point(|e| e.leaf < at);
        let entries = &self.entries[before(body.start)..before(body.end)];
        let mut blocks = vec![Block::paragraph("　目錄")];
        let mut targets = vec![];
        if entries
            .first()
            .is_none_or(|e| e.leaf != body.start || e.back)
        {
            let label = match (body.start, self.volumes.first()) {
                (0, Some(_)) => "卷前",
                (0, None) => "正文",
                _ => "正文（續）",
            };
            blocks.push(Block::paragraph(label));
            targets.push((1, false));
        }
        for entry in entries {
            blocks.push(if entry.level == 1 {
                Block::paragraph(entry.title.clone())
            } else {
                let indent = "　".repeat(usize::from(entry.level));
                Block::heading(entry.level, format!("{indent}{}", entry.title))
            });
            targets.push((entry.leaf + 1 - body.start, entry.back));
        }
        let mut index = LayoutSession::new_contents(
            Document {
                blocks,
                ..Default::default()
            },
            self.layout,
        )?;
        let index_pages = pages(&mut index, control)?;
        let leaves = 1 + index_pages.div_ceil(2) + body.len() + usize::from(colophon);
        Ok(Booklet {
            body,
            index,
            targets,
            index_pages,
            leaves,
        })
    }

    /// Greedily pack whole volumes. Only a volume larger than an otherwise
    /// empty booklet may be split. Measure the actual wrapping local index.
    pub fn next(&self, start: usize, binding: Binding, control: &ExportControl) -> Result<Booklet> {
        let total = self.starts.len() - 1;
        let volume = |i: usize| self.entries[self.volumes[i]].leaf;
        let next = self
            .volumes
            .partition_point(|&i| self.entries[i].leaf <= start);
        let build = |end| self.booklet(start..end, binding.colophon, control);
        let Some(limit) = binding.max_leaves.map(usize::from) else {
            // Attach any preface to the first volume, retaining its fresh recto.
            let end = if next.max(1) < self.volumes.len() {
                volume(next.max(1))
            } else {
                total
            };
            return build(end);
        };
        let overhead = 2 + usize::from(binding.colophon);
        if limit <= overhead {
            return Err(ExportError::Invalid(
                "每册须至少容纳封面、目录、正文各一叶，牌记另占一叶",
            ));
        }
        let mut high = (start + limit - overhead).min(total);
        let mut low = start;
        let mut best = None;
        let mut end = high;
        while low < high {
            control.check()?;
            let candidate = build(end)?;
            if candidate.leaves <= limit {
                low = end;
                best = Some(candidate);
            } else {
                high = end - 1;
            }
            end = low + (high - low).div_ceil(2);
        }
        let best = best.ok_or(ExportError::Invalid(
            "首叶及其完整目录无法装入一册，请提高每册最大叶数",
        ))?;
        if low < total {
            let n = self
                .volumes
                .partition_point(|&i| self.entries[i].leaf <= low);
            if n > next && volume(n - 1) < low {
                return build(volume(n - 1));
            }
        }
        Ok(best)
    }
}
