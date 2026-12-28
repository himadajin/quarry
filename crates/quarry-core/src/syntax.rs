use crate::{Location, Result};

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Token<'a> {
    pub text: &'a str,
    pub at: Location,
}

#[derive(Clone, Copy)]
pub(crate) struct TypeName<'a> {
    pub text: &'a str,
    pub at: Location,
    pub list: bool,
}

pub(crate) struct Function<'a> {
    pub name: Token<'a>,
    pub params: Vec<Param<'a>>,
    pub result: TypeName<'a>,
    pub statements: Vec<Statement<'a>>,
    pub body: Expr<'a>,
}

pub(crate) struct Param<'a> {
    pub name: Token<'a>,
    pub ty: TypeName<'a>,
    pub default: Option<Expr<'a>>,
}

pub(crate) enum Statement<'a> {
    Let {
        name: Token<'a>,
        // Keep a missing annotation's location for a type-aware diagnostic.
        ty: std::result::Result<TypeName<'a>, Location>,
        value: Expr<'a>,
    },
    Discard(Expr<'a>),
}

pub(crate) struct Expr<'a> {
    pub token: Token<'a>,
    pub kind: Kind<'a>,
    // Bound tree height even for left-associative operators and UFCS chains.
    height: usize,
}

pub(crate) enum Kind<'a> {
    Atom,
    Unary(Box<Expr<'a>>),
    Binary(Box<Expr<'a>>, Box<Expr<'a>>),
    Call(Vec<Arg<'a>>),
    List(Vec<Expr<'a>>),
}

pub(crate) struct Arg<'a> {
    pub name: Option<Token<'a>>,
    pub expr: Expr<'a>,
}

fn lex(source: &str) -> Result<Vec<Token<'_>>> {
    let mut out = Vec::new();
    let mut at = Location { line: 1, column: 1 };
    for (i, line) in source.split('\n').enumerate() {
        let mut rest = line;
        loop {
            rest = rest.trim_start_matches(|c: char| c.is_ascii_whitespace());
            // Columns are UTF-8 byte offsets, including inside string literals.
            at = Location {
                line: i + 1,
                column: line.len() - rest.len() + 1,
            };
            let Some(first) = rest.as_bytes().first() else {
                break;
            };
            if rest.starts_with("//") {
                break;
            }
            let len = match first {
                b'"' => {
                    let n = rest[1..]
                        .find('"')
                        .ok_or_else(|| at.error("unterminated string"))?
                        + 2;
                    if rest[..n].contains(['\\', '\0']) {
                        return Err(at.error("string escapes and NUL are not supported"));
                    }
                    n
                }
                b'a'..=b'z' | b'A'..=b'Z' | b'_' => rest
                    .bytes()
                    .take_while(|x| x.is_ascii_alphanumeric() || *x == b'_')
                    .count(),
                b'0'..=b'9' => {
                    let mut n = rest.bytes().take_while(u8::is_ascii_digit).count();
                    if rest[n..].starts_with('.')
                        && rest.as_bytes().get(n + 1).is_some_and(u8::is_ascii_digit)
                    {
                        n += 1 + rest[n + 1..].bytes().take_while(u8::is_ascii_digit).count();
                    }
                    n
                }
                b'-' if rest.starts_with("->") => 2,
                b'(' | b')' | b'{' | b'}' | b'[' | b']' | b':' | b',' | b'=' | b'.' | b'+'
                | b'-' | b'*' | b'/' | b';' | b'!' | b'|' | b'&' => 1,
                _ => {
                    return Err(at.error(format!(
                        "unexpected character {:?}",
                        rest.chars().next().unwrap()
                    )));
                }
            };
            if out.len() >= 100_000 {
                return Err(at.error("too many tokens in this file"));
            }
            out.push(Token {
                text: &rest[..len],
                at,
            });
            rest = &rest[len..];
        }
    }
    out.push(Token { text: "", at });
    Ok(out)
}

pub(crate) fn parse(source: &str) -> Result<Vec<Function<'_>>> {
    let mut parser = Parser {
        tokens: lex(source)?,
        index: 0,
    };
    let mut functions = Vec::new();
    while !parser.peek().text.is_empty() {
        functions.push(parser.function()?);
    }
    Ok(functions)
}

struct Parser<'a> {
    tokens: Vec<Token<'a>>,
    index: usize,
}

const MAX_DEPTH: usize = 64;

impl<'a> Parser<'a> {
    fn peek(&self) -> Token<'a> {
        self.tokens[self.index]
    }

    fn eat(&mut self, text: &str) -> bool {
        if self.peek().text != text {
            return false;
        }
        self.index += 1;
        true
    }

    fn require(&mut self, text: &str) -> Result<()> {
        if self.eat(text) {
            return Ok(());
        }
        let t = self.peek();
        let found = if t.text.is_empty() {
            "end of file".into()
        } else {
            format!("'{}'", t.text)
        };
        Err(t.at.error(format!("expected '{text}', found {found}")))
    }

    fn name(&mut self) -> Result<Token<'a>> {
        let t = self.peek();
        if !t
            .text
            .starts_with(|c: char| c.is_ascii_alphabetic() || c == '_')
            || matches!(
                t.text,
                "fn" | "let" | "if" | "else" | "struct" | "enum" | "import"
            )
        {
            return Err(t.at.error("expected an identifier"));
        }
        self.index += 1;
        Ok(t)
    }

    fn ty(&mut self) -> Result<TypeName<'a>> {
        let at = self.peek().at;
        let list = self.eat("[");
        let text = self.name()?.text;
        if list {
            self.require("]")?;
        }
        Ok(TypeName { text, at, list })
    }

    fn annotation(&mut self, name: Token<'a>) -> Result<TypeName<'a>> {
        if !self.eat(":") {
            return Err(self.peek().at.error(format!(
                "missing type annotation for '{}' (expected ': Type')",
                name.text
            )));
        }
        self.ty()
    }

    fn function(&mut self) -> Result<Function<'a>> {
        self.require("fn")?;
        let name = self.name()?;
        self.require("(")?;
        let mut params = Vec::new();
        while !self.eat(")") {
            let name = self.name()?;
            let ty = self.annotation(name)?;
            let default = if self.eat("=") {
                Some(self.expr(0, 0)?)
            } else {
                None
            };
            params.push(Param { name, ty, default });
            if !self.eat(",") {
                self.require(")")?;
                break;
            }
        }
        self.require("->")?;
        let result = self.ty()?;
        self.require("{")?;
        let mut statements = Vec::new();
        let body = loop {
            let token = self.peek();
            if token.text == "}" {
                return Err(token.at.error("expected a final expression before '}'"));
            }
            if token.text == ";" {
                return Err(token.at.error("expected an expression before ';'"));
            }
            if self.eat("let") {
                let name = self.name()?;
                let ty = if self.peek().text == "=" {
                    Err(self.peek().at)
                } else {
                    Ok(self.annotation(name)?)
                };
                self.require("=")?;
                let value = self.expr(0, 0)?;
                if !self.eat(";") {
                    return Err(self.peek().at.error(format!(
                        "expected ';' after let binding '{}' (newlines do not end statements)",
                        name.text
                    )));
                }
                statements.push(Statement::Let { name, ty, value });
                continue;
            }
            let value = self.expr(0, 0)?;
            if self.eat("}") {
                break value;
            }
            let end = self.peek();
            if !self.eat(";") {
                return Err(end
                    .at
                    .error("expected ';' after statement or '}' after final expression"));
            }
            if self.peek().text == "}" {
                return Err(end
                    .at
                    .error("missing final expression: remove ';' to return this value"));
            }
            statements.push(Statement::Discard(value));
        };
        Ok(Function {
            name,
            params,
            result,
            statements,
            body,
        })
    }

    fn expr(&mut self, min_prec: usize, depth: usize) -> Result<Expr<'a>> {
        let t = self.peek();
        if depth >= MAX_DEPTH {
            return Err(t.at.error("expression nesting limit exceeded"));
        }
        let mut lhs = if self.eat("-") || self.eat("!") {
            let x = self.expr(5, depth + 1)?;
            Expr {
                token: t,
                height: 1 + x.height,
                kind: Kind::Unary(Box::new(x)),
            }
        } else if self.eat("(") {
            let inner = self.expr(0, depth + 1)?;
            self.require(")")?;
            inner
        } else if self.eat("[") {
            let mut items = Vec::new();
            let mut height = 1;
            while !self.eat("]") {
                let item = self.expr(0, depth + 1)?;
                height = height.max(item.height + 1);
                items.push(item);
                if !self.eat(",") {
                    self.require("]")?;
                    break;
                }
            }
            Expr {
                token: t,
                height,
                kind: Kind::List(items),
            }
        } else if t.text.starts_with(|c: char| c.is_ascii_digit() || c == '"') {
            self.index += 1;
            Expr {
                token: t,
                height: 1,
                kind: Kind::Atom,
            }
        } else {
            let name = self.name()?;
            if self.peek().text == "(" {
                self.call(name, None, depth)?
            } else {
                Expr {
                    token: name,
                    height: 1,
                    kind: Kind::Atom,
                }
            }
        };

        loop {
            let op = self.peek();
            if lhs.height > MAX_DEPTH {
                return Err(op.at.error("expression nesting limit exceeded"));
            }
            if self.eat(".") {
                let name = self.name()?;
                lhs = self.call(name, Some(lhs), depth)?;
                continue;
            }
            let prec = match op.text {
                "|" => 1,
                "&" => 2,
                "+" | "-" => 3,
                "*" | "/" => 4,
                _ => break,
            };
            if prec < min_prec {
                break;
            }
            self.index += 1;
            let rhs = self.expr(prec + 1, depth + 1)?;
            lhs = Expr {
                token: op,
                height: lhs.height.max(rhs.height) + 1,
                kind: Kind::Binary(Box::new(lhs), Box::new(rhs)),
            };
        }
        Ok(lhs)
    }

    fn call(
        &mut self,
        token: Token<'a>,
        receiver: Option<Expr<'a>>,
        depth: usize,
    ) -> Result<Expr<'a>> {
        self.require("(")?;
        let mut args = Vec::new();
        if let Some(expr) = receiver {
            args.push(Arg { name: None, expr });
        }
        while !self.eat(")") {
            let name = if self
                .tokens
                .get(self.index + 1)
                .is_some_and(|t| t.text == ":")
            {
                let n = self.name()?;
                self.require(":")?;
                Some(n)
            } else {
                None
            };
            args.push(Arg {
                name,
                expr: self.expr(0, depth + 1)?,
            });
            if !self.eat(",") {
                self.require(")")?;
                break;
            }
        }
        let height = args.iter().map(|a| a.expr.height).max().unwrap_or(0) + 1;
        Ok(Expr {
            token,
            height,
            kind: Kind::Call(args),
        })
    }
}
