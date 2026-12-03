// Shared declarations for heartview shaders. Matrices come from Jai's Math module,
// which stores them row-major and multiplies column vectors (M * v), so every
// matrix is declared row_major and used as mul(M, v).

struct Frame_Data {
    row_major float4x4 view;
    row_major float4x4 proj;        // already includes the GL -> Vulkan clip fix-up
    float3             camera_pos;
    float              time;
    float3             light_dir;   // world space, points from the surface toward the light
    float              _pad0;
};

[[vk::binding(0, 0)]] ConstantBuffer<Frame_Data> frame;

// Per-draw push constants. Must match Draw_Push in src/render/render.jai.
struct Draw_Push {
    row_major float4x4 model;
    float4             tint;
    float4             params;      // x: 1 = translucent material
};
