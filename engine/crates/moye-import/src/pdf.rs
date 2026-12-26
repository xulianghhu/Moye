//! Read unprotected PDFs locally. Keep layout-specific editions out of the
//! ordinary reflow path, even when their outlines have been changed or lost.

mod content;
pub(crate) mod edition;
mod font;
mod legacy;
mod lines;

use crate::{trim, Book, ImportError, Result, MAX_BINARY, MAX_BLOCKS, MAX_TEXT};
use content::Reader;
use lopdf::{decode_text_string, Dictionary, Document, Object, ObjectId};
use moye_model::BlockKind;
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;

const BROKEN: ImportError = ImportError::Invalid("PDF 文件损坏或结构不完整");
const RESTRICTED: ImportError = ImportError::Invalid("PDF 已加密或禁止复制，无法提取文字。");
const MAX_PAGES: usize = 50_000;
type Heading = (String, u8);

// lopdf can open some owner-restricted documents automatically. Reject the
// trailer key before loading, including PDF name escapes such as /En#63rypt.
fn encryption_key(mut name: &[u8]) -> bool {
    for expected in b"Encrypt" {
        match name {
            [byte, rest @ ..] if byte == expected => name = rest,
            [b'#', a, b, rest @ ..]
                if (*a as char).to_digit(16) == Some(u32::from(expected >> 4))
                    && (*b as char).to_digit(16) == Some(u32::from(expected & 15)) =>
            {
                name = rest;
            }
            _ => return false,
        }
    }
    name.first()
        .is_none_or(|c| c.is_ascii_whitespace() || b"\0()<>[]{}/%".contains(c))
}

fn load_unprotected_pdf(file: File) -> Result<(Vec<u8>, Document)> {
    let size = file.metadata()?.len();
    if size > MAX_BINARY as u64 {
        return Err(ImportError::TooLarge);
    }
    let mut bytes = Vec::with_capacity(size as usize);
    file.take(MAX_BINARY as u64 + 1).read_to_end(&mut bytes)?;
    let pdf = parse_unprotected_pdf(&bytes)?;
    Ok((bytes, pdf))
}

fn parse_unprotected_pdf(bytes: &[u8]) -> Result<Document> {
    if bytes.len() > MAX_BINARY {
        return Err(ImportError::TooLarge);
    }
    if !bytes.starts_with(b"%PDF-") || !bytes.trim_ascii_end().ends_with(b"%%EOF") {
        return Err(BROKEN);
    }
    if bytes.split(|b| *b == b'/').skip(1).any(encryption_key) {
        return Err(RESTRICTED);
    }
    let pdf = Document::load_mem(bytes)?;
    if pdf.trailer.has(b"Encrypt") || pdf.was_encrypted() {
        return Err(RESTRICTED);
    }
    Ok(pdf)
}

fn optional<'a>(pdf: &'a Document, dict: &'a Dictionary, key: &[u8]) -> Result<Option<&'a Object>> {
    if !dict.has(key) {
        return Ok(None);
    }
    match dict.get_deref(key, pdf)? {
        Object::Null => Ok(None),
        value => Ok(Some(value)),
    }
}

fn text_string(value: &Object) -> Result<String> {
    let bytes = value.as_str()?;
    if bytes.starts_with(&[0xfe, 0xff]) && bytes.len() % 2 != 0 {
        return Err(BROKEN);
    }
    if let Some(utf8) = bytes.strip_prefix(b"\xef\xbb\xbf") {
        return String::from_utf8(utf8.to_vec()).map_err(|_| BROKEN);
    }
    Ok(decode_text_string(value)?)
}

fn field(pdf: &Document, dict: &Dictionary, key: &[u8]) -> Result<String> {
    let Some(value) = optional(pdf, dict, key)? else {
        return Ok(String::new());
    };
    if value.as_str()?.len() > 64 * 1024 {
        return Err(ImportError::TooLarge);
    }
    Ok(trim(&text_string(value)?).to_owned())
}

fn destination(pdf: &Document, value: &Object) -> Option<ObjectId> {
    let (_, value) = pdf.dereference(value).ok()?;
    let dest = match value {
        Object::Dictionary(dict) => dict.get_deref(b"D", pdf).ok()?,
        other => other,
    };
    dest.as_array().ok()?.first()?.as_reference().ok()
}

fn named_destinations(pdf: &Document) -> Result<HashMap<&[u8], ObjectId>> {
    let mut names = HashMap::new();
    let catalog = pdf.catalog()?;
    if catalog.has(b"Dests") {
        for (name, dest) in catalog.get_deref(b"Dests", pdf)?.as_dict()?.iter() {
            if let Some(id) = destination(pdf, dest) {
                names.insert(name.as_slice(), id);
            }
        }
    }
    let mut pending = Vec::new();
    if catalog.has(b"Names") {
        let trees = catalog.get_deref(b"Names", pdf)?.as_dict()?;
        if trees.has(b"Dests") {
            pending.push(trees.get(b"Dests")?);
        }
    }
    let mut visited = HashSet::new();
    while let Some(node) = pending.pop() {
        let (id, node) = pdf.dereference(node)?;
        if id.is_some_and(|id| !visited.insert(id)) {
            return Err(BROKEN);
        }
        let tree = node.as_dict()?;
        if tree.has(b"Kids") {
            pending.extend(tree.get_deref(b"Kids", pdf)?.as_array()?);
        } else {
            let entries = tree.get_deref(b"Names", pdf)?.as_array()?;
            for pair in entries.chunks_exact(2) {
                if let Some(id) = destination(pdf, &pair[1]) {
                    names.insert(pair[0].as_str()?, id);
                }
            }
        }
        if pending.len() + names.len() + visited.len() > MAX_BLOCKS {
            return Err(ImportError::TooLarge);
        }
    }
    Ok(names)
}

fn bookmark_target<'a>(pdf: &'a Document, item: &'a Dictionary) -> Option<&'a Object> {
    if item.has(b"Dest") {
        return item.get_deref(b"Dest", pdf).ok();
    }
    let action = item.get_deref(b"A", pdf).ok()?.as_dict().ok()?;
    if action.get(b"S").ok()?.as_name().ok()? != b"GoTo" {
        return None;
    }
    action.get_deref(b"D", pdf).ok()
}

// Walk the linked outline by object, not by title: repeated headings can
// belong to different chapters, or even occur on the same page.
fn bookmarks(pdf: &Document, pages: &[ObjectId], book: &mut Book) -> Result<Vec<Vec<Heading>>> {
    let mut result = vec![Vec::new(); pages.len()];
    let catalog = pdf.catalog()?;
    let Some(outlines) = optional(pdf, catalog, b"Outlines")? else {
        return Ok(result);
    };
    let root = outlines.as_dict()?;
    if !root.has(b"First") {
        return Ok(result);
    }
    let page_numbers: HashMap<_, _> = pages.iter().enumerate().map(|(i, &id)| (id, i)).collect();
    let mut named = None;
    let mut seen = HashSet::new();
    let mut stack = vec![(root.get(b"First")?.as_reference()?, 1u8)];
    let mut bytes = 0;
    while let Some((id, level)) = stack.pop() {
        if !seen.insert(id) {
            return Err(BROKEN);
        }
        if seen.len() > MAX_BLOCKS || level > 96 {
            return Err(ImportError::TooLarge);
        }
        let item = pdf.get_dictionary(id)?;
        if item.has(b"Next") {
            stack.push((item.get(b"Next")?.as_reference()?, level));
        }
        if item.has(b"First") {
            stack.push((item.get(b"First")?.as_reference()?, level + 1));
        }
        let name = field(pdf, item, b"Title")?;
        bytes += name.len();
        if bytes > MAX_TEXT {
            return Err(ImportError::TooLarge);
        }
        let target = match bookmark_target(pdf, item) {
            Some(Object::Name(key) | Object::String(key, _)) => {
                if named.is_none() {
                    named = Some(named_destinations(pdf)?);
                }
                named
                    .as_ref()
                    .and_then(|names| names.get(key.as_slice()))
                    .copied()
            }
            Some(value) => destination(pdf, value),
            None => None,
        };
        if let Some(&index) = target
            .and_then(|id| page_numbers.get(&id))
            .filter(|_| !name.is_empty())
        {
            result[index].push((name, level));
        } else {
            book.warn("部分 PDF 书签没有可用的书内目标，已保留正文。");
        }
    }
    Ok(result)
}

fn append_page(book: &mut Book, lines: &[String], marks: &[Heading]) -> Result<()> {
    // Unmatched bookmarks must not rescan the entire page for every label.
    let mut positions: HashMap<&str, Vec<usize>> = HashMap::new();
    if !marks.is_empty() {
        for (index, line) in lines.iter().enumerate() {
            positions.entry(line).or_default().push(index);
        }
    }
    let mut offset = 0;
    for (title, level) in marks {
        let position = positions
            .get(title.as_str())
            .and_then(|hits| hits.get(hits.partition_point(|&i| i < offset)));
        if let Some(&index) = position {
            for line in &lines[offset..index] {
                book.append(line, 0, BlockKind::Paragraph)?;
            }
            offset = index + 1;
        }
        book.append(title, *level, BlockKind::Paragraph)?;
    }
    for line in &lines[offset..] {
        book.append(line, 0, BlockKind::Paragraph)?;
    }
    Ok(())
}

fn checked_pages(pdf: &Document) -> Result<Vec<ObjectId>> {
    let count = pdf
        .catalog()?
        .get_deref(b"Pages", pdf)?
        .as_dict()?
        .get_deref(b"Count", pdf)?
        .as_i64()?;
    if count > MAX_PAGES as i64 {
        return Err(ImportError::TooLarge);
    }
    let mut pages = Vec::new();
    for id in pdf.page_iter() {
        if pages.len() == MAX_PAGES {
            return Err(ImportError::TooLarge);
        }
        pages.push(id);
    }
    if pages.is_empty() || count != pages.len() as i64 {
        return Err(BROKEN);
    }
    // Old development builds had no manifest. Their deterministic body
    // subsets can rule out reflow or a relabelled legacy book, never admit one.
    if !pdf.catalog()?.has(edition::MARKER)
        && pages
            .last()
            .is_some_and(|&page| edition::rust_body(pdf, page))
    {
        return Err(ImportError::PdfEdition);
    }
    Ok(pages)
}

fn metadata(pdf: &Document) -> Result<(Option<&Dictionary>, String)> {
    let info = optional(pdf, &pdf.trailer, b"Info")?
        .map(Object::as_dict)
        .transpose()?;
    let creator = match info {
        Some(info) => field(pdf, info, b"Creator")?,
        None => String::new(),
    };
    Ok((info, creator))
}

fn moye_creator(creator: &str) -> bool {
    creator.starts_with("墨叶 · Rust")
        || creator == "墨叶 · 古籍排印"
        || creator.starts_with("墨叶 · 古籍排印 ")
}

/// Validate the exact immutable bytes passed to the scan renderer. Even legacy
/// editions with readable text must stay on their dedicated import path.
pub fn scan_pdf_pages(bytes: &[u8]) -> Result<usize> {
    let pdf = parse_unprotected_pdf(bytes)?;
    let (_, creator) = metadata(&pdf)?;
    if pdf.catalog()?.has(edition::MARKER) || moye_creator(&creator) {
        return Err(ImportError::PdfEdition);
    }
    Ok(checked_pages(&pdf)?.len())
}

pub(super) fn read(
    book: &mut Book,
    file: File,
    allow_edition: bool,
) -> Result<Option<edition::PdfEdition>> {
    let (bytes, pdf) = load_unprotected_pdf(file)?;
    let (info, creator) = metadata(&pdf)?;
    let old = matches!(creator.as_str(), "墨叶 · 古籍排印" | "墨叶 · 古籍排印 1.0");
    // A damaged or relabelled book must not fall through to text extraction.
    if pdf.catalog()?.has(edition::MARKER) || (!old && moye_creator(&creator)) {
        if allow_edition {
            return edition::PdfEdition::parse(bytes, &pdf).map(Some);
        }
        return Err(ImportError::PdfEdition);
    }
    if let Some(info) = info {
        let title = field(&pdf, info, b"Title")?;
        if !title.is_empty() {
            book.document.title = title;
        }
        book.document.author = field(&pdf, info, b"Author")?;
    }
    drop(bytes);
    let pages = checked_pages(&pdf)?;
    let marks = bookmarks(&pdf, &pages, book)?;
    let mut reader = Reader::new(&pdf);
    if old {
        legacy::read(book, &mut reader, &pages, &marks)?;
        return Ok(None);
    }
    let mut blank = Vec::new();
    for (index, &page) in pages.iter().enumerate() {
        let lines = reader.lines(page)?;
        if lines.is_empty() {
            blank.push(index + 1);
            continue;
        }
        append_page(book, &lines, &marks[index])?;
        book.end_unit(crate::Unit::Page);
    }
    if !blank.is_empty() {
        let sample = blank
            .iter()
            .take(8)
            .map(usize::to_string)
            .collect::<Vec<_>>()
            .join("、");
        book.warn(&format!(
            "有 {} 页无文字，已跳过（页码：{sample}）。",
            blank.len()
        ));
    }
    if reader.mapped_radicals {
        book.warn("PDF 字形映射含未标注原文的部首字符，已按映射保留，请核对原件。");
    }
    book.warn("按 PDF 文字层重排，请核对分栏、换行、页眉和书签位置。");
    Ok(None)
}
