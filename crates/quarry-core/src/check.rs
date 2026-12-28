//! Resolve names and lower syntax to typed expressions. No geometry is created here.
use crate::{
    Location, Result,
    syntax::{self, Token},
};
use std::collections::HashMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Type {
    String,
    Int,
    Float,
    Vec2,
    Vec3,
    Color,
    Image,
    Reference,
    Mesh,
    Curve,
    Selection,
    List(&'static Type),
}

impl Type {
    fn parse(t: syntax::TypeName) -> Result<Self> {
        let ty = match t.text {
            "String" => Self::String,
            "Int" => Self::Int,
            "Float" => Self::Float,
            "Vec2" => Self::Vec2,
            "Vec3" => Self::Vec3,
            "Image" => Self::Image,
            "Reference" => Self::Reference,
            "Color" => Self::Color,
            "Mesh" => Self::Mesh,
            "Curve" => Self::Curve,
            "Selection" => Self::Selection,
            _ => return Err(t.at.error(format!("unknown type '{}'", t.text))),
        };
        if t.list { ty.list(t.at) } else { Ok(ty) }
    }

    fn list(self, at: Location) -> Result<Self> {
        Ok(Self::List(match self {
            Self::Float => &Self::Float,
            Self::Vec2 => &Self::Vec2,
            Self::Vec3 => &Self::Vec3,
            Self::Mesh => &Self::Mesh,
            Self::Curve => &Self::Curve,
            Self::Reference => &Self::Reference,
            _ => return Err(at.error(format!("unsupported list type '[{self}]'"))),
        }))
    }

    fn numeric(self) -> bool {
        matches!(self, Self::Int | Self::Float)
    }
}

impl std::fmt::Display for Type {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::List(element) => write!(f, "[{element}]"),
            _ => write!(f, "{self:?}"),
        }
    }
}

#[derive(Debug)]
pub struct Program {
    pub(crate) functions: Vec<Function>,
    pub(crate) main: usize,
    pub(crate) main_params: Vec<String>,
    pub(crate) references: Option<usize>,
}

#[derive(Debug)]
pub(crate) struct Function {
    pub at: Location,
    pub defaults: Vec<Option<Expr>>,
    pub statements: Vec<Statement>,
    pub body: Expr,
}

#[derive(Debug)]
pub(crate) enum Statement {
    Let(Expr),
    Discard(Expr),
}

#[derive(Debug)]
pub(crate) struct Expr {
    pub ty: Type,
    pub at: Location,
    pub op: Op,
}

#[derive(Debug)]
pub(crate) enum Op {
    Text(std::sync::Arc<str>),
    Integer(i64),
    Number(f64),
    Local(usize),
    ToFloat(Box<Expr>),
    Negate(Box<Expr>),
    Invert(Box<Expr>),
    Binary(char, Box<Expr>, Box<Expr>),
    Call(usize, Vec<Option<Expr>>),
    Builtin(Builtin, Vec<Expr>),
    List(Vec<Expr>),
}

#[derive(Debug, Clone, Copy)]
pub(crate) enum Builtin {
    Pair,
    ImagePath,
    Orthographic,
    OrthographicHeight,
    Project,
    Unproject,
    MakeCurve,
    ProjectCurve,
    Strand,
    LoadMesh,
    SelectPart,
    SelectMaterial,
    SelectSphere,
    SelectEllipsoid,
    Move,
    Scale,
    Inflate,
    Highlight,
    Millimeters,
    Centimeters,
    Degrees,
    Vector,
    Rgb,
    Cube,
    Cuboid,
    Sphere,
    Cylinder,
    Capsule,
    Translate,
    RotateX,
    RotateY,
    RotateZ,
    Paint,
}

struct Parameter<'a> {
    name: &'a str,
    ty: Type,
    optional: bool,
}

#[derive(Clone, Copy)]
enum Target {
    User(usize),
    Native(Builtin),
}

struct Signature<'a> {
    params: Vec<Parameter<'a>>,
    result: Type,
    target: Target,
}

type Signatures<'a> = HashMap<&'a str, Signature<'a>>;

fn builtins<'a>() -> Signatures<'a> {
    use Builtin::*;
    use Type::*;
    let mut map = HashMap::new();
    let mut add = |name, kind, params: &[(&'static str, Type)], result| {
        let params = params
            .iter()
            .map(|&(name, ty)| Parameter {
                name,
                ty,
                optional: false,
            })
            .collect();
        map.insert(
            name,
            Signature {
                params,
                result,
                target: Target::Native(kind),
            },
        );
    };
    add("load_mesh", LoadMesh, &[("path", String)], Mesh);
    add("Vec2", Pair, &[("x", Float), ("y", Float)], Vec2);
    add("image", ImagePath, &[("path", String)], Image);
    add(
        "orthographic",
        Orthographic,
        &[
            ("image", Image),
            ("direction", Vec3),
            ("origin", Vec2),
            ("scale", Float),
            ("name", String),
        ],
        Reference,
    );
    add(
        "orthographic_height",
        OrthographicHeight,
        &[
            ("image", Image),
            ("direction", Vec3),
            ("origin", Vec2),
            ("top", Float),
            ("height", Float),
            ("name", String),
        ],
        Reference,
    );
    add(
        "project",
        Project,
        &[("reference", Reference), ("point", Vec3)],
        Vec2,
    );
    add(
        "unproject",
        Unproject,
        &[("reference", Reference), ("pixel", Vec2), ("depth", Float)],
        Vec3,
    );
    add(
        "curve",
        MakeCurve,
        &[("points", List(&Vec3)), ("normal", Vec3)],
        Curve,
    );
    add(
        "project_curve",
        ProjectCurve,
        &[
            ("reference", Reference),
            ("surface", Mesh),
            ("pixels", List(&Vec2)),
            ("offsets", List(&Float)),
        ],
        Curve,
    );
    add(
        "strand",
        Strand,
        &[
            ("path", Curve),
            ("widths", List(&Float)),
            ("thicknesses", List(&Float)),
            ("twist", Float),
        ],
        Mesh,
    );
    add("mm", Millimeters, &[("value", Float)], Float);
    add("cm", Centimeters, &[("value", Float)], Float);
    add("deg", Degrees, &[("value", Float)], Float);
    add(
        "Vec3",
        Vector,
        &[("x", Float), ("y", Float), ("z", Float)],
        Vec3,
    );
    add(
        "Color",
        Rgb,
        &[("r", Float), ("g", Float), ("b", Float)],
        Color,
    );
    add("cube", Cube, &[("size", Float)], Mesh);
    add("cuboid", Cuboid, &[("size", Vec3)], Mesh);
    add("sphere", Sphere, &[("radius", Float)], Mesh);
    add(
        "cylinder",
        Cylinder,
        &[("radius", Float), ("height", Float)],
        Mesh,
    );
    add(
        "capsule",
        Capsule,
        &[("radii", Vec3), ("span", Float)],
        Mesh,
    );
    add(
        "translate",
        Translate,
        &[("mesh", Mesh), ("offset", Vec3)],
        Mesh,
    );
    add(
        "rotate_x",
        RotateX,
        &[("mesh", Mesh), ("angle", Float)],
        Mesh,
    );
    add(
        "rotate_y",
        RotateY,
        &[("mesh", Mesh), ("angle", Float)],
        Mesh,
    );
    add(
        "rotate_z",
        RotateZ,
        &[("mesh", Mesh), ("angle", Float)],
        Mesh,
    );
    add("paint", Paint, &[("mesh", Mesh), ("color", Color)], Mesh);
    add(
        "select_part",
        SelectPart,
        &[("mesh", Mesh), ("name", String)],
        Selection,
    );
    add(
        "select_material",
        SelectMaterial,
        &[("mesh", Mesh), ("name", String)],
        Selection,
    );
    add(
        "select_sphere",
        SelectSphere,
        &[
            ("mesh", Mesh),
            ("center", Vec3),
            ("radius", Float),
            ("core", Float),
        ],
        Selection,
    );
    add(
        "select_ellipsoid",
        SelectEllipsoid,
        &[
            ("mesh", Mesh),
            ("center", Vec3),
            ("radii", Vec3),
            ("core", Float),
        ],
        Selection,
    );
    add(
        "move",
        Move,
        &[("mesh", Mesh), ("selection", Selection), ("offset", Vec3)],
        Mesh,
    );
    add(
        "scale",
        Scale,
        &[
            ("mesh", Mesh),
            ("selection", Selection),
            ("factors", Vec3),
            ("pivot", Vec3),
        ],
        Mesh,
    );
    add(
        "inflate",
        Inflate,
        &[("mesh", Mesh), ("selection", Selection), ("amount", Float)],
        Mesh,
    );
    add(
        "highlight",
        Highlight,
        &[("mesh", Mesh), ("selection", Selection), ("color", Color)],
        Mesh,
    );
    // Native signatures have at most one trailing optional argument.
    for name in [
        "select_sphere",
        "select_ellipsoid",
        "orthographic",
        "orthographic_height",
        "unproject",
        "curve",
        "project_curve",
        "strand",
    ] {
        map.get_mut(name)
            .unwrap()
            .params
            .last_mut()
            .unwrap()
            .optional = true;
    }
    map
}

pub(crate) fn check(functions: Vec<syntax::Function<'_>>) -> Result<Program> {
    let mut signatures = builtins();
    for (id, f) in functions.iter().enumerate() {
        let mut params = Vec::new();
        for p in &f.params {
            params.push(Parameter {
                name: p.name.text,
                ty: Type::parse(p.ty)?,
                optional: p.default.is_some(),
            });
        }
        let sig = Signature {
            params,
            result: Type::parse(f.result)?,
            target: Target::User(id),
        };
        if signatures.insert(f.name.text, sig).is_some() {
            return Err(f
                .name
                .at
                .error(format!("duplicate function '{}'", f.name.text)));
        }
    }
    let Some(sig) = signatures.get("main") else {
        return Err(Location { line: 1, column: 1 }.error("missing 'fn main' entry point"));
    };
    let Target::User(main) = sig.target else {
        unreachable!()
    };
    if !matches!(
        sig.result,
        Type::Mesh | Type::Curve | Type::List(&(Type::Mesh | Type::Curve))
    ) {
        return Err(functions[main]
            .result
            .at
            .error("main must return Mesh, [Mesh], Curve or [Curve]"));
    }
    let mut main_params = Vec::new();
    for p in &functions[main].params {
        if p.default.is_none() {
            return Err(p.name.at.error(format!(
                "main parameter '{}' needs a default value",
                p.name.text
            )));
        }
        main_params.push(p.name.text.to_owned());
    }
    let references = if let Some(sig) = signatures.get("references") {
        let Target::User(id) = sig.target else {
            unreachable!()
        };
        if !matches!(sig.result, Type::Reference | Type::List(&Type::Reference))
            || !sig.params.is_empty()
        {
            return Err(functions[id]
                .name
                .at
                .error("expected fn references() -> Reference or [Reference]"));
        }
        Some(id)
    } else {
        None
    };
    let mut checked = Vec::new();
    for f in functions {
        let mut scope = Scope {
            signatures: &signatures,
            locals: HashMap::new(),
        };
        let sig = &signatures[f.name.text];
        let mut defaults = Vec::new();
        for (p, param) in f.params.iter().zip(&sig.params) {
            defaults.push(
                p.default
                    .as_ref()
                    .map(|e| scope.expr(e)?.expect(param.ty))
                    .transpose()?,
            );
            scope.bind(p.name, param.ty)?;
        }
        let mut statements = Vec::with_capacity(f.statements.len());
        for statement in f.statements {
            statements.push(match statement {
                syntax::Statement::Let { name, ty, value } => {
                    let value = scope.expr(&value)?;
                    let annotation = ty.map_err(|at| {
                        at.error(format!(
                            "missing type annotation for '{}'. Try 'let {}: {} = …;'",
                            name.text, name.text, value.ty
                        ))
                    })?;
                    let ty = Type::parse(annotation)?;
                    let value = value.expect(ty)?;
                    scope.bind(name, ty)?;
                    Statement::Let(value)
                }
                syntax::Statement::Discard(expr) => Statement::Discard(scope.expr(&expr)?),
            });
        }
        let body = scope.expr(&f.body)?.expect(sig.result)?;
        checked.push(Function {
            at: f.name.at,
            defaults,
            statements,
            body,
        });
    }
    Ok(Program {
        functions: checked,
        main,
        main_params,
        references,
    })
}

impl Expr {
    fn expect(self, ty: Type) -> Result<Self> {
        if self.ty == ty {
            Ok(self)
        } else if matches!(ty, Type::List(_))
            && matches!(&self.op, Op::List(items) if items.is_empty())
        {
            Ok(Expr { ty, ..self })
        } else if ty == Type::Float && self.ty == Type::Int {
            Ok(Expr {
                at: self.at,
                ty,
                op: Op::ToFloat(Box::new(self)),
            })
        } else {
            Err(self.at.error(format!("expected {ty}, found {}", self.ty)))
        }
    }
}

struct Scope<'s, 'a> {
    signatures: &'s Signatures<'a>,
    locals: HashMap<&'a str, (usize, Type)>,
}

impl<'a> Scope<'_, 'a> {
    fn bind(&mut self, name: Token<'a>, ty: Type) -> Result<()> {
        let slot = self.locals.len();
        if self.locals.insert(name.text, (slot, ty)).is_some() {
            return Err(name.at.error(format!("duplicate binding '{}'", name.text)));
        }
        Ok(())
    }

    fn expr(&self, e: &syntax::Expr) -> Result<Expr> {
        use syntax::Kind;
        let Token { text, at } = e.token;
        let (ty, op) = match &e.kind {
            Kind::Atom if text.starts_with('"') => {
                (Type::String, Op::Text(text[1..text.len() - 1].into()))
            }
            Kind::Atom if text.starts_with(|c: char| c.is_ascii_digit()) => {
                if text.contains('.') {
                    let n = text.parse::<f64>().map_err(|_| at.error("invalid Float"))?;
                    if !n.is_finite() {
                        return Err(at.error("Float out of range"));
                    }
                    (Type::Float, Op::Number(n))
                } else {
                    let n = text.parse().map_err(|_| at.error("Int out of range"))?;
                    (Type::Int, Op::Integer(n))
                }
            }
            Kind::Atom => {
                let &(slot, ty) = self
                    .locals
                    .get(text)
                    .ok_or_else(|| at.error(format!("unknown binding '{text}'")))?;
                (ty, Op::Local(slot))
            }
            Kind::Unary(x) if text == "!" => {
                let region = self.expr(x)?.expect(Type::Selection)?;
                (Type::Selection, Op::Invert(Box::new(region)))
            }
            Kind::Unary(x) => {
                let x = self.expr(x)?;
                if !x.ty.numeric() {
                    return Err(at.error("negation requires a number"));
                }
                (x.ty, Op::Negate(Box::new(x)))
            }
            Kind::Binary(l, r) => {
                let l = self.expr(l)?;
                let r = self.expr(r)?;
                let (ty, left, right) = match (l.ty, text, r.ty) {
                    (Type::Selection, "|" | "&" | "*" | "-", Type::Selection) => {
                        (Type::Selection, l, r)
                    }
                    (Type::Selection, "*", k) if k.numeric() => {
                        (Type::Selection, l, r.expect(Type::Float)?)
                    }
                    (k, "*", Type::Selection) if k.numeric() => {
                        (Type::Selection, l.expect(Type::Float)?, r)
                    }
                    (a, "+" | "-" | "*" | "/", b) if a.numeric() && b.numeric() => {
                        let ty = if text == "/" || a == Type::Float || b == Type::Float {
                            Type::Float
                        } else {
                            Type::Int
                        };
                        (ty, l.expect(ty)?, r.expect(ty)?)
                    }
                    _ => {
                        return Err(
                            at.error(format!("cannot apply '{text}' to {} and {}", l.ty, r.ty))
                        );
                    }
                };
                (
                    ty,
                    Op::Binary(
                        text.chars().next().unwrap(),
                        Box::new(left),
                        Box::new(right),
                    ),
                )
            }
            Kind::Call(args) => self.call(e.token, args)?,
            Kind::List(items) => {
                let items = items
                    .iter()
                    .map(|e| self.expr(e))
                    .collect::<Result<Vec<_>>>()?;
                let element = match items.first().map(|x| x.ty) {
                    Some(Type::Int) => Type::Float,
                    Some(ty) => ty,
                    None => Type::Mesh, // An empty list takes its type from the annotation.
                };
                let list = element.list(at)?;
                let items = items
                    .into_iter()
                    .map(|e| e.expect(element))
                    .collect::<Result<_>>()?;
                (list, Op::List(items))
            }
        };
        Ok(Expr { ty, at, op })
    }

    fn call(&self, name: Token, args: &[syntax::Arg]) -> Result<(Type, Op)> {
        let sig = self
            .signatures
            .get(name.text)
            .ok_or_else(|| name.at.error(format!("unknown function '{}'", name.text)))?;
        let mut ordered: Vec<Option<Expr>> = (0..sig.params.len()).map(|_| None).collect();
        let mut named = false;
        for (index, arg) in args.iter().enumerate() {
            let at = arg.expr.token.at;
            let slot = if let Some(n) = arg.name {
                named = true;
                sig.params
                    .iter()
                    .position(|p| p.name == n.text)
                    .ok_or_else(|| {
                        n.at.error(format!("unknown argument '{}' to '{}'", n.text, name.text))
                    })?
            } else {
                if named {
                    return Err(at.error("positional argument after a named argument"));
                }
                if index >= ordered.len() {
                    return Err(at.error(format!("too many arguments to '{}'", name.text)));
                }
                index
            };
            let p = &sig.params[slot];
            if ordered[slot].is_some() {
                return Err(at.error(format!("duplicate argument '{}'", p.name)));
            }
            ordered[slot] = Some(self.expr(&arg.expr)?.expect(p.ty)?);
        }
        for (slot, p) in ordered.iter().zip(&sig.params) {
            if slot.is_none() && !p.optional {
                return Err(name
                    .at
                    .error(format!("missing argument '{}' to '{}'", p.name, name.text)));
            }
        }
        let op = match sig.target {
            Target::User(id) => Op::Call(id, ordered),
            Target::Native(kind) => Op::Builtin(kind, ordered.into_iter().flatten().collect()),
        };
        Ok((sig.result, op))
    }
}
