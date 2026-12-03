// Dear ImGui: 2D triangles in pixel coordinates, one font/user texture per draw command.

struct ImGui_Push {
    float2 scale;
    float2 translate;
};
[[vk::push_constant]] ImGui_Push pc;

[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] Texture2D    font_texture;
[[vk::combinedImageSampler]] [[vk::binding(0, 0)]] SamplerState font_sampler;

struct VS_In {
    [[vk::location(0)]] float2 position : POSITION;
    [[vk::location(1)]] float2 uv       : TEXCOORD0;
    [[vk::location(2)]] float4 color    : COLOR0;
};

struct VS_Out {
    float4 position : SV_Position;
    [[vk::location(0)]] float4 color : COLOR0;
    [[vk::location(1)]] float2 uv    : TEXCOORD0;
};

VS_Out vs_main(VS_In input) {
    VS_Out o;
    o.position = float4(input.position * pc.scale + pc.translate, 0.0, 1.0);
    o.color    = input.color;
    o.uv       = input.uv;
    return o;
}

float4 ps_main(VS_Out input) : SV_Target {
    return input.color * font_texture.Sample(font_sampler, input.uv);
}
