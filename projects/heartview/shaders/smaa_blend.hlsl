// SMAA pass 3 at a render scale above 1: neighborhood blending into the anti-aliased
// image at the render scale, which final.hlsl then downsamples. (At render scale 1
// final.hlsl blends straight into the swapchain.) See smaa.hlsli.
#include "smaa.hlsli"

struct VS_Out {
    float4 position : SV_Position;
    float2 texcoord : TEXCOORD0;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    o.texcoord = fullscreen_texcoord(id);
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    return smaa_neighborhood_blending(input.texcoord);
}
