//! Calibrated orthographic views. Coordinates refer to the original image's
//! top-left corner, irrespective of the viewer's zoom, crop or pixel density.
use crate::{Location, Result};
use std::sync::Arc;

#[derive(Debug, PartialEq)]
pub struct Reference {
    pub name: Arc<str>,
    pub path: Arc<str>,
    pub at: Location,
    pub direction: [f32; 3],
    pub right: [f32; 3],
    pub up: [f32; 3],
    pub origin: [f32; 2],
    /// Metres per source pixel.
    pub scale: f32,
}

impl Reference {
    pub(crate) fn new(
        path: Arc<str>,
        direction: [f32; 3],
        origin: [f32; 2],
        scale: f32,
        name: Option<Arc<str>>,
        at: Location,
    ) -> Result<Self> {
        let name = name.unwrap_or_else(|| {
            let file = path.rsplit('/').next().unwrap();
            file.rsplit_once('.').map_or(file, |(stem, _)| stem).into()
        });
        if name.trim().is_empty() || name.chars().any(char::is_control) || name.len() > 128 {
            return Err(at.error("expected a non-empty reference name (at most 128 bytes)"));
        }
        if name.contains(',') || name.trim() != name.as_ref() {
            return Err(at.error(
                "reference names cannot contain commas or surrounding whitespace. Specify name: \"front\"",
            ));
        }
        if !scale.is_finite() || scale <= 0. {
            return Err(at.error("reference scale must be a positive finite length per pixel"));
        }
        let [x, y, z] = direction.map(f64::from);
        let horizontal = x.hypot(z);
        if horizontal == 0. {
            return Err(at.error("reference direction must be nonzero and not parallel to Y"));
        }
        let length = horizontal.hypot(y);
        let direction = [x / length, y / length, z / length];
        // R = normalize(D × +Y), U = R × D. This also fixes the roll for oblique views.
        let right = [-z / horizontal, 0., x / horizontal];
        let up = [
            -right[2] * direction[1],
            horizontal / length,
            right[0] * direction[1],
        ];
        Ok(Self {
            path,
            name,
            at,
            origin,
            scale,
            direction: direction.map(|v| v as f32),
            right: right.map(|v| v as f32),
            up: up.map(|v| v as f32),
        })
    }

    pub fn project(&self, point: [f32; 3]) -> [f32; 2] {
        let dot = |v: [f32; 3]| v[0] * point[0] + v[1] * point[1] + v[2] * point[2];
        [
            self.origin[0] + dot(self.right) / self.scale,
            self.origin[1] - dot(self.up) / self.scale,
        ]
    }

    /// Signed displacement from the origin plane, positive toward the camera.
    pub fn unproject(&self, pixel: [f32; 2], depth: f32) -> [f32; 3] {
        let x = (pixel[0] - self.origin[0]) * self.scale;
        let y = (self.origin[1] - pixel[1]) * self.scale;
        std::array::from_fn(|i| self.right[i] * x + self.up[i] * y - self.direction[i] * depth)
    }
}
