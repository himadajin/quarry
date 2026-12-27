//! Mesh, Curve and Selection handles point into the same append-only DAG. Evaluate
//! reachable nodes in insertion order and release values after their last use.
use super::{Curve, Edit, Mesh, Primitive, RenderMesh, Resolver, Selection, Selector, V3};
use crate::{Location, Reference, Result};
use std::{collections::HashMap, sync::Arc};

pub(crate) type NodeId = usize;

pub(crate) enum Node {
    Asset(Arc<str>),
    Source(Primitive),
    Curve(Arc<[V3]>, Option<V3>),
    ProjectCurve {
        reference: Arc<Reference>,
        surface: NodeId,
        pixels: Arc<[[f32; 2]]>,
        offsets: Option<Arc<[f64]>>,
    },
    Strand {
        path: NodeId,
        widths: Arc<[f64]>,
        thicknesses: Arc<[f64]>,
        twist: f32,
    },
    Translate(NodeId, V3),
    Rotate(NodeId, usize, f32),
    Paint(NodeId, V3),
    Select(NodeId, Selector),
    Invert(NodeId),
    Gain(NodeId, f32),
    Combine(NodeId, char, NodeId),
    Edit(NodeId, NodeId, Edit),
}

impl Node {
    fn visit_inputs(&self, mut visit: impl FnMut(NodeId)) {
        match *self {
            Self::Source(_) | Self::Asset(_) | Self::Curve(..) => {}
            Self::ProjectCurve { surface: m, .. }
            | Self::Strand { path: m, .. }
            | Self::Translate(m, _)
            | Self::Rotate(m, _, _)
            | Self::Paint(m, _)
            | Self::Select(m, _)
            | Self::Invert(m)
            | Self::Gain(m, _) => visit(m),
            Self::Combine(a, _, b) | Self::Edit(a, b, _) => {
                visit(a);
                visit(b);
            }
        }
    }
}

#[derive(Clone)]
enum Value {
    Mesh(Mesh),
    Curve(Arc<Curve>),
    Selection(Selection),
}

impl Value {
    fn mesh(self) -> Mesh {
        let Self::Mesh(m) = self else {
            unreachable!("checked mesh input")
        };
        m
    }

    fn selection(self) -> Selection {
        let Self::Selection(s) = self else {
            unreachable!("checked selection input")
        };
        s
    }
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
            return Err(at.error("main returned an empty geometry list"));
        }
        let mut uses = vec![0usize; self.0.len()];
        for &root in roots {
            uses[root] += 1;
        }
        for (id, (node, _)) in self.0.iter().enumerate().rev() {
            if uses[id] != 0 {
                node.visit_inputs(|input| uses[input] += 1);
            }
        }

        let mut values: Vec<Option<Value>> = vec![None; self.0.len()];
        let mut assets = HashMap::new();
        for (id, (node, loc)) in self.0.into_iter().enumerate() {
            if uses[id] == 0 {
                continue;
            }
            let mut take = |i: NodeId| {
                uses[i] -= 1;
                if uses[i] == 0 {
                    values[i].take()
                } else {
                    values[i].clone()
                }
                .expect("inputs precede their consumers")
            };
            let result = match node {
                Node::Source(primitive) => {
                    Value::Mesh(Mesh::new(id, Arc::new(primitive.build(loc)?)))
                }
                Node::Curve(points, normal) => {
                    Value::Curve(Arc::new(Curve::new(&points, normal, loc)?))
                }
                Node::ProjectCurve {
                    reference,
                    surface,
                    pixels,
                    offsets,
                } => {
                    let mesh = take(surface).mesh();
                    let curve =
                        Curve::project(&reference, &mesh, &pixels, offsets.as_deref(), loc)?;
                    Value::Curve(Arc::new(curve))
                }
                Node::Strand {
                    path,
                    widths,
                    thicknesses,
                    twist,
                } => {
                    let Value::Curve(curve) = take(path) else {
                        unreachable!("checked curve input")
                    };
                    let strand = curve.strand(&widths, &thicknesses, twist, loc)?;
                    Value::Mesh(Mesh::new(id, Arc::new(strand)))
                }
                Node::Asset(path) => {
                    let base = match assets.entry(path) {
                        std::collections::hash_map::Entry::Vacant(e) => {
                            let asset = load(e.key())
                                .map_err(|message| loc.error(format!("{}: {message}", e.key())))?;
                            e.insert(Mesh::new(id, asset))
                        }
                        std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                    };
                    Value::Mesh(base.clone())
                }
                Node::Translate(input, delta) => {
                    let mut mesh = take(input).mesh();
                    mesh.pose.origin = super::add(mesh.pose.origin, delta);
                    Value::Mesh(mesh)
                }
                Node::Rotate(input, axis, angle) => {
                    let mut mesh = take(input).mesh();
                    mesh.pose.rotate(axis, angle);
                    Value::Mesh(mesh)
                }
                Node::Paint(input, tint) => {
                    let mut mesh = take(input).mesh();
                    mesh.color = super::Color::Uniform(tint);
                    Value::Mesh(mesh)
                }
                Node::Select(input, selector) => {
                    Value::Selection(Selection::new(&take(input).mesh(), selector, loc)?)
                }
                Node::Invert(input) => Value::Selection(take(input).selection().map(|w| 1. - w)),
                Node::Gain(input, k) => {
                    if !k.is_finite() {
                        return Err(loc.error("selection multiplier out of range"));
                    }
                    Value::Selection(take(input).selection().map(|w| (w * k).clamp(0., 1.)))
                }
                Node::Combine(a, op, b) => {
                    Value::Selection(take(a).selection().combine(op, &take(b).selection(), loc)?)
                }
                Node::Edit(input, region, operation) => {
                    let mut mesh = take(input).mesh();
                    let selection = take(region).selection();
                    selection.check(mesh.topology, loc)?;
                    mesh.apply(&selection.weights, operation, loc)?;
                    Value::Mesh(mesh)
                }
            };
            values[id] = Some(result);
        }

        let mut output = RenderMesh::default();
        for &root in roots {
            // A list can repeat a curve. Tessellate its preview just once.
            let result = values[root].as_mut().expect("evaluated root");
            if let Value::Curve(curve) = result {
                *result = Value::Mesh(Mesh::new(root, Arc::new(curve.preview(at)?)));
            }
            let Value::Mesh(mesh) = result else {
                unreachable!("checked main result")
            };
            output.append(mesh, at)?;
            uses[root] -= 1;
            if uses[root] == 0 {
                values[root] = None;
            }
        }
        Ok(output)
    }
}
