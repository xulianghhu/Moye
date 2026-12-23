use super::content::Run;
use super::{trim, ImportError, Result, MAX_BLOCKS};

// Both TJ adjustments and absolute positioning can encode a word space.
// Ignore kerning and never duplicate a space already present in the text.
pub(super) fn word_gap(left: &str, right: &str, gap: f32, space: f32) -> bool {
    if gap <= 0. || gap < space * 0.6 {
        return false;
    }
    let western = |c: char| c <= '\u{024f}' && !c.is_whitespace();
    left.ends_with(western) && right.starts_with(western)
}

fn upright(run: &Run) -> bool {
    let mut chars = run.text.chars();
    !run.vertical
        && matches!(
            chars.next(),
            Some(
                '\u{2e80}'..='\u{30ff}'
                | '\u{3400}'..='\u{9fff}'
                | '\u{f900}'..='\u{faff}'
                | '\u{ff01}'..='\u{ff60}'
                | '\u{20000}'..='\u{323af}',
            )
        )
        && chars.all(|c| matches!(c, '\u{fe00}'..='\u{fe0f}' | '\u{e0100}'..='\u{e01ef}'))
}

fn downward(a: &Run, b: &Run) -> bool {
    let size = a.size.max(b.size);
    size > 0.
        && (a.size - b.size).abs() < size * 0.2
        && (a.x - b.x).abs() < size * 0.15
        && (0.6..=2.).contains(&((a.y - b.y) / size))
        && upright(a)
        && upright(b)
}

fn same_line(base: &Run, next: &Run) -> bool {
    if base.vertical != next.vertical {
        return false;
    }
    if base.vertical {
        return (base.x - next.x).abs() <= base.size * 0.25;
    }
    let large = base.size.max(next.size);
    let small = base.size.min(next.size);
    let dy = (base.y - next.y).abs();
    // Smaller superscripts may be drawn before their base in page order.
    dy <= large * 0.25 || (small <= large * 0.8 && dy <= large * 0.6)
}

fn join(row: &mut [Run]) -> String {
    if row[0].vertical {
        row.sort_by(|a, b| b.y.total_cmp(&a.y));
    } else {
        row.sort_by(|a, b| a.x.total_cmp(&b.x));
    }
    let mut text = std::mem::take(&mut row[0].text);
    for pair in row.windows(2) {
        let (prev, next) = (&pair[0], &pair[1]);
        if !prev.vertical
            && (prev.y - next.y).abs() <= prev.size * 0.25
            && prev
                .end_x
                .is_some_and(|end| word_gap(&text, &next.text, next.x - end, prev.space))
        {
            text.push(' ');
        }
        text.push_str(&next.text);
    }
    text
}

pub(super) fn order(mut runs: Vec<Run>) -> Result<Vec<String>> {
    // Some writers use a horizontal font and position each upright glyph
    // separately. Require a downward sequence in the original paint order.
    for group in runs.chunk_by_mut(downward) {
        if group.len() >= 3 {
            for run in group {
                run.vertical = true;
            }
        }
    }
    // Keep columns together between a horizontal running head and footer.
    let top = runs
        .iter()
        .filter(|r| r.vertical)
        .map(|r| r.y)
        .fold(f32::NEG_INFINITY, f32::max);
    let height = |r: &Run| if r.vertical { top } else { r.y };
    runs.sort_by(|a, b| {
        height(b)
            .total_cmp(&height(a))
            .then_with(|| a.vertical.cmp(&b.vertical))
            .then_with(|| {
                if a.vertical {
                    b.x.total_cmp(&a.x)
                } else {
                    a.x.total_cmp(&b.x)
                }
            })
    });
    let mut lines = Vec::new();
    let mut rest = &mut runs[..];
    while let Some(mut base) = rest.first() {
        let mut len = 1;
        for run in &rest[1..] {
            if !same_line(base, run) {
                break;
            }
            if run.size > base.size {
                base = run;
            }
            len += 1;
        }
        let (row, tail) = rest.split_at_mut(len);
        for line in join(row).lines().map(trim).filter(|s| !s.is_empty()) {
            if lines.len() >= MAX_BLOCKS {
                return Err(ImportError::TooLarge);
            }
            lines.push(line.to_owned());
        }
        rest = tail;
    }
    Ok(lines)
}
