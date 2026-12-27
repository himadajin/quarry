//! A Mesh value is an index into an append-only graph. Only draw requests
//! tessellate primitives. Transform and paint nodes don't copy input buffers.
use crate::{Location, Result};
use std::collections::HashMap;
use std::sync::Arc;

pub(crate) type Resolver<'a> = dyn FnMut(&str) -> std::result::Result<Arc<RenderMesh>, String> + 'a;

type V3 = [f32; 3];
pub(crate) type NodeId = usize;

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
}

#[derive(Clone, Copy)]
pub(crate) enum Primitive {
    Box(V3),
    Sphere(f32),
    Cylinder(f32, f32),
}

#[derive(Clone)]
pub(crate) enum Node {
    Asset(Arc<str>),
    Source(Primitive),
    Translate(NodeId, V3),
    Rotate(NodeId, usize, f32),
    Paint(NodeId, V3),
}

#[derive(Default)]
pub(crate) struct Graph(Vec<(Node, Location)>);

impl Graph {
    pub fn push(&mut self, node: Node, at: Location) -> NodeId {
        let id = self.0.len();
        self.0.push((node, at));
        id
    }

    pub fn render(
        self,
        roots: &[NodeId],
        at: Location,
        load: &mut Resolver<'_>,
    ) -> Result<RenderMesh> {
        if roots.is_empty() {
            return Err(at.error("main returned an empty mesh list"));
        }
        let mut output = RenderMesh::default();
        let mut cache = HashMap::new();
        let mut assets = HashMap::new();
        for &root in roots {
            let mut id = root;
            let mut pose = Pose::identity();
            let mut color = None;
            loop {
                let (node, loc) = self.0[id].clone();
                match node {
                    Node::Translate(input, delta) => {
                        pose.origin = pose.point(delta);
                        id = input;
                    }
                    Node::Rotate(input, axis, angle) => {
                        pose.rotate(axis, angle);
                        id = input;
                    }
                    Node::Paint(input, tint) => {
                        color.get_or_insert(tint);
                        id = input;
                    }
                    Node::Asset(path) => {
                        let mesh = match assets.entry(path) {
                            std::collections::hash_map::Entry::Vacant(e) => {
                                let mesh = load(e.key()).map_err(|message| {
                                    loc.error(format!("{}: {message}", e.key()))
                                })?;
                                e.insert(mesh)
                            }
                            std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                        };
                        output.append(mesh, pose, color, loc)?;
                        break;
                    }
                    Node::Source(source) => {
                        // One tessellation per shared source, even if poses differ.
                        let primitive = match cache.entry(id) {
                            std::collections::hash_map::Entry::Vacant(e) => {
                                e.insert(source.build(loc)?)
                            }
                            std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                        };
                        output.append(primitive, pose, color, loc)?;
                        break;
                    }
                }
            }
        }
        Ok(output)
    }
}

// Column vectors, with the outermost transform accumulated first.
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
        let a = self.axes[j];
        let b = self.axes[k];
        self.axes[j] = std::array::from_fn(|i| cos * a[i] + sin * b[i]);
        self.axes[k] = std::array::from_fn(|i| cos * b[i] - sin * a[i]);
    }
}

impl RenderMesh {
    fn append(
        &mut self,
        part: &RenderMesh,
        pose: Pose,
        color: Option<V3>,
        at: Location,
    ) -> Result<()> {
        if self.vertices.len() + part.vertices.len() > 1_000_000 {
            return Err(at.error("preview exceeds one million vertices"));
        }
        if self.indices.len() + part.indices.len() > 6_000_000 {
            return Err(at.error("preview exceeds two million triangles"));
        }
        let base = self.vertices.len() as u32;
        for vertex in &part.vertices {
            let position = pose.point(vertex.position);
            if position.iter().any(|x| !x.is_finite() || x.abs() > 1.0e7) {
                return Err(at.error("position outside preview range"));
            }
            self.vertices.push(Vertex {
                position,
                normal: pose.direction(vertex.normal),
                color: color.unwrap_or(vertex.color),
            });
        }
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
        Ok(match self {
            Self::Box(size) => RenderMesh::cuboid(size),
            Self::Sphere(r) => RenderMesh::sphere(r),
            Self::Cylinder(r, h) => RenderMesh::cylinder(r, h),
        })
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
