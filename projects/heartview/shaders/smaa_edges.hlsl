// SMAA pass 1: luma edge detection on the composite image (scene + outlines), into the
// edges target (r: edge on the left, g: edge on the top; cleared to 0, other pixels
// are discarded). See smaa.hlsli.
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
    return float4(SMAALumaEdgeDetection(texcoord), 0.0, 0.0);
}
