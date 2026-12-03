// Coronary tree: SCCT segment topology (right-dominant), centrelines draped over
// the epicardium along the grooves, sampling, and the coronary tube mesh with
// stenosis dips and perfusion colours. See docs/design.md §3, §4, §6.

Centerline :: struct {
    segment:   Segment;
    built:     bool;              // false for L_PDA / L_PLB in v1
    parent:    Segment;           // NONE for roots
    parent_t:  float;
    points:    [..] Vector3;      // >= 16 samples, roughly uniform arc length
    radii:     [..] float;        // same count, healthy lumen radius
    length_mm: float;
}

// Static topology (§3), in build order: parents always come before children.
Segment_Topology :: struct { segment: Segment; parent: Segment; parent_t: float; built: bool; }
SEGMENT_TOPOLOGY :: Segment_Topology.[
    .{.P_RCA, .NONE,  0,   true},
    .{.M_RCA, .P_RCA, 1,   true},
    .{.D_RCA, .M_RCA, 1,   true},
    .{.R_PDA, .D_RCA, 1,   true},
    .{.R_PLB, .D_RCA, 1,   true},
    .{.LM,    .NONE,  0,   true},
    .{.P_LAD, .LM,    1,   true},
    .{.M_LAD, .P_LAD, 1,   true},
    .{.D_LAD, .M_LAD, 1,   true},
    .{.D1,    .P_LAD, 1,   true},
    .{.D2,    .M_LAD, 1,   true},
    .{.RAMUS, .LM,    1,   true},
    .{.P_LCX, .LM,    1,   true},
    .{.OM1,   .P_LCX, 1,   true},
    .{.M_LCX, .P_LCX, 1,   true},
    .{.OM2,   .M_LCX, 0.6, true},
    .{.L_PDA, .NONE,  0,   false},
    .{.L_PLB, .NONE,  0,   false},
];

// Works without anatomy_init (perfusion uses it).
segment_parent :: (s: Segment) -> parent: Segment, parent_t: float {
    for SEGMENT_TOPOLOGY  if it.segment == s  return it.parent, it.parent_t;
    return .NONE, 0;
}

segment_is_built :: (s: Segment) -> bool {
    for SEGMENT_TOPOLOGY  if it.segment == s  return it.built;
    return false;
}

// The child that continues the same vessel tube past t = 1 (NONE at a vessel end).
segment_continuation :: (s: Segment) -> Segment {
    if s == {
        case .P_RCA; return .M_RCA;
        case .M_RCA; return .D_RCA;
        case .LM;    return .P_LAD;
        case .P_LAD; return .M_LAD;
        case .M_LAD; return .D_LAD;
        case .P_LCX; return .M_LCX;
    }
    return .NONE;
}

// The segment this one continues (NONE if it starts at an ostium or a branch point).
segment_continued_from :: (s: Segment) -> Segment {
    parent := segment_parent(s);
    if parent != .NONE && segment_continuation(parent) == s return parent;
    return .NONE;
}

// Builds the static tree once. Safe to call repeatedly.
anatomy_init :: () {
    if anatomy_ready return;
    anatomy_ready = true;

    for SEGMENT_TOPOLOGY {
        c := *centerlines[cast(int) it.segment];
        c.segment  = it.segment;
        c.built    = it.built;
        c.parent   = it.parent;
        c.parent_t = it.parent_t;
    }
    build_all_vessels();
    for 1..SEGMENT_COUNT - 1 {
        c := *centerlines[it];
        if !c.built continue;
        polyline_cumulative_lengths(c.points, *arc_lengths[it]);
        c.length_mm = arc_lengths[it][arc_lengths[it].count - 1];
    }
}

centerline :: (s: Segment) -> *Centerline {
    anatomy_init();
    index := cast(int) s;
    if index <= 0 || index >= SEGMENT_COUNT return null;
    return *centerlines[index];
}

// Arc-length sampling. t is clamped to 0..1. Unbuilt segments return zeros.
segment_sample :: (s: Segment, t: float) -> position: Vector3, tangent: Vector3, radius: float {
    c := centerline(s);
    if !c || !c.built || c.points.count < 2 return .{}, .{0, 1, 0}, 0;
    cum := arc_lengths[cast(int) s];
    target := clamp(t, 0, 1) * c.length_mm;
    n := c.points.count;
    if target >= c.length_mm {
        return c.points[n - 1], normalize(c.points[n - 1] - c.points[n - 2]), c.radii[n - 1];
    }
    lo := 0;
    hi := n - 1;
    while hi - lo > 1 {
        mid := (lo + hi) / 2;
        if cum[mid] <= target lo = mid; else hi = mid;
    }
    span := cum[hi] - cum[lo];
    u := ifx span > 0 then (target - cum[lo]) / span else 0.0;
    p := lerp(c.points[lo], c.points[hi], u);
    r := lerp(c.radii[lo], c.radii[hi], u);
    tangent := normalize(c.points[hi] - c.points[lo], fallback = .{0, 1, 0});
    return p, tangent, r;
}

// ---- Coronary mesh ----

CORONARY_NORMAL_COLOR     :: Vector4.{0.90, 0.15, 0.12, 1};
CORONARY_AT_RISK_COLOR    :: Vector4.{0.55, 0.35, 0.85, 1};
CORONARY_REPERFUSED_COLOR :: Vector4.{0.15, 0.75, 0.65, 1};
STENOSIS_MIN_RADIUS       :: 0.15;

severity_band_color :: (b: Severity_Band) -> Vector4 {
    if b == {
        case .MINIMAL;  return srgb_hex(0xf2d16b);
        case .MODERATE; return srgb_hex(0xf29a3a);
        case .SEVERE;   return srgb_hex(0xe3502b);
    }
    return .{1, 1, 1, 1};   // OCCLUDED #ffffff
}

perfusion_color :: (state: Perfusion_State) -> Vector4 {
    if state == .AT_RISK    return CORONARY_AT_RISK_COLOR;
    if state == .REPERFUSED return CORONARY_REPERFUSED_COLOR;
    return CORONARY_NORMAL_COLOR;
}

// Healthy radius times the stenosis dip at segment s, parameter t.
stenosed_radius :: (c: *Case, s: Segment, t: float) -> float {
    _, _, r := segment_sample(s, t);
    return apply_stenoses(c, s, t, r);
}

// All built segments as tubes, with stenosis dips and §6 vertex colours.
// perf is indexed by cast(int) Segment; missing entries count as NORMAL.
build_coronary_mesh :: (c: *Case, perf: [] Perfusion_State, out: *Mesh_Data) {
    anatomy_init();
    mesh_reset(out);
    array_reserve(*out.vertices, 12000);
    array_reserve(*out.indices, 70000);

    end_normals: [SEGMENT_COUNT] Vector3;
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    ts: [..] float;
    ts.allocator = temp;

    for topo: SEGMENT_TOPOLOGY {
        if !topo.built continue;
        s  := topo.segment;
        cl := *centerlines[cast(int) s];

        ring_parameters(c, s, cl.length_mm, *ts);
        state := ifx cast(int) s < perf.count then perf[cast(int) s] else .NORMAL;
        base_color := perfusion_color(state);

        array_reset_keeping_memory(*rings);
        for t: ts {
            p, _, r := segment_sample(s, t);
            ring: Tube_Ring;
            ring.center = p;
            ring.radius = apply_stenoses(c, s, t, r);
            ring.color  = stenosis_tint(c, s, t, base_color);
            array_add(*rings, ring);
        }

        from := segment_continued_from(s);
        start_normal := ifx from != .NONE then end_normals[cast(int) from] else Vector3.{};
        sides := ifx cl.radii[0] >= 1.5 then 14 else 12;
        is_end := segment_continuation(s) == .NONE;
        end_normals[cast(int) s] = tube_sweep(out, rings, sides, start_normal, cap_start = false, cap_end = is_end);
    }
}

#scope_file

anatomy_ready := false;
centerlines: [SEGMENT_COUNT] Centerline;
arc_lengths: [SEGMENT_COUNT][..] float;

srgb_hex :: (hex: u32) -> Vector4 {
    to_linear :: (c: u32) -> float {
        f := cast(float) c / 255.0;
        if f <= 0.04045 return f / 12.92;
        return pow((f + 0.055) / 1.055, 2.4);
    }
    return .{to_linear((hex >> 16) & 0xff), to_linear((hex >> 8) & 0xff), to_linear(hex & 0xff), 1};
}

// ---- Stenosis helpers: distances follow the vessel across continuation seams ----

// Signed path distance in mm from (s, t) to stenosis st, or false if the
// stenosis is not on s or on a segment s directly continues from / into.
path_distance :: (s: Segment, t: float, st: *Stenosis) -> float, bool {
    len := centerlines[cast(int) s].length_mm;
    if st.segment == s return (t - st.t) * len, true;
    prev := segment_continued_from(s);
    if prev != .NONE && st.segment == prev {
        plen := centerlines[cast(int) prev].length_mm;
        return t * len + (1 - st.t) * plen, true;
    }
    next := segment_continuation(s);
    if next != .NONE && st.segment == next {
        nlen := centerlines[cast(int) next].length_mm;
        return -((1 - t) * len + st.t * nlen), true;
    }
    return 0, false;
}

apply_stenoses :: (c: *Case, s: Segment, t: float, healthy: float) -> float {
    r := healthy;
    for * st: c.stenoses {
        d, ok := path_distance(s, t, st);
        if !ok continue;
        half := max(st.length_mm, 0.5) * 0.5;
        if abs(d) >= half continue;
        w := 0.5 * (1 + cos(PI * d / half));
        target := max(healthy * (1 - clamp(st.severity_pct, 0, 100) / 100), STENOSIS_MIN_RADIUS);
        r = min(r, healthy - (healthy - target) * w);
    }
    return r;
}

stenosis_tint :: (c: *Case, s: Segment, t: float, base: Vector4) -> Vector4 {
    best_w := 0.0;
    best: Vector4;
    for * st: c.stenoses {
        d, ok := path_distance(s, t, st);
        if !ok continue;
        reach := max(st.length_mm, 0.5);
        if abs(d) >= reach continue;
        u := 1 - abs(d) / reach;
        w := u * u * (3 - 2 * u);
        if w > best_w {
            best_w = w;
            best   = severity_band_color(severity_band(st.severity_pct));
        }
    }
    if best_w <= 0 return base;
    return lerp(base, best, best_w);
}

// Ring parameters: uniform (~0.8 mm) plus dense rings inside stenosis dips.
ring_parameters :: (c: *Case, s: Segment, len: float, out: *[..] float) {
    array_reset_keeping_memory(out);
    n := max(16, cast(int) (len / 0.8) + 1);
    for 0..n  array_add(out, cast(float) it / cast(float) n);

    added := false;
    for * st: c.stenoses {
        // Only the part of the dip that lies on this segment.
        d0, ok := path_distance(s, 0, st);
        if !ok continue;
        reach := max(st.length_mm, 0.5);
        // d(t) = d0 + t * len; dense where |d| < reach.
        t_lo := clamp((-reach - d0) / len, 0, 1);
        t_hi := clamp(( reach - d0) / len, 0, 1);
        if t_hi <= t_lo continue;
        step := min(reach / 16, 0.4) / len;
        t := t_lo;
        while t < t_hi {
            array_add(out, t);
            t += step;
        }
        added = true;
    }
    if added {
        quick_sort(out.*, (a: float, b: float) -> s64 { return ifx a < b then -1 else ifx a > b then 1 else 0; });
        // Drop near-duplicates.
        w := 1;
        for i: 1..out.count - 1 {
            if out.*[i] - out.*[w - 1] > 0.02 / max(len, 1) {
                out.*[w] = out.*[i];
                w += 1;
            }
        }
        out.count = w;
        if out.*[w - 1] < 1  array_add(out, 1);
    }
}

#import "Sort";

// ---- Centreline construction ----

SURFACE_GAP :: 0.3;   // mm between the epicardium and the vessel wall

Start_Kind :: enum u8 { RIGHT_OSTIUM; LEFT_OSTIUM; BRANCH; }

Piece :: struct {
    segment:      Segment;
    end_fraction: float;   // of the whole vessel length
    r0, r1:       float;
}

build_all_vessels :: () {
    // Right coronary artery: from the right sinus down into the right AV groove,
    // around the acute margin to the crux.
    build_vessel(.RIGHT_OSTIUM, .NONE, .AV,
        .[.{36, -28}, .{30, -50}, .{20, -72}, .{10, -95}, .{7, -110}, .{8, -120}],
        .[.{.P_RCA, 0.31, 1.9, 1.6}, .{.M_RCA, 0.66, 1.6, 1.3}, .{.D_RCA, 1.0, 1.3, 1.1}]);
    // R-PDA: turns down the posterior interventricular groove toward the apex.
    build_vessel(.BRANCH, .D_RCA, .IV,
        .[.{2, -130}, .{-16, -133}, .{-32, -132}, .{-48, -128}],
        .[.{.R_PDA, 1.0, 1.0, 0.75}]);
    // R-PLB: on along the AV groove, then down the posterior LV wall.
    build_vessel(.BRANCH, .D_RCA, .NONE,
        .[.{13, -134}, .{13, -150}, .{8, -172}, .{-4, -188}, .{-18, -198}],
        .[.{.R_PLB, 1.0, 1.0, 0.75}]);

    // Left main: from the left sinus, between the pulmonary trunk and the left
    // atrial appendage, down to the bifurcation.
    build_vessel(.LEFT_OSTIUM, .NONE, .NONE,
        .[.{45, 69}, .{42.5, 68}],
        .[.{.LM, 1.0, 2.2, 2.0}]);
    // LAD: curves forward into the anterior interventricular groove, down to the apex.
    build_vessel(.BRANCH, .LM, .IV,
        .[.{33, 54}, .{24, 42}, .{14, 33}, .{-6, 28}, .{-26, 24}, .{-44, 20}, .{-58, 16}, .{-66, 10}],
        .[.{.P_LAD, 0.27, 1.9, 1.6}, .{.M_LAD, 0.58, 1.6, 1.3}, .{.D_LAD, 1.0, 1.3, 0.8}], takeoff_deg = 0);
    // Left circumflex: curves back into the left AV groove.
    build_vessel(.BRANCH, .LM, .AV,
        .[.{34, 86}, .{30, 100}, .{26, 112}, .{24, 130}, .{24, 150}],
        .[.{.P_LCX, 0.36, 1.8, 1.5}, .{.M_LCX, 1.0, 1.5, 0.9}], takeoff_deg = 8);
    // Ramus intermedius: straight on, between the LAD and LCx.
    build_vessel(.BRANCH, .LM, .NONE,
        .[.{30, 68}, .{12, 66}, .{-6, 68}, .{-22, 70}],
        .[.{.RAMUS, 1.0, 1.0, 0.75}], takeoff_deg = 8);
    // Diagonals fan over the anterolateral LV.
    build_vessel(.BRANCH, .P_LAD, .NONE,
        .[.{4, 50}, .{-10, 64}, .{-24, 74}, .{-34, 80}],
        .[.{.D1, 1.0, 1.1, 0.8}]);
    build_vessel(.BRANCH, .M_LAD, .NONE,
        .[.{-28, 42}, .{-40, 54}, .{-50, 62}],
        .[.{.D2, 1.0, 0.95, 0.7}]);
    // Obtuse marginals down the lateral LV wall.
    build_vessel(.BRANCH, .P_LCX, .NONE,
        .[.{14, 92}, .{-6, 96}, .{-26, 98}, .{-42, 96}],
        .[.{.OM1, 1.0, 1.1, 0.8}]);
    build_vessel(.BRANCH, .M_LCX, .NONE,
        .[.{8, 138}, .{-12, 140}, .{-30, 138}, .{-44, 132}],
        .[.{.OM2, 1.0, 0.95, 0.7}]);
}

// Builds one vessel (one smooth curve) and splits it into SCCT segments.
//
// The knots, in heart-local (y, theta), are snapped into the groove and draped
// over the epicardium. The vessel starts at an ostium on the aortic sinus, or
// for BRANCH at segment_sample(from, parent_t of the first piece), with a
// Hermite lead-in whose start tangent is the parent's tangent (branches) or the
// outward-and-down direction from the aortic wall (ostia). The whole curve is
// then smoothed and draped onto surface + radius a few times so it has no kinks.
build_vessel :: (start: Start_Kind, from: Segment, groove: Groove, knots: [] Vector2, pieces: [] Piece,
                  takeoff_deg := MAX_TAKEOFF_DEG, snap_last := true) {
    knots3: [..] Vector3;
    knots3.allocator = temp;

    start_point, start_tangent: Vector3;
    start_offset := 0.0;

    if start == .BRANCH {
        _, parent_t := segment_parent(pieces[0].segment);
        p, t, pr := segment_sample(from, parent_t);
        start_point   = p;
        start_tangent = t;
        start_offset  = pr + SURFACE_GAP;
        y, theta := heart_local_cylinder_coords(model_to_heart(p));
        array_add(*knots3, .{y, theta, 0});
    } else {
        start_point, start_tangent = coronary_ostium(start, pieces[0].r0);
    }
    for knots  array_add(*knots3, .{it.x, unwrap_near(it.y, ifx knots3.count then knots3[knots3.count - 1].y else it.y), 0});

    // Snap knots into the groove, then interpolate (y, theta) and snap again.
    first_snapped := 1;   // the branch point / the first knot below the ostium stay put
    last_snapped := ifx snap_last then knots3.count - 1 else knots3.count - 2;
    for first_snapped..last_snapped  knots3[it] = snap_param(groove, knots3[it], 10, 12);

    params: [..] Vector3;
    params.allocator = temp;
    catmull_rom_sample(knots3, 20, *params);
    if groove != .NONE {
        for * params  if it_index > 0  it.* = snap_param(groove, it.*, 3, 4);
        smooth_params(params, first_fixed = start == .BRANCH);
    }

    route: [..] Vector3;
    route.allocator = temp;
    NOMINAL_OFFSET :: 1.6;
    for params {
        q := heart_local_surface_hit(it.x, it.y);
        q  = heart_local_project(q, NOMINAL_OFFSET);
        array_add(*route, heart_to_model(q));
    }
    route_cum: [..] float;
    route_cum.allocator = temp;
    polyline_cumulative_lengths(route, *route_cum);
    route_len := route_cum[route_cum.count - 1];
    route_tangent :: (route: [] Vector3, cum: [] float, s: float) -> Vector3 {
        total := cum[cum.count - 1];
        a := polyline_at(route, cum, max(s - 1.5, 0));
        b := polyline_at(route, cum, min(s + 1.5, total));
        return normalize(b - a);
    }

    // Lead-in: Hermite from the start into the route at s_join. Branches join
    // later the more they turn away from the parent.
    s_join := 0.0;
    if start == .BRANCH {
        c := dot(start_tangent, route_tangent(route, route_cum, min(8.0, route_len)));
        s_join = clamp(5 + 10 * (1 - c), 5, 16);
    }
    s_join = min(s_join, route_len * 0.5);
    p1 := polyline_at(route, route_cum, s_join);
    t1 := route_tangent(route, route_cum, s_join);
    chord := length(p1 - start_point);
    if start == .BRANCH {
        // Peel off the parent: start along its tangent, turned toward the
        // branch by at most takeoff_deg.
        start_tangent = turn_toward(start_tangent, p1 - start_point, takeoff_deg);
    }
    m0 := start_tangent * chord;
    m1 := t1 * chord;

    dense: [..] Vector3;
    dense.allocator = temp;
    steps := max(8, cast(int) (chord / 0.5));
    for i: 0..steps - 1 {
        u := cast(float) i / steps;
        // Quintic Hermite with zero curvature at both ends (G2 with the parent).
        u3 := u * u * u; u4 := u3 * u; u5 := u4 * u;
        h0 := 1 - 10*u3 + 15*u4 - 6*u5;
        h1 := u - 6*u3 + 8*u4 - 3*u5;
        h4 := -4*u3 + 7*u4 - 3*u5;
        h5 := 10*u3 - 15*u4 + 6*u5;
        array_add(*dense, start_point * h0 + m0 * h1 + m1 * h4 + p1 * h5);
    }
    lead_len := polyline_length(dense) + length(p1 - dense[dense.count - 1]);
    array_add(*dense, p1);
    for route_cum  if it > s_join + 0.25  array_add(*dense, route[it_index]);

    // Uniform ~1 mm polyline, smoothed and draped a few times.
    curve: [..] Vector3;
    curve.allocator = temp;
    {
        cum: [..] float;
        cum.allocator = temp;
        polyline_cumulative_lengths(dense, *cum);
        total := cum[cum.count - 1];
        n := max(16, cast(int) total);
        for i: 0..n  array_add(*curve, polyline_at(dense, cum, total * cast(float) i / n));
    }
    SMOOTH_ITERATIONS :: 12;
    ramp := max(2, cast(int) lead_len);   // ~1 mm per point
    for round: 0..3 {
        if round > 0  smooth_polyline(curve, ramp, SMOOTH_ITERATIONS);
        drape_vessel(curve, start, start_offset, lead_len, pieces);
        resample_uniform(curve);
    }

    // Split into SCCT segments, ~1 mm samples, and drape once more.
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(curve, *cum);
    total := cum[cum.count - 1];

    s_begin := 0.0;
    prev_last := start_point;
    for piece: pieces {
        s_end := piece.end_fraction * total;
        seg_len := s_end - s_begin;
        n := max(16, cast(int) (seg_len / 1.0) + 1);   // intervals
        cl := *centerlines[cast(int) piece.segment];
        array_reset(*cl.points);
        array_reset(*cl.radii);
        for i: 0..n {
            u := cast(float) i / cast(float) n;
            array_add(*cl.points, polyline_at(curve, cum, s_begin + seg_len * u));
            array_add(*cl.radii, lerp(piece.r0, piece.r1, u));
        }
        cl.points[0] = prev_last;
        for i: 1..n {
            s := s_begin + seg_len * cast(float) i / cast(float) n;
            cl.points[i] = drape_point(cl.points[i], s, cl.radii[i], start, start_offset, lead_len);
        }
        resample_uniform(cl.points);
        prev_last = cl.points[cl.points.count - 1];
        polyline_cumulative_lengths(cl.points, *arc_lengths[cast(int) piece.segment]);
        cl.length_mm = arc_lengths[cast(int) piece.segment][cl.points.count - 1];
        s_begin = s_end;
    }
}

// Healthy radius at arc fraction u of the whole vessel.
vessel_radius :: (pieces: [] Piece, u: float) -> float {
    begin := 0.0;
    for pieces {
        if u <= it.end_fraction || it_index == pieces.count - 1 {
            span := it.end_fraction - begin;
            k := ifx span > 0 then clamp((u - begin) / span, 0, 1) else 0.0;
            return lerp(it.r0, it.r1, k);
        }
        begin = it.end_fraction;
    }
    return pieces[pieces.count - 1].r1;
}

// Puts a centreline point at surface + radius + gap. Branches start at the
// parent's offset (inside the parent tube) and blend to their own over
// BRANCH_BLEND mm. Along an ostial lead-in points are only pushed out, never
// pulled down, so the vessel can leave the aortic wall.
BRANCH_BLEND :: 6.0;
drape_point :: (p: Vector3, s: float, radius: float, start: Start_Kind, start_offset: float, lead_len: float) -> Vector3 {
    offset := radius + SURFACE_GAP;
    if start == .BRANCH && s < BRANCH_BLEND {
        k := s / BRANCH_BLEND;
        offset = lerp(start_offset, offset, k * k * (3 - 2 * k));
    }
    if start != .BRANCH && s < lead_len {
        if myocardium_surface_distance(p) < offset  return myocardium_project(p, offset);
        return p;
    }
    return myocardium_project(p, offset);
}

drape_vessel :: (curve: [] Vector3, start: Start_Kind, start_offset: float, lead_len: float, pieces: [] Piece) {
    total := polyline_length(curve);
    s := 0.0;
    prev := curve[0];
    for i: 1..curve.count - 1 {
        s += length(curve[i] - prev);
        prev = curve[i];
        curve[i] = drape_point(curve[i], s, vessel_radius(pieces, s / total), start, start_offset, lead_len);
    }
}

// Laplacian smoothing of everything past the first `ramp` points (the designed
// lead-in, which keeps its start tangent), fading in over a few points, so kinks
// along the snapped route are ironed out. The last point stays put.
smooth_polyline :: (points: [] Vector3, ramp: int, iterations: int) {
    if points.count < 3 return;
    tmp := NewArray(points.count, Vector3,, temp);
    for 1..iterations {
        for points  tmp[it_index] = it;
        for i: 1..points.count - 2 {
            k := clamp(cast(float) (i - ramp) / 6.0, 0, 1);
            w := 0.5 * k * k * (3 - 2 * k);
            points[i] = tmp[i] * (1 - w) + (tmp[i - 1] + tmp[i + 1]) * (w * 0.5);
        }
    }
}

// Unit vector `from` rotated toward `to` by at most max_deg.
MAX_TAKEOFF_DEG :: 30.0;
turn_toward :: (from: Vector3, to: Vector3, max_deg: float) -> Vector3 {
    a := normalize(from, fallback = .{0, 1, 0});
    b := normalize(to, fallback = a);
    angle := acos(clamp(dot(a, b), -1, 1));
    limit := max_deg * PI / 180;
    if angle <= limit return b;
    side := b - a * dot(a, b);
    if length_squared(side) < 0.000001 return a;
    side = normalize(side);
    return a * cos(limit) + side * sin(limit);
}

// Redistributes the points evenly by arc length along their own polyline,
// keeping both endpoints exactly.
resample_uniform :: (points: [] Vector3) {
    if points.count < 3 return;
    copy := array_copy(points,, temp);
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(copy, *cum);
    total := cum[cum.count - 1];
    last := points.count - 1;
    for i: 1..last - 1  points[i] = polyline_at(copy, cum, total * cast(float) i / cast(float) last);
}

// Picks the branch of theta closest to `near` (degrees).
unwrap_near :: (theta: float, near: float) -> float {
    t := theta;
    while t - near > 180  t -= 360;
    while near - t > 180  t += 360;
    return t;
}

// Moves (y, theta) so the surface point lies on the groove line. AV grooves
// are found by varying y, IV grooves by varying theta. Keeps the input when
// no crossing is found inside the window.
snap_param :: (groove: Groove, param: Vector3, y_window: float, theta_window: float) -> Vector3 {
    if groove == .NONE return param;
    eval :: (groove: Groove, y: float, theta: float) -> float {
        return groove_field(groove, heart_local_surface_hit(y, theta));
    }
    along_y := groove == .AV;
    center := ifx along_y then param.x else param.y;
    window := ifx along_y then y_window else theta_window;
    STEPS :: 8;
    best := center;
    best_dist := FLOAT32_MAX;
    prev_x := center - window;
    prev_f := ifx along_y then eval(groove, prev_x, param.y) else eval(groove, param.x, prev_x);
    for i: 1..STEPS {
        x := center - window + 2 * window * cast(float) i / STEPS;
        f := ifx along_y then eval(groove, x, param.y) else eval(groove, param.x, x);
        if (prev_f < 0) != (f < 0) {
            lo := prev_x; hi := x; flo := prev_f;
            for 1..10 {
                mid := (lo + hi) * 0.5;
                fm := ifx along_y then eval(groove, mid, param.y) else eval(groove, param.x, mid);
                if (fm < 0) == (flo < 0) { lo = mid; flo = fm; } else hi = mid;
            }
            root := (lo + hi) * 0.5;
            if abs(root - center) < best_dist { best_dist = abs(root - center); best = root; }
        }
        prev_x = x;
        prev_f = f;
    }
    if along_y return .{best, param.y, 0};
    return .{param.x, best, 0};
}

smooth_params :: (params: [] Vector3, first_fixed: bool) {
    if params.count < 5 return;
    tmp := NewArray(params.count, Vector3,, temp);
    for 1..6 {
        for params tmp[it_index] = it;
        for i: 1..params.count - 2 {
            a := tmp[max(i - 2, 0)]; b := tmp[i - 1]; c := tmp[i]; d := tmp[i + 1]; e := tmp[min(i + 2, params.count - 1)];
            params[i] = (a + b * 2 + c * 2 + d * 2 + e) * (1.0 / 8.0);
        }
        if first_fixed  params[0] = tmp[0];
    }
}


// Ostium in the aortic sinus, at the lowest height where the vessel, leaving
// the wall, rests on the epicardium (centre at radius + gap from the surface)
// right where the root comes out of the heart. Returns the point (buried in
// the aortic wall, so the tube's open start is hidden) and the start tangent:
// out of the wall along the epicardium, turned down toward the groove.
OSTIUM_BURY      :: 1.5;    // mm inside the (flared) aortic wall
OSTIUM_MAX_ABOVE :: 12.0;   // mm above the root junction, at most
coronary_ostium :: (kind: Start_Kind, radius: float) -> Vector3, Vector3 {
    dir_local := ifx kind == .RIGHT_OSTIUM then Vector3.{-0.45, 0, 0.9} else Vector3.{0.95, 0, -0.1};
    dir := heart_to_model(normalize(dir_local));
    junction := aortic_root_junction_s(dir);

    point, n, t: Vector3;
    above := 0.0;
    while true {
        axis, tangent, r := aorta_frame(junction + above);
        t = tangent;
        n = normalize(dir - t * dot(dir, t));
        point = axis + n * (r + aortic_sinus_flare(above) - OSTIUM_BURY);
        if myocardium_surface_distance(point) >= radius + SURFACE_GAP || above >= OSTIUM_MAX_ABOVE break;
        above += 0.25;
    }
    g := myocardium_surface_normal(point);
    along := n - t * 0.35;
    along -= g * dot(along, g);
    // Halfway between square out of the wall and along the epicardium.
    tangent := ifx length_squared(along) > 0.01 then normalize(n + normalize(along)) else normalize(n - t * 0.7);
    return point, tangent;
}
