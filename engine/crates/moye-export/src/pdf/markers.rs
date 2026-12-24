use crate::{ExportError, Result};
use skrifa::raw::TableProvider;
use skrifa::FontRef;
use write_fonts::from_obj::ToOwnedTable;
use write_fonts::tables::{
    glyf::{Anchor, Bbox, Component, ComponentFlags, CompositeGlyph, Transform},
    head::Head,
    hhea::Hhea,
    hmtx::{Hmtx, LongMetric},
    loca::Loca,
    maxp::Maxp,
};
use write_fonts::types::{F2Dot14, FWord, GlyphId16, Tag, UfWord};
use write_fonts::{dump_table, FontBuilder};

// InkLeaf is pre-rotated. For the few glyphs used on horizontal baselines
// append a rotated component referencing the original subset outline. Only
// their PDF CIDs point here; the vertical glyphs and Unicode cmap stay intact.
pub(super) fn append(
    font: FontRef<'_>,
    name: &'static str,
    markers: &[(u16, f32)],
) -> Result<Vec<u8>> {
    let invalid = || ExportError::InvalidFont(name);
    let read = |_| invalid();
    let mut head: Head = font.head().map_err(read)?.to_owned_table();
    let mut maxp: Maxp = font.maxp().map_err(read)?.to_owned_table();
    let mut hhea: Hhea = font.hhea().map_err(read)?.to_owned_table();
    let mut hmtx: Hmtx = font.hmtx().map_err(read)?.to_owned_table();
    let glyphs = font.glyf().map_err(read)?;
    let loca = font.loca(None).map_err(read)?;
    let mut offsets = (0..=usize::from(maxp.num_glyphs))
        .map(|i| loca.get_raw(i).ok_or_else(invalid))
        .collect::<Result<Vec<_>>>()?;
    let end = *offsets.last().ok_or_else(invalid)? as usize;
    let mut data = glyphs
        .offset_data()
        .as_bytes()
        .get(..end)
        .ok_or_else(invalid)?
        .to_vec();
    // The short entries at the end of hmtx share the last long advance.
    let last = hmtx.h_metrics.last().ok_or_else(invalid)?.advance;
    hmtx.h_metrics.extend(
        hmtx.left_side_bearings
            .drain(..)
            .map(|lsb| LongMetric::new(last, lsb)),
    );
    for &(id, width) in markers {
        let advance = (width * f32::from(head.units_per_em) / 1000.).round() as u16;
        let half = i16::try_from(advance.div_ceil(2)).map_err(|_| invalid())?;
        let gid = GlyphId16::new(id);
        let base = loca
            .get_glyf(gid.into(), &glyphs)
            .map_err(read)?
            .ok_or_else(invalid)?;
        let bbox = Bbox {
            x_min: half.checked_add(base.y_min()).ok_or_else(invalid)?,
            x_max: half.checked_add(base.y_max()).ok_or_else(invalid)?,
            y_min: half.checked_sub(base.x_max()).ok_or_else(invalid)?,
            y_max: half.checked_sub(base.x_min()).ok_or_else(invalid)?,
        };
        let component = Component::new(
            gid,
            Anchor::Offset { x: half, y: half },
            Transform {
                xx: F2Dot14::ZERO,
                yx: F2Dot14::NEG_ONE,
                xy: F2Dot14::ONE,
                yy: F2Dot14::ZERO,
            },
            ComponentFlags {
                unscaled_component_offset: true,
                ..Default::default()
            },
        );
        data.extend(dump_table(&CompositeGlyph::new(component, bbox)).map_err(|_| invalid())?);
        offsets.push(u32::try_from(data.len()).map_err(|_| ExportError::TooLarge)?);
        hmtx.h_metrics.push(LongMetric::new(advance, bbox.x_min));
        hhea.advance_width_max = hhea.advance_width_max.max(UfWord::new(advance));
        hhea.min_left_side_bearing = hhea.min_left_side_bearing.min(FWord::new(bbox.x_min));
        let right =
            i16::try_from(i32::from(advance) - i32::from(bbox.x_max)).map_err(|_| invalid())?;
        hhea.min_right_side_bearing = hhea.min_right_side_bearing.min(FWord::new(right));
        hhea.x_max_extent = hhea.x_max_extent.max(FWord::new(bbox.x_max));
        head.x_min = head.x_min.min(bbox.x_min);
        head.x_max = head.x_max.max(bbox.x_max);
        head.y_min = head.y_min.min(bbox.y_min);
        head.y_max = head.y_max.max(bbox.y_max);
    }
    let loca = Loca::new(offsets);
    head.index_to_loc_format = loca.format() as i16;
    maxp.num_glyphs = u16::try_from(hmtx.h_metrics.len()).map_err(|_| ExportError::TooLarge)?;
    maxp.max_composite_points = maxp.max_composite_points.max(maxp.max_points);
    maxp.max_composite_contours = maxp.max_composite_contours.max(maxp.max_contours);
    maxp.max_component_elements = maxp.max_component_elements.max(Some(1));
    maxp.max_component_depth = Some(
        maxp.max_component_depth
            .and_then(|n| n.checked_add(1))
            .ok_or_else(invalid)?,
    );
    hhea.number_of_h_metrics = maxp.num_glyphs;
    let mut builder = FontBuilder::new();
    let write = |_| invalid();
    builder
        .add_table(&head)
        .map_err(write)?
        .add_table(&maxp)
        .map_err(write)?
        .add_table(&hhea)
        .map_err(write)?
        .add_table(&hmtx)
        .map_err(write)?
        .add_table(&loca)
        .map_err(write)?
        .add_raw(Tag::new(b"glyf"), data)
        .copy_missing_tables(font);
    Ok(builder.build())
}

#[test]
fn horizontal_bracket_keeps_the_ink_of_the_vertical_glyph() {
    use skrifa::instance::{LocationRef, Size};
    use skrifa::outline::{pen::PathElement, DrawSettings};
    use skrifa::{GlyphId, MetadataProvider};

    fn points(font: &FontRef, id: GlyphId) -> Vec<(f32, f32)> {
        let mut path = Vec::new();
        font.outline_glyphs()
            .get(id)
            .unwrap()
            .draw(
                DrawSettings::unhinted(Size::unscaled(), LocationRef::default()),
                &mut path,
            )
            .unwrap();
        path.into_iter()
            .filter_map(|element| match element {
                PathElement::MoveTo { x, y }
                | PathElement::LineTo { x, y }
                | PathElement::QuadTo { x, y, .. }
                | PathElement::CurveTo { x, y, .. } => Some((x, y)),
                PathElement::Close => None,
            })
            .collect()
    }

    let original =
        FontRef::new(include_bytes!("../../../../../resources/fonts/InkWood.ttf")).unwrap();
    let id = original.charmap().map('〔').unwrap();
    let vertical = points(&original, id);
    let next = original.maxp().unwrap().num_glyphs();
    let bytes = append(original, "InkWood", &[(id.to_u32() as u16, 1000.)]).unwrap();
    let font = FontRef::new(&bytes).unwrap();
    assert_eq!(font.charmap().map('〔'), Some(id));
    assert_eq!(points(&font, id), vertical);
    let upright = points(&font, GlyphId::new(u32::from(next)));
    assert!(!vertical.is_empty());
    assert_eq!(vertical.len(), upright.len());
    let half = f32::from(font.head().unwrap().units_per_em()) / 2.;
    for ((x, y), (u, v)) in vertical.into_iter().zip(upright) {
        assert_eq!((y, -x), (u - half, v - half));
    }
}
