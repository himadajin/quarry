//! The only unsafe code in the core pipeline. Paired with Sources/CQuarry/quarry.h.
use quarry_core::{MeshPart, Reference, RenderMesh, Vertex};
use std::ffi::c_void;
use std::ffi::{CString, c_char};
use std::ptr;
use std::sync::Arc;

type Load = unsafe extern "C" fn(*mut c_void, *const c_char) -> *const QrResult;

#[derive(Default)]
pub struct QrResult {
    mesh: Arc<RenderMesh>,
    references: Vec<Arc<Reference>>,
    error: Option<CString>,
}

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
        let mesh = program
            .evaluate_with(|path| {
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
            error: None,
        })
    } else {
        Ok(QrResult::default())
    }
}

/// # Safety
/// If length is nonzero, source must be readable for that many bytes.
/// A supplied callback must return null or a handle valid until qr_compile
/// returns. Context must stay alive during all synchronous calls.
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

fn owned(result: Result<QrResult, String>) -> *mut QrResult {
    let owned = match result {
        Ok(result) => result,
        Err(message) => QrResult {
            error: Some(CString::new(message.replace('\0', "\\0")).unwrap()),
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
/// result must be a live handle from qr_compile. The returned pointer is
/// null on success and otherwise valid until qr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_error(result: *const QrResult) -> *const c_char {
    let r = unsafe { &*result };
    r.error.as_ref().map_or(ptr::null(), |error| error.as_ptr())
}

/// # Safety
/// result must be a live handle from qr_compile. Do not retain pointers
/// after qr_free. A check-only run or an error returns zero counts.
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
    QrMesh {
        vertices: mesh.vertices.as_ptr(),
        indices: mesh.indices.as_ptr(),
        vertex_count: mesh.vertices.len(),
        index_count: mesh.indices.len(),
        draw_to_edit: mesh.edit_indices().as_ptr(),
        edit_count: mesh.edit_count(),
        minimum,
        maximum,
    }
}

/// # Safety
/// result must be uniquely owned and previously returned by qr_compile.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_free(result: *mut QrResult) {
    if !result.is_null() {
        drop(unsafe { Box::from_raw(result) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layouts_and_lifetimes() {
        assert_eq!(std::mem::size_of::<Vertex>(), 36);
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
