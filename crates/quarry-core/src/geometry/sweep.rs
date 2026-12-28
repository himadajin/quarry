//! Sweep elliptical sections along a sampled curve. Width and thickness are
//! full diameters. A pointed end is a single vertex, never a collapsed ring.
use super::{
    Curve, DrawSize, RenderMesh, add, check_point, cross,
    curve::{STEPS, Sample},
    dot, mul, sub, unit,
};
use crate::{Location, Result};

const SIDES: u32 = 16;

impl Curve {
    pub(super) fn preview_size(&self) -> DrawSize {
        // One ring per sample and two flat caps with their own rim vertices.
        let sides = SIDES as usize;
        DrawSize {
            vertices: self.samples.len() * sides + 2 * (sides + 1),
            indices: self.samples.len() * sides * 6,
        }
    }

    pub(super) fn preview(&self, at: Location) -> Result<RenderMesh> {
        let diameter = vec![0.001; self.count];
        let mesh = self.strand(&diameter, &diameter, 0., at)?;
        debug_assert_eq!(mesh.size(), self.preview_size());
        Ok(mesh)
    }

    pub(super) fn strand(
        &self,
        widths: &[f64],
        thicknesses: &[f64],
        twist: f32,
        at: Location,
    ) -> Result<RenderMesh> {
        if widths.len() != self.count || thicknesses.len() != self.count {
            return Err(at.error(format!(
                "expected one width and thickness per control point ({} points, {} widths, {} thicknesses)",
                self.count, widths.len(), thicknesses.len()
            )));
        }
        for (i, (&w, &h)) in widths.iter().zip(thicknesses).enumerate() {
            let tip = (i == 0 || i + 1 == self.count) && w == 0. && h == 0.;
            if !tip
                && [w, h]
                    .iter()
                    .any(|&d| d as f32 <= 0. || !(d as f32).is_finite())
            {
                return Err(at.error(format!(
                    "strand control point {} needs positive finite width and thickness (both may be zero at an end)", i + 1
                )));
            }
        }
        if widths.iter().all(|&w| w == 0.) {
            return Err(at.error("strand must have at least one nonzero section"));
        }
        if !twist.is_finite() {
            return Err(at.error("strand twist out of range"));
        }

        let mut mesh = RenderMesh::default();
        let mut rings = Vec::with_capacity(self.samples.len());
        for (i, sample) in self.samples.iter().enumerate() {
            let width = diameter(widths, i);
            let height = diameter(thicknesses, i);
            let t = i as f32 / (self.samples.len() - 1) as f32;
            let ring = Ring::build(&mut mesh, sample, width, height, twist * t, at)?;
            if let Some(&previous) = rings.last() {
                ring.connect(&mut mesh, previous);
            }
            rings.push(ring);
        }
        side_normals(&mut mesh, at)?;
        let mut ids: Vec<_> = (0..mesh.vertices.len() as u32).collect();
        let mut next = ids.len() as u32;
        for i in [0, rings.len() - 1] {
            if i != 0 {
                let center = if rings[i].pointed {
                    rings[i].first
                } else {
                    mesh.vertices.len() as u32 // cap writes the center first
                };
                mesh.layout.strand_ends.push(center);
            }
            if !rings[i].pointed {
                rings[i].cap(&mut mesh, &mut ids, next, self.samples[i], i != 0);
                next += 1;
            }
        }
        mesh.set_mapping(ids).map_err(|message| at.error(message))?;
        Ok(mesh)
    }
}

// Monotone cubic interpolation. At extrema the slope is zero. Else the
// harmonic mean keeps a tapered interval within its two endpoint values.
fn diameter(values: &[f64], sample: usize) -> f32 {
    let i = sample / STEPS;
    if sample.is_multiple_of(STEPS) {
        return values[i] as f32;
    }
    let slope = |i: usize| {
        if i == 0 {
            return values[1] - values[0];
        }
        if i + 1 == values.len() {
            return values[i] - values[i - 1];
        }
        let a = values[i] - values[i - 1];
        let b = values[i + 1] - values[i];
        if a * b <= 0. {
            0.
        } else {
            2. * a * b / (a + b)
        }
    };
    let t = (sample % STEPS) as f64 / STEPS as f64;
    let blend = t * t * (3. - 2. * t);
    ((1. - blend) * values[i]
        + blend * values[i + 1]
        + t * (1. - t) * ((1. - t) * slope(i) - t * slope(i + 1))) as f32
}

#[derive(Clone, Copy)]
struct Ring {
    first: u32,
    pointed: bool,
}

impl Ring {
    fn build(
        mesh: &mut RenderMesh,
        sample: &Sample,
        width: f32,
        height: f32,
        angle: f32,
        at: Location,
    ) -> Result<Self> {
        let first = mesh.vertices.len() as u32;
        if width == 0. && height == 0. {
            mesh.vertex(sample.point, [0.; 3]);
            return Ok(Self {
                first,
                pointed: true,
            });
        }
        let normal = sample.roll(angle);
        let x = mul(cross(normal, sample.tangent), width / 2.);
        let y = mul(normal, height / 2.);
        for j in 0..SIDES {
            let (sin, cos) = (std::f32::consts::TAU * j as f32 / SIDES as f32).sin_cos();
            let p = add(sample.point, add(mul(x, cos), mul(y, sin)));
            check_point(p, at)?;
            mesh.vertex(p, [0.; 3]);
        }
        Ok(Self {
            first,
            pointed: false,
        })
    }

    fn connect(self, mesh: &mut RenderMesh, previous: Self) {
        for i in 0..SIDES {
            let j = (i + 1) % SIDES;
            let a = previous.first + if previous.pointed { 0 } else { i };
            let c = self.first + if self.pointed { 0 } else { j };
            if !previous.pointed {
                mesh.indices.extend([a, previous.first + j, c]);
            }
            if !self.pointed {
                mesh.indices.extend([a, c, self.first + i]);
            }
        }
    }

    fn cap(self, mesh: &mut RenderMesh, ids: &mut Vec<u32>, edit: u32, sample: Sample, end: bool) {
        // Keep a sharp shading boundary but share edit vertices at the rim.
        let normal = mul(sample.tangent, if end { 1. } else { -1. });
        let center = mesh.vertex(sample.point, normal);
        ids.push(edit);
        for i in 0..SIDES {
            let rim = self.first + i;
            mesh.vertex(mesh.vertices[rim as usize].position, normal);
            ids.push(rim);
            let a = center + 1 + i;
            let b = center + 1 + (i + 1) % SIDES;
            mesh.indices
                .extend(if end { [center, a, b] } else { [center, b, a] });
        }
    }
}

fn side_normals(mesh: &mut RenderMesh, at: Location) -> Result<()> {
    for &triangle in mesh.indices.as_chunks::<3>().0 {
        let [a, b, c] = triangle.map(|i| mesh.vertices[i as usize].position);
        let area = cross(sub(b, a), sub(c, a));
        if dot(area, area) == 0. {
            return Err(at.error("strand has a collapsed triangle, check path and section sizes"));
        }
        for i in triangle {
            let vertex = &mut mesh.vertices[i as usize];
            vertex.normal = add(vertex.normal, area);
        }
    }
    for v in &mut mesh.vertices {
        v.normal = unit(v.normal).ok_or_else(|| at.error("strand has an undefined normal"))?;
    }
    Ok(())
}
