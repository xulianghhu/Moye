use crate::{BookPart, ExportError, Result};
use moye_model::Glyph;
use serde::{Deserialize, Serialize};
use skera::{subset_font, Plan, SubsetFlags};
use skrifa::instance::{LocationRef, Size};
use skrifa::outline::{DrawSettings, OutlinePen};
use skrifa::raw::{collections::IntSet, TableProvider};
use skrifa::{FontRef, MetadataProvider};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use unicode_normalization::UnicodeNormalization;

const MAX_FONT: u64 = 128 * 1024 * 1024;

/// The optional body typeface changes Han characters only, not their layout.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BodyFace {
    #[default]
    Kai,
    Ming,
    Wenkai,
    Zhuque,
    Serif,
    Hei,
}

impl BodyFace {
    fn resource(self) -> (&'static str, &'static str) {
        match self {
            Self::Kai => ("InkLeaf", "全字齊楷"),
            Self::Ming => ("InkColumnOne", "一點明體"),
            Self::Wenkai => ("InkCloudTC", "霞鶩文楷 TC"),
            Self::Zhuque => ("InkVermilion", "朱雀仿宋"),
            Self::Serif => ("InkSerifTC", "思源宋體 TC"),
            Self::Hei => ("InkHarborSans", "昭源黑體"),
        }
    }
}

fn han(ch: char) -> bool {
    matches!(ch, '\u{3400}'..='\u{4dbf}' | '\u{4e00}'..='\u{9fff}' | '\u{f900}'..='\u{faff}'
        | '\u{20000}'..='\u{2ee5f}' | '\u{2f800}'..='\u{2fa1f}' | '\u{30000}'..='\u{323af}')
}

/// The scalar embedded for a grapheme, and whether its exact form is uncertain.
/// Do not NFC-fold a compatibility ideograph carrying a variation selector.
pub fn display_form(text: &str) -> Option<(char, bool)> {
    let first = text.chars().next()?;
    if first.len_utf8() == text.len() {
        return Some((first, false));
    }
    if han(first) {
        return Some((first, true));
    }
    let mut composed = text.nfc();
    Some((composed.next()?, composed.next().is_some()))
}

#[derive(Clone, Copy)]
pub(super) struct Code {
    pub cid: u16,
    pub character: Option<char>,
    pub width: f32,
    pub horizontal: bool,
    pub upright: bool,
}

pub(super) enum TextAdvance {
    Layout,
    Marker(f32),
    CollapsedEdge,
}

pub(super) struct Face {
    pub name: &'static str,
    data: Vec<u8>,
    coverage: IntSet<u32>,
    by_width: HashMap<(u16, bool), HashMap<Box<str>, Code>>,
    last_cid: u16,
}

impl Face {
    fn load(dir: &Path, name: &'static str) -> Result<Self> {
        let read_error = |source| ExportError::ReadFont { name, source };
        let path = dir.join(format!("{name}.ttf"));
        let info = path.metadata().map_err(read_error)?;
        if !info.is_file() || info.len() > MAX_FONT {
            return Err(ExportError::InvalidFont(name));
        }
        let mut data = Vec::with_capacity(info.len() as usize);
        File::open(path)
            .map_err(read_error)?
            .take(MAX_FONT + 1)
            .read_to_end(&mut data)
            .map_err(read_error)?;
        let invalid = |_| ExportError::InvalidFont(name);
        let face = FontRef::new(&data).map_err(invalid)?;
        let count = face.maxp().map_err(invalid)?.num_glyphs();
        let rights = face.os2().map_err(invalid)?.fs_type();
        // Restricted embedding, no subsetting or bitmap-only embedding.
        if data.len() as u64 > MAX_FONT
            || rights & 0x0302 != 0
            || face.glyf().is_err()
            || face.head().map_err(invalid)?.units_per_em() == 0
        {
            return Err(ExportError::InvalidFont(name));
        }
        let coverage: IntSet<u32> = face
            .charmap()
            .mappings()
            .filter(|(_, id)| (1..u32::from(count)).contains(&id.to_u32()))
            .map(|(ch, _)| ch)
            .collect();
        if coverage.is_empty() {
            return Err(ExportError::InvalidFont(name));
        }
        Ok(Self {
            name,
            data,
            coverage,
            by_width: HashMap::new(),
            last_cid: 0,
        })
    }

    fn covers(&self, ch: char) -> bool {
        self.coverage.contains(ch as u32)
    }

    pub fn codes(&self) -> impl Iterator<Item = (&str, &Code)> {
        self.by_width
            .values()
            .flatten()
            .map(|(text, code)| (text.as_ref(), code))
    }

    fn code(&mut self, g: &Glyph, ch: char, advance: TextAdvance) -> Result<Code> {
        // The same character can be horizontal in a note, vertical in the
        // body, or have zero advance in a gloss. Each needs its own PDF CID.
        let units = |pt: f32| (1000.0 * pt / g.font_size).round() as u16;
        let (width, horizontal) = match advance {
            TextAdvance::Layout => (units(g.advance), false),
            TextAdvance::Marker(step) => (units(step), true),
            // Give the selection box one PDF width unit, not a full glyph
            // advance that would split the overlapping word in MuPDF.
            TextAdvance::CollapsedEdge => (1, false),
        };
        let codes = self.by_width.entry((width, horizontal)).or_default();
        if let Some(code) = codes.get(g.text.as_str()) {
            return Ok(*code);
        }
        self.last_cid = self.last_cid.checked_add(1).ok_or(ExportError::TooLarge)?;
        let code = Code {
            cid: self.last_cid,
            character: self.coverage.contains(ch as u32).then_some(ch),
            width: f32::from(width),
            horizontal,
            upright: g.upright,
        };
        codes.insert(g.text.as_str().into(), code);
        Ok(code)
    }

    pub fn subset(&self) -> Result<Vec<u8>> {
        let font = FontRef::new(&self.data).map_err(|_| ExportError::InvalidFont(self.name))?;
        let mut unicode: IntSet<u32> = self
            .codes()
            .filter_map(|(_, code)| code.character.map(u32::from))
            .collect();
        // A face used only for invisible spaces still needs a valid cmap.
        if unicode.is_empty() {
            unicode.insert(
                self.coverage
                    .iter()
                    .next()
                    .ok_or(ExportError::InvalidFont(self.name))?,
            );
        }
        let mut names = IntSet::empty();
        names.invert();
        let mut languages = IntSet::empty();
        languages.invert();
        let plan = Plan::new(
            &IntSet::empty(),
            &unicode,
            &font,
            SubsetFlags::default(),
            &IntSet::empty(),
            &IntSet::empty(),
            &IntSet::empty(),
            &names,
            &languages,
        );
        let bytes = subset_font(&font, &plan)?;
        let subset = FontRef::new(&bytes).map_err(|_| ExportError::InvalidFont(self.name))?;
        let map = subset.charmap();
        if unicode.iter().any(|ch| map.map(ch).is_none()) {
            return Err(ExportError::InvalidFont(self.name));
        }
        Ok(bytes)
    }
}

// Remember absent files too, so a missing optional font costs one lookup
// rather than a filesystem access for every unmatched letter in the book.
struct OptionalFace {
    pending: Option<&'static str>,
    face: Option<Face>,
}

impl OptionalFace {
    fn new(name: &'static str) -> Self {
        Self {
            pending: Some(name),
            face: None,
        }
    }

    fn get(&mut self, dir: &Path) -> Result<Option<&mut Face>> {
        if let Some(name) = self.pending.take() {
            match Face::load(dir, name) {
                Ok(face) => self.face = Some(face),
                Err(ExportError::ReadFont { source, .. })
                    if source.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
        Ok(self.face.as_mut())
    }
}

pub(super) struct Letter {
    pub font: &'static str,
    pub cid: u16,
    pub invisible: bool,
    pub placeholder: bool,
}

pub(super) struct Fonts {
    dir: PathBuf,
    main: Face,
    choice: BodyFace,
    alternate: OptionalFace,
    fallback: BTreeSet<char>,
    wood: OptionalFace,
    extension: OptionalFace,
    supplements: Vec<(BodyFace, OptionalFace, BTreeSet<char>)>,
    missing_wood: bool,
    missing: HashSet<char>,
    examples: Vec<String>,
    composite: bool,
}

impl Fonts {
    pub fn new(dir: &Path, choice: BodyFace) -> Result<Self> {
        Ok(Self {
            dir: dir.to_owned(),
            main: Face::load(dir, BodyFace::Kai.resource().0)?,
            choice,
            alternate: OptionalFace::new(choice.resource().0),
            fallback: BTreeSet::new(),
            wood: OptionalFace::new("InkWood"),
            extension: OptionalFace::new("InkLeafExt"),
            supplements: Vec::new(),
            missing_wood: false,
            missing: HashSet::new(),
            examples: Vec::new(),
            composite: false,
        })
    }

    pub fn enable_supplements(&mut self) {
        use BodyFace::*;
        self.supplements = [Ming, Wenkai, Zhuque, Serif, Hei]
            .into_iter()
            .filter(|face| *face != self.choice)
            .map(|face| (face, OptionalFace::new(face.resource().0), BTreeSet::new()))
            .collect();
    }

    pub fn used(&self) -> impl Iterator<Item = &Face> {
        std::iter::once(&self.main)
            .chain(&self.alternate.face)
            .chain(&self.extension.face)
            .chain(&self.wood.face)
            .chain(
                self.supplements
                    .iter()
                    .filter_map(|(_, f, _)| f.face.as_ref()),
            )
            .filter(|face| !face.by_width.is_empty())
    }

    pub fn family(&self, part: BookPart) -> &'static str {
        if part != BookPart::Cover {
            if let Some(face) = self
                .alternate
                .face
                .as_ref()
                .filter(|f| !f.by_width.is_empty())
            {
                return face.name;
            }
        }
        self.main.name
    }

    fn select(&mut self, g: &Glyph, part: BookPart) -> Result<(&mut Face, char, bool)> {
        let (ch, composite) = display_form(&g.text).ok_or(ExportError::Invalid("排版字素为空"))?;
        self.composite |= composite && !g.hidden;
        let blank = ch.is_whitespace();
        let selected = if g.wood {
            self.wood.get(&self.dir)?
        } else if self.choice != BodyFace::Kai && part != BookPart::Cover && han(ch) {
            self.alternate.get(&self.dir)?
        } else {
            None
        };
        let from_alternate = !g.wood && !g.hidden && selected.is_some();
        let selected = selected.filter(|f| f.covers(ch));
        let fallback = from_alternate && selected.is_none();
        let face = if let Some(face) = selected {
            face
        } else {
            self.missing_wood |= g.wood && !g.hidden;
            if !blank && !g.hidden && !self.main.covers(ch) {
                self.extension
                    .get(&self.dir)?
                    .filter(|f| f.covers(ch))
                    .unwrap_or(&mut self.main)
            } else {
                &mut self.main
            }
        };
        let placeholder = !blank && !g.hidden && !face.covers(ch);
        if placeholder && part != BookPart::Cover && !g.wood && han(ch) {
            for (_, candidate, used) in &mut self.supplements {
                if let Some(extra) = candidate.get(&self.dir)?.filter(|f| f.covers(ch)) {
                    used.insert(ch);
                    return Ok((extra, ch, false));
                }
            }
        }
        if fallback && !placeholder {
            self.fallback.insert(ch);
        }
        if placeholder && self.missing.insert(ch) && self.examples.len() < 12 {
            self.examples.push(format!("U+{:04X}", ch as u32));
        }
        Ok((face, ch, placeholder))
    }

    pub fn letter(&mut self, g: &Glyph, part: BookPart) -> Result<Letter> {
        self.positioned_letter(g, part, TextAdvance::Layout)
    }

    pub fn positioned_letter(
        &mut self,
        g: &Glyph,
        part: BookPart,
        advance: TextAdvance,
    ) -> Result<Letter> {
        let (face, ch, placeholder) = self.select(g, part)?;
        let code = face.code(g, ch, advance)?;
        Ok(Letter {
            font: face.name,
            cid: code.cid,
            invisible: g.hidden || ch.is_whitespace() || code.character.is_none(),
            placeholder,
        })
    }

    // Select the same face as the text renderer, but don't allocate a CID
    // or a ToUnicode entry for an ornamental glyph.
    pub fn ornament(&mut self, g: &Glyph, pen: &mut impl OutlinePen) -> Result<()> {
        self.outline(g, BookPart::Body, pen)
    }

    pub fn outline(&mut self, g: &Glyph, part: BookPart, pen: &mut impl OutlinePen) -> Result<()> {
        let (face, ch, placeholder) = self.select(g, part)?;
        if placeholder {
            let size = g.font_size;
            for side in [0.36, -0.325] {
                let r = side * size;
                let x = size * 0.5;
                pen.move_to(x - r, -r.abs());
                pen.line_to(x + r, -r.abs());
                pen.line_to(x + r, r.abs());
                pen.line_to(x - r, r.abs());
                pen.close();
            }
            return Ok(());
        }
        let invalid = || ExportError::InvalidFont(face.name);
        let font = FontRef::new(&face.data).map_err(|_| invalid())?;
        let glyph = font
            .charmap()
            .map(ch)
            .and_then(|id| font.outline_glyphs().get(id))
            .ok_or_else(invalid)?;
        glyph
            .draw(
                DrawSettings::unhinted(Size::new(g.font_size), LocationRef::default()),
                pen,
            )
            .map_err(|_| invalid())?;
        Ok(())
    }

    pub fn warnings(&self) -> Vec<String> {
        let mut warnings = Vec::new();
        let (file, title) = self.choice.resource();
        if self.alternate.pending.is_none() && self.alternate.face.is_none() {
            warnings.push(format!("未找到{title}字库 {file}.ttf，已改用全字齊楷。"));
        } else if !self.fallback.is_empty() {
            warnings.push(format!(
                "{title} 缺少 {} 种汉字，已用全字齊楷补排：{}。",
                self.fallback.len(),
                self.fallback.iter().take(12).collect::<String>()
            ));
        }
        if self.missing_wood {
            warnings.push("刻本句读字库不可用或缺字，相关符号改用正文字库。".into());
        }
        for (face, _, used) in &self.supplements {
            if !used.is_empty() {
                warnings.push(format!(
                    "已用{}按原码点补排 {} 种汉字：{}。",
                    face.resource().1,
                    used.len(),
                    used.iter().take(12).collect::<String>()
                ));
            }
        }
        if !self.missing.is_empty() {
            warnings.push(format!(
                "字库缺少 {} 种字形，已用方框标示，文字层保留原文：{}。",
                self.missing.len(),
                self.examples.join("、")
            ));
        }
        if self.composite {
            warnings.push("复合字素可能仅显示基础字形，文字层保留完整原文。".into());
        }
        warnings
    }
}

#[test]
fn supplements_require_the_same_scalar_after_both_kai_fonts_miss() {
    use moye_layout::LayoutSession;
    use moye_model::{Block, Document};

    let resources = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../resources/fonts");
    let mut fonts = Fonts::new(&resources, BodyFace::Kai).unwrap();
    let mut session = LayoutSession::new(
        Document {
            blocks: vec![Block::paragraph("﨑𠀀🌿神\u{e0100}")],
            ..Default::default()
        },
        Default::default(),
    )
    .unwrap();
    let glyphs = session.page(0).unwrap().glyphs;
    assert!(
        fonts
            .letter(&glyphs[0], BookPart::Body)
            .unwrap()
            .placeholder
    );
    fonts.enable_supplements();
    assert!(
        fonts
            .letter(&glyphs[0], BookPart::Cover)
            .unwrap()
            .placeholder
    );
    assert_eq!(
        fonts.letter(&glyphs[0], BookPart::Body).unwrap().font,
        "InkColumnOne"
    );
    assert_eq!(
        fonts.letter(&glyphs[1], BookPart::Body).unwrap().font,
        "InkLeafExt"
    );
    assert!(
        fonts
            .letter(&glyphs[2], BookPart::Body)
            .unwrap()
            .placeholder
    );
    assert_eq!(display_form(&glyphs[3].text), Some(('神', true)));
    assert_eq!(
        fonts.letter(&glyphs[3], BookPart::Contents).unwrap().font,
        "InkColumnOne"
    );
}

#[test]
fn body_choice_applies_only_to_han_and_counts_successful_fallbacks_once() {
    use moye_layout::LayoutSession;
    use moye_model::{Block, Document};

    let dir = tempfile::tempdir().unwrap();
    for name in ["InkLeaf", "InkVermilion", "InkLeafExt", "InkWood"] {
        std::fs::write(
            dir.path().join(format!("{name}.ttf")),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
    }
    let mut fonts = Fonts::new(dir.path(), BodyFace::Zhuque).unwrap();
    // Model distinct Han coverage without requiring large fonts in the checkout.
    let alternate = fonts.alternate.get(dir.path()).unwrap().unwrap();
    alternate.coverage.insert('甲' as u32);
    fonts.main.coverage.insert('甲' as u32);
    fonts.main.coverage.insert('乙' as u32);
    let extension = fonts.extension.get(dir.path()).unwrap().unwrap();
    extension.coverage.insert('𠀀' as u32);
    let doc = Document {
        blocks: vec![Block::paragraph("甲乙乙𠀀，丙")],
        ..Default::default()
    };
    let mut layout = LayoutSession::new(doc, Default::default()).unwrap();
    let mut glyphs = layout.page(0).unwrap().glyphs;
    assert_eq!(
        fonts.letter(&glyphs[0], BookPart::Cover).unwrap().font,
        "InkLeaf"
    );
    assert_eq!(
        fonts.letter(&glyphs[0], BookPart::Contents).unwrap().font,
        "InkVermilion"
    );
    glyphs[0].vermilion = true;
    let body = glyphs
        .iter()
        .map(|g| fonts.letter(g, BookPart::Body).unwrap())
        .collect::<Vec<_>>();
    assert_eq!(
        body.iter().map(|g| g.font).collect::<Vec<_>>(),
        [
            "InkVermilion",
            "InkLeaf",
            "InkLeaf",
            "InkLeafExt",
            "InkLeaf",
            "InkLeaf"
        ]
    );
    assert!(body[5].placeholder);
    glyphs[4].wood = true;
    assert_eq!(
        fonts.letter(&glyphs[4], BookPart::Body).unwrap().font,
        "InkWood"
    );
    let warnings = fonts.warnings();
    assert_eq!(warnings.len(), 2);
    assert!(warnings[0].contains("缺少 2 种汉字") && warnings[0].contains("乙𠀀"));
    assert!(warnings[1].contains("U+4E19"));
}

#[test]
fn an_invisible_gloss_stop_does_not_zero_a_later_printed_stop() {
    use moye_layout::LayoutSession;
    use moye_model::{Block, Document};

    let resources = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../resources/fonts");
    let mut face = Face::load(&resources, "InkWood").unwrap();
    let doc = Document {
        blocks: vec![Block::paragraph("甲，")],
        ..Default::default()
    };
    let mut session = LayoutSession::new(doc, Default::default()).unwrap();
    let visible = session.page(0).unwrap().glyphs.pop().unwrap();
    let mut hidden = visible.clone();
    hidden.hidden = true;
    hidden.advance = 0.0;
    let gloss = face.code(&hidden, '，', TextAdvance::Layout).unwrap();
    let body = face.code(&visible, '，', TextAdvance::Layout).unwrap();
    assert_ne!(gloss.cid, body.cid);
    assert_eq!(gloss.width, 0.0);
    assert!(body.width > 0.0);
}
