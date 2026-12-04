// SMAA pass 1: colour edge detection on the composite image (scene + outlines), into the
// edges target (r: edge on the left, g: edge on the top; cleared to 0, pixels without an
// edge are discarded). See smaa.hlsli.
#include "smaa.hlsli"

struct VS_Out {
    float4 position  : SV_Position;
    float2 texcoord  : TEXCOORD0;
    float4 offset[3] : TEXCOORD1;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    o.texcoord = fullscreen_texcoord(id);
    SMAAEdgeDetectionVS(o.texcoord, o.offset);
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    return float4(SMAAColorEdgeDetectionPS(input.texcoord, input.offset, smaa_color), 0.0, 0.0);
}
