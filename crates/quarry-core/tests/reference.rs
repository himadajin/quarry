use quarry_core::compile;

fn near(a: f32, b: f32) {
    assert!((a - b).abs() < 0.001, "{a} != {b}");
}

#[test]
fn lily_calibrations_preserve_floor_crown_and_handedness() {
    let program = compile(include_str!("../../../examples/lily-reference.qr")).unwrap();
    let refs = program.references().unwrap();
    assert_eq!(refs.len(), 4);
    for (name, x, floor, top, right) in [
        ("front", 543.5, 1314., 114., [1., 0., 0.]),
        ("back", 543.5, 1346., 129., [-1., 0., 0.]),
        ("left", 545., 1344., 132., [0., 0., -1.]),
        ("right", 538., 1344., 132., [0., 0., 1.]),
    ] {
        let r = refs.iter().find(|r| &*r.name == name).unwrap();
        assert_eq!(r.right, right);
        assert_eq!(r.up, [0., 1., 0.]);
        assert_eq!(r.project([0.; 3]), [x, floor]);
        near(r.project([0., 1.582, 0.])[1], top);
        near(r.unproject([x, top], 0.)[1], 1.582);
        near(r.project(right)[0], x + 1. / r.scale);
    }
    let named = |name| refs.iter().find(|r| &*r.name == name).unwrap();
    for source in [
        include_str!("../../../examples/lily-fringe.qr"),
        include_str!("../../../examples/lily-bangs.qr"),
    ] {
        let views = compile(source).unwrap().references().unwrap();
        assert_eq!(views.len(), 3);
        for name in ["front", "left", "right"] {
            let view = views.iter().find(|r| &*r.name == name).unwrap();
            let expected = named(name);
            assert_eq!(
                &*view.path,
                format!("../local/lily-references/image-{name}.png")
            );
            assert_eq!(view.path, expected.path);
            assert_eq!(view.direction, expected.direction);
            assert_eq!(view.origin, expected.origin);
            assert_eq!(view.scale, expected.scale);
        }
    }
    let front = named("front");
    let left = named("left");
    for (mm, expected) in [(-10., 490.12), (0., 482.46), (10., 474.80)] {
        let p = front.unproject([480., 234.], (81.63 + mm) / 1000.);
        near(p[0], -0.08371);
        near(p[1], 1.4238);
        near(front.project(p)[0], 480.);
        near(front.project(p)[1], 234.);
        let [u, v] = left.project(p);
        assert!(
            (u - expected).abs() < 0.01 && (v - 253.20).abs() < 0.01,
            "{u} {v}"
        );
    }
}

#[test]
fn image_points_drive_geometry_without_image_io() {
    let program = compile(
        r#"
        fn front() -> Reference {
            let photo: Image = image("images/正面.v1.png");
            photo.orthographic(direction: Vec3(0,0,-2), origin: Vec2(200,500), scale: mm(2))
        }
        fn references() -> Reference { front() }
        fn main() -> Mesh {
            let r: Reference = front();
            let uv: Vec2 = r.project(Vec3(0.1,0.8,1));
            cube(0.02).translate(r.unproject(uv, depth: mm(20)))
        }
    "#,
    )
    .unwrap();
    let refs = program.references().unwrap();
    assert_eq!(&*refs[0].name, "正面.v1");
    let m = program.evaluate().unwrap();
    for v in m.vertices {
        for (a, b) in v.position.into_iter().zip([0.1, 0.8, 0.02]) {
            near((a - b).abs(), 0.01);
        }
    }
}

#[test]
fn arbitrary_oblique_view_roundtrips() {
    let r = compile(
        r#"
        fn main() -> Mesh { cube(1) }
        fn references() -> [Reference] {
            [orthographic(image("x.png"), Vec3(-1,-2,3), Vec2(-10,42.5), mm(0.125))]
        }
    "#,
    )
    .unwrap()
    .references()
    .unwrap()
    .pop()
    .unwrap();
    for uv in [[0.5, 0.5], [124., 1250.75], [-15., -10.]] {
        for d in [-0.5, 0., 0.5] {
            let p = r.unproject(uv, d);
            let back = r.project(p);
            near(back[0], uv[0]);
            near(back[1], uv[1]);
        }
    }
}

#[test]
fn invalid_calibrations_and_mixed_lists_have_diagnostics() {
    let prefix = "fn main() -> Mesh { cube(1) }\n";
    for item in [
        "fn references() -> [Mesh] { [cube(1)] }",
        "fn references() -> [Reference] { [cube(1)] }",
        "fn references() -> Reference { orthographic(image(\"a\"),Vec3(0,0,1), Vec3(1,2,3),1) }",
        "fn references(n: Int) -> [Reference] { [] }",
    ] {
        assert_eq!(
            compile(&format!("{prefix}{item}"))
                .unwrap_err()
                .location
                .line,
            2
        );
    }
    for (expr, msg) in [
        (
            r#"orthographic(image("a"),Vec3(0,0,0),Vec2(0,0),1)"#,
            "direction",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,1,0),Vec2(0,0),1)"#,
            "direction",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),0)"#,
            "positive",
        ),
        (
            r#"orthographic_height(image("a"),Vec3(0,0,1),Vec2(0,15),20,1)"#,
            "top",
        ),
        (
            r#"orthographic_height(image("a"),Vec3(0,1,1),Vec2(0,15),10,1)"#,
            "horizontal",
        ),
        (
            r#"orthographic_height(image("a"),Vec3(0,0,1),Vec2(0,15),10,-1)"#,
            "positive",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),1,name:"")"#,
            "name",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),1,name:"front, A")"#,
            "comma",
        ),
        (
            r#"orthographic(image("front, A.png"),Vec3(0,0,1),Vec2(0,0),1)"#,
            "name:",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),1,name:" front")"#,
            "whitespace",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),1,name:"front　")"#,
            "whitespace",
        ),
        (
            r#"orthographic(image("a"),Vec3(0,0,1),Vec2(0,0),1)"#,
            "duplicate",
        ),
    ] {
        let program = compile(&format!(
            "{prefix}fn references() -> [Reference] {{ let r: Reference = {expr}; [r,r] }}"
        ))
        .unwrap();
        let err = program.references().unwrap_err();
        assert!(err.message.contains(msg), "{err}");
        assert_eq!(err.location.line, 2);
    }
    let empty = compile(&format!("{prefix}fn references() -> [Reference] {{ [] }}")).unwrap();
    assert!(empty.references().unwrap().is_empty());
}
