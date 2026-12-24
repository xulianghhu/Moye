use crate::{copyright, Block, BlockKind, Book, Unit};
use regex_lite::Regex;
use std::collections::HashMap;
use std::ops::Range;
use std::sync::LazyLock;

pub(super) fn volume(s: &str) -> bool {
    static VOLUME: LazyLock<Regex> = LazyLock::new(|| {
        let n = "[〇零一二三四五六七八九十百千兩两上下中0-9０-９]+";
        Regex::new(&format!("^(?:卷[之第]?{n}|第{n}卷)$")).unwrap()
    });
    s.starts_with(['卷', '第']) && VOLUME.is_match(s)
}

#[derive(Clone, Copy, PartialEq)]
enum Scope {
    Book,
    Volume,
}

fn caption(s: &str, book: &str) -> Option<Scope> {
    if s.len() > 300
        || !s
            .trim_end()
            .ends_with(['录', '錄', '録', '目', '次', 's', 'S'])
    {
        return None;
    }
    let compact = |s: &str| s.chars().filter(|c| !c.is_whitespace()).collect::<String>();
    let title = compact(s);
    if title.eq_ignore_ascii_case("contents") || title.eq_ignore_ascii_case("tableofcontents") {
        return Some(Scope::Book);
    }
    static CAPTION: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?:[总總]目[录錄録]?|目[录錄録次])$").unwrap());
    let suffix = CAPTION.find(&title)?;
    let prefix = &title[..suffix.start()];
    if prefix.is_empty() {
        return Some(Scope::Book);
    }
    if volume(prefix) {
        return Some(Scope::Volume);
    }
    // A suffix alone would turn e.g. a discussion of an old catalogue into one.
    if book.len() > 300 {
        return None;
    }
    let rest = prefix
        .trim_start_matches('《')
        .strip_prefix(compact(book).trim_matches(['《', '》']))?
        .trim_start_matches('》');
    if rest.is_empty() {
        Some(Scope::Book)
    } else {
        volume(rest).then_some(Scope::Volume)
    }
}

pub(super) fn is_contents_title(s: &str, book: &str) -> bool {
    caption(s, book).is_some()
}

fn label(block: &Block) -> Option<&str> {
    if !matches!(block.kind, BlockKind::Paragraph | BlockKind::Heading)
        || block.text.len() > 300
        || block.text.contains(['。', '！', '？', '；', '!', '?', ';'])
    {
        return None;
    }
    static FOLIO: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?:[.．…·]{2,}|[\s　]{2,})[\s　]*[0-9０-９]+$").unwrap());
    let s = block.text.as_str();
    let name = if s.ends_with(|c| matches!(c, '0'..='9' | '０'..='９')) {
        FOLIO.find(s).map_or(s, |m| s[..m.start()].trim_end())
    } else {
        s
    };
    (!name.is_empty()).then_some(name)
}

struct List<'a> {
    omit: Range<usize>,
    entries: Vec<(&'a str, u8)>,
    scope: Scope,
}

impl Book {
    fn source_boundary(&self, i: usize) -> bool {
        self.units.binary_search_by_key(&i, |u| u.0).is_ok()
    }

    fn intervening_section(&self, i: usize, first: &str) -> bool {
        let row = &self.document.blocks[i];
        let name = row.text.as_str();
        if !volume(first)
            && volume(name)
            && self
                .document
                .blocks
                .get(i + 1)
                .is_some_and(|b| b.text == first)
        {
            return true;
        }
        self.source_boundary(i)
            && (copyright::titled(name)
                || (row.level > 0
                    && matches!(
                        name,
                        "原序" | "自序" | "序" | "序言" | "前言" | "凡例" | "小引"
                    )))
    }

    fn title_lists(&self) -> Vec<List<'_>> {
        let blocks = &self.document.blocks;
        let scope = |b: &Block| match b.kind {
            BlockKind::Paragraph | BlockKind::Heading => caption(&b.text, &self.document.title),
            _ => None,
        };
        let mut lists = Vec::new();
        let mut i = 0;
        while i < blocks.len() {
            let start = i;
            let named = scope(&blocks[start]);
            i += 1;
            if named.is_none()
                && !(self.units.len() > 1 && blocks[start].level > 0 && volume(&blocks[start].text))
            {
                continue;
            }
            // A bare volume heading belongs to the text. Only its separately
            // paginated list of ranked entries can qualify for removal.
            let mut entries: Vec<(&str, u8)> = Vec::new();
            let mut restart = None;
            while let Some(row) = blocks.get(i) {
                if scope(row).is_some() {
                    if named.is_none() || restart.is_some() {
                        break;
                    }
                    i += 1;
                    continue;
                }
                let Some(name) = label(row) else { break };
                if entries.len() >= 2 {
                    if restart.is_none()
                        && named.is_some()
                        && self.intervening_section(i, entries[0].0)
                    {
                        restart = Some((i, entries.len()));
                        break;
                    }
                    if entries[0].0 == row.text {
                        restart = Some((i, entries.len()));
                        if blocks
                            .get(i + 1)
                            .is_some_and(|b| b.level == 0 && label(b).is_none())
                        {
                            break;
                        }
                    }
                }
                entries.push((name, row.level));
                i += 1;
            }
            let Some((end, count)) = restart else {
                continue;
            };
            entries.truncate(count);
            if !entries.iter().any(|e| e.0 != entries[0].0)
                || (named.is_none()
                    && (!self.source_boundary(end) || entries.iter().any(|e| e.1 == 0)))
            {
                continue;
            }
            lists.push(List {
                omit: start + usize::from(named.is_none())..end,
                entries,
                scope: named.unwrap_or(Scope::Volume),
            });
        }
        lists
    }

    pub(super) fn remove_printed_contents(&mut self) {
        // Fixed Moye pages already distinguish decorative and source glyphs.
        if self.units.iter().all(|&(_, kind)| kind == Unit::Uncertain) {
            return;
        }
        let blocks = &self.document.blocks;
        let lists = self.title_lists();
        if lists.is_empty() {
            return;
        }

        // Index just the requested labels, once for all volumes. A second
        // title list cannot corroborate the first one.
        let mut positions: HashMap<_, Vec<usize>> = lists
            .iter()
            .flat_map(|list| list.entries.iter().map(|e| (e.0, Vec::new())))
            .collect();
        let mut pending = lists.iter().peekable();
        let mut volumes = Vec::new();
        for (i, block) in blocks.iter().enumerate() {
            pending.next_if(|l| l.omit.end == i);
            if block.text.len() > 300 || pending.peek().is_some_and(|l| l.omit.contains(&i)) {
                continue;
            }
            if block.level > 0 && volume(&block.text) {
                volumes.push(i);
            }
            if let Some(hits) = positions.get_mut(block.text.as_str()) {
                hits.push(i);
            }
        }
        let mut omit = vec![false; blocks.len()];
        let mut headings = Vec::new();
        for list in lists {
            let mut next = list.omit.end;
            let first = headings.len();
            let limit = if list.scope == Scope::Volume {
                volumes
                    .get(volumes.partition_point(|&i| i <= next))
                    .copied()
                    .unwrap_or(blocks.len())
            } else {
                blocks.len()
            };
            let mut has_body = false;
            let complete = list.entries.into_iter().all(|(name, level)| {
                let hits = &positions[name];
                let Some(&index) = hits.get(hits.partition_point(|&at| at < next)) else {
                    return false;
                };
                if index >= limit {
                    return false;
                }
                if blocks[index].level == 0 {
                    // The source NCX or spine may have ranked the list instead
                    // of the work. Transfer only to an exact, standalone title
                    // opening real prose; never promote a verse or note.
                    if level == 0
                        && (!self.source_boundary(index) || self.source_boundary(index + 1))
                        || blocks[index].kind != BlockKind::Paragraph
                        || !blocks
                            .get(index + 1)
                            .is_some_and(|b| b.kind == BlockKind::Paragraph && label(b).is_none())
                    {
                        return false;
                    }
                    headings.push((index, level.max(1)));
                }
                has_body |= blocks.get(index + 1).is_some_and(|b| b.level == 0);
                next = index + 1;
                true
            });
            if complete && has_body {
                omit[list.omit].fill(true);
            } else {
                headings.truncate(first);
            }
        }
        for (index, level) in headings {
            let block = &mut self.document.blocks[index];
            block.kind = BlockKind::Heading;
            block.level = level;
        }
        self.remove_contents(|i| omit[i]);
    }
}
