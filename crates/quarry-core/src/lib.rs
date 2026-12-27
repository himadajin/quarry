//! Platform-independent compiler and geometry evaluator for Quarry Language.
#![forbid(unsafe_code)]

mod check;
mod eval;
mod geometry;
mod reference;
mod syntax;
mod topology;
mod variants;

pub use check::Program;
pub use geometry::{RenderMesh, Vertex};
pub use reference::Reference;
use std::fmt;
pub use topology::MeshPart;
pub use variants::{Snapshot, Variants};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Location {
    pub line: usize,
    pub column: usize,
}

impl Location {
    fn error(self, message: impl Into<String>) -> Diagnostic {
        Diagnostic {
            location: self,
            message: message.into(),
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Diagnostic {
    pub location: Location,
    pub message: String,
}

impl fmt::Display for Diagnostic {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{}:{}: {}",
            self.location.line, self.location.column, self.message
        )
    }
}

impl std::error::Error for Diagnostic {}

type Result<T> = std::result::Result<T, Diagnostic>;

/// Check all definitions, including functions that are not called from main.
pub fn compile(source: &str) -> Result<Program> {
    check::check(syntax::parse(source)?)
}

impl Program {
    /// Evaluate the optional camera entry point without loading geometry or images.
    pub fn references(&self) -> Result<Vec<std::sync::Arc<Reference>>> {
        eval::references(self)
    }

    /// Evaluate main's defaults and materialize only its output meshes.
    pub fn evaluate(&self) -> Result<RenderMesh> {
        self.evaluate_with(|_| Err("no mesh resolver configured".to_string()))
    }

    /// Resolve assets only when a reachable graph source needs them.
    pub fn evaluate_with(
        &self,
        mut load: impl FnMut(&str) -> std::result::Result<std::sync::Arc<RenderMesh>, String>,
    ) -> Result<RenderMesh> {
        eval::evaluate(self, &[], &mut load, None)
    }
}
