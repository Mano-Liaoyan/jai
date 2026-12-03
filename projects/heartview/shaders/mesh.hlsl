// Mesh shading: per-vertex color x tint, Lambert (wrapped) + rim + a faint specular.
// The same shader serves the opaque and translucent pipelines (params.x selects).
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

VS_Out vs_main(VS_In input) {
    VS_Out o;
    float4 world = mul(draw.model, float4(input.position, 1.0));
    o.world_pos  = world.xyz;
    o.normal     = mul((float3x3) draw.model, input.normal);
    o.color      = input.color * draw.tint;
    o.position   = mul(frame.proj, mul(frame.view, world));
    return o;
}

float4 ps_main(VS_Out input, bool front_face : SV_IsFrontFace) : SV_Target {
    float3 n = normalize(input.normal);
    if (!front_face) n = -n;                       // back faces of translucent shells

    float3 v = normalize(frame.camera_pos - input.world_pos);
    float3 l = normalize(frame.light_dir);
    float3 h = normalize(l + v);

    float n_dot_l = dot(n, l);
    float diffuse = saturate(n_dot_l * 0.8 + 0.2);  // slightly wrapped Lambert
    float fill    = saturate(-n_dot_l) * 0.15;      // weak fill from the opposite side
    float ambient = 0.22 + 0.08 * n.y;              // hemisphere: a bit brighter on top
    float rim     = pow(1.0 - saturate(dot(n, v)), 3.0);
    float spec    = pow(saturate(dot(n, h)), 48.0) * 0.18;

    float3 base = input.color.rgb;
    float  translucent = draw.params.x;

    float3 rgb = base * (ambient + diffuse * 0.78 + fill);
    rgb += spec * (1.0 - translucent);
    rgb += rim * lerp(0.18, 0.35, translucent) * (base * 0.6 + 0.4);

    // Translucent shells: the silhouette gets more opaque so the outline reads well.
    float alpha = input.color.a;
    alpha = lerp(alpha, saturate(alpha * (1.0 + 2.2 * rim)), translucent);

    return float4(rgb, alpha);
}
