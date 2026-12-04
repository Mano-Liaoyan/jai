// SMAA pass 2: blending weights from the edge patterns and the area table. See smaa.hlsli.
#include "smaa.hlsli"

struct VS_Out {
    float4 position : SV_Position;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    float2 texcoord = input.position.xy * frame.viewport.zw;
    return SMAABlendingWeightCalculation(texcoord);
}
