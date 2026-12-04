// Region summary, one 32-bit texel per scene pixel, for the outline pass (composite.hlsl).
//
// A "region" is a run of surface that gets no outline inside it: one object, and
// (within an object) normals within the crease band's lower angle of each other. The
// outlines are the borders between regions: object boundaries and silhouettes (the
// object changes) and creases or self-occluding contours (the normal jumps).
//
// For each pixel this pass sorts the MSAA samples into at most two regions, A (the
// larger) and B, and stores both objects, A's normal and how many samples are A. The
// outline pass turns those coverage fractions into a sub-pixel distance to the border.
// Where the 1x G-buffer average equals sample 0 (one object, near-identical normals:
// most pixels) the samples aren't read at all.
//
// Output (R32_UINT): bits 0-7 object A, 8-15 object B, 16-19 samples in A (0..8),
// 20-31 normal A (octahedral, 6 + 6 bits). One 32-bit texel lets the outline pass fetch
// its neighbors four at a time (Gather).
#include "common.hlsli"

[[vk::binding(BIND_GBUFFER, 1)]]     Texture2DMS<float4> gbuffer;
[[vk::binding(BIND_GBUFFER_AVG, 1)]] Texture2D<float4>   gbuffer_avg;

struct VS_Out {
    float4 position : SV_Position;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    return o;
}

// Same region: one object and (except for the background) normals closer than the angle
// below which no crease is drawn.
bool same_region(uint id_a, float3 n_a, uint id_b, float3 n_b) {
    return id_a == id_b && (id_a == 0 || dot(n_a, n_b) > frame.edge.y);
}

uint pack(uint id_a, uint id_b, uint count_a, float2 oct_a) {
    uint2 q = (uint2) round(saturate(oct_a) * 63.0);
    return id_a | (id_b << 8) | (count_a << 16) | (q.x << 20) | (q.y << 26);
}

uint ps_main(VS_Out input) : SV_Target {
    int2 p = int2(input.position.xy);
    uint samples = (uint) frame.samples;

    float4 avg = gbuffer_avg.Load(int3(p, 0));
    if (avg.b == 0.0) return pack(0, 0, samples, float2(0.5, 0.5));   // background in every sample

    float4 g0 = gbuffer.Load(p, 0);
    if (abs(avg.b - g0.b) < 0.001 && all(abs(avg.rg - g0.rg) < 0.02)) {
        uint id = decode_id(g0);
        return pack(id, id, samples, avg.rg);
    }

    uint   id_a = decode_id(g0);
    float3 n_a  = oct_decode(g0.rg);
    float2 e_a  = g0.rg;
    uint   count_a = 0;
    uint   id_b = id_a;
    float3 n_b  = n_a;
    float2 e_b  = g0.rg;
    uint   count_b = 0;
    for (uint s = 0; s < samples; s++) {
        float4 g = s == 0 ? g0 : gbuffer.Load(p, s);
        uint   id = decode_id(g);
        float3 n  = oct_decode(g.rg);
        if (same_region(id, n, id_a, n_a)) {
            count_a += 1;
        } else if (count_b == 0) {
            id_b = id; n_b = n; e_b = g.rg; count_b = 1;
        } else if (same_region(id, n, id_b, n_b)) {
            count_b += 1;
        }
        // A third region (rare: a corner where three meet) is left out.
    }
    if (count_b > count_a) {
        uint   ti = id_a; id_a = id_b; id_b = ti;
        float2 te = e_a;  e_a  = e_b;  e_b  = te;
        count_a = count_b;
    }
    // The fraction of A is taken from all samples, so a dropped third region counts as B.
    return pack(id_a, id_b, count_a, e_a);
}
