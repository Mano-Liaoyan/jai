// Overlay lines (draw_lines): one instance per world-space segment, expanded in the
// vertex shader to a screen-space quad of the overlay line width plus a 1 px
// anti-aliasing fringe. Drawn in the post pass, on top of everything (no depth test).
#include "common.hlsli"

struct VS_In {
    [[vk::location(0)]] float3 p0 : POSITION0;
    [[vk::location(1)]] float4 c0 : COLOR0;
    [[vk::location(2)]] float3 p1 : POSITION1;
    [[vk::location(3)]] float4 c1 : COLOR1;
};

struct VS_Out {
    float4 position : SV_Position;
    [[vk::location(0)]] float4 color : COLOR0;
    [[vk::location(1)]] float  dist  : TEXCOORD0;   // pixels from the line center, across
};

// World -> swapchain clip space (frame.proj maps into the scene targets, which cover
// only the viewport rectangle; frame.place maps that onto the window).
float4 to_clip(float3 p) {
    float4 c = mul(frame.proj, mul(frame.view, float4(p, 1.0)));
    c.xy = c.xy * frame.place.xy + frame.place.zw * c.w;
    return c;
}

VS_Out vs_main(VS_In input, uint vid : SV_VertexID) {
    float4 a = to_clip(input.p0);
    float4 b = to_clip(input.p1);
    // Clip against the near plane (w small) so a segment behind the camera can't flip.
    const float EPS = 0.001;
    if (a.w < EPS && b.w < EPS) { b = a; }
    else if (a.w < EPS) a = lerp(a, b, (EPS - a.w) / (b.w - a.w));
    else if (b.w < EPS) b = lerp(b, a, (EPS - b.w) / (a.w - b.w));

    float2 half_size = frame.output.xy * 0.5;
    float2 sa = a.xy / a.w * half_size;
    float2 sb = b.xy / b.w * half_size;
    float2 dir = sb - sa;
    float len = length(dir);
    dir = len > 0.0001 ? dir / len : float2(1, 0);
    float2 nrm = float2(-dir.y, dir.x);

    float half_w = frame.misc.y * 0.5 + 1.0;           // + AA fringe
    // Corners: 0 (a,-) 1 (b,-) 2 (b,+) / 0 (a,-) 2 (b,+) 3 (a,+)
    uint corner_ids[6] = { 0, 1, 2, 0, 2, 3 };
    uint c = corner_ids[vid];
    bool at_b  = c == 1 || c == 2;
    float side = (c == 2 || c == 3) ? 1.0 : -1.0;
    float2 s = (at_b ? sb + dir : sa - dir) + nrm * side * half_w;

    VS_Out o;
    o.position = float4(s / half_size, 0.0, 1.0);
    o.color    = at_b ? input.c1 : input.c0;
    o.dist     = side * half_w;
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    float half_w = frame.misc.y * 0.5;
    float a = saturate(half_w + 0.5 - abs(input.dist));
    return float4(input.color.rgb, input.color.a * a);
}
