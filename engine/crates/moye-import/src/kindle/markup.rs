use super::MAX_PART;
use crate::{is_contents_title, trim, Book, ImportError, Result, Unit, MAX_TEXT};
use moye_model::BlockKind;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use std::collections::HashMap;

const HTML: ImportError = ImportError::Invalid("Kindle 正文 HTML 损坏或缺少完整的正文。");

fn internal(tag: &BytesStart<'_>) -> Result<bool> {
    for attr in tag.html_attributes().with_checks(false) {
        let attr = attr.map_err(|_| HTML)?;
        let key = attr.key.as_ref();
        let value = attr.value.as_ref();
        if key.eq_ignore_ascii_case(b"filepos") {
            return Ok(!value.is_empty() && value.iter().all(u8::is_ascii_digit));
        }
        if key.eq_ignore_ascii_case(b"href") {
            return Ok(value.starts_with(b"#") || value.starts_with(b"kindle:pos:"));
        }
    }
    Ok(false)
}

#[derive(Default)]
struct Line {
    text: String,
    level: u8,
    linked: bool,
    prose: bool,
}

impl Line {
    fn push(&mut self, s: &str, link: bool) -> Result<()> {
        if self.text.len() + s.len() > MAX_TEXT {
            return Err(ImportError::TooLarge);
        }
        if !trim(s).is_empty() {
            self.linked |= link;
            self.prose |= !link;
        }
        if s.contains(['\r', '\n', '\t']) {
            for (i, word) in s.split_whitespace().enumerate() {
                if i > 0 {
                    self.text.push(' ');
                }
                self.text.push_str(word);
            }
        } else {
            self.text.push_str(s);
        }
        Ok(())
    }
}

#[derive(Default)]
pub(super) struct Chapters {
    links: Vec<usize>,
}

impl Chapters {
    fn flush(&mut self, book: &mut Book, line: &mut Line) -> Result<()> {
        let index = book.document.blocks.len();
        book.append(&line.text, line.level, BlockKind::Paragraph)?;
        if line.linked && !line.prose && book.document.blocks.len() == index + 1 {
            self.links.push(index);
        }
        line.text.clear();
        line.linked = false;
        line.prose = false;
        Ok(())
    }

    pub fn append(&mut self, book: &mut Book, html: &str) -> Result<()> {
        if html.len() > MAX_PART {
            return Err(ImportError::TooLarge);
        }
        if html.contains("<!ENTITY") || html.contains('\0') {
            return Err(HTML);
        }
        // Legacy Mobipocket uses HTML void elements, optional paragraph ends
        // and unbound mbp:pagebreak tags, not necessarily well-formed XHTML.
        let mut reader = Reader::from_str(html);
        let config = reader.config_mut();
        config.check_end_names = false;
        config.allow_unmatched_ends = true;
        config.allow_dangling_amp = true;
        config.expand_empty_elements = true;
        let mut line = Line::default();
        let mut link = false;
        let mut body = false;
        let mut complete = false;
        let mut ignored = None;
        let mut nodes = 0;
        loop {
            let event = reader.read_event().map_err(|_| HTML)?;
            nodes += 1;
            if nodes > 1_000_000 {
                return Err(ImportError::TooLarge);
            }
            let (name, opening) = match &event {
                Event::Start(tag) => (tag.local_name(), true),
                Event::End(tag) => (tag.local_name(), false),
                Event::Eof => break,
                _ if !body || ignored.is_some() => continue,
                Event::Text(text) => {
                    line.push(&text.decode().map_err(|_| HTML)?, link)?;
                    continue;
                }
                Event::CData(text) => {
                    line.push(&text.decode().map_err(|_| HTML)?, link)?;
                    continue;
                }
                Event::GeneralRef(entity) => {
                    if let Some(c) = entity.resolve_char_ref().map_err(|_| HTML)? {
                        line.push(c.encode_utf8(&mut [0; 4]), link)?;
                    } else {
                        let name = entity.decode().map_err(|_| HTML)?;
                        line.push(
                            quick_xml::escape::resolve_html5_entity(&name).ok_or(HTML)?,
                            link,
                        )?;
                    }
                    continue;
                }
                _ => continue,
            };
            let name = name.as_ref().to_ascii_lowercase();
            if let Some(skip) = &ignored {
                if !opening && *skip == name {
                    ignored = None;
                }
                continue;
            }
            match name.as_slice() {
                b"body" => {
                    if body == opening {
                        return Err(HTML);
                    }
                    if !opening {
                        self.flush(book, &mut line)?;
                        book.end_unit(Unit::Chapters);
                        complete = true;
                    }
                    body = opening;
                }
                _ if !body => {}
                b"style" | b"script" | b"noscript" | b"title" | b"rp" if opening => {
                    ignored = Some(name);
                }
                b"img" | b"image" | b"object" if opening => book.image(),
                b"rt" => line.push(if opening { "【" } else { "】" }, link)?,
                b"a" => {
                    link = match &event {
                        Event::Start(tag) => internal(tag)?,
                        _ => false,
                    }
                }
                [b'h', n @ b'1'..=b'6'] => {
                    self.flush(book, &mut line)?;
                    line.level = if opening { n - b'0' } else { 0 };
                }
                b"p" | b"br" | b"hr" | b"pagebreak" | b"blockquote" | b"div" | b"li" | b"dt"
                | b"dd" | b"td" | b"tr" | b"section" | b"article" | b"pre" | b"aside" => {
                    self.flush(book, &mut line)?;
                    if opening && name == b"pagebreak" {
                        book.end_unit(Unit::Chapters);
                    }
                }
                _ => {}
            }
        }
        if !complete || body || ignored.is_some() {
            return Err(HTML);
        }
        Ok(())
    }

    pub fn finish(self, book: &mut Book, outline: Vec<(String, u8)>) {
        if self.links.is_empty() && outline.is_empty() {
            return;
        }
        let blocks = &book.document.blocks;
        let mut linked = vec![false; blocks.len()];
        let may_have_contents = self.links.len() >= 2;
        for i in self.links {
            linked[i] = true;
        }
        let mut positions: HashMap<&str, Vec<usize>> = outline
            .iter()
            .map(|(name, _)| (name.as_str(), Vec::new()))
            .collect();
        if !outline.is_empty() {
            for (i, block) in blocks.iter().enumerate().filter(|(i, _)| !linked[*i]) {
                if let Some(hits) = positions.get_mut(block.text.as_str()) {
                    hits.push(i);
                }
            }
        }
        let mut matched = Vec::new();
        let mut start = 0;
        for (name, level) in &outline {
            if let Some(&i) = positions
                .get(name.as_str())
                .and_then(|p| p.get(p.partition_point(|&i| i < start)))
            {
                matched.push((i, *level));
                start = i + 1;
            }
        }
        if matched.len() != outline.len() {
            book.warn("部分 Kindle 目录项未与原文对齐，已保留正文标题。");
        }
        for (i, level) in matched {
            book.document.blocks[i].kind = BlockKind::Heading;
            book.document.blocks[i].level = level.min(6);
        }

        if !may_have_contents {
            return;
        }
        // Some MOBI7 books put the linked contents *after* the prose. Never
        // discard a link just because it sits next to a table of contents.
        let blocks = &book.document.blocks;
        let mut omit = vec![false; blocks.len()];
        let mut headings = HashMap::new();
        for (i, block) in blocks.iter().enumerate() {
            if !linked[i] && block.level > 0 {
                headings.entry(block.text.as_str()).or_insert(i);
            }
        }
        for (i, caption) in blocks.iter().enumerate() {
            if linked[i] || !is_contents_title(&caption.text, &book.document.title) {
                continue;
            }
            let mut prev = None;
            let mut end = i + 1;
            while end < blocks.len() && linked[end] {
                let Some(&target) = headings.get(blocks[end].text.as_str()) else {
                    break;
                };
                if prev.is_some_and(|p| target <= p) {
                    break;
                }
                prev = Some(target);
                end += 1;
            }
            if end >= i + 3 {
                omit[i..end].fill(true);
            }
        }
        book.remove_contents(|i| omit[i]);
    }
}
