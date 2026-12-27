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
    float minimum[3];
    float maximum[3];
} QrMesh;

// Synchronous resolver. Returned handles stay owned by context until qr_compile returns.
typedef const QrResult *(*QrLoad)(void *context, const char *path);
QrResult *qr_compile(const uint8_t *source, size_t length, bool evaluate, void *context, QrLoad load);
// Copies the input arrays. Release the returned handle with qr_free.
QrResult *qr_import(const QrVertex *vertices, size_t count, const uint32_t *indices, size_t length);
const char *qr_error(const QrResult *result);
QrMesh qr_mesh(const QrResult *result);
void qr_free(QrResult *result);
#endif
