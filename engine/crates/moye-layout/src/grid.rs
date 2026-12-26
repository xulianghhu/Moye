use crate::typography::PITCH;
use crate::LayoutSession;

/// The type size is a ceiling, not the distance between successive cells.
#[derive(Clone, Copy)]
pub(super) struct BodyGrid {
    pub top: f32,
    pub pitch: f32,
}

impl LayoutSession {
    /// Fixed body-cell pitch in points, excluding proportional layouts and contents.
    pub fn grid_pitch(&self) -> Option<f32> {
        let options = self.options;
        if self.contents || options.grid_rows == 0 {
            return None;
        }
        let height = 778.0 - f32::from(options.top_margin) - f32::from(options.bottom_margin);
        Some(height / f32::from(options.grid_rows))
    }
}

impl BodyGrid {
    pub fn type_size(self, size: f32) -> f32 {
        size.min(self.pitch / PITCH)
    }

    // Both lanes share a half-cell pitch. Reserve the last half even when
    // the longer lane contains an odd number of visible graphemes.
    pub fn gloss_height(self, height: f32) -> f32 {
        let halves = (height * 2.0 / self.pitch).round() as usize;
        halves.div_ceil(2) as f32 * self.pitch
    }

    // Re-anchor to the integer row so even the last cell ends at the margin.
    pub fn snap(self, y: f32) -> f32 {
        self.top + ((y - self.top) / self.pitch).round() * self.pitch
    }
}
