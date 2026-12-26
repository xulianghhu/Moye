//! Version 1 checks the immutable part in writer order: compressed page
//! streams and links, optional paper, embedded font streams, body bookmarks, then metadata.
//! The CRC detects mismatched objects, not authorship. The actual page tree,
//! destinations, reciprocal notes and printed contents must also agree.

use super::super::text_string;
use super::{
    rust_font, Dictionary, Document, EditionLink, HashMap, HashSet, Object, ObjectId, Result,
    INVALID, MARKER, MAX_BLOCKS,
};
use flate2::Crc;
use lopdf::Stream;

type Point = (usize, u32, u32);

fn check_texture(image: &Stream) -> Result<()> {
    if image.dict.get(b"Width")?.as_i64()? != 825 || image.dict.get(b"Height")?.as_i64()? != 1167 {
        return Err(INVALID);
    }
    Ok(())
}

pub(super) struct Manifest {
    cover: Option<ObjectId>,
    body: usize,
    columns: u16,
    resources: ObjectId,
    streams: HashSet<ObjectId>,
    pending: HashMap<Point, (Point, u32)>,
    branches: Vec<(ObjectId, usize)>,
    check: Crc,
}

impl Manifest {
    pub fn read(pdf: &Document, pages: &[ObjectId]) -> Result<Self> {
        let marker = pdf.catalog()?.get(MARKER)?.as_dict()?;
        let cover = marker
            .get(b"Cover")
            .ok()
            .map(Object::as_reference)
            .transpose()?;
        let start = usize::from(cover.is_some());
        let contents = marker.get(b"Contents")?.as_i64()?;
        let body = marker.get(b"Body")?.as_i64()?;
        let columns = marker.get(b"Columns")?.as_i64()?;
        let count = (pages.len() - start) as i64;
        if marker.get(b"Version")?.as_i64()? != 1
            || cover.is_some_and(|id| id != pages[0])
            || !(1..count).contains(&contents)
            || body != count - contents
            || !(1..=16).contains(&columns)
        {
            return Err(INVALID);
        }
        check_tree(pdf, pages)?;
        Ok(Self {
            cover,
            body: start + contents as usize,
            columns: columns as u16,
            resources: pdf
                .get_dictionary(pages[start])?
                .get(b"Resources")?
                .as_reference()?,
            streams: HashSet::new(),
            pending: HashMap::new(),
            branches: Vec::new(),
            check: Crc::new(),
        })
    }

    fn stream(&mut self, id: ObjectId, data: &Stream) -> Result<()> {
        if !self.streams.insert(id)
            || data.content.is_empty()
            || data.dict.get(b"Filter")?.as_name()? != b"FlateDecode"
            || data.dict.has(b"DecodeParms")
            || data.dict.get(b"Length")?.as_i64()? != data.content.len() as i64
        {
            return Err(INVALID);
        }
        self.check.update(&data.content);
        Ok(())
    }

    pub fn page(
        &mut self,
        pdf: &Document,
        id: ObjectId,
        page: &Dictionary,
        data: &Stream,
    ) -> Result<()> {
        let stream = page.get(b"Contents")?.as_reference()?;
        self.stream(stream, data)?;
        if Some(id) == self.cover {
            let resources = page.get(b"Resources")?.as_reference()?;
            if resources != self.resources {
                let dict = pdf.get_dictionary(resources)?;
                if dict.has(b"XObject") {
                    let objects = dict.get(b"XObject")?.as_dict()?;
                    if objects.len() != 1 {
                        return Err(INVALID);
                    }
                    let image = self.image(pdf, objects.get(b"MoyeCloth")?)?;
                    check_texture(image)?;
                    self.check.update(&image.content);
                }
            }
            if page.get(b"MoyeCover")?.as_str()? != self.check.sum().to_be_bytes() {
                return Err(INVALID);
            }
            self.check.reset();
        } else {
            if page.has(b"MoyeCover") || page.get(b"Resources")?.as_reference()? != self.resources {
                return Err(INVALID);
            }
            self.check.update(&id.0.to_be_bytes());
            self.check.update(&stream.0.to_be_bytes());
        }
        Ok(())
    }

    fn image<'a>(&mut self, pdf: &'a Document, object: &Object) -> Result<&'a Stream> {
        let id = object.as_reference()?;
        let image = pdf.get_object(id)?.as_stream()?;
        if !self.streams.insert(id)
            || image.content.is_empty()
            || image.dict.get(b"Subtype")?.as_name()? != b"Image"
            || image.dict.get(b"Filter")?.as_name()? != b"DCTDecode"
            || image.dict.get(b"ColorSpace")?.as_name()? != b"DeviceRGB"
            || image.dict.get(b"BitsPerComponent")?.as_i64()? != 8
            || image.dict.get(b"Length")?.as_i64()? != image.content.len() as i64
        {
            return Err(INVALID);
        }
        Ok(image)
    }

    pub fn fonts(&mut self, pdf: &Document) -> Result<()> {
        if let Some(cover) = self.cover {
            let id = pdf
                .get_dictionary(cover)?
                .get(b"Resources")?
                .as_reference()?;
            if id != self.resources {
                self.font_set(pdf, id, false)?;
            }
        }
        let resources = pdf.get_dictionary(self.resources)?;
        if resources.has(b"XObject") {
            let objects = resources.get(b"XObject")?.as_dict()?;
            if objects.is_empty() || objects.len() > 128 + usize::from(objects.has(b"MoyePaper")) {
                return Err(INVALID);
            }
            let mut total = 0;
            for (name, object) in objects.iter() {
                let image = self.image(pdf, object)?;
                if name == b"MoyePaper" {
                    check_texture(image)?;
                } else {
                    let w = image.dict.get(b"Width")?.as_i64()?;
                    let h = image.dict.get(b"Height")?.as_i64()?;
                    total += image.content.len();
                    if !name
                        .strip_prefix(b"Plate")
                        .is_some_and(|id| id.len() == 64 && id.iter().all(u8::is_ascii_hexdigit))
                        || !(1..=2400).contains(&w)
                        || !(1..=2400).contains(&h)
                        || image.content.len() > 12 << 20
                        || total > 64 << 20
                    {
                        return Err(INVALID);
                    }
                    self.check.update(name);
                    self.check.update(&(w as u32).to_be_bytes());
                    self.check.update(&(h as u32).to_be_bytes());
                }
                self.check.update(&image.content);
            }
        }
        self.font_set(pdf, self.resources, true)
    }

    fn font_set(&mut self, pdf: &Document, id: ObjectId, immutable: bool) -> Result<()> {
        let fonts = pdf.get_dictionary(id)?.get(b"Font")?.as_dict()?;
        if fonts.is_empty() || fonts.len() > 4 {
            return Err(INVALID);
        }
        for (name, font) in fonts.iter() {
            let font = pdf.get_dictionary(font.as_reference()?)?;
            if !rust_font(name, font) {
                return Err(INVALID);
            }
            let [cid] = font.get(b"DescendantFonts")?.as_array()?.as_slice() else {
                return Err(INVALID);
            };
            let cid = pdf.get_dictionary(cid.as_reference()?)?;
            let descriptor = cid.get_deref(b"FontDescriptor", pdf)?.as_dict()?;
            for value in [
                font.get(b"ToUnicode")?,
                cid.get(b"CIDToGIDMap")?,
                descriptor.get(b"FontFile2")?,
            ] {
                let id = value.as_reference()?;
                let data = pdf.get_object(id)?.as_stream()?;
                if immutable {
                    self.stream(id, data)?;
                } else if data.content.is_empty() {
                    return Err(INVALID);
                }
            }
        }
        Ok(())
    }

    pub fn link(
        &mut self,
        page: usize,
        id: ObjectId,
        link: &Dictionary,
        rect: [f32; 4],
        target: usize,
    ) -> Result<()> {
        let cover = page == 0 && self.cover.is_some();
        let (dest, spot) = destination(link, cover)?;
        if cover {
            if rect != [0., 0., 550., 778.] || spot.is_some_and(|p| p != (0., 778.)) {
                return Err(INVALID);
            }
            return Ok(());
        }
        let reference = if page >= self.body && target >= self.body {
            // Match both /XYZ destinations to the opposite rectangle's
            // upper left in PDF coordinates, before any origin conversion.
            let (x, y) = spot.ok_or(INVALID)?;
            let here = (page, rect[0].to_bits(), rect[3].to_bits());
            let there = (target, x.to_bits(), y.to_bits());
            if let Some((peer, annotation)) = self.pending.remove(&here) {
                if peer != there {
                    return Err(INVALID);
                }
                annotation
            } else {
                if here == there || self.pending.insert(there, (here, id.0)).is_some() {
                    return Err(INVALID);
                }
                0
            }
        } else if spot.is_none() {
            dest
        } else {
            return Err(INVALID);
        };
        self.check.update(&id.0.to_be_bytes());
        for v in rect {
            self.check.update(&v.to_be_bytes());
        }
        self.check.update(&reference.to_be_bytes());
        Ok(())
    }

    pub fn bookmark(
        &mut self,
        parent: ObjectId,
        id: ObjectId,
        item: &Dictionary,
        ordinal: usize,
        target: usize,
    ) -> Result<bool> {
        if item.get(b"Parent")?.as_reference()? != parent
            || item.has(b"First") != item.has(b"Count")
        {
            return Err(INVALID);
        }
        while let Some(&(ancestor, end)) = self.branches.last() {
            if ancestor == parent {
                break;
            }
            if ordinal != end {
                return Err(INVALID);
            }
            self.branches.pop();
        }
        if item.has(b"Count") {
            let descendants = item.get(b"Count")?.as_i64()?;
            if !(1..=MAX_BLOCKS as i64).contains(&descendants) {
                return Err(INVALID);
            }
            self.branches.push((id, ordinal + 1 + descendants as usize));
        }
        let (dest, spot) = destination(item, false)?;
        let only = item.has(b"MoyeBookmarkOnly") && item.get(b"MoyeBookmarkOnly")?.as_bool()?;
        if ordinal <= usize::from(self.cover.is_some()) {
            if ordinal != target || spot.is_some() || only || item.has(b"First") {
                return Err(INVALID);
            }
        } else {
            if target < self.body {
                return Err(INVALID);
            }
            self.check.update(&parent.0.to_be_bytes());
            self.check.update(&id.0.to_be_bytes());
            self.check.update(&dest.to_be_bytes());
            self.check.update(&[u8::from(only)]);
            self.check
                .update(text_string(item.get(b"Title")?)?.as_bytes());
            if let Some((x, y)) = spot {
                self.check.update(&x.to_be_bytes());
                self.check.update(&y.to_be_bytes());
            }
        }
        Ok(only)
    }

    pub fn verify(
        mut self,
        pdf: &Document,
        info: &Dictionary,
        start: usize,
        bookmarks: usize,
        links: &[Vec<EditionLink>],
    ) -> Result<(usize, usize)> {
        let catalog = pdf.catalog()?;
        let outline = catalog.get_deref(b"Outlines", pdf)?.as_dict()?;
        if start != usize::from(self.cover.is_some())
            || outline.get(b"Count")?.as_i64()? != bookmarks as i64
            || self.branches.iter().any(|&(_, end)| end != bookmarks)
            || !self.pending.is_empty()
        {
            return Err(INVALID);
        }
        for (page, links) in links.iter().enumerate().skip(start) {
            let [areas @ .., home, back] = links.as_slice() else {
                return Err(INVALID);
            };
            if home.target != start
                || !(start..self.body).contains(&back.target)
                || (home.y, home.height, back.y, back.height) != (155., 183., 338., 285.)
                || (home.x, home.width) != (back.x, back.width)
            {
                return Err(INVALID);
            }
            if page < self.body {
                if back.target != start
                    || areas.iter().any(|l| {
                        !l.matches_width(usize::from(self.columns))
                            || !matches!((l.y, l.height), (56., 666. | 530.) | (586., 136.))
                    })
                {
                    return Err(INVALID);
                }
            } else if areas.iter().any(|l| l.target < self.body) {
                return Err(INVALID);
            }
        }
        self.check
            .update(text_string(info.get(b"Title")?)?.as_bytes());
        self.check.update(&[0]);
        self.check
            .update(text_string(info.get(b"Author")?)?.as_bytes());
        self.check
            .update(&((self.body - start) as i32).to_be_bytes());
        self.check
            .update(&((links.len() - self.body) as i32).to_be_bytes());
        self.check.update(&self.columns.to_be_bytes());
        if catalog.get(MARKER)?.as_dict()?.get(b"Check")?.as_str()?
            != self.check.sum().to_be_bytes()
        {
            return Err(INVALID);
        }
        Ok((self.body, usize::from(self.columns)))
    }
}

fn destination(item: &Dictionary, cover: bool) -> Result<(u32, Option<(f32, f32)>)> {
    if item.has(b"A") {
        return Err(INVALID);
    }
    match item.get(b"Dest")?.as_array()?.as_slice() {
        [page, Object::Name(mode)] if mode == b"Fit" => Ok((page.as_reference()?.0, None)),
        [page, Object::Name(mode), x, y, zoom] if mode == b"XYZ" => {
            let (x, y) = (x.as_float()?, y.as_float()?);
            if !(0.0..=550.).contains(&x)
                || !(0.0..=778.).contains(&y)
                || (!(cover && zoom.is_null()) && zoom.as_float()? != 0.)
            {
                return Err(INVALID);
            }
            Ok((page.as_reference()?.0, Some((x, y))))
        }
        _ => Err(INVALID),
    }
}

fn check_tree(pdf: &Document, pages: &[ObjectId]) -> Result<()> {
    // The writer groups leaves under one level of /Pages branches. Rebinding
    // changes only the first branch's size, not the identity of other leaves.
    let root = pdf.catalog()?.get(b"Pages")?.as_reference()?;
    let mut leaves = pages.iter();
    for node in pdf.get_dictionary(root)?.get(b"Kids")?.as_array()? {
        let id = node.as_reference()?;
        let group = pdf.get_dictionary(id)?;
        let kids = group.get(b"Kids")?.as_array()?;
        if group.get(b"Parent")?.as_reference()? != root
            || kids.is_empty()
            || group.get(b"Count")?.as_i64()? != kids.len() as i64
        {
            return Err(INVALID);
        }
        for kid in kids {
            let leaf = kid.as_reference()?;
            if leaves.next() != Some(&leaf)
                || pdf.get_dictionary(leaf)?.get(b"Parent")?.as_reference()? != id
            {
                return Err(INVALID);
            }
        }
    }
    leaves.next().is_none().then_some(()).ok_or(INVALID)
}
