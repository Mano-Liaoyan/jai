// The scene into the swapchain, inside the 3D viewport rectangle (frame.rect):
//   - render scale 1: SMAA neighborhood blending of the composite image (pixel for pixel),
//   - render scale above 1: an exact area (box) downsample of the anti-aliased image:
//     each output pixel averages the scene pixels under its footprint, weighted by how
//     much of each it covers. Lines one output pixel wide stay one pixel wide and crisp
//     (no ringing and no extra blur of a wider filter);
//   - a tiny dither so dark gradients don't band in the 8-bit swapchain.
#include "smaa.hlsli"

[[vk::binding(BIND_ANTIALIASED, 1)]] Texture2D<float4> antialiased;

struct VS_Out {
    float4 position : SV_Position;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    return o;
}

float hash(float2 p) {   // interleaved gradient noise
    return frac(52.9829189 * frac(dot(p, float2(0.06711056, 0.00583715))));
}

float4 ps_main(VS_Out input) : SV_Target {
    float2 local = input.position.xy - frame.rect.xy;          // output px inside the viewport
    float2 to_scene = frame.viewport.xy / frame.rect.zw;       // scene px per output px
    float3 rgb;
    [branch]
    if (frame.aa.x <= 1.0) {
        rgb = smaa_neighborhood_blending(local * to_scene * frame.viewport.zw).rgb;
    } else {
        // Footprint [lo, hi) of this output pixel in scene pixels (at most 3 x 3 of them
        // up to a render scale of 2).
        float2 lo = floor(local) * to_scene;
        float2 hi = lo + to_scene;
        int2   first = int2(floor(lo));
        int2   last  = min(int2(ceil(hi)) - 1, int2(frame.viewport.xy) - 1);
        float3 sum = 0.0;
        float  total = 0.0;
        for (int y = first.y; y <= last.y; y++) {
            float wy = min(hi.y, y + 1.0) - max(lo.y, (float) y);
            for (int x = first.x; x <= last.x; x++) {
                float w = (min(hi.x, x + 1.0) - max(lo.x, (float) x)) * wy;
                sum   += antialiased.Load(int3(x, y, 0)).rgb * w;
                total += w;
            }
        }
        rgb = sum / max(total, 1e-6);
    }
    rgb += (hash(input.position.xy) - 0.5) / 255.0;
    return float4(rgb, 1.0);
}
