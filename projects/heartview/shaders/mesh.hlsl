// Mesh shading for every scene pipeline (draw.params.x selects the mode):
//   0 lit (OPAQUE, and the visible part of XRAY): soft, low-contrast shading of
//     vertex color x tint, plus the G-buffer (view-space normal + object id) that the
//     outline pass (composite.hlsl) reads.
//   1 x-ray ghost: the occluded part of an XRAY draw (depth test GREATER): a faint fill
//     plus a faint silhouette line from the view-angle term.
// XRAY draws (vessels, rings, grafts, collaterals) keep a minimum width on screen: every
// vertex moves out along its normal by the minimum half width (frame.aa.y internal px,
// half an output pixel) at its depth, so a distal branch thinner than a pixel stays
// about one pixel wide instead of falling between the samples and flickering.
#include "common.hlsli"

[[vk::push_constant]] Draw_Push draw;

struct VS_In {
    [[vk::location(0)]] float3 position : POSITION;
    [[vk::location(1)]] float3 normal   : NORMAL;
    [[vk::location(2)]] float4 color    : COLOR0;
};

struct VS_Out {
    float4 position  : SV_Position;
    [[vk::location(0)]] float3 world_pos : TEXCOORD0;
    [[vk::location(1)]] float3 normal    : TEXCOORD1;
    [[vk::location(2)]] float4 color     : COLOR0;
};

struct PS_Out {
    float4 color : SV_Target0;
    float4 gbuf  : SV_Target1;   // rg: octahedral view-space normal, b: object index, a: 0
};

VS_Out vs_main(VS_In input) {
    VS_Out o;
    float4 world = mul(draw.model, float4(input.position, 1.0));
    o.world_pos  = world.xyz;
    o.normal     = mul((float3x3) draw.model, input.normal);
    o.color      = input.color * draw.tint;
    float4x4 view_proj = mul(frame.proj, frame.view);
    float4 clip  = mul(view_proj, world);
    if (draw.params.z > 0.5) {
        // World size of one internal pixel at this depth (clip.w is 1 in ortho).
        float pixel = 2.0 * clip.w / (abs(frame.proj[1][1]) * frame.viewport.y);
        float3 n    = normalize(o.normal);
        clip       += mul(view_proj, float4(n * (frame.aa.y * pixel), 0.0));
    }
    o.position   = clip;
    return o;
}

PS_Out ps_main(VS_Out input) {
    float3 n = normalize(input.normal);

    float3 v = frame.ortho > 0.5 ? frame.view_back : normalize(frame.camera_pos - input.world_pos);
    float3 l = normalize(frame.light_dir);
    float3 h = normalize(l + v);

    int   mode = (int) (draw.params.x + 0.5);
    float id   = draw.params.y;
    int   hl   = highlight_slot(id);

    float3 base = input.color.rgb;
    if (hl >= 0) base = lerp(base, frame.highlight_color[hl].rgb, frame.glow.z);

    float facing = saturate(dot(n, v));
    float wrap   = saturate(dot(n, l) * 0.5 + 0.5);
    float shade  = frame.shading.x + frame.shading.y * wrap * wrap;
    shade       += frame.shading.w * (1.0 - facing) * (1.0 - facing);
    float spec   = pow(saturate(dot(n, h)), 24.0) * frame.shading.z;
    float3 rgb   = base * max(shade, 0.0) + spec;
    float alpha  = 1.0;

    if (mode == 1) {
        float3 ghost = lerp(frame.xray.rgb, input.color.rgb, frame.xray2.y);
        float  fill  = frame.xray.a;
        float  edge_a = frame.xray2.x;
        if (hl >= 0) { ghost = frame.highlight_color[hl].rgb; fill *= 2.0; edge_a = min(edge_a * 2.0, 1.0); }
        float edge = smoothstep(0.62, 0.95, 1.0 - abs(dot(n, v)));
        rgb   = ghost;
        alpha = saturate(fill + edge_a * edge);
    }

    PS_Out o;
    o.color = float4(rgb, alpha);
    float3 vn = normalize(mul((float3x3) frame.view, n));
    o.gbuf = float4(oct_encode(vn), id / 255.0, 0.0);
    return o;
}
