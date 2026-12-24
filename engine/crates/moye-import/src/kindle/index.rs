//! KF8 stores the markup shells, their insertions and the table of contents
//! in separate INDX tables. Positions are byte offsets, before text decoding.

use super::{bytes, decode, short, word, Records, BROKEN, MAX_ENTRIES, MAX_PART};
use crate::{trim, ImportError, Result, MAX_TEXT};
use encoding_rs::{UTF_8, WINDOWS_1252};

fn number(input: &mut &[u8]) -> Result<usize> {
    let mut n = 0u32;
    for _ in 0..5 {
        let (&byte, rest) = input.split_first().ok_or(BROKEN)?;
        *input = rest;
        n = n.checked_mul(128).ok_or(BROKEN)? | u32::from(byte & 127);
        if byte & 128 != 0 {
            return Ok(n as usize);
        }
    }
    Err(BROKEN)
}

struct Entry {
    label: Option<usize>,
    fields: Vec<(u8, usize)>,
}

impl Entry {
    fn field(&self, tag: u8) -> Option<usize> {
        self.fields.iter().find(|f| f.0 == tag).map(|f| f.1)
    }

    fn value(&self, tag: u8) -> Result<usize> {
        self.field(tag).ok_or(BROKEN)
    }

    fn span(&self) -> Result<(usize, usize)> {
        let mut pair = self.fields.iter().filter(|f| f.0 == 6);
        Ok((pair.next().ok_or(BROKEN)?.1, pair.next().ok_or(BROKEN)?.1))
    }

    fn parse(data: &[u8], controls: usize, tags: &[u8]) -> Result<Self> {
        let (&length, data) = data.split_first().ok_or(BROKEN)?;
        let (name, data) = data.split_at_checked(length as usize).ok_or(BROKEN)?;
        let label = std::str::from_utf8(name).ok().and_then(|s| s.parse().ok());
        let (flags, mut data) = data.split_at_checked(controls).ok_or(BROKEN)?;
        let mut specs = Vec::new();
        let mut control = 0;
        // Multi-bit fields with all bits set have an explicit byte length.
        // Those lengths precede *all* the values, not just their own field.
        for tag in tags.chunks_exact(4) {
            let (id, width, mask) = (tag[0], tag[1], tag[2]);
            if tag[3] == 1 {
                control += 1;
                continue;
            }
            let bits = flags.get(control).ok_or(BROKEN)? & mask;
            if bits == 0 {
                continue;
            }
            let by_bytes = bits == mask && mask.count_ones() > 1;
            let count = if by_bytes {
                number(&mut data)?
            } else {
                usize::from(bits >> mask.trailing_zeros()) * usize::from(width)
            };
            specs.push((id, count, by_bytes));
        }
        if control != controls {
            return Err(BROKEN);
        }
        let mut fields = Vec::new();
        for (tag, count, by_bytes) in specs {
            let mut values = data;
            if by_bytes {
                (values, data) = data.split_at_checked(count).ok_or(BROKEN)?;
            }
            for n in 0..count {
                if by_bytes && values.is_empty() {
                    break;
                }
                let v = number(&mut values)?;
                if (n == 0 && matches!(tag, 1 | 3 | 4 | 6)) || (n == 1 && tag == 6) {
                    fields.push((tag, v));
                }
            }
            if !by_bytes {
                data = values;
            }
        }
        Ok(Self { label, fields })
    }
}

struct Index {
    entries: Vec<Entry>,
    strings: std::ops::Range<usize>,
    encoding: usize,
}

impl Index {
    fn read(records: &mut Records, start: usize) -> Result<Self> {
        let header = records.metadata(start)?;
        let count = word(&header, 24)?;
        let total = word(&header, 36)?;
        let strings = word(&header, 52)?;
        if !header.starts_with(b"INDX") || count == 0 {
            return Err(BROKEN);
        }
        if count > MAX_ENTRIES || total > MAX_ENTRIES || strings > MAX_ENTRIES {
            return Err(ImportError::TooLarge);
        }
        let tagx = header.get(word(&header, 4)?..).ok_or(BROKEN)?;
        let controls = word(tagx, 8)?;
        let tags = bytes(tagx, 0, word(tagx, 4)?)?.get(12..).ok_or(BROKEN)?;
        if !tagx.starts_with(b"TAGX")
            || !(1..=16).contains(&controls)
            || tags.len() % 4 != 0
            || tags.len() > 256
        {
            return Err(BROKEN);
        }
        let mut entries = Vec::new();
        for i in start + 1..=start + count {
            let data = records.metadata(i)?;
            let offsets = word(&data, 20)?;
            let rows = word(&data, 24)?;
            if !data.starts_with(b"INDX")
                || rows > total - entries.len()
                || bytes(&data, offsets, 4)? != b"IDXT"
            {
                return Err(BROKEN);
            }
            let starts = bytes(&data, offsets + 4, rows * 2)?;
            for j in 0..rows {
                let begin = short(starts, j * 2)?;
                let end = if j + 1 == rows {
                    offsets
                } else {
                    short(starts, j * 2 + 2)?
                };
                if begin < word(&data, 4)? || end > offsets {
                    return Err(BROKEN);
                }
                entries.push(Entry::parse(
                    data.get(begin..end).ok_or(BROKEN)?,
                    controls,
                    tags,
                )?);
            }
        }
        if entries.len() != total {
            return Err(BROKEN);
        }
        let first = start + count + 1;
        Ok(Self {
            entries,
            strings: first..first + strings,
            encoding: word(&header, 28)?,
        })
    }
}

pub(super) fn parts(
    records: &mut Records,
    skeleton: usize,
    fragments: Option<usize>,
    text: &[u8],
    mut read: impl FnMut(&[u8]) -> Result<()>,
) -> Result<()> {
    let shells = Index::read(records, skeleton)?.entries;
    let mut inserts = match fragments {
        Some(id) => Index::read(records, id)?.entries,
        None => Vec::new(),
    }
    .into_iter();
    let mut pos = 0;
    for (index, shell) in shells.into_iter().enumerate() {
        let (start, length) = shell.span()?;
        if start != pos {
            return Err(BROKEN);
        }
        if length > MAX_PART {
            return Err(ImportError::TooLarge);
        }
        let mut rest = bytes(text, pos, length)?;
        pos += length;
        let mut html = Vec::with_capacity(length);
        for _ in 0..shell.value(1)? {
            let insert = inserts.next().ok_or(BROKEN)?;
            if insert.value(3)? != index {
                return Err(BROKEN);
            }
            let (_, len) = insert.span()?;
            if len > MAX_PART - (pos - start) {
                return Err(ImportError::TooLarge);
            }
            // FRAG labels address the *assembled* book, including previous
            // insertions. Consume the original shell forwards only once.
            let skip = insert
                .label
                .ok_or(BROKEN)?
                .checked_sub(start + html.len())
                .ok_or(BROKEN)?;
            let (prefix, tail) = rest.split_at_checked(skip).ok_or(BROKEN)?;
            html.extend_from_slice(prefix);
            html.extend_from_slice(bytes(text, pos, len)?);
            rest = tail;
            pos += len;
        }
        html.extend_from_slice(rest);
        read(&html)?;
    }
    if inserts.next().is_some() || pos != text.len() {
        return Err(BROKEN);
    }
    Ok(())
}

pub(super) fn navigation(records: &mut Records, ncx: usize) -> Result<Vec<(String, u8)>> {
    let mut index = Index::read(records, ncx)?;
    // A hierarchical NCX may list all parents before any child. Match its
    // labels to the book in file-position order, retaining the stored levels.
    if index.entries.iter().all(|e| e.field(1).is_some()) {
        index.entries.sort_by_key(|e| e.field(1));
    }
    let codec = if index.encoding == 1252 {
        WINDOWS_1252
    } else {
        UTF_8
    };
    let strings = index
        .strings
        .map(|n| records.metadata(n))
        .collect::<Result<Vec<_>>>()?;
    let mut titles = Vec::new();
    let mut remaining = MAX_TEXT;
    for entry in index.entries {
        let key = entry.value(3)?;
        let mut data = strings
            .get(key >> 16)
            .and_then(|s| s.get(key & 0xffff..))
            .ok_or(BROKEN)?;
        let len = number(&mut data)?;
        let title = decode(codec, bytes(data, 0, len)?)?;
        let title = trim(&title);
        remaining = remaining
            .checked_sub(title.len())
            .ok_or(ImportError::TooLarge)?;
        let depth = entry.field(4).unwrap_or(0);
        if depth >= 96 || title.is_empty() {
            return Err(BROKEN);
        }
        titles.push((title.into(), (depth + 1) as u8));
    }
    Ok(titles)
}
