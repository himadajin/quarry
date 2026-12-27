//! A batch is bound to one checked program and the exact assets it resolved.
//! The source, defaults and displayed result are never modified.
use crate::{
    Program, RenderMesh, Result,
    check::{Expr, Op, Type},
    eval,
    geometry::BatchCache,
};
use std::{collections::HashMap, sync::Arc};

pub struct Snapshot {
    program: Program,
    meshes: HashMap<String, Arc<RenderMesh>>,
}

impl Program {
    /// Keep the same immutable imports as the base evaluation, without retaining
    /// the host resolver or reading any files again during a comparison.
    pub fn snapshot(
        self,
        mut load: impl FnMut(&str) -> std::result::Result<Arc<RenderMesh>, String>,
    ) -> Result<(Arc<Snapshot>, RenderMesh)> {
        let mut meshes = HashMap::new();
        let output = self.evaluate_with(|path| {
            let mesh = load(path)?;
            meshes.insert(path.to_owned(), mesh.clone());
            Ok(mesh)
        })?;
        Ok((
            Arc::new(Snapshot {
                program: self,
                meshes,
            }),
            output,
        ))
    }
}

pub struct Variants {
    snapshot: Arc<Snapshot>,
    slot: usize,
    cache: BatchCache,
}

impl Snapshot {
    pub fn variants(self: &Arc<Self>, name: &str) -> Result<Variants> {
        let program = &self.program;
        let main = &program.functions[program.main];
        let Some(slot) = program.main_params.iter().position(|p| p == name) else {
            let choices = if program.main_params.is_empty() {
                "main has no parameters".into()
            } else {
                format!("available: {}", program.main_params.join(", "))
            };
            return Err(main
                .at
                .error(format!("unknown main parameter '{name}' ({choices})")));
        };
        let expr = main.defaults[slot].as_ref().expect("main has defaults");
        if !matches!(expr.ty, Type::Float | Type::Int) {
            return Err(expr.at.error(format!(
                "main parameter '{name}' is {}, expected Float or Int",
                expr.ty
            )));
        }
        Ok(Variants {
            snapshot: self.clone(),
            slot,
            cache: BatchCache::default(),
        })
    }
}

impl Variants {
    /// Bind an argument to the entry call only. Later defaults see the new
    /// value and the interpreter evaluates them in declaration order as usual.
    pub fn evaluate(&mut self, value: f64) -> Result<RenderMesh> {
        let snapshot = &self.snapshot;
        let program = &snapshot.program;
        let main = &program.functions[program.main];
        let Expr { ty, at, .. } = *main.defaults[self.slot]
            .as_ref()
            .expect("main has defaults");
        if !value.is_finite() {
            return Err(at.error("expected a finite number"));
        }
        let op = if ty == Type::Int {
            // The host transports numbers as doubles. Integers beyond this
            // range could already have lost precision before the call.
            if value.fract() != 0. || value.abs() >= (1_u64 << 53) as f64 {
                return Err(at.error("expected an exact Int between -(2^53-1) and 2^53-1"));
            }
            Op::Integer(value as i64)
        } else {
            Op::Number(value)
        };
        let mut args = Vec::with_capacity(self.slot + 1);
        args.resize_with(self.slot, || None);
        args.push(Some(Expr { ty, at, op }));
        eval::evaluate(
            program,
            &args,
            &mut |path| {
                snapshot
                    .meshes
                    .get(path)
                    .cloned()
                    .ok_or_else(|| "mesh was not part of the base revision".to_owned())
            },
            Some(&mut self.cache),
        )
    }

    pub fn reused_projections(&self) -> usize {
        self.cache.reused
    }

    pub fn evaluated_nodes(&self) -> usize {
        self.cache.evaluated
    }
}
