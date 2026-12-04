// Capsules for CPU ray picking: one per centreline interval of every segment of
// the dominance, the ascending aorta and arch (is_aorta = true), and, given a
// Case, the graft conduits (graft_id != 0) and collaterals (collateral_id != 0).
// t0/t1 run along the segment, the aorta, the conduit or the collateral.

Capsule :: struct {
    a, b:          Vector3;
    radius:        float;
    segment:       Segment;   // NONE for the aorta, grafts and collaterals
    t0, t1:        float;
    is_aorta:      bool;
    graft_id:      u32;       // != 0: the body of this graft (Graft.id)
    collateral_id: u32;       // != 0: this collateral (Collateral.id)
}

// Coronary capsules are a plain segment hit (not the aorta, a graft or a collateral).
capsule_is_coronary :: (cap: Capsule) -> bool {
    return !cap.is_aorta && cap.graft_id == 0 && cap.collateral_id == 0 && cap.segment != .NONE;
}

// The segments of c.dominance, the aorta, and the grafts and collaterals of the Case
// (rebuild when the Case revision changes).
collect_pick_capsules :: (out: *[..] Capsule, c: *Case) {
    anatomy_init();
    array_reset_keeping_memory(out);
    dominance := c.dominance;

    for segment: segment_list(dominance) {
        cl := centerline_for(segment, dominance);
        if !cl.built || cl.points.count < 2 || cl.length_mm <= 0 continue;
        s := 0.0;
        for i: 0..cl.points.count - 2 {
            a := cl.points[i];
            b := cl.points[i + 1];
            step := length(b - a);
            cap: Capsule;
            cap.a       = a;
            cap.b       = b;
            cap.radius  = max(cl.radii[i], cl.radii[i + 1]);
            cap.segment = segment;
            cap.t0      = clamp(s / cl.length_mm, 0, 1);
            cap.t1      = clamp((s + step) / cl.length_mm, 0, 1);
            if i == cl.points.count - 2  cap.t1 = 1;
            array_add(out, cap);
            s += step;
        }
    }

    points, radii := aorta_centerline();
    total := polyline_length(points);
    STRIDE :: 3;
    s := 0.0;
    i := 0;
    while i < points.count - 1 {
        j := min(i + STRIDE, points.count - 1);
        step := 0.0;
        for k: i..j - 1  step += length(points[k + 1] - points[k]);
        cap: Capsule;
        cap.a        = points[i];
        cap.b        = points[j];
        cap.radius   = max(radii[i], radii[j]);
        cap.segment  = .NONE;
        cap.t0       = s / total;
        cap.t1       = (s + step) / total;
        cap.is_aorta = true;
        array_add(out, cap);
        s += step;
        i = j;
    }


    curve: [..] Vector3;
    curve.allocator = temp;
    for g: c.grafts {
        if !segment_exists(g.target_segment, c.dominance) continue;
        graft_curve(c, g, 40, *curve);
        _, _, r_to := segment_sample_for(g.target_segment, g.target_t, c.dominance);
        add_curve_capsules(out, curve, GRAFT_RADIUS, 0, r_to + 1, graft_id = g.id);
    }
    for col: c.collaterals {
        collateral_curve(c, col, 32, *curve);
        _, _, r_from := segment_sample_for(col.from_segment, col.from_t, c.dominance);
        _, _, r_to   := segment_sample_for(col.to_segment, col.to_t, c.dominance);
        // A little fatter than the 0.8 mm tube so it can be hit.
        add_curve_capsules(out, curve, COLLATERAL_RADIUS + 0.6, r_from + 1, r_to + 1, collateral_id = col.id);
    }
}

#scope_file

// Capsules along a conduit, leaving out the ends that lie inside the vessel they
// join (skip_start / skip_end mm from the end points), so that vessel stays the hit there.
add_curve_capsules :: (out: *[..] Capsule, curve: [] Vector3, radius: float, skip_start: float, skip_end: float,
                       graft_id: u32 = 0, collateral_id: u32 = 0) {
    if curve.count < 2 return;
    first := curve[0];
    end   := curve[curve.count - 1];
    last := cast(float) (curve.count - 1);
    for i: 0..curve.count - 2 {
        if length(curve[i] - first) < skip_start || length(curve[i + 1] - end) < skip_end continue;
        cap: Capsule;
        cap.a = curve[i];
        cap.b = curve[i + 1];
        cap.radius = radius;
        cap.t0 = cast(float) i / last;
        cap.t1 = cast(float) (i + 1) / last;
        cap.graft_id = graft_id;
        cap.collateral_id = collateral_id;
        array_add(out, cap);
    }
}
