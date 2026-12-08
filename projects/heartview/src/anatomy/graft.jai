// Bypass graft conduits: a cubic Bezier from the source to the anastomosis,
// with control points pushed out so the conduit stays off the myocardium (§3).
//
// In-situ LIMA/RIMA leave the mammary origin heading down along the chest wall
// and lie down onto the epicardium along the target vessel (a gentle S). The
// aorto-coronary grafts (SVG, RADIAL, free LIMA/RIMA) use the arc search below;
// their tube starts inside the aortic wall so the proximal anastomosis looks flush.

GRAFT_RADIUS        :: 2.0;
GRAFT_HANDLE_RADIUS :: 3.0;
// §6: every conduit is cyan #19c3d3 (display value); the anastomosis handle is lighter.
GRAFT_COLOR          :: Vector4.{0.098, 0.765, 0.827, 1};
GRAFT_HANDLE_COLOR   :: Vector4.{0.45, 0.88, 0.93, 1};

// In-situ LIMA/RIMA: fixed internal-mammary points on the inner chest wall, in
// front of the heart; SVG and free LIMA/RIMA: a
// point on the anterior-right ascending aorta, clear of the pulmonary trunk in
// the front view; RADIAL a little higher (used when Graft.has_source_point is false).
default_graft_source :: (kind: Graft_Kind, configuration := Graft_Configuration.IN_SITU) -> Vector3 {
    if kind == {
        case .LIMA; if configuration == .IN_SITU  return .{ 25, VENTRICULAR_BASE_Y + 40, 42};
        case .RIMA; if configuration == .IN_SITU  return .{-25, VENTRICULAR_BASE_Y + 40, 42};
        case .RADIAL;
            wall := aorta_wall_point(42, .{-0.55, 0, 1});
            return wall;
    }
    wall := aorta_wall_point(34, .{-0.3, 0, 1});
    return wall;
}

// The graft's source point (explicit or default).
graft_source :: (g: Graft) -> Vector3 {
    if g.has_source_point && graft_is_aortic(g) return g.source_point;
    return default_graft_source(g.kind, g.configuration);
}

// Samples the conduit from the source (index 0) to the anastomosis (last).
// samples < 2 is treated as 2.
graft_curve :: (c: *Case, g: Graft, samples: int, out: *[..] Vector3) {
    array_reset_keeping_memory(out);
    anatomy_init();
    p0 := graft_source(g);
    p3 := p0;
    target_tangent: Vector3;
    if segment_exists(g.target_segment, c.dominance)  p3, target_tangent = segment_sample_for(g.target_segment, g.target_t, c.dominance);
    p1, p2 := graft_control_points(p0, p3, target_tangent, in_situ = !graft_is_aortic(g));
    n := max(samples, 2);
    for i: 0..n - 1 {
        array_add(out, bezier(p0, p1, p2, p3, cast(float) i / cast(float) (n - 1)));
    }
}

// Grafts whose target exists in c.dominance. only_id != 0: just that graft
// (e.g. for a selection highlight).
build_graft_mesh :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0) {
    anatomy_init();
    mesh_reset(out);
    curve: [..] Vector3;
    curve.allocator = temp;
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    for g: c.grafts {
        if only_id && g.id != only_id continue;
        if !segment_exists(g.target_segment, c.dominance) continue;
        graft_curve(c, g, 160, *curve);
        color := GRAFT_COLOR;
        array_reset_keeping_memory(*rings);
        aortic := graft_is_aortic(g);
        if aortic {
            // Start inside the aortic wall (hidden by the opaque aorta) instead
            // of capping the tube at the wall, so the anastomosis looks flush.
            n := aortic_outward_normal(curve[0]);
            array_add(*rings, .{curve[0] - n * (GRAFT_RADIUS + 1.5), GRAFT_RADIUS, color});
            array_add(*rings, .{curve[0] - n * (GRAFT_RADIUS * 0.5), GRAFT_RADIUS, color});
        }
        for curve  array_add(*rings, .{it, GRAFT_RADIUS, color});
        tube_sweep(out, rings, 32, cap_start = !aortic, cap_end = true);
        mesh_add_sphere(out, curve[curve.count - 1], GRAFT_HANDLE_RADIUS, GRAFT_HANDLE_COLOR);
    }
}


#scope_file

VENTRICULAR_BASE_Y :: 35.0;   // model-space height of the AV groove, roughly

bezier :: (p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, u: float) -> Vector3 {
    v := 1 - u;
    return p0 * (v * v * v) + p1 * (3 * v * v * u) + p2 * (3 * v * u * u) + p3 * (u * u * u);
}

// Required clearance from the epicardium along the curve: the conduit radius
// plus margin in the middle, relaxing to 0.3 mm at both ends (the
// anastomosis sits on a vessel lying on the surface).
required_clearance :: (u: float) -> float {
    return min(GRAFT_RADIUS + 0.5, max(0.3, (1 - u) * 25), max(0.3, u * 25));
}

// Smallest (clearance - required) over the curve; >= 0 means it stays outside.
curve_margin :: (p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3) -> margin: float, length: float {
    CHECKS :: 32;
    worst := FLOAT32_MAX;
    total := 0.0;
    prev := p0;
    for i: 1..CHECKS - 1 {
        u := cast(float) i / CHECKS;
        p := bezier(p0, p1, p2, p3, u);
        total += length(p - prev);
        prev = p;
        worst = min(worst, myocardium_surface_distance(p) - required_clearance(u));
    }
    total += length(p3 - prev);
    return worst, total;
}

// In-situ mammary conduit: leaves the origin heading down along the chest wall
// (drifting a little sideways toward the target, staying on the wall) and arrives
// lying along the target vessel on the epicardium, so the conduit makes a gentle
// S. The flattest candidate that clears the myocardium wins; false if none does.
mammary_control_points :: (p0: Vector3, p3: Vector3, target_tangent: Vector3) -> Vector3, Vector3, bool {
    span := length(p3 - p0);
    if span < 1 return p0, p3, false;
    toward := (p3 - p0) / span;
    depart := normalize(Vector3.{toward.x * 0.35, -1, 0});

    n3 := myocardium_surface_normal(p3);
    approach := toward - n3 * dot(toward, n3);
    along := target_tangent - n3 * dot(target_tangent, n3);
    if dot(along, approach) < 0  along = -along;
    arrive := normalize(approach * 0.45 + normalize(along, fallback = approach) * 0.55, fallback = toward);

    for lift: float.[0.04, 0.08, 0.13, 0.2, 0.28, 0.38] {
        for reach: float.[0.4, 0.3, 0.5] {
            q1 := p0 + depart * (span * reach);
            q2 := p3 - arrive * (span * 0.35) + n3 * (span * lift);
            margin := curve_margin(p0, q1, q2, p3);
            if margin >= 0 return q1, q2, true;
        }
    }
    return p0, p3, false;
}

// Control points sit on an arc around the heart centre (at 1/3 and 2/3 of the
// way from the source direction to the target direction, optionally detouring
// through a "via" direction), pushed outward from the epicardium until the
// whole curve clears it. The shortest clearing curve wins; if none clears,
// the one with the best margin is used. In-situ conduits try the mammary S
// shape first. Results are cached per (p0, p3, target tangent, kind).
graft_control_points :: (p0: Vector3, p3: Vector3, target_tangent: Vector3, in_situ: bool) -> Vector3, Vector3 {
    for graft_cache  if it.valid && it.p0 == p0 && it.p3 == p3 && it.tangent == target_tangent && it.in_situ == in_situ  return it.p1, it.p2;

    if in_situ {
        q1, q2, ok := mammary_control_points(p0, p3, target_tangent);
        if ok {
            cache_control_points(p0, p3, target_tangent, in_situ, q1, q2);
            return q1, q2;
        }
    }

    c  := heart_center();
    u0 := normalize(p0 - c, fallback = .{0, 1, 0});
    u3 := normalize(p3 - c, fallback = .{0, 1, 0});
    w  := u3 - u0;
    w   = ifx length_squared(w) > 0.000001 then normalize(w) else perpendicular_to(u0);
    m  := u0 + u3;
    m  -= w * dot(m, w);
    m   = ifx length_squared(m) > 0.0001 then normalize(m) else perpendicular_to(w);
    side := cross(w, m);

    best_p1 := lerp(p0, p3, 1.0 / 3.0);
    best_p2 := lerp(p0, p3, 2.0 / 3.0);
    best_len := FLOAT32_MAX;
    best_margin := -FLOAT32_MAX;
    found := false;

    aortic_normal := ifx in_situ then Vector3.{} else aortic_outward_normal(p0);
    // Aorto-coronary conduits first try leaving the aortic wall square to it,
    // so the proximal anastomosis is a clean T and the tube start is flush;
    // the plain arc search is the fallback.
    VIAS :: 8;
    for pass: 0..1 {
        radial := !in_situ && pass == 0;
        if pass == 1 && (found || in_situ) break;
        for k: 0..VIAS - 1 {
            a := TAU * cast(float) k / VIAS;
            via := normalize(m * cos(a) + side * sin(a));
            d1 := arc_direction(u0, via, u3, 1.0 / 3.0);
            d2 := arc_direction(u0, via, u3, 2.0 / 3.0);
            r1 := length(myocardium_ray_hit(c, d1) - c);
            r2 := length(myocardium_ray_hit(c, d2) - c);
            f := 1.0;
            while f <= 4.0 {
                q1 := c + d1 * (r1 * f + 6);
                if radial  q1 = p0 + aortic_normal * (clamp(length(p3 - p0) * 0.45, 15, 50) * f);
                q2 := c + d2 * (r2 * f + 6);
                margin, len := curve_margin(p0, q1, q2, p3);
                if margin >= 0 {
                    if !found || len < best_len {
                        best_len = len;
                        best_p1 = q1; best_p2 = q2;
                    }
                    found = true;
                    break;
                }
                if !found && margin > best_margin {
                    best_margin = margin;
                    best_p1 = q1; best_p2 = q2;
                }
                if found && len > best_len break;   // can only get longer
                f += 0.1;
            }
        }
    }

    cache_control_points(p0, p3, target_tangent, in_situ, best_p1, best_p2);
    return best_p1, best_p2;
}

cache_control_points :: (p0: Vector3, p3: Vector3, tangent: Vector3, in_situ: bool, p1: Vector3, p2: Vector3) {
    slot := *graft_cache[graft_cache_next];
    graft_cache_next = (graft_cache_next + 1) % graft_cache.count;
    slot.* = .{valid = true, p0 = p0, p3 = p3, tangent = tangent, in_situ = in_situ, p1 = p1, p2 = p2};
}

Graft_Cache_Entry :: struct { valid: bool; in_situ: bool; p0, p3, tangent, p1, p2: Vector3; }
graft_cache: [32] Graft_Cache_Entry;
graft_cache_next := 0;

slerp_unit :: (a: Vector3, b: Vector3, t: float) -> Vector3 {
    d := clamp(dot(a, b), -1, 1);
    omega := acos(d);
    if omega < 0.001 return normalize(lerp(a, b, t));
    s := sin(omega);
    return normalize(a * (sin((1 - t) * omega) / s) + b * (sin(t * omega) / s));
}

// Direction at fraction t along the arc u0 -> via -> u3 (by angle).
arc_direction :: (u0: Vector3, via: Vector3, u3: Vector3, t: float) -> Vector3 {
    a1 := acos(clamp(dot(u0, via), -1, 1));
    a2 := acos(clamp(dot(via, u3), -1, 1));
    total := a1 + a2;
    if total < 0.001 return u0;
    s := t * total;
    if s <= a1  return slerp_unit(u0, via, ifx a1 > 0 then s / a1 else 1.0);
    return slerp_unit(via, u3, ifx a2 > 0 then (s - a1) / a2 else 1.0);
}

heart_center :: () -> Vector3 { return .{0, -4, 0}; }

// Outward normal of the aortic wall nearest to p.
aortic_outward_normal :: (p: Vector3) -> Vector3 {
    points := aorta_centerline();
    best := FLOAT32_MAX;
    nearest := points[0];
    for i: 0..points.count - 2 {
        a := points[i];
        ab := points[i + 1] - a;
        h := clamp(dot(p - a, ab) / max(dot(ab, ab), 0.000001), 0, 1);
        q := a + ab * h;
        d := length_squared(p - q);
        if d < best { best = d; nearest = q; }
    }
    return normalize(p - nearest, fallback = .{0, 0, 1});
}
