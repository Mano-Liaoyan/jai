// Full-screen vertical gradient, drawn first in the pass (no vertex buffer).

struct Background_Push {
    float4 top;
    float4 bottom;
};
[[vk::push_constant]] Background_Push bg;

struct VS_Out {
    float4 position : SV_Position;
    [[vk::location(0)]] float t : TEXCOORD0;
};

VS_Out vs_main(uint id : SV_VertexID) {
    float2 uv = float2((id << 1) & 2, id & 2);     // (0,0) (2,0) (0,2)
    VS_Out o;
    o.position = float4(uv * 2.0 - 1.0, 0.0, 1.0); // Vulkan NDC: y = -1 is the top
    o.t        = uv.y;
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    return lerp(bg.top, bg.bottom, saturate(input.t));
}
