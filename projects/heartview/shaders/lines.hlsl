// Debug / overlay lines: world-space line list with a color per vertex.
#include "common.hlsli"

struct VS_In {
    [[vk::location(0)]] float3 position : POSITION;
    [[vk::location(1)]] float4 color    : COLOR0;
};

struct VS_Out {
    float4 position : SV_Position;
    [[vk::location(0)]] float4 color : COLOR0;
};

VS_Out vs_main(VS_In input) {
    VS_Out o;
    o.position = mul(frame.proj, mul(frame.view, float4(input.position, 1.0)));
    o.color    = input.color;
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    return input.color;
}
