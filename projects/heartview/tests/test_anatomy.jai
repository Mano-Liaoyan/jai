// Tests for src/anatomy/: centreline invariants, sampling, meshes, grafts and
// pick capsules (docs/design.md §3, §4, §10).

#import "Hash_Table";

tests_anatomy :: () {
    anatomy_init();
    test_topology();
    test_centerlines();
    test_segment_sample();
    test_myocardium_mesh();
    test_great_vessels_mesh();
    test_coronary_mesh();
    test_stenosis_dip();
    test_graft_sources();
    test_graft_curves();
    test_graft_mesh();
    test_pick_capsules();
    test_branch_smoothness();
    test_ostia();
    test_aortic_root();
    test_myocardium_no_folds();
    test_graft_shapes();
}

#scope_file

BUILT_SEGMENTS :: Segment.[
    .P_RCA, .M_RCA, .D_RCA, .R_PDA, .R_PLB, .LM, .P_LAD, .M_LAD, .D_LAD,
    .D1, .D2, .RAMUS, .P_LCX, .OM1, .M_LCX, .OM2,
];

test_topology :: () {
    expect :: (s: Segment, parent: Segment, parent_t: float, loc := #caller_location) {
        c := centerline(s);
        check(c != null && c.built, tprint("% is built", segment_short_name(s)), loc);
        if !c return;
        check(c.segment == s, "centerline segment field", loc);
        check(c.parent == parent, tprint("% parent", segment_short_name(s)), loc);
        check_near(c.parent_t, parent_t, 0.0001, tprint("% parent_t", segment_short_name(s)), loc);
    }
    expect(.P_RCA, .NONE, 0);
    expect(.M_RCA, .P_RCA, 1);
    expect(.D_RCA, .M_RCA, 1);
    expect(.R_PDA, .D_RCA, 1);
    expect(.R_PLB, .D_RCA, 1);
    expect(.LM, .NONE, 0);
    expect(.P_LAD, .LM, 1);
    expect(.M_LAD, .P_LAD, 1);
    expect(.D_LAD, .M_LAD, 1);
    expect(.D1, .P_LAD, 1);
    expect(.D2, .M_LAD, 1);
    expect(.RAMUS, .LM, 1);
    expect(.P_LCX, .LM, 1);
    expect(.OM1, .P_LCX, 1);
    expect(.M_LCX, .P_LCX, 1);
    expect(.OM2, .M_LCX, 0.6);

    check(!centerline(.L_PDA).built, "L_PDA is not built in v1");
    check(!centerline(.L_PLB).built, "L_PLB is not built in v1");
    check(centerline(.NONE) == null, "centerline(NONE) is null");
    check(!segment_is_built(.L_PDA) && segment_is_built(.M_LAD), "segment_is_built");
}

test_centerlines :: () {
    for s: BUILT_SEGMENTS {
        c := centerline(s);
        name := segment_short_name(s);
        check(c.points.count >= 16, tprint("% has >= 16 samples", name));
        check(c.radii.count == c.points.count, tprint("% radii count", name));
        check(c.length_mm > 5, tprint("% length > 5 mm", name));

        all_positive := true;
        for c.radii  if !(it > 0) all_positive = false;
        check(all_positive, tprint("% radii > 0", name));

        // Continuity with the parent at parent_t.
        if c.parent != .NONE {
            p := segment_sample(c.parent, c.parent_t);
            check(length(c.points[0] - p) <= 0.5, tprint("% starts at its parent (gap % mm)", name, length(c.points[0] - p)));
        }

        // Outside the myocardium, and roughly uniform spacing.
        outside := true;
        worst := FLOAT32_MAX;
        for c.points {
            d := myocardium_surface_distance(it);
            worst = min(worst, d);
            if !(d > 0) outside = false;
        }
        check(outside, tprint("% points are outside the myocardium (min %)", name, worst));

        mean := c.length_mm / (c.points.count - 1);
        uniform := true;
        for 1..c.points.count - 1 {
            step := length(c.points[it] - c.points[it - 1]);
            if step < mean * 0.5 || step > mean * 1.5  uniform = false;
        }
        check(uniform, tprint("% samples are roughly uniform", name));
    }

    // Typical radii (§3).
    check_near(centerline(.LM).radii[0], 2.2, 0.05, "LM radius");
    check(centerline(.P_LAD).radii[0] >= 1.6 && centerline(.P_LAD).radii[0] <= 1.9, "proximal LAD radius");
    check(centerline(.OM2).radii[0] <= 1.1, "branch radius");

    // Coarse anatomy: LAD anterior, PDA posterior/inferior, LCx on the left, RCA on the right.
    lad := segment_sample(.M_LAD, 0.5);
    pda := segment_sample(.R_PDA, 0.5);
    lcx := segment_sample(.M_LCX, 0.3);
    rca := segment_sample(.M_RCA, 0.5);
    check(lad.z > 10, "mid LAD lies anterior");
    check(pda.z < lad.z - 20, "PDA lies posterior to the LAD");
    check(lcx.x > 10, "LCx lies on the patient's left");
    check(rca.x < -20, "RCA lies on the patient's right");
    apex := segment_sample(.D_LAD, 1);
    check(apex.y < -30 && apex.x > 0, "distal LAD reaches the apex (down, left)");
}

test_segment_sample :: () {
    c := centerline(.M_LAD);
    p0, t0, r0 := segment_sample(.M_LAD, 0);
    p1, t1, r1 := segment_sample(.M_LAD, 1);
    check(length(p0 - c.points[0]) < 0.0001, "t=0 is the first point");
    check(length(p1 - c.points[c.points.count - 1]) < 0.0001, "t=1 is the last point");
    check_near(r0, c.radii[0], 0.0001, "radius at t=0");
    check_near(r1, c.radii[c.radii.count - 1], 0.0001, "radius at t=1");
    check_near(length(t0), 1, 0.001, "tangent is unit length");
    check(dot(t0, p1 - p0) > 0, "tangent points along the vessel");

    pm, _, rm := segment_sample(.M_LAD, 0.5);
    // Arc-length parameter: the halfway point splits the length evenly.
    first_half := 0.0;
    prev := p0;
    for 1..50 {
        q := segment_sample(.M_LAD, cast(float) it / 100);
        first_half += length(q - prev);
        prev = q;
    }
    check_near(first_half / c.length_mm, 0.5, 0.02, "t is an arc-length parameter");
    check(rm <= max(r0, r1) && rm >= min(r0, r1), "radius interpolates");

    pc := segment_sample(.M_LAD, -1);
    check(length(pc - p0) < 0.0001, "t is clamped below 0");
    pc  = segment_sample(.M_LAD, 2);
    check(length(pc - p1) < 0.0001, "t is clamped above 1");

    pu, _, ru := segment_sample(.L_PDA, 0.5);
    check(ru == 0, "unbuilt segment samples to radius 0");
}

check_mesh_basics :: (m: *Mesh_Data, name: string, loc := #caller_location) {
    check(m.vertices.count > 0 && m.indices.count > 0, tprint("% is not empty", name), loc);
    check(m.indices.count % 3 == 0, tprint("% index count is a multiple of 3", name), loc);
    in_range := true;
    for m.indices  if it >= cast(u32) m.vertices.count  in_range = false;
    check(in_range, tprint("% indices in range", name), loc);
    unit := true;
    for m.vertices  if abs(length(it.normal) - 1) > 0.01  unit = false;
    check(unit, tprint("% normals are unit length", name), loc);

    // CCW front faces: the face normal agrees with the vertex normals.
    agree := 0;
    total := m.indices.count / 3;
    i := 0;
    while i < m.indices.count {
        a := m.vertices[m.indices[i]];
        b := m.vertices[m.indices[i + 1]];
        c := m.vertices[m.indices[i + 2]];
        face := cross(b.position - a.position, c.position - a.position);
        if dot(face, a.normal + b.normal + c.normal) > 0  agree += 1;
        i += 3;
    }
    check(agree >= total * 99 / 100, tprint("% winding is CCW outward (% of % faces)", name, agree, total), loc);
}

test_myocardium_mesh :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_myocardium_mesh(*m);
    check_mesh_basics(*m, "myocardium");
    triangles := m.indices.count / 3;
    check(triangles >= 10000 && triangles <= 40000, tprint("myocardium triangle count % in 10k..40k", triangles));

    // Closed: every undirected edge is shared by exactly two triangles.
    edges: Table(u64, s32);
    defer deinit(*edges);
    i := 0;
    while i < m.indices.count {
        for k: 0..2 {
            a := m.indices[i + k];
            b := m.indices[i + (k + 1) % 3];
            key := ((cast(u64) min(a, b)) << 32) | (cast(u64) max(a, b));
            found := table_find_pointer(*edges, key);
            if found  found.* += 1;
            else      table_add(*edges, key, 1);
        }
        i += 3;
    }
    closed := true;
    for edges  if it != 2  closed = false;
    check(closed, "myocardium is a closed surface");

    // Positive enclosed volume (outward orientation) and the vertices lie on the surface.
    volume := 0.0;
    i = 0;
    while i < m.indices.count {
        a := m.vertices[m.indices[i]].position;
        b := m.vertices[m.indices[i + 1]].position;
        c := m.vertices[m.indices[i + 2]].position;
        volume += dot(a, cross(b, c)) / 6;
        i += 3;
    }
    check(volume > 150000, tprint("myocardium encloses a heart-sized volume (% mm^3)", volume));

    on_surface := true;
    lo := Vector3.{FLOAT32_MAX, FLOAT32_MAX, FLOAT32_MAX};
    hi := -lo;
    centroid: Vector3;
    for m.vertices {
        if abs(myocardium_surface_distance(it.position)) > 0.5  on_surface = false;
        p := it.position;
        lo.x = min(lo.x, p.x); lo.y = min(lo.y, p.y); lo.z = min(lo.z, p.z);
        hi.x = max(hi.x, p.x); hi.y = max(hi.y, p.y); hi.z = max(hi.z, p.z);
        centroid += p;
    }
    centroid /= cast(float) m.vertices.count;
    check(on_surface, "myocardium vertices lie on the implicit surface");
    check(length(centroid) < 15, tprint("origin is near the heart centroid (%)", centroid));
    size := hi - lo;
    check(size.y > 90 && size.y < 140, tprint("heart height % mm", size.y));
    // Not a sphere: clearly anisotropic extents.
    check(size.z < size.x * 0.85, tprint("heart is not a sphere (extents %)", size));

    // Apex: the lowest vertex points down, left and forward.
    apex := m.vertices[0].position;
    for m.vertices  if it.position.y < apex.y  apex = it.position;
    check(apex.x > centroid.x && apex.z > centroid.z, tprint("apex points left and anterior (%)", apex));

    // Gradient-based normal matches the mesh normal.
    check(dot(myocardium_surface_normal(m.vertices[0].position), m.vertices[0].normal) > 0.99, "surface normal helper");
    check(myocardium_surface_distance(centroid) < 0, "centroid is inside");
    check(myocardium_surface_distance(.{0, 0, 200}) > 100, "far point is outside");
}

test_great_vessels_mesh :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_great_vessels_mesh(*m);
    check_mesh_basics(*m, "great vessels");
    opaque := true;
    for m.vertices  if it.color.w < 1  opaque = false;
    check(opaque, "great vessels are opaque");

    points, radii := aorta_centerline();
    top := points[0];
    for points  if it.y > top.y  top = it;
    check(top.y > 60, "ascending aorta rises above the base");
}

test_coronary_mesh :: () {
    c: Case;
    defer case_reset(*c);
    perf: [SEGMENT_COUNT] Perfusion_State;
    m: Mesh_Data;
    defer mesh_reset(*m);

    build_coronary_mesh(*c, perf, *m);
    check_mesh_basics(*m, "coronary mesh");
    all_normal := true;
    for m.vertices  if length(it.color - CORONARY_NORMAL_COLOR) > 0.001  all_normal = false;
    check(all_normal, "healthy tree is all NORMAL red");

    for * perf  it.* = .AT_RISK;
    build_coronary_mesh(*c, perf, *m);
    all_violet := true;
    for m.vertices  if length(it.color - CORONARY_AT_RISK_COLOR) > 0.001  all_violet = false;
    check(all_violet, "AT_RISK segments are violet");

    // Missing perf entries count as NORMAL.
    build_coronary_mesh(*c, .[], *m);
    check(m.vertices.count > 0 && length(m.vertices[0].color - CORONARY_NORMAL_COLOR) < 0.001, "empty perf -> NORMAL");

    // A severe stenosis tints nearby vertices toward the SEVERE band colour.
    for * perf  it.* = .NORMAL;
    case_add_stenosis(*c, .{segment = .M_LAD, t = 0.5, severity_pct = 80, length_mm = 6});
    build_coronary_mesh(*c, perf, *m);
    check_mesh_basics(*m, "stenosed coronary mesh");
    severe := severity_band_color(.SEVERE);
    center := segment_sample(.M_LAD, 0.5);
    found := false;
    for m.vertices {
        if length(it.position - center) < 1.5 && length(it.color - severe) < 0.05  found = true;
    }
    check(found, "stenosis centre is tinted with the band colour");
    check(length(severity_band_color(.OCCLUDED) - Vector4.{1, 1, 1, 1}) < 0.001, "occluded band is white");
}

test_stenosis_dip :: () {
    c: Case;
    defer case_reset(*c);
    _, _, healthy := segment_sample(.M_RCA, 0.5);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.5, severity_pct = 60, length_mm = 8});
    check_near(stenosed_radius(*c, .M_RCA, 0.5), healthy * 0.4, 0.001, "dip reaches radius * (1 - pct/100)");
    len := centerline(.M_RCA).length_mm;
    far := 0.5 + 5 / len;   // 5 mm away, outside the 8 mm window
    _, _, far_healthy := segment_sample(.M_RCA, far);
    check_near(stenosed_radius(*c, .M_RCA, far), far_healthy, 0.0001, "no dip outside the window");
    mid := 0.5 + 2 / len;
    r_mid := stenosed_radius(*c, .M_RCA, mid);
    check(r_mid > healthy * 0.4 && r_mid < healthy, "dip is smooth");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.3, severity_pct = 100});
    check_near(stenosed_radius(*c, .P_LAD, 0.3), STENOSIS_MIN_RADIUS, 0.0001, "occlusion keeps a 0.15 mm thread");
    check(stenosed_radius(*c, .M_LAD, 0.3) > 1, "other segments are untouched");

    // A stenosis at the end of a segment continues smoothly into the next one.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_RCA, t = 1, severity_pct = 50, length_mm = 6});
    _, _, r_seam := segment_sample(.M_RCA, 0);
    check_near(stenosed_radius(*c, .M_RCA, 0), r_seam * 0.5, 0.001, "dip spans the segment seam");
}

test_graft_sources :: () {
    lima := default_graft_source(.LIMA);
    rima := default_graft_source(.RIMA);
    check(lima.x > 15 && rima.x < -15, "LIMA left, RIMA right");
    check(lima.z > 20 && rima.z > 20, "mammary sources are anterior");
    check(myocardium_surface_distance(lima) > 10 && myocardium_surface_distance(rima) > 10, "mammary sources are outside the heart");

    for kind: Graft_Kind.[.SVG, .RADIAL] {
        s := default_graft_source(kind);
        points, radii := aorta_centerline();
        best := FLOAT32_MAX;
        best_r := 0.0;
        for points {
            d := length(s - it);
            if d < best { best = d; best_r = radii[it_index]; }
        }
        check(abs(best - best_r) < 1.5, tprint("% source lies on the aortic wall", kind));
    }
}

test_graft_curves :: () {
    c: Case;
    defer case_reset(*c);
    curve: [..] Vector3;
    defer array_reset(*curve);
    for kind: Graft_Kind.[.LIMA, .RIMA, .SVG, .RADIAL] {
        for s: BUILT_SEGMENTS {
            for t: float.[0.2, 0.8] {
                g := Graft.{kind = kind, target_segment = s, target_t = t};
                graft_curve(*c, g, 64, *curve);
                if !check(curve.count == 64, "graft curve sample count") continue;
                target := segment_sample(s, t);
                check(length(curve[0] - graft_source(g)) < 0.001, "curve starts at the source");
                check(length(curve[63] - target) < 0.001, "curve ends at the anastomosis");
                outside := true;
                worst := FLOAT32_MAX;
                for i: 1..62 {
                    d := myocardium_surface_distance(curve[i]);
                    worst = min(worst, d);
                    if !(d > 0) outside = false;
                }
                check(outside, tprint("% -> % @ % stays outside the myocardium (min %)", kind, segment_short_name(s), t, worst));
            }
        }
    }

    // Explicit SVG source is honoured.
    g := Graft.{kind = .SVG, has_source_point = true, source_point = default_graft_source(.RADIAL), target_segment = .OM1, target_t = 0.5};
    graft_curve(*c, g, 8, *curve);
    check(length(curve[0] - g.source_point) < 0.001, "explicit SVG source point");
    graft_curve(*c, g, 1, *curve);
    check(curve.count == 2, "samples < 2 gives 2 points");
}

test_graft_mesh :: () {
    c: Case;
    defer case_reset(*c);
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_graft_mesh(*c, *m);
    check(m.vertices.count == 0 && m.indices.count == 0, "no grafts -> empty mesh");

    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.4});
    case_add_graft(*c, .{kind = .SVG, target_segment = .R_PDA, target_t = 0.5});
    build_graft_mesh(*c, *m);
    check_mesh_basics(*m, "graft mesh");
    gold, blue := false, false;
    for m.vertices {
        if length(it.color - GRAFT_ARTERIAL_COLOR) < 0.001 gold = true;
        if length(it.color - GRAFT_VENOUS_COLOR) < 0.001   blue = true;
    }
    check(gold && blue, "LIMA is gold and SVG light blue");
}

test_pick_capsules :: () {
    caps: [..] Capsule;
    defer array_reset(*caps);
    collect_pick_capsules(*caps);
    seen: [SEGMENT_COUNT] bool;
    aorta := 0;
    valid := true;
    for caps {
        if it.is_aorta { aorta += 1; continue; }
        seen[cast(int) it.segment] = true;
        if !(it.radius > 0) || it.t0 < 0 || it.t1 > 1 || it.t0 > it.t1  valid = false;
    }
    check(valid, "capsule radii and t ranges are valid");
    check(aorta > 0, "aorta is pickable");
    for s: BUILT_SEGMENTS  check(seen[cast(int) s], tprint("% has pick capsules", segment_short_name(s)));
    check(!seen[cast(int) Segment.L_PDA], "unbuilt segments have no capsules");

    // The default SVG source lies within an aorta capsule.
    src := default_graft_source(.SVG);
    inside := false;
    for caps {
        if !it.is_aorta continue;
        ab := it.b - it.a;
        h := clamp(dot(src - it.a, ab) / dot(ab, ab), 0, 1);
        if length(src - (it.a + ab * h)) <= it.radius + 0.5  inside = true;
    }
    check(inside, "SVG source is on a pickable aorta capsule");
}

angle_deg :: (a: Vector3, b: Vector3) -> float {
    return acos(clamp(dot(normalize(a), normalize(b)), -1, 1)) * 180 / PI;
}

// Branches peel off their parent tangentially (no kink at the branch point),
// and no vessel has a kink anywhere along its centreline.
test_branch_smoothness :: () {
    for s: BUILT_SEGMENTS {
        c := centerline(s);
        name := segment_short_name(s);
        if c.parent != .NONE {
            _, parent_tangent := segment_sample(c.parent, c.parent_t);
            take_off := angle_deg(parent_tangent, c.points[1] - c.points[0]);
            limit := 40.0;                                                  // side branches
            if segment_continuation(c.parent) == s  limit = 8;              // same vessel, next segment
            if c.parent == .LM                      limit = 20;             // LM bifurcation (LAD, LCx, ramus)
            check(take_off <= limit, tprint("% leaves % within % deg of its tangent (got %)", name, segment_short_name(c.parent), limit, take_off));
        }

        // Turning angle over ~4 mm windows.
        worst := 0.0;
        for i: 2..c.points.count - 3  worst = max(worst, angle_deg(c.points[i] - c.points[i - 2], c.points[i + 2] - c.points[i]));
        check(worst <= 45, tprint("% has no kink (worst turn % deg over 4 mm)", name, worst));
    }
}

// The ostia sit in the aortic sinuses, at the root junction, and the vessels
// dive straight onto the epicardium.
test_ostia :: () {
    points, radii := aorta_centerline();
    for s: Segment.[.P_RCA, .LM] {
        c := centerline(s);
        name := segment_short_name(s);
        ostium := c.points[0];

        best := FLOAT32_MAX;
        best_s := 0.0;
        cum := 0.0;
        wall := 0.0;
        for i: 0..points.count - 2 {
            a := points[i];
            ab := points[i + 1] - a;
            h := clamp(dot(ostium - a, ab) / dot(ab, ab), 0, 1);
            d := length(ostium - (a + ab * h));
            if d < best { best = d; wall = lerp(radii[i], radii[i + 1], h); best_s = cum + length(ab) * h; }
            cum += length(ab);
        }
        check(abs(best - wall) <= 3, tprint("% ostium is on the aortic wall (% mm from it)", name, best - wall));
        check(best_s < 40, tprint("% ostium is on the aortic root (% mm up the aorta)", name, best_s));
        d := myocardium_surface_distance(ostium);
        check(d > 0 && d <= c.radii[0] + 2, tprint("% ostium is right at the heart surface (% mm off it)", name, d));

        // Within 12 mm the vessel lies on the epicardium.
        p := segment_sample(s, min(12 / c.length_mm, 1));
        on := myocardium_surface_distance(p);
        check(on < c.radii[0] + 1.2, tprint("% is on the epicardium 12 mm from the ostium (% mm off)", name, on));
    }
}

// The aortic root ends just under the epicardium instead of running on as a
// buried cylinder.
test_aortic_root :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_great_vessels_mesh(*m);
    deepest := 0.0;
    for m.vertices {
        if length(it.color - AORTA_COLOR) > 0.001 continue;
        deepest = min(deepest, myocardium_surface_distance(it.position));
    }
    check(deepest > -1.5, tprint("aortic root is clipped at the myocardium (deepest vertex % mm inside)", deepest));

    // The sinus flare: just above the junction the wall bulges out.
    dir := Vector3.{0, 0, 1};
    junction := aortic_root_junction_s(dir);
    check(aortic_sinus_flare(0) > 1 && aortic_sinus_flare(20) == 0, "sinus flare fades out above the junction");
    check(junction > -20 && junction < 40, tprint("root junction is found (% mm)", junction));
}

// Translucent shell: no face is turned against its neighbours' orientation.
test_myocardium_no_folds :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_myocardium_mesh(*m);
    flipped := 0;
    i := 0;
    while i < m.indices.count {
        a := m.vertices[m.indices[i]];
        b := m.vertices[m.indices[i + 1]];
        c := m.vertices[m.indices[i + 2]];
        face := cross(b.position - a.position, c.position - a.position);
        if dot(face, a.normal + b.normal + c.normal) < 0  flipped += 1;
        i += 3;
    }
    check(flipped == 0, tprint("myocardium has no folded (inverted) triangles (% found)", flipped));
}

test_graft_shapes :: () {
    c: Case;
    defer case_reset(*c);
    curve: [..] Vector3;
    defer array_reset(*curve);

    // In-situ mammary conduits leave heading down the chest wall, bend (not a
    // straight rod) and lie down along the epicardium at the anastomosis.
    Pair :: struct { kind: Graft_Kind; target: Segment; }
    for Pair.[.{.LIMA, .P_LAD}, .{.LIMA, .M_LAD}, .{.LIMA, .D_LAD}, .{.LIMA, .D1}, .{.LIMA, .D2},
              .{.RIMA, .P_LAD}, .{.RIMA, .M_LAD}, .{.RIMA, .M_RCA}] {
        for t: float.[0.3, 0.7] {
            g := Graft.{kind = it.kind, target_segment = it.target, target_t = t};
            graft_curve(*c, g, 64, *curve);
            name := tprint("% -> % @ %", it.kind, segment_short_name(it.target), t);
            depart := normalize(curve[1] - curve[0]);
            check(depart.y < -0.7, tprint("% leaves the mammary origin heading down (%)", name, depart));

            chord := curve[63] - curve[0];
            bow := 0.0;
            for curve {
                h := clamp(dot(it - curve[0], chord) / dot(chord, chord), 0, 1);
                bow = max(bow, length(it - (curve[0] + chord * h)));
            }
            bend := angle_deg(depart, chord);
            check(bow > 3 || bend > 12, tprint("% is curved, not a straight rod (bows % mm, leaves % deg off the chord)", name, bow, bend));

            n := myocardium_surface_normal(curve[63]);
            arrive := normalize(curve[63] - curve[60]);
            check(abs(dot(arrive, n)) < 0.6, tprint("% lies down onto the epicardium (cos to normal %)", name, dot(arrive, n)));
        }
    }

    // Aorto-coronary conduits leave the aortic wall square to it (a flush, T
    // anastomosis) and their tube starts inside the wall.
    for target: Segment.[.M_LAD, .D1, .OM1, .M_RCA, .R_PDA] {
        g := Graft.{kind = .SVG, target_segment = target, target_t = 0.5};
        graft_curve(*c, g, 64, *curve);
        points := aorta_centerline();
        nearest := points[0];
        for points  if length(it - curve[0]) < length(nearest - curve[0])  nearest = it;
        out := normalize(curve[0] - nearest);
        a := angle_deg(curve[2] - curve[0], out);
        check(a < 35, tprint("SVG -> % leaves the aorta square to the wall (% deg off the normal)", segment_short_name(target), a));
    }
    case_add_graft(*c, .{kind = .SVG, target_segment = .OM1, target_t = 0.5});
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_graft_mesh(*c, *m);

    points, radii := aorta_centerline();
    deepest := 0.0;
    for v: m.vertices {
        best := FLOAT32_MAX; r := 0.0;
        for points  if length(v.position - it) < best { best = length(v.position - it); r = radii[it_index]; }
        deepest = min(deepest, best - r);
    }
    check(deepest < -1, tprint("SVG tube starts inside the aortic wall, no cap at the wall (deepest % mm)", deepest));
}
