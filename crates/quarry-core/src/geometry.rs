//! A Mesh value is an index into an append-only graph. Only draw requests
//! tessellate primitives. Transform and paint nodes don't copy input buffers.
use crate::{Location, Result};
mod deform;
mod graph;
mod selection;

pub(crate) use deform::Edit;
pub(crate) use graph::{Graph, Node, NodeId};
use selection::Selection;
pub(crate) use selection::Selector;
use std::sync::Arc;

pub(crate) type Resolver<'a> = dyn FnMut(&str) -> std::result::Result<Arc<RenderMesh>, String> + 'a;

pub(crate) type V3 = [f32; 3];

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Vertex {
    pub position: V3,
    pub normal: V3,
    pub color: V3,
}

#[derive(Default, Debug)]
pub struct RenderMesh {
    pub vertices: Vec<Vertex>,
    pub indices: Vec<u32>,
    pub(crate) layout: crate::topology::Layout,
}

#[derive(Clone, Copy)]
pub(crate) enum Primitive {
    Box(V3),
    Sphere(f32),
    Cylinder(f32, f32),
}

// The source node, not the latest deformation node, identifies the topology.
// All selections in a program are local to one graph evaluation.
#[derive(Clone, Copy, PartialEq, Eq)]
struct TopologyId(NodeId);

#[derive(Clone)]
struct Mesh {
    topology: TopologyId,
    base: Arc<RenderMesh>,
    shape: Option<Arc<Shape>>,
    pose: Pose,
    color: Color,
}

struct Shape {
    positions: Vec<V3>, // one per edit vertex
    normals: Vec<V3>,   // one per draw vertex
}

#[derive(Clone)]
enum Color {
    Original,
    Uniform(V3),
    PerDraw(Arc<Vec<V3>>),
}

impl Mesh {
    fn new(id: NodeId, base: Arc<RenderMesh>) -> Self {
        Self {
            topology: TopologyId(id),
            base,
            shape: None,
            pose: Pose::identity(),
            color: Color::Original,
        }
    }

    fn position(&self, edit: usize) -> V3 {
        let p = match &self.shape {
            Some(shape) => shape.positions[edit],
            None => self.base.vertices[self.base.layout.first_draw[edit] as usize].position,
        };
        self.pose.point(p)
    }

    fn normal(&self, draw: usize) -> V3 {
        let n = match &self.shape {
            Some(shape) => shape.normals[draw],
            None => self.base.vertices[draw].normal,
        };
        self.pose.direction(n)
    }

    fn color(&self, draw: usize) -> V3 {
        match &self.color {
            Color::Original => self.base.vertices[draw].color,
            Color::Uniform(c) => *c,
            Color::PerDraw(c) => c[draw],
        }
    }
}

fn add(a: V3, b: V3) -> V3 {
    std::array::from_fn(|i| a[i] + b[i])
}
fn sub(a: V3, b: V3) -> V3 {
    std::array::from_fn(|i| a[i] - b[i])
}
fn mul(a: V3, k: f32) -> V3 {
    a.map(|x| x * k)
}
fn dot(a: V3, b: V3) -> f32 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
fn check_point(p: V3, at: Location) -> Result<()> {
    if p.iter().any(|x| !x.is_finite() || x.abs() > 1.0e7) {
        return Err(at.error("position outside preview range"));
    }
    Ok(())
}

#[derive(Clone, Copy)]
struct Pose {
    axes: [V3; 3],
    origin: V3,
}
impl Pose {
    fn identity() -> Self {
        Self {
            axes: [[1., 0., 0.], [0., 1., 0.], [0., 0., 1.]],
            origin: [0.; 3],
        }
    }
    fn direction(self, v: V3) -> V3 {
        std::array::from_fn(|i| {
            self.axes[0][i] * v[0] + self.axes[1][i] * v[1] + self.axes[2][i] * v[2]
        })
    }
    fn point(self, v: V3) -> V3 {
        let d = self.direction(v);
        std::array::from_fn(|i| d[i] + self.origin[i])
    }
    fn rotate(&mut self, axis: usize, angle: f32) {
        let j = (axis + 1) % 3;
        let k = (axis + 2) % 3;
        let (sin, cos) = angle.sin_cos();
        // In graph order a new rotation acts on the entire incoming pose.
        for v in self.axes.iter_mut().chain([&mut self.origin]) {
            (v[j], v[k]) = (cos * v[j] - sin * v[k], sin * v[j] + cos * v[k]);
        }
    }
}

impl RenderMesh {
    fn append(&mut self, mesh: &Mesh, at: Location) -> Result<()> {
        let part = &mesh.base;
        if self.vertices.len() + part.vertices.len() > 1_000_000 {
            return Err(at.error("preview exceeds one million vertices"));
        }
        if self.indices.len() + part.indices.len() > 6_000_000 {
            return Err(at.error("preview exceeds two million triangles"));
        }
        let base = self.vertices.len() as u32;
        for (draw, &edit) in part.edit_indices().iter().enumerate() {
            let position = mesh.position(edit as usize);
            check_point(position, at)?;
            self.vertices.push(Vertex {
                position,
                normal: mesh.normal(draw),
                color: mesh.color(draw),
            });
        }
        self.layout.append(&part.layout, self.indices.len());
        self.indices.extend(part.indices.iter().map(|i| i + base));
        Ok(())
    }
}

impl Primitive {
    fn build(self, at: Location) -> Result<RenderMesh> {
        let size = match self {
            Self::Box(size) => size,
            Self::Sphere(r) => [r; 3],
            Self::Cylinder(r, h) => [r, h, r],
        };
        if size.iter().any(|x| !x.is_finite() || *x <= 0.) {
            return Err(at.error("dimensions must be positive finite lengths"));
        }
        let mut mesh = match self {
            Self::Box(size) => RenderMesh::cuboid(size),
            Self::Sphere(r) => RenderMesh::sphere(r),
            Self::Cylinder(r, h) => RenderMesh::cylinder(r, h),
        };
        let mut ids: Vec<_> = (0..mesh.vertices.len() as u32).collect();
        match self {
            // Each box corner has three independent shading normals.
            Self::Box(_) => {
                for (id, v) in ids.iter_mut().zip(&mesh.vertices) {
                    *id = v
                        .position
                        .iter()
                        .fold(0, |bits, x| bits * 2 + u32::from(x.is_sign_positive()));
                }
            }
            // Cap rims duplicate the two side rings. Only their centers are new.
            Self::Cylinder(_, _) => {
                let n = SIDES as usize;
                for side in 0..2 {
                    let start = 2 * n + side * (n + 1);
                    ids.copy_within(side * n..(side + 1) * n, start);
                    ids[start + n] = (2 * n + side) as u32;
                }
            }
            Self::Sphere(_) => {}
        }
        mesh.set_mapping(ids).map_err(|message| at.error(message))?;
        Ok(mesh)
    }
}

const SIDES: u32 = 48;

impl RenderMesh {
    fn vertex(&mut self, point: V3, normal: V3) -> u32 {
        let id = self.vertices.len() as u32;
        self.vertices.push(Vertex {
            position: point,
            normal,
            color: [0.78, 0.84, 0.93],
        });
        id
    }

    fn cuboid(size: V3) -> Self {
        let half = size.map(|s| s / 2.);
        let mut part = Self::default();
        for axis in 0..3 {
            let j = (axis + 1) % 3;
            let k = (axis + 2) % 3;
            for sign in [-1., 1.] {
                let base = part.vertices.len() as u32;
                let mut n = [0.; 3];
                n[axis] = sign;
                for (u, v) in [(-1., -1.), (1., -1.), (1., 1.), (-1., 1.)] {
                    let mut p = [0.; 3];
                    p[axis] = sign * half[axis];
                    p[j] = sign * u * half[j];
                    p[k] = v * half[k];
                    part.vertex(p, n);
                }
                part.indices
                    .extend([base, base + 1, base + 2, base, base + 2, base + 3]);
            }
        }
        part
    }

    fn ring(&mut self, radius: f32, y: f32, radial_normal: f32, vertical_normal: f32) -> u32 {
        let start = self.vertices.len() as u32;
        for i in 0..SIDES {
            let (z, x) = (std::f32::consts::TAU * i as f32 / SIDES as f32).sin_cos();
            self.vertex(
                [radius * x, y, radius * z],
                [radial_normal * x, vertical_normal, radial_normal * z],
            );
        }
        start
    }

    fn connect(&mut self, bottom: u32, top: u32) {
        for i in 0..SIDES {
            let j = (i + 1) % SIDES;
            self.indices.extend([
                bottom + i,
                top + i,
                top + j,
                bottom + i,
                top + j,
                bottom + j,
            ]);
        }
    }

    fn cap(&mut self, ring: u32, y: f32, up: f32) {
        let center = self.vertex([0., y, 0.], [0., up, 0.]);
        for i in 0..SIDES {
            let a = ring + i;
            let b = ring + (i + 1) % SIDES;
            self.indices.extend(if up > 0. {
                [center, b, a]
            } else {
                [center, a, b]
            });
        }
    }

    fn cylinder(r: f32, h: f32) -> Self {
        let mut part = Self::default();
        let lower = part.ring(r, -h / 2., 1., 0.);
        let upper = part.ring(r, h / 2., 1., 0.);
        part.connect(lower, upper);
        for up in [-1., 1.] {
            let edge = part.ring(r, up * h / 2., 0., up);
            part.cap(edge, up * h / 2., up);
        }
        part
    }

    fn sphere(r: f32) -> Self {
        let mut part = Self::default();
        let mut previous = 0;
        for row in 1..SIDES / 2 {
            let angle = std::f32::consts::PI * (row as f32 / (SIDES / 2) as f32 - 0.5);
            let (y, x) = angle.sin_cos();
            let ring = part.ring(r * x, r * y, x, y);
            if row == 1 {
                part.cap(ring, -r, -1.);
            } else {
                part.connect(previous, ring);
            }
            previous = ring;
        }
        part.cap(previous, r, 1.);
        part
    }
}
