use super::font::{Fonts, Widths};
use super::{lines, optional, text_string, ImportError, Result, BROKEN, RESTRICTED};
use crate::{MAX_BLOCKS, MAX_TEXT, MIB};
use flate2::read::ZlibDecoder;
use lopdf::content::{Content, Operation};
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use std::borrow::Cow;
use std::io::Read;

const MAX_PAGE: usize = 8 * MIB;
const MAX_DEPTH: usize = 32;

pub(super) struct Budget(usize);

impl Budget {
    pub(super) fn stream(&mut self, stream: &Stream, limit: usize) -> Result<Vec<u8>> {
        let filters = if stream.dict.has(b"Filter") {
            stream.filters()?
        } else {
            Vec::new()
        };
        if filters.len() > 8 {
            return Err(ImportError::TooLarge);
        }
        let limit = limit.min(self.0);
        let mut bytes = Cow::Borrowed(stream.content.as_slice());
        for filter in filters {
            let mut out = Vec::new();
            match filter {
                b"FlateDecode" | b"Fl" => {
                    ZlibDecoder::new(bytes.as_ref())
                        .take(limit as u64 + 1)
                        .read_to_end(&mut out)
                        .map_err(|_| BROKEN)?;
                }
                b"ASCII85Decode" | b"A85" if bytes.len() <= MAX_PAGE => {
                    let data = Stream::new(
                        dictionary! { "Filter" => "ASCII85Decode" },
                        bytes.into_owned(),
                    );
                    out = data.decompressed_content()?;
                }
                b"Crypt" => return Err(RESTRICTED),
                _ => return Err(ImportError::Invalid("不支持此 PDF 文字流的压缩方式")),
            }
            if out.len() > limit {
                return Err(ImportError::TooLarge);
            }
            bytes = Cow::Owned(out);
        }
        if bytes.len() > limit {
            return Err(ImportError::TooLarge);
        }
        self.0 -= bytes.len();
        Ok(bytes.into_owned())
    }
}

pub(super) fn operations(mut data: Vec<u8>) -> Result<Vec<Operation>> {
    // Content::decode accepts a valid prefix. A final operand-free operator
    // makes a truncated string, array or command an error, not a partial book.
    data.extend_from_slice(b"\nMoyeEndStream\n");
    let mut ops = Content::decode(&data)?.operations;
    if !ops
        .pop()
        .is_some_and(|op| op.operator == "MoyeEndStream" && op.operands.is_empty())
    {
        return Err(BROKEN);
    }
    Ok(ops)
}

#[derive(Clone, Copy)]
struct Matrix([f32; 6]);

impl Default for Matrix {
    fn default() -> Self {
        Self([1., 0., 0., 1., 0., 0.])
    }
}

impl Matrix {
    fn read(args: &[Object]) -> Result<Self> {
        let [a, b, c, d, e, f] = args else {
            return Err(BROKEN);
        };
        Ok(Self([
            a.as_float()?,
            b.as_float()?,
            c.as_float()?,
            d.as_float()?,
            e.as_float()?,
            f.as_float()?,
        ]))
    }

    fn transform(self, other: Self) -> Self {
        let [a, b, c, d, x, y] = self.0;
        let [e, f, g, h, u, v] = other.0;
        Self([
            a * e + c * f,
            b * e + d * f,
            a * g + c * h,
            b * g + d * h,
            x + a * u + c * v,
            y + b * u + d * v,
        ])
    }
}

#[derive(Clone, Copy, Default)]
struct State<'a> {
    transform: Matrix,
    line: Matrix,
    font: Option<&'a Dictionary>,
    size: f32,
    leading: f32,
    offset: f32,
    char_space: f32,
    word_space: f32,
    scale: Option<f32>,
}

impl State<'_> {
    fn set_line(&mut self, line: Matrix) {
        self.line = line;
        self.offset = 0.;
    }

    fn move_line(&mut self, dx: f32, dy: f32) {
        self.set_line(self.line.transform(Matrix([1., 0., 0., 1., dx, dy])));
    }
}

pub(super) struct Run {
    pub x: f32,
    pub y: f32,
    pub size: f32,
    pub vertical: bool,
    pub text: String,
    pub end_x: Option<f32>,
    pub space: f32,
}

// ActualText replaces a whole marked sequence, which may span multiple
// text objects, nested marks and Form XObjects. Emit it at the first glyph.
#[derive(Default)]
struct PageText {
    runs: Vec<Run>,
    marks: usize,
    replacement: Option<(usize, String)>,
}

impl PageText {
    fn begin(
        &mut self,
        pdf: &Document,
        resources: Option<&Dictionary>,
        properties: Option<&Object>,
        budget: &mut Budget,
    ) -> Result<()> {
        if self.marks >= 256 {
            return Err(ImportError::TooLarge);
        }
        self.marks += 1;
        if self.replacement.is_some() {
            return Ok(());
        }
        let dict = match properties {
            None => return Ok(()),
            Some(Object::Name(name)) => resources
                .ok_or(BROKEN)?
                .get_deref(b"Properties", pdf)?
                .as_dict()?
                .get_deref(name, pdf)?
                .as_dict()?,
            Some(value) => value.as_dict()?,
        };
        if let Some(value) = optional(pdf, dict, b"ActualText")? {
            // A named property can expand repeatedly even in empty spans.
            let len = value.as_str()?.len();
            if len > MAX_PAGE {
                return Err(ImportError::TooLarge);
            }
            budget.0 = budget.0.checked_sub(len).ok_or(ImportError::TooLarge)?;
            self.replacement = Some((self.marks, text_string(value)?));
        }
        Ok(())
    }

    fn end(&mut self, initial: usize) -> Result<()> {
        if self.marks <= initial {
            return Err(BROKEN);
        }
        if self.replacement.as_ref().is_some_and(|r| r.0 == self.marks) {
            self.replacement = None;
        }
        self.marks -= 1;
        Ok(())
    }
}

pub(super) struct Reader<'a> {
    pub pdf: &'a Document,
    budget: Budget,
    fonts: Fonts,
    remaining: usize,
    pub mapped_radicals: bool,
}

impl<'a> Reader<'a> {
    pub fn new(pdf: &'a Document) -> Self {
        Self {
            pdf,
            budget: Budget(128 * MIB),
            fonts: Fonts::default(),
            remaining: MAX_TEXT,
            mapped_radicals: false,
        }
    }

    fn resources(&self, mut page: &'a Dictionary) -> Result<Option<&'a Dictionary>> {
        for _ in 0..MAX_DEPTH {
            if page.has(b"Resources") {
                return Ok(Some(page.get_deref(b"Resources", self.pdf)?.as_dict()?));
            }
            if !page.has(b"Parent") {
                return Ok(None);
            }
            page = page.get_deref(b"Parent", self.pdf)?.as_dict()?;
        }
        Err(ImportError::TooLarge)
    }

    pub fn runs(&mut self, page: ObjectId) -> Result<Vec<Run>> {
        let page = self.pdf.get_dictionary(page)?;
        if !page.has(b"Contents") {
            return Ok(Vec::new());
        }
        let streams = match page.get_deref(b"Contents", self.pdf)? {
            Object::Null => return Ok(Vec::new()),
            Object::Array(list) => list.as_slice(),
            obj => std::slice::from_ref(obj),
        };
        let mut data = Vec::new();
        for obj in streams {
            let stream = self.pdf.dereference(obj)?.1.as_stream()?;
            let limit = MAX_PAGE
                .checked_sub(data.len())
                .ok_or(ImportError::TooLarge)?;
            data.extend(self.budget.stream(stream, limit)?);
            data.push(b'\n');
        }
        let mut text = PageText::default();
        self.scan(data, self.resources(page)?, State::default(), &mut text, 0)?;
        Ok(text.runs)
    }

    fn scan(
        &mut self,
        data: Vec<u8>,
        resources: Option<&'a Dictionary>,
        mut state: State<'a>,
        text: &mut PageText,
        depth: usize,
    ) -> Result<()> {
        if depth >= MAX_DEPTH {
            return Err(ImportError::TooLarge);
        }
        let mut stack = Vec::new();
        let mut in_text = false;
        let initial = text.marks;
        for op in operations(data)? {
            let args = &op.operands[..];
            let operator = op.operator.as_str();
            match (operator, args) {
                ("q", []) => {
                    if stack.len() >= 256 {
                        return Err(ImportError::TooLarge);
                    }
                    stack.push(state);
                }
                ("Q", []) => state = stack.pop().ok_or(BROKEN)?,
                ("cm", _) => state.transform = state.transform.transform(Matrix::read(args)?),
                ("BMC", [Object::Name(_)]) => {
                    text.begin(self.pdf, resources, None, &mut self.budget)?
                }
                ("BDC", [Object::Name(_), props]) => {
                    text.begin(self.pdf, resources, Some(props), &mut self.budget)?;
                }
                ("EMC", []) => text.end(initial)?,
                ("BT", []) => {
                    state.set_line(Matrix::default());
                    in_text = true;
                }
                ("ET", []) => in_text = false,
                ("Tf", [Object::Name(name), size]) => {
                    state.size = size.as_float()?;
                    state.font = Some(
                        resources
                            .ok_or(BROKEN)?
                            .get_deref(b"Font", self.pdf)?
                            .as_dict()?
                            .get_deref(name, self.pdf)?
                            .as_dict()?,
                    );
                }
                ("Tm", _) => state.set_line(Matrix::read(args)?),
                ("Tc", [value]) => state.char_space = value.as_float()?,
                ("Tw", [value]) => state.word_space = value.as_float()?,
                ("Tz", [value]) => state.scale = Some(value.as_float()? / 100.),
                ("TL", [leading]) => state.leading = leading.as_float()?,
                ("Td" | "TD", [x, y]) => {
                    if operator == "TD" {
                        state.leading = -y.as_float()?;
                    }
                    state.move_line(x.as_float()?, y.as_float()?);
                }
                ("T*", []) => state.move_line(0., -state.leading),
                ("TJ", [Object::Array(parts)]) if in_text => self.show(parts, &mut state, text)?,
                ("Tj" | "'", [Object::String(_, _)]) | ("\"", [_, _, Object::String(_, _)])
                    if in_text =>
                {
                    if operator == "\"" {
                        state.word_space = args[0].as_float()?;
                        state.char_space = args[1].as_float()?;
                    }
                    if operator != "Tj" {
                        state.move_line(0., -state.leading);
                    }
                    self.show(&args[args.len() - 1..], &mut state, text)?;
                }
                ("Do", [Object::Name(name)]) => {
                    let form = resources
                        .ok_or(BROKEN)?
                        .get_deref(b"XObject", self.pdf)?
                        .as_dict()?
                        .get_deref(name, self.pdf)?
                        .as_stream()?;
                    if form.dict.get(b"Subtype")?.as_name()? == b"Form" {
                        let mut nested = state;
                        if form.dict.has(b"Matrix") {
                            let matrix = form.dict.get_deref(b"Matrix", self.pdf)?.as_array()?;
                            nested.transform = state.transform.transform(Matrix::read(matrix)?);
                        }
                        let local = self.resources(&form.dict)?.or(resources);
                        let bytes = self.budget.stream(form, MAX_PAGE)?;
                        self.scan(bytes, local, nested, text, depth + 1)?;
                    }
                }
                (
                    "Tj" | "TJ" | "'" | "\"" | "Tf" | "Td" | "TD" | "Do" | "Tc" | "Tw" | "Tz"
                    | "BMC" | "BDC" | "EMC",
                    _,
                ) => return Err(BROKEN),
                _ => {}
            }
        }
        if in_text || text.marks != initial {
            return Err(BROKEN);
        }
        Ok(())
    }

    fn show(&mut self, parts: &[Object], state: &mut State<'a>, page: &mut PageText) -> Result<()> {
        let font = state.font.ok_or(BROKEN)?;
        let widths = Widths::read(self.pdf, font)?;
        let scale = state.scale.unwrap_or(1.);
        let mut start = state.offset;
        let mut gap = 0.;
        let mut measured = true;
        let mut text = String::new();
        for part in parts {
            let Object::String(bytes, _) = part else {
                gap -= part.as_float()? / 1000.;
                continue;
            };
            if bytes.is_empty() {
                continue;
            }
            if let Some(width) =
                widths.advance(bytes, state.size, state.char_space, state.word_space)
            {
                state.offset += scale * state.size * gap;
                if text.is_empty() {
                    start = state.offset;
                }
                state.offset += scale * width;
            } else {
                measured = false;
            }
            if let Some((_, replacement)) = &mut page.replacement {
                if text.is_empty() {
                    text = std::mem::take(replacement);
                }
            } else {
                let previous = text.len();
                self.fonts.decode(
                    self.pdf,
                    font,
                    &mut self.budget,
                    bytes,
                    &mut text,
                    self.remaining,
                )?;
                let (left, right) = text.split_at(previous);
                if lines::word_gap(left, right, gap, widths.space()) {
                    text.insert(previous, ' ');
                }
            }
            gap = 0.;
        }
        let end = state.offset;
        if measured {
            state.offset += scale * state.size * gap;
        }
        if text.is_empty() {
            return Ok(());
        }
        if page.replacement.is_none() && font.has(b"ToUnicode") {
            self.mapped_radicals |= text
                .chars()
                .any(|c| matches!(c, '\u{2e80}'..='\u{2eff}' | '\u{2f00}'..='\u{2fd5}'));
        }
        self.remaining = self
            .remaining
            .checked_sub(text.len())
            .ok_or(ImportError::TooLarge)?;
        if page.runs.len() >= MAX_BLOCKS {
            return Err(ImportError::TooLarge);
        }
        let [a, b, _, _, origin_x, origin_y] = state.transform.transform(state.line).0;
        let (x, y) = (origin_x + a * start, origin_y + b * start);
        let size = state.size.abs() * a.hypot(b);
        if !x.is_finite() || !y.is_finite() || !size.is_finite() || !end.is_finite() {
            return Err(BROKEN);
        }
        let vertical = b.abs() > a.abs()
            || font
                .get(b"Encoding")
                .and_then(Object::as_name)
                .is_ok_and(|n| n.ends_with(b"-V"));
        page.runs.push(Run {
            x,
            y,
            size,
            vertical,
            text,
            end_x: (measured && page.replacement.is_none()).then_some(origin_x + a * end),
            space: widths.space() * size * scale.abs(),
        });
        Ok(())
    }

    pub fn lines(&mut self, page: ObjectId) -> Result<Vec<String>> {
        lines::order(self.runs(page)?)
    }
}
