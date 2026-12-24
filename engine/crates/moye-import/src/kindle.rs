//! Palm database records are sought by number. In particular a cover image,
//! an embedded source archive and a hybrid's old text never need to be loaded.

mod huff;
mod index;
mod markup;

use crate::{trim, Book, ImportError, Result, MAX_BINARY, MIB};
use encoding_rs::{Encoding, UTF_8, WINDOWS_1252};
use std::borrow::Cow;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};

const BROKEN: ImportError = ImportError::Invalid("Kindle 文件损坏或结构不完整，无法读取。");
const PROTECTED: ImportError =
    ImportError::Invalid("Kindle 电子书已加密、受 DRM 保护或限制复制，无法提取文字。");
const UNSUPPORTED: ImportError =
    ImportError::Invalid("不支持此 Kindle 变体。请使用无 DRM 的 MOBI7 或 KF8 文字书。");
const MAX_ENTRIES: usize = 50_000;
const MAX_PART: usize = 48 * MIB;
const NOT_SET: usize = u32::MAX as usize;

fn bytes(data: &[u8], at: usize, len: usize) -> Result<&[u8]> {
    data.get(at..).and_then(|b| b.get(..len)).ok_or(BROKEN)
}

fn short(data: &[u8], at: usize) -> Result<usize> {
    let n = data.get(at..).and_then(|b| b.first_chunk()).ok_or(BROKEN)?;
    Ok(u16::from_be_bytes(*n) as usize)
}

fn word(data: &[u8], at: usize) -> Result<usize> {
    let n = data.get(at..).and_then(|b| b.first_chunk()).ok_or(BROKEN)?;
    Ok(u32::from_be_bytes(*n) as usize)
}

fn pointer(value: usize) -> Option<usize> {
    (!matches!(value, 0 | NOT_SET)).then_some(value)
}

fn decode<'a>(codec: &'static Encoding, data: &'a [u8]) -> Result<Cow<'a, str>> {
    codec
        .decode_without_bom_handling_and_without_replacement(data)
        .ok_or(ImportError::Invalid(
            "Kindle 正文编码无效，无法可靠提取文字。",
        ))
}

struct Records {
    file: File,
    offsets: Vec<usize>,
    remaining: usize,
}

impl Records {
    fn open(mut file: File) -> Result<Self> {
        let size = file.metadata()?.len();
        if size > MAX_BINARY as u64 {
            return Err(ImportError::TooLarge);
        }
        let mut header = [0; 78];
        if size < 78 {
            return Err(BROKEN);
        }
        file.read_exact(&mut header)?;
        if &header[60..68] != b"BOOKMOBI" || word(&header, 72)? != 0 {
            return Err(UNSUPPORTED);
        }
        let count = short(&header, 76)?;
        if count > MAX_ENTRIES {
            return Err(ImportError::TooLarge);
        }
        if count < 2 || 78 + count * 8 > size as usize {
            return Err(BROKEN);
        }
        let mut table = vec![0; count * 8];
        file.read_exact(&mut table)?;
        let mut offsets = Vec::with_capacity(count + 1);
        let mut lower = 78 + table.len();
        for entry in table.chunks_exact(8) {
            let offset = word(entry, 0)?;
            if offset < lower || offset >= size as usize {
                return Err(BROKEN);
            }
            offsets.push(offset);
            lower = offset + 1;
        }
        offsets.push(size as usize);
        Ok(Self {
            file,
            offsets,
            remaining: 128 * MIB,
        })
    }

    fn record(&mut self, number: usize, limit: usize) -> Result<Vec<u8>> {
        let &[start, end] = self
            .offsets
            .get(number..)
            .and_then(|s| s.first_chunk())
            .ok_or(BROKEN)?;
        if end - start > limit {
            return Err(ImportError::TooLarge);
        }
        self.file.seek(SeekFrom::Start(start as u64))?;
        let mut data = vec![0; end - start];
        self.file.read_exact(&mut data)?;
        Ok(data)
    }

    fn metadata(&mut self, number: usize) -> Result<Vec<u8>> {
        let data = self.record(number, self.remaining.min(4 * MIB))?;
        self.remaining -= data.len();
        Ok(data)
    }

    fn select(&mut self) -> Result<Header> {
        let first = Header::parse(&self.metadata(0)?)?;
        let mut boundary = None;
        let mut resources = None;
        for i in first.count + 1..self.offsets.len() - 1 {
            if self.offsets[i + 1] - self.offsets[i] != 8 || self.record(i, 8)? != b"BOUNDARY" {
                continue;
            }
            if boundary.is_none() {
                boundary = Some(i + 1);
            } else if resources.is_none() && self.resource_tail(i)? {
                resources = Some(i);
            } else {
                return Err(BROKEN);
            }
        }
        if boundary != first.boundary {
            return Err(BROKEN);
        }
        let Some(start) = boundary else {
            return Ok(first);
        };
        // All record pointers in the second MOBI header are relative to it.
        // Check protection in *both* headers before expanding any text.
        let newer = Header::parse(&self.metadata(start)?)?;
        if first.kf8 || !newer.kf8 || newer.boundary.is_some() {
            return Err(BROKEN);
        }
        if let Some(end) = resources {
            self.offsets.truncate(end + 1);
        }
        self.offsets.drain(..start);
        Ok(newer)
    }

    // Some KindleGen hybrids append a CONT resource container after KF8.
    // It is not another rendition and cannot supply any text or index records.
    fn resource_tail(&mut self, marker: usize) -> Result<bool> {
        let count = self.offsets.len() - 1;
        if marker + 3 >= count
            || self.offsets[count - 1] - self.offsets[count - 2] != 12
            || self.record(count - 2, 12)? != b"CONTBOUNDARY"
            || self.record(count - 1, 4)? != b"\xe9\x8e\r\n"
        {
            return Ok(false);
        }
        let head = self.metadata(marker + 1)?;
        Ok(head.starts_with(b"CONT")
            && word(&head, 4)? == head.len()
            && head.get(48..52) == Some(b"EXTH"))
    }

    fn text(&mut self, header: &Header) -> Result<Vec<u8>> {
        if header.count >= self.offsets.len() - 1 {
            return Err(BROKEN);
        }
        self.remaining = self
            .remaining
            .checked_sub(header.length)
            .ok_or(ImportError::TooLarge)?;
        let huff = match header.compression {
            1 | 2 => None,
            17480 => Some(huff::Decoder::read(self, header)?),
            _ => return Err(UNSUPPORTED),
        };
        let mut text = Vec::with_capacity(header.length.min(MIB));
        for i in 1..=header.count {
            let record = self.record(i, MIB)?;
            let data = payload(&record, header.extra)?;
            let start = text.len();
            let limit = header.length.min(start + header.record_size);
            if let Some(decoder) = &huff {
                decoder.append(data, &mut text, limit)?;
            } else if header.compression == 2 {
                palmdoc(data, &mut text, limit)?;
            } else {
                text.extend_from_slice(data);
            }
            if text.len() > limit {
                return Err(BROKEN);
            }
        }
        if text.len() != header.length {
            return Err(BROKEN);
        }
        if text.starts_with(b"%MOP") || text.starts_with(b"%PDF-") {
            return Err(UNSUPPORTED);
        }
        if let Some(i) = header.fdst {
            let fdst = self.metadata(i)?;
            if !fdst.starts_with(b"FDST")
                || word(&fdst, 4)? != 12
                || word(&fdst, 8)? != header.flows
                || header.flows > MAX_ENTRIES
            {
                return Err(BROKEN);
            }
            let mut end = 0;
            for pair in bytes(&fdst, 12, header.flows * 8)?.chunks_exact(8) {
                let next = word(pair, 4)?;
                if word(pair, 0)? != end || next < end || next > text.len() {
                    return Err(BROKEN);
                }
                end = next;
            }
            // Only flow zero is the publication. Later flows are e.g. CSS.
            text.truncate(word(&fdst, 16)?);
        }
        Ok(text)
    }
}

struct Header {
    kf8: bool,
    codec: &'static Encoding,
    compression: usize,
    huff_start: usize,
    huff_count: usize,
    count: usize,
    record_size: usize,
    length: usize,
    extra: usize,
    title: String,
    authors: Vec<String>,
    boundary: Option<usize>,
    fdst: Option<usize>,
    flows: usize,
    skeleton: Option<usize>,
    fragments: Option<usize>,
    ncx: Option<usize>,
}

impl Header {
    fn parse(data: &[u8]) -> Result<Self> {
        if short(data, 12)? != 0 {
            return Err(PROTECTED);
        }
        if bytes(data, 16, 4)? != b"MOBI" {
            return Err(UNSUPPORTED);
        }
        let len = word(data, 20)?;
        let version = word(data, 36)?;
        if len < 208 || (version >= 6 && len < 228) || len > data.len() - 16 {
            return Err(BROKEN);
        }
        let head = &data[..16 + len];
        for field in [168, 172, 176, 180] {
            if pointer(word(head, field)?).is_some() {
                return Err(PROTECTED);
            }
        }
        if word(head, 24)? != 2
            || !(4..=8).contains(&version)
            || (version < 8 && pointer(word(head, 40)?).is_some())
        {
            return Err(UNSUPPORTED);
        }
        let codec = match word(head, 28)? {
            65001 => UTF_8,
            1252 => WINDOWS_1252,
            _ => return Err(UNSUPPORTED),
        };
        let count = short(head, 8)?;
        let length = word(head, 4)?;
        let record_size = short(head, 10)?;
        if count == 0 || length == 0 || record_size == 0 {
            return Err(BROKEN);
        }
        if length > 128 * MIB {
            return Err(ImportError::TooLarge);
        }
        let kf8 = version == 8;
        let reference = |at| {
            if head.len() < at + 4 {
                return Ok(None);
            }
            match pointer(word(head, at)?) {
                Some(p) if p <= count || p >= MAX_ENTRIES => Err(BROKEN),
                p => Ok(p),
            }
        };
        let flows = word(head, 196)?;
        let mut header = Header {
            kf8,
            codec,
            compression: short(head, 0)?,
            huff_start: word(head, 112)?,
            huff_count: word(head, 116)?,
            count,
            record_size,
            length,
            extra: if head.len() >= 244 {
                short(head, 242)?
            } else {
                0
            },
            title: String::new(),
            authors: Vec::new(),
            boundary: None,
            flows,
            fdst: if kf8 && flows > 1 {
                Some(reference(192)?.ok_or(BROKEN)?)
            } else {
                None
            },
            skeleton: if kf8 { reference(252)? } else { None },
            fragments: if kf8 { reference(248)? } else { None },
            ncx: reference(244)?,
        };
        if word(head, 128)? & 0x40 != 0 {
            header.exth(&data[head.len()..])?;
        }
        if header.title.is_empty() && word(head, 88)? != 0 {
            let name = bytes(data, word(head, 84)?, word(head, 88)?)?;
            header.title = trim(&decode(codec, name)?).to_owned();
        }
        Ok(header)
    }

    fn exth(&mut self, data: &[u8]) -> Result<()> {
        let count = word(data, 8)?;
        if !data.starts_with(b"EXTH") || count > MAX_ENTRIES {
            return Err(BROKEN);
        }
        let mut rest = bytes(data, 0, word(data, 4)?)?.get(12..).ok_or(BROKEN)?;
        for _ in 0..count {
            let kind = word(rest, 0)?;
            let size = word(rest, 4)?;
            let value = bytes(rest, 0, size)?.get(8..).ok_or(BROKEN)?;
            rest = &rest[size..];
            match kind {
                1..=3 => return Err(PROTECTED),
                401 | 402 if !matches!(word(value, 0)?, 100 | NOT_SET) => return Err(PROTECTED),
                121 => {
                    if self.boundary.is_some() || value.len() != 4 {
                        return Err(BROKEN);
                    }
                    self.boundary = pointer(word(value, 0)?);
                }
                99 | 100 | 503 => {
                    let text = decode(self.codec, value)?;
                    let name = trim(&text);
                    if !name.is_empty() {
                        if kind == 100 {
                            self.authors.push(name.into());
                        } else if kind == 503 || self.title.is_empty() {
                            self.title = name.into();
                        }
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }
}

// Text records end with reverse variable-length entries, then (bit zero)
// an optional overlap for a multibyte character split across two records.
fn payload(mut data: &[u8], flags: usize) -> Result<&[u8]> {
    for _ in 0..(flags >> 1).count_ones() {
        let mut len = 0;
        let mut ended = false;
        for (n, b) in data.iter().rev().take(4).enumerate() {
            len |= usize::from(b & 0x7f) << (7 * n);
            if b & 0x80 != 0 {
                ended = len > n;
                break;
            }
        }
        if !ended || len > data.len() {
            return Err(BROKEN);
        }
        data = &data[..data.len() - len];
    }
    if flags & 1 != 0 {
        let len = usize::from(data.last().ok_or(BROKEN)? & 3) + 1;
        data = &data[..data.len().checked_sub(len).ok_or(BROKEN)?];
    }
    Ok(data)
}

fn palmdoc(mut data: &[u8], text: &mut Vec<u8>, limit: usize) -> Result<()> {
    let start = text.len();
    while let Some((&code, rest)) = data.split_first() {
        data = rest;
        match code {
            1..=8 => {
                let (literal, rest) = data.split_at_checked(code as usize).ok_or(BROKEN)?;
                text.extend_from_slice(literal);
                data = rest;
            }
            0 | 9..=127 => text.push(code),
            128..=191 => {
                let (&low, rest) = data.split_first().ok_or(BROKEN)?;
                data = rest;
                let distance = (u16::from_be_bytes([code, low]) & 0x3fff) as usize >> 3;
                if distance == 0 || distance > text.len() - start {
                    return Err(BROKEN);
                }
                for _ in 0..3 + (low & 7) {
                    text.push(text[text.len() - distance]);
                }
            }
            _ => text.extend_from_slice(&[b' ', code ^ 0x80]),
        }
        if text.len() > limit {
            return Err(BROKEN);
        }
    }
    Ok(())
}

pub(super) fn read(book: &mut Book, file: File) -> Result<()> {
    let mut records = Records::open(file)?;
    let header = records.select()?;
    if !header.title.is_empty() {
        book.document.title.clone_from(&header.title);
    }
    book.document.author = header.authors.join("、");
    let text = records.text(&header)?;
    let mut chapters = markup::Chapters::default();
    let mut read = |data: &[u8]| {
        if data.len() > MAX_PART {
            return Err(ImportError::TooLarge);
        }
        let html = decode(header.codec, data)?;
        chapters.append(book, &html)
    };
    match (header.skeleton, header.fragments) {
        (None, None) => read(&text)?,
        (Some(skel), fragments) => index::parts(&mut records, skel, fragments, &text, read)?,
        _ => return Err(BROKEN),
    }
    drop(text);
    let outline = match header.ncx {
        Some(ncx) => index::navigation(&mut records, ncx)?,
        None => Vec::new(),
    };
    chapters.finish(book, outline);
    Ok(())
}
