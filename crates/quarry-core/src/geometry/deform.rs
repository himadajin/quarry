use super::{
    Color, Mesh, Pose, RenderMesh, Shape, V3, add, check_point, cross, dot, mul, sub, transport,
    unit,
};
use crate::{Location, Result};
use std::{collections::HashMap, sync::Arc};

#[derive(Clone, PartialEq)]
pub(crate) enum Edit {
    Move(V3),
    Scale { factors: V3, pivot: V3 },
    Inflate(f32),
    Highlight(V3),
}

impl Mesh {
    pub(super) fn apply(&mut self, weights: &[f32], edit: Edit, at: Location) -> Result<()> {
        let base = &self.base;
        if let Edit::Highlight(tint) = edit {
            if weights.iter().all(|&w| w == 0.) {
                return Ok(());
            }
            let colors = base
                .edit_indices()
                .iter()
                .enumerate()
                .map(|(i, &point)| {
                    let c = self.color(i);
                    add(c, mul(sub(tint, c), weights[point as usize]))
                })
                .collect();
            self.color = Color::PerDraw(Arc::new(colors));
            return Ok(());
        }
        if matches!(edit, Edit::Inflate(k) if !k.is_finite()) {
            return Err(at.error("inflation amount out of range"));
        }
        if let Edit::Scale { factors, pivot } = edit {
            if weights.iter().all(|&w| w == 0.) {
                return Ok(());
            }
            if !factors.contains(&0.) && weights.iter().all(|&w| w == 1.) {
                return self.scale_all(factors, pivot, at);
            }
            if factors.iter().any(|&x| x < 0.) {
                return Err(at.error(
                    "negative scale requires weight 1 on every vertex and nonzero factors",
                ));
            }
        }
        // Work in the input mesh's current coordinates. The source and any
        // earlier selection on it stay immutable even across shared branches.
        let old: Vec<_> = (0..base.edit_count()).map(|i| self.position(i)).collect();
        let mut positions = old.clone();
        let mut moved = Vec::new();
        for (i, &w) in weights.iter().enumerate() {
            if w == 0. {
                continue;
            }
            let p = old[i];
            let delta = match edit {
                Edit::Move(offset) => offset,
                Edit::Scale { factors, pivot } => {
                    std::array::from_fn(|j| (p[j] - pivot[j]) * (factors[j] - 1.))
                }
                Edit::Inflate(distance) => mul(self.inflation_normal(i), distance),
                Edit::Highlight(_) => unreachable!(),
            };
            let q = add(p, mul(delta, w));
            check_point(q, at)?;
            if q != p {
                positions[i] = q;
                moved.push(i);
            }
        }
        if moved.is_empty() {
            return Ok(());
        }
        let mut normals: Vec<_> = (0..base.vertices.len()).map(|i| self.normal(i)).collect();
        update_normals(base, &old, &positions, &moved, &mut normals, self.reversed);
        self.shape = Some(Arc::new(Shape { positions, normals }));
        self.pose = Pose::identity();
        Ok(())
    }

    fn scale_all(&mut self, factors: V3, pivot: V3, at: Location) -> Result<()> {
        let mut positions = Vec::with_capacity(self.base.edit_count());
        for i in 0..self.base.edit_count() {
            let p = self.position(i);
            let q = std::array::from_fn(|j| {
                let center = f64::from(pivot[j]);
                (center + (f64::from(p[j]) - center) * f64::from(factors[j])) as f32
            });
            check_point(q, at)?;
            positions.push(q);
        }
        // Transform authored normals by the inverse transpose, including
        // points on the mirror plane whose positions didn't change.
        let mut normals = Vec::with_capacity(self.base.vertices.len());
        for i in 0..self.base.vertices.len() {
            let n = self.normal(i);
            let scaled: [f64; 3] = std::array::from_fn(|j| f64::from(n[j]) / f64::from(factors[j]));
            let length = scaled.iter().map(|x| x * x).sum::<f64>().sqrt();
            if !length.is_finite() || length == 0. {
                return Err(at.error("invalid normal after scaling"));
            }
            normals.push(scaled.map(|x| (x / length) as f32));
        }
        self.reversed ^= factors.iter().filter(|&&x| x < 0.).count() % 2 != 0;
        self.shape = Some(Arc::new(Shape { positions, normals }));
        self.pose = Pose::identity();
        Ok(())
    }

    // Angle-weight the incident corner normals so a UV split or a different
    // triangulation of a flat face doesn't bias the displacement.
    fn inflation_normal(&self, edit: usize) -> V3 {
        let mut sum = [0.; 3];
        let p = self.position(edit);
        for &corner in self.base.adjacency().at(edit) {
            let c = corner as usize;
            let start = c - c % 3;
            let edge = |n| {
                let draw = self.base.indices[start + (c + n) % 3] as usize;
                sub(self.position(self.base.edit_indices()[draw] as usize), p)
            };
            let a = edge(1);
            let b = edge(2);
            let axis = cross(a, b);
            let angle = dot(axis, axis).sqrt().atan2(dot(a, b));
            sum = add(sum, mul(self.normal(self.base.indices[c] as usize), angle));
        }
        unit(sum).unwrap_or_else(|| self.normal(self.base.layout.first_draw[edit] as usize))
    }
}

fn update_normals(
    base: &RenderMesh,
    old: &[V3],
    new: &[V3],
    moved: &[usize],
    normals: &mut [V3],
    reversed: bool,
) {
    let adjacency = base.adjacency();
    let groups = base.normal_groups();
    let triangle = |corner: u32| {
        let i = (corner / 3 * 3) as usize;
        let corners = if reversed {
            [i, i + 2, i + 1]
        } else {
            [i, i + 1, i + 2]
        };
        corners.map(|k| base.edit_indices()[base.indices[k] as usize] as usize)
    };
    // Exactly the moved vertices and their one-ring neighbors can have new
    // face normals. Include unchanged incident faces in each weighted sum.
    let mut dirty = vec![false; base.edit_count()];
    for &point in moved {
        for &corner in adjacency.at(point) {
            for edit in triangle(corner) {
                dirty[edit] = true;
            }
        }
    }
    let mut sums = HashMap::new();
    for (edit, changed) in dirty.into_iter().enumerate() {
        if !changed {
            continue;
        }
        sums.clear();
        for &corner in adjacency.at(edit) {
            let [a, b, c] = triangle(corner);
            let area = |p: &[V3]| cross(sub(p[b], p[a]), sub(p[c], p[a]));
            let group = groups[base.indices[corner as usize] as usize] as usize;
            let (from, to) = sums.entry(group).or_insert(([0.; 3], [0.; 3]));
            *from = add(*from, area(old));
            *to = add(*to, area(new));
        }
        for (&group, &(a, b)) in &sums {
            normals[group] = transport(normals[group], a, b);
        }
    }
    for (i, &group) in groups.iter().enumerate() {
        if group as usize != i {
            normals[i] = normals[group as usize];
        }
    }
}
