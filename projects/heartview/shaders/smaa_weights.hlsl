// SMAA pass 2: blending weights from the edge patterns (orthogonal and diagonal searches,
// corner detection) and the area texture. See smaa.hlsli.
#include "smaa.hlsli"

struct VS_Out {
    float4 position  : SV_Position;
    float2 texcoord  : TEXCOORD0;
    float2 pixcoord  : TEXCOORD1;
    float4 offset[3] : TEXCOORD2;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    o.texcoord = fullscreen_texcoord(id);
    SMAABlendingWeightCalculationVS(o.texcoord, o.pixcoord, o.offset);
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    // SMAA 1x: no subsample indices (see @SUBSAMPLE_INDICES in smaa/SMAA.hlsl).
    return SMAABlendingWeightCalculationPS(input.texcoord, input.pixcoord, input.offset,
                                           smaa_edges, smaa_area, smaa_search, float4(0.0, 0.0, 0.0, 0.0));
}
