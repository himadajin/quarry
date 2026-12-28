use quarry_core::{RenderMesh, Snapshot, compile};
use std::sync::Arc;

const LILY: &str = include_str!("../../../examples/lily-fringe.qr");

fn snapshot(code: &str) -> (Arc<Snapshot>, RenderMesh) {
    compile(code)
        .unwrap()
        .snapshot(|_| panic!("unexpected import"))
        .unwrap()
}

fn same(a: &RenderMesh, b: &RenderMesh) {
    assert_eq!(a.vertices, b.vertices);
    assert_eq!(a.indices, b.indices);
    assert_eq!(a.edit_indices(), b.edit_indices());
    assert_eq!(a.strand_end(), b.strand_end());
}

#[test]
fn lily_batch_matches_separate_evaluations_and_reuses_only_the_hits() {
    let (base, shown) = snapshot(LILY);
    let mut variants = base.variants("tipDepth").unwrap();
    for (i, (depth, u)) in [(-10, 490.12), (0, 482.46), (10, 474.80), (-10, 490.12)]
        .into_iter()
        .enumerate()
    {
        let model = variants.evaluate(f64::from(depth) / 1000.).unwrap();
        assert_eq!(variants.reused_projections(), usize::from(i != 0));
        assert_eq!(variants.evaluated_nodes(), if i == 0 { 6 } else { 3 });
        let code = LILY.replace(
            "fn main(tipDepth: Float = mm(0))",
            &format!("fn main(tipDepth: Float = mm({depth}))"),
        );
        let independent = compile(&code).unwrap();
        same(&model, &independent.evaluate().unwrap());
        let tip = model.strand_end().unwrap();
        let refs = independent.references().unwrap();
        for (reference, uv) in refs.iter().zip([[480., 234.], [u, 253.2]]) {
            for (actual, expected) in reference.project(tip).into_iter().zip(uv) {
                assert!((actual - expected).abs() < 0.005);
            }
        }
    }
    let mut other = base.variants("tipDepth").unwrap();
    same(&shown, &other.evaluate(0.).unwrap());
    assert_eq!(other.reused_projections(), 0);
}

#[test]
fn typed_arguments_change_dependent_defaults_only_for_the_entry_call() {
    let (base, shown) = snapshot("fn main(a: Int = 2, b: Float = mm(a) * 3) -> Mesh { cube(b) }");
    let mut a = base.variants("a").unwrap();
    let mut b = base.variants("b").unwrap();
    assert!(a.evaluate(0.5).unwrap_err().message.contains("Int"));
    assert!(a.evaluate(-2.).unwrap_err().message.contains("positive"));
    assert!(b.evaluate(f64::INFINITY).is_err());
    same(&a.evaluate(4.).unwrap(), &b.evaluate(0.012).unwrap());
    same(&a.evaluate(2.).unwrap(), &shown);
    same(&b.evaluate(0.006).unwrap(), &shown);
    let error = base.variants("missing").err().unwrap();
    assert!(error.message.contains("available: a, b"));
    let (base, _) = snapshot("fn main(tint: Color = Color(1,0,1)) -> Mesh { cube(1).paint(tint) }");
    assert!(
        base.variants("tint")
            .err()
            .unwrap()
            .message
            .contains("Color")
    );
}

#[test]
fn moving_inputs_invalidate_cached_rays_and_failures_are_local() {
    let code = r#"
        fn main(x:Float=0, z:Float=0, u:Float=0, s:Float=0.001, offset:Float=0) -> Mesh {
            let r:Reference = orthographic(image("a.png"), Vec3(0,0,-1), Vec2(0,0), s);
            let m:Mesh = cube(0.1).translate(Vec3(x,0,z));
            r.project_curve(m,[Vec2(0,-10),Vec2(u,0)], [0,offset]).strand([mm(5),0],[mm(3),0])
        }
    "#;
    let (base, shown) = snapshot(code);
    for (param, first, bad, point) in [("x", 0., 1., 1), ("u", 0., 70., 2), ("s", 0.001, 0.1, 1)] {
        let mut batch = base.variants(param).unwrap();
        same(&batch.evaluate(first).unwrap(), &shown);
        let err = batch.evaluate(bad).unwrap_err();
        assert!(
            err.message.contains(&format!("control point {point}")),
            "{err}"
        );
        assert_eq!(batch.reused_projections(), 0);
        same(&batch.evaluate(first).unwrap(), &shown);
    }
    let mut z = base.variants("z").unwrap();
    for value in [0., 0.01, 0.02] {
        let tip = z.evaluate(value).unwrap().strand_end().unwrap();
        assert!((tip[2] - 0.05 - value as f32).abs() < 1e-6);
        assert_eq!(z.reused_projections(), 0);
    }
    let mut offset = base.variants("offset").unwrap();
    same(&offset.evaluate(0.).unwrap(), &shown);
    assert!(offset.evaluate(1e10).is_err());
    same(&offset.evaluate(0.).unwrap(), &shown);
    assert_eq!(offset.reused_projections(), 1);
}

#[test]
fn imports_are_frozen_and_measured_endpoints_follow_final_geometry() {
    let source = r#"
        fn main(lift: Float = 0) -> [Mesh] {
            let p: Curve = curve([Vec3(0,0,0),Vec3(0,1,0)]);
            let m: Mesh = p.strand([0.1,0.1], [0.05,0.05]);
            let s: Selection = m.select_sphere(Vec3(0,1,0),0.2,core:1);
            [load_mesh("base.glb"), m.move(s,Vec3(0,lift,0)).translate(Vec3(1,0,2))]
        }
    "#;
    let mut reads = 0;
    let (base, shown) = compile(source)
        .unwrap()
        .snapshot(|path| {
            reads += 1;
            assert_eq!(path, "base.glb");
            Ok(Arc::new(
                compile("fn main()->Mesh { cube(5) }")
                    .unwrap()
                    .evaluate()
                    .unwrap(),
            ))
        })
        .unwrap();
    let mut batch = base.variants("lift").unwrap();
    drop(base);
    same(&batch.evaluate(0.).unwrap(), &shown);
    for amount in [-0.01, 0., 0.01] {
        let mesh = batch.evaluate(amount).unwrap();
        let p = mesh.strand_end().unwrap();
        assert_eq!(p, [1., 1. + amount as f32, 2.]);
    }
    assert_eq!(reads, 1);
    let multi = source.replace("load_mesh(\"base.glb\")", "m");
    assert_eq!(snapshot(&multi).1.strand_end(), None);
}
