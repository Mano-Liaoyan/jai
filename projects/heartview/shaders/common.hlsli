// Shared declarations for heartview shaders. Matrices come from Jai's Math module,
// which stores them row-major and multiplies column vectors (M * v), so every
// matrix is declared row_major and used as mul(M, v).
//
// Two pixel spaces: the scene targets ("internal" pixels) cover the 3D viewport
// rectangle at the render scale; the swapchain ("output" pixels) is the window.

// Must match Frame_Ubo in src/render/render.jai (dx layout: float4 granularity).
struct Frame_Data {
    row_major float4x4 view;
    row_major float4x4 proj;        // into the scene targets (viewport rectangle), Vulkan clip space
    float3             camera_pos;
    float              pad;
    float3             light_dir;   // world space, points from the surface toward the light
    float              ortho;       // 1 = orthographic projection, 0 = perspective
    float3             view_back;   // world space unit vector from the scene toward the viewer
    float              samples;     // MSAA sample count of the scene targets
    float4 viewport;      // scene targets: width, height, 1 / width, 1 / height (internal px)
    float4 output;        // swapchain: width, height, 1 / width, 1 / height (output px)
    float4 rect;          // the 3D viewport in the swapchain: x, y, width, height (output px)
    float4 place;         // scene clip -> swapchain clip: xy' = xy * place.xy + place.zw * w
    float4 misc;          // x: outline width (internal px), y: overlay line width (output px), z: outline reach (px), w: glow radius (internal px)
    float4 aa;            // x: render scale, y: minimum vessel half width (internal px), z, w: 0
    float4 shading;       // ambient, diffuse, specular, rim
    float4 line_color;    // outline rgb, alpha
    float4 edge;          // crease cos (lo), crease cos (hi), crease strength, boundary strength
    float4 xray;          // ghost rgb, fill alpha
    float4 xray2;         // outline alpha, object color mix, 0, 0
    float4 glow;          // x: strength, y: highlight count, z: highlight fill tint, w: 0
    float4 highlight_ids; // object indices of up to 4 highlights (glow.y of them are used)
    float4 highlight_color[4];   // rgb, a: 1 = glow
};

[[vk::binding(0, 0)]] ConstantBuffer<Frame_Data> frame;

// Per-draw push constants. Must match Draw_Push in src/render/render.jai.
struct Draw_Push {
    row_major float4x4 model;
    float4             tint;
    float4             params;      // x: shading mode (0 lit, 1 x-ray ghost), y: object index (1..255, 0 = background), z: 1 = keep at least the minimum vessel width
};

// Post-pass images (set 1). Each shader declares the ones it reads with these bindings;
// must match gfx_create_frame_resources in src/render/vk_device.jai.
#define BIND_SCENE_COLOR   0   // Texture2D:    resolved scene color
#define BIND_GBUFFER       1   // Texture2DMS:  rg oct normal, b object index (a: 0)
#define BIND_GBUFFER_AVG   2   // Texture2D:    1x resolve (sample average) of the G-buffer
#define BIND_REGIONS       3   // Texture2D<uint>: per-pixel region summary (regions.hlsl)
#define BIND_COMPOSITE     4   // Texture2D:    scene + outlines + glow (composite.hlsl)
#define BIND_SMAA_EDGES    5   // Texture2D:    SMAA edges (rg)
#define BIND_SMAA_WEIGHTS  6   // Texture2D:    SMAA blending weights
#define BIND_SMAA_AREA     7   // Texture2D:    SMAA AreaTex (R8G8, smaa/AreaTex.h)
#define BIND_SMAA_SEARCH   8   // Texture2D:    SMAA SearchTex (R8, smaa/SearchTex.h)
#define BIND_ANTIALIASED   9   // Texture2D:    SMAA output at the render scale (downsampled by final.hlsl)
#define BIND_LINEAR       10   // SamplerState: bilinear, clamp to edge
#define BIND_POINT        11   // SamplerState: nearest, clamp to edge

// One full-screen triangle. Most pixel shaders take texture coordinates from
// SV_Position; the SMAA passes interpolate fullscreen_texcoord (0..1 over the target,
// top-left origin) as the reference does.
float2 fullscreen_texcoord(uint id) {
    return float2((id << 1) & 2, id & 2);          // (0,0) (2,0) (0,2)
}
float4 fullscreen_position(uint id) {
    return float4(fullscreen_texcoord(id) * 2.0 - 1.0, 0.0, 1.0);
}

// Octahedral normal encoding into [0, 1]^2 (8 bits per channel in the G-buffer).
float2 oct_wrap(float2 v) {
    return (1.0 - abs(v.yx)) * float2(v.x >= 0.0 ? 1.0 : -1.0, v.y >= 0.0 ? 1.0 : -1.0);
}
float2 oct_encode(float3 n) {
    n /= (abs(n.x) + abs(n.y) + abs(n.z));
    float2 e = n.z >= 0.0 ? n.xy : oct_wrap(n.xy);
    return e * 0.5 + 0.5;
}
float3 oct_decode(float2 e) {
    e = e * 2.0 - 1.0;
    float3 n = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += float2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    return normalize(n);
}

// Object index from the G-buffer: the renderer gives every object drawn this frame a
// compact index 1..255 (0 = background), so it fits one byte.
uint decode_id(float4 g) {
    return (uint) round(g.b * 255.0);
}

// Index (0..3) of the highlight slot holding this object id, or -1.
int highlight_slot(float id) {
    if (id <= 0.0) return -1;
    int count = (int) frame.glow.y;
    for (int i = 0; i < count; i++) {
        if (abs(frame.highlight_ids[i] - id) < 0.5) return i;
    }
    return -1;
}
