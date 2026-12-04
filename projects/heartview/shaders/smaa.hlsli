// SMAA 1x for heartview: the reference implementation, smaa/SMAA.hlsl (unmodified, from
// github.com/iryoku/smaa; Jorge Jimenez, Jose I. Echevarria, Belen Masia, Fernando
// Navarro, Diego Gutierrez; MIT license in smaa/LICENSE.txt), configured through its
// porting API: SMAA_CUSTOM_SL with the macros below, SMAA_PRESET_HIGH (threshold 0.1,
// 16 orthogonal and 8 diagonal search steps, corner rounding 25), no predication.
//
// Inputs (set 1, see common.hlsli): the composite image (gamma-space colour, scene +
// outlines + glow), the edges and blending weights targets, and the reference's
// precomputed AreaTex (160 x 560 R8G8) and SearchTex (64 x 16 R8), uploaded unchanged
// by the renderer (build.jai converts smaa/AreaTex.h and smaa/SearchTex.h). Samplers as
// the reference expects: bilinear and nearest, no mips, clamp to edge.
//
// Passes: smaa_edges.hlsl (colour edge detection), smaa_weights.hlsl (blending weight
// calculation with diagonal and corner detection), smaa_blend.hlsl or final.hlsl
// (neighborhood blending).
#include "common.hlsli"

// (1 / width, 1 / height, width, height) of the scene targets.
#define SMAA_RT_METRICS float4(frame.viewport.zw, frame.viewport.xy)
#define SMAA_PRESET_HIGH
#define SMAA_CUSTOM_SL

[[vk::binding(BIND_LINEAR, 1)]] SamplerState smaa_linear;
[[vk::binding(BIND_POINT, 1)]]  SamplerState smaa_point;

// The textures have one mip level, so the implicit-LOD samples are level 0 too; using
// SampleLevel keeps them valid in non-uniform control flow (final.hlsl).
#define SMAATexture2D(tex) Texture2D tex
#define SMAATexturePass2D(tex) tex
#define SMAASampleLevelZero(tex, coord) tex.SampleLevel(smaa_linear, coord, 0)
#define SMAASampleLevelZeroPoint(tex, coord) tex.SampleLevel(smaa_point, coord, 0)
#define SMAASampleLevelZeroOffset(tex, coord, offset) tex.SampleLevel(smaa_linear, coord, 0, offset)
#define SMAASample(tex, coord) tex.SampleLevel(smaa_linear, coord, 0)
#define SMAASamplePoint(tex, coord) tex.SampleLevel(smaa_point, coord, 0)
#define SMAASampleOffset(tex, coord, offset) tex.SampleLevel(smaa_linear, coord, 0, offset)
#define SMAA_FLATTEN [flatten]
#define SMAA_BRANCH [branch]

#include "smaa/SMAA.hlsl"

[[vk::binding(BIND_COMPOSITE, 1)]]    Texture2D smaa_color;     // the image being anti-aliased
[[vk::binding(BIND_SMAA_EDGES, 1)]]   Texture2D smaa_edges;
[[vk::binding(BIND_SMAA_WEIGHTS, 1)]] Texture2D smaa_weights;
[[vk::binding(BIND_SMAA_AREA, 1)]]    Texture2D smaa_area;
[[vk::binding(BIND_SMAA_SEARCH, 1)]]  Texture2D smaa_search;

// Neighborhood blending of the composite at a texture coordinate (smaa_blend.hlsl and
// final.hlsl).
float4 smaa_neighborhood_blending(float2 texcoord) {
    float4 offset;
    SMAANeighborhoodBlendingVS(texcoord, offset);
    return SMAANeighborhoodBlendingPS(texcoord, offset, smaa_color, smaa_weights);
}
