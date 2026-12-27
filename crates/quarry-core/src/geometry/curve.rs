//! A sampled, open centripetal Catmull–Rom curve. Each control point is a
//! sample, so moving a tip never requires extrapolation or a nearest-point fit.
use super::{V3, add, check_point, cross, dot, mul, sub, transport, unit};
use crate::{Location, Result};

pub(super) const STEPS: usize = 12;

pub(super) struct Curve {
    pub(super) samples: Vec<Sample>,
    pub(super) count: usize,
}

#[derive(Clone, Copy)]
pub(super) struct Sample {
    pub(super) point: V3,
    pub(super) tangent: V3,
    pub(super) normal: V3,
}

impl Sample {
    pub(super) fn roll(&self, angle: f32) -> V3 {
        let (sin, cos) = angle.sin_cos();
        add(
            mul(self.normal, cos),
            mul(cross(self.tangent, self.normal), sin),
        )
    }
}

impl Curve {
    pub(super) fn check_count(count: usize, at: Location) -> Result<()> {
        if !(2..=4096).contains(&count) {
            return Err(at.error(format!(
                "expected 2 to 4096 curve control points, found {count}"
            )));
        }
        Ok(())
    }

    pub(super) fn new(points: &[V3], normal: Option<V3>, at: Location) -> Result<Self> {
        Self::interpolate(points, normal, None, at)
    }

    pub(super) fn interpolate(
        points: &[V3],
        normal: Option<V3>,
        guides: Option<&[V3]>,
        at: Location,
    ) -> Result<Self> {
        Self::check_count(points.len(), at)?;
        for &point in points {
            check_point(point, at)?;
        }
        // Knot intervals are the square roots of chord lengths. Use one-sided
        // derivatives at the ends and the nonuniform Catmull–Rom rule inside.
        let mut intervals = Vec::with_capacity(points.len() - 1);
        let mut slopes = Vec::with_capacity(points.len() - 1);
        for (i, pair) in points.windows(2).enumerate() {
            let edge = sub(pair[1], pair[0]);
            let h = dot(edge, edge).sqrt().sqrt();
            if h == 0. {
                return Err(at.error(format!(
                    "curve control points {} and {} coincide",
                    i + 1,
                    i + 2
                )));
            }
            intervals.push(h);
            slopes.push(mul(edge, h.recip()));
        }
        let derivative = |i: usize| {
            if i == 0 {
                slopes[0]
            } else if i == slopes.len() {
                slopes[i - 1]
            } else {
                let (a, b) = (intervals[i - 1], intervals[i]);
                mul(
                    add(mul(slopes[i - 1], b), mul(slopes[i], a)),
                    (a + b).recip(),
                )
            }
        };
        let tangent = unit(slopes[0]).ok_or_else(|| at.error("undefined initial curve tangent"))?;
        let normal = match normal {
            Some(n) => perpendicular(n, tangent).ok_or_else(|| {
                at.error("curve normal must be nonzero and not parallel to the first segment")
            })?,
            None => guides
                .and_then(|g| perpendicular(g[0], tangent))
                .or_else(|| perpendicular([0., 0., 1.], tangent))
                .or_else(|| perpendicular([0., 1., 0.], tangent))
                .ok_or_else(|| at.error("undefined initial curve normal"))?,
        };
        let mut samples = Vec::with_capacity(intervals.len() * STEPS + 1);
        samples.push(Sample {
            point: points[0],
            tangent,
            normal,
        });
        for (i, &h) in intervals.iter().enumerate() {
            let (a, b) = (points[i], points[i + 1]);
            let (m0, m1) = (mul(derivative(i), h), mul(derivative(i + 1), h));
            let start = samples.len();
            for j in 1..=STEPS {
                let t = j as f32 / STEPS as f32;
                let (point, d) = if j == STEPS {
                    (b, m1)
                } else {
                    hermite(a, b, m0, m1, t)
                };
                check_point(point, at)?;
                let previous = samples.last().unwrap();
                let Some(tangent) = unit(d).filter(|&v| dot(previous.tangent, v) > -0.99999) else {
                    return Err(at.error(format!(
                        "curve reverses direction near control point {}",
                        i + 2
                    )));
                };
                let normal = transport(previous.normal, previous.tangent, tangent);
                samples.push(Sample {
                    point,
                    tangent,
                    normal,
                });
            }
            // Parallel transport is well defined even along straight intervals
            // and inflections. Follow a surface's normal by distributing the
            // remaining roll along this interval, with no abrupt half turns.
            let last = *samples.last().unwrap();
            if let Some(mut target) = guides.and_then(|g| perpendicular(g[i + 1], last.tangent)) {
                if dot(last.normal, target) < 0. {
                    target = mul(target, -1.);
                }
                let angle =
                    dot(last.tangent, cross(last.normal, target)).atan2(dot(last.normal, target));
                for (j, sample) in samples[start..].iter_mut().enumerate() {
                    let t = (j + 1) as f32 / STEPS as f32;
                    sample.normal = sample.roll(angle * t * t * (3. - 2. * t));
                }
            }
        }
        Ok(Self {
            samples,
            count: points.len(),
        })
    }
}

fn perpendicular(v: V3, tangent: V3) -> Option<V3> {
    let v = unit(v)?;
    let side = cross(v, tangent);
    if dot(side, side) <= 1.0e-10 {
        return None;
    }
    unit(cross(tangent, side))
}

fn hermite(a: V3, b: V3, m0: V3, m1: V3, t: f32) -> (V3, V3) {
    let chord = sub(b, a);
    let point = add(
        add(a, mul(chord, t * t * (3. - 2. * t))),
        mul(sub(mul(m0, 1. - t), mul(m1, t)), t * (1. - t)),
    );
    let derivative = add(
        mul(chord, 6. * t * (1. - t)),
        add(
            mul(m0, (1. - t) * (1. - 3. * t)),
            mul(m1, t * (3. * t - 2.)),
        ),
    );
    (point, derivative)
}
