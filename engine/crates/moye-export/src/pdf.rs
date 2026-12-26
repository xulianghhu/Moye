use crate::drawing::{name_line, wave};
use crate::fonts::{Face, Fonts, TextAdvance};
use crate::{
    title, BodyFace, BodyPaper, BookPart, Bookmark, Cover, ExportControl, ExportError, ExportStage,
    Output, Publication, Result, Sheet, INCOMPLETE_NOTES,
};
use flate2::{write::ZlibEncoder, Compression, Crc};
use moye_model::SourcePosition;
use pdf_writer::types::{
    AnnotationType, CidFontType, FontFlags, SystemInfo, TextRenderingMode, UnicodeCmap,
};
use pdf_writer::writers::Destination;
use pdf_writer::{Chunk, Content, Filter, Name, Rect, Ref, Str, TextStr};
use skrifa::instance::{LocationRef, Size};
use skrifa::outline::pen::PathElement;
use skrifa::{FontRef, MetadataProvider};
use std::collections::BTreeMap;
use std::io::Write;
use std::path::Path;

mod markers;
pub(super) mod thread_bound;

// pdf_writer::Pdf retains every stream. Instead emit one indirect object at
// a time, retaining only the byte offsets required by the final cross-reference.
struct Pdf<'a> {
    out: &'a mut dyn Write,
    control: &'a ExportControl,
    offsets: Vec<u64>,
    position: u64,
    check: Option<Crc>,
}

impl<'a> Pdf<'a> {
    fn new(out: &'a mut dyn Write, book: bool, control: &'a ExportControl) -> Result<Self> {
        let header = b"%PDF-1.7\n%\xE2\xE3\xCF\xD3\n";
        out.write_all(header)?;
        Ok(Self {
            out,
            control,
            offsets: vec![0],
            position: header.len() as u64,
            check: book.then(Crc::new),
        })
    }

    fn reserve(&mut self) -> Result<Ref> {
        let id = i32::try_from(self.offsets.len()).map_err(|_| ExportError::TooLarge)?;
        self.offsets.push(0);
        Ok(Ref::new(id))
    }

    fn object(&mut self, id: Ref, build: impl FnOnce(&mut Chunk)) -> Result<()> {
        self.control.check()?;
        let mut chunk = Chunk::new();
        build(&mut chunk);
        debug_assert!(chunk.refs().eq([id]));
        self.offsets[id.get() as usize] = self.position;
        self.position += chunk.len() as u64;
        if self.position > 9_999_999_999 {
            return Err(ExportError::TooLarge);
        }
        self.out.write_all(chunk.as_bytes())?;
        Ok(())
    }

    fn stream(&mut self, data: &[u8], font: bool) -> Result<Ref> {
        let length = i32::try_from(data.len()).map_err(|_| ExportError::TooLarge)?;
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(data)?;
        let compressed = encoder.finish()?;
        let id = self.reserve()?;
        if let Some(check) = &mut self.check {
            check.update(&compressed);
        }
        self.object(id, |chunk| {
            let mut stream = chunk.stream(id, &compressed);
            stream.filter(Filter::FlateDecode);
            if font {
                stream.pair(Name(b"Length1"), length);
            }
        })?;
        Ok(id)
    }

    // The replaceable title leaf has its own check. All other page and
    // destination references survive a rebind, unlike physical page numbers.
    fn cover_check(&mut self) -> Result<[u8; 4]> {
        let check = self
            .check
            .as_mut()
            .ok_or(ExportError::Invalid("封面缺少成书标记"))?;
        let value = check.sum().to_be_bytes();
        check.reset();
        Ok(value)
    }

    fn check_link(&mut self, id: Ref, rect: Rect, target: Option<Ref>) {
        if let Some(check) = &mut self.check {
            check.update(&id.get().to_be_bytes());
            for v in [rect.x1, rect.y1, rect.x2, rect.y2] {
                check.update(&v.to_be_bytes());
            }
            check.update(&target.map_or(0, Ref::get).to_be_bytes());
        }
    }

    fn finish(self, root: Ref, info: Ref) -> Result<()> {
        let size = self.offsets.len();
        writeln!(self.out, "xref\n0 {size}\n0000000000 65535 f ")?;
        for &offset in &self.offsets[1..] {
            if offset == 0 {
                return Err(ExportError::Invalid("PDF 对象引用不完整"));
            }
            writeln!(self.out, "{offset:010} 00000 n ")?;
        }
        writeln!(
            self.out,
            "trailer\n<< /Size {size} /Root {} 0 R /Info {} 0 R >>\nstartxref\n{}\n%%EOF",
            root.get(),
            info.get(),
            self.position
        )?;
        Ok(())
    }
}

fn rgb(color: u32) -> (f32, f32, f32) {
    let channel = |n| (n & 255) as f32 / 255.0;
    (channel(color >> 16), channel(color >> 8), channel(color))
}

pub(super) fn fill_path(c: &mut Content, path: &[PathElement]) {
    let mut last = (0., 0.);
    for &element in path {
        last = match element {
            PathElement::MoveTo { x, y } => {
                c.move_to(x, y);
                (x, y)
            }
            PathElement::LineTo { x, y } => {
                c.line_to(x, y);
                (x, y)
            }
            PathElement::QuadTo { cx0, cy0, x, y } => {
                // PDF has cubic curves only. Elevate the TrueType quadratic.
                let control = |p: f32, q: f32| (p + 2. * q) / 3.;
                c.cubic_to(
                    control(last.0, cx0),
                    control(last.1, cy0),
                    control(x, cx0),
                    control(y, cy0),
                    x,
                    y,
                );
                (x, y)
            }
            PathElement::CurveTo {
                cx0,
                cy0,
                cx1,
                cy1,
                x,
                y,
            } => {
                c.cubic_to(cx0, cy0, cx1, cy1, x, y);
                (x, y)
            }
            PathElement::Close => {
                c.close_path();
                continue;
            }
        };
    }
    c.fill_nonzero();
}

fn content(sheet: &Sheet, fonts: &mut Fonts) -> Result<Content> {
    let mut c = Content::new();
    draw(&mut c, sheet, fonts)?;
    Ok(c)
}

fn draw(c: &mut Content, sheet: &Sheet, fonts: &mut Fonts) -> Result<()> {
    let h = sheet.page.height;
    if !sheet.paper.is_none() {
        c.save_state()
            .transform([sheet.page.width, 0., 0., h, 0., 0.])
            .x_object(Name(b"MoyePaper"))
            .restore_state();
    }
    if let Some(cover) = &sheet.cover {
        if cover.texture.is_some() {
            c.save_state()
                .transform([sheet.page.width, 0., 0., h, 0., 0.])
                .x_object(Name(b"MoyeCloth"))
                .restore_state();
        } else {
            let (r, g, b) = rgb(cover.rgb);
            c.set_fill_rgb(r, g, b)
                .rect(0.0, 0.0, sheet.page.width, h)
                .fill_nonzero();
        }
        let bottom = h - cover.y - cover.height;
        let (r, g, b) = rgb(cover.paper);
        c.set_fill_rgb(r, g, b)
            .rect(cover.x, bottom, cover.width, cover.height)
            .fill_nonzero();
        let (r, g, b) = rgb(cover.ink);
        c.set_fill_rgb(r, g, b)
            .set_stroke_rgb(r, g, b)
            .set_line_width(cover.stroke_width)
            .rect(cover.x, bottom, cover.width, cover.height)
            .stroke();
    }
    if let Some(frame) = &sheet.frame {
        c.set_stroke_gray(0.15).set_fill_gray(0.15);
        for &((x, y), (u, v), width) in &frame.rules {
            c.set_line_width(width)
                .move_to(x, h - y)
                .line_to(u, h - v)
                .stroke();
        }
        for p in &sheet.page.plates {
            c.save_state()
                .transform([p.width, 0., 0., p.height, p.x, h - p.y - p.height])
                .x_object(Name(format!("Plate{}", p.plate.asset).as_bytes()))
                .restore_state();
        }
        for fish in &frame.fish {
            let (x, y) = fish[0];
            c.move_to(x, h - y);
            for &(x, y) in &fish[1..] {
                c.line_to(x, h - y);
            }
            c.close_path().fill_nonzero();
        }
    }
    let mut notes = sheet.notes.iter().map(|n| n.source).peekable();
    let mut pitch = None;
    let mut marker_end = None;
    let glyphs = &sheet.page.glyphs;
    for (i, g) in glyphs.iter().chain(&sheet.decorations).enumerate() {
        if notes
            .peek()
            .is_some_and(|n| n.block == g.source.block && n.start == g.source.start)
        {
            // g.advance is the whole marker's vertical cell, not a letter width.
            let next = glyphs.get(i + 1).ok_or(INCOMPLETE_NOTES)?;
            pitch = Some(next.x - g.x);
        }
        // PDFKit assigns a zero-width mark on a link's lower edge to the
        // marker above. Only disambiguate a mark sharing the next text origin:
        // doing so over a short red stop can reorder the two when copying.
        let advance = if let Some(step) = pitch {
            TextAdvance::Marker(step)
        } else if marker_end == Some((g.source.block, g.column))
            && g.hidden
            && g.advance == 0.0
            && glyphs
                .get(i + 1)
                .is_some_and(|next| !next.vermilion && (next.x, next.y) == (g.x, g.y))
        {
            TextAdvance::CollapsedEdge
        } else {
            TextAdvance::Layout
        };
        let letter = fonts.positioned_letter(g, sheet.part, advance)?;
        let size = g.font_size;
        let baseline = h - g.y;
        if letter.placeholder {
            if sheet.cover.is_none() {
                c.set_stroke_gray(0.15);
            }
            c.set_line_width(0.035 * size)
                .rect(
                    g.x - size * 0.36,
                    baseline - size * 0.86,
                    size * 0.72,
                    size * 0.72,
                )
                .stroke();
        }
        if g.wave && !g.hidden {
            c.set_stroke_gray(0.41).set_line_width(0.021 * size);
            for [(x, y), (a, b), (d, e), (u, v)] in wave(g) {
                c.move_to(x, h - y).cubic_to(a, h - b, d, h - e, u, h - v);
            }
            c.stroke();
        }
        if g.name_line && !g.hidden {
            let ((x, y), (u, v)) = name_line(g);
            c.set_stroke_gray(0.41)
                .set_line_width(0.021 * size)
                .move_to(x, h - y)
                .line_to(u, h - v)
                .stroke();
        }
        if g.vermilion {
            c.set_fill_rgb(0.722, 0.196, 0.141);
        } else if letter.font == "InkWood" {
            c.set_fill_gray(0.41);
        } else if sheet.cover.is_none() {
            c.set_fill_rgb(0.149, 0.141, 0.129);
        }
        // A real horizontal baseline lets readers select and search the
        // marker as one run. Its alternate glyphs are centred on the pitch.
        let matrix = if g.upright {
            let (x, y) = crate::upright_origin(g);
            [1., 0., 0., 1., x, h - y]
        } else if let Some(step) = pitch {
            [1., 0., 0., 1., g.x - step * 0.5, baseline - step * 0.5]
        } else {
            [0., -1., 1., 0., g.x, baseline]
        };
        c.begin_text()
            .set_font(Name(letter.font.as_bytes()), size)
            .set_text_rendering_mode(if letter.invisible {
                TextRenderingMode::Invisible
            } else {
                TextRenderingMode::Fill
            })
            .set_text_matrix(matrix)
            .show(Str(&letter.cid.to_be_bytes()))
            .end_text();
        marker_end = notes
            .next_if(|n| n.block == g.source.block && n.end == g.source.end)
            .map(|_| (g.source.block, g.column));
        if marker_end.is_some() {
            pitch = None;
        }
    }
    for stamp in &sheet.stamps {
        c.begin_marked_content(Name(b"Artifact"))
            .set_fill_rgb(0.722, 0.196, 0.141)
            .set_stroke_rgb(0.722, 0.196, 0.141)
            .set_line_width(stamp.stroke_width)
            .rect(
                stamp.x,
                h - stamp.y - stamp.height,
                stamp.width,
                stamp.height,
            )
            .stroke();
        let mut path = Vec::new();
        for g in &stamp.glyphs {
            path.clear();
            fonts.ornament(g, &mut path)?;
            c.save_state().transform([0., -1., 1., 0., g.x, h - g.y]);
            fill_path(c, &path);
            c.restore_state();
        }
        c.end_marked_content();
    }
    crate::annotation::pdf(c, &sheet.annotations, h, fonts)?;
    Ok(())
}

#[test]
fn paired_markers_use_horizontal_pitch_without_turning_unpaired_text() {
    use crate::BodyFace;
    use moye_layout::LayoutSession;
    use moye_model::{Block, Document};

    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let mut fonts = Fonts::new(dir.path(), BodyFace::Kai).unwrap();
    let doc = Document {
        blocks: vec![
            Block::paragraph("柳岸〔01〕風清。"),
            Block::paragraph("〔01〕舊渡口。另見〔1〕。"),
        ],
        ..Default::default()
    };
    let mut layout = LayoutSession::new(doc, Default::default()).unwrap();
    assert_eq!(layout.note_pairs(), 1);
    let mut horizontal = 0;
    Publication::new(&mut layout, None, &ExportControl::default())
        .unwrap()
        .pages(|sheet, _| {
            let data = content(sheet, &mut fonts)?.finish();
            let text = String::from_utf8_lossy(&data);
            horizontal += text.matches("\n1 0 0 1 ").count();
            assert_eq!(text.matches(" Tj").count(), sheet.page.glyphs.len());
            Ok(())
        })
        .unwrap();
    assert_eq!(horizontal, 8);
    let codes: Vec<_> = fonts.used().flat_map(Face::codes).collect();
    for ch in ["〔", "0", "1", "〕"] {
        let (_, code) = codes
            .iter()
            .find(|(s, c)| *s == ch && c.horizontal)
            .unwrap();
        assert_eq!(code.width, 600.);
        assert_eq!(code.upright, matches!(ch, "〔" | "〕"));
        if ch != "0" {
            assert!(codes
                .iter()
                .any(|(s, c)| *s == ch && !c.horizontal && c.cid != code.cid));
        }
    }
}

#[test]
fn only_collapsed_marks_over_text_at_a_note_edge_get_selection_width() {
    use moye_layout::LayoutSession;
    use moye_model::{Block, Document, LayoutOptions, Punctuation};

    let dir = tempfile::tempdir().unwrap();
    let wood = include_bytes!("../../../../resources/fonts/InkWood.ttf");
    std::fs::write(dir.path().join("InkLeaf.ttf"), wood).unwrap();
    std::fs::write(dir.path().join("InkWood.ttf"), wood).unwrap();
    for (title, selection_width) in [
        ("山行[1]【有序】", true),
        ("山行[1]詩【有序】", false),
        ("山行[1]【，校】", false),
        ("山行[2]【有序】", false),
    ] {
        let mut fonts = Fonts::new(dir.path(), BodyFace::Kai).unwrap();
        let doc = Document {
            blocks: vec![Block::heading(2, title), Block::paragraph("[1]山路。")],
            ..Default::default()
        };
        let options = LayoutOptions {
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        };
        let mut layout = LayoutSession::new(doc, options).unwrap();
        Publication::new(&mut layout, None, &ExportControl::default())
            .unwrap()
            .pages(|sheet, _| {
                let stream = content(sheet, &mut fonts)?.finish();
                let text = String::from_utf8_lossy(&stream);
                for g in sheet.page.glyphs.iter().filter(|g| g.hidden) {
                    assert_eq!(g.advance, 0.0);
                    let matrix = format!("3 Tr\n0 -1 1 0 {} {} Tm", g.x, sheet.page.height - g.y);
                    assert!(text.contains(&matrix));
                }
                Ok(())
            })
            .unwrap();
        let width = |mark| {
            fonts
                .used()
                .flat_map(Face::codes)
                .find(|(s, _)| *s == mark)
                .unwrap()
                .1
                .width
        };
        assert_eq!(width("【") > 0.0, selection_width, "{title}");
        assert_eq!(width("】"), 0.0);
    }
}

fn link(pdf: &mut Pdf<'_>, id: Ref, rect: Rect, page: Ref, spot: Option<Rect>) -> Result<()> {
    pdf.object(id, |chunk| {
        let mut annotation = chunk.annotation(id);
        annotation
            .subtype(AnnotationType::Link)
            .rect(rect)
            .border(0.0, 0.0, 0.0, None);
        let dest = annotation
            .insert(Name(b"Dest"))
            .start::<Destination>()
            .page(page);
        match spot {
            Some(peer) => dest.xyz(peer.x1, peer.y2, None),
            None => dest.fit(),
        }
    })
}

struct PendingNote {
    annotation: Ref,
    page: Ref,
    rect: Rect,
    target: SourcePosition,
}

fn embed(pdf: &mut Pdf<'_>, face: &Face, tag: char) -> Result<Ref> {
    pdf.control.check()?;
    let data = face.subset()?;
    pdf.control.check()?;
    let font = FontRef::new(&data).map_err(|_| ExportError::InvalidFont(face.name))?;
    let metrics = font.metrics(Size::new(1000.0), LocationRef::default());
    let map = font.charmap();
    let system = SystemInfo {
        registry: Str(b"Adobe"),
        ordering: Str(b"Identity"),
        supplement: 0,
    };
    let mut cmap = UnicodeCmap::new(
        Name(b"Adobe-Identity-UCS"),
        SystemInfo {
            ordering: Str(b"UCS"),
            ..system
        },
    );
    let mut codes: Vec<_> = face.codes().collect();
    codes.sort_unstable_by_key(|(_, code)| code.cid);
    let mut markers = Vec::new();
    let mut gids = Vec::with_capacity(2 * (codes.len() + 1));
    gids.extend_from_slice(&0u16.to_be_bytes());
    for &(s, code) in &codes {
        if s.encode_utf16().count() > 256 {
            return Err(ExportError::TooLarge);
        }
        // Different source clusters can share an outline. Each has its own
        // CID and maps back to its original Unicode sequence, including IVS.
        cmap.pair_with_multiple(code.cid, s.chars());
        let mut gid = match code.character {
            Some(ch) => map
                .map(ch)
                .and_then(|id| u16::try_from(id.to_u32()).ok())
                .ok_or(ExportError::InvalidFont(face.name))?,
            None => 0,
        };
        if code.horizontal && !code.upright && gid != 0 {
            let offset = u16::try_from(markers.len()).map_err(|_| ExportError::TooLarge)?;
            markers.push((gid, code.width));
            gid = metrics
                .glyph_count
                .checked_add(offset)
                .ok_or(ExportError::TooLarge)?;
        }
        gids.extend_from_slice(&gid.to_be_bytes());
    }
    let data = if markers.is_empty() {
        data
    } else {
        markers::append(font, face.name, &markers)?
    };
    let font = FontRef::new(&data).map_err(|_| ExportError::InvalidFont(face.name))?;
    let metrics = font.metrics(Size::new(1000.0), LocationRef::default());
    let bounds = metrics.bounds.ok_or(ExportError::InvalidFont(face.name))?;
    let unicode = pdf.stream(&cmap.finish(), false)?;
    let mapping = pdf.stream(&gids, false)?;
    let file = pdf.stream(&data, true)?;
    let alias = format!("MOYEA{tag}+{}-Regular", face.name);
    let name = Name(alias.as_bytes());
    let descriptor = pdf.reserve()?;
    pdf.object(descriptor, |chunk| {
        chunk
            .font_descriptor(descriptor)
            .name(name)
            .flags(FontFlags::SYMBOLIC)
            .bbox(Rect::new(
                bounds.x_min,
                bounds.y_min,
                bounds.x_max,
                bounds.y_max,
            ))
            .ascent(metrics.ascent)
            .descent(metrics.descent)
            .cap_height(metrics.cap_height.unwrap_or(metrics.ascent))
            .italic_angle(metrics.italic_angle)
            .stem_v(80.0)
            .font_file2(file);
    })?;
    let cid = pdf.reserve()?;
    pdf.object(cid, |chunk| {
        let mut font = chunk.cid_font(cid);
        font.subtype(CidFontType::Type2)
            .base_font(name)
            .system_info(system)
            .font_descriptor(descriptor)
            .cid_to_gid_map_stream(mapping);
        let mut widths = font.widths();
        for group in codes.chunks(4096) {
            widths.consecutive(group[0].1.cid, group.iter().map(|(_, code)| code.width));
        }
    })?;
    let id = pdf.reserve()?;
    pdf.object(id, |chunk| {
        chunk
            .type0_font(id)
            .base_font(name)
            .encoding_predefined(Name(b"Identity-H"))
            .descendant_font(cid)
            .to_unicode(unicode);
    })?;
    Ok(id)
}

fn texture(pdf: &mut Pdf<'_>, bytes: &[u8]) -> Result<Ref> {
    let id = pdf.reserve()?;
    if let Some(check) = &mut pdf.check {
        check.update(bytes);
    }
    pdf.object(id, |chunk| {
        let mut image = chunk.image_xobject(id, bytes);
        image.width(825).height(1167).bits_per_component(8);
        image.color_space().device_rgb();
        image.filter(Filter::DctDecode);
    })?;
    Ok(id)
}

fn page_resources(
    pdf: &mut Pdf<'_>,
    resources: Ref,
    fonts: &Fonts,
    paper: BodyPaper,
    session: Option<&moye_layout::LayoutSession>,
    cover: Option<(Ref, Ref)>,
) -> Result<()> {
    let texture = paper.jpeg().map(|bytes| texture(pdf, bytes)).transpose()?;
    let mut plates = Vec::new();
    if let Some(session) = session {
        for key in session.printed_assets() {
            pdf.control.check()?;
            let name = format!("Plate{key}");
            let bytes = session
                .plate_asset(key)
                .ok_or(ExportError::Invalid("缺少图版资源"))?;
            let (w, h) = session
                .plate_size(key)
                .ok_or(ExportError::Invalid("缺少图版尺寸"))?;
            if let Some(check) = &mut pdf.check {
                check.update(name.as_bytes());
                check.update(&w.to_be_bytes());
                check.update(&h.to_be_bytes());
                check.update(bytes);
            }
            let id = pdf.reserve()?;
            pdf.object(id, |chunk| {
                let mut image = chunk.image_xobject(id, bytes);
                image.width(w as i32).height(h as i32).bits_per_component(8);
                image.color_space().device_rgb();
                image.filter(Filter::DctDecode);
            })?;
            plates.push((name, id));
        }
    }
    let mut used = Vec::new();
    for (index, face) in fonts.used().enumerate() {
        let tag = char::from(b'A' + index as u8);
        used.push((face.name, embed(pdf, face, tag)?));
    }
    // A rebind must drop the old cloth, not leave it reachable through
    // every body page. Only font objects are shared across the two sets.
    if let Some((leaf, cloth)) = cover {
        pdf.object(leaf, |chunk| {
            let mut dict = chunk.indirect(leaf).dict();
            dict.insert(Name(b"XObject"))
                .dict()
                .pair(Name(b"MoyeCloth"), cloth);
            let mut fonts = dict.insert(Name(b"Font")).dict();
            for &(name, id) in &used {
                fonts.pair(Name(name.as_bytes()), id);
            }
        })?;
        if leaf == resources {
            return Ok(());
        }
    }
    pdf.object(resources, |chunk| {
        let mut dict = chunk.indirect(resources).dict();
        if texture.is_some() || !plates.is_empty() {
            let mut objects = dict.insert(Name(b"XObject")).dict();
            if let Some(id) = texture {
                objects.pair(Name(b"MoyePaper"), id);
            }
            for (name, id) in plates {
                objects.pair(Name(name.as_bytes()), id);
            }
        }
        let mut fonts = dict.insert(Name(b"Font")).dict();
        for (name, id) in used {
            fonts.pair(Name(name.as_bytes()), id);
        }
    })
}

/// A single, self-contained title leaf; the destination book owns its link.
pub fn cover_pdf(cover: &Cover, fonts_dir: &Path) -> Result<(Vec<u8>, Vec<String>)> {
    cover_pdf_with_control(cover, fonts_dir, &ExportControl::default())
}

pub fn cover_pdf_with_control(
    cover: &Cover,
    fonts_dir: &Path,
    control: &ExportControl,
) -> Result<(Vec<u8>, Vec<String>)> {
    let mut fonts = Fonts::new(fonts_dir, BodyFace::Kai)?;
    control.check()?;
    let sheet = Sheet {
        part: BookPart::Cover,
        paper: BodyPaper::None,
        index: 0,
        page: cover.page(),
        cover: Some(cover.clone()),
        frame: None,
        decorations: Vec::new(),
        links: Vec::new(),
        notes: Vec::new(),
        stamps: Vec::new(),
        annotations: Default::default(),
        landmarks: Vec::new(),
    };
    let mut data = Vec::new();
    let mut pdf = Pdf::new(&mut data, true, control)?;
    let root = pdf.reserve()?;
    let pages = pdf.reserve()?;
    let leaf = pdf.reserve()?;
    let resources = pdf.reserve()?;
    let info = pdf.reserve()?;
    let stream = pdf.stream(&content(&sheet, &mut fonts)?.finish(), false)?;
    let cloth = cover
        .texture
        .and_then(|s| s.jpeg())
        .map(|bytes| texture(&mut pdf, bytes))
        .transpose()?;
    let cover_check = pdf.cover_check()?;
    page_resources(
        &mut pdf,
        resources,
        &fonts,
        BodyPaper::None,
        None,
        cloth.map(|id| (resources, id)),
    )?;
    pdf.object(leaf, |chunk| {
        chunk
            .page(leaf)
            .parent(pages)
            .media_box(Rect::new(0., 0., sheet.page.width, sheet.page.height))
            .contents(stream)
            .pair(Name(b"MoyeCover"), Str(&cover_check))
            .pair(Name(b"Resources"), resources);
    })?;
    pdf.object(pages, |chunk| {
        chunk.pages(pages).kids([leaf]).count(1);
    })?;
    pdf.object(info, |chunk| {
        chunk
            .indirect(info)
            .dict()
            .pair(Name(b"Title"), TextStr(&cover.title));
    })?;
    pdf.object(root, |chunk| {
        chunk
            .indirect(root)
            .dict()
            .pair(Name(b"Type"), Name(b"Catalog"))
            .pair(Name(b"Pages"), pages);
    })?;
    pdf.finish(root, info)?;
    Ok((data, fonts.warnings()))
}

fn outline(
    pdf: &mut Pdf<'_>,
    parent: Ref,
    items: &[Bookmark],
    page_ids: &[Ref],
) -> Result<(Ref, Ref, i32)> {
    let ids = (0..items.len())
        .map(|_| pdf.reserve())
        .collect::<Result<Vec<_>>>()?;
    let mut count = items.len() as i32;
    for (i, item) in items.iter().enumerate() {
        let bookmark_only = pdf.check.is_some() && item.bookmark_only;
        if let Some(check) = pdf.check.as_mut().filter(|_| item.source.is_some()) {
            check.update(&parent.get().to_be_bytes());
            check.update(&ids[i].get().to_be_bytes());
            check.update(&page_ids[item.page].get().to_be_bytes());
            check.update(&[u8::from(item.bookmark_only)]);
            check.update(item.title.as_bytes());
            if let Some((x, y)) = item.spot {
                check.update(&x.to_be_bytes());
                check.update(&y.to_be_bytes());
            }
        }
        let children = if item.children.is_empty() {
            None
        } else {
            let subtree = outline(pdf, ids[i], &item.children, page_ids)?;
            count += subtree.2;
            Some(subtree)
        };
        pdf.object(ids[i], |chunk| {
            let mut node = chunk.outline_item(ids[i]);
            node.title(TextStr(&item.title)).parent(parent);
            if bookmark_only {
                node.pair(Name(b"MoyeBookmarkOnly"), true);
            }
            let dest = node.dest().page(page_ids[item.page]);
            match item.spot {
                Some((x, y)) => dest.xyz(x, y, None),
                None => dest.fit(),
            }
            if i > 0 {
                node.prev(ids[i - 1]);
            }
            if i + 1 < ids.len() {
                node.next(ids[i + 1]);
            }
            if let Some((first, last, n)) = children {
                node.first(first).last(last).count(n);
            }
        })?;
    }
    Ok((ids[0], ids[ids.len() - 1], count))
}

pub(super) fn write(
    publication: &mut Publication<'_>,
    out: &mut Output<'_>,
    fonts: &mut Fonts,
) -> Result<usize> {
    const GROUP: usize = 512;
    let mut pdf = Pdf::new(out, publication.plan.is_some(), publication.control)?;
    let pages_root = pdf.reserve()?;
    let resources = pdf.reserve()?;
    let mut cover_resources = None;
    let mut page_ids = Vec::new();
    let mut groups = Vec::new();
    let mut pending = BTreeMap::<SourcePosition, PendingNote>::new();
    let count = publication.pages(|sheet, _| {
        // A contents link may point far ahead. Reserve object IDs,
        // not uncompressed pages or streams, for unseen destinations.
        let last = sheet
            .links
            .iter()
            .map(|l| l.index)
            .fold(sheet.index, usize::max);
        if last >= GROUP * 8191 {
            return Err(ExportError::TooLarge);
        }
        while page_ids.len() <= last {
            page_ids.push(pdf.reserve()?);
        }
        if sheet.index % GROUP == 0 {
            groups.push(pdf.reserve()?);
        }
        let data = content(sheet, fonts)?.finish();
        let stream = pdf.stream(&data, false)?;
        let id = page_ids[sheet.index];
        let page_resources =
            if let Some(bytes) = sheet.cover.as_ref().and_then(|c| c.texture?.jpeg()) {
                let leaf = pdf.reserve()?;
                cover_resources = Some((leaf, texture(&mut pdf, bytes)?));
                leaf
            } else {
                resources
            };
        let cover_check = (sheet.part == BookPart::Cover)
            .then(|| pdf.cover_check())
            .transpose()?;
        if let Some(check) = pdf.check.as_mut().filter(|_| cover_check.is_none()) {
            check.update(&id.get().to_be_bytes());
            check.update(&stream.get().to_be_bytes());
        }
        let bounds = |x: f32, y: f32, width: f32, height: f32| {
            // Convert both corners like the text origins. Subtracting height
            // after conversion can put the next glyph inside a note by one ULP.
            let h = sheet.page.height;
            Rect::new(x, h - (y + height), x + width, h - y)
        };
        let mut links = Vec::with_capacity(sheet.notes.len() + sheet.links.len());
        // Keep only unmatched ends. The page can reference its annotation
        // immediately; write both /XYZ destinations once the peer is emitted.
        for note in &sheet.notes {
            let source = SourcePosition {
                block: note.source.block,
                byte: note.source.start,
            };
            let annotation = pdf.reserve()?;
            let rect = bounds(note.x, note.y, note.width, note.height);
            let peer = pending.remove(&note.target);
            // In reading order the first endpoint opens a pair; the second
            // identifies its exact peer without storing manuscript offsets.
            pdf.check_link(annotation, rect, peer.as_ref().map(|p| p.annotation));
            if let Some(peer) = peer {
                if peer.target != source {
                    return Err(INCOMPLETE_NOTES);
                }
                link(&mut pdf, annotation, rect, peer.page, Some(peer.rect))?;
                link(&mut pdf, peer.annotation, peer.rect, id, Some(rect))?;
            } else {
                let first = PendingNote {
                    annotation,
                    page: id,
                    rect,
                    target: note.target,
                };
                if pending.insert(source, first).is_some() {
                    return Err(INCOMPLETE_NOTES);
                }
            }
            links.push(annotation);
        }
        for area in &sheet.links {
            let annotation = pdf.reserve()?;
            let rect = bounds(area.x, area.y, area.width, area.height);
            if cover_check.is_none() {
                pdf.check_link(annotation, rect, Some(page_ids[area.index]));
            }
            link(&mut pdf, annotation, rect, page_ids[area.index], None)?;
            links.push(annotation);
        }
        pdf.object(id, |chunk| {
            let mut leaf = chunk.page(id);
            leaf.parent(groups[sheet.index / GROUP])
                .media_box(Rect::new(0.0, 0.0, sheet.page.width, sheet.page.height))
                .contents(stream)
                .pair(Name(b"Resources"), page_resources);
            if let Some(check) = cover_check {
                leaf.pair(Name(b"MoyeCover"), Str(&check));
            }
            if !links.is_empty() {
                leaf.annotations(links);
            }
        })
    })?;
    if !pending.is_empty() {
        return Err(INCOMPLETE_NOTES);
    }
    for (&group, kids) in groups.iter().zip(page_ids.chunks(GROUP)) {
        pdf.object(group, |chunk| {
            chunk
                .pages(group)
                .parent(pages_root)
                .count(kids.len() as i32)
                .kids(kids.iter().copied());
        })?;
    }
    pdf.object(pages_root, |chunk| {
        chunk.pages(pages_root).kids(groups).count(count as i32);
    })?;
    publication.control.stage(ExportStage::Fonts)?;
    page_resources(
        &mut pdf,
        resources,
        fonts,
        publication.paper(),
        Some(publication.session),
        cover_resources,
    )?;
    publication.control.stage(ExportStage::Finishing)?;
    let outlines = pdf.reserve()?;
    let (first, last, entries) = outline(&mut pdf, outlines, &publication.bookmarks, &page_ids)?;
    pdf.object(outlines, |chunk| {
        chunk
            .outline(outlines)
            .first(first)
            .last(last)
            .count(entries);
    })?;
    let info = pdf.reserve()?;
    let session = &publication.session;
    pdf.object(info, |chunk| {
        chunk
            .indirect(info)
            .dict()
            .pair(Name(b"Title"), TextStr(title(session)))
            .pair(Name(b"Author"), TextStr(&session.document().author))
            .pair(Name(b"Creator"), TextStr("墨叶 · Rust"));
    })?;
    let catalog = pdf.reserve()?;
    let contents = (publication.body_start - publication.contents_start) as i32;
    let body = (count - publication.body_start) as i32;
    let columns = session.options().columns;
    let check = pdf.check.take().map(|mut check| {
        check.update(title(session).as_bytes());
        check.update(&[0]);
        check.update(session.document().author.as_bytes());
        check.update(&contents.to_be_bytes());
        check.update(&body.to_be_bytes());
        check.update(&columns.to_be_bytes());
        check.sum().to_be_bytes()
    });
    pdf.object(catalog, |chunk| {
        let mut dict = chunk.indirect(catalog).dict();
        dict.pair(Name(b"Type"), Name(b"Catalog"))
            .pair(Name(b"Pages"), pages_root)
            .pair(Name(b"Outlines"), outlines)
            .pair(Name(b"PageMode"), Name(b"UseOutlines"))
            .pair(Name(b"Lang"), Str(b"zh"));
        dict.insert(Name(b"ViewerPreferences"))
            .dict()
            .pair(Name(b"Direction"), Name(b"R2L"));
        if let Some(check) = check {
            let mut edition = dict.insert(Name(b"MoyeEdition")).dict();
            edition
                .pair(Name(b"Version"), 1)
                .pair(Name(b"Contents"), contents)
                .pair(Name(b"Body"), body)
                .pair(Name(b"Columns"), i32::from(columns))
                .pair(Name(b"Check"), Str(&check));
            if publication.contents_start != 0 {
                edition.pair(Name(b"Cover"), page_ids[0]);
            }
        }
    })?;
    pdf.finish(catalog, info)?;
    Ok(count)
}
