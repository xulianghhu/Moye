//! Only explicitly inserted illustrations own image bytes. A scan is a
//! reference to a verified local snapshot, never a publication resource.
use crate::{edit, proof::Correction, LayoutError, LayoutSession};
use image::{
    codecs::{
        jpeg::{JpegDecoder, JpegEncoder},
        png::PngDecoder,
    },
    DynamicImage, ImageDecoder, ImageFormat, Limits,
};
use moye_model::{Block, Folio, Origin, PlacedPlate, Plate, SourcePosition, SourceRange};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    io::Cursor,
    sync::Arc,
};
use unicode_segmentation::{GraphemeCursor, UnicodeSegmentation};

const MAX_IMAGE: usize = 12 * 1024 * 1024;
const MAX_TOTAL: usize = 64 * 1024 * 1024;
const MAX_PLATES: usize = 128;
const INVALID: LayoutError = LayoutError::InvalidIllustration;

struct Asset {
    jpeg: Vec<u8>,
    width: u32,
    height: u32,
}

impl Asset {
    fn decode(data: &[u8], saved: bool) -> Result<DynamicImage, LayoutError> {
        if data.len() > MAX_IMAGE {
            return Err(LayoutError::ImageLimit);
        }
        let mut limits = Limits::default();
        limits.max_image_width = Some(8192);
        limits.max_image_height = Some(8192);
        limits.max_alloc = Some(96 << 20);
        let input = Cursor::new(data);
        match image::guess_format(data) {
            Ok(ImageFormat::Jpeg) => {
                let mut decoder = JpegDecoder::new(input).map_err(|_| LayoutError::InvalidImage)?;
                decoder
                    .set_limits(limits)
                    .map_err(|_| LayoutError::ImageLimit)?;
                if saved
                    && (!data.ends_with(&[0xff, 0xd9])
                        || decoder
                            .exif_metadata()
                            .map_err(|_| LayoutError::InvalidImage)?
                            .is_some()
                        || decoder
                            .xmp_metadata()
                            .map_err(|_| LayoutError::InvalidImage)?
                            .is_some())
                {
                    return Err(LayoutError::InvalidImage);
                }
                Self::read_frame(decoder, saved)
            }
            Ok(ImageFormat::Png) if !saved => {
                let decoder = PngDecoder::with_limits(input, limits)
                    .map_err(|_| LayoutError::InvalidImage)?;
                if decoder.is_apng().map_err(|_| LayoutError::InvalidImage)? {
                    return Err(LayoutError::InvalidImage);
                }
                Self::read_frame(decoder, false)
            }
            _ => Err(LayoutError::InvalidImage),
        }
    }

    fn read_frame(
        mut decoder: impl ImageDecoder,
        saved: bool,
    ) -> Result<DynamicImage, LayoutError> {
        let (w, h) = decoder.dimensions();
        if w == 0
            || h == 0
            || u64::from(w) * u64::from(h) > 12_000_000
            || (saved && (w.max(h) > 2400 || decoder.color_type() != image::ColorType::Rgb8))
        {
            return Err(LayoutError::ImageLimit);
        }
        let orientation = decoder
            .orientation()
            .map_err(|_| LayoutError::InvalidImage)?;
        if saved && orientation != image::metadata::Orientation::NoTransforms {
            return Err(LayoutError::InvalidImage);
        }
        let mut image =
            DynamicImage::from_decoder(decoder).map_err(|_| LayoutError::InvalidImage)?;
        image.apply_orientation(orientation);
        Ok(image)
    }

    fn prepare(data: &[u8]) -> Result<Self, LayoutError> {
        let mut image = Self::decode(data, false)?;
        if image.width().max(image.height()) > 2400 {
            image = image.thumbnail(2400, 2400);
        }
        let (width, height) = (image.width(), image.height());
        let rgb = if image.color().has_alpha() {
            let mut paper = image::RgbaImage::from_pixel(width, height, image::Rgba([255; 4]));
            image::imageops::overlay(&mut paper, &image, 0, 0);
            DynamicImage::ImageRgba8(paper).into_rgb8()
        } else {
            image.into_rgb8()
        };
        // All consumers see the same oriented RGB raster, without EXIF or paths.
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, 92)
            .encode_image(&rgb)
            .map_err(|_| LayoutError::InvalidImage)?;
        Ok(Self {
            jpeg,
            width,
            height,
        })
    }
}

#[derive(Clone, Default)]
pub(super) struct Illustrations {
    origins: Vec<Origin>,
    plates: Vec<Plate>,
    // Retain previous assets for undo, under the same per-session budget.
    assets: BTreeMap<String, Arc<Asset>>,
    // Distinguish a consumed plate from a blank verso at the same source.
    pub standalone_pages: BTreeSet<usize>,
}

#[derive(Default)]
pub(super) struct Removed {
    origins: Vec<Origin>,
    plates: Vec<Plate>,
}

pub(super) enum Change {
    Plate(usize, Option<Plate>),
    Folio(usize, Option<Origin>),
}

impl Change {
    pub(super) fn kind(&self) -> &'static str {
        match self {
            Self::Plate(..) => "plate",
            Self::Folio(..) => "folio",
        }
    }
}

fn valid_label(s: &str, max: usize) -> bool {
    s.len() <= max * 12
        && s.graphemes(true).count() <= max
        && !s.chars().any(|c| {
            c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{fffe}' | '\u{ffff}')
        })
}

fn valid_folio(f: &Folio) -> bool {
    [&f.volume, &f.leaf]
        .into_iter()
        .all(|s| !s.trim().is_empty() && valid_label(s, 16) && !s.contains(['/', '\\']))
}

impl LayoutSession {
    pub fn standalone_plate(&self, index: usize) -> bool {
        self.illustrations.standalone_pages.contains(&index)
    }

    pub(super) fn plate_before(&self, position: SourcePosition) -> Option<&Plate> {
        if position.byte != 0 || self.plates().is_empty() {
            return None;
        }
        self.plate(self.source_position(position).block)
    }

    pub(super) fn position_plate(
        &self,
        plate: &Plate,
        from_column: u16,
        span: u16,
        edge: f32,
        step: f32,
    ) -> PlacedPlate {
        let image = &self.illustrations.assets[&plate.asset];
        let right = edge - f32::from(from_column) * step;
        let width_pt = f32::from(span) * step;
        let top = f32::from(self.options.top_margin) + 4.;
        let room = 778. - f32::from(self.options.bottom_margin) - 4. - top;
        let count = plate.caption.graphemes(true).count() as f32;
        let caption_size = (width_pt * 0.35)
            .min(18.)
            .min(room / (count.max(1.) * 1.035));
        let caption_width = if count == 0. { 0. } else { caption_size + 5. };
        let area = width_pt - 8. - caption_width;
        let scale = (area / image.width as f32).min(room / image.height as f32);
        let width = scale * image.width as f32;
        let height = scale * image.height as f32;
        PlacedPlate {
            plate: plate.clone(),
            from_column,
            span,
            width,
            height,
            x: right - 4. - (area + width) / 2.,
            y: top + (room - height) / 2.,
            caption_x: right - width_pt + 4. + caption_size / 2.,
            caption_y: top + (room - caption_size * 1.035 * count) / 2.,
            caption_size,
        }
    }

    pub fn origins(&self) -> &[Origin] {
        &self.illustrations.origins
    }
    pub fn plates(&self) -> &[Plate] {
        &self.illustrations.plates
    }

    pub fn origin(&self, block: usize) -> Option<&Origin> {
        let i = self
            .origins()
            .binary_search_by_key(&block, |o| o.block)
            .ok()?;
        Some(&self.origins()[i])
    }

    pub fn plate(&self, block: usize) -> Option<&Plate> {
        let i = self
            .plates()
            .binary_search_by_key(&block, |p| p.anchor.block)
            .ok()?;
        Some(&self.plates()[i])
    }

    pub fn plate_asset(&self, id: &str) -> Option<&[u8]> {
        self.illustrations.assets.get(id).map(|a| a.jpeg.as_slice())
    }

    pub fn plate_size(&self, id: &str) -> Option<(u32, u32)> {
        self.illustrations
            .assets
            .get(id)
            .map(|a| (a.width, a.height))
    }

    /// Do not publish hidden blocks, deleted images, or the undo cache.
    pub fn printed_assets(&self) -> BTreeSet<&str> {
        self.plates()
            .iter()
            .filter(|p| {
                !self.flow.hidden(p.anchor.block)
                    && (!self.options.omit_copyright
                        || !self
                            .copyright_units
                            .get(p.anchor.block)
                            .is_some_and(|&id| id != 0))
            })
            .map(|p| p.asset.as_str())
            .collect()
    }

    pub fn load_origins(&mut self, origins: Vec<Origin>) -> Result<(), LayoutError> {
        if !self.origins().is_empty()
            || self.contents
            || self.can_restore()
            || origins.len() > self.source_document().blocks.len()
        {
            return Err(INVALID);
        }
        let mut previous = None;
        let mut pages = BTreeMap::new();
        for o in &origins {
            if previous.is_some_and(|b| b >= o.block)
                || o.block >= self.source_document().blocks.len()
                || o.folio.as_ref().is_some_and(|f| !valid_folio(f))
            {
                return Err(INVALID);
            }
            match (o.scan, &o.digest) {
                (Some(index), Some(digest))
                    if index < 50_000
                        && digest.len() == 44
                        && digest.ends_with('=')
                        && digest[..43]
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/')) =>
                {
                    if pages
                        .insert((digest, index), &o.folio)
                        .is_some_and(|f| *f != o.folio)
                    {
                        return Err(INVALID);
                    }
                }
                (None, None) if o.folio.is_some() => (),
                _ => return Err(INVALID),
            }
            previous = Some(o.block);
        }
        self.illustrations.origins = origins;
        Ok(())
    }

    pub fn load_plate_asset(&mut self, id: &str, data: Vec<u8>) -> Result<(), LayoutError> {
        if self.can_restore()
            || self.contents
            || self.plate_asset(id).is_some()
            || data.len() > MAX_IMAGE
            || id != format!("{:x}", Sha256::digest(&data))
        {
            return Err(INVALID);
        }
        self.illustrations.check_budget(data.len())?;
        let image = Asset::decode(&data, true)?;
        self.illustrations.assets.insert(
            id.into(),
            Arc::new(Asset {
                jpeg: data,
                width: image.width(),
                height: image.height(),
            }),
        );
        Ok(())
    }

    pub fn load_plates(&mut self, plates: Vec<Plate>) -> Result<(), LayoutError> {
        if self.can_restore()
            || !self.plates().is_empty()
            || self.contents
            || plates.len() > MAX_PLATES
            || plates
                .windows(2)
                .any(|w| w[0].anchor.block >= w[1].anchor.block)
        {
            return Err(INVALID);
        }
        for p in &plates {
            let r = p.anchor;
            let text = &self
                .source_document()
                .blocks
                .get(r.block)
                .ok_or(INVALID)?
                .text;
            let boundary =
                |i| GraphemeCursor::new(i, text.len(), true).is_boundary(text, 0) == Ok(true);
            if r.start >= r.end
                || text.get(r.start..r.end).is_none()
                || !boundary(r.start)
                || !boundary(r.end)
                || p.columns > 16
                || !valid_label(&p.caption, 32)
                || self.plate_asset(&p.asset).is_none()
            {
                return Err(INVALID);
            }
        }
        self.illustrations.plates = plates;
        self.reset_pagination();
        Ok(())
    }

    pub fn set_folio(
        &mut self,
        range: SourceRange,
        expected: &str,
        folio: Option<Folio>,
    ) -> Result<(), LayoutError> {
        self.check_selection(range, expected)?;
        let old = self.origin(range.block).cloned();
        if folio.as_ref().is_some_and(|f| !valid_folio(f))
            || old.as_ref().and_then(|o| o.folio.as_ref()) == folio.as_ref()
        {
            return Err(INVALID);
        }
        self.illustrations.label(range.block, folio);
        self.edits.corrections.push(Correction::Illustration(
            range,
            Change::Folio(range.block, old),
        ));
        Ok(())
    }

    /// None removes; an omitted image retains the existing asset and anchor.
    pub fn set_plate(
        &mut self,
        range: SourceRange,
        expected: &str,
        spec: Option<(u16, String, Option<&[u8]>)>,
    ) -> Result<(), LayoutError> {
        self.check_selection(range, expected)?;
        let old = self.plate(range.block).cloned();
        let next = if let Some((columns, caption, image)) = spec {
            if columns > 16
                || !valid_label(&caption, 32)
                || (old.is_none() && self.plates().len() >= MAX_PLATES)
            {
                return Err(INVALID);
            }
            let asset = match image {
                None => old.as_ref().ok_or(INVALID)?.asset.clone(),
                Some(data) => {
                    let asset = Asset::prepare(data)?;
                    let id = format!("{:x}", Sha256::digest(&asset.jpeg));
                    if !self.illustrations.assets.contains_key(&id) {
                        self.illustrations.check_budget(asset.jpeg.len())?;
                        self.illustrations
                            .assets
                            .insert(id.clone(), Arc::new(asset));
                    }
                    id
                }
            };
            Some(Plate {
                anchor: old.as_ref().map_or(range, |p| p.anchor),
                columns,
                caption,
                asset,
            })
        } else {
            None
        };
        if old == next {
            return Err(INVALID);
        }
        self.illustrations.put(range.block, next);
        self.edits.corrections.push(Correction::Illustration(
            range,
            Change::Plate(range.block, old),
        ));
        self.reset_pagination();
        Ok(())
    }
}

impl Illustrations {
    fn check_budget(&self, bytes: usize) -> Result<(), LayoutError> {
        if bytes > MAX_IMAGE
            || self.assets.len() >= MAX_PLATES
            || self.assets.values().map(|a| a.jpeg.len()).sum::<usize>() + bytes > MAX_TOTAL
        {
            return Err(LayoutError::ImageLimit);
        }
        Ok(())
    }

    fn put(&mut self, block: usize, plate: Option<Plate>) {
        let i = self.plates.partition_point(|p| p.anchor.block < block);
        if self.plates.get(i).is_some_and(|p| p.anchor.block == block) {
            self.plates.remove(i);
        }
        if let Some(plate) = plate {
            self.plates.insert(i, plate);
        }
    }

    fn label(&mut self, block: usize, folio: Option<Folio>) {
        let i = self.origins.partition_point(|o| o.block < block);
        if let Some(origin) = self.origins.get(i).filter(|o| o.block == block) {
            if let Some(index) = origin.scan {
                let digest = origin.digest.clone();
                for o in &mut self.origins {
                    if o.scan == Some(index) && o.digest == digest {
                        o.folio = folio.clone();
                    }
                }
                return;
            }
            self.origins.remove(i);
        }
        if folio.is_some() {
            self.origins.insert(
                i,
                Origin {
                    block,
                    scan: None,
                    digest: None,
                    folio,
                },
            );
        }
    }

    pub fn replace(&mut self, r: SourceRange, end: usize) -> Option<Change> {
        let p = self
            .plates
            .iter_mut()
            .find(|p| p.anchor.block == r.block && p.anchor.end > r.start)?;
        let old = p.clone();
        let a = &mut p.anchor;
        if a.start >= r.end {
            a.start = a.start - r.end + end;
        } else {
            a.start = a.start.min(r.start);
        }
        a.end = a.end.saturating_sub(r.end) + end;
        Some(Change::Plate(r.block, Some(old)))
    }

    pub fn revert(&mut self, change: Change) {
        match change {
            Change::Plate(block, old) => self.put(block, old),
            Change::Folio(block, old) => self.label(block, old.and_then(|o| o.folio)),
        }
    }

    pub fn cut(&mut self, blocks: &[(usize, Block)], cuts: &[SourceRange]) -> Removed {
        let mut removed = Removed::default();
        self.origins.retain_mut(|o| {
            let shift = blocks.partition_point(|(b, _)| *b < o.block);
            if blocks.get(shift).is_some_and(|(b, _)| *b == o.block) {
                removed.origins.push(o.clone());
                return false;
            }
            o.block -= shift;
            true
        });
        let mut shift = edit::after_cut(blocks, cuts);
        self.plates.retain_mut(|p| {
            if let Some(pos) = shift(p.anchor) {
                move_plate(p, pos);
                true
            } else {
                removed.plates.push(p.clone());
                false
            }
        });
        removed
    }

    pub fn restore(
        &mut self,
        removed: Removed,
        blocks: &[(usize, Block)],
        fragments: &[(SourcePosition, String)],
    ) {
        let mut shift = edit::after_restore(blocks, fragments);
        for o in &mut self.origins {
            o.block = shift(SourcePosition {
                block: o.block,
                byte: 0,
            })
            .block;
        }
        self.origins.extend(removed.origins);
        self.origins.sort_unstable_by_key(|o| o.block);
        let mut shift = edit::after_restore(blocks, fragments);
        for p in &mut self.plates {
            let pos = shift(SourcePosition {
                block: p.anchor.block,
                byte: p.anchor.start,
            });
            move_plate(p, pos);
        }
        self.plates.extend(removed.plates);
        self.plates.sort_unstable_by_key(|p| p.anchor.block);
    }
}

fn move_plate(p: &mut Plate, pos: SourcePosition) {
    let a = &mut p.anchor;
    a.block = pos.block;
    a.end = pos.byte + (a.end - a.start);
    a.start = pos.byte;
}

#[cfg(test)]
mod tests {
    use super::*;
    use moye_model::{Document, LayoutOptions};

    fn book() -> LayoutSession {
        LayoutSession::new(
            Document {
                blocks: vec![
                    Block::paragraph("甲"),
                    Block::paragraph("乙𠀀圖"),
                    Block::paragraph("丙"),
                ],
                ..Default::default()
            },
            LayoutOptions::default(),
        )
        .unwrap()
    }

    fn image() -> Vec<u8> {
        let mut data = Cursor::new(Vec::new());
        DynamicImage::new_rgba8(48, 24)
            .write_to(&mut data, ImageFormat::Png)
            .unwrap();
        data.into_inner()
    }

    fn anchor() -> SourceRange {
        SourceRange {
            block: 1,
            start: 7,
            end: 10,
        }
    }

    #[test]
    fn local_origins_and_printed_plates_follow_cuts_replacements_and_undo() {
        let mut b = book();
        let origins: Vec<_> = (1..=2)
            .map(|block| Origin {
                block,
                digest: Some(format!("{}=", "a".repeat(43))),
                scan: Some(8),
                folio: None,
            })
            .collect();
        b.load_origins(origins.clone()).unwrap();
        assert!(!b.can_undo());
        let folio = Folio {
            volume: "三".into(),
            leaf: "十二".into(),
            verso: true,
        };
        b.set_folio(anchor(), "圖", Some(folio.clone())).unwrap();
        assert_eq!(b.origin(2).unwrap().folio, Some(folio));
        b.set_plate(anchor(), "圖", Some((3, "山川".into(), Some(&image()))))
            .unwrap();
        let old = b.plates()[0].clone();
        b.replace(
            SourceRange {
                block: 1,
                start: 0,
                end: 7,
            },
            "乙𠀀",
            "河",
        )
        .unwrap();
        assert_eq!(b.plates()[0].anchor.start, 3);
        b.replace(
            SourceRange {
                block: 1,
                start: 3,
                end: 6,
            },
            "圖",
            "輿圖",
        )
        .unwrap();
        assert_eq!(b.plates()[0].anchor.end, 9);
        b.remove(0, Some(0)).unwrap();
        assert_eq!(b.plates()[0].anchor.block, 0);
        assert_eq!(b.origin(0).unwrap().scan, Some(8));
        b.remove(0, Some(3)).unwrap();
        assert!(b.plates().is_empty());
        b.undo().unwrap();
        assert_eq!(b.plates()[0].anchor.end, 9);
        b.restore().unwrap();
        assert_eq!(b.origins(), origins);
        assert!(b.plates().is_empty());
        let bytes = b.plate_asset(&old.asset).unwrap().to_vec();
        let mut loaded = book();
        assert!(loaded.load_plates(vec![old.clone()]).is_err());
        assert!(loaded.load_plate_asset("wrong", bytes.clone()).is_err());
        loaded.load_plate_asset(&old.asset, bytes).unwrap();
        assert_eq!(loaded.plate_size(&old.asset), Some((48, 24)));
        let mut broken = old.clone();
        broken.anchor.start = 4;
        assert!(loaded.load_plates(vec![broken]).is_err());
        assert!(loaded.load_plates(vec![old.clone(), old.clone()]).is_err());
        loaded.load_plates(vec![old]).unwrap();
        assert!(!loaded.can_undo());
    }

    #[test]
    fn plate_boundaries_are_replayable_and_never_consume_text() {
        let mut b = book();
        b.set_plate(anchor(), "圖", Some((3, "山川".into(), Some(&image()))))
            .unwrap();
        for (columns, font_size) in [(11, 29.5), (3, 36.), (1, 12.), (6, 34.), (16, 24.)] {
            b.reconfigure(LayoutOptions {
                columns,
                font_size,
                half_rail: true,
                ..Default::default()
            })
            .unwrap();
            let progress = b.progress();
            b.sample_pages();
            assert_eq!(progress, b.progress());
            let text_page = b
                .locate_source(SourcePosition { block: 1, byte: 7 })
                .unwrap();
            let pages: Vec<_> = b.pages().collect();
            assert_eq!(pages, b.pages().collect::<Vec<_>>());
            assert_eq!(
                pages
                    .iter()
                    .flat_map(|p| &p.glyphs)
                    .map(|g| g.text.as_str())
                    .collect::<String>(),
                "甲乙𠀀圖丙"
            );
            assert_eq!(pages.iter().map(|p| p.plates.len()).sum::<usize>(), 1);
            let p = &pages[text_page - usize::from(columns <= 3)];
            let plate = &p.plates[0];
            assert_eq!(plate.width, 2. * plate.height);
            assert!(plate.x > plate.caption_x);
            assert_eq!(p.glyphs.is_empty(), columns <= 3);
            for g in &p.glyphs {
                if g.source.block < 1 {
                    assert!(g.x > plate.x + plate.width);
                } else {
                    assert!(g.x < plate.caption_x);
                }
            }
        }
        b.set_plate(anchor(), "圖", Some((0, "".into(), None)))
            .unwrap();
        assert!(b.page(1).unwrap().glyphs.is_empty());
        assert_eq!(b.remove(1, None), Err(LayoutError::InvalidPageRange));
        b.set_plate(anchor(), "圖", None).unwrap();
        assert!(b.printed_assets().is_empty());
        b.undo().unwrap();
        assert_eq!(b.page(1).unwrap().plates.len(), 1);
    }

    #[test]
    fn malformed_images_and_stale_marks_do_not_change_history() {
        let mut b = book();
        assert_eq!(
            b.set_plate(
                anchor(),
                "圖",
                Some((3, String::new(), Some(b"not an image")))
            ),
            Err(LayoutError::InvalidImage)
        );
        assert_eq!(
            b.set_plate(
                anchor(),
                "圖",
                Some((3, String::new(), Some(&vec![0; MAX_IMAGE + 1])))
            ),
            Err(LayoutError::ImageLimit)
        );
        assert_eq!(
            b.set_plate(anchor(), "錯", None),
            Err(LayoutError::StaleSelection)
        );
        assert!(!b.can_restore());
    }
}
