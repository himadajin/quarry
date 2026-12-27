use crate::{
    Location, Result,
    check::{Builtin, Expr, Op, Program},
    geometry::{Edit, Graph, Node, NodeId, Primitive, RenderMesh, Selector},
};
use std::sync::Arc;

#[derive(Clone)]
enum Value {
    Text(Arc<str>),
    Int(i64),
    Float(f64),
    Triple([f32; 3]),
    Mesh(NodeId),
    Selection(NodeId),
    Meshes(Arc<[NodeId]>),
}

impl Value {
    fn scalar(&self) -> f64 {
        match self {
            Self::Float(v) => *v,
            _ => unreachable!("checked Float parameter"),
        }
    }
    fn triple(&self) -> [f32; 3] {
        match self {
            Self::Triple(v) => *v,
            _ => unreachable!("checked Vec3 or Color parameter"),
        }
    }
    fn selection(&self) -> NodeId {
        let Self::Selection(id) = self else {
            unreachable!("checked Selection parameter")
        };
        *id
    }
    fn text(&self) -> Arc<str> {
        let Self::Text(s) = self else {
            unreachable!("checked String parameter")
        };
        s.clone()
    }
    fn mesh(&self) -> NodeId {
        match self {
            Self::Mesh(id) => *id,
            _ => unreachable!("checked Mesh parameter"),
        }
    }
}

pub(crate) fn evaluate(
    program: &Program,
    load: &mut crate::geometry::Resolver<'_>,
) -> Result<RenderMesh> {
    let mut eval = Eval {
        program,
        graph: Graph::default(),
        remaining: 100_000,
    };
    let main = &program.functions[program.main];
    let value = eval.function(program.main, &[], &[], 0, main.at)?;
    let roots = match &value {
        Value::Mesh(id) => std::slice::from_ref(id),
        Value::Meshes(ids) => ids.as_ref(),
        _ => unreachable!("checked main return type"),
    };
    eval.graph.render(roots, main.body.at, load)
}

struct Eval<'a> {
    program: &'a Program,
    graph: Graph,
    remaining: usize,
}

impl Eval<'_> {
    fn function(
        &mut self,
        id: usize,
        args: &[Option<Expr>],
        caller: &[Value],
        depth: usize,
        at: Location,
    ) -> Result<Value> {
        if depth > 96 {
            return Err(at.error("call depth limit exceeded"));
        }
        let f = &self.program.functions[id];
        let mut locals = Vec::new();
        for (i, default) in f.defaults.iter().enumerate() {
            let v = match args.get(i).and_then(Option::as_ref) {
                Some(expr) => self.expr(expr, caller, depth + 1)?,
                None => self.expr(
                    default.as_ref().expect("checked default"),
                    &locals,
                    depth + 1,
                )?,
            };
            locals.push(v);
        }
        for binding in &f.bindings {
            locals.push(self.expr(binding, &locals, depth + 1)?);
        }
        self.expr(&f.body, &locals, depth + 1)
    }

    fn expr(&mut self, e: &Expr, locals: &[Value], depth: usize) -> Result<Value> {
        let at = e.at;
        if self.remaining == 0 {
            return Err(at.error("evaluation step limit exceeded"));
        }
        self.remaining -= 1;
        let child = depth + 1;
        let value = match &e.op {
            Op::Text(text) => Value::Text(text.clone()),
            Op::Integer(i) => Value::Int(*i),
            Op::Number(n) => Value::Float(*n),
            Op::Local(slot) => locals[*slot].clone(),
            Op::ToFloat(x) => {
                let Value::Int(i) = self.expr(x, locals, child)? else {
                    unreachable!()
                };
                Value::Float(i as f64)
            }
            Op::Invert(x) => {
                let region = self.expr(x, locals, child)?.selection();
                Value::Selection(self.graph.push(Node::Invert(region), at))
            }
            Op::Negate(x) => match self.expr(x, locals, child)? {
                Value::Int(i) => Value::Int(
                    i.checked_neg()
                        .ok_or_else(|| at.error("integer overflow"))?,
                ),
                Value::Float(n) => Value::Float(-n),
                _ => unreachable!(),
            },
            Op::Binary(op, l, r) => {
                let left = self.expr(l, locals, child)?;
                let right = self.expr(r, locals, child)?;
                match (left, right) {
                    (Value::Selection(a), Value::Selection(b)) => {
                        Value::Selection(self.graph.push(Node::Combine(a, *op, b), at))
                    }
                    (Value::Selection(a), Value::Float(k))
                    | (Value::Float(k), Value::Selection(a)) => {
                        Value::Selection(self.graph.push(Node::Gain(a, k as f32), at))
                    }
                    (Value::Int(x), Value::Int(y)) => Value::Int(
                        match op {
                            '+' => x.checked_add(y),
                            '-' => x.checked_sub(y),
                            '*' => x.checked_mul(y),
                            _ => unreachable!(),
                        }
                        .ok_or_else(|| at.error("integer overflow"))?,
                    ),
                    (Value::Float(x), Value::Float(y)) => Value::Float(match op {
                        '+' => x + y,
                        '-' => x - y,
                        '*' => x * y,
                        '/' if y == 0. => return Err(at.error("division by zero")),
                        '/' => x / y,
                        _ => unreachable!(),
                    }),
                    _ => unreachable!(),
                }
            }
            Op::List(items) => {
                let mut ids = Vec::with_capacity(items.len());
                for item in items {
                    ids.push(self.expr(item, locals, child)?.mesh());
                }
                Value::Meshes(ids.into())
            }
            Op::Call(id, args) => self.function(*id, args, locals, child, at)?,
            Op::Builtin(kind, args) => {
                let values = args
                    .iter()
                    .map(|a| self.expr(a, locals, child))
                    .collect::<Result<Vec<_>>>()?;
                self.builtin(*kind, &values, at)?
            }
        };
        if matches!(value, Value::Float(n) if !n.is_finite()) {
            return Err(at.error("non-finite Float"));
        }
        Ok(value)
    }

    fn builtin(&mut self, kind: Builtin, v: &[Value], at: Location) -> Result<Value> {
        use Builtin::*;
        let number = |i: usize| v[i].scalar() as f32;
        let node = match kind {
            LoadMesh => Node::Asset(v[0].text()),
            SelectPart | SelectMaterial | SelectSphere | SelectEllipsoid => {
                let selector = match kind {
                    SelectPart => Selector::Part(v[1].text()),
                    SelectMaterial => Selector::Material(v[1].text()),
                    _ => Selector::Ellipsoid {
                        center: v[1].triple(),
                        radii: if matches!(kind, SelectSphere) {
                            [number(2); 3]
                        } else {
                            v[2].triple()
                        },
                        core: v.get(3).map_or(0., |x| x.scalar() as f32),
                    },
                };
                return Ok(Value::Selection(
                    self.graph.push(Node::Select(v[0].mesh(), selector), at),
                ));
            }
            Move | Scale | Inflate | Highlight => {
                let edit = match kind {
                    Move => Edit::Move(v[2].triple()),
                    Scale => Edit::Scale {
                        factors: v[2].triple(),
                        pivot: v[3].triple(),
                    },
                    Inflate => Edit::Inflate(number(2)),
                    Highlight => Edit::Highlight(v[2].triple()),
                    _ => unreachable!(),
                };
                Node::Edit(v[0].mesh(), v[1].selection(), edit)
            }
            Millimeters => return Ok(Value::Float(v[0].scalar() / 1000.)),
            Centimeters => return Ok(Value::Float(v[0].scalar() / 100.)),
            Degrees => return Ok(Value::Float(v[0].scalar().to_radians())),
            Vector | Rgb => {
                let triple = [number(0), number(1), number(2)];
                if triple.iter().any(|x| !x.is_finite()) {
                    return Err(at.error("component out of range"));
                }
                if matches!(kind, Rgb) && triple.iter().any(|x| !(0.0..=1.0).contains(x)) {
                    return Err(at.error("Color components must be in 0...1"));
                }
                return Ok(Value::Triple(triple));
            }
            Cube => Node::Source(Primitive::Box([number(0); 3])),
            Cuboid => Node::Source(Primitive::Box(v[0].triple())),
            Sphere => Node::Source(Primitive::Sphere(number(0))),
            Cylinder => Node::Source(Primitive::Cylinder(number(0), number(1))),
            Translate => Node::Translate(v[0].mesh(), v[1].triple()),
            RotateX => Node::Rotate(v[0].mesh(), 0, number(1)),
            RotateY => Node::Rotate(v[0].mesh(), 1, number(1)),
            RotateZ => Node::Rotate(v[0].mesh(), 2, number(1)),
            Paint => Node::Paint(v[0].mesh(), v[1].triple()),
        };
        Ok(Value::Mesh(self.graph.push(node, at)))
    }
}
