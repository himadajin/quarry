//! A selection is a frozen field on the edit vertices of one source.
//! Coordinate changes preserve that identity, independent sources do not.
use super::{Mesh, TopologyId, V3};
use crate::{Location, Result};
use std::sync::Arc;

#[derive(Clone, PartialEq)]
pub(crate) enum Selector {
    Part(Arc<str>),
    Material(Arc<str>),
    Ellipsoid { center: V3, radii: V3, core: f32 },
}

#[derive(Clone)]
pub(super) struct Selection {
    topology: TopologyId,
    pub weights: Arc<Vec<f32>>,
}

impl Selection {
    pub fn new(mesh: &Mesh, selector: Selector, at: Location) -> Result<Self> {
        let base = &mesh.base;
        let mut weights = vec![0.; base.edit_count()];
        match selector {
            Selector::Part(ref name) | Selector::Material(ref name) => {
                let by_part = matches!(selector, Selector::Part(_));
                let mut found = false;
                for part in &base.layout.parts {
                    let label = if by_part {
                        Some(part.name.as_str())
                    } else {
                        part.material.as_deref()
                    };
                    if label == Some(name.as_ref()) {
                        found = true;
                        for &draw in &base.indices[part.indices.clone()] {
                            weights[base.edit_indices()[draw as usize] as usize] = 1.;
                        }
                    }
                }
                if !found {
                    let kind = if by_part { "part" } else { "material" };
                    return Err(at.error(format!("unknown mesh {kind} '{name}'")));
                }
            }
            Selector::Ellipsoid {
                center,
                mut radii,
                core,
            } => {
                if radii.iter().any(|&r| !r.is_finite() || r <= 0.) {
                    return Err(at.error("selection radii must be positive finite lengths"));
                }
                if !(0. ..=1.).contains(&core) {
                    return Err(at.error("selection core fraction must be in 0...1"));
                }
                // Translation rounds world positions before we subtract the
                // center. Allow for one rounding per axis, bounded in units
                // of the radius even for very distant or tiny selections.
                let inner_squared = if core == 1. {
                    for (r, c) in radii.iter_mut().zip(center) {
                        *r += (c.abs() * f32::EPSILON).min(*r * (32. * f32::EPSILON));
                    }
                    // Normalization and the dot product also round at the surface.
                    1. + 8. * f32::EPSILON
                } else {
                    core * core
                };
                for (id, w) in weights.iter_mut().enumerate() {
                    let p = mesh.position(id);
                    let normalized = std::array::from_fn(|i| (p[i] - center[i]) / radii[i]);
                    let d2 = super::dot(normalized, normalized);
                    if d2 <= inner_squared {
                        *w = 1.;
                    } else if d2 < 1. {
                        let t = (1. - d2.sqrt()) / (1. - core);
                        *w = t * t * (3. - 2. * t);
                    }
                }
            }
        }
        Ok(Self {
            topology: mesh.topology,
            weights: Arc::new(weights),
        })
    }

    pub fn check(&self, topology: TopologyId, at: Location) -> Result<()> {
        if self.topology != topology {
            return Err(at.error(
                "selection topology mismatch: create the selection on the same source mesh",
            ));
        }
        Ok(())
    }

    pub fn map(mut self, f: impl Fn(f32) -> f32) -> Self {
        for w in Arc::make_mut(&mut self.weights) {
            *w = f(*w);
        }
        self
    }

    pub fn combine(mut self, op: char, other: &Self, at: Location) -> Result<Self> {
        self.check(other.topology, at)?;
        for (a, &b) in Arc::make_mut(&mut self.weights)
            .iter_mut()
            .zip(other.weights.iter())
        {
            *a = match op {
                '|' => a.max(b),
                '&' => a.min(b),
                '-' => (*a - b).max(0.),
                '*' => *a * b,
                _ => unreachable!("checked selection operator"),
            }
        }
        Ok(self)
    }
}
