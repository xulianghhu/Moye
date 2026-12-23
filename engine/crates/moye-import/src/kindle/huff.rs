//! HUFF/CDIC is a prefix code over a dictionary of literal or coded phrases.
//! Resolve each phrase once, before feeding any records to the markup parser.

use super::{bytes, short, word, Header, Records, BROKEN};
use crate::{ImportError, Result};

const MAX_PHRASES: usize = 262_144;
const MAX_DEPTH: usize = 32;

struct Codes {
    prefixes: [usize; 256],
    levels: [(usize, usize); 32],
}

impl Codes {
    fn read(raw: &[u8]) -> Result<Self> {
        if !raw.starts_with(b"HUFF") || word(raw, 4)? != 24 {
            return Err(BROKEN);
        }
        let a = word(raw, 8)?;
        let b = word(raw, 12)?;
        let cache = bytes(raw, a, 256 * 4)?;
        let table = bytes(raw, b, 32 * 8)?;
        if a < 24 || b < 24 || (a < b + table.len() && b < a + cache.len()) {
            return Err(BROKEN);
        }
        let mut prefixes = [0; 256];
        for (i, slot) in prefixes.iter_mut().enumerate() {
            *slot = word(cache, 4 * i)?;
            let width = *slot & 0x7f;
            if !(1..=32).contains(&width) || (width <= 8 && *slot & 0x80 == 0) {
                return Err(BROKEN);
            }
        }
        let mut levels = [(0, 0); 32];
        for (i, pair) in levels.iter_mut().enumerate() {
            *pair = (word(table, 8 * i)?, word(table, 8 * i + 4)?);
        }
        Ok(Self { prefixes, levels })
    }

    // The high byte either determines the width, or gives the first possible
    // width in the second table. Codes count down as phrase numbers increase.
    fn symbol(&self, bits: u32) -> Result<(usize, usize)> {
        let slot = self.prefixes[(bits >> 24) as usize];
        let mut width = slot & 0x7f;
        let mut bias = slot >> 8;
        if slot & 0x80 == 0 {
            loop {
                let &(min, base) = self.levels.get(width - 1).ok_or(BROKEN)?;
                if (bits >> (32 - width)) as usize >= min {
                    bias = base;
                    break;
                }
                width += 1;
            }
        }
        let code = (bits >> (32 - width)) as usize;
        Ok((width, bias.checked_sub(code).ok_or(BROKEN)?))
    }

    fn validate(&self, count: usize) -> Result<()> {
        // Walk whole prefix intervals, not all 2^32 bit patterns. Every
        // dictionary index must be covered once, with no gaps or aliases.
        let mut end = 1u64 << 32;
        let mut previous = 0;
        for expected in 0..count {
            let (width, index) = self.symbol(end.checked_sub(1).ok_or(BROKEN)? as u32)?;
            if index != expected || width < previous {
                return Err(BROKEN);
            }
            let start = end.checked_sub(1u64 << (32 - width)).ok_or(BROKEN)?;
            if width < 8 {
                let slots = &self.prefixes[(start >> 24) as usize..(end >> 24) as usize];
                if slots.iter().any(|&slot| slot != slots[0]) {
                    return Err(BROKEN);
                }
            }
            end = start;
            previous = width;
        }
        if end != 0 {
            return Err(BROKEN);
        }
        Ok(())
    }

    fn unpack(&self, data: &[u8], mut write: impl FnMut(usize) -> Result<()>) -> Result<()> {
        let mut input = data.iter();
        let (mut bits, mut available) = (0u64, 0);
        while available > 0 || input.len() > 0 {
            while available < 32 {
                let Some(&byte) = input.next() else { break };
                bits |= u64::from(byte) << (56 - available);
                available += 8;
            }
            let (width, index) = self.symbol((bits >> 32) as u32)?;
            if available < width {
                if available >= 8 || bits != 0 {
                    return Err(BROKEN);
                }
                break;
            }
            write(index)?;
            bits <<= width;
            available -= width;
        }
        Ok(())
    }
}

struct Phrase {
    data: Box<[u8]>,
    packed: bool,
}

pub(super) struct Decoder {
    codes: Codes,
    phrases: Vec<Phrase>,
}

impl Decoder {
    pub(super) fn read(records: &mut Records, header: &Header) -> Result<Self> {
        let start = header.huff_start;
        let end = start.checked_add(header.huff_count).ok_or(BROKEN)?;
        if start <= header.count || header.huff_count < 2 || end >= records.offsets.len() {
            return Err(BROKEN);
        }
        let codes = Codes::read(&records.metadata(start)?)?;
        let mut phrases = Vec::new();
        let mut dimensions = None;
        for number in start + 1..end {
            let raw = records.metadata(number)?;
            if !raw.starts_with(b"CDIC") || word(&raw, 4)? != 16 {
                return Err(BROKEN);
            }
            let total = word(&raw, 8)?;
            let bits = word(&raw, 12)?;
            if total > MAX_PHRASES {
                return Err(ImportError::TooLarge);
            }
            if !(1..=16).contains(&bits) || total.div_ceil(1 << bits) != header.huff_count - 1 {
                return Err(BROKEN);
            }
            if let Some(expected) = dimensions {
                if expected != (total, bits) {
                    return Err(BROKEN);
                }
            } else {
                codes.validate(total)?;
                records.remaining = records
                    .remaining
                    .checked_sub(total * size_of::<Phrase>())
                    .ok_or(ImportError::TooLarge)?;
                phrases.reserve_exact(total);
                dimensions = Some((total, bits));
            }
            let data = &raw[16..];
            let count = (total - phrases.len()).min(1 << bits);
            let mut lower = count * 2;
            for i in 0..count {
                let at = short(data, 2 * i)?;
                let flags = short(data, at)?;
                let len = flags & 0x7fff;
                let packed = flags & 0x8000 == 0;
                if at < lower || len == 0 || (!packed && len > header.record_size) {
                    return Err(BROKEN);
                }
                phrases.push(Phrase {
                    data: bytes(data, at + 2, len)?.into(),
                    packed,
                });
                lower = at + 2 + len;
            }
        }
        for i in 0..phrases.len() {
            expand(
                &codes,
                &mut phrases,
                i,
                0,
                header.record_size,
                &mut records.remaining,
            )?;
        }
        Ok(Self { codes, phrases })
    }

    pub(super) fn append(&self, data: &[u8], text: &mut Vec<u8>, limit: usize) -> Result<()> {
        let start = text.len();
        self.codes
            .unpack(data, |i| copy(&self.phrases, i, text, limit))?;
        if text.len() == start {
            return Err(BROKEN);
        }
        Ok(())
    }
}

fn copy(phrases: &[Phrase], i: usize, output: &mut Vec<u8>, limit: usize) -> Result<()> {
    let phrase = phrases.get(i).ok_or(BROKEN)?;
    if output.len() + phrase.data.len() > limit {
        return Err(BROKEN);
    }
    output.extend_from_slice(&phrase.data);
    Ok(())
}

fn expand(
    codes: &Codes,
    phrases: &mut [Phrase],
    index: usize,
    depth: usize,
    limit: usize,
    remaining: &mut usize,
) -> Result<()> {
    let phrase = phrases.get_mut(index).ok_or(BROKEN)?;
    if !phrase.packed {
        return Ok(());
    }
    if depth >= MAX_DEPTH {
        return Err(ImportError::TooLarge);
    }
    // An empty packed slot is already on the expansion stack.
    let data = std::mem::take(&mut phrase.data);
    if data.is_empty() {
        return Err(BROKEN);
    }
    let mut output = Vec::new();
    codes.unpack(&data, |i| {
        expand(codes, phrases, i, depth + 1, limit, remaining)?;
        copy(phrases, i, &mut output, limit)
    })?;
    if output.is_empty() {
        return Err(BROKEN);
    }
    *remaining = remaining
        .checked_sub(output.len())
        .ok_or(ImportError::TooLarge)?;
    phrases[index] = Phrase {
        data: output.into_boxed_slice(),
        packed: false,
    };
    Ok(())
}
