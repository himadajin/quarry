//! The only unsafe code in the core pipeline. Paired with Sources/CQuarry/quarry.h.
use quarry_core::{RenderMesh, Vertex};
use std::ffi::{CString, c_char};
use std::ptr;

pub struct QrResult {
    mesh: RenderMesh,
    error: Option<CString>,
}

#[repr(C)]
pub struct QrMesh {
    vertices: *const Vertex,
    indices: *const u32,
    vertex_count: usize,
    index_count: usize,
    minimum: [f32; 3],
    maximum: [f32; 3],
}

fn run(bytes: &[u8], evaluate: bool) -> Result<RenderMesh, String> {
    let source = std::str::from_utf8(bytes).map_err(|_| "1:1: expected a UTF-8 source file")?;
    let program = quarry_core::compile(source).map_err(|e| e.to_string())?;
    if evaluate {
        program.evaluate().map_err(|e| e.to_string())
    } else {
        Ok(RenderMesh::default())
    }
}

/// # Safety
/// If length is nonzero, source must be readable for that many bytes.
/// The caller owns the result and must release it once with qr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_compile(
    source: *const u8,
    length: usize,
    evaluate: bool,
) -> *mut QrResult {
    let bytes = if length == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(source, length) }
    };
    let result = std::panic::catch_unwind(|| run(bytes, evaluate))
        .unwrap_or_else(|_| Err("1:1: internal error during evaluation".into()));
    let owned = match result {
        Ok(mesh) => QrResult { mesh, error: None },
        Err(message) => QrResult {
            mesh: RenderMesh::default(),
            error: Some(CString::new(message.replace('\0', "\\0")).unwrap()),
        },
    };
    Box::into_raw(Box::new(owned))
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
            let ok = qr_compile(s.as_ptr(), s.len(), true);
            let bad = qr_compile(ptr::null(), 0, true);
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
