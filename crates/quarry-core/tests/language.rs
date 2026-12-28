use quarry_core::{RenderMesh, compile};

fn preview(source: &str) -> RenderMesh {
    compile(source).unwrap().evaluate().unwrap()
}

#[test]
fn statements_end_in_semicolons_and_only_the_tail_returns_a_value() {
    let mesh = preview(
        r#"fn neg(x: Float) -> Float {
            let value: Float = x;
            -value
        }
        fn main() -> Mesh {
            1 + 2;
            let a: Float = 7
                - 4;
            load_mesh("unused.glb");
            let b: Float = neg(a);
            cube(2).translate(Vec3(b, 0, 0))
        }"#,
    );
    assert_eq!(mesh.vertices[0].position[0], -4.0);
    let err = compile("fn main() -> Mesh { 1 / 0; cube(2) }")
        .unwrap()
        .evaluate()
        .unwrap_err();
    assert!(err.message.contains("division by zero"));
    let err = compile("fn main() -> Mesh { missing; cube(2) }").unwrap_err();
    assert!(err.message.contains("unknown binding"));
}

#[test]
fn newlines_never_end_statements_or_supply_a_return_value() {
    for (body, expected) in [
        ("let a: Int = 1\ncube(a)", "expected ';'"),
        ("let a: Int = 1 let b: Int = a; cube(b)", "expected ';'"),
        ("let a: Int = 1\n-a", "expected ';'"),
        ("cube(1)\ncube(2)", "expected ';'"),
        ("cube(1) let a: Int = 1; cube(a)", "expected ';'"),
        ("cube(1);", "remove ';'"),
        ("let a: Int = 1;", "final expression"),
        ("", "final expression"),
        ("; cube(1)", "expected an expression"),
        ("cube(1);; cube(2)", "expected an expression"),
    ] {
        let err = compile(&format!("fn main() -> Mesh {{ {body} }}")).unwrap_err();
        assert!(err.message.contains(expected), "{body}: {err}");
    }
}

#[test]
fn cube_example_is_100_mm_centered_with_flat_normals() {
    let m = preview(include_str!("../../../examples/cube.qr"));
    assert_eq!(m.vertices.len(), 24);
    assert_eq!(m.indices.len(), 36);
    for v in m.vertices {
        assert_eq!(v.position.map(f32::abs), [0.05; 3]);
        assert_eq!(v.normal.map(f32::abs).iter().sum::<f32>(), 1.0);
    }
}

#[test]
fn dimensions_follow_typed_defaults_and_operator_precedence() {
    let code = "
        fn main(a: Float=cm(10), b: Float=a * (1 / 2)) -> Mesh {
            // 3 * 2 + 4 = 10
            let n: Int = 4 + 3 * 2;
            cuboid(Vec3(a, b, mm(n)))
        }";
    let m = preview(code);
    assert_eq!(m.vertices[0].position.map(f32::abs), [0.05, 0.025, 0.005]);
}

#[test]
fn reuse_is_immutable_and_named_arguments_bind_in_callee_scope() {
    let code = "
        fn main() -> [Mesh] {
            let base: Mesh = cube(1);
            let d: Float = 20;
            [base, base.offset(tint: Color(1,0,0), d: 2), offset(base)]
        }
        fn offset(m: Mesh, d: Float=3, tint: Color=Color(0,1,0)) -> Mesh {
            m.paint(tint).translate(Vec3(d,0,0))
        }";
    let m = preview(code);
    let original = m.vertices[0];
    assert_eq!(original.position[0], -0.5);
    for (i, dx, rgb) in [(24, 2., [1., 0., 0.]), (48, 3., [0., 1., 0.])] {
        assert_eq!(m.vertices[i].position[0], original.position[0] + dx);
        assert_eq!(m.vertices[i].color, rgb);
    }
    assert_eq!(m.indices[36], 24);
}

#[test]
fn rotates_about_world_origin_in_source_order() {
    let m = preview("fn main() -> Mesh { cube(2).translate(Vec3(2,0,0)).rotate_y(deg(90)) }");
    for vertex in &m.vertices {
        assert!((-3.001..=-0.999).contains(&vertex.position[2]));
    }
    assert!((m.vertices[0].normal[2] - 1.).abs() < 1e-6);
}

#[test]
fn winding_and_unit_normals_match_on_every_triangle() {
    let m = preview("fn main() -> [Mesh] { [sphere(2),cylinder(1,3),cuboid(Vec3(1,2,3))] }");
    for face in m.indices.as_chunks::<3>().0 {
        let [a, b, c] = [face[0], face[1], face[2]].map(|i| m.vertices[i as usize]);
        let edge = |p: [f32; 3]| -> [f32; 3] { std::array::from_fn(|i| p[i] - a.position[i]) };
        let (u, v) = (edge(b.position), edge(c.position));
        let cross = [
            u[1] * v[2] - u[2] * v[1],
            u[2] * v[0] - u[0] * v[2],
            u[0] * v[1] - u[1] * v[0],
        ];
        for vertex in [a, b, c] {
            let n = vertex.normal;
            let dot = |b: [f32; 3]| n.iter().zip(b).map(|(x, y)| x * y).sum::<f32>();
            assert!(dot(cross) > 0.0);
            assert!((dot(n) - 1.).abs() < 1e-5);
        }
    }
}

#[test]
fn errors_have_locations_even_in_unused_functions() {
    for (code, expected) in [
        (
            "fn main() -> Mesh {\n  let x = cube(1);\n  x\n}",
            "2:9: missing type annotation",
        ),
        (
            "fn main() -> Mesh { cube(1) }\nfn bad() -> Int { 1 / 2 }",
            "2:21: expected Int, found Float",
        ),
        ("fn main(a: Float) -> Mesh {cube(a)}", "1:9: main parameter"),
        ("fn main() -> Mesh { cube() }", "1:21: missing argument"),
        ("fn main() -> Mesh { missing }", "1:21: unknown binding"),
        (
            "fn main() -> Mesh { cube(1) }\n☃",
            "2:1: unexpected character",
        ),
    ] {
        let err = compile(code).unwrap_err().to_string();
        assert!(err.starts_with(expected), "{err} vs {expected}");
    }
}

#[test]
fn rejects_ambiguous_or_incomplete_input() {
    for code in [
        "",
        "fn main(size) -> Mesh {cube(size)}",
        "fn main() { cube(1) }",
        "fn main() -> Mesh { cube(1) } garbage",
        "fn main() -> Mesh { cube(size: 1, size: 2) }",
        "fn main() -> Mesh { cube(radius: 1) }",
        "fn main() -> Mesh { cube(1.1.1) }",
        "fn main() -> Mesh { cube(1) + cube(1) }",
        "fn main() -> Mesh { let a: Int = 1; let a: Int = 2; cube(a) }",
        "fn main() -> Mesh {cube(1).rotate_y(Vec3(1, 2, 3))}",
        "fn main() -> Mesh { cube(",
        "fn main() -> [Mesh] { [cube(1), 1] }",
    ] {
        assert!(compile(code).is_err(), "{code}");
    }
}

#[test]
fn evaluates_only_requested_geometry_and_reports_runtime_failures() {
    preview("fn main() -> Mesh {let unused: Mesh=cube(-1); cube(1)}");
    for (code, message) in [
        ("fn main() -> Mesh {cube(-1)}", "positive"),
        ("fn main() -> Mesh {cube(1/0)}", "division by zero"),
        (
            "fn main() -> Mesh {cube(9223372036854775807+1)}",
            "overflow",
        ),
        ("fn main() -> Mesh {main()}", "depth"),
        ("fn main() -> [Mesh] {[]}", "empty"),
    ] {
        let err = compile(code).unwrap().evaluate().unwrap_err();
        assert!(err.message.contains(message), "{err}");
    }
}

#[test]
fn suggests_the_required_annotation_from_the_actual_rhs() {
    for (rhs, ty) in [
        ("cube(mm(100))", "Mesh"),
        ("[cube(1)]", "[Mesh]"),
        ("1/2", "Float"),
    ] {
        let e = compile(&format!(
            "fn main() -> Mesh {{ let shape = {rhs}; cube(1) }}"
        ))
        .unwrap_err();
        assert!(e.message.contains(&format!("let shape: {ty}")));
    }
}

#[test]
fn repeated_evaluation_of_the_scout_example_is_deterministic() {
    let p = compile(include_str!("../../../examples/scout.qr")).unwrap();
    let first = p.evaluate().unwrap();
    let second = p.evaluate().unwrap();
    assert!(first.indices.len() > 30_000);
    assert_eq!(first.vertices, second.vertices);
    assert_eq!(first.indices, second.indices);
}

#[test]
fn unfinished_edits_and_excessive_nesting_are_diagnostics() {
    let file = include_str!("../../../examples/cube.qr").trim_end();
    for (end, _) in file.char_indices() {
        assert!(compile(&file[..end]).is_err());
    }
    let nested = format!(
        "fn main() -> Mesh {{ cube({}1{}) }}",
        "(".repeat(1000),
        ")".repeat(1000)
    );
    assert!(compile(&nested).unwrap_err().message.contains("nesting"));
}

#[test]
fn asset_is_lazy_shared_and_transformable() {
    let source = r#"fn main() -> [Mesh] {
        let unused: Mesh = load_mesh("missing.glb");
        let name: String = "素体.glb";
        let base: Mesh = load_mesh(name);
        [base, load_mesh(name).translate(Vec3(2, 0, 0)).paint(Color(1, 0, 0))]
    }"#;
    let mut reads = 0;
    let mesh = quarry_core::compile(source)
        .unwrap()
        .evaluate_with(|path| {
            assert_eq!(path, "素体.glb");
            reads += 1;
            Ok(quarry_core::compile("fn main() -> Mesh { cube(1) }")
                .unwrap()
                .evaluate()
                .unwrap()
                .into())
        })
        .unwrap();
    assert_eq!(reads, 1);
    assert_eq!(mesh.vertices.len(), 48);
    assert_eq!(mesh.vertices[24].position[0], 1.5);
    assert_eq!(mesh.vertices[24].color, [1., 0., 0.]);
    assert!(quarry_core::compile("fn main() -> Mesh { load_mesh(1) }").is_err());
}
