// Great vessels: ascending aorta with an arch stub, and the pulmonary trunk with
// short left/right pulmonary artery stubs. Opaque tubes. The aorta centreline is
// also used for the coronary ostia and for picking.
//
// The aortic and pulmonary roots sit inside the myocardium blob. So the root does
// not show through the translucent shell as a buried cylinder, each root sweep is
// clipped just under the epicardium (per azimuth), and the wall flares out a
// little where it leaves the heart (the sinuses of Valsalva).

AORTA_COLOR     :: Vector4.{0.66, 0.32, 0.30, 1};
PULMONARY_COLOR :: Vector4.{0.45, 0.42, 0.72, 1};

build_great_vessels_mesh :: (out: *Mesh_Data) {
    mesh_reset(out);
    ensure_vessel_paths();
    sweep_rooted(out, aorta_points, aorta_radii, AORTA_COLOR, 40, AORTIC_SINUS_FLARE, ROOT_CLIP_TOP);
    sweep_rooted(out, pulmonary_points, pulmonary_radii, PULMONARY_COLOR, 36, PULMONARY_ROOT_FLARE, PULMONARY_CLIP_TOP);
    sweep_path(out, lpa_points, lpa_radii, PULMONARY_COLOR, 28);
    sweep_path(out, rpa_points, rpa_radii, PULMONARY_COLOR, 28);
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

aorta_radius_at :: (s_mm: float) -> float {
    ensure_vessel_paths();
    return radius_at(aorta_radii, aorta_cum, s_mm);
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

#scope_file

AORTIC_SINUS_FLARE   :: 2.2;   // mm of extra radius right at the junction
PULMONARY_ROOT_FLARE :: 1.2;
ROOT_FLARE_LENGTH    :: 9.0;   // mm over which the flare fades out
ROOT_EXTENSION       :: 20.0;  // the root sweep starts this far below the valve point
ROOT_CLIP_TOP        :: 50.0;  // no clipping above this arc length (aorta)
PULMONARY_CLIP_TOP   :: 14.0;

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
paths_built := false;

// Heart-local anchor points (see heart_shape.jai), converted to model space.
AORTIC_VALVE_LOCAL    :: Vector3.{-3, 32, -3};
PULMONARY_VALVE_LOCAL :: Vector3.{ 2, 41, 12};

ensure_vessel_paths :: () {
    if paths_built return;
    paths_built = true;

    root := heart_to_model(AORTIC_VALVE_LOCAL);
    aorta_knots := Vector3.[
        root,
        root + .{ -2, 16,  4},
        root + .{ -3, 34,  6},
        root + .{  2, 48,  0},
        root + .{ 12, 54, -12},
        root + .{ 20, 50, -26},
        root + .{ 24, 38, -34},
    ];
    aorta_r := float.[15.5, 15, 14, 13.5, 13, 12.5, 12];
    make_path(aorta_knots, aorta_r, *aorta_points, *aorta_radii);
    polyline_cumulative_lengths(aorta_points, *aorta_cum);
    aorta_length = aorta_cum[aorta_cum.count - 1];

    pv := heart_to_model(PULMONARY_VALVE_LOCAL);
    // Kept slim and leaning back so the proximal LAD and the anterior ascending
    // aorta stay visible from the front.
    trunk_knots := Vector3.[pv, pv + .{ 2, 11, -3}, pv + .{ 6, 20, -7}];
    make_path(trunk_knots, float.[11, 10.5, 10], *pulmonary_points, *pulmonary_radii);

    split := trunk_knots[2];
    lpa_knots := Vector3.[split + .{-2, 0, 2}, split + .{ 12, 4, -6}, split + .{ 22, 2, -14}];
    make_path(lpa_knots, float.[8, 7.5, 7], *lpa_points, *lpa_radii);
    rpa_knots := Vector3.[split + .{0, -2, 0}, split + .{-8, -4, -14}, split + .{-20, -6, -22}];
    make_path(rpa_knots, float.[8, 7.5, 7], *rpa_points, *rpa_radii);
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

sweep_path :: (out: *Mesh_Data, points: [] Vector3, radii: [] float, color: Vector4, sides: int) {
    rings := NewArray(points.count, Tube_Ring,, temp);
    for points  rings[it_index] = .{it, radii[it_index], color};
    tube_sweep(out, rings, sides, cap_start = true, cap_end = true);
}

// A vessel rising out of the heart: the sweep starts ROOT_EXTENSION below the
// first point, then every column of vertices (one azimuth) is cut where its
// wall, flare included, comes out of the myocardium (the highest such crossing,
// AORTIC_ROOT_DEPTH under the surface) and its rings are redistributed between
// the cut and clip_top. The flare fades in from the cut. The root end is
// left open: it lies under the epicardium (a cap fan over such a slanted loop
// would show through the shell).
sweep_rooted :: (out: *Mesh_Data, points: [] Vector3, radii: [] float, color: Vector4, sides: int, flare: float, clip_top: float) {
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
    tube_sweep(out, rings, sides, cap_start = false, cap_end = true);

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
