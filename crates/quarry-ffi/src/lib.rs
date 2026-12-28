//! The only unsafe code in the core pipeline. Paired with Sources/CQuarry/quarry.h.
use quarry_core::{MeshPart, Reference, RenderMesh, Snapshot, Variants, Vertex};
use std::ffi::c_void;
use std::ffi::{CStr, CString, c_char};
use std::ptr;
use std::sync::Arc;

type Load = unsafe extern "C" fn(*mut c_void, *const c_char) -> *const QrResult;

/// Opaque owned result from qr_compile, qr_import or qr_variant, including
/// failures. Its owner must keep it alive while any views or strings are
/// borrowed, then release it once with qr_free.
#[derive(Default)]
pub struct QrResult {
    mesh: Arc<RenderMesh>,
    references: Vec<Arc<Reference>>,
    snapshot: Option<Arc<Snapshot>>,
    evaluated_nodes: usize,
    reused_projections: usize,
    error: Option<CString>,
}

pub struct QrVariants(Result<Variants, CString>);

#[repr(C)]
pub struct QrReference {
    path: *const u8,
    name: *const u8,
    path_length: usize,
    name_length: usize,
    line: usize,
    column: usize,
    direction: [f32; 3],
    right: [f32; 3],
    up: [f32; 3],
    origin: [f32; 2],
    scale: f32,
}

#[repr(C)]
pub struct QrMesh {
    vertices: *const Vertex,
    indices: *const u32,
    vertex_count: usize,
    index_count: usize,
    draw_to_edit: *const u32,
    edit_count: usize,
    minimum: [f32; 3],
    maximum: [f32; 3],
    evaluated_nodes: usize,
    reused_projections: usize,
    strand_end: [f32; 3],
    has_strand_end: bool,
}

fn run(
    bytes: &[u8],
    evaluate: bool,
    context: *mut c_void,
    load: Option<Load>,
) -> Result<QrResult, String> {
    let source = std::str::from_utf8(bytes).map_err(|_| "1:1: expected a UTF-8 source file")?;
    let program = quarry_core::compile(source).map_err(|e| e.to_string())?;
    if evaluate {
        let references = program.references().map_err(|e| e.to_string())?;
        let (snapshot, mesh) = program
            .snapshot(|path| {
                let callback = load.ok_or("missing mesh resolver")?;
                let path = CString::new(path).map_err(|_| "invalid path")?;
                // qr_compile borrows the context and returned handles for this call.
                let result = unsafe { callback(context, path.as_ptr()).as_ref() }
                    .ok_or("could not load mesh")?;
                if let Some(error) = &result.error {
                    return Err(error.to_string_lossy().into_owned());
                }
                Ok(result.mesh.clone())
            })
            .map_err(|e| e.to_string())?;
        Ok(QrResult {
            mesh: Arc::new(mesh),
            references,
            snapshot: Some(snapshot),
            ..Default::default()
        })
    } else {
        Ok(QrResult::default())
    }
}

/// # Safety
/// If length is nonzero, source must be readable for that many bytes.
/// A supplied callback must return null or a handle valid until qr_compile
/// returns. Context must stay alive during all synchronous calls. The callback
/// may read its path string only during the call and retains its own handle.
/// The caller owns the result and must release it once with qr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_compile(
    source: *const u8,
    length: usize,
    evaluate: bool,
    context: *mut c_void,
    load: Option<Load>,
) -> *mut QrResult {
    let bytes = if length == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(source, length) }
    };
    let result = std::panic::catch_unwind(|| run(bytes, evaluate, context, load))
        .unwrap_or_else(|_| Err("1:1: internal error during evaluation".into()));
    owned(result)
}

/// # Safety
/// base must be a live QrResult and parameter a valid non-null C string for
/// this call. Only an evaluated compilation provides a snapshot. The returned
/// batch can outlive base and must be released once with qr_variants_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_variants(
    base: *const QrResult,
    parameter: *const c_char,
) -> *mut QrVariants {
    let result = (|| {
        let name = unsafe { CStr::from_ptr(parameter) }
            .to_str()
            .map_err(|_| "expected a UTF-8 parameter name")?;
        let snapshot = unsafe { &*base }
            .snapshot
            .as_ref()
            .ok_or("variants requires an evaluated .qr program")?;
        snapshot.variants(name).map_err(|e| e.to_string())
    })();
    Box::into_raw(Box::new(QrVariants(result.map_err(message))))
}

/// # Safety
/// batch must be live. The error string is borrowed until qr_variants_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_variants_error(batch: *const QrVariants) -> *const c_char {
    unsafe { &*batch }
        .0
        .as_ref()
        .err()
        .map_or(ptr::null(), |s| s.as_ptr())
}

/// # Safety
/// batch must be live and exclusively borrowed during evaluation. Each
/// returned QrResult, including an error, can outlive the batch and must
/// be released once with qr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_variant(batch: *mut QrVariants, value: f64) -> *mut QrResult {
    let result = std::panic::catch_unwind(|| {
        let batch = unsafe { &mut *batch }
            .0
            .as_mut()
            .map_err(|e| e.to_string_lossy().into_owned())?;
        let mesh = batch.evaluate(value).map_err(|e| e.to_string())?;
        Ok(QrResult {
            mesh: Arc::new(mesh),
            evaluated_nodes: batch.evaluated_nodes(),
            reused_projections: batch.reused_projections(),
            ..Default::default()
        })
    })
    .unwrap_or_else(|_| Err("1:1: internal error during variant evaluation".into()));
    owned(result)
}

/// # Safety
/// batch must be uniquely owned and previously returned by qr_variants.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_variants_free(batch: *mut QrVariants) {
    if !batch.is_null() {
        drop(unsafe { Box::from_raw(batch) });
    }
}

#[repr(C)]
pub struct QrPart {
    first: usize,
    count: usize,
    name_length: usize,
    material_length: usize,
}

fn decode_parts(parts: &[QrPart], mut labels: &[u8]) -> Result<Vec<MeshPart>, String> {
    let mut result = Vec::with_capacity(parts.len());
    for part in parts {
        let mut read = |length| -> Result<String, String> {
            let (bytes, tail) = labels
                .split_at_checked(length)
                .ok_or("truncated part name")?;
            labels = tail;
            String::from_utf8(bytes.to_owned()).map_err(|_| "invalid part name".into())
        };
        let name = read(part.name_length)?;
        let material = read(part.material_length)?;
        let end = part
            .first
            .checked_add(part.count)
            .ok_or("invalid part range")?;
        result.push(MeshPart {
            name,
            material: (!material.is_empty()).then_some(material),
            indices: part.first..end,
        });
    }
    if !labels.is_empty() {
        return Err("unexpected part label data".into());
    }
    Ok(result)
}

/// # Safety
/// Non-empty inputs must be readable, aligned arrays of the given lengths.
/// vertices and draw_to_edit both have count elements. Inputs are copied
/// before returning. Release the result with qr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_import(
    vertices: *const Vertex,
    count: usize,
    indices: *const u32,
    length: usize,
    draw_to_edit: *const u32,
    parts: *const QrPart,
    part_count: usize,
    labels: *const u8,
    label_length: usize,
) -> *mut QrResult {
    if count == 0 || count > 1_000_000 || length == 0 || length > 6_000_000 {
        return owned(Err("invalid imported mesh size".into()));
    }
    let vertices = unsafe { std::slice::from_raw_parts(vertices, count) };
    let indices = unsafe { std::slice::from_raw_parts(indices, length) };
    let mapping = unsafe { std::slice::from_raw_parts(draw_to_edit, count) };
    let parts = if part_count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(parts, part_count) }
    };
    let labels = if label_length == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(labels, label_length) }
    };
    owned(
        decode_parts(parts, labels)
            .and_then(|parts| {
                RenderMesh::from_import(
                    vertices.to_vec(),
                    indices.to_vec(),
                    mapping.to_vec(),
                    parts,
                )
            })
            .map(|mesh| QrResult {
                mesh: Arc::new(mesh),
                ..Default::default()
            }),
    )
}

fn message(text: String) -> CString {
    CString::new(text.replace('\0', "\\0")).unwrap()
}

fn owned(result: Result<QrResult, String>) -> *mut QrResult {
    let owned = match result {
        Ok(result) => result,
        Err(error) => QrResult {
            error: Some(message(error)),
            ..Default::default()
        },
    };
    Box::into_raw(Box::new(owned))
}

/// # Safety
/// result must be a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_reference_count(result: *const QrResult) -> usize {
    unsafe { &*result }.references.len()
}

/// # Safety
/// result must be live and output writable. Path and name are borrowed from
/// result until qr_free. Returns false without writing for an invalid index.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_reference(
    result: *const QrResult,
    index: usize,
    output: *mut QrReference,
) -> bool {
    let Some(r) = unsafe { &*result }.references.get(index) else {
        return false;
    };
    let value = QrReference {
        path: r.path.as_ptr(),
        name: r.name.as_ptr(),
        path_length: r.path.len(),
        name_length: r.name.len(),
        line: r.at.line,
        column: r.at.column,
        direction: r.direction,
        right: r.right,
        up: r.up,
        origin: r.origin,
        scale: r.scale,
    };
    unsafe { output.write(value) };
    true
}

/// # Safety
/// result must be a live QrResult from qr_compile, qr_import or qr_variant.
/// The returned pointer is null on success. Otherwise it borrows a read-only
/// C string until qr_free(result).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_error(result: *const QrResult) -> *const c_char {
    let r = unsafe { &*result };
    r.error.as_ref().map_or(ptr::null(), |error| error.as_ptr())
}

/// # Safety
/// result must be a live QrResult from qr_compile, qr_import or qr_variant.
/// All pointers in the returned view are read-only borrows until qr_free(result).
/// A check-only run or an error returns zero counts.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_mesh(result: *const QrResult) -> QrMesh {
    let owner = unsafe { &*result };
    let mesh = &owner.mesh;
    let mut minimum = mesh.vertices.first().map_or([0.; 3], |v| v.position);
    let mut maximum = minimum;
    for v in &mesh.vertices {
        for i in 0..3 {
            minimum[i] = minimum[i].min(v.position[i]);
            maximum[i] = maximum[i].max(v.position[i]);
        }
    }
    let end = mesh.strand_end();
    QrMesh {
        vertices: mesh.vertices.as_ptr(),
        indices: mesh.indices.as_ptr(),
        vertex_count: mesh.vertices.len(),
        index_count: mesh.indices.len(),
        draw_to_edit: mesh.edit_indices().as_ptr(),
        edit_count: mesh.edit_count(),
        minimum,
        maximum,
        evaluated_nodes: owner.evaluated_nodes,
        reused_projections: owner.reused_projections,
        strand_end: end.unwrap_or_default(),
        has_strand_end: end.is_some(),
    }
}

/// # Safety
/// result must be null or a uniquely owned, live QrResult from qr_compile,
/// qr_import or qr_variant. End all borrows before freeing it exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_free(result: *mut QrResult) {
    if !result.is_null() {
        drop(unsafe { Box::from_raw(result) });
    }
}

#[cfg(test)]
mod layout_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn variant_handles_outlive_the_base_and_failed_candidates() {
        let src = b"fn main(size: Float=0.1)->Mesh { cube(size) }";
        unsafe {
            let base = qr_compile(src.as_ptr(), src.len(), true, ptr::null_mut(), None);
            let bad = qr_variants(base, c"other".as_ptr());
            assert!(!qr_variants_error(bad).is_null());
            qr_variants_free(bad);
            let batch = qr_variants(base, c"size".as_ptr());
            assert!(qr_variants_error(batch).is_null());
            qr_free(base);
            let a = qr_variant(batch, 0.2);
            let invalid = qr_variant(batch, -1.);
            assert!(!qr_error(invalid).is_null());
            assert_eq!(qr_mesh(invalid).vertex_count, 0);
            qr_free(invalid);
            let b = qr_variant(batch, 0.4);
            qr_variants_free(batch);
            assert_eq!(qr_mesh(a).maximum, [0.1; 3]);
            assert_eq!(qr_mesh(b).maximum, [0.2; 3]);
            qr_free(a);
            qr_free(b);
        }
    }

    #[test]
    fn imported_mesh_outlives_inputs_and_snapshot_outlives_resolver() {
        unsafe extern "C" fn load(context: *mut c_void, _: *const c_char) -> *const QrResult {
            context.cast()
        }
        let src =
            br#"fn main(x: Float=0) -> Mesh { load_mesh("part.glb").translate(Vec3(x,0,0)) }"#;
        unsafe {
            let imported = {
                let vertices = [[0., 0., 0.], [1., 0., 0.], [0., 1., 0.]].map(|position| Vertex {
                    position,
                    normal: [0., 0., 1.],
                    color: [1.; 3],
                });
                let indices = [0, 1, 2];
                qr_import(
                    vertices.as_ptr(),
                    3,
                    indices.as_ptr(),
                    3,
                    indices.as_ptr(),
                    ptr::null(),
                    0,
                    ptr::null(),
                    0,
                )
            };
            assert!(qr_error(imported).is_null());
            assert_eq!(qr_mesh(imported).maximum, [1., 1., 0.]);
            let base = qr_compile(src.as_ptr(), src.len(), true, imported.cast(), Some(load));
            qr_free(imported);
            assert!(qr_error(base).is_null());
            let batch = qr_variants(base, c"x".as_ptr());
            qr_free(base);
            assert!(qr_variants_error(batch).is_null());
            let moved = qr_variant(batch, 2.);
            qr_variants_free(batch);
            assert!(qr_error(moved).is_null());
            assert_eq!(qr_mesh(moved).maximum, [3., 1., 0.]);
            qr_free(moved);
        }
    }

    #[test]
    fn compiled_results_own_their_mesh_or_diagnostic() {
        let s = b"fn main() -> Mesh { cube(1) }";
        unsafe {
            let ok = qr_compile(s.as_ptr(), s.len(), true, ptr::null_mut(), None);
            let bad = qr_compile(ptr::null(), 0, true, ptr::null_mut(), None);
            assert!(!qr_error(bad).is_null());
            qr_free(bad);
            assert!(qr_error(ok).is_null());
            let mesh = qr_mesh(ok);
            assert_eq!((mesh.vertex_count, mesh.index_count), (24, 36));
            assert_eq!(mesh.minimum, [-0.5; 3]);
            assert_eq!(mesh.maximum, [0.5; 3]);
            qr_free(ok);
        }
    }
}
