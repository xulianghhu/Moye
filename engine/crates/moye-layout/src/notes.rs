use super::LayoutSession;
use moye_model::{Block, BlockKind, NoteLink, Page, SourcePosition, SourceRange};
use std::{collections::HashMap, ops::Range};
use unicode_segmentation::GraphemeCursor;

#[derive(Default)]
pub(super) struct Notes(Vec<Endpoint>);

pub(super) struct Endpoint {
    pub source: SourceRange,
    target: SourcePosition,
    pub definition: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Role {
    Reference,
    Definition,
    NoteDefinition,
    // May begin an inline definition or refer to a later, independent note.
    AfterSentence,
    Unclear,
}

struct Hit {
    source: SourceRange,
    article: usize,
    family: usize,
    endnotes: bool,
    role: Role,
}

type Groups<'a> = HashMap<&'a str, Vec<Hit>>;

fn markers(text: &str) -> impl Iterator<Item = Range<usize>> + '_ {
    let boundary = |at| GraphemeCursor::new(at, text.len(), true).is_boundary(text, 0) == Ok(true);
    moye_model::note_markers(text).filter(move |s| boundary(s.start) && boundary(s.end))
}

fn role(block: &Block, span: &Range<usize>, numbered: bool, endnotes: bool) -> Role {
    if block.kind == BlockKind::Heading {
        return Role::Reference;
    }
    let text = &block.text;
    let before = text[..span.start].trim_end();
    let after = text[span.end..].trim_start();
    // A marked note can open with a separator, but a bare marker and
    // punctuation alone still aren't a definition.
    if before.is_empty()
        && block.kind == BlockKind::Note
        && after
            .strip_prefix(['，', '、'])
            .is_some_and(|s| s.trim_start().starts_with(char::is_alphabetic))
    {
        return Role::NoteDefinition;
    }
    let initial = before.is_empty() || before.ends_with(['。', '！', '？', '）', '”', '」', '』']);
    if initial && !after.is_empty() && !after.starts_with(['，', '。', '；', '？', '！', '、'])
    {
        if numbered && (block.kind == BlockKind::Note || endnotes) {
            Role::NoteDefinition
        } else if !numbered && !endnotes && block.kind == BlockKind::Paragraph {
            Role::AfterSentence
        } else {
            Role::Definition
        }
    } else if !before.is_empty() {
        Role::Reference
    } else {
        Role::Unclear
    }
}

fn start(span: SourceRange) -> SourcePosition {
    SourcePosition {
        block: span.block,
        byte: span.start,
    }
}

// In plain text, a neighbouring definition must already have an unambiguous
// reference in the same paragraph, in the same order and bracket style.
fn corroborated(
    name: &str,
    reference: SourceRange,
    definition: SourceRange,
    anchors: &HashMap<usize, (&str, SourceRange)>,
) -> bool {
    if name.starts_with(['(', '（']) || definition.block <= reference.block {
        return false;
    }
    let aligned = |block, earlier| {
        anchors.get(&block).is_some_and(|(label, source)| {
            label.chars().next() == name.chars().next()
                && source.block == reference.block
                && (source.start < reference.start) == earlier
        })
    };
    if definition.start != 0 {
        return aligned(definition.block, true);
    }
    aligned(definition.block - 1, true) || aligned(definition.block + 1, false)
}

impl Notes {
    pub fn scan(layout: &LayoutSession) -> Self {
        let mut notes = Self::default();
        let mut linked = HashMap::new();
        let mut anchors = layout.note_anchors.iter().peekable();
        let mut local = Groups::new();
        let mut pending = Groups::new();
        let (mut article, mut family, mut endnotes) = (0, 0, false);
        for (block, b) in layout.document.blocks.iter().enumerate() {
            let heading = b.kind == BlockKind::Heading;
            if heading {
                notes.finish_article(&mut local, &mut pending);
                article = block;
                if layout.blocks[block].level == 1 || layout.blocks[block].genre.is_some() {
                    family = block + 1;
                }
                endnotes = matches!(
                    b.text.trim(),
                    "註釋" | "注釋" | "注释" | "尾注" | "註解" | "注解"
                );
            }
            if !b.text.as_bytes().iter().any(u8::is_ascii_digit) {
                continue;
            }
            let mut spans = markers(&b.text).peekable();
            let numbered = spans
                .peek()
                .is_some_and(|s| b.text[..s.start].trim().is_empty());
            for span in spans {
                let source = SourceRange {
                    block,
                    start: span.start,
                    end: span.end,
                };
                // A missing or filtered peer must never fall back to a
                // same-numbered occurrence elsewhere in the manuscript.
                if anchors.peek().is_some() {
                    let original = layout.source_range(source);
                    while anchors
                        .next_if(|a| start(a.source) < start(original))
                        .is_some()
                    {}
                    if let Some(anchor) = anchors.next_if(|a| a.source == original) {
                        if let Some(id) = anchor.pair {
                            if !anchor.definition {
                                linked.insert(id, source);
                            } else if let Some(reference) = linked.remove(&id) {
                                notes.pair(reference, source);
                            }
                        }
                        continue;
                    }
                }
                let group = local.entry(&b.text[span.clone()]).or_default();
                // Three occurrences already disqualify this spelling. Do not
                // retain millions of offsets for a repeated unpaired marker.
                if group.len() < 3 {
                    group.push(Hit {
                        source,
                        article,
                        family,
                        endnotes,
                        role: role(b, &span, numbered, endnotes),
                    });
                }
            }
        }
        notes.finish_article(&mut local, &mut pending);
        for group in pending.values() {
            if let [a, b] = group.as_slice() {
                if a.article != b.article && (b.endnotes || a.family == b.family) {
                    notes.connect(a, b);
                }
            }
        }
        notes.0.sort_unstable_by_key(|e| start(e.source));
        notes
    }

    fn finish_article<'a>(&mut self, local: &mut Groups<'a>, pending: &mut Groups<'a>) {
        // Resolve only against established pairs, never another tentative hit.
        let mut anchors = HashMap::new();
        for (&name, hits) in local.iter() {
            if let [a, b] = hits.as_slice() {
                if a.role == Role::Reference && b.role == Role::Definition && b.source.start == 0 {
                    anchors.insert(b.source.block, (name, a.source));
                }
            }
        }
        for (name, mut hits) in local.drain() {
            if let [a, b] = hits.as_mut_slice() {
                if a.role == Role::AfterSentence
                    && b.role == Role::Definition
                    && corroborated(name, a.source, b.source, &anchors)
                {
                    a.role = Role::Reference;
                }
                if self.connect(a, b) {
                    continue;
                }
            }
            let rest = pending.entry(name).or_default();
            rest.extend(hits.into_iter().take(3 - rest.len()));
        }
    }

    fn connect(&mut self, a: &Hit, b: &Hit) -> bool {
        let paired = match a.role {
            Role::Reference => matches!(
                b.role,
                Role::Definition | Role::NoteDefinition | Role::AfterSentence
            ),
            Role::AfterSentence => {
                b.role == Role::NoteDefinition && (a.article == b.article || b.endnotes)
            }
            _ => false,
        };
        if !paired {
            return false;
        }
        self.pair(a.source, b.source);
        true
    }

    fn pair(&mut self, a: SourceRange, b: SourceRange) {
        for (here, there, definition) in [(a, b, false), (b, a, true)] {
            self.0.push(Endpoint {
                source: here,
                target: start(there),
                definition,
            });
        }
    }

    pub fn in_block(&self, block: usize) -> &[Endpoint] {
        self.in_blocks(block..block + 1)
    }

    pub fn in_blocks(&self, blocks: Range<usize>) -> &[Endpoint] {
        let i = self.0.partition_point(|e| e.source.block < blocks.start);
        let rest = &self.0[i..];
        &rest[..rest.partition_point(|e| e.source.block < blocks.end)]
    }
}

impl LayoutSession {
    pub fn note_pairs(&self) -> usize {
        self.notes.0.len() / 2
    }

    /// Read coordinates from this page, including any imposed rail shift.
    /// Resolve the peer with `locate` on activation, not while previewing.
    pub fn note_links(&self, page: &Page) -> Vec<NoteLink> {
        let mut links = Vec::new();
        let glyphs = &page.glyphs;
        let Some(first) = glyphs.first() else {
            return links;
        };
        let width = (451.0 / f32::from(self.options.columns)).min(36.0);
        let offset = self
            .notes
            .0
            .partition_point(|e| start(e.source) < start(first.source));
        for e in &self.notes.0[offset..] {
            let i = glyphs.partition_point(|g| start(g.source) < start(e.source));
            let Some(left) = glyphs.get(i) else { break };
            let marker = &glyphs[i..];
            let n = marker.partition_point(|g| {
                g.source.block == e.source.block && g.source.end <= e.source.end
            });
            if n == 0
                || left.source.start != e.source.start
                || marker[n - 1].source.end != e.source.end
            {
                continue;
            }
            links.push(NoteLink {
                source: e.source,
                target: e.target,
                definition: e.definition,
                x: (left.x + marker[n - 1].x - width) * 0.5,
                y: left.y,
                width,
                height: left.advance,
            });
        }
        links
    }
}
