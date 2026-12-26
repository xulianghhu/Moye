//! Annotations are ornaments, not a second copy of the selected text.
use crate::{BookPart, Fonts, Result};
use moye_layout::LayoutSession;
use moye_model::{AnnotationLayer, Ink, MarkShape, Page};
use pdf_writer::{Content, Name};
use skrifa::outline::pen::SvgPen;
use std::io::Write;

pub(super) fn layer(session: &LayoutSession, part: BookPart, page: &Page) -> AnnotationLayer {
    if part == BookPart::Body && session.annotations_visible() {
        session.annotation_layer(page)
    } else {
        AnnotationLayer::default()
    }
}

fn color(red: bool) -> &'static str {
    if red {
        "#b83224"
    } else {
        "#262421"
    }
}

pub(super) fn svg(out: &mut impl Write, layer: &AnnotationLayer, fonts: &mut Fonts) -> Result<()> {
    if layer.is_empty() {
        return Ok(());
    }
    write!(
        out,
        r#"<g class="moye-decoration moye-annotation" aria-hidden="true" pointer-events="none">"#
    )?;
    for m in &layer.marks {
        let color = color(m.ink == Ink::Vermilion);
        let (x, y, r) = (m.x, m.y, m.rx);
        match m.shape {
            MarkShape::Circle => write!(
                out,
                r#"<circle cx="{x}" cy="{y}" r="{r}" stroke="{color}" stroke-width="{}" fill="none"/>"#,
                r * 0.38
            )?,
            MarkShape::Dot => write!(out, r#"<circle cx="{x}" cy="{y}" r="{r}" fill="{color}"/>"#)?,
            MarkShape::Sideline => write!(
                out,
                r#"<path fill="{color}" d="M{x} {} L{} {y} L{x} {} L{} {y} Z"/>"#,
                y - m.ry,
                x + r,
                y + m.ry,
                x - r
            )?,
        }
    }
    let mut path = SvgPen::with_precision(2);
    for g in &layer.glyphs {
        path.clear();
        fonts.ornament(g, &mut path)?;
        write!(
            out,
            r#"<path fill="{}" transform="translate({} {}) rotate(90) scale(1 -1)" d="{path}"/>"#,
            color(g.vermilion),
            g.x,
            g.y
        )?;
    }
    write!(out, "</g>")?;
    Ok(())
}

pub(super) fn pdf(
    c: &mut Content,
    layer: &AnnotationLayer,
    h: f32,
    fonts: &mut Fonts,
) -> Result<()> {
    if layer.is_empty() {
        return Ok(());
    }
    let ink = |c: &mut Content, red| {
        let (r, g, b) = if red {
            (0.722, 0.196, 0.141)
        } else {
            (0.149, 0.141, 0.129)
        };
        c.set_fill_rgb(r, g, b).set_stroke_rgb(r, g, b);
    };
    c.begin_marked_content(Name(b"Artifact")).save_state();
    for m in &layer.marks {
        ink(c, m.ink == Ink::Vermilion);
        let (x, y, r) = (m.x, h - m.y, m.rx);
        if matches!(m.shape, MarkShape::Sideline) {
            c.move_to(x, y + m.ry)
                .line_to(x + r, y)
                .line_to(x, y - m.ry)
                .line_to(x - r, y)
                .close_path()
                .fill_nonzero();
        } else {
            let k = 0.5522848 * r;
            c.move_to(x + r, y)
                .cubic_to(x + r, y + k, x + k, y + r, x, y + r)
                .cubic_to(x - k, y + r, x - r, y + k, x - r, y)
                .cubic_to(x - r, y - k, x - k, y - r, x, y - r)
                .cubic_to(x + k, y - r, x + r, y - k, x + r, y)
                .close_path();
            if matches!(m.shape, MarkShape::Circle) {
                c.set_line_width(r * 0.38).stroke();
            } else {
                c.fill_nonzero();
            }
        }
    }
    let mut path = Vec::new();
    for g in &layer.glyphs {
        path.clear();
        fonts.ornament(g, &mut path)?;
        ink(c, g.vermilion);
        c.save_state().transform([0., -1., 1., 0., g.x, h - g.y]);
        crate::pdf::fill_path(c, &path);
        c.restore_state();
    }
    c.restore_state().end_marked_content();
    Ok(())
}
