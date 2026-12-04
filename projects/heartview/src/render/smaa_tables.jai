// SMAA lookup textures, computed while compiling (#run) by a Jai port of the reference
// generators of SMAA (Scripts/AreaTex.py and Scripts/SearchTex.py). The renderer runs
// SMAA 1x without diagonal detection, so only the orthogonal area table for subsample
// offset 0 is generated (the first 80 x 80 block of the reference AreaTex), plus the full
// search table. shaders/smaa.hlsli reads them.
//
// SMAA: Copyright (C) 2013 Jorge Jimenez (jorge@iryoku.com)
//       Copyright (C) 2013 Jose I. Echevarria (joseignacioechevarria@gmail.com)
//       Copyright (C) 2013 Belen Masia (bmasia@unizar.es)
//       Copyright (C) 2013 Fernando Navarro (fernandn@microsoft.com)
//       Copyright (C) 2013 Diego Gutierrez (diegog@unizar.es)
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// this software and associated documentation files (the "Software"), to deal in
// the Software without restriction, including without limitation the rights to
// use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
// of the Software, and to permit persons to whom the Software is furnished to
// do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software. As clarification, there
// is no requirement that the copyright notice and permission be included in
// binary distributions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

SMAA_AREA_TILE       :: 16;                   // SMAA_AREATEX_MAX_DISTANCE: texels per distance axis
SMAA_AREA_TEX_WIDTH  :: 5 * SMAA_AREA_TILE;   // 5 x 5 tiles: crossing-edge values 0..4 at each end
SMAA_AREA_TEX_HEIGHT :: 5 * SMAA_AREA_TILE;
SMAA_SEARCH_TEX_WIDTH  :: 64;
SMAA_SEARCH_TEX_HEIGHT :: 16;

SMAA_AREA_TEX   :: #run smaa_make_area_tex();     // R8G8_UNORM, row-major
SMAA_SEARCH_TEX :: #run smaa_make_search_tex();   // R8_UNORM, row-major

#scope_file

// AreaTex.py, orthogonal part.

SMOOTH_MAX_DISTANCE :: 32.0;   // u-shapes shorter than this are smoothed

Pair :: struct { a, b: float64; }   // (area below the edge, area above it)

pair_add   :: (x: Pair, y: Pair) -> Pair { return .{x.a + y.a, x.b + y.b}; }
pair_scale :: (x: Pair, s: float64) -> Pair { return .{x.a * s, x.b * s}; }
pair_lerp  :: (x: Pair, y: Pair, t: float64) -> Pair { return .{x.a + (y.a - x.a) * t, x.b + (y.b - x.b) * t}; }

// The area between the edge (y = 0) and the line p1 -> p2 inside the pixel x .. x + 1.
area :: (p1x: float64, p1y: float64, p2x: float64, p2y: float64, x: float64) -> Pair {
    dx := p2x - p1x;
    dy := p2y - p1y;
    x1 := x;
    x2 := x + 1.0;
    y1 := p1y + dy * (x1 - p1x) / dx;
    y2 := p1y + dy * (x2 - p1x) / dx;

    inside := (x1 >= p1x && x1 < p2x) || (x2 > p1x && x2 <= p2x);
    if !inside return .{0, 0};

    trapezoid := (y1 < 0) == (y2 < 0) || abs(y1) < 0.0001 || abs(y2) < 0.0001;
    if trapezoid {
        a := (y1 + y2) / 2;
        if a < 0 return .{abs(a), 0};
        return .{0, abs(a)};
    }

    // Two triangles, split where the line crosses the edge.
    xc := -p1y * dx / dy + p1x;
    fraction := xc - floor(xc);
    a1 := ifx xc > p1x then y1 * fraction / 2 else 0.0;
    a2 := ifx xc < p2x then y2 * (1.0 - fraction) / 2 else 0.0;
    a  := ifx abs(a1) > abs(a2) then a1 else -a2;
    if a < 0 return .{abs(a1), abs(a2)};
    return .{abs(a2), abs(a1)};
}

// Smoothing for short u-patterns.
smooth_area :: (d: float64, a1: Pair, a2: Pair) -> Pair {
    b1 := pair_scale(Pair.{sqrt(a1.a * 2), sqrt(a1.b * 2)}, 0.5);
    b2 := pair_scale(Pair.{sqrt(a2.a * 2), sqrt(a2.b * 2)}, 0.5);
    p := clamp(d / SMOOTH_MAX_DISTANCE, 0.0, 1.0);
    return pair_add(pair_lerp(b1, a1, p), pair_lerp(b2, a2, p));
}

// The area for one of the 16 crossing-edge patterns at the ends of an edge, for the pixel
// `left` pixels from its left end and `right` from its right end (subsample offset 0).
area_ortho :: (pattern: int, left_i: int, right_i: int) -> Pair {
    left  := cast(float64) left_i;
    right := cast(float64) right_i;
    d  := left + right + 1;
    o1 := 0.5;
    o2 := -0.5;
    half := d / 2;

    if pattern == {
      case 0;   //    ------
        return .{0, 0};
      case 1;   //   .------   (L patterns are only revectorized on the crossing edge side)
        if left <= right return area(0, o2, half, 0, left);
        return .{0, 0};
      case 2;   //    ------.
        if left >= right return area(half, 0, d, o2, left);
        return .{0, 0};
      case 3;   //   .------.
        a1 := area(0, o2, half, 0, left);
        a2 := area(half, 0, d, o2, left);
        return smooth_area(d, a1, a2);
      case 4;   //   `------
        if left <= right return area(0, o1, half, 0, left);
        return .{0, 0};
      case 5;   //   +------
        return .{0, 0};
      case 6;   //   `------.
        return area(0, o1, d, o2, left);
      case 7;   //   +------.
        return area(0, o1, d, o2, left);
      case 8;   //    ------´
        if left >= right return area(half, 0, d, o1, left);
        return .{0, 0};
      case 9;   //   .------´
        return area(0, o2, d, o1, left);
      case 10;  //    ------+
        return .{0, 0};
      case 11;  //   .------+
        return area(0, o2, d, o1, left);
      case 12;  //   `------´
        a1 := area(0, o1, half, 0, left);
        a2 := area(half, 0, d, o1, left);
        return smooth_area(d, a1, a2);
      case 13;  //   +------´
        return area(0, o2, d, o1, left);
      case 14;  //   `------+
        return area(0, o1, d, o2, left);
      case 15;  //   +------+
        return .{0, 0};
    }
    return .{0, 0};
}

// Crossing-edge values (e1, e2) x 4 for each pattern: 1 = edge above, 3 = edge below, 4 = both.
Edge_Pair :: struct { e1, e2: int; }
EDGES_ORTHO :: Edge_Pair.[
    .{0, 0}, .{3, 0}, .{0, 3}, .{3, 3}, .{1, 0}, .{4, 0}, .{1, 3}, .{4, 3},
    .{0, 1}, .{3, 1}, .{0, 4}, .{3, 4}, .{1, 1}, .{4, 1}, .{1, 4}, .{4, 4},
];

smaa_make_area_tex :: () -> [SMAA_AREA_TEX_WIDTH * SMAA_AREA_TEX_HEIGHT * 2] u8 {
    tex: [SMAA_AREA_TEX_WIDTH * SMAA_AREA_TEX_HEIGHT * 2] u8;
    to_unorm :: (v: float64) -> u8 { return cast(u8) clamp(cast(int) (v * 255 + 0.5), 0, 255); }
    for pattern: 0..15 {
        e := EDGES_ORTHO[pattern];
        for y: 0..SMAA_AREA_TILE - 1 {
            for x: 0..SMAA_AREA_TILE - 1 {
                // Distances are stored quadratically compressed: texel i holds distance i^2.
                a := area_ortho(pattern, x * x, y * y);
                tx := e.e1 * SMAA_AREA_TILE + x;
                ty := e.e2 * SMAA_AREA_TILE + y;
                index := (ty * SMAA_AREA_TEX_WIDTH + tx) * 2;
                tex[index]     = to_unorm(a.a);
                tex[index + 1] = to_unorm(a.b);
            }
        }
    }
    return tex;
}

// SearchTex.py.
//
// A search step fetches the edges texture between two pixels with bilinear filtering
// (offset -0.25, -0.125), which mixes four edge flags into one value:
//   e[0] e[1]      top-left 1/32, top-right 3/32,
//   e[2] e[3]      bottom-left 7/32, bottom-right (the current pixel) 21/32.
// The table turns that value back into the flags and says how many more pixels (0..2)
// the edge continues past the last step.

decode_bilinear :: (value_32nds: int) -> ok: bool, e: [4] int {
    for bits: 0..15 {
        e: [4] int = .[bits & 1, (bits >> 1) & 1, (bits >> 2) & 1, (bits >> 3) & 1];
        if e[0] * 1 + e[1] * 3 + e[2] * 7 + e[3] * 21 == value_32nds return true, e;
    }
    return false, .[0, 0, 0, 0];
}

delta_left :: (left: [4] int, top: [4] int) -> int {
    d := 0;
    if top[3] == 1  d += 1;   // the edge continues: one more pixel
    if d == 1 && top[2] == 1 && left[1] != 1 && left[3] != 1  d += 1;   // and another, with no crossing edge
    return d;
}

delta_right :: (left: [4] int, top: [4] int) -> int {
    d := 0;
    if top[3] == 1 && left[1] != 1 && left[3] != 1  d += 1;
    if d == 1 && top[2] == 1 && left[0] != 1 && left[2] != 1  d += 1;
    return d;
}

smaa_make_search_tex :: () -> [SMAA_SEARCH_TEX_WIDTH * SMAA_SEARCH_TEX_HEIGHT] u8 {
    // The reference image is 66 x 33 (left deltas in x 0..32, right deltas in x 33..65);
    // it is cropped to rows 17..32, columns 0..63 and flipped vertically.
    full: [66 * 33] u8;
    for y: 0..32 {
        for x: 0..32 {
            ok_l, left := decode_bilinear(x);
            ok_t, top  := decode_bilinear(y);
            if !ok_l || !ok_t continue;
            full[y * 66 + x]      = cast(u8) (127 * delta_left(left, top));
            full[y * 66 + 33 + x] = cast(u8) (127 * delta_right(left, top));
        }
    }
    tex: [SMAA_SEARCH_TEX_WIDTH * SMAA_SEARCH_TEX_HEIGHT] u8;
    for r: 0..SMAA_SEARCH_TEX_HEIGHT - 1 {
        for c: 0..SMAA_SEARCH_TEX_WIDTH - 1 {
            tex[r * SMAA_SEARCH_TEX_WIDTH + c] = full[(32 - r) * 66 + c];
        }
    }
    return tex;
}
