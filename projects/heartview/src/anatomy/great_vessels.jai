// Great vessels (§3.2), as in a textbook schematic seen from the front:
//   AORTA             ascending aorta, arch and a descending stub, with the
//                     brachiocephalic trunk, left common carotid and left subclavian stubs
//   PULMONARY_ARTERY  pulmonary trunk with left / right pulmonary artery stubs
//   SVC, IVC          the venae cavae entering the right atrium
//   PULMONARY_VEINS   four stubs entering the left atrium
// Every free tube end is open and shows a dark lumen ring (a rim, a short inward-
// facing inner wall and a dark bottom), all in the same mesh as the vessel. The
// tubes start buried in the myocardium (opaque) or in their parent vessel.
//
// The aorta centreline is also used for the coronary ostia and for picking. The
// aortic and pulmonary roots are clipped just under the epicardium (per azimuth)
// and flare a little where they leave the heart (the sinuses of Valsalva).

Great_Vessel :: enum u8 { AORTA; PULMONARY_ARTERY; SVC; IVC; PULMONARY_VEINS; }
GREAT_VESSEL_COUNT :: 5;

// Display values (§6: flat greys).
GREAT_VESSEL_COLOR :: Vector4.{0.200, 0.204, 0.216, 1};   // #333437
LUMEN_COLOR        :: Vector4.{0.055, 0.055, 0.060, 1};   // the dark inside of an open end

// One vessel (group) per mesh, so outlines separate them (one object id each).
build_great_vessel_mesh :: (v: Great_Vessel, out: *Mesh_Data) {
    mesh_reset(out);
    ensure_vessel_paths();
    if v == {
        case .AORTA;
            sweep_rooted(out, aorta_points, aorta_radii, 40, AORTIC_SINUS_FLARE, ROOT_CLIP_TOP, open_end = true);
            for arch_branches  sweep_stub(out, it.points, it.radii, 20);
        case .PULMONARY_ARTERY;
            sweep_rooted(out, pulmonary_points, pulmonary_radii, 36, PULMONARY_ROOT_FLARE, PULMONARY_CLIP_TOP, open_end = false);
            sweep_stub(out, lpa_points, lpa_radii, 28);
            sweep_stub(out, rpa_points, rpa_radii, 28);
        case .SVC;
            sweep_stub(out, svc_points, svc_radii, 28);
        case .IVC;
            sweep_stub(out, ivc_points, ivc_radii, 28);
        case .PULMONARY_VEINS;
            for pulmonary_veins  sweep_stub(out, it.points, it.radii, 20);
    }
}

// Dense aorta centreline (root first) and its radii; built on first use.
aorta_centerline :: () -> points: [] Vector3, radii: [] float {
    ensure_vessel_paths();
    return aorta_points, aorta_radii;
}

// Point on the aortic wall at arc length `s_mm` above the root, facing `dir`
// (projected perpendicular to the aorta axis). Returns the wall point, the
// outward wall normal and the axis point.
aorta_wall_point :: (s_mm: float, dir: Vector3) -> wall: Vector3, normal: Vector3, axis: Vector3 {
    ensure_vessel_paths();
    s := clamp(s_mm, 0, aorta_length);
    axis_point, t, r := path_frame(aorta_points, aorta_radii, aorta_cum, s);
    n := normalize(dir - t * dot(dir, t));
    return axis_point + n * r, n, axis_point;
}

// Axis point, unit tangent and radius of the aorta at arc length s from the
// valve point. Below the valve (s < 0) the axis is extended straight down.
aorta_frame :: (s: float) -> axis: Vector3, tangent: Vector3, radius: float {
    ensure_vessel_paths();
    a, t, r := path_frame(aorta_points, aorta_radii, aorta_cum, s);
    return a, t, r;
}

// Arc length (from the valve point, may be negative) where the aortic wall
// facing `dir`, sinus flare included, comes out of the myocardium. The root
// mesh is clipped along this line, AORTIC_ROOT_DEPTH under the epicardium.
aortic_root_junction_s :: (dir: Vector3) -> float {
    ensure_vessel_paths();
    depth_at :: (s: float, dir: Vector3) -> float {
        axis, t, r := path_frame(aorta_points, aorta_radii, aorta_cum, s);
        n := normalize(dir - t * dot(dir, t));
        return myocardium_surface_distance(axis + n * (r + AORTIC_SINUS_FLARE));
    }
    // Search down from the top so a wall that dips back in further down is clipped too.
    STEP :: 0.5;
    s := ROOT_CLIP_TOP;
    while s > -ROOT_EXTENSION {
        lo := s - STEP;
        if depth_at(lo, dir) < -AORTIC_ROOT_DEPTH {
            hi := s;
            for 1..10 {
                mid := (lo + hi) * 0.5;
                if depth_at(mid, dir) < -AORTIC_ROOT_DEPTH  lo = mid; else hi = mid;
            }
            return (lo + hi) * 0.5;
        }
        s = lo;
    }
    return -ROOT_EXTENSION;
}

// Extra wall radius at `above` mm above the root junction: the sinus bulge,
// fading out toward the sinotubular junction.
aortic_sinus_flare :: (above: float) -> float { return root_flare(above, AORTIC_SINUS_FLARE); }

AORTIC_ROOT_DEPTH :: 0.3;   // the clipped root edge sits this far under the epicardium

// Appends the dark lumen of an open tube end: a rim (outer radius -> inner) facing
// `t`, an inner wall going `depth` back into the tube with normals toward the
// axis, and a dark bottom. `n` is the ring's frame normal (as in tube_sweep: the
// ring vertex k sits at center + (n cos a + cross(t, n) sin a) * radius), so the
// rim meets the tube's end ring exactly. t points out of the tube.
add_open_end :: (out: *Mesh_Data, center: Vector3, t: Vector3, n: Vector3, radius: float, sides: int,
                 color := GREAT_VESSEL_COLOR, lumen := LUMEN_COLOR) {
    wall  := max(0.6, radius * 0.11);
    inner := radius - wall;
    depth := min(radius * 0.8, 6.0);
    b := cross(t, n);
    S := cast(u32) sides;

    dirs := NewArray(sides, Vector3,, temp);
    for k: 0..sides - 1 {
        angle := TAU * cast(float) k / cast(float) sides;
        dirs[k] = n * cos(angle) + b * sin(angle);
    }
    // Rim: outer ring then inner ring, normal t.
    rim := cast(u32) out.vertices.count;
    for k: 0..sides - 1 {
        array_add(*out.vertices, .{center + dirs[k] * radius, t, color});
        array_add(*out.vertices, .{center + dirs[k] * inner,  t, color});
    }
    for k: 0..S - 1 {
        k1 := (k + 1) % S;
        o0 := rim + 2 * k;  i0 := o0 + 1;
        o1 := rim + 2 * k1; i1 := o1 + 1;
        array_add(*out.indices, o0, o1, i0,  o1, i1, i0);
    }
    // Inner wall: normals toward the axis, so its front faces face inward.
    wall_base := cast(u32) out.vertices.count;
    for k: 0..sides - 1  array_add(*out.vertices, .{center + dirs[k] * inner, -dirs[k], lumen});
    for k: 0..sides - 1  array_add(*out.vertices, .{center - t * depth + dirs[k] * inner, -dirs[k], lumen});
    for k: 0..S - 1 {
        k1 := (k + 1) % S;
        a := wall_base + k;     b1 := wall_base + k1;      // at the rim
        c := wall_base + S + k; d := wall_base + S + k1;   // deep
        array_add(*out.indices, a, b1, c,  b1, d, c);
    }
    // Bottom, facing out of the tube.
    bottom := cast(u32) out.vertices.count;
    array_add(*out.vertices, .{center - t * depth, t, lumen});
    for k: 0..sides - 1  array_add(*out.vertices, .{center - t * depth + dirs[k] * inner, t, lumen});
    for k: 0..S - 1 {
        k1 := (k + 1) % S;
        array_add(*out.indices, bottom, bottom + 1 + k, bottom + 1 + k1);
    }
}

#scope_file

AORTIC_SINUS_FLARE   :: 2.2;   // mm of extra radius right at the junction
PULMONARY_ROOT_FLARE :: 1.2;
ROOT_FLARE_LENGTH    :: 9.0;   // mm over which the flare fades out
ROOT_EXTENSION       :: 20.0;  // the root sweep starts this far below the valve point
ROOT_CLIP_TOP        :: 50.0;  // no clipping above this arc length (aorta)
PULMONARY_CLIP_TOP   :: 14.0;

Path :: struct { points: [..] Vector3; radii: [..] float; }

aorta_points:     [..] Vector3;
aorta_radii:      [..] float;
aorta_cum:        [..] float;
aorta_length:     float;
pulmonary_points: [..] Vector3;
pulmonary_radii:  [..] float;
lpa_points:       [..] Vector3;
lpa_radii:        [..] float;
rpa_points:       [..] Vector3;
rpa_radii:        [..] float;
svc_points:       [..] Vector3;
svc_radii:        [..] float;
ivc_points:       [..] Vector3;
ivc_radii:        [..] float;
arch_branches:    [3] Path;
pulmonary_veins:  [4] Path;
paths_built := false;

// Heart-local anchor points (see heart_shape.jai), converted to model space.
AORTIC_VALVE_LOCAL    :: Vector3.{-3, 32, -3};
PULMONARY_VALVE_LOCAL :: Vector3.{ 2, 41, 12};

ensure_vessel_paths :: () {
    if paths_built return;
    paths_built = true;

    // Aorta: ascending, the arch over the right pulmonary artery toward the
    // patient's left and back, and the start of the descending aorta.
    root := heart_to_model(AORTIC_VALVE_LOCAL);
    aorta_knots := Vector3.[
        root,
        root + .{ -5, 16,  3},
        root + .{ -8, 32,  3},
        root + .{ -4, 47, -2},
        root + .{  7, 55, -12},
        root + .{ 18, 51, -26},
        root + .{ 26, 38, -36},
        root + .{ 28, 22, -41},
        root + .{ 28, 10, -43},
    ];
    aorta_r := float.[15.5, 15, 14, 13.5, 13, 12.5, 12, 11.5, 11.5];
    make_path(aorta_knots, aorta_r, *aorta_points, *aorta_radii);
    polyline_cumulative_lengths(aorta_points, *aorta_cum);
    aorta_length = aorta_cum[aorta_cum.count - 1];

    // Arch branches, right to left, leaving the top of the arch.
    Branch :: struct { near: Vector3; dir: Vector3; radius: float; out_len: float; }
    branches :: Branch.[
        .{.{-3, 49, -2},  .{-0.40, 1, 0.12}, 6.5, 22},   // brachiocephalic trunk
        .{.{ 6, 55, -11}, .{ 0.05, 1, 0.00}, 4.2, 20},   // left common carotid
        .{.{14, 53, -21}, .{ 0.35, 1, -0.1}, 5.0, 20},   // left subclavian
    ];
    for b, i: branches {
        axis, _, r := nearest_on_path(aorta_points, aorta_radii, root + b.near);
        dir := normalize(b.dir);
        straight_path(*arch_branches[i], axis, dir, r + b.out_len, b.radius);
    }

    pv := heart_to_model(PULMONARY_VALVE_LOCAL) + .{4, -2, 11};
    // Kept slim and leaning back so the proximal LAD and the anterior ascending
    // aorta stay visible from the front.
    trunk_knots := Vector3.[pv, pv + .{ 4, 14, -2}, pv + .{ 10, 25, -9}];
    make_path(trunk_knots, float.[9.3, 9.2, 9], *pulmonary_points, *pulmonary_radii);

    // The pulmonary arteries start inside the top of the trunk (hidden).
    split := trunk_knots[2] - normalize(trunk_knots[2] - trunk_knots[1]) * 4;
    lpa_knots := Vector3.[split + .{-1, 1, 1}, split + .{ 12, 5, -6}, split + .{ 24, 4, -15}];
    make_path(lpa_knots, float.[8, 7.5, 7], *lpa_points, *lpa_radii);
    rpa_knots := Vector3.[split + .{0, 0, 0}, split + .{-6, 6, -13}, split + .{-20, 8, -22}];
    make_path(rpa_knots, float.[8, 7.5, 7], *rpa_points, *rpa_radii);

    // Venae cavae: the SVC comes down into the top of the right atrium (right of
    // the ascending aorta), the IVC up into its posterior-inferior part.
    svc_start := heart_to_model(.{-37, 44, -10});
    svc_end   := Vector3.{svc_start.x + 2, root.y + 58, svc_start.z - 2};
    straight_path_to(*svc_points, *svc_radii, svc_start, svc_end, 9);
    ivc_start := heart_to_model(.{-44, 22, -12});
    ivc_dir   := normalize(Vector3.{-0.1, -1, -0.2});
    straight_path_to(*ivc_points, *ivc_radii, ivc_start, exit_point(ivc_start, ivc_dir) + ivc_dir * 16, 10.5);

    // Pulmonary veins: superior / inferior, left / right, into the back of the left atrium.
    Vein :: struct { local: Vector3; dir_local: Vector3; }
    veins :: Vein.[
        .{.{ 20, 51, -25}, .{ 0.75,  0.25, -0.62}},   // left superior
        .{.{ 21, 41, -27}, .{ 0.75, -0.05, -0.66}},   // left inferior
        .{.{-10, 47, -28}, .{-0.70,  0.20, -0.68}},   // right superior
        .{.{-10, 34, -29}, .{-0.70, -0.20, -0.68}},   // right inferior
    ];
    for v, i: veins {
        start := heart_to_model(v.local);
        dir   := heart_to_model(normalize(v.dir_local));
        path  := *pulmonary_veins[i];
        straight_path_to(*path.points, *path.radii, start, exit_point(start, dir) + dir * 12, 5.5);
    }
}

// First point along start + dir * s (s >= 0) that is outside the myocardium.
exit_point :: (start: Vector3, dir: Vector3) -> Vector3 {
    s := 0.0;
    while s < 120 && myocardium_surface_distance(start + dir * s) < 0  s += 0.5;
    return start + dir * s;
}

nearest_on_path :: (points: [] Vector3, radii: [] float, p: Vector3) -> Vector3, int, float {
    best := FLOAT32_MAX;
    index := 0;
    for points  if length_squared(it - p) < best { best = length_squared(it - p); index = it_index; }
    return points[index], index, radii[index];
}

straight_path :: (path: *Path, start: Vector3, dir: Vector3, len: float, radius: float) {
    straight_path_to(*path.points, *path.radii, start, start + dir * len, radius);
}

straight_path_to :: (points: *[..] Vector3, radii: *[..] float, a: Vector3, b: Vector3, radius: float) {
    array_reset(points);
    array_reset(radii);
    n := max(2, cast(int) (length(b - a) / 3) + 1);
    for i: 0..n {
        array_add(points, lerp(a, b, cast(float) i / n));
        array_add(radii, radius);
    }
}

make_path :: (knots: [] Vector3, knot_radii: [] float, points: *[..] Vector3, radii: *[..] float) {
    PER_SPAN :: 12;
    catmull_rom_sample(knots, PER_SPAN, points);
    for points.* {
        f := cast(float) it_index / PER_SPAN;
        i := min(cast(int) f, knot_radii.count - 2);
        array_add(radii, lerp(knot_radii[i], knot_radii[i + 1], clamp(f - i, 0, 1)));
    }
}

radius_at :: (radii: [] float, cum: [] float, s: float) -> float {
    if s <= 0 return radii[0];
    for 1..cum.count - 1 {
        if cum[it] >= s {
            span := cum[it] - cum[it - 1];
            u := ifx span > 0 then (s - cum[it - 1]) / span else 0.0;
            return lerp(radii[it - 1], radii[it], u);
        }
    }
    return radii[radii.count - 1];
}

// Axis point, tangent and radius at arc length s; straight extension below 0.
path_frame :: (points: [] Vector3, radii: [] float, cum: [] float, s: float) -> Vector3, Vector3, float {
    total := cum[cum.count - 1];
    if s < 0 {
        t0 := normalize(points[1] - points[0]);
        return points[0] + t0 * s, t0, radii[0] * root_taper(-s);
    }
    sc := min(s, total);
    p := polyline_at(points, cum, sc);
    ahead  := polyline_at(points, cum, min(sc + 1, total));
    behind := polyline_at(points, cum, max(sc - 1, 0));
    return p, normalize(ahead - behind), radius_at(radii, cum, sc);
}

root_flare :: (above: float, amount: float) -> float {
    if above <= 0 return amount;
    u := above / ROOT_FLARE_LENGTH;
    if u >= 1 return 0;
    return amount * (1 - u * u * (3 - 2 * u));
}

// A stub: buried start (no cap), open end with a lumen.
sweep_stub :: (out: *Mesh_Data, points: [] Vector3, radii: [] float, sides: int) {
    rings := NewArray(points.count, Tube_Ring,, temp);
    for points  rings[it_index] = .{it, radii[it_index], GREAT_VESSEL_COLOR};
    t0 := normalize(points[1] - points[0]);
    end_n := tube_sweep(out, rings, sides, perpendicular_to(t0), cap_start = false, cap_end = false);
    last := points.count - 1;
    add_open_end(out, points[last], normalize(points[last] - points[last - 1]), end_n, radii[last], sides);
}

// A vessel rising out of the heart: the sweep starts ROOT_EXTENSION below the
// first point, then every column of vertices (one azimuth) is cut where its
// wall, flare included, comes out of the myocardium (the highest such crossing,
// AORTIC_ROOT_DEPTH under the surface) and its rings are redistributed between
// the cut and clip_top. The flare fades in from the cut. The root end is
// left open: it lies under the epicardium. The far end is capped, or open with a
// lumen (open_end).
sweep_rooted :: (out: *Mesh_Data, points: [] Vector3, radii: [] float, sides: int, flare: float, clip_top: float, open_end: bool) {
    color := GREAT_VESSEL_COLOR;
    t0 := normalize(points[1] - points[0]);
    step := max(length(points[1] - points[0]), 0.5);
    n_ext := cast(int) ceil(ROOT_EXTENSION / step);
    count := n_ext + points.count;
    rings := NewArray(count, Tube_Ring,, temp);
    for j: 0..n_ext - 1 {
        below := step * (n_ext - j);
        rings[j] = .{points[0] - t0 * below, radii[0] * root_taper(below), color};
    }
    for points  rings[n_ext + it_index] = .{it, radii[it_index], color};

    cum := NewArray(count, float,, temp);
    for 1..count - 1  cum[it] = cum[it - 1] + length(rings[it].center - rings[it - 1].center);

    base := out.vertices.count;
    first_index := out.indices.count;
    end_n := tube_sweep(out, rings, sides, perpendicular_to(t0), cap_start = false, cap_end = !open_end);
    if open_end {
        last := count - 1;
        add_open_end(out, rings[last].center, normalize(rings[last].center - rings[last - 1].center), end_n, rings[last].radius, sides);
    }

    s_valve := cum[n_ext];
    top := count - 1;
    for cum  if it - s_valve >= clip_top { top = it_index; break; }
    if top < 2 return;

    // Column samples at a fractional ring index.
    vertex :: (out: *Mesh_Data, base: int, sides: int, i: int, k: int) -> *Vertex {
        return *out.vertices[base + i * sides + k];
    }
    column_at :: (out: *Mesh_Data, rings: [] Tube_Ring, base: int, sides: int, k: int, g: float) -> pos: Vector3, dir: Vector3 {
        i := clamp(cast(int) floor(g), 0, rings.count - 2);
        u := clamp(g - i, 0, 1);
        a := vertex(out, base, sides, i, k).position;
        b := vertex(out, base, sides, i + 1, k).position;
        da := normalize(a - rings[i].center);
        db := normalize(b - rings[i + 1].center);
        return lerp(a, b, u), normalize(lerp(da, db, u));
    }
    cum_at :: (cum: [] float, g: float) -> float {
        i := clamp(cast(int) floor(g), 0, cum.count - 2);
        return lerp(cum[i], cum[i + 1], clamp(g - i, 0, 1));
    }
    depth :: (out: *Mesh_Data, rings: [] Tube_Ring, base: int, sides: int, k: int, g: float, flare: float) -> float {
        p, d := column_at(out, rings, base, sides, k, g);
        return myocardium_surface_distance(p + d * flare) + AORTIC_ROOT_DEPTH;
    }

    cut := NewArray(sides, float,, temp);
    for k: 0..sides - 1 {
        f := cast(float) n_ext;   // never dips in: ends at the valve point
        i := top - 1;
        while i >= 0 {
            if depth(out, rings, base, sides, k, cast(float) i, flare) < 0 {
                lo := cast(float) i;
                hi := cast(float) (i + 1);
                for 1..12 {
                    mid := (lo + hi) * 0.5;
                    if depth(out, rings, base, sides, k, mid, flare) < 0  lo = mid; else hi = mid;
                }
                f = (lo + hi) * 0.5;
                break;
            }
            i -= 1;
        }
        cut[k] = f;
    }

    moved := NewArray((top + 1) * sides, Vector3,, temp);
    for k: 0..sides - 1 {
        s_cut := cum_at(cum, cut[k]);
        for i: 0..top {
            g := cut[k] + (top - cut[k]) * cast(float) i / cast(float) top;
            p, d := column_at(out, rings, base, sides, k, g);
            moved[i * sides + k] = p + d * root_flare(cum_at(cum, g) - s_cut, flare);
        }
    }
    for i: 0..top - 1  for k: 0..sides - 1  vertex(out, base, sides, i, k).position = moved[i * sides + k];

    // Normals of the reshaped part from the surface itself.
    for i: 0..top - 1  for k: 0..sides - 1 {
        along  := moved[min(i + 1, top) * sides + k] - moved[max(i - 1, 0) * sides + k];
        around := moved[i * sides + (k + 1) % sides] - moved[i * sides + (k + sides - 1) % sides];
        v := vertex(out, base, sides, i, k);
        n := normalize(cross(along, around), fallback = v.normal);
        if dot(n, v.normal) < 0  n = -n;
        v.normal = n;
    }

    // Columns cut close to clip_top squeeze their rings together; drop the
    // resulting zero-area triangles.
    w := first_index;
    j := first_index;
    while j < out.indices.count {
        a := out.vertices[out.indices[j]].position;
        b := out.vertices[out.indices[j + 1]].position;
        c := out.vertices[out.indices[j + 2]].position;
        if length_squared(cross(b - a, c - a)) > 0.0001 {
            out.indices[w] = out.indices[j]; out.indices[w + 1] = out.indices[j + 1]; out.indices[w + 2] = out.indices[j + 2];
            w += 3;
        }
        j += 3;
    }
    out.indices.count = w;
}

// Below the valve point the root narrows (into the outflow tract), so the
// extension always dips into the myocardium and the clip line is found.
root_taper :: (below: float) -> float { u := clamp(below / ROOT_EXTENSION, 0, 1); return 1 - 0.8 * u * u; }
