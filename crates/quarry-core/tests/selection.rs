use quarry_core::{MeshPart, RenderMesh, Vertex, compile};
use std::sync::Arc;

fn preview(source: &str) -> RenderMesh {
    compile(source).unwrap().evaluate().unwrap()
}

fn close(a: f32, b: f32) {
    assert!((a - b).abs() < 1e-5, "{a} vs {b}");
}

#[test]
fn smooth_falloff_and_zero_weights_on_split_corners() {
    let mesh = preview(
        r#"
        fn main() -> [Mesh] {
            let m: Mesh = cube(2);
            let pick: Selection = m.select_sphere(Vec3(1,1,1), 4);
            [m, m.move(pick, Vec3(0,0,1))]
        }"#,
    );
    assert_eq!(mesh.edit_count(), 16);
    for (i, v) in mesh.vertices[..24].iter().enumerate() {
        let [x, y, z] = v.position;
        let d = ((x - 1.).powi(2) + (y - 1.).powi(2) + (z - 1.).powi(2)).sqrt() / 4.;
        let weight = 1. - d * d * (3. - 2. * d);
        close(mesh.vertices[24 + i].position[2], z + weight);
        assert_eq!(mesh.edit_indices()[i] + 8, mesh.edit_indices()[24 + i]);
    }
    let fixed = preview(
        "fn main() -> Mesh {
        let m: Mesh = cube(2);
        m.move(m.select_ellipsoid(Vec3(1,1,1),Vec3(2,1,1)),Vec3(0,0,0.2))
    }",
    );
    let mut moved = 0;
    for (a, b) in fixed.vertices.iter().zip(&mesh.vertices) {
        if b.position == [1.; 3] {
            assert_eq!(a.position, [1., 1., 1.2]);
            moved += 1;
        } else {
            assert_eq!(a.position, b.position);
        }
    }
    assert_eq!(moved, 3);
}

#[test]
fn hard_selections_include_the_generated_boundary_only() {
    for (shape, pick) in [
        ("sphere(mm(50))", "select_sphere(Vec3(0,0,0),mm(50),core:1)"),
        (
            "sphere(mm(50)).translate(Vec3(0,1.4,0))",
            "select_sphere(Vec3(0,1.4,0),mm(50),core:1)",
        ),
        (
            "capsule(Vec3(0.04,0.07,0.09),0)",
            "select_ellipsoid(Vec3(0,0,0),Vec3(0.04,0.07,0.09),core:1)",
        ),
    ] {
        let m = preview(&format!(
            "fn main() -> Mesh {{
            let m: Mesh = {shape};
            m.highlight(m.{pick},Color(1,0,0))
        }}"
        ));
        assert!(
            m.vertices.iter().all(|v| v.color == [1., 0., 0.]),
            "{shape}"
        );
    }
    for (radius, core) in [("49.999", "1"), ("50", "0.5")] {
        let m = preview(&format!(
            "fn main() -> Mesh {{
            let m: Mesh = sphere(mm(50)).paint(Color(0,0,0));
            m.highlight(m.select_sphere(Vec3(0,0,0),mm({radius}),core:{core}),Color(1,0,0))
        }}"
        ));
        assert!(m.vertices.iter().all(|v| v.color[0] < 1e-6));
    }
}

#[test]
fn selection_algebra_and_precedence() {
    for (expr, expected) in [
        ("a | b", 0.8),
        ("a & b", 0.5),
        ("a - b", 0.3),
        ("b - a", 0.0),
        ("!a", 0.2),
        ("a * b", 0.4),
        ("a * 2", 1.),
        ("2 * a", 1.),
        ("a * -1", 0.),
        ("a * !b", 0.4),
        ("!a | a & b", 0.5),
        ("a - b * b", 0.55),
        ("a & a", 0.8),
    ] {
        let out = preview(&format!(
            "fn main() -> Mesh {{
            let m: Mesh = cube(2);
            let all: Selection = m.select_sphere(Vec3(0,0,0),2,core:1);
            let a: Selection = all * 0.8;
            let b: Selection = all * 0.5;
            m.paint(Color(0,0,0)).highlight({expr},Color(1,0,0))
        }}"
        ));
        for v in out.vertices {
            close(v.color[0], expected);
        }
    }
}

#[test]
fn frozen_weights_reselection_and_sequential_operations() {
    let out = preview(
        "fn pick(m: Mesh) -> Selection { m.select_sphere(Vec3(1,1,1),0.5) }
        fn main() -> [Mesh] {
            let m: Mesh = cube(2);
            let corner: Selection = pick(m);
            let shifted: Mesh = m.translate(Vec3(1,0,0));
            let a: Mesh = shifted.move(corner, Vec3(1,0,0));
            let b: Mesh = shifted.move(pick(shifted), Vec3(1,0,0));
            [a.scale(corner, Vec3(0.5,1,1), pivot:Vec3(1,0,0)), b, m, a]
        }",
    );
    for (i, v) in out.vertices[48..72].iter().enumerate() {
        let x = v.position[0];
        let selected = v.position == [1.; 3];
        assert_eq!(out.vertices[i].position[0], x + 1.);
        assert_eq!(out.vertices[24 + i].position[0], x + 1.);
        assert_eq!(
            out.vertices[72 + i].position[0],
            x + if selected { 2. } else { 1. }
        );
    }
}

#[test]
fn independent_sources_never_match_by_count() {
    for expr in [
        "n.inflate(a,1)",
        "m.move(a|b,Vec3(1,0,0))",
        "n.highlight(b*a,Color(1,0,0))",
    ] {
        let code = format!(
            "fn main() -> Mesh {{
            let m: Mesh = sphere(1);
            let n: Mesh = sphere(1);
            let a: Selection = m.select_sphere(Vec3(0,0,0),2);
            let b: Selection = n.select_sphere(Vec3(0,0,0),2);
            {expr}
        }}"
        );
        let error = compile(&code).unwrap().evaluate().unwrap_err();
        assert_eq!(error.location.line, 6);
        assert!(error.message.contains("topology mismatch"));
    }
}

#[test]
fn selection_sources_follow_import_spelling_even_with_shared_storage() {
    let shared = Arc::new(preview("fn main() -> Mesh { cube(1) }"));
    let run = |path| {
        let source = format!(
            r#"fn main() -> Mesh {{
                let base: Mesh = load_mesh("base.glb");
                let all: Selection = base.select_sphere(Vec3(0,0,0),2);
                load_mesh("{path}").inflate(all,0.1)
            }}"#
        );
        compile(&source)
            .unwrap()
            .evaluate_with(|_| Ok(shared.clone()))
    };
    assert!(run("base.glb").is_ok());
    let mismatch = run("./base.glb").unwrap_err();
    assert!(mismatch.message.contains("selection topology mismatch"));
}

#[test]
fn static_and_runtime_diagnostics() {
    for expr in [
        "m.move(1,Vec3(1,0,0))",
        "m.inflate(!1,2)",
        "m.inflate(a+a,1)",
        "m.inflate(a/2,1)",
        "m.inflate(a|1,2)",
        "cube(1&2)",
        "m.inflate(m,a)",
    ] {
        let code = format!(
            "fn main() -> Mesh {{
            let m: Mesh=cube(1);
            let a: Selection=m.select_sphere(Vec3(0,0,0),1);
            {expr}
        }}"
        );
        assert!(compile(&code).is_err(), "{expr}");
    }
    for (pick, msg) in [
        ("select_sphere(Vec3(0,0,0),0)", "positive"),
        ("select_ellipsoid(Vec3(0,0,0),Vec3(1,-1,1))", "positive"),
        ("select_sphere(Vec3(0,0,0),1,core:1.1)", "core"),
        (r#"select_part("missing")"#, "missing"),
        (r#"select_material("missing")"#, "missing"),
    ] {
        let code = format!("fn main() -> Mesh {{ let m: Mesh=cube(1); m.inflate(m.{pick},1) }}");
        assert!(
            compile(&code)
                .unwrap()
                .evaluate()
                .unwrap_err()
                .message
                .contains(msg)
        );
    }
}

#[test]
fn unreachable_selections_are_lazy() {
    let mesh = preview(
        r#"fn main() -> Mesh {
        let source: Mesh=load_mesh("absent.glb");
        let bad: Selection=source.select_sphere(Vec3(0,0,0),-1);
        let unused: Mesh=source.inflate(bad,1);
        cube(1)
    }"#,
    );
    assert_eq!(mesh.edit_count(), 8);
}

#[test]
fn mirrors_preserve_outward_winding_normals_and_inflation() {
    let result = preview(
        "fn main() -> [Mesh] {
            let m: Mesh = cube(0.1);
            let origin: Vec3 = Vec3(0,0,0);
            let all: Selection = m.select_sphere(origin,1,core:1);
            let x: Mesh = m.scale(all,Vec3(-1,1,1),origin);
            let xy: Mesh = x.scale(all,Vec3(1,-1,1),origin);
            [m, x, xy, x.inflate(all,0.01), m.scale(all,Vec3(-2,-1,-1),origin)]
        }",
    );
    for (part, extent) in [0.05, 0.05, 0.05, 0.05 + 0.01 / 3f32.sqrt(), 0.10]
        .into_iter()
        .enumerate()
    {
        for v in &result.vertices[part * 24..(part + 1) * 24] {
            close(v.position[0].abs(), extent);
            close(v.normal.iter().map(|x| x.abs()).sum(), 1.);
            assert!((0..3).any(|i| v.position[i] * v.normal[i] > 0.));
        }
    }
    for tri in result.indices.as_chunks::<3>().0 {
        let [a, b, c] = [0, 1, 2].map(|i| result.vertices[tri[i] as usize]);
        let cross =
            |j: usize, k: usize| (b.position[j] - a.position[j]) * (c.position[k] - a.position[k]);
        let mut dot = 0.;
        for (i, n) in a.normal.iter().enumerate() {
            let (j, k) = ((i + 1) % 3, (i + 2) % 3);
            dot += (cross(j, k) - cross(k, j)) * n;
        }
        assert!(dot > 0.);
    }
}

#[test]
fn mirror_plane_transforms_authored_normals_even_without_motion() {
    let mut vertices = vec![point(0., 0.), point(1., 0.), point(0., 1.)];
    vertices[0].normal = [0.6, 0., 0.8];
    let input =
        Arc::new(RenderMesh::from_import(vertices, vec![0, 1, 2], vec![0, 1, 2], vec![]).unwrap());
    let result = compile(
        r#"fn main() -> Mesh {
        let m: Mesh = load_mesh("flat.glb");
        let all: Selection = m.select_sphere(Vec3(0,0,0),2,core:1);
        m.scale(all, Vec3(1,1,-2), Vec3(0,0,0))
    }"#,
    )
    .unwrap()
    .evaluate_with(|_| Ok(input.clone()))
    .unwrap();
    assert_eq!(result.indices, [0, 2, 1]);
    assert_eq!(result.vertices[1].normal, [0., 0., -1.]);
    close(result.vertices[0].normal[0], 3. / 13f32.sqrt());
    close(result.vertices[0].normal[2], -2. / 13f32.sqrt());
}

#[test]
fn negative_scale_requires_a_full_selection_and_nonsingular_transform() {
    for (radius, scale) in [("0.1", "-1,1,1"), ("2", "-1,0,1")] {
        let program = compile(&format!(
            "fn main() -> Mesh {{
                let m: Mesh = cube(1);
                let s: Selection = m.select_sphere(Vec3(0.5,0.5,0.5),{radius},core:1);
                m.scale(s,Vec3({scale}),Vec3(0,0,0))
            }}"
        ))
        .unwrap();
        assert!(
            program
                .evaluate()
                .unwrap_err()
                .to_string()
                .contains("negative scale")
        );
    }
}

#[test]
fn inflate_uses_one_direction_per_edit_point_and_preserves_hard_edges() {
    let mesh = preview(
        "fn main() -> Mesh {
        let m: Mesh=cube(2);
        m.inflate(m.select_sphere(Vec3(0,0,0),2,core:1),0.3)
    }",
    );
    for v in &mesh.vertices {
        for x in v.position {
            close(x.abs(), 1. + 0.3 / 3f32.sqrt());
        }
        close(v.normal.iter().map(|x| x.abs()).sum(), 1.);
    }
    let cylinder = preview(
        "fn main() -> Mesh {
        let m: Mesh=cylinder(1,2);
        m.inflate(m.select_sphere(Vec3(0,1,0),1.5),0.1)
    }",
    );
    assert_eq!(cylinder.edit_count(), 98);
    for i in 0..48 {
        assert_eq!(
            cylinder.vertices[i + 48].position,
            cylinder.vertices[i + 145].position
        );
        assert_ne!(
            cylinder.vertices[i + 48].normal,
            cylinder.vertices[i + 145].normal
        );
    }
}

fn point(x: f32, y: f32) -> Vertex {
    Vertex {
        position: [x, y, 0.],
        normal: [0., 0., 1.],
        color: [1.; 3],
    }
}

#[test]
fn material_boundary_shares_position_and_smooth_normal_but_not_color() {
    let vertices = vec![
        point(0., 0.),
        point(1., 0.),
        point(1., 1.),
        point(0., 0.),
        point(1., 1.),
        point(0., 1.),
    ];
    let parts = ["red", "blue"]
        .into_iter()
        .enumerate()
        .map(|(i, name)| MeshPart {
            name: "surface".into(),
            material: Some(name.into()),
            indices: 3 * i..3 * i + 3,
        })
        .collect();
    let original = Arc::new(
        RenderMesh::from_import(vertices, (0..6).collect(), vec![0, 1, 2, 0, 2, 3], parts).unwrap(),
    );
    let result = compile(
        r#"fn main() -> Mesh {
        let m: Mesh=load_mesh("two.glb");
        let a: Selection=m.select_part("surface") * m.select_material("red");
        m.move(a,Vec3(0,0,0.25)).highlight(a,Color(1,0,0))
    }"#,
    )
    .unwrap()
    .evaluate_with(|_| Ok(original.clone()))
    .unwrap();
    assert_eq!(result.edit_count(), 4);
    for (i, j) in [(0, 3), (2, 4)] {
        assert_eq!(result.vertices[i], result.vertices[j]);
        assert_ne!(result.vertices[i].normal, original.vertices[i].normal);
        assert_eq!(result.vertices[i].position[2], 0.25);
    }
    assert_eq!(original.vertices[0].position[2], 0.);
    assert_eq!(result.vertices[5].position, original.vertices[5].position);
    assert_eq!(result.vertices[5].color, original.vertices[5].color);
    assert_eq!(result.indices, original.indices);
    for v in result.vertices {
        close(v.normal.iter().map(|x| x * x).sum(), 1.);
    }
}

#[test]
fn sample_with_no_external_assets() {
    let mesh = preview(include_str!("../../../examples/selection.qr"));
    assert!(mesh.vertices.iter().any(|v| v.position[1] > 0.07));
    assert!(mesh.vertices.iter().any(|v| v.color[2] < 0.1));
}
