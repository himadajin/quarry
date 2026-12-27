//! Vertex-domain topology and its correspondence with the split draw stream.
//! A material boundary or a UV seam can duplicate one point many times.
use crate::RenderMesh;
use std::{collections::HashMap, ops::Range, sync::OnceLock};

#[derive(Clone, Debug)]
pub struct MeshPart {
    pub name: String,
    pub material: Option<String>,
    pub indices: Range<usize>,
}

#[derive(Debug, Default)]
pub(crate) struct Layout {
    pub draw_to_edit: Vec<u32>,
    pub first_draw: Vec<u32>,
    pub parts: Vec<MeshPart>,
    // Draw indices of the final section centers, including pointed tips.
    pub strand_ends: Vec<u32>,
    // Normal discontinuities are independent of position discontinuities.
    normal_groups: OnceLock<Vec<u32>>,
    adjacency: OnceLock<Adjacency>,
}

impl Layout {
    pub fn append(&mut self, other: &Self, index_offset: usize) {
        let draw = self.draw_to_edit.len();
        let edit = self.first_draw.len() as u32;
        self.draw_to_edit
            .extend(other.draw_to_edit.iter().map(|i| i + edit));
        self.first_draw
            .extend(other.first_draw.iter().map(|i| i + draw as u32));
        self.strand_ends
            .extend(other.strand_ends.iter().map(|i| i + draw as u32));
        self.parts.extend(other.parts.iter().map(|p| MeshPart {
            name: p.name.clone(),
            material: p.material.clone(),
            indices: index_offset + p.indices.start..index_offset + p.indices.end,
        }));
    }
}

impl RenderMesh {
    /// An imported correspondence must be dense, in range and position-consistent.
    /// Coincident coordinates alone never establish correspondence.
    pub fn from_import(
        vertices: Vec<crate::Vertex>,
        indices: Vec<u32>,
        draw_to_edit: Vec<u32>,
        parts: Vec<MeshPart>,
    ) -> std::result::Result<Self, String> {
        if vertices.is_empty()
            || vertices.len() > 1_000_000
            || indices.is_empty()
            || indices.len() > 6_000_000
            || !indices.len().is_multiple_of(3)
            || indices.iter().any(|&i| i as usize >= vertices.len())
            || parts.iter().any(|p| {
                p.indices.start > p.indices.end
                    || p.indices.end > indices.len()
                    || !p.indices.start.is_multiple_of(3)
                    || !p.indices.end.is_multiple_of(3)
            })
        {
            return Err("invalid imported mesh".into());
        }
        let mut mesh = Self {
            vertices,
            indices,
            layout: Layout::default(),
        };
        mesh.set_mapping(draw_to_edit)?;
        mesh.layout.parts = parts;
        Ok(mesh)
    }

    pub(crate) fn set_mapping(&mut self, ids: Vec<u32>) -> std::result::Result<(), String> {
        if ids.len() != self.vertices.len() {
            return Err("expected one edit index per draw vertex".into());
        }
        let mut first = Vec::new();
        for (draw, &edit) in ids.iter().enumerate() {
            let edit = edit as usize;
            if edit >= ids.len() {
                return Err("edit index out of bounds".into());
            }
            if first.len() <= edit {
                first.resize(edit + 1, u32::MAX);
            }
            if first[edit] == u32::MAX {
                first[edit] = draw as u32;
            } else if self.vertices[first[edit] as usize].position != self.vertices[draw].position {
                return Err("one edit vertex has conflicting draw positions".into());
            }
        }
        if first.contains(&u32::MAX) {
            return Err("non-contiguous edit indices".into());
        }
        self.layout.draw_to_edit = ids;
        self.layout.first_draw = first;
        Ok(())
    }

    pub fn edit_indices(&self) -> &[u32] {
        &self.layout.draw_to_edit
    }
    pub fn edit_count(&self) -> usize {
        self.layout.first_draw.len()
    }

    /// Resolve against the final draw stream, after transformations and
    /// deformations. Do not guess which end to measure in a multi-strand model.
    pub fn strand_end(&self) -> Option<[f32; 3]> {
        let &[index] = self.layout.strand_ends.as_slice() else {
            return None;
        };
        Some(self.vertices[index as usize].position)
    }

    /// Draw vertices at one edit point smooth together only if their original
    /// normals agreed. Hard edges retain separate normal groups through edits.
    pub(crate) fn normal_groups(&self) -> &[u32] {
        self.layout.normal_groups.get_or_init(|| {
            let mut split = HashMap::new();
            self.edit_indices()
                .iter()
                .enumerate()
                .map(|(draw, &edit)| {
                    let first = self.layout.first_draw[edit as usize];
                    let n = self.vertices[draw].normal;
                    if self.vertices[first as usize].normal == n {
                        first
                    } else {
                        let key = (edit, n.map(|x| if x == 0. { 0 } else { x.to_bits() }));
                        *split.entry(key).or_insert(draw as u32)
                    }
                })
                .collect()
        })
    }
}

// Store corner numbers so each incident triangle and its split shading normal
// can be recovered without building a second copy of the triangle stream.
#[derive(Debug)]
pub(crate) struct Adjacency {
    offsets: Vec<usize>,
    corners: Vec<u32>,
}

impl Adjacency {
    pub fn at(&self, edit: usize) -> &[u32] {
        &self.corners[self.offsets[edit]..self.offsets[edit + 1]]
    }
}

impl RenderMesh {
    pub(crate) fn adjacency(&self) -> &Adjacency {
        self.layout.adjacency.get_or_init(|| {
            let mut offsets = vec![0; self.edit_count() + 1];
            let edits = || {
                self.indices
                    .iter()
                    .map(|&draw| self.edit_indices()[draw as usize] as usize)
            };
            for edit in edits() {
                offsets[edit + 1] += 1;
            }
            for i in 1..offsets.len() {
                offsets[i] += offsets[i - 1];
            }
            let mut next = offsets.clone();
            let mut corners = vec![0; self.indices.len()];
            for (i, edit) in edits().enumerate() {
                corners[next[edit]] = i as u32;
                next[edit] += 1;
            }
            Adjacency { offsets, corners }
        })
    }
}
