//! Local, read-only text import. Neither ZIP members nor linked resources are
//! extracted to the file system.
//!
//! TXT accepts UTF-8 or BOM-marked UTF-16, with `#` through `######` headings
//! and traditional chapter labels. A unique explicit 作者： credit in the
//! first 20 non-empty lines also supplies metadata, without removing the line.
//! A numbered work split at punctuation may continue into one plain paragraph
//! ending in 】 before a separate credit, within the same source unit.
//! A printed list of titles is omitted only on evidence of an ordered
//! repetition at the articles. EPUB follows the spine and reads XHTML, NCX and EPUB 3
//! navigation without duplicating linked contents in the body. A visible
//! superscript (one to three ASCII digits in `[]`, or `①`–`⑳`) can identify a matching note in
//! the next paragraph, including a locally styled continuation. Explicit
//! note links retain their manuscript anchors across chapters and restarts.
//! A leaf `span.text-1` after prose in a paragraph
//! becomes a `【】` gloss only with a citation cue or a matching commentary
//! heading, local stylesheet and note container in that section. DOCX uses
//! paragraph styles and outline levels and inserts footnotes and endnotes in
//! brackets. Ordinary PDFs use their text layer and internal bookmarks.
//! Marked ActualText takes precedence over font mappings. Word gaps use
//! TJ displacements and simple-font widths; columns and raised text are
//! inferred from page coordinates, not OCR or Unicode normalization.
//! Recognized Moye editions are not reflowed as ordinary PDFs. Images are
//! not OCR'd and protected documents are not opened. PDFs are limited to
//! 256 MiB on disk, 50,000 pages, 8 MiB of page instructions, and 128 MiB
//! across page, form and Unicode mapping streams and marked replacements.
//! Unprotected BOOKMOBI files use a single MOBI7 or KF8 rendition (KF8
//! for hybrids). Uncompressed, PalmDOC and HUFF/CDIC text are read in-process.
//! Kindle input may be up to 256 MiB. Text, indexes and the dictionary share
//! a 128 MiB budget. HUFF/CDIC is limited to 262,144 phrases and 32 nested
//! expansions, and each phrase must fit in a single text record.
//!
//! Identified copyright pages or chapters are reported as disjoint ranges
//! in the final block list, after contents deduplication. Import keeps the
//! original text; deciding whether to hide these units belongs to the session.
//! A copyright heading, permission prefix or year cannot by itself identify
//! a notice; ambiguous credits and statements mixed with prose are retained.
//!
//! Input is limited to 32 MiB of text and 300,000 blocks. Archives may have
//! 50,000 entries; parts may expand to 48 MiB each, 128 MiB in total plus
//! up to 256 MiB of validated Moye SVG position attributes, at most 64 B per
//! text element. The source text and per-part limits do not change.

mod archive;
mod contents;
mod copyright;
mod docx;
mod epub;
mod kindle;
mod pdf;

pub use pdf::edition::{EditionBookmark, EditionLink, PdfEdition};
pub use pdf::scan_pdf_pages;

use contents::is_contents_title;
use copyright::Unit;
use moye_model::{Block, BlockKind, Document, NoteAnchor};
use regex_lite::Regex;
use serde::Serialize;
use std::fs::File;
use std::io::{self, BufRead, BufReader, Read};
use std::ops::Range;
use std::path::Path;
use std::sync::LazyLock;
use thiserror::Error;

const MIB: usize = 1024 * 1024;
const MAX_TEXT: usize = 32 * MIB;
const MAX_BLOCKS: usize = 300_000;
const MAX_BINARY: usize = 256 * MIB;

#[derive(Debug, Serialize)]
pub struct ImportResult {
    pub document: Document,
    pub warnings: Vec<String>,
    /// Zero-based half-open ranges in `document.blocks`, one per source unit.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub copyright_ranges: Vec<Range<usize>>,
    /// True only for verified, already converted Moye SVG text editions.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub s2t_applied: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub note_anchors: Vec<NoteAnchor>,
}

/// Fixed editions have physical pages, not editable manuscript offsets.
pub enum ImportedFile {
    Manuscript(ImportResult),
    Edition(PdfEdition),
}

#[derive(Debug, Error)]
pub enum ImportError {
    #[error("读取文档失败：{0}")]
    Io(#[from] io::Error),
    #[error("文档压缩包损坏、已加密或压缩方式不受支持：{0}")]
    Zip(#[from] zip::result::ZipError),
    #[error("文档 XML 无法解析：{0}")]
    Xml(#[from] roxmltree::Error),
    #[error("Word 正文 XML 无法解析：{0}")]
    WordXml(#[from] quick_xml::Error),
    #[error("PDF 文件损坏或结构不受支持：{0}")]
    Pdf(#[from] lopdf::Error),
    #[error("已识别墨叶成书 PDF。为免重复排入封面、目录和版心，暂不重排，请使用原始文档。")]
    PdfEdition,
    #[error("只支持 TXT、EPUB、DOCX、文字版 PDF 和无 DRM 的 MOBI、AZW、AZW3 导入")]
    Unsupported,
    #[error("文档过大或结构过于复杂，请分卷处理")]
    TooLarge,
    #[error("没有可排版的文字，扫描件或纯图片书请先做 OCR")]
    Empty,
    #[error("{0}")]
    Invalid(&'static str),
}

type Result<T> = std::result::Result<T, ImportError>;

/// Import a local TXT, EPUB, DOCX, text PDF or DRM-free Kindle text book.
/// Report non-fatal omissions separately from the original text.
pub fn import_file(path: &Path) -> Result<ImportResult> {
    match open_file(path, false)? {
        ImportedFile::Manuscript(result) => Ok(result),
        ImportedFile::Edition(_) => Err(ImportError::PdfEdition),
    }
}

/// Opt in to a separate, read-only path for verified Moye PDF editions.
pub fn open_file(path: &Path, allow_edition: bool) -> Result<ImportedFile> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .ok_or(ImportError::Unsupported)?
        .to_ascii_lowercase();
    if !matches!(
        ext.as_str(),
        "txt" | "epub" | "docx" | "pdf" | "mobi" | "azw" | "azw3"
    ) {
        return Err(ImportError::Unsupported);
    }
    let mut book = Book::default();
    if let Some(stem) = path.file_stem() {
        book.document.title = stem.to_string_lossy().trim().to_owned();
    }
    if !path.metadata()?.is_file() {
        return Err(ImportError::Invalid("请选择普通文档文件"));
    }
    let file = File::open(path)?;
    match ext.as_str() {
        "txt" => {
            text(&mut book, file)?;
            book.end_unit(Unit::Chapters);
            let front = book.document.blocks.iter().take(20);
            if let Some(author) = printed_author(front.map(|b| (b.text.as_str(), b.level))) {
                book.document.author = author;
            }
        }
        "epub" => epub::read(&mut book, archive::Archive::new(file)?)?,
        "docx" => docx::read(&mut book, archive::Archive::new(file)?)?,
        "pdf" => {
            if let Some(edition) = pdf::read(&mut book, file, allow_edition)? {
                return Ok(ImportedFile::Edition(edition));
            }
        }
        "mobi" | "azw" | "azw3" => kindle::read(&mut book, file)?,
        _ => return Err(ImportError::Unsupported),
    }
    if ext != "epub" {
        book.join_work_titles(0..book.document.blocks.len());
    }
    book.remove_printed_contents();
    book.finish().map(ImportedFile::Manuscript)
}

fn credit(name: &str, role: &str) -> Option<String> {
    static CREDIT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new("^[\u{3400}-\u{9fff}\u{f900}-\u{faff}\u{20000}-\u{2ee5f}\u{30000}-\u{323af}]{2,8}(?:選注|选注|編著|编著|編選|编选|校注|譯注|译注|著|撰|編|编)?$").unwrap()
    });
    if matches!(
        name,
        "未知"
            | "作者不詳"
            | "作者不详"
            | "佚名"
            | "不詳"
            | "不详"
            | "無名氏"
            | "无名氏"
            | "匿名"
            | "作者"
    ) {
        return None;
    }
    let value = format!("{name}{role}");
    CREDIT.is_match(&value).then_some(value)
}

fn printed_author<'a>(lines: impl Iterator<Item = (&'a str, u8)>) -> Option<String> {
    const ROLES: [&str; 9] = [
        "選注", "选注", "編著", "编著", "編選", "编选", "校注", "譯注", "译注",
    ];
    let mut author = None;
    let mut lines = lines.peekable();
    while let Some((line, _)) = lines.next() {
        let Some(value) = line
            .strip_prefix("作者")
            .and_then(|s| s.trim_start().strip_prefix([':', '：']))
        else {
            continue;
        };
        let name: String = value
            .chars()
            .filter(|c| !c.is_whitespace())
            .take(11)
            .collect();
        let role = match lines.peek() {
            Some((text, 0)) if ROLES.contains(text) => *text,
            _ => "",
        };
        let name = credit(&name, role)?;
        if author.as_ref().is_some_and(|old| old != &name) {
            return None;
        }
        author = Some(name);
    }
    author
}

fn text(book: &mut Book, file: File) -> Result<()> {
    if file.metadata()?.len() > MAX_TEXT as u64 {
        return Err(ImportError::TooLarge);
    }
    let mut input = BufReader::new(file.take(MAX_TEXT as u64 + 1));
    let mut line = String::new();
    let encoding = ImportError::Invalid("请将 TXT 另存为 UTF-8 或带 BOM 的 UTF-16");
    let decode = match input.fill_buf()?.get(..2) {
        Some([0xff, 0xfe]) => u16::from_le_bytes,
        Some([0xfe, 0xff]) => u16::from_be_bytes,
        _ => loop {
            line.clear();
            match input.read_line(&mut line) {
                Ok(0) => return Ok(()),
                Ok(_) if input.get_ref().limit() == 0 => return Err(ImportError::TooLarge),
                Ok(_) => book.paged_text(&line, 0, Unit::Chapters)?,
                Err(e) if e.kind() == io::ErrorKind::InvalidData => return Err(encoding),
                Err(e) => return Err(e.into()),
            }
        },
    };
    input.consume(2);
    let mut bytes = (&mut input).bytes();
    let mut failure = None;
    let units = std::iter::from_fn(|| {
        match (bytes.next()?, bytes.next()) {
            (Ok(a), Some(Ok(b))) => return Some(decode([a, b])),
            (Err(e), _) | (_, Some(Err(e))) => failure = Some(ImportError::Io(e)),
            (_, None) => failure = Some(ImportError::Invalid("UTF-16 文本损坏")),
        }
        None
    });
    for c in char::decode_utf16(units) {
        match c.map_err(|_| ImportError::Invalid("UTF-16 文本损坏"))? {
            '\r' | '\n' => {
                book.paged_text(&line, 0, Unit::Chapters)?;
                line.clear();
            }
            c => line.push(c),
        }
    }
    if let Some(error) = failure {
        return Err(error);
    }
    if input.get_ref().limit() == 0 {
        return Err(ImportError::TooLarge);
    }
    book.paged_text(&line, 0, Unit::Chapters)
}

#[derive(Default)]
struct Book {
    document: Document,
    warnings: Vec<String>,
    bytes: usize,
    units: Vec<(usize, Unit)>,
    s2t_applied: bool,
    note_anchors: Vec<NoteAnchor>,
}

fn trim(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || matches!(c, '\u{feff}' | '\u{200b}'))
}

static WORK: LazyLock<Regex> = LazyLock::new(|| {
    let n = "[〇零一二三四五六七八九十百千兩两0-9０-９]+";
    Regex::new(&format!(r"^卷[ 　]*({n})[ 　]*[_＿－-][ 　]*({n})[ 　]*【")).unwrap()
});

fn heading(s: &str) -> (&str, u8) {
    let hashes = s.bytes().take_while(|&c| c == b'#').count();
    if (1..=6).contains(&hashes) && s[hashes..].starts_with([' ', '\t']) {
        return (trim(&s[hashes..]), hashes as u8);
    }
    static CHAPTER: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(第[ 　]*[〇零一二三四五六七八九十百千两兩0-9０-９]+[ 　]*[卷章回部篇節节]|卷[之第]?[ 　]*[〇零一二三四五六七八九十百千两兩上下中0-9０-９]+|序言$|前言$|後記$|后记$|附錄$|附录$|.{1,32}【有序】$)[^。！？；]*$").unwrap()
    });
    if s.starts_with('卷') && WORK.is_match(s) {
        (s, 2)
    } else if s.len() < 240 && CHAPTER.is_match(s) {
        (s, 1)
    } else {
        (s, 0)
    }
}

fn work_opening(text: &str) -> Option<&str> {
    if !text.starts_with('卷') || !text.ends_with(['，', '、', '。']) || text.len() >= 240 {
        return None;
    }
    let parts = WORK.captures(text)?;
    // Imprint accepts at most four decimal digits, never mixed with Han numerals.
    let digits = |c: char| c.is_ascii_digit() || matches!(c, '０'..='９');
    for part in [&parts[1], &parts[2]] {
        if part.contains(digits) && (part.chars().count() > 4 || !part.chars().all(digits)) {
            return None;
        }
    }
    Some(&text[parts[0].len()..])
}

fn split_work(head: &Block, tail: &Block, author: &Block) -> bool {
    if head.kind != BlockKind::Heading
        || tail.kind != BlockKind::Paragraph
        || author.kind != BlockKind::Paragraph
        || head.text.len() + tail.text.len() > 240
    {
        return false;
    }
    let Some(end) = tail.text.strip_suffix('】') else {
        return false;
    };
    let Some(start) = work_opening(&head.text) else {
        return false;
    };
    // Reject a whole metrical continuation, not just two equal clauses at
    // the end of a longer title. A lone line can pair across the break.
    let previous = if end.contains('，') {
        None
    } else {
        start.rsplit_terminator(['，', '。']).next()
    };
    let mut phrases = end.split('，').chain(previous);
    let meter = phrases.next().map_or(0, |s| s.chars().count());
    if matches!(meter, 5 | 7) && phrases.all(|s| s.chars().count() == meter) {
        return false;
    }
    let (name, limit) = match author.text.split_once(['：', ':']) {
        Some(("作者" | "詩" | "诗" | "詞" | "词", name)) => (name.trim_start(), 8),
        _ => (author.text.as_str(), 3),
    };
    // A full stop may separate title clauses, but never scan past a gloss,
    // another bracket or another prose sentence to find a closing delimiter.
    let plain = |c: char| c.is_alphanumeric() || matches!(c, ' ' | '　' | '，' | '、');
    start.starts_with(char::is_alphabetic)
        && start.chars().all(|c| c == '。' || plain(c))
        && end.starts_with(char::is_alphabetic)
        && !matches!(end, "卷首" | "卷末")
        && end.ends_with(char::is_alphanumeric)
        && end.chars().all(plain)
        && name.chars().nth(limit).is_none()
        && credit(name, "").is_some()
}

impl Book {
    // Run after source styles, notes and navigation have settled, but before
    // indexing contents or copyright ranges. Fixed SVG blocks are off limits.
    fn join_work_titles(&mut self, candidates: impl IntoIterator<Item = usize>) {
        let blocks = &mut self.document.blocks;
        let count = blocks.len();
        let mut omit = Vec::new();
        for i in candidates {
            let Some([head, tail, author]) = blocks.get_mut(i..i + 3) else {
                continue;
            };
            if !split_work(head, tail, author) {
                continue;
            }
            let unit = self.units.partition_point(|&(end, _)| end <= i);
            if !matches!(self.units.get(unit), Some(&(end, Unit::Page | Unit::Chapters)) if i + 2 < end)
            {
                continue;
            }
            head.text.push_str(&tail.text);
            if omit.is_empty() {
                omit.resize(count, false);
            }
            omit[i + 1] = true;
        }
        if !omit.is_empty() {
            self.remove_contents(|i| omit[i]);
        }
    }

    fn warn(&mut self, message: &str) {
        if !self.warnings.iter().any(|w| w == message) {
            self.warnings.push(message.into());
        }
    }

    fn image(&mut self) {
        self.warn("检测到插图或嵌入对象，仅提取文字，图片中的字未识别。");
    }

    fn count_text(&mut self, s: &str) -> Result<()> {
        if s.chars().any(|c| c.is_control() && c != '\t') {
            return Err(ImportError::Invalid("文本含有无效控制字符，请检查文件编码"));
        }
        self.bytes += s.len();
        if self.bytes > MAX_TEXT {
            return Err(ImportError::TooLarge);
        }
        Ok(())
    }

    fn push(&mut self, block: Block) -> Result<()> {
        if self.document.blocks.len() >= MAX_BLOCKS {
            return Err(ImportError::TooLarge);
        }
        self.document.blocks.push(block);
        Ok(())
    }

    fn paged_text(&mut self, raw: &str, level: u8, unit: Unit) -> Result<()> {
        for (i, part) in raw.split('\u{c}').enumerate() {
            if i > 0 {
                self.end_unit(unit);
            }
            self.append(part, level, BlockKind::Paragraph)?;
        }
        Ok(())
    }

    fn append(&mut self, raw: &str, level: u8, kind: BlockKind) -> Result<()> {
        for line in raw.split([
            '\r', '\n', '\u{b}', '\u{c}', '\u{85}', '\u{2028}', '\u{2029}',
        ]) {
            let s = trim(line);
            if s.is_empty() {
                continue;
            }
            self.count_text(s)?;
            if s == "【有序】" && kind == BlockKind::Paragraph {
                if let Some(prev) = self.document.blocks.last_mut() {
                    if prev.level > 0 || prev.text.chars().take(31).count() <= 30 {
                        prev.text.push_str(s);
                        prev.level = prev.level.max(1);
                        prev.kind = BlockKind::Heading;
                        continue;
                    }
                }
            }
            let (s, rank) = if level == 0 && kind == BlockKind::Paragraph {
                heading(s)
            } else {
                (s, level)
            };
            if rank > 6 {
                self.warn("超过六级的标题已按六级导入。");
            }
            let block = if rank > 0 {
                Block::heading(rank.min(6), s)
            } else {
                Block {
                    kind,
                    ..Block::paragraph(s)
                }
            };
            self.push(block)?;
        }
        Ok(())
    }

    fn finish(mut self) -> Result<ImportResult> {
        if self.document.blocks.is_empty() {
            return Err(ImportError::Empty);
        }
        if self
            .document
            .blocks
            .iter()
            .any(|b| b.text.trim().is_empty())
        {
            return Err(ImportError::Invalid("定版文档含有空段"));
        }
        if !self.document.blocks.iter().any(|b| b.level > 0) {
            self.warn("未识别到章节，目录仅列书名。可用「# 标题」标记 TXT 章节。");
        }
        if self.document.blocks.iter().any(|b| b.text.contains('□')) {
            self.warn("原文已有 □ 占位符，已照录，未补字。");
        }
        Ok(ImportResult {
            copyright_ranges: self.copyright_ranges(),
            s2t_applied: self.s2t_applied,
            note_anchors: self.note_anchors,
            document: self.document,
            warnings: self.warnings,
        })
    }
}
