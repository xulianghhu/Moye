//! Ornament geometry is separate from the text coordinates supplied by layout.

use crate::{BookLink, BookPart};
use moye_model::{Glyph, LayoutOptions, Page};

pub(super) type Point = (f32, f32);

pub(super) struct Frame {
    pub rules: Vec<(Point, Point, f32)>,
    pub fish: Vec<[Point; 5]>,
}

impl Frame {
    pub fn neighbors(&self, page: &Page, has_next: bool) -> Vec<BookLink> {
        let targets = [
            page.index.checked_sub(1),
            has_next.then_some(page.index + 1),
        ];
        self.fish
            .iter()
            .zip(targets)
            .filter_map(|(fish, index)| {
                let (x1, y1) = fish[0];
                let (x2, y2) = (fish[1].0, fish[3].1);
                let x = x1.min(x2).max(0.0);
                Some(BookLink {
                    x,
                    y: y1.min(y2),
                    width: x1.max(x2).min(page.width) - x,
                    height: (y2 - y1).abs(),
                    part: BookPart::Body,
                    index: index?,
                })
            })
            .collect()
    }
}

pub(super) fn frame(page: &Page, options: LayoutOptions, verso: bool, part: BookPart) -> Frame {
    // Half-rail pages cut the frame on the spine axis. Only rules are reflected.
    let x = |v: f32| match (options.half_rail, verso) {
        (false, _) => v,
        (true, false) => v - 49.75,
        _ => page.width + 49.75 - v,
    };
    let mut rules = Vec::with_capacity(8 + usize::from(options.columns));
    // The printed contents has fixed folio and link rectangles in edition v1.
    let (top, bottom) = if part == BookPart::Body {
        (
            f32::from(options.top_margin) - 9.0,
            page.height - f32::from(options.bottom_margin) + 9.0,
        )
    } else {
        (56.0, page.height - 56.0)
    };
    for (left, outset, weight) in [(21.5, 5.0, 3.0), (26.5, 0.0, 1.0)] {
        if options.single_frame && outset != 0.0 {
            continue;
        }
        let (a, b) = (x(left), x(page.width - left));
        let (top, bottom) = (top - outset, bottom + outset);
        rules.extend([
            ((a, top), (b, top), weight),
            ((a, bottom), (b, bottom), weight),
            ((a, top), (a, bottom), weight),
            ((b, top), (b, bottom), weight),
        ]);
    }
    let width = (page.width - 99.0) / f32::from(options.columns);
    for i in 0..options.columns {
        let v = x(72.5 + width * f32::from(i));
        rules.push(((v, top), (v, bottom), 0.45));
    }
    let fish = |y: f32, sign: f32| {
        [
            (x(27.0), y),
            (x(72.5), y),
            (x(72.5), y + 9.0 * sign),
            (x(49.75), y + 24.0 * sign),
            (x(27.0), y + 9.0 * sign),
        ]
    };
    Frame {
        rules,
        fish: if options.hide_fishtails {
            Vec::new()
        } else {
            vec![fish(155.5, 1.0), fish(page.height - 155.5, -1.0)]
        },
    }
}

pub(super) fn name_line(g: &Glyph) -> (Point, Point) {
    // Leave an existing title or book wave on the left.
    let x = g.x + if g.wave { 0.53 } else { -0.53 } * g.font_size;
    ((x, g.y), (x, g.y + g.advance))
}

pub(super) fn wave(g: &Glyph) -> impl Iterator<Item = [Point; 4]> {
    let x = g.x - g.font_size * 0.554;
    let count = (4.0 * g.advance / g.font_size).round().max(1.0) as usize;
    let step = g.advance / count as f32;
    let size = g.font_size;
    let top = g.y;
    (0..count).map(move |i| {
        let y = top + i as f32 * step;
        let cx = x + if i % 2 == 0 { 1.0 } else { -1.0 } * 0.064 * size * 2.0 / 3.0;
        [
            (x, y),
            (cx, y + step / 3.0),
            (cx, y + step * 2.0 / 3.0),
            (x, y + step),
        ]
    })
}
