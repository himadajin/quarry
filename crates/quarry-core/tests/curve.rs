use quarry_core::{RenderMesh, compile};
use std::collections::HashMap;

mod lily;
use lily::{FRINGE, named, replace_once};
const FREE: &str = include_str!("../../../examples/curve.qr");
const SIDES: usize = 16;
const STEPS: usize = 12;

type V = [f32; 3];

fn render(source: &str) -> RenderMesh {
    compile(source).unwrap().evaluate().unwrap()
}

fn near(a: f32, b: f32, tolerance: f32) {
    assert!((a - b).abs() < tolerance, "{a} != {b} (±{tolerance})");
}

fn sub(a: V, b: V) -> V {
    std::array::from_fn(|i| a[i] - b[i])
}

fn dot(a: V, b: V) -> f32 {
    a.into_iter().zip(b).map(|(x, y)| x * y).sum()
}

fn cross(a: V, b: V) -> V {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}

fn check_strand(mesh: &RenderMesh) {
    check_strands(mesh, 1);
}

// Check closed, genus-zero components including edit edges across split caps.
fn check_strands(mesh: &RenderMesh, count: usize) {
    let mut edges = HashMap::new();
    for v in &mesh.vertices {
        assert!(v.position.iter().all(|v| v.is_finite()));
        near(dot(v.normal, v.normal), 1., 0.00001);
    }
    for (index, &triangle) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
        let verts = triangle.map(|j| mesh.vertices[j as usize]);
        let [a, b, c] = verts.map(|v| v.position);
        let normal = cross(sub(b, a), sub(c, a));
        for v in verts {
            assert!(
                dot(normal, v.normal) > 0.,
                "bad winding or normal at triangle {index}"
            );
        }
        let edit = triangle.map(|j| mesh.edit_indices()[j as usize]);
        for i in 0..3 {
            let (x, y) = (edit[i], edit[(i + 1) % 3]);
            assert_ne!(x, y);
            let (uses, winding) = edges.entry((x.min(y), x.max(y))).or_insert((0, 0));
            *uses += 1;
            *winding += if x < y { 1 } else { -1 };
        }
    }
    assert!(edges.values().all(|&v| v == (2, 0)));
    assert_eq!(
        mesh.edit_count() + mesh.indices.len() / 3,
        edges.len() + 2 * count
    );
}

#[test]
fn lily_full_bangs_retain_closed_locks_and_the_front_design() {
    // Exercise the unmodified assembly. The stand-in for the dressed model
    // is a closed cube outside the central strip used to identify the tip.
    let program = compile(include_str!("../../../examples/lily-bangs.qr")).unwrap();
    let refs = program.references().unwrap();
    let (snapshot, mesh) = program
        .snapshot(|path| {
            assert_eq!(path, "../local/lily-bangs-base.glb");
            Ok(render("fn main() -> Mesh { cube(mm(10)).translate(Vec3(1,0,0)) }").into())
        })
        .unwrap();
    check_strands(&mesh, 14 + 1);
    assert_eq!(mesh.strand_end(), None);
    let mut batch = snapshot.variants("tipDepth").unwrap();
    let mut previous = None;
    for depth in [-24., -20., -14.] {
        let mesh = batch.evaluate(depth / 1000.).unwrap();
        // The center lock must have a unique lowest vertex within 20 mm
        // of the midline. Its front projection independently checks identity.
        let strip = || {
            mesh.vertices
                .iter()
                .map(|v| v.position)
                .filter(|p| p[0].abs() < 0.02)
        };
        let tip = strip().min_by(|a, b| a[1].total_cmp(&b[1])).unwrap();
        assert_eq!(strip().filter(|p| p[1] == tip[1]).count(), 1);
        let [u, v] = named(&refs, "front").project(tip);
        near(u, 541., 0.001);
        near(v, 249., 0.001);
        let side = named(&refs, "left").project(tip)[0];
        if let Some((z, x)) = previous {
            near(x - side, (depth as f32 - z) * 1212. / 1582., 0.001);
        }
        previous = Some((depth as f32, side));
    }
}

fn center(mesh: &RenderMesh, sample: usize) -> V {
    let position = |i: usize| mesh.vertices[sample * SIDES + i].position;
    std::array::from_fn(|i| (position(0)[i] + position(SIDES / 2)[i]) / 2.)
}

#[test]
fn lily_pixels_hit_the_dome_and_straight_section_then_sweep_one_lock() {
    let program = compile(FRINGE).unwrap();
    let refs = program.references().unwrap();
    let mesh = program.evaluate().unwrap();
    check_strand(&mesh);
    // The helper surface isn't part of the result. A single cap shares all
    // of its rim edits and the taper terminates in exactly one vertex.
    assert_eq!(mesh.edit_count(), 3 * STEPS * SIDES + 2);
    assert_eq!(mesh.vertices.len(), mesh.edit_count() + SIDES);
    assert_eq!(mesh.indices.len() / 3, 6 * STEPS * SIDES);
    for (i, uv) in [[536., 126.], [502., 160.], [484., 198.], [480., 234.]]
        .into_iter()
        .enumerate()
    {
        let p = if i == 3 {
            mesh.vertices[3 * STEPS * SIDES].position
        } else {
            center(&mesh, i * STEPS)
        };
        let back = named(&refs, "front").project(p);
        near(back[0], uv[0], 0.0002);
        near(back[1], uv[1], 0.0002);
        let x = (uv[0] - 543.5) * 1582. / 1200.;
        let y = (1314. - uv[1]) * 1582. / 1200.;
        let z =
            -3. + 126. * (1. - (x / 113.).powi(2) - ((y - 1455.).max(0.) / 127.).powi(2)).sqrt();
        near(p[0] * 1000., x, 0.0003);
        near(p[1] * 1000., y, 0.0003);
        // The separate tolerance in mm accounts for the triangulated shell.
        near(p[2] * 1000., z, 0.05);
        println!(
            "point {} = {p:?}, shell error {:.5} mm",
            i + 1,
            p[2] * 1000. - z
        );
    }
}

#[test]
fn lily_tip_changes_side_view_without_drifting_in_the_front_view() {
    let mut previous = None;
    for (mm, side_u) in [(-10, 490.12), (0, 482.46), (10, 474.80)] {
        let program = lily::fringe_at(mm);
        let refs = program.references().unwrap();
        let mesh = program.evaluate().unwrap();
        check_strand(&mesh);
        let tip = mesh
            .vertices
            .iter()
            .min_by(|a, b| a.position[1].total_cmp(&b.position[1]))
            .unwrap()
            .position;
        assert_eq!(mesh.strand_end(), Some(tip));
        let [u, v] = named(&refs, "front").project(tip);
        let [s, t] = named(&refs, "left").project(tip);
        near(u, 480., 0.0001);
        near(v, 234., 0.0002);
        near(s, side_u, 0.01);
        near(t, 253.20, 0.001);
        near(tip[2] * 1000., 81.6328 + mm as f32, 0.001);
        if let Some(last) = previous {
            near(last - s, 10. * 1212. / 1582., 0.0001);
        }
        previous = Some(s);
        println!("tip {mm:+} mm: front ({u}, {v}), left ({s}, {t})");
    }
}

#[test]
fn free_curve_and_section_profiles_are_editable_and_deterministic() {
    let mesh = render(FREE);
    check_strand(&mesh);
    assert_eq!(mesh.vertices, render(FREE).vertices);
    for (j, (width, height)) in [(8., 4.), (34., 12.), (29., 9.)].into_iter().enumerate() {
        let section = &mesh.vertices[j * STEPS * SIDES..];
        let span = |i: usize| {
            let d = sub(section[i].position, section[i + SIDES / 2].position);
            dot(d, d).sqrt() * 1000.
        };
        near(span(0), width, 0.001);
        near(span(SIDES / 4), height, 0.001);
    }
    let path = "curve([Vec3(0,0,0), Vec3(0,1,0), Vec3(0,2,0)])";
    for sizes in ["[0.1,0.2,0.1]", "[0,0.2,0.1]", "[0,0.2,0]"] {
        check_strand(&render(&format!(
            "fn main()->Mesh {{ {path}.strand({sizes},{sizes}) }}"
        )));
    }
    let two = render(&format!(
        "fn main()->[Curve] {{ let c: Curve={path}; [c,c] }}"
    ));
    let one = render(&format!("fn main()->Curve {{ {path} }}"));
    check_strand(&one);
    assert_eq!(two.vertices, one.vertices.repeat(2));
    let changed = render(&format!(
        "fn main()->Mesh {{
        let m: Mesh = {path}.strand([0.1,0.1,0],[0.1,0.1,0]);
        let s: Selection = m.select_sphere(Vec3(0,0,0), 0.08, core: 1);
        m.move(s, Vec3(0.01,0,0))
    }}"
    ));
    check_strand(&changed);
    for i in 0..SIDES {
        let rim = changed.vertices.len() - SIDES + i;
        assert_eq!(changed.edit_indices()[i], changed.edit_indices()[rim]);
        assert_eq!(changed.vertices[i].position, changed.vertices[rim].position);
    }
}

const CAMERA: &str = r#"
    fn front() -> Reference {
        orthographic(image("front.png"), Vec3(0,0,-1), Vec2(0,0), mm(1))
    }
"#;

#[test]
fn thickness_follows_the_guide_normal_and_twist_about_the_tangent() {
    // Two ways to set the same initial frame. The points run up the image
    // (+Y), so a positive twist turns the thickness from +Z towards +X.
    for path in [
        "curve([Vec3(0,-0.01,0),Vec3(0,0.01,0)], normal:Vec3(1,0,1))",
        // Stay to the right of the box's sharp front edge at u = 0.
        "front().project_curve(cube(0.1).rotate_y(deg(45)), [Vec2(10,10),Vec2(10,-10)])",
    ] {
        let mesh = render(&format!(
            "{CAMERA}fn main()->Mesh {{
                {path}.strand([mm(4),mm(4)], [mm(2),mm(2)], twist:deg(90))
            }}"
        ));
        check_strand(&mesh);
        for i in 0..=STEPS {
            let (sin, cos) = (45. + 90. * i as f32 / STEPS as f32).to_radians().sin_cos();
            let point = mesh.vertices[i * SIDES + SIDES / 4].position;
            let thickness = sub(point, center(&mesh, i));
            for (actual, expected) in thickness.into_iter().zip([sin, 0., cos]) {
                near(actual * 1000., expected, 0.00001);
            }
        }
    }
}

#[test]
fn first_hit_uses_deformed_world_positions_even_behind_the_origin() {
    let code = format!(
        r#"{CAMERA}
        fn main() -> Mesh {{
            let box: Mesh = cube(mm(100)).translate(Vec3(0,0,-mm(250)));
            let all: Selection = box.select_sphere(Vec3(0,0,0), mm(500), core: 1);
            let target: Mesh = box.move(all, Vec3(0,0,mm(20)));
            let p: Curve = front().project_curve(target,[Vec2(0,-20), Vec2(0,0)]);
            p.strand([mm(8),0], [mm(4),0])
        }}"#
    );
    let mesh = render(&code);
    // Front face at -180 mm. The endpoint is on a diagonal shared by two
    // triangles, with split normals at the box corners.
    near(center(&mesh, 0)[2], -0.18, 0.000001);
    near(mesh.vertices[STEPS * SIDES].position[2], -0.18, 0.000001);
    check_strand(&mesh);
}

#[test]
fn projected_curves_are_lazy_share_assets_and_accept_back_faces() {
    let source = format!(
        r#"{CAMERA}
        fn main() -> [Mesh] {{
            let unused: Curve = front().project_curve(load_mesh("skip.glb"), []);
            let p: Curve = front().project_curve(load_mesh("target.glb"),
                [Vec2(0,-10), Vec2(0,10)], offsets: [0, mm(3)]);
            let m: Mesh = p.strand([mm(3),0], [mm(2),0]);
            [m, p.strand([mm(4),0], [mm(2),0])]
        }}"#
    );
    let mut reads = 0;
    let mesh = compile(&source)
        .unwrap()
        .evaluate_with(|path| {
            reads += 1;
            assert_eq!(path, "target.glb");
            let vertices = [[-0.1, -0.1, 0.5], [0., 0.1, 0.5], [0.1, -0.1, 0.5]].map(|position| {
                quarry_core::Vertex {
                    position,
                    normal: [0., 0., -1.],
                    color: [1.; 3],
                }
            });
            // The last triangle is degenerate and cannot replace the valid hit.
            Ok(RenderMesh::from_import(
                vertices.to_vec(),
                vec![0, 1, 2, 0, 0, 0],
                vec![0, 1, 2],
                vec![],
            )?
            .into())
        })
        .unwrap();
    assert_eq!(reads, 1);
    let count = mesh.vertices.len() / 2;
    for i in [0, count] {
        near(
            mesh.vertices[i + STEPS * SIDES].position[2],
            0.503,
            0.000001,
        );
    }
}

#[test]
fn offsets_follow_the_view_ray_for_side_and_oblique_images() {
    for (direction, expected) in [("-1,0,0", [1., 0., 0.]), ("-1,-1,-1", [1., 1., 1.])] {
        let code = format!(
            r#"
            fn references() -> Reference {{
                orthographic(image("guide"), Vec3({direction}), Vec2(100,100), mm(1))
            }}
            fn main() -> Mesh {{
                let path: Curve = references().project_curve(cube(2),
                    [Vec2(90,100),Vec2(100,100)], offsets:[0,mm(10)]);
                path.strand([mm(1),0], [mm(1),0])
            }}"#
        );
        let p = compile(&code).unwrap();
        let r = p.references().unwrap().pop().unwrap();
        let tip = p.evaluate().unwrap().vertices[STEPS * SIDES].position;
        for i in 0..3 {
            near(tip[i], expected[i] - 0.01 * r.direction[i], 0.000001);
        }
        for px in r.project(tip) {
            near(px, 100., 0.0002);
        }
    }
}

#[test]
fn misses_report_the_original_index_pixel_and_reference() {
    let code = replace_once(FRINGE, "Vec2(484, 198)", "Vec2(999, 198)");
    let code = replace_once(&code, "Vec2(480, 234)", "Vec2(1, 234)");
    let err = compile(&code).unwrap().evaluate().unwrap_err();
    assert!(
        code.lines()
            .nth(err.location.line - 1)
            .unwrap()
            .contains("project_curve")
    );
    assert!(err.message.contains("control point 3 (999, 198)"), "{err}");
    assert!(err.message.contains("'front'"), "{err}");
    assert!(err.message.contains("missed"), "{err}");
}

#[test]
fn invalid_curve_inputs_have_source_diagnostics() {
    for expr in [
        "curve([Vec2(1,2),Vec2(2,3)])",
        "curve([Vec3(0,0,0),cube(1)])",
        "curve([Vec3(0,0,0),Vec3(0,1,0)],normal:1)",
        "curve([]).strand([1,0],[Vec2(1,1)])",
        "front().project_curve(cube(1),[Vec3(0,0,0)])",
        "front().project_curve(cube(1),[Vec2(0,0)],offsets:1)",
        "[curve([]),cube(1)]",
    ] {
        let code = format!("{CAMERA}fn main()->Curve {{ {expr} }}");
        assert!(compile(&code).is_err(), "{expr}");
    }
    let path = "curve([Vec3(0,0,0), Vec3(0,1,0)])";
    for (expr, message) in [
        ("curve([])", "control points"),
        ("curve([Vec3(0,0,0),Vec3(0,0,0)])", "coincide"),
        ("curve([Vec3(0,0,0),Vec3(0,1,0),Vec3(0,0,0)])", "reverses"),
        ("curve([Vec3(0,0,0),Vec3(0,1,0)],Vec3(0,2,0))", "normal"),
        (
            "front().project_curve(cube(1),[Vec2(0,0),Vec2(1,2)], offsets:[1])",
            "depth offsets",
        ),
    ] {
        let code = format!("{CAMERA}fn main()->Curve {{ {expr} }}");
        let err = compile(&code).unwrap().evaluate().unwrap_err();
        assert!(err.message.contains(message), "{err}");
    }
    for (args, message) in [
        ("[1,0],[1]", "per control point"),
        ("[0,0],[0,0]", "nonzero"),
        ("[1,-1],[1,0]", "point 2"),
        ("[0,1],[1,1]", "point 1"),
    ] {
        let code = format!("fn main()->Mesh {{\n {path}.strand({args}) }}");
        let err = compile(&code).unwrap().evaluate().unwrap_err();
        assert_eq!(err.location.line, 2);
        assert!(err.message.contains(message), "{err}");
    }
    for expr in [
        "capsule(Vec3(1,-1,1),0)",
        "capsule(Vec3(1,1,1),-1)",
        "curve([Vec3(0,0,0),Vec3(0,1,0),Vec3(0,2,0)]).strand([1,0,1],[1,0,1])",
    ] {
        assert!(
            compile(&format!("fn main()->Mesh {{ {expr} }}"))
                .unwrap()
                .evaluate()
                .is_err()
        );
    }
}
