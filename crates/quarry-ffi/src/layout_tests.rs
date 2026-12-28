use super::*;
use std::fmt::Write as _;
use std::io::Write as _;
use std::mem::{align_of, offset_of, size_of};
use std::process::{Command, Stdio};

#[test]
fn c_header_matches_rust_layouts() {
    // Ask the host C compiler about the same header Swift imports. No
    // generated constants, temporary files or target executables are needed.
    let mut checks = String::from("#include \"quarry.h\"\n");
    macro_rules! check {
        ($rust:ty, $c:ident, $($field:ident),+ $(,)?) => {{
            let name = stringify!($c);
            writeln!(checks, "_Static_assert(sizeof({name}) == {}, \"{name} size\");", size_of::<$rust>()).unwrap();
            writeln!(checks, "_Static_assert(_Alignof({name}) == {}, \"{name} alignment\");", align_of::<$rust>()).unwrap();
            $(
                let field = stringify!($field);
                writeln!(checks, "_Static_assert(offsetof({name}, {field}) == {}, \"{name}.{field}\");",
                    offset_of!($rust, $field)).unwrap();
            )+
        }};
    }
    check!(Vertex, QrVertex, position, normal, color);
    check!(QrPart, QrPart, first, count, name_length, material_length);
    check!(
        QrReference,
        QrReference,
        path,
        name,
        path_length,
        name_length,
        line,
        column,
        direction,
        right,
        up,
        origin,
        scale
    );
    check!(
        QrMesh,
        QrMesh,
        vertices,
        indices,
        vertex_count,
        index_count,
        draw_to_edit,
        edit_count,
        minimum,
        maximum,
        evaluated_nodes,
        reused_projections,
        strand_end,
        has_strand_end
    );

    let mut cc = Command::new("cc")
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .args([
            "-std=c11",
            "-fsyntax-only",
            "-I../../Sources/CQuarry",
            "-x",
            "c",
            "-",
        ])
        .stdin(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("a C11 compiler is required to verify the C ABI");
    cc.stdin
        .take()
        .unwrap()
        .write_all(checks.as_bytes())
        .unwrap();
    let output = cc.wait_with_output().unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}
