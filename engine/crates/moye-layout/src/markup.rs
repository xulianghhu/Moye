use crate::notes::Endpoint;
use moye_model::{Block, BlockKind};
use std::ops::Range;

#[derive(Default)]
pub(super) struct Markup {
    pub notes: Vec<Range<usize>>,
    pub markers: Vec<Range<usize>>,
    pub imprint: Option<Imprint>,
    pub heading: Option<Range<usize>>,
    titles: Vec<Range<usize>>,
    hidden_marks: Vec<usize>,
}

pub(super) struct Imprint {
    pub name: Range<usize>,
    pub prefix_size: f32,
    pub prefix_height: f32,
}

pub(super) static EMPTY: Markup = Markup {
    notes: Vec::new(),
    markers: Vec::new(),
    imprint: None,
    heading: None,
    titles: Vec::new(),
    hidden_marks: Vec::new(),
};

fn is_number(c: char) -> bool {
    c.is_ascii_digit() || matches!(c, '０'..='９') || "〇零一二三四五六七八九十百千兩两".contains(c)
}

// A volume can carry a short label after a separator. A work number or a
// chapter title starting with the same characters is not a volume boundary.
pub fn volume_heading(text: &str) -> bool {
    let text = text.trim();
    let tail = if let Some(rest) = text.strip_prefix('第') {
        let start = rest.trim_start();
        let end = start.trim_start_matches(is_number);
        if start == end {
            return false;
        }
        let Some(tail) = end.trim_start().strip_prefix('卷') else {
            return false;
        };
        tail
    } else if let Some(rest) = text.strip_prefix('卷') {
        if let Some(tail) = rest.strip_prefix(['首', '末']) {
            tail
        } else {
            let start = rest.strip_prefix(['之', '第']).unwrap_or(rest).trim_start();
            let end = start.trim_start_matches(|c| is_number(c) || "上中下".contains(c));
            if start == end {
                return false;
            }
            end
        }
    } else {
        return false;
    };
    let label = tail.trim_start_matches(|c: char| c.is_whitespace() || "：:·".contains(c));
    tail.is_empty()
        || (label.len() < tail.len()
            && (1..=40).contains(&label.chars().take(41).count())
            && !label.contains(['。', '！', '？', '；'])
            && work_parts(text).is_none())
}

// In a numbered work such as 卷一-二【篇名】 the brackets hold the title itself.
pub(super) fn work_parts(text: &str) -> Option<(&str, &str, &str)> {
    let volume = text.strip_prefix('卷')?.trim_start();
    let rest = volume.trim_start_matches(is_number);
    let volume = &volume[..volume.len() - rest.len()];
    let item = rest
        .trim_start()
        .strip_prefix(['_', '＿', '－', '-'])?
        .trim_start();
    let rest = item.trim_start_matches(is_number);
    let item = &item[..item.len() - rest.len()];
    let name = rest.trim_start().strip_prefix('【')?;
    (!volume.is_empty() && !item.is_empty()).then_some((volume, item, name))
}

impl Markup {
    /// Index balanced spans only in the block being visited. A page may start
    /// inside a long gloss, or in the middle of a title within that gloss.
    pub fn scan(
        block: &Block,
        wood: bool,
        endpoints: &[Endpoint],
        book_lines: bool,
        glosses: bool,
    ) -> Option<Box<Self>> {
        let text = &block.text;
        let notes = glosses && !(block.kind == BlockKind::Heading && work_parts(text).is_some());
        if endpoints.is_empty()
            && !(notes && text.contains(['【', '（', '(', '〔'])
                || wood
                    && (text.contains(['"', '\'', '＂', '＇'])
                        || book_lines && text.contains('《')))
        {
            return None;
        }
        let mut marks = Self {
            markers: endpoints
                .iter()
                .map(|e| e.source.start..e.source.end)
                .collect(),
            ..Self::default()
        };
        let mut start = 0;
        let mut closers = Vec::new();
        let mut pending = [None; 4];
        for (byte, c) in text.char_indices() {
            let end = byte + c.len_utf8();
            if wood {
                if let Some(i) = ['"', '\'', '＂', '＇'].iter().position(|&q| c == q) {
                    let after_word = text[..byte].ends_with(|p: char| p.is_ascii_alphanumeric());
                    let apostrophe = matches!(c, '\'' | '＇')
                        && after_word
                        && text[end..].starts_with(|p: char| p.is_ascii_alphanumeric());
                    if !apostrophe {
                        if let Some(open) = pending[i].take() {
                            marks.hidden_marks.extend([open, byte]);
                        } else if !after_word {
                            pending[i] = Some(byte);
                        }
                    }
                }
            }
            if !notes {
                continue;
            }
            let close = match c {
                '【' => '】',
                '（' => '）',
                '(' => ')',
                '〔' => '〕',
                _ => {
                    if closers.last() == Some(&c) {
                        closers.pop();
                        if closers.is_empty() {
                            let at = marks.markers.partition_point(|m| m.start < start);
                            if marks.markers.get(at).is_some_and(|m| m.start < end) {
                                continue;
                            }
                            marks.notes.push(start..end);
                            if wood
                                && block.kind == BlockKind::Heading
                                && c == '】'
                                && !text[start + '【'.len_utf8()..byte]
                                    .bytes()
                                    .all(|b| b.is_ascii_digit())
                            {
                                marks.hidden_marks.extend([start, byte]);
                            }
                        }
                    }
                    continue;
                }
            };
            if closers.is_empty() {
                start = byte;
            }
            closers.push(close);
        }
        marks.hidden_marks.sort_unstable();
        if wood && text.contains('《') {
            let heading = block.kind == BlockKind::Heading;
            let mut from = 0;
            for note in &marks.notes {
                if book_lines && !heading {
                    book_titles(text, from..note.start, &mut marks.titles);
                }
                if !heading || book_lines {
                    book_titles(text, note.clone(), &mut marks.titles);
                }
                from = note.end;
            }
            if book_lines && !heading {
                book_titles(text, from..text.len(), &mut marks.titles);
            }
        }
        Some(Box::new(marks))
    }

    pub fn in_note(&self, byte: usize) -> bool {
        let i = self.notes.partition_point(|r| r.end <= byte);
        self.notes.get(i).is_some_and(|r| r.start <= byte)
    }

    pub fn hidden_mark(&self, text: &str, byte: usize, c: char) -> bool {
        match c {
            '"' | '\'' | '＂' | '＇' | '【' | '】' => {
                self.hidden_marks.binary_search(&byte).is_ok()
            }
            '’' if text[..byte].ends_with(|p: char| p.is_ascii_alphanumeric())
                && text[byte + c.len_utf8()..].starts_with(|p: char| p.is_ascii_alphanumeric()) =>
            {
                false
            }
            _ => "「」『』“”‘’﹁﹂﹃﹄〝〞〟«»‹›".contains(c),
        }
    }

    pub fn wave(&self, byte: usize) -> bool {
        let i = self.titles.partition_point(|s| s.end <= byte);
        self.titles.get(i).is_some_and(|s| s.start <= byte)
    }

    pub fn book_mark(&self, byte: usize, c: char) -> bool {
        match c {
            '《' => self.wave(byte + c.len_utf8()),
            '》' if byte > 0 => self.wave(byte - 1),
            _ => false,
        }
    }
}

// Only unambiguous pairs within one typographic run get a book line.
fn book_titles(text: &str, run: Range<usize>, titles: &mut Vec<Range<usize>>) {
    let mut open = None;
    let mut depth = 0;
    for (offset, mark) in text[run.clone()].match_indices(['《', '》']) {
        let at = run.start + offset;
        if mark == "《" {
            open = (depth == 0).then_some(at + mark.len());
            depth += 1;
        } else if depth > 0 {
            depth -= 1;
            if let Some(start) = open.take() {
                if !text[start..at].trim().is_empty() {
                    titles.push(start..at);
                }
            }
        }
    }
}
