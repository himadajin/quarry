#include <metal_stdlib>
using namespace metal;

// Mirrored by QrVertex and Frame. The Rust vertex stride is 36, not 48.
struct Vertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float3 color;
};
struct Frame {
    float4x4 viewProjection;
    float4x4 lightProjection;
    float4 eye;       // w = orthographic distance, 0 in perspective
    float4 forward;
    float4 right;     // scaled to the edge of the frustum at unit depth
    float4 up;
    float4 light;
    float4 floor;     // center at bottom, bounding radius
    float4 grid;      // x = spacing or 0
};

vertex float4 shadowVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                           constant Frame &frame [[buffer(1)]]) {
    return frame.lightProjection * float4(vertices[id].position, 1);
}

float visibility(float3 position, constant Frame &frame, depth2d<float> map, float softness) {
    float3 p = (frame.lightProjection * float4(position, 1)).xyz;
    float2 uv = p.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0) || any(uv > 1) || p.z < 0 || p.z > 1) return 1;
    constexpr sampler smp(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float sum = 0;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            float2 delta = float2(i, j) * (softness / map.get_width());
            sum += map.sample_compare(smp, uv + delta, p.z - 0.0009);
        }
    }
    return sum / 9;
}

struct Surface {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 color;
};
#ifdef USE_BARYCENTRIC
// Explicit interpolation avoids run-to-run shading differences on narrow
// triangles (hair, ribbons and pleats) seen with implicit Metal varyings.
vertex float4 surfaceVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                            constant Frame &frame [[buffer(1)]]) {
    return frame.viewProjection * float4(vertices[id].position, 1);
}
#else
vertex Surface surfaceVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                             constant Frame &frame [[buffer(1)]]) {
    Vertex v = vertices[id];
    return { frame.viewProjection * float4(v.position, 1), v.position, v.normal, v.color };
}
#endif

fragment float4 surfaceFragment(
#ifdef USE_BARYCENTRIC
                                // Keep position in the fragment signature. Without it
                                // perspective weights can depend on clip-space w,
                                // producing triangle-shaped seams on curved surfaces.
                                float4 pixel [[position]],
                                uint triangle [[primitive_id]], float3 w [[barycentric_coord]],
                                device const Vertex *vertices [[buffer(2)]],
                                device const uint *indices [[buffer(3)]],
#else
                                Surface in [[stage_in]],
#endif
                                constant Frame &frame [[buffer(1)]],
                                depth2d<float> map [[texture(0)]]) {
#ifdef USE_BARYCENTRIC
    Vertex a = vertices[indices[triangle * 3]];
    Vertex b = vertices[indices[triangle * 3 + 1]];
    Vertex c = vertices[indices[triangle * 3 + 2]];
    // The pixel center can be outside a partly covered triangle under MSAA.
    // Keep weights convex at those edges instead of extrapolating attributes.
    w = max(w, 0.0f);
    w /= w.x + w.y + w.z;
    Surface in;
    in.normal = w.x * float3(a.normal) + w.y * float3(b.normal) + w.z * float3(c.normal);
    in.world = w.x * float3(a.position) + w.y * float3(b.position) + w.z * float3(c.position);
    in.color = w.x * float3(a.color) + w.y * float3(b.color) + w.z * float3(c.color);
#endif
    float3 n = normalize(in.normal);
    float3 v = frame.eye.w > 0 ? -frame.forward.xyz : normalize(frame.eye.xyz - in.world);
    float3 l = frame.light.xyz;
    float3 base = pow(in.color, float3(2.2));
    float key = max(0.0, dot(n, l));
    float lit = visibility(in.world, frame, map, 0.8);
    float3 hemi = mix(float3(0.17, 0.17, 0.2), float3(0.54, 0.60, 0.73), n.y * 0.5 + 0.5);
    float3 diffuse = hemi + lit * key * float3(0.93, 0.84, 0.75);
    float edge = pow(1.0 - saturate(dot(n, v)), 4.0);
    float highlight = pow(saturate(dot(n, normalize(l + v))), 42.0);
    float3 color = diffuse * base + lit * key * highlight * 0.24
                  + edge * float3(0.09, 0.14, 0.21);
    return float4(color, 1);
}

struct Background {
    float4 position [[position]];
    float2 ndc;
};
vertex Background backgroundVertex(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
    return { float4(p, 1, 1), p };
}

fragment float4 backgroundFragment(Background in [[stage_in]], constant Frame &frame [[buffer(1)]],
                                   depth2d<float> map [[texture(0)]]) {
    float2 p = in.ndc;
    float3 sky = mix(float3(0.012, 0.015, 0.022), float3(0.047, 0.056, 0.076),
                     saturate(1.0 - length(p - float2(0, 0.23)) * 0.71));
    float3 offset = p.x * frame.right.xyz + p.y * frame.up.xyz;
    float3 origin = frame.eye.xyz + frame.eye.w * offset;
    float3 direction = frame.forward.xyz + (frame.eye.w > 0 ? float3(0) : offset);
    if (direction.y >= -0.0001 || origin.y <= frame.floor.y) return float4(sky, 1);
    float3 point = origin + direction * ((frame.floor.y - origin.y) / direction.y);
    float dist = length(point.xz - frame.floor.xz) / frame.floor.w;
    if (frame.grid.x > 0) {
        float2 cell = point.xz / frame.grid.x;
        float2 pixels = max(fwidth(cell), float2(0.0001));
        float2 line = abs(fract(cell - 0.5) - 0.5) / pixels;
        float fade = (1.0 - smoothstep(0.25, 1.0, max(pixels.x, pixels.y)))
                   * (1.0 - smoothstep(1.0, 7.0, dist));
        sky += (1.0 - smoothstep(0.0, 1.0, min(line.x, line.y))) * 0.031 * fade;
    }
    float shadow = 1.0 - visibility(point, frame, map, 1.4);
    sky *= 1.0 - 0.6 * shadow;
    return float4(sky, 1);
}

// Full-screen pass in drawable pixels. The camera supplies the inverse crop
// and zoom, so resizing and Retina backing scales cannot stretch the image.
fragment float4 referenceFragment(Background in [[stage_in]],
                                  constant float4 &mapping [[buffer(0)]],
                                  texture2d<float> photo [[texture(1)]]) {
    float2 pixel = mapping.xy + in.position.xy * mapping.z;
    float2 size = float2(photo.get_width(), photo.get_height());
    if (any(pixel < 0) || any(pixel >= size)) discard_fragment();
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float4 rgba = photo.sample(smp, pixel / size);
    float3 c = saturate(rgba.rgb / max(1e-6f, rgba.a));
    float3 rgb = select(c / 12.92f, pow((c + 0.055f) / 1.055f, float3(2.4f)), c > 0.04045f);
    return float4(rgb, rgba.a * mapping.w);
}

vertex float4 silhouetteVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                               constant float4x4 &projection [[buffer(1)]]) {
    return projection * float4(vertices[id].position, 1);
}

fragment float silhouetteFragment() { return 1; }

fragment float4 contourFragment(Background in [[stage_in]], texture2d<float> mask [[texture(1)]]) {
    constexpr sampler smp(coord::pixel, filter::nearest, address::clamp_to_edge);
    float2 p = in.position.xy;
    float center = mask.sample(smp, p).r;
    float neighbors = 0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            neighbors += abs(center - mask.sample(smp, p + float2(x, y)).r);
        }
    }
    if (neighbors == 0) discard_fragment();
    // An inner vermilion stroke and dark outer keyline work on both light
    // and dark source photographs. Internal triangle edges never appear.
    float3 color = center > 0 ? float3(1, 0.065, 0.009) : float3(0.16, 0.006, 0.008);
    return float4(color, min(1.0f, neighbors / 3.0f));
}
