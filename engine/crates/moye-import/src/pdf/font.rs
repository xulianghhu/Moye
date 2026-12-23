use super::content::{operations, Budget};
use super::{ImportError, Result, BROKEN};
use crate::{MAX_BLOCKS, MIB};
use encoding_rs::{Encoding, BIG5, GB18030, UTF_16BE, UTF_8};
use lopdf::{Dictionary, Document, Object, ObjectId};
use pdf_base14_metrics::Base14Font;
use std::collections::HashMap;

const UNMAPPED: ImportError =
    ImportError::Invalid("PDF 字形缺少可靠的文字映射，请使用带 Unicode 文字层的 PDF。");

// PDF simple-font widths are indexed by the original character code, not
// the Unicode text (which may contain ligatures or an ActualText override).
pub(super) enum Widths<'a> {
    Table(u8, &'a [Object]),
    Standard(Base14Font),
    Unknown,
}

impl<'a> Widths<'a> {
    pub fn read(pdf: &'a Document, font: &'a Dictionary) -> Result<Self> {
        if font.get(b"Subtype")?.as_name()? == b"Type0" {
            return Ok(Self::Unknown);
        }
        if let Some(widths) = super::optional(pdf, font, b"Widths")? {
            let first = font.get_deref(b"FirstChar", pdf)?.as_i64()?;
            return Ok(Self::Table(
                u8::try_from(first).map_err(|_| BROKEN)?,
                widths.as_array()?,
            ));
        }
        if let Some(name) = super::optional(pdf, font, b"BaseFont")? {
            let name = name.as_name()?;
            if let Some(face) = Base14Font::ALL
                .into_iter()
                .find(|face| face.pdf_base_name().as_bytes() == name)
            {
                return Ok(Self::Standard(face));
            }
        }
        Ok(Self::Unknown)
    }

    fn width(&self, byte: u8) -> Option<f32> {
        match self {
            Self::Table(first, values) => values
                .get(usize::from(byte.checked_sub(*first)?))?
                .as_float()
                .ok(),
            Self::Standard(face) => face.winansi_width(byte),
            Self::Unknown => None,
        }
    }

    pub fn space(&self) -> f32 {
        self.width(b' ').filter(|w| *w > 0.).unwrap_or(300.) / 1000.
    }

    pub fn advance(
        &self,
        bytes: &[u8],
        size: f32,
        char_space: f32,
        word_space: f32,
    ) -> Option<f32> {
        bytes.iter().try_fold(0., |sum, &code| {
            let advance = self.width(code)? * size / 1000. + char_space;
            Some(sum + advance + if code == b' ' { word_space } else { 0. })
        })
    }
}

#[derive(Default)]
pub(super) struct Fonts {
    maps: HashMap<ObjectId, CMap>,
    entries: usize,
}

impl Fonts {
    pub fn decode(
        &mut self,
        pdf: &Document,
        font: &Dictionary,
        budget: &mut Budget,
        bytes: &[u8],
        out: &mut String,
        limit: usize,
    ) -> Result<()> {
        if font.has(b"ToUnicode") {
            let id = font.get(b"ToUnicode")?.as_reference()?;
            if let std::collections::hash_map::Entry::Vacant(slot) = self.maps.entry(id) {
                let stream = pdf.get_object(id)?.as_stream()?;
                let data = budget.stream(stream, 4 * MIB)?;
                slot.insert(CMap::read(data, &mut self.entries)?);
            }
            return self.maps[&id].decode(bytes, out, limit);
        }
        let encoding = if font.has(b"Encoding") {
            font.get_deref(b"Encoding", pdf)?
                .as_name()
                .map_err(|_| UNMAPPED)?
        } else {
            b""
        };
        let codec = match encoding
            .strip_suffix(b"-H")
            .or_else(|| encoding.strip_suffix(b"-V"))
        {
            Some(
                b"UniGB-UTF16" | b"UniGB-UCS2" | b"UniCNS-UTF16" | b"UniCNS-UCS2" | b"UniJIS-UTF16"
                | b"UniJIS-UCS2" | b"UniKS-UTF16" | b"UniKS-UCS2",
            ) => UTF_16BE,
            Some(b"UniGB-UTF8" | b"UniCNS-UTF8" | b"UniJIS-UTF8" | b"UniKS-UTF8") => UTF_8,
            Some(b"GB-EUC" | b"GBpc-EUC" | b"GBK-EUC" | b"GBK2K") => GB18030,
            Some(b"B5pc" | b"ETen-B5" | b"ETenms-B5") => BIG5,
            Some(_) => return Err(UNMAPPED),
            None => {
                if font.get(b"Subtype").and_then(Object::as_name)? == b"Type0" {
                    return Err(UNMAPPED);
                }
                let text = font
                    .get_font_encoding(pdf)?
                    .bytes_to_string(bytes)
                    .map_err(|_| UNMAPPED)?;
                if text.chars().count() != bytes.len() {
                    return Err(UNMAPPED);
                }
                out.push_str(&text);
                return Ok(());
            }
        };
        out.push_str(&decode(codec, bytes)?);
        Ok(())
    }
}

fn decode<'a>(codec: &'static Encoding, bytes: &'a [u8]) -> Result<std::borrow::Cow<'a, str>> {
    codec
        .decode_without_bom_handling_and_without_replacement(bytes)
        .ok_or(UNMAPPED)
}

// Only forward mappings are needed. Bound expansion before iterating a
// bfrange: a tiny CMap can declare billions of source codes.
struct CMap(HashMap<(u8, u32), String>);

fn code(value: &Object) -> Result<(u8, u32)> {
    let bytes = value.as_str()?;
    if !(1..=4).contains(&bytes.len()) {
        return Err(UNMAPPED);
    }
    Ok((
        bytes.len() as u8,
        bytes.iter().fold(0, |v, &b| v << 8 | u32::from(b)),
    ))
}

impl CMap {
    fn read(data: Vec<u8>, entries: &mut usize) -> Result<Self> {
        let mut map = HashMap::new();
        for op in operations(data)? {
            let width = match op.operator.as_str() {
                "endbfchar" => 2,
                "endbfrange" => 3,
                _ => continue,
            };
            if op.operands.len() % width != 0 {
                return Err(BROKEN);
            }
            for fields in op.operands.chunks_exact(width) {
                let (len, first) = code(&fields[0])?;
                let (other, last) = code(&fields[width - 2])?;
                if len != other || last < first {
                    return Err(BROKEN);
                }
                let span = usize::try_from(last - first).map_err(|_| ImportError::TooLarge)?;
                if span >= MAX_BLOCKS - *entries {
                    return Err(ImportError::TooLarge);
                }
                *entries += span + 1;
                let values = &fields[width - 1];
                let mut sequence = match values {
                    Object::String(s, _) if (2..=256).contains(&s.len()) => s.clone(),
                    Object::Array(list) if list.len() == span + 1 => Vec::new(),
                    _ => return Err(UNMAPPED),
                };
                for (i, src) in (first..=last).enumerate() {
                    let bytes = if let Object::Array(list) = values {
                        list[i].as_str()?
                    } else {
                        if i != 0 {
                            let unit = sequence.last_chunk_mut::<2>().ok_or(UNMAPPED)?;
                            *unit = u16::from_be_bytes(*unit)
                                .checked_add(1)
                                .ok_or(UNMAPPED)?
                                .to_be_bytes();
                        }
                        &sequence
                    };
                    if bytes.is_empty() || bytes.len() > 256 {
                        return Err(UNMAPPED);
                    }
                    let text = decode(UTF_16BE, bytes)?;
                    let entry = map.entry((len, src)).or_insert_with(|| text.to_string());
                    if *entry != text {
                        // Only refuse ambiguous codes when they are used
                        // without a marked-content replacement.
                        entry.clear();
                    }
                }
            }
        }
        if map.is_empty() {
            return Err(UNMAPPED);
        }
        Ok(Self(map))
    }

    fn decode(&self, bytes: &[u8], out: &mut String, limit: usize) -> Result<()> {
        let (mut len, mut value) = (0, 0);
        for &byte in bytes {
            len += 1;
            value = value << 8 | u32::from(byte);
            if let Some(s) = self.0.get(&(len, value)) {
                if s.is_empty() {
                    return Err(UNMAPPED);
                }
                if out.len() + s.len() > limit {
                    return Err(ImportError::TooLarge);
                }
                out.push_str(s);
                (len, value) = (0, 0);
            } else if len == 4 {
                return Err(UNMAPPED);
            }
        }
        if len == 0 {
            Ok(())
        } else {
            Err(UNMAPPED)
        }
    }
}
