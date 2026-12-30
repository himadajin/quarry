use quarry_core::{Program, Reference, compile};
use std::sync::Arc;

pub const FRINGE: &str = include_str!("../../../../examples/lily-fringe.qr");

pub fn named<'a>(views: &'a [Arc<Reference>], name: &str) -> &'a Reference {
    views
        .iter()
        .find(|r| &*r.name == name)
        .unwrap_or_else(|| panic!("missing view {name}"))
}

pub fn replace_once(source: &str, old: &str, new: &str) -> String {
    assert_eq!(source.matches(old).count(), 1, "expected one {old:?}");
    let result = source.replace(old, new);
    assert_ne!(source, result);
    result
}

// Compile an independent call with an explicit argument. Keep both the default
// and the separate on_lily entry intact, and bypass the variants cache.
pub fn fringe_at(depth_mm: i32) -> Program {
    let source = replace_once(FRINGE, "fn main(", "fn isolated(");
    compile(&format!(
        "{source}\nfn main() -> Mesh {{ isolated(tipDepth: mm({depth_mm})) }}"
    ))
    .unwrap()
}
