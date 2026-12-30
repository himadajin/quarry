#ifndef QUARRY_H
#define QUARRY_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Private Rust/Swift boundary. qr_compile, qr_import and qr_variant each
// return a distinct owned QrResult, including on failure. Call qr_free once
// per result. Pass only live handles to accessors. The pointers in QrMesh
// and QrReference and the string returned by qr_error are read-only borrows
// valid until that result is freed. Copy them to keep data beyond that point.
typedef struct QrResult QrResult;
typedef struct {
    float position[3];
    float normal[3];
    float color[3];
} QrVertex;

typedef struct {
    const QrVertex *vertices;
    const uint32_t *indices;
    size_t vertex_count;
    size_t index_count;
    const uint32_t *draw_to_edit;
    size_t edit_count;
    float minimum[3];
    float maximum[3];
    size_t evaluated_nodes, reused_projections;
    float strand_end[3];
    bool has_strand_end;
} QrMesh;

// Borrowed UTF-8 slices and orthographic camera calibration. The host owns
// image decoding and texture allocation. Scale is in metres per source pixel.
typedef struct {
    const uint8_t *path, *name;
    size_t path_length, name_length, line, column;
    float direction[3], right[3], up[3], origin[2], scale;
} QrReference;

// Source bytes and context are borrowed until qr_compile returns. The optional
// synchronous resolver borrows path only during the callback. It returns NULL
// or a live QrResult kept alive by the host until qr_compile returns.
typedef const QrResult *(*QrLoad)(void *context, const char *path);
QrResult *qr_compile(const uint8_t *source, size_t length, bool evaluate, void *context, QrLoad load);

// qr_variants borrows base and parameter only for this call. The returned
// batch retains its own program and resolved imports. Access it serially and
// release it once with qr_variants_free, including on error. The error string
// is borrowed from the batch. Candidate results can outlive the batch.
// Camera metadata remains on the base result.
typedef struct QrVariants QrVariants;
QrVariants *qr_variants(const QrResult *base, const char *parameter);
const char *qr_variants_error(const QrVariants *batch);
QrResult *qr_variant(QrVariants *batch, double value);
void qr_variants_free(QrVariants *batch);
// Each part covers a range of triangle indices (first, count).
// Packed UTF-8 display name and material name per part. Names need not be unique.
// The display name falls back from node to mesh name, then to "Node <index>".
typedef struct {
    size_t first, count, name_length, material_length;
} QrPart;

// Copies the input arrays. Release the returned handle with qr_free.
QrResult *qr_import(const QrVertex *vertices, size_t count, const uint32_t *indices, size_t length,
                    const uint32_t *draw_to_edit, const QrPart *parts, size_t part_count,
                    const uint8_t *labels, size_t label_length);
const char *qr_error(const QrResult *result);
QrMesh qr_mesh(const QrResult *result);
size_t qr_reference_count(const QrResult *result);
bool qr_reference(const QrResult *result, size_t index, QrReference *output);
void qr_free(QrResult *result);
#endif
