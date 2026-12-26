use super::{attr, has, resolve, trim, Block, BlockKind, ImportError, Node, Result};
use crate::MAX_BLOCKS;
use moye_model::{note_markers, NoteAnchor, SourceRange};
use std::collections::HashMap;
use unicode_normalization::UnicodeNormalization;

// The same fragment and printed number can recur in every spine member.
type Address = (usize, String);

struct Mark {
    source: SourceRange,
    ids: Vec<Address>,
    target: Option<Address>,
    linked: bool,
    raised: bool,
    noteref: bool,
}

#[derive(Default)]
pub(super) struct Links {
    marks: Vec<Mark>,
    occurrences: HashMap<Address, usize>,
}

fn id<'a>(node: Node<'a, '_>) -> Option<&'a str> {
    attr(node, "id")
        .or_else(|| attr(node, "name").filter(|_| node.has_tag_name("a")))
        .filter(|s| !s.is_empty() && s.len() <= 4096)
}

fn superscript(n: Node<'_, '_>) -> bool {
    n.has_tag_name("sup") || n.has_tag_name("span") && has(n, "class", "sup")
}

fn noteref(n: Node<'_, '_>) -> bool {
    has(n, "type", "noteref") || has(n, "role", "doc-noteref")
}

// An ID on a wrapping sup/aside is usable only at its very beginning.
// An empty anchor immediately before the link is a common EPUB 2 variant.
fn addresses(node: Node<'_, '_>, file: usize) -> Vec<Address> {
    let mut ids = Vec::new();
    for n in node.ancestors().take_while(|n| !n.has_tag_name("body")) {
        if let Some(name) = id(n) {
            ids.push((file, name.nfc().collect()));
        }
        let previous = n.prev_siblings().skip(1).find(|p| {
            p.is_element() || p.is_text() && !trim(p.text().unwrap_or_default()).is_empty()
        });
        if let Some(p) = previous {
            if p.has_tag_name("a")
                && attr(p, "href").is_none()
                && attr(p, "hidden").is_none()
                && p.first_element_child().is_none()
                && trim(p.text().unwrap_or_default()).is_empty()
            {
                if let Some(name) = id(p) {
                    ids.push((file, name.nfc().collect()));
                }
            }
            break;
        }
    }
    ids
}

pub(super) struct ChapterLinks<'a> {
    path: &'a str,
    files: &'a HashMap<&'a str, usize>,
    remaining: usize,
    line: Vec<Mark>,
    marks: Vec<Mark>,
}

impl<'a> ChapterLinks<'a> {
    pub fn new(path: &'a str, files: &'a HashMap<&'a str, usize>, remaining: usize) -> Self {
        Self {
            path,
            files,
            remaining,
            line: Vec::new(),
            marks: Vec::new(),
        }
    }

    pub fn link(&mut self, node: Node<'_, '_>, line: &str, start: usize) -> Result<()> {
        let Some(href) = attr(node, "href") else {
            return Ok(());
        };
        let Some(label) = line.get(start..) else {
            return Ok(());
        };
        let trimmed = trim(label);
        let nested = node
            .ancestors()
            .skip(1)
            .any(|n| n.has_tag_name("a") && attr(n, "href").is_some());
        if nested {
            return Ok(());
        }
        for span in note_markers(label) {
            if self.line.len() + self.marks.len() >= self.remaining {
                return Err(ImportError::TooLarge);
            }
            // Reserve numbers inside ordinary links, but only a standalone
            // marker can be one end of a note.
            let whole = trimmed.len() == span.len();
            let mut mark = Mark {
                source: SourceRange {
                    block: 0,
                    start: start + span.start,
                    end: start + span.end,
                },
                ids: Vec::new(),
                target: None,
                linked: true,
                raised: false,
                noteref: false,
            };
            if whole {
                mark.target = resolve(self.path, href.trim()).ok().and_then(|(path, id)| {
                    let file = self.files.get(path.as_str())?;
                    (!id.is_empty()).then_some((*file, id))
                });
                mark.ids = addresses(node, self.files[self.path]);
                mark.raised = node.ancestors().chain(node.descendants()).any(superscript);
                mark.noteref = node.ancestors().chain(node.descendants()).any(noteref);
            }
            self.line.push(mark);
        }
        Ok(())
    }

    pub fn flush(&mut self, raw: &str, first: usize, added: &[Block]) {
        let mut links = self.line.drain(..).peekable();
        let mut offset = 0;
        for (i, block) in added.iter().enumerate() {
            if links.peek().is_none() {
                break;
            }
            let Some(start) = raw[offset..].find(&block.text) else {
                break;
            };
            let from = offset + start;
            offset = from + block.text.len();
            while let Some(mut mark) = links.next_if(|m| m.source.start < offset) {
                if mark.source.start >= from && mark.source.end <= offset {
                    mark.source.block = first + i;
                    mark.source.start -= from;
                    mark.source.end -= from;
                    self.marks.push(mark);
                }
            }
        }
    }

    // An explicit footnote container need not include a return link.
    pub fn footnote(&mut self, node: Node<'_, '_>, first: usize, blocks: &[Block]) {
        let Some(block) = blocks.get(first).filter(|b| b.kind == BlockKind::Note) else {
            return;
        };
        let Some(span) = note_markers(&block.text).next().filter(|s| s.start == 0) else {
            return;
        };
        let index = self.marks.partition_point(|m| m.source.block < first);
        if self
            .marks
            .get(index)
            .is_some_and(|m| m.source.block == first && m.source.start == 0)
        {
            return;
        }
        let mut ids = addresses(node, self.files[self.path]);
        if let Some(empty) = node.first_element_child().filter(|n| {
            n.has_tag_name("a")
                && attr(*n, "href").is_none()
                && attr(*n, "hidden").is_none()
                && n.first_element_child().is_none()
                && trim(n.text().unwrap_or_default()).is_empty()
                && n.prev_siblings()
                    .skip(1)
                    .all(|p| trim(p.text().unwrap_or_default()).is_empty())
        }) {
            if let Some(name) = id(empty) {
                ids.push((self.files[self.path], name.nfc().collect()));
            }
        }
        if !ids.is_empty() {
            self.marks.insert(
                index,
                Mark {
                    source: SourceRange {
                        block: first,
                        start: 0,
                        end: span.end,
                    },
                    ids,
                    target: None,
                    linked: false,
                    raised: false,
                    noteref: false,
                },
            );
        }
    }

    pub fn glosses(&mut self, block: usize, spans: &[(usize, std::ops::Range<usize>, bool)]) {
        let first = self.marks.partition_point(|m| m.source.block < block);
        for m in self.marks[first..]
            .iter_mut()
            .take_while(|m| m.source.block == block)
        {
            let shift =
                spans.partition_point(|(_, range, _)| range.end <= m.source.start) * "【】".len();
            m.source.start += shift;
            m.source.end += shift;
        }
    }

    pub fn joined_opening(&mut self, start: usize) {
        // The verified self-linked title fragment has no usable target.
        // Let the existing local text rule match it at its new title offset.
        self.marks.retain_mut(|m| {
            if m.source.block <= start + 1 {
                return false;
            }
            m.source.block -= 1;
            true
        });
    }

    pub fn finish(self, body: Node<'_, '_>, links: &mut Links) {
        if !self.marks.is_empty() {
            let file = self.files[self.path];
            for address in self.marks.iter().flat_map(|m| &m.ids) {
                links.occurrences.entry(address.clone()).or_default();
            }
            for name in body.descendants().filter_map(id) {
                if let Some(count) = links.occurrences.get_mut(&(file, name.nfc().collect())) {
                    *count += 1;
                }
            }
            links.marks.extend(self.marks);
        }
    }
}

impl Links {
    pub fn marks_remaining(&self) -> usize {
        MAX_BLOCKS.saturating_sub(self.marks.len())
    }

    pub fn resolve(self, blocks: &[Block]) -> Vec<NoteAnchor> {
        let label = |m: &Mark| &blocks[m.source.block].text[m.source.start..m.source.end];
        let mut destinations = HashMap::new();
        let mut incoming = HashMap::new();
        let mut used = HashMap::new();
        for (i, m) in self.marks.iter().enumerate() {
            for id in &m.ids {
                *used.entry(id).or_insert(0) += 1;
                destinations
                    .entry((id, label(m)))
                    .and_modify(|v| *v = None)
                    .or_insert(Some(i));
            }
            if let Some(target) = &m.target {
                *incoming.entry((target, label(m))).or_insert(0) += 1;
            }
        }
        let lookup = |m: &Mark| {
            let address = m.target.as_ref()?;
            let key = (address, label(m));
            // Some conversions reuse an ID for different printed labels.
            // Require every occurrence to be accounted for, and each labelled
            // direction to be unique. A stray duplicate ID is not evidence.
            if self.occurrences.get(address) != used.get(address) || incoming.get(&key) != Some(&1)
            {
                return None;
            }
            *destinations.get(&key)?
        };
        let mut anchors: Vec<_> = self
            .marks
            .iter()
            .map(|m| NoteAnchor {
                source: m.source,
                pair: None,
                definition: false,
            })
            .collect();
        for (i, reference) in self.marks.iter().enumerate() {
            let Some(j) = lookup(reference) else { continue };
            let definition = &self.marks[j];
            let block = &blocks[definition.source.block];
            if i >= j
                || definition.source.start != 0
                || definition.noteref
                || block.kind == BlockKind::Heading
                || !block.text[definition.source.end..]
                    .chars()
                    .any(char::is_alphanumeric)
                || !(reference.raised || reference.noteref || block.kind == BlockKind::Note)
                || anchors[i].pair.is_some()
                || anchors[j].pair.is_some()
            {
                continue;
            }
            if definition.linked {
                if lookup(definition) != Some(i) {
                    continue;
                }
            } else if !(reference.noteref || reference.raised)
                || reference
                    .target
                    .as_ref()
                    .and_then(|a| self.occurrences.get(a))
                    != Some(&1)
            {
                continue;
            }
            anchors[i].pair = Some(i);
            anchors[j].pair = Some(i);
            anchors[j].definition = true;
        }
        anchors
            .into_iter()
            .zip(&self.marks)
            .filter_map(|(a, m)| (m.linked || a.pair.is_some()).then_some(a))
            .collect()
    }
}
