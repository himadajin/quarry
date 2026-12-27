#ifndef QUARRY_H
#define QUARRY_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Private Rust/Swift boundary. All views are immutable and borrowed from result.
// The source bytes need only remain valid for the duration of qr_compile.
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

// Synchronous resolver. Returned handles stay owned by context until qr_compile returns.
typedef const QrResult *(*QrLoad)(void *context, const char *path);
QrResult *qr_compile(const uint8_t *source, size_t length, bool evaluate, void *context, QrLoad load);

// One batch holds its own immutable program and resolved imports. Evaluate
// serially. Each result owns its mesh, while cameras stay with the base model.
typedef struct QrVariants QrVariants;
QrVariants *qr_variants(const QrResult *base, const char *parameter);
const char *qr_variants_error(const QrVariants *batch);
QrResult *qr_variant(QrVariants *batch, double value);
void qr_variants_free(QrVariants *batch);
// Each part covers a range of triangle indices (first, count).
// Labels are packed consecutively as UTF-8 node name, material name per part.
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
