use crate::{
    Location, Reference, Result,
    check::{Builtin, Expr, Op, Program, Statement, Type},
    geometry::{Edit, Graph, Node, NodeId, Primitive, RenderMesh, Selector},
};
use std::sync::Arc;

#[derive(Clone)]
enum Value {
    Text(Arc<str>),
    Pair([f32; 2]),
    Reference(Arc<Reference>),
    References(Arc<[Arc<Reference>]>),
    Int(i64),
    Float(f64),
    Triple([f32; 3]),
    Floats(Arc<[f64]>),
    Pairs(Arc<[[f32; 2]]>),
    Triples(Arc<[[f32; 3]]>),
    Geometry(NodeId),
    Selection(NodeId),
    Geometries(Arc<[NodeId]>),
}

impl Value {
    fn pair(&self) -> [f32; 2] {
        let Self::Pair(p) = self else {
            unreachable!("checked Vec2")
        };
        *p
    }
    fn reference(&self) -> &Arc<Reference> {
        let Self::Reference(r) = self else {
            unreachable!("checked Reference")
        };
        r
    }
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
    fn floats(&self) -> Arc<[f64]> {
        let Self::Floats(values) = self else {
            unreachable!("checked [Float] parameter")
        };
        values.clone()
    }
    fn geometry(&self) -> NodeId {
        match self {
            Self::Geometry(id) => *id,
            _ => unreachable!("checked Mesh or Curve parameter"),
        }
    }
}

pub(crate) fn references(program: &Program) -> Result<Vec<Arc<Reference>>> {
    let Some(entry) = program.references else {
        return Ok(vec![]);
    };
    let at = program.functions[entry].at;
    let refs = match Eval::new(program).function(entry, &[], &[], 0, at)? {
        Value::References(refs) => refs.to_vec(),
        Value::Reference(r) => vec![r],
        _ => unreachable!("checked references return type"),
    };
    let mut names = std::collections::HashSet::new();
    for r in &refs {
        if !names.insert(r.name.as_ref()) {
            return Err(r.at.error(format!("duplicate reference name '{}'", r.name)));
        }
    }
    Ok(refs)
}

pub(crate) fn evaluate(
    program: &Program,
    arguments: &[Option<Expr>],
    load: &mut crate::geometry::Resolver<'_>,
    cache: Option<&mut crate::geometry::BatchCache>,
) -> Result<RenderMesh> {
    let mut eval = Eval::new(program);
    let main = &program.functions[program.main];
    let value = eval.function(program.main, arguments, &[], 0, main.at)?;
    let roots = match &value {
        Value::Geometry(id) => std::slice::from_ref(id),
        Value::Geometries(ids) => ids.as_ref(),
        _ => unreachable!("checked main return type"),
    };
    eval.graph.render(roots, main.body.at, load, cache)
}

struct Eval<'a> {
    program: &'a Program,
    graph: Graph,
    remaining: usize,
}

impl<'a> Eval<'a> {
    fn new(program: &'a Program) -> Self {
        Self {
            program,
            graph: Graph::default(),
            remaining: 100_000,
        }
    }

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
        for statement in &f.statements {
            match statement {
                Statement::Let(value) => locals.push(self.expr(value, &locals, depth + 1)?),
                Statement::Discard(expr) => {
                    self.expr(expr, &locals, depth + 1)?;
                }
            }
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
                let values = items.iter().map(|item| self.expr(item, locals, child));
                match e.ty {
                    Type::List(&Type::Float) => {
                        Value::Floats(values.map(|v| Ok(v?.scalar())).collect::<Result<_>>()?)
                    }
                    Type::List(&Type::Vec2) => {
                        Value::Pairs(values.map(|v| Ok(v?.pair())).collect::<Result<_>>()?)
                    }
                    Type::List(&Type::Vec3) => {
                        Value::Triples(values.map(|v| Ok(v?.triple())).collect::<Result<_>>()?)
                    }
                    Type::List(&Type::Reference) => Value::References(
                        values
                            .map(|v| Ok(v?.reference().clone()))
                            .collect::<Result<_>>()?,
                    ),
                    Type::List(&(Type::Mesh | Type::Curve)) => {
                        Value::Geometries(values.map(|v| Ok(v?.geometry())).collect::<Result<_>>()?)
                    }
                    _ => unreachable!("checked list type"),
                }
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
        if matches!(value, Value::Pair(p) if !p.into_iter().all(f32::is_finite))
            || matches!(value, Value::Triple(p) if !p.into_iter().all(f32::is_finite))
        {
            return Err(at.error("component out of range"));
        }
        Ok(value)
    }

    fn builtin(&mut self, kind: Builtin, v: &[Value], at: Location) -> Result<Value> {
        use Builtin::*;
        let number = |i: usize| v[i].scalar() as f32;
        let node = match kind {
            Pair => return Ok(Value::Pair([number(0), number(1)])),
            ImagePath => {
                if v[0].text().trim().is_empty() {
                    return Err(at.error("expected an image path"));
                }
                return Ok(v[0].clone());
            }
            Orthographic | OrthographicHeight => {
                let direction = v[1].triple();
                let origin = v[2].pair();
                let (scale, label) = if matches!(kind, OrthographicHeight) {
                    if direction[1] != 0. {
                        return Err(
                            at.error("height calibration requires a horizontal view direction")
                        );
                    }
                    let span = origin[1] - number(3);
                    if !(span > 0. && span.is_finite()) {
                        return Err(
                            at.error("reference top must be above the floor (top < origin.y)")
                        );
                    }
                    (number(4) / span, 5)
                } else {
                    (number(3), 4)
                };
                let r = Reference::new(
                    v[0].text(),
                    direction,
                    origin,
                    scale,
                    v.get(label).map(Value::text),
                    at,
                )?;
                return Ok(Value::Reference(Arc::new(r)));
            }
            Project => return Ok(Value::Pair(v[0].reference().project(v[1].triple()))),
            Unproject => {
                let depth = v.get(2).map_or(0., |n| n.scalar() as f32);
                return Ok(Value::Triple(
                    v[0].reference().unproject(v[1].pair(), depth),
                ));
            }
            MakeCurve => {
                let Value::Triples(points) = &v[0] else {
                    unreachable!("checked [Vec3]")
                };
                Node::Curve(points.clone(), v.get(1).map(Value::triple))
            }
            ProjectCurve => {
                let Value::Pairs(pixels) = &v[2] else {
                    unreachable!("checked [Vec2]")
                };
                let projection = Node::Project {
                    reference: v[0].reference().clone(),
                    surface: v[1].geometry(),
                    pixels: pixels.clone(),
                };
                Node::ProjectedCurve(self.graph.push(projection, at), v.get(3).map(Value::floats))
            }
            Strand => Node::Strand {
                path: v[0].geometry(),
                widths: v[1].floats(),
                thicknesses: v[2].floats(),
                twist: v.get(3).map_or(0., |n| n.scalar() as f32),
            },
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
                    self.graph.push(Node::Select(v[0].geometry(), selector), at),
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
                Node::Edit(v[0].geometry(), v[1].selection(), edit)
            }
            Millimeters => return Ok(Value::Float(v[0].scalar() / 1000.)),
            Centimeters => return Ok(Value::Float(v[0].scalar() / 100.)),
            Degrees => return Ok(Value::Float(v[0].scalar().to_radians())),
            Vector | Rgb => {
                let triple = [number(0), number(1), number(2)];
                if matches!(kind, Rgb) && triple.iter().any(|x| !(0.0..=1.0).contains(x)) {
                    return Err(at.error("Color components must be in 0...1"));
                }
                return Ok(Value::Triple(triple));
            }
            Cube => Node::Source(Primitive::Box([number(0); 3])),
            Cuboid => Node::Source(Primitive::Box(v[0].triple())),
            Sphere => Node::Source(Primitive::Sphere(number(0))),
            Cylinder => Node::Source(Primitive::Cylinder(number(0), number(1))),
            Capsule => Node::Source(Primitive::Capsule(v[0].triple(), number(1))),
            Translate => Node::Translate(v[0].geometry(), v[1].triple()),
            RotateX => Node::Rotate(v[0].geometry(), 0, number(1)),
            RotateY => Node::Rotate(v[0].geometry(), 1, number(1)),
            RotateZ => Node::Rotate(v[0].geometry(), 2, number(1)),
            Paint => Node::Paint(v[0].geometry(), v[1].triple()),
        };
        Ok(Value::Geometry(self.graph.push(node, at)))
    }
}
