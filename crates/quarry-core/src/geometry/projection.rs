//! Orthographic first hits on the evaluated surface, independent of the viewer.
//! Project once per edit vertex and test all the requested rays in that basis.
use super::{Curve, Mesh, V3, add, check_point, dot, mul, unit};
use crate::{Location, Reference, Result};
use std::sync::Arc;

#[derive(Clone, Copy)]
struct Hit {
    depth: f32,
    normal: V3,
}

// Offsets do not change ray intersections. Keep only the hits, not the
// projected surface or its vertex buffers, between candidate evaluations.
pub(super) struct Projection {
    reference: Arc<Reference>,
    pixels: Arc<[[f32; 2]]>,
    hits: Vec<Hit>,
}

impl Projection {
    pub(super) fn cast(
        reference: Arc<Reference>,
        surface: &Mesh,
        pixels: Arc<[[f32; 2]]>,
        at: Location,
    ) -> Result<Self> {
        Curve::check_count(pixels.len(), at)?;
        let hits = first_hits(&reference, surface, &pixels, at)?;
        let hits = hits.into_iter().enumerate().map(|(i, hit)| {
            hit.ok_or_else(|| at.error(format!(
                "project_curve: control point {} ({}, {}) in reference '{}' missed the target surface",
                i + 1, pixels[i][0], pixels[i][1], reference.name
            )))
        }).collect::<Result<_>>()?;
        Ok(Self {
            reference,
            pixels,
            hits,
        })
    }

    pub(super) fn curve(&self, offsets: Option<&[f64]>, at: Location) -> Result<Curve> {
        let pixels = &self.pixels;
        if let Some(values) = offsets
            && values.len() != pixels.len()
        {
            return Err(at.error(format!(
                "expected {} depth offsets, found {}",
                pixels.len(),
                values.len()
            )));
        }
        let mut points = Vec::with_capacity(pixels.len());
        let mut normals = Vec::with_capacity(pixels.len());
        for (i, (hit, &pixel)) in self.hits.iter().zip(pixels.iter()).enumerate() {
            let offset = offsets.map_or(0., |values| values[i] as f32);
            let point = self.reference.unproject(pixel, hit.depth + offset);
            if check_point(point, at).is_err() {
                return Err(at.error(format!(
                    "project_curve: depth offset for control point {} is outside preview range",
                    i + 1
                )));
            }
            points.push(point);
            normals.push(hit.normal);
        }
        Curve::interpolate(&points, None, Some(&normals), at)
    }
}

fn first_hits(
    reference: &Reference,
    surface: &Mesh,
    pixels: &[[f32; 2]],
    at: Location,
) -> Result<Vec<Option<Hit>>> {
    let mesh = &surface.base;
    let mut projected = Vec::with_capacity(mesh.edit_count());
    for i in 0..mesh.edit_count() {
        let p = surface.position(i);
        check_point(p, at)?;
        let [u, v] = reference.project(p);
        if !u.is_finite() || !v.is_finite() {
            return Err(at.error("projected surface outside reference coordinate range"));
        }
        projected.push([u, v, -dot(p, reference.direction)]);
    }

    // Restrict each triangle to the rays in its horizontal extent. The
    // original order determines the curve and which missed point to report.
    let mut order: Vec<_> = (0..pixels.len()).collect();
    order.sort_unstable_by(|&a, &b| pixels[a][0].total_cmp(&pixels[b][0]));
    let mut hits: Vec<Option<Hit>> = vec![None; pixels.len()];
    for &triangle in mesh.indices.as_chunks::<3>().0 {
        let [a, b, c] = triangle.map(|draw| projected[mesh.edit_indices()[draw as usize] as usize]);
        let min_x = a[0].min(b[0]).min(c[0]);
        let max_x = a[0].max(b[0]).max(c[0]);
        let min_y = a[1].min(b[1]).min(c[1]);
        let max_y = a[1].max(b[1]).max(c[1]);
        let start = order.partition_point(|&i| pixels[i][0] < min_x);
        for &i in &order[start..] {
            let [u, v] = pixels[i];
            if u > max_x {
                break;
            }
            if v < min_y || v > max_y {
                continue;
            }
            let Some([x, y, z]) = barycentric(a, b, c, [u, v]) else {
                continue;
            };
            // Signed depth is positive *towards* the camera. The maximum is
            // the first intersection even if the whole target lies behind O.
            let depth = a[2] * x + b[2] * y + c[2] * z;
            if hits[i].is_some_and(|hit| hit.depth >= depth) {
                continue;
            }
            let [na, nb, nc] = triangle.map(|draw| surface.normal(draw as usize));
            let normal = add(add(mul(na, x), mul(nb, y)), mul(nc, z));
            let mut normal = unit(normal).unwrap_or_else(|| mul(reference.direction, -1.));
            if dot(normal, reference.direction) > 0. {
                normal = mul(normal, -1.);
            }
            hits[i] = Some(Hit { depth, normal });
        }
    }
    Ok(hits)
}

// Signed edge functions in f64 test both windings, including shared edges.
// Edge-on and degenerate triangles don't determine a unique intersection.
fn barycentric(a: V3, b: V3, c: V3, [u, v]: [f32; 2]) -> Option<V3> {
    let edge = |p: V3, q: V3| {
        (p[0] as f64 - u as f64) * (q[1] as f64 - v as f64)
            - (p[1] as f64 - v as f64) * (q[0] as f64 - u as f64)
    };
    let weights = [edge(b, c), edge(c, a), edge(a, b)];
    let area: f64 = weights.iter().sum();
    if area == 0. || weights.iter().any(|w| w * area < 0.) {
        return None;
    }
    Some(weights.map(|w| (w / area) as f32))
}
