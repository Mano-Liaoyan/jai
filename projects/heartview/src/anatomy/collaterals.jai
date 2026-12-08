// Collaterals (§3.2): a thin cyan tube from the donor point to the recipient point,
// a smooth arc that hugs the epicardium (a little higher in the middle) and
// never cuts through it. Collaterals are documented findings; they don't change
// perfusion.

COLLATERAL_RADIUS :: 0.8;
COLLATERAL_COLOR  :: Vector4.{0.098, 0.765, 0.827, 1};   // #19c3d3 (§6)
COLLATERAL_LIFT   :: 1.6;   // extra mm above the epicardium at the middle of the arc

// Samples the collateral from the donor (index 0, on the donor centreline) to the
// recipient (last, on the recipient centreline) in c.dominance. samples < 2 is
// treated as 2. Leaves `out` empty if either end isn't a segment of c.dominance.
collateral_curve :: (c: *Case, col: Collateral, samples: int, out: *[..] Vector3) {
    array_reset_keeping_memory(out);
    if !segment_exists(col.from_segment, c.dominance) || !segment_exists(col.to_segment, c.dominance) return;
    control := collateral_control_points(col.from_segment, col.from_t, col.to_segment, col.to_t, c.dominance);

    dense: [..] Vector3;
    dense.allocator = temp;
    catmull_rom_sample(control, 6, *dense);
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(dense, *cum);
    total := cum[cum.count - 1];
    n := max(samples, 2);
    for i: 0..n - 1 {
        p := polyline_at(dense, cum, total * cast(float) i / cast(float) (n - 1));
        // Safety net: nothing between the ends dips under radius + margin.
        if i > 0 && i < n - 1 && myocardium_surface_distance(p) < COLLATERAL_RADIUS + 0.15 {
            p = myocardium_project(p, COLLATERAL_RADIUS + 0.2);
        }
        array_add(out, p);
    }
}

// Every collateral of the case whose ends exist in c.dominance, as cyan tubes.
// only_id != 0: just that collateral (e.g. for a selection highlight).
build_collateral_mesh :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0) {
    mesh_reset(out);
    curve: [..] Vector3;
    curve.allocator = temp;
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    for col: c.collaterals {
        if only_id && col.id != only_id continue;
        collateral_curve(c, col, 72, *curve);
        if curve.count < 2 continue;
        array_reset_keeping_memory(*rings);
        for curve  array_add(*rings, .{it, COLLATERAL_RADIUS, COLLATERAL_COLOR});
        tube_sweep(out, rings, 20, cap_start = true, cap_end = true);
    }
}

#scope_file

COLLATERAL_CONTROL_COUNT :: 24;   // control points along the arc (intervals)

Collateral_Cache_Entry :: struct {
    valid: bool;
    dominance: Dominance;
    from, to: Segment;
    from_t, to_t: float;
    points: [COLLATERAL_CONTROL_COUNT + 1] Vector3;
}
collateral_cache: [16] Collateral_Cache_Entry;
collateral_cache_next := 0;

COLLATERAL_CENTER :: Vector3.{0, -4, 0};   // roughly the heart centre (model space)

// The arc: directions from the heart centre interpolated along the great
// circle from the donor to the recipient, each put on the epicardium at the
// collateral's offset, then smoothed and re-draped. Cached per (ends, dominance).
collateral_control_points :: (from: Segment, from_t: float, to: Segment, to_t: float, d: Dominance) -> [] Vector3 {
    for * collateral_cache {
        if it.valid && it.dominance == d && it.from == from && it.to == to && it.from_t == from_t && it.to_t == to_t  return it.points;
    }
    slot := *collateral_cache[collateral_cache_next];
    collateral_cache_next = (collateral_cache_next + 1) % collateral_cache.count;
    slot.* = .{valid = true, dominance = d, from = from, to = to, from_t = from_t, to_t = to_t};

    K :: COLLATERAL_CONTROL_COUNT;
    p0 := segment_sample_for(from, from_t, d);
    p1 := segment_sample_for(to, to_t, d);
    pts: [] Vector3 = slot.points;
    e0 := myocardium_surface_distance(p0);
    e1 := myocardium_surface_distance(p1);

    // Offset above the epicardium at fraction u: the vessels' own offsets at
    // the ends, blending into the collateral's (plus the lift) away from them.
    offset_at :: (u: float, e0: float, e1: float) -> float {
        ends := lerp(e0, e1, u);
        mid  := COLLATERAL_RADIUS + 0.3 + COLLATERAL_LIFT * sin(PI * u);
        a := clamp(u / 0.18, 0, 1);
        b := clamp((1 - u) / 0.18, 0, 1);
        w := (a * a * (3 - 2 * a)) * (b * b * (3 - 2 * b));
        return lerp(ends, mid, w);
    }

    u0 := normalize(p0 - COLLATERAL_CENTER, fallback = .{0, 1, 0});
    u1 := normalize(p1 - COLLATERAL_CENTER, fallback = .{0, 1, 0});
    pts[0] = p0;
    pts[K] = p1;
    for i: 1..K - 1 {
        u := cast(float) i / K;
        dir := slerp_direction(u0, u1, u);
        q := myocardium_ray_hit(COLLATERAL_CENTER, dir);
        pts[i] = myocardium_project(q, offset_at(u, e0, e1));
    }
    // Iron out the ray-hit unevenness (grooves), re-drape, and even out the spacing.
    tmp: [K + 1] Vector3;
    for round: 1..3 {
        for 1..4 {
            for pts  tmp[it_index] = it;
            for i: 1..K - 1  pts[i] = tmp[i] * 0.5 + (tmp[i - 1] + tmp[i + 1]) * 0.25;
        }
        resample_uniform_fixed(pts);
        for i: 1..K - 1  pts[i] = myocardium_project(pts[i], offset_at(cast(float) i / K, e0, e1), iterations = 4);
    }
    return pts;
}

slerp_direction :: (a: Vector3, b: Vector3, t: float) -> Vector3 {
    d := clamp(dot(a, b), -1, 1);
    omega := acos(d);
    if omega < 0.001 return normalize(lerp(a, b, t), fallback = a);
    if omega > PI - 0.01 {
        // Antipodal: go round through any perpendicular.
        side := perpendicular_to(a);
        if t < 0.5 return slerp_direction(a, side, t * 2);
        return slerp_direction(side, b, t * 2 - 1);
    }
    s := sin(omega);
    return normalize(a * (sin((1 - t) * omega) / s) + b * (sin(t * omega) / s));
}

// Even arc-length spacing, ends fixed.
resample_uniform_fixed :: (points: [] Vector3) {
    copy := array_copy(points,, temp);
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(copy, *cum);
    total := cum[cum.count - 1];
    last := points.count - 1;
    for i: 1..last - 1  points[i] = polyline_at(copy, cum, total * cast(float) i / cast(float) last);
}
