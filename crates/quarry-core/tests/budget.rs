use quarry_core::{RenderMesh, Vertex, compile};
use std::sync::Arc;

#[test]
fn output_limit_stops_evaluation_before_the_next_asset() {
    for shapes in [
        "m,".repeat(31),
        "capsule(Vec3(1,1,1),1),".repeat(31),
        "m.translate(Vec3(1,0,0)),".repeat(31),
        "m.scale(s,Vec3(2,2,2),Vec3(0,0,0)),".repeat(31),
    ] {
        let program = compile(&format!(
            r#"fn main() -> [Mesh] {{
                let m: Mesh = capsule(Vec3(1,1,1),1);
                let s: Selection = m.select_sphere(Vec3(0,0,0),2);
                [{shapes}load_mesh("unused.glb")]
            }}"#,
        ))
        .unwrap();
        let error = program
            .evaluate_with(|_| panic!("loaded after vertex limit"))
            .unwrap_err();
        assert!(error.message.contains("one million vertices"));
    }
}

#[test]
fn shared_import_counts_once_per_output_even_when_its_indices_repeat() {
    let mut loads = 0;
    let program = compile(&format!(
        r#"fn main() -> [Mesh] {{
            let m: Mesh = load_mesh("dense.glb");
            [{}load_mesh("unused.glb")]
        }}"#,
        "m,".repeat(201)
    ))
    .unwrap();
    let error = program
        .evaluate_with(|path| {
            assert_eq!(path, "dense.glb");
            loads += 1;
            let v = Vertex {
                position: [0.; 3],
                normal: [0., 0., 1.],
                color: [1.; 3],
            };
            RenderMesh::from_import(vec![v; 3], [0, 1, 2].repeat(10_000), vec![0, 1, 2], vec![])
                .map(Arc::new)
        })
        .unwrap_err();
    assert!(error.message.contains("two million triangles"));
    assert_eq!(loads, 1);
}

#[test]
fn curve_preview_counts_each_copy_before_evaluating_later_curves() {
    let program = compile(&format!(
        "fn main() -> [Curve] {{
            let c: Curve = curve([Vec3(0,0,0),Vec3(0,1,0)]);
            [{}curve([Vec3(0,0,0),Vec3(0,0,0)])]
        }}",
        "c,".repeat(4200)
    ))
    .unwrap();
    let error = program.evaluate().unwrap_err();
    assert!(error.message.contains("one million vertices"), "{error}");
}
