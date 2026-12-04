// Outline pass, at the render scale (one full-screen triangle into the composite image):
//   - the resolved scene color,
//   - anti-aliased outlines along the borders between regions (regions.hlsl): object
//     boundaries and silhouettes (the object changes) and creases or self-occluding
//     contours (the normal jumps by more than the crease angle within one object, so no
//     depth buffer is needed),
//   - a soft glow around highlighted objects (highlight_object).
//
// The outlines are analytic: each pixel estimates its distance to the nearest border
// with sub-pixel precision and takes the coverage of a line of the outline width
// centered on that border, box-filtered over the pixel. The distance comes from the
// MSAA coverage of the regions: walking from the pixel along +x, -x, +y and -y (up to
// misc.z pixels), the border lies where the fraction of the pixel's own region drops
// below one half; a partly covered pixel places it within the pixel (fraction - 1/2,
// scaled by the edge's slope along that axis, from the coverage gradient). The two axis
// distances combine into the perpendicular distance (1 / d^2 = 1 / dx^2 + 1 / dy^2), so
// the width is the same at every orientation and the line moves smoothly with the
// geometry instead of snapping from pixel to pixel: no shimmer while rotating.
// Regions continue along the walk from pixel to pixel, so a smoothly curving surface
// never meets itself as a crease.
//
// The cross of neighbors (two steps each way) comes from four Gathers of 2 x 2 texels
// arranged as a pinwheel around the pixel, plus the pixel itself.
#include "common.hlsli"

[[vk::binding(BIND_SCENE_COLOR, 1)]] Texture2D<float4> scene_color;
[[vk::binding(BIND_GBUFFER_AVG, 1)]] Texture2D<float4> gbuffer_avg;
[[vk::binding(BIND_REGIONS, 1)]]     Texture2D<uint>   regions;
[[vk::binding(BIND_POINT, 1)]]       SamplerState      point_clamp;

struct VS_Out {
    float4 position : SV_Position;
};

VS_Out vs_main(uint id : SV_VertexID) {
    VS_Out o;
    o.position = fullscreen_position(id);
    return o;
}

#define MAX_REACH 3   // misc.z is 1..MAX_REACH

// Fields of a region texel (regions.hlsl).
uint   object_a(uint v) { return v & 255; }
uint   object_b(uint v) { return (v >> 8) & 255; }
float  count_a(uint v)  { return (float) ((v >> 16) & 15); }
float3 normal_a(uint v) { return oct_decode(float2((v >> 20) & 63, (v >> 26) & 63) / 63.0); }

// Same objects and sample counts, normal within 3/63 per axis: certainly the same region.
bool nearly_same(uint q, uint v) {
    int2 dq = int2((q >> 20) & 63, (q >> 26) & 63) - int2((v >> 20) & 63, (v >> 26) & 63);
    return ((q ^ v) & 0xFFFFF) == 0 && all(abs(dq) <= 3);
}

float3 line_color_for(float id_a, float id_b) {
    int hl = highlight_slot(id_a);
    if (hl < 0) hl = highlight_slot(id_b);
    return hl >= 0 ? frame.highlight_color[hl].rgb : frame.line_color.rgb;
}

// Coverage of a pixel whose center is `d` px from the middle of a line `width` px wide
// (a box filter of the pixel across the line).
float line_coverage(float d, float width) {
    float half_w = width * 0.5;
    return saturate(min(d + 0.5, half_w) - max(d - 0.5, -half_w));
}

static const int2 DIRS[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
static const float FAR = 1.0e6;

// Fraction of region texel q that continues the region (id0, n_ref); na is the normal of
// q's majority A and a_in whether A is that region. Where the region ends the majority A
// is the other region (if A continued, at least half of the pixel would); B (no normal
// stored) continues if it is the same object.
float region_fraction(uint q, uint id0, float3 n_ref, float samples, out float3 na, out bool a_in) {
    uint  qa = object_a(q);
    float fa = count_a(q) / samples;
    na   = normal_a(q);
    a_in = qa == id0 && (id0 == 0 || dot(na, n_ref) > frame.edge.y);
    bool b_in = !a_in && fa < 1.0 && object_b(q) == id0;
    return a_in ? fa : (b_in ? 1.0 - fa : 0.0);
}

// Walks one direction (q[k] is k + 1 pixels away) until the region (id0, n0) ends.
// t: distance from the pixel center to the border (FAR if none in reach), s: the line
// strength there, other: the object across it.
void border_along(uint q[MAX_REACH], int reach, uint id0, float3 n0, float f0, float samples, float sigma,
                  out float t, out float s, out uint other) {
    t = FAR; s = 0.0; other = id0;
    float3 n_ref  = n0;
    float  f_prev = f0;
    [unroll] for (int k = 0; k < MAX_REACH; k++) {
        if (k >= reach) break;
        float3 na;
        bool   a_in;
        float  f = region_fraction(q[k], id0, n_ref, samples, na, a_in);
        if (f < 0.5) {
            // The border lies between the pixels k and k + 1 steps away: within a partly
            // covered one, at (fraction - 1/2) scaled by the slope; else halfway.
            float step = k + 1.0;
            bool  in_before = f_prev < 1.0;
            bool  in_after  = f > 0.0;
            float t_before  = (step - 1.0) + (f_prev - 0.5) * sigma;
            float t_after   = step + (f - 0.5) * sigma;
            t = in_before && in_after ? 0.5 * (t_before + t_after) : in_before ? t_before : in_after ? t_after : step - 0.5;
            t = clamp(t, step - 1.0, step);
            other = object_a(q[k]);
            // Another object: a boundary. The same object: a crease, fading in over the crease band.
            s = other != id0 ? frame.edge.w : (1.0 - smoothstep(frame.edge.x, frame.edge.y, dot(n_ref, na))) * frame.edge.z;
            return;
        }
        if (a_in) n_ref = na;
        f_prev = f;
    }
}


float4 ps_main(VS_Out input) : SV_Target {
    int2  p    = int2(input.position.xy);
    int2  size = int2(frame.viewport.xy);
    float samples = frame.samples;
    int   reach = (int) frame.misc.z;

    float3 rgb = scene_color.Load(int3(p, 0)).rgb;

    // The region texels along the four directions, v[direction][step - 1].
    uint v0 = regions.Load(int3(p, 0));
    uint v[4][MAX_REACH];
    {
        float2 texel = frame.viewport.zw;
        // Gather returns (x, y+1), (x+1, y+1), (x+1, y), (x, y) for the 2 x 2 block at (x, y).
        uint4 right = regions.Gather(point_clamp, (float2(p + int2( 1,  0)) + 1.0) * texel);
        uint4 down  = regions.Gather(point_clamp, (float2(p + int2(-1,  1)) + 1.0) * texel);
        uint4 left  = regions.Gather(point_clamp, (float2(p + int2(-2, -1)) + 1.0) * texel);
        uint4 up    = regions.Gather(point_clamp, (float2(p + int2( 0, -2)) + 1.0) * texel);
        v[0][0] = right.w; v[0][1] = right.z;
        v[1][0] = left.y;  v[1][1] = left.x;
        v[2][0] = down.z;  v[2][1] = down.y;
        v[3][0] = up.x;    v[3][1] = up.w;
        v[0][2] = v[0][1]; v[1][2] = v[1][1]; v[2][2] = v[2][1]; v[3][2] = v[3][1];
        [branch] if (reach > 2) {
            [unroll] for (int d = 0; d < 4; d++) v[d][2] = regions.Load(int3(clamp(p + DIRS[d] * 3, int2(0, 0), size - 1), 0));
        }
    }

    uint  id0 = object_a(v0);
    float f0  = count_a(v0) / samples;

    // Interior of a region (the common case): nothing to walk.
    bool interior = f0 >= 1.0;
    [unroll] for (int d = 0; d < 4; d++) {
        [unroll] for (int k = 0; k < MAX_REACH; k++) {
            if (k < reach) interior = interior && nearly_same(v[d][k], v0);
        }
    }

    float  alpha    = 0.0;
    float3 line_rgb = frame.line_color.rgb;
    [branch] if (!interior) {
        float3 n0 = normal_a(v0);

        // Slope of the coverage along each axis relative to the steeper one: along the
        // axis more perpendicular to the edge the coverage changes 1 per px, along the
        // other slower, so its partial coverage stands for a longer distance.
        float3 na;
        bool   a_in;
        float gx = abs(region_fraction(v[1][0], id0, n0, samples, na, a_in) - region_fraction(v[0][0], id0, n0, samples, na, a_in));
        float gy = abs(region_fraction(v[3][0], id0, n0, samples, na, a_in) - region_fraction(v[2][0], id0, n0, samples, na, a_in));
        float gmax = max(gx, gy);
        float2 sigma = gmax > 0.01 ? 1.0 / max(float2(gx, gy) / gmax, 0.25) : float2(1.0, 1.0);

        // Nearest border along each axis, its strength and the object across it.
        float2 dist = float2(FAR, FAR);
        float2 axis_strength = float2(0.0, 0.0);
        uint2  axis_other = uint2(id0, id0);
        [unroll] for (int d = 0; d < 4; d++) {
            int axis = d >> 1;
            float t, s;
            uint  o;
            border_along(v[d], reach, id0, n0, f0, samples, sigma[axis], t, s, o);
            if (t < dist[axis]) { dist[axis] = t; axis_strength[axis] = s; axis_other[axis] = o; }
        }

        [branch] if (dist.x < FAR || dist.y < FAR) {
            float dx = dist.x, dy = dist.y;
            float b = (dx < FAR && dy < FAR) ? dx * dy * rsqrt(max(dx * dx + dy * dy, 1e-8)) : min(dx, dy);
            int   near_axis = dx <= dy ? 0 : 1;
            float s = max(axis_strength[near_axis], (dx < FAR && dy < FAR) ? axis_strength[1 - near_axis] : 0.0);
            alpha    = line_coverage(b, frame.misc.x) * s;
            line_rgb = line_color_for((float) id0, (float) axis_other[near_axis]);
        }
    }

    // Glow: a soft halo outside highlighted objects (two rings of taps on the 1x average;
    // boundary pixels there have mixed ids and simply don't count).
    int count = (int) frame.glow.y;
    if (count > 0) {
        float center = (float) decode_id(gbuffer_avg.Load(int3(p, 0)));
        float radius = frame.misc.w;
        for (int h = 0; h < count; h++) {
            if (frame.highlight_color[h].a < 0.5) continue;
            float hid = frame.highlight_ids[h];
            if (abs(center - hid) < 0.5) continue;
            float hits = 0.0;
            [unroll] for (int t = 0; t < 8; t++) {
                float ang = t * 0.785398 + 0.392699;
                float2 dir = float2(cos(ang), sin(ang));
                int2 q1 = clamp(p + int2(dir * radius * 0.45), int2(0, 0), size - 1);
                int2 q2 = clamp(p + int2(dir * radius), int2(0, 0), size - 1);
                if (abs((float) decode_id(gbuffer_avg.Load(int3(q1, 0))) - hid) < 0.5) hits += 1.0;
                if (abs((float) decode_id(gbuffer_avg.Load(int3(q2, 0))) - hid) < 0.5) hits += 0.5;
            }
            float glow = saturate(hits / 6.0) * frame.glow.x;
            rgb = lerp(rgb, frame.highlight_color[h].rgb, glow);
        }
    }

    rgb = lerp(rgb, line_rgb, saturate(alpha) * frame.line_color.a);
    return float4(rgb, 1.0);
}
