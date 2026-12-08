// Tests for src/anatomy/: centreline invariants in both dominances, sampling,
// meshes (myocardium, great vessels, coronary tree, stenosis rings, collaterals,
// grafts) and pick capsules (docs/design.md §3, §4, §10).

#import "Hash_Table";

tests_anatomy :: () {
    anatomy_init();
    anatomy_set_dominance(.RIGHT);
    test_topology();
    for d: DOMINANCES {
        test_centerlines(d);
        test_branch_smoothness(d);
    }
    test_dominant_anatomy();
    test_segment_sample();
    test_active_dominance();
    test_myocardium_mesh();
    test_great_vessels_mesh();
    test_coronary_mesh();
    test_coronary_tubes();
    test_mesh_keys();
    test_stenosis_dip();
    test_stenosis_rings();
    test_collaterals();
    test_graft_sources();
    test_graft_curves();
    test_graft_mesh();
    test_pick_capsules();
    test_ostia();
    test_aortic_root();
    test_myocardium_no_folds();
    test_great_vessels_apart();
    for d: DOMINANCES  test_coronary_clearance(d);
    test_graft_shapes();
    anatomy_set_dominance(.RIGHT);
}

#scope_file

DOMINANCES :: Dominance.[.RIGHT, .LEFT];

dominance_case :: (d: Dominance) -> Case {
    c: Case;
    case_set_dominance(*c, d);
    return c;
}

test_topology :: () {
    // The topology itself is tested in test_segments.jai; the trees must mirror it.
    for d: DOMINANCES {
        built := 0;
        for 1..SEGMENT_COUNT - 1 {
            s := cast(Segment) it;
            c := centerline_for(s, d);
            if !check(c != null, tprint("% has a centreline slot", segment_name(s))) continue;
            check(c.built == segment_exists(s, d), tprint("% built in % dominance iff it exists there", segment_name(s), d));
            if c.built built += 1;
            if !c.built  check(c.points.count == 0 && c.length_mm == 0, tprint("unbuilt % has no geometry", segment_name(s)));
            parent, parent_t := segment_parent(s);
            check(c.segment == s, "centerline segment field");
            check(c.parent == parent, tprint("% parent", segment_name(s)));
            check_near(c.parent_t, parent_t, 0.0001, tprint("% parent_t", segment_name(s)));
        }
        check(built == segment_list(d).count, tprint("% dominance builds % segments", d, segment_list(d).count));
    }
    check(centerline(.NONE) == null, "centerline(NONE) is null");
    check(centerline_for(.NONE, .LEFT) == null, "centerline_for(NONE) is null");
}

// Distance (mm) along a centreline from its start to point index i.
arc_to :: (c: *Centerline, i: int) -> float {
    s := 0.0;
    for 1..i  s += length(c.points[it] - c.points[it - 1]);
    return s;
}

test_centerlines :: (d: Dominance) {
    for s: segment_list(d) {
        c := centerline_for(s, d);
        name := tprint("% (%)", segment_name(s), d);
        check(c.points.count >= 16, tprint("% has >= 16 samples", name));
        check(c.radii.count == c.points.count, tprint("% radii count", name));
        check(c.length_mm > 5, tprint("% length > 5 mm", name));

        all_positive := true;
        for c.radii  if !(it > 0) all_positive = false;
        check(all_positive, tprint("% radii > 0", name));

        // Continuity with the parent at parent_t.
        if c.parent != .NONE {
            p := segment_sample_for(c.parent, c.parent_t, d);
            check(length(c.points[0] - p) <= 0.5, tprint("% starts at its parent (gap % mm)", name, length(c.points[0] - p)));
        }

        // Outside the myocardium, and (past the ostium lead-in / branch blend) on the
        // epicardium: the centre at radius + 0.3 mm from the surface.
        outside := true;
        on_surface := true;
        worst := FLOAT32_MAX;
        worst_off := 0.0;
        settle := ifx c.parent == .NONE then 16.0 else 7.0;
        for c.points {
            dist := myocardium_surface_distance(it);
            worst = min(worst, dist);
            if !(dist > 0) outside = false;
            if arc_to(c, it_index) < settle continue;
            off := abs(dist - (c.radii[it_index] + 0.3));
            worst_off = max(worst_off, off);
            if off > 0.4 on_surface = false;
        }
        check(outside, tprint("% points are outside the myocardium (min %)", name, worst));
        check(on_surface, tprint("% lies on the epicardium (worst % mm off radius + gap)", name, worst_off));

        mean := c.length_mm / (c.points.count - 1);
        uniform := true;
        for 1..c.points.count - 1 {
            step := length(c.points[it] - c.points[it - 1]);
            if step < mean * 0.5 || step > mean * 1.5  uniform = false;
        }
        check(uniform, tprint("% samples are roughly uniform", name));
    }

    // Typical radii (§3).
    check_near(centerline_for(.LM, d).radii[0], 2.2, 0.05, "LM radius");
    check(centerline_for(.LAD_PROX, d).radii[0] >= 1.6 && centerline_for(.LAD_PROX, d).radii[0] <= 1.9, "proximal LAD radius");
    check(centerline_for(.OM2, d).radii[0] <= 1.1, "branch radius");

    // Coarse anatomy: LAD anterior, CX on the left, RCA on the right, LAD to the apex.
    lad := segment_sample_for(.LAD_MID, 0.5, d);
    lcx := segment_sample_for(.CX_PROX, 1, d);
    rca := segment_sample_for(.RCA_MID, 0.5, d);
    check(lad.z > 10, "mid LAD lies anterior");
    check(lcx.x > 0, tprint("CX lies on the patient's left (%)", lcx));
    check(rca.x < -20, "RCA lies on the patient's right");
    apex := segment_sample_for(.LAD_DIST, 1, d);
    check(apex.y < -30 && apex.x > 0, "distal LAD reaches the apex (down, left)");
}

// The dominant artery reaches the crux and gives the posterior descending artery;
// the posterolateral branches drop down the inferior wall.
test_dominant_anatomy :: () {
    lad := segment_sample_for(.LAD_MID, 0.5, .RIGHT);
    for pair: struct { d: Dominance; pda: Segment; }.[.{.RIGHT, .PDA}, .{.LEFT, .LPDA}] {
        mid := segment_sample_for(pair.pda, 0.5, pair.d);
        check(mid.z < lad.z - 20, tprint("% lies posterior to the LAD", segment_name(pair.pda)));
        start := segment_sample_for(pair.pda, 0, pair.d);
        end := segment_sample_for(pair.pda, 1, pair.d);
        check(end.y < start.y - 25, tprint("% runs down toward the apex", segment_name(pair.pda)));
        // In the posterior interventricular groove.
        q := model_to_heart(myocardium_project(mid, 0));
        check(abs(groove_field(.IV, q)) < 2.5, tprint("% runs in the posterior IV groove (field %)", segment_name(pair.pda), groove_field(.IV, q)));
    }
    // Both PDAs start at the same crux, from the RCA (right) or the CX (left).
    crux_r := segment_sample_for(.RCA_DIST, 1, .RIGHT);
    crux_l := segment_sample_for(.CX_DIST, 1, .LEFT);
    check(length(crux_r - crux_l) < 10, tprint("RCA (right) and CX (left) both end at the crux (% mm apart)", length(crux_r - crux_l)));

    // Left dominance: a small RCA that ends early, a long dominant CX.
    rca_r := centerline_for(.RCA_DIST, .RIGHT);
    rca_l := centerline_for(.RCA_DIST, .LEFT);
    check(rca_l.length_mm < rca_r.length_mm * 0.75, tprint("non-dominant RCA dist is short (% vs % mm)", rca_l.length_mm, rca_r.length_mm));
    check(centerline_for(.RCA_PROX, .LEFT).radii[0] < centerline_for(.RCA_PROX, .RIGHT).radii[0], "non-dominant RCA is smaller");
    check(centerline_for(.CX_DIST, .LEFT).length_mm > centerline_for(.CX_DIST, .RIGHT).length_mm * 1.8, "dominant CX runs on to the crux");
    check(centerline_for(.CX_PROX, .LEFT).radii[0] > centerline_for(.CX_PROX, .RIGHT).radii[0], "dominant CX is larger");

    // Posterolateral branches run down the inferior / posterior wall.
    for pair: struct { d: Dominance; s: Segment; }.[.{.RIGHT, .RPL1}, .{.RIGHT, .RPL2}, .{.RIGHT, .RPL3},
                                                  .{.LEFT, .LPL1}, .{.LEFT, .LPL2}, .{.LEFT, .LPL3},
                                                  .{.RIGHT, .LPL1}, .{.RIGHT, .LPL2}, .{.RIGHT, .LPL3}] {
        a := segment_sample_for(pair.s, 0, pair.d);
        b := segment_sample_for(pair.s, 1, pair.d);
        apex := segment_sample_for(.LAD_DIST, 1, pair.d);
        check(length(b - apex) < length(a - apex) - 15, tprint("% (%) runs down the wall toward the apex (% -> %)", segment_name(pair.s), pair.d, a, b));
        check(b.z < 0, tprint("% (%) ends on the posterior half", segment_name(pair.s), pair.d));
    }
    // The diagonals (9, 9a, 10, 10a) leave the LAD toward the lateral wall.
    for s: Segment.[.D1, .D1A, .D2, .D2A] {
        a := segment_sample(s, 0);
        b := segment_sample(s, 1);
        check(b.x > a.x + 5, tprint("% fans out toward the patient's left", segment_name(s)));
    }
}

test_segment_sample :: () {
    c := centerline(.LAD_MID);
    p0, t0, r0 := segment_sample(.LAD_MID, 0);
    p1, t1, r1 := segment_sample(.LAD_MID, 1);
    check(length(p0 - c.points[0]) < 0.0001, "t=0 is the first point");
    check(length(p1 - c.points[c.points.count - 1]) < 0.0001, "t=1 is the last point");
    check_near(r0, c.radii[0], 0.0001, "radius at t=0");
    check_near(r1, c.radii[c.radii.count - 1], 0.0001, "radius at t=1");
    check_near(length(t0), 1, 0.001, "tangent is unit length");
    check(dot(t0, p1 - p0) > 0, "tangent points along the vessel");

    pm, _, rm := segment_sample(.LAD_MID, 0.5);
    // Arc-length parameter: the halfway point splits the length evenly.
    first_half := 0.0;
    prev := p0;
    for 1..50 {
        q := segment_sample(.LAD_MID, cast(float) it / 100);
        first_half += length(q - prev);
        prev = q;
    }
    check_near(first_half / c.length_mm, 0.5, 0.02, "t is an arc-length parameter");
    check(rm <= max(r0, r1) && rm >= min(r0, r1), "radius interpolates");

    pc := segment_sample(.LAD_MID, -1);
    check(length(pc - p0) < 0.0001, "t is clamped below 0");
    pc  = segment_sample(.LAD_MID, 2);
    check(length(pc - p1) < 0.0001, "t is clamped above 1");

    pu, _, ru := segment_sample(.NONE, 0.5);
    check(ru == 0, "NONE samples to radius 0");
    _, _, rl := segment_sample_for(.PDA, 0.5, .LEFT);
    check(rl == 0, "a segment the dominance lacks samples to radius 0");
}

// centerline / segment_sample / segment_is_built follow the active dominance, and
// build_coronary_mesh makes the case's dominance active.
test_active_dominance :: () {
    anatomy_set_dominance(.RIGHT);
    check(segment_is_built(.PDA) && !segment_is_built(.LPDA), "right: PDA built, LPDA not");
    c := dominance_case(.LEFT);
    defer case_reset(*c);
    perf: [SEGMENT_COUNT] Perfusion_State;
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_coronary_mesh(*c, perf, *m);
    check(anatomy_dominance() == .LEFT, "build_coronary_mesh activates the case's dominance");
    check(!segment_is_built(.PDA) && segment_is_built(.LPDA), "left: LPDA built, PDA not");
    _, _, r := segment_sample(.LPDA, 0.5);
    check(r > 0, "segment_sample reads the active (left) tree");
    check(length(segment_sample(.CX_DIST, 1) - segment_sample_for(.CX_DIST, 1, .LEFT)) < 0.0001, "active samples match the left tree");
    anatomy_set_dominance(.RIGHT);
    check(length(segment_sample(.CX_DIST, 1) - segment_sample_for(.CX_DIST, 1, .RIGHT)) < 0.0001, "and back to the right tree");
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
    check(triangles >= 120000 && triangles <= 240000, tprint("myocardium triangle count % in 120k..240k", triangles));
    opaque := true;
    for m.vertices  if length(it.color - MYOCARDIUM_COLOR) > 0.0001 || it.color.w < 1  opaque = false;
    check(opaque, "myocardium is flat opaque grey");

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

mesh_centroid :: (m: *Mesh_Data) -> Vector3 {
    sum: Vector3;
    for m.vertices  sum += it.position;
    return sum / cast(float) max(m.vertices.count, 1);
}

test_great_vessels_mesh :: () {
    parts: [GREAT_VESSEL_COUNT] Mesh_Data;
    defer for * parts  mesh_reset(it);
    for * m, i: parts {
        v := cast(Great_Vessel) i;
        build_great_vessel_mesh(v, m);
        name := tprint("%", v);
        check_mesh_basics(m, name);
        grey, lumen, other := 0, 0, 0;
        for m.vertices {
            if      length(it.color - GREAT_VESSEL_COLOR) < 0.0001 grey += 1;
            else if length(it.color - LUMEN_COLOR) < 0.0001        lumen += 1;
            else other += 1;
        }
        check(grey > 0 && other == 0, tprint("% is flat opaque grey", name));
        check(lumen > 0, tprint("% has an open end with a dark lumen", name));
    }

    points, radii := aorta_centerline();
    top := points[0];
    for points  if it.y > top.y  top = it;
    check(top.y > 60, "ascending aorta rises above the base");

    // Arch branches rise above the arch; SVC right of the aorta; IVC below the
    // right atrium; pulmonary veins at the back; the trunk in front of the aorta.
    aorta := *parts[Great_Vessel.AORTA];
    highest := -FLOAT32_MAX;
    for aorta.vertices  highest = max(highest, it.position.y);
    check(highest > top.y + 20, tprint("arch branches rise above the arch (% vs %)", highest, top.y));
    svc := mesh_centroid(*parts[Great_Vessel.SVC]);
    check(svc.x < points[0].x - 5, tprint("SVC lies right of the aortic root (%)", svc));
    ivc := mesh_centroid(*parts[Great_Vessel.IVC]);
    check(ivc.x < 0 && ivc.y < svc.y - 30, tprint("IVC lies low on the right (%)", ivc));
    veins := mesh_centroid(*parts[Great_Vessel.PULMONARY_VEINS]);
    check(veins.z < -30, tprint("pulmonary veins are posterior (%)", veins));
    trunk := mesh_centroid(*parts[Great_Vessel.PULMONARY_ARTERY]);
    check(trunk.x > points[0].x, tprint("pulmonary artery lies left of the aortic root (%)", trunk));
    to_pulmonary := PULMONARY_VALVE - AORTIC_VALVE;
    check(to_pulmonary.x > 5 && to_pulmonary.y > 5 && to_pulmonary.z > 5, tprint("pulmonary valve is anterior, superior and left of the aortic valve (%)", to_pulmonary));
    descending := points[points.count - 1];
    check(descending.z < veins.z - 15 && descending.x > 0, tprint("descending aorta runs behind the left atrium, left of the midline (%)", descending));

    // The lumen of an open end: the bottom faces out of the tube, the inner wall faces the axis.
    m: Mesh_Data;
    defer mesh_reset(*m);
    add_open_end(*m, .{0, 0, 0}, .{0, 1, 0}, .{1, 0, 0}, 5, 16);
    check_mesh_basics(*m, "open end");
    inward := true;
    for m.vertices {
        if length(it.color - LUMEN_COLOR) > 0.0001 continue;
        radial := Vector3.{it.position.x, 0, it.position.z};
        if length(radial) > 1 && dot(it.normal, radial) > 0 && it.normal.y < 0.5  inward = false;
    }
    check(inward, "lumen inner wall faces the axis");
}

// The per-segment tubes put together are exactly build_coronary_mesh's mesh (in
// segment_list order), and an edit rebuilds only the segments it reaches.
tubes_match_full_mesh :: (tubes: *Coronary_Tubes, c: *Case, perf: [] Perfusion_State, overlay: bool) -> bool {
    full: Mesh_Data;
    defer mesh_reset(*full);
    build_coronary_mesh(c, perf, *full, perfusion_overlay = overlay);
    vertex_count, index_count := 0, 0;
    for s: segment_list(c.dominance) {
        tube := *tubes.segments[cast(int) s];
        for tube.mesh.vertices {
            v := full.vertices[vertex_count + it_index];
            if length(v.position - it.position) > 0.00001 || length(v.normal - it.normal) > 0.00001 || length(v.color - it.color) > 0.00001  return false;
        }
        for tube.mesh.indices  if full.indices[index_count + it_index] != it + cast(u32) vertex_count  return false;
        vertex_count += tube.mesh.vertices.count;
        index_count  += tube.mesh.indices.count;
    }
    for s: 1..SEGMENT_COUNT - 1  if !segment_exists(cast(Segment) s, c.dominance) && tubes.segments[s].mesh.vertices.count  return false;
    return vertex_count == full.vertices.count && index_count == full.indices.count;
}

test_coronary_tubes :: () {
    perf: [SEGMENT_COUNT] Perfusion_State;
    tubes: Coronary_Tubes;
    defer coronary_tubes_free(*tubes);
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 70, length_mm = 6});
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.97, severity_pct = 50, length_mm = 8});   // reaches into LAD mid
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.4, severity_pct = 90, length_mm = 5});

    rebuilt := coronary_tubes_update(*tubes, *c, perf);
    check(rebuilt == segment_list(.RIGHT).count, tprint("the first update builds every segment of the dominance (got %)", rebuilt));
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "the tubes are build_coronary_mesh's mesh, per segment");
    check(coronary_tubes_update(*tubes, *c, perf) == 0, "no change, nothing rebuilt");

    // A severity change rebuilds only the lesion's segment.
    c.stenoses[0].severity_pct = 40;
    case_touch(*c);
    rebuilt = coronary_tubes_update(*tubes, *c, perf);
    check(rebuilt == 1 && tubes.segments[cast(int) Segment.LAD_PROX].changed, tprint("a mid-segment severity edit rebuilds LAD prox only (got %)", rebuilt));
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "and the tubes still match the full mesh");

    // A lesion whose dip crosses the seam rebuilds both sides.
    c.stenoses[1].severity_pct = 60;
    case_touch(*c);
    rebuilt = coronary_tubes_update(*tubes, *c, perf);
    check(rebuilt == 2 && tubes.segments[cast(int) Segment.LAD_PROX].changed && tubes.segments[cast(int) Segment.LAD_MID].changed,
          tprint("a lesion at the LAD prox / mid seam rebuilds both (got %)", rebuilt));
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "seam edit: the tubes match the full mesh");

    // Moving a lesion changes the ring parameters, so the segments it continues into
    // follow (their start frame changes); the result is still the full mesh.
    c.stenoses[2].t = 0.6;
    case_touch(*c);
    coronary_tubes_update(*tubes, *c, perf);
    check(tubes.segments[cast(int) Segment.RCA_MID].changed && !tubes.segments[cast(int) Segment.LAD_MID].changed, "moving the RCA mid lesion rebuilds the RCA, not the LAD");
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "move: the tubes match the full mesh");

    // Removing a lesion, the perfusion overlay and the dominance.
    case_remove_stenosis(*c, c.stenoses[2].id);
    coronary_tubes_update(*tubes, *c, perf);
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "remove: the tubes match the full mesh");
    perf[cast(int) Segment.LAD_MID] = .AT_RISK;
    rebuilt = coronary_tubes_update(*tubes, *c, perf, perfusion_overlay = true);
    check(tubes_match_full_mesh(*tubes, *c, perf, true), "overlay: the tubes match the full mesh");
    perf[cast(int) Segment.LAD_MID] = .REPERFUSED;
    rebuilt = coronary_tubes_update(*tubes, *c, perf, perfusion_overlay = true);
    check(rebuilt == 1 && tubes.segments[cast(int) Segment.LAD_MID].changed, tprint("one segment's perfusion state changes, one segment is rebuilt (got %)", rebuilt));
    perf[cast(int) Segment.LAD_MID] = .NORMAL;
    case_set_dominance(*c, .LEFT);
    coronary_tubes_update(*tubes, *c, perf);
    check(tubes_match_full_mesh(*tubes, *c, perf, false) && tubes.segments[cast(int) Segment.PDA].changed,
          "left dominance: the right-only segments are emptied and the tubes match the full mesh");
    case_set_dominance(*c, .RIGHT);
    coronary_tubes_update(*tubes, *c, perf);
    check(tubes_match_full_mesh(*tubes, *c, perf, false), "back to right dominance: the tubes match the full mesh");
    anatomy_set_dominance(.RIGHT);
}

// The per-finding mesh keys change exactly when the mesh would.
test_mesh_keys :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 70, length_mm = 6});
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.62, severity_pct = 50, length_mm = 6});   // its dip overlaps the first ring
    case_add_stenosis(*c, .{segment = .LAD_DIST, t = 0.8, severity_pct = 50, length_mm = 4});    // same vessel, far away
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.4, severity_pct = 90, length_mm = 5});
    before: [..] u64;
    after:  [..] u64;
    defer { array_reset(*before); array_reset(*after); }
    stenosis_ring_keys(*c, *before);
    check(before.count == 4, "one ring key per stenosis");

    c.stenoses[1].severity_pct = 30;
    stenosis_ring_keys(*c, *after);
    check(after[1] != before[1], "an edited stenosis gets a new ring key");
    check(after[0] != before[0], "so does a ring the edited dip reaches into");
    check(after[2] == before[2] && after[3] == before[3], "rings out of its reach keep their keys");

    // Each key matches a real change of the ring mesh.
    m0, m1: Mesh_Data;
    defer { mesh_reset(*m0); mesh_reset(*m1); }
    c.stenoses[1].severity_pct = 50;
    build_stenosis_ring_mesh(*c, *m0, only_id = c.stenoses[0].id);
    c.stenoses[1].severity_pct = 30;
    build_stenosis_ring_mesh(*c, *m1, only_id = c.stenoses[0].id);
    differs := m0.vertices.count != m1.vertices.count;
    for m0.vertices  if !differs && length(it.position - m1.vertices[it_index].position) > 0.00001  differs = true;
    check(differs, "the neighbouring ring's mesh really changes");

    case_set_dominance(*c, .LEFT);
    stenosis_ring_keys(*c, *after);
    check(after[3] != before[3], "the dominance is part of the ring key");
    case_set_dominance(*c, .RIGHT);

    g := Graft.{kind = .SVG, target_segment = .OM1, target_t = 0.5};
    k := graft_mesh_key(*c, g);
    g2 := g;
    g2.target_t = 0.6;
    check(graft_mesh_key(*c, g2) != k, "the graft key follows the anastomosis");
    g2 = g;
    g2.fhir_id = "x";
    check(graft_mesh_key(*c, g2) == k, "the graft key ignores the FHIR id");
    col := Collateral.{from_segment = .LAD_DIST, from_t = 0.4, to_segment = .RCA_MID, to_t = 0.5};
    col2 := col;
    col2.rentrop_grade = 3;
    check(collateral_mesh_key(*c, col2) == collateral_mesh_key(*c, col), "the Rentrop grade doesn't change the collateral mesh");
    col2.to_t = 0.6;
    check(collateral_mesh_key(*c, col2) != collateral_mesh_key(*c, col), "the collateral key follows its ends");
}

test_coronary_mesh :: () {
    perf: [SEGMENT_COUNT] Perfusion_State;
    m: Mesh_Data;
    defer mesh_reset(*m);
    for d: DOMINANCES {
        c := dominance_case(d);
        defer case_reset(*c);

        build_coronary_mesh(*c, perf, *m);
        check_mesh_basics(*m, tprint("coronary mesh (%)", d));
        all_grey := true;
        for m.vertices  if length(it.color - CORONARY_VESSEL_COLOR) > 0.0001  all_grey = false;
        check(all_grey, "vessels are flat grey");

        // Without the overlay the perfusion state doesn't tint anything.
        for * perf  it.* = .AT_RISK;
        build_coronary_mesh(*c, perf, *m);
        all_grey = true;
        for m.vertices  if length(it.color - CORONARY_VESSEL_COLOR) > 0.0001  all_grey = false;
        check(all_grey, "perfusion overlay is off by default");

        // With it: only segments of the dominance are in the mesh. Mark the ones
        // the dominance lacks AT_RISK; nothing violet may appear.
        for * perf  it.* = ifx segment_exists(cast(Segment) it_index, d) then .NORMAL else .AT_RISK;
        build_coronary_mesh(*c, perf, *m, perfusion_overlay = true);
        violet := 0;
        for m.vertices  if length(it.color - CORONARY_AT_RISK_COLOR) < 0.0001  violet += 1;
        check(violet == 0, tprint("no unbuilt segment in the % coronary mesh (% violet vertices)", d, violet));
        perf[cast(int) Segment.LAD_MID] = .AT_RISK;
        perf[cast(int) Segment.RCA_PROX] = .REPERFUSED;
        build_coronary_mesh(*c, perf, *m, perfusion_overlay = true);
        teal := 0;
        violet = 0;
        for m.vertices {
            if length(it.color - CORONARY_AT_RISK_COLOR) < 0.0001    violet += 1;
            if length(it.color - CORONARY_REPERFUSED_COLOR) < 0.0001 teal += 1;
        }
        check(violet > 0 && teal > 0, "the overlay tints at-risk violet and reperfused teal");

        // Missing perf entries count as NORMAL.
        build_coronary_mesh(*c, .[], *m, perfusion_overlay = true);
        check(m.vertices.count > 0 && length(m.vertices[0].color - CORONARY_VESSEL_COLOR) < 0.0001, "empty perf -> NORMAL");
        for * perf  it.* = .NORMAL;
    }
    anatomy_set_dominance(.RIGHT);
    check(length(severity_band_color(.MILD) - severity_band_color(.SEVERE)) > 0.1, "band colours differ");
    check(length(severity_band_color(.MILD) - Vector4.{0x1f / 255.0, 0xa3 / 255.0, 0x5c / 255.0, 1}) < 0.0001, "mild band is #1fa35c");
    check(length(severity_band_color(.MODERATE) - Vector4.{0xf2 / 255.0, 0xa5 / 255.0, 0x16 / 255.0, 1}) < 0.0001, "moderate band is #f2a516");
    check(length(severity_band_color(.SEVERE) - Vector4.{0xe5 / 255.0, 0x35 / 255.0, 0x2b / 255.0, 1}) < 0.0001, "severe band is #e5352b");
}

test_stenosis_dip :: () {
    c: Case;
    defer case_reset(*c);
    _, _, healthy := segment_sample(.RCA_MID, 0.5);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 60, length_mm = 8});
    check_near(stenosed_radius(*c, .RCA_MID, 0.5), healthy * 0.4, 0.001, "dip reaches radius * (1 - pct/100)");
    len := centerline(.RCA_MID).length_mm;
    far := 0.5 + 5 / len;   // 5 mm away, outside the 8 mm window
    _, _, far_healthy := segment_sample(.RCA_MID, far);
    check_near(stenosed_radius(*c, .RCA_MID, far), far_healthy, 0.0001, "no dip outside the window");
    mid := 0.5 + 2 / len;
    r_mid := stenosed_radius(*c, .RCA_MID, mid);
    check(r_mid > healthy * 0.4 && r_mid < healthy, "dip is smooth");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.3, severity_pct = 100});
    check_near(stenosed_radius(*c, .LAD_PROX, 0.3), STENOSIS_MIN_RADIUS, 0.0001, "occlusion keeps a 0.15 mm thread");
    check(stenosed_radius(*c, .LAD_MID, 0.3) > 1, "other segments are untouched");

    // A stenosis at the end of a segment continues smoothly into the next one.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_PROX, t = 1, severity_pct = 50, length_mm = 6});
    _, _, r_seam := segment_sample(.RCA_MID, 0);
    check_near(stenosed_radius(*c, .RCA_MID, 0), r_seam * 0.5, 0.001, "dip spans the segment seam");

    // The dip follows the case's dominance.
    c2 := dominance_case(.LEFT);
    defer case_reset(*c2);
    case_add_stenosis(*c2, .{segment = .LPDA, t = 0.5, severity_pct = 50, length_mm = 6});
    _, _, r_lpda := segment_sample_for(.LPDA, 0.5, .LEFT);
    check_near(stenosed_radius(*c2, .LPDA, 0.5), r_lpda * 0.5, 0.001, "dip on a left-dominance segment");
}

test_stenosis_rings :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    c: Case;
    defer case_reset(*c);
    build_stenosis_ring_mesh(*c, *m);
    check(m.vertices.count == 0, "no stenoses -> no rings");

    Lesion :: struct { segment: Segment; t: float; pct: float; band: Severity_Band; }
    for les: Lesion.[.{.LAD_MID, 0.5, 30, .MILD}, .{.RCA_MID, 0.4, 55, .MODERATE}, .{.OM1, 0.3, 85, .SEVERE}, .{.LAD_PROX, 0.6, 100, .SEVERE}] {
        case_reset(*c);
        id := case_add_stenosis(*c, .{segment = les.segment, t = les.t, severity_pct = les.pct, length_mm = 6});
        build_stenosis_ring_mesh(*c, *m);
        name := tprint("% % ring", segment_name(les.segment), les.pct);
        check_mesh_basics(*m, name);
        color := severity_band_color(les.band);
        same := true;
        for m.vertices  if length(it.color - color) > 0.0001  same = false;
        check(same, tprint("% has the band colour", name));

        // Placed at the lesion: centred on the lesion point, spanning about the
        // lesion length, hugging the narrowed tube.
        p := segment_sample(les.segment, les.t);
        ring_r := stenosed_radius(*c, les.segment, les.t) + STENOSIS_RING_GAP;
        check(length(mesh_centroid(*m) - p) < 1.5, tprint("% sits at the lesion t (centroid % mm off)", name, length(mesh_centroid(*m) - p)));
        reach := 0.0;
        nearest := FLOAT32_MAX;
        for m.vertices {
            reach = max(reach, length(it.position - p));
            nearest = min(nearest, length(it.position - p));
        }
        _, _, healthy := segment_sample(les.segment, les.t);
        check(reach < 3 + STENOSIS_RING_OVERHANG + healthy + 0.6, tprint("% stays within the lesion (% mm)", name, reach));
        check(nearest <= ring_r + 0.05, tprint("% hugs the waist (nearest vertex % mm, ring radius %)", name, nearest, ring_r));
        if les.pct >= 100  check(ring_r < 0.5, tprint("occlusion is a thin thread (radius %)", ring_r));

        // only_id
        build_stenosis_ring_mesh(*c, *m, only_id = id + 1000);
        check(m.vertices.count == 0, "only_id filters rings");
    }

    // A lesion on a segment the dominance lacks has no ring.
    c2 := dominance_case(.LEFT);
    defer case_reset(*c2);
    case_add_stenosis(*c2, .{segment = .PDA, t = 0.5, severity_pct = 80});
    build_stenosis_ring_mesh(*c2, *m);
    check(m.vertices.count == 0, "no ring on a segment missing in the dominance");
    case_add_stenosis(*c2, .{segment = .LPDA, t = 0.5, severity_pct = 80});
    build_stenosis_ring_mesh(*c2, *m);
    check(m.vertices.count > 0, "ring on a left-dominance segment");
}

test_collaterals :: () {
    curve: [..] Vector3;
    defer array_reset(*curve);
    Pair :: struct { d: Dominance; from: Segment; from_t: float; to: Segment; to_t: float; }
    for pair: Pair.[
        .{.RIGHT, .LAD_MID, 0.5, .PDA, 0.6},     // septal-type, around the apex
        .{.RIGHT, .RCA_PROX, 0.5, .LAD_PROX, 0.4},
        .{.RIGHT, .LAD_DIST, 0.7, .PDA, 0.9},
        .{.RIGHT, .OM1, 0.6, .RPL1, 0.6},
        .{.LEFT,  .CX_DIST, 0.5, .LPL2, 0.6},    // the sample's antegrade collateral
        .{.LEFT,  .RCA_MID, 0.5, .LPDA, 0.5},
        .{.LEFT,  .LAD_MID, 0.3, .OM2, 0.5},
    ] {
        c := dominance_case(pair.d);
        defer case_reset(*c);
        col := Collateral.{from_segment = pair.from, from_t = pair.from_t, to_segment = pair.to, to_t = pair.to_t};
        collateral_curve(*c, col, 64, *curve);
        name := tprint("collateral % -> % (%)", segment_name(pair.from), segment_name(pair.to), pair.d);
        if !check(curve.count == 64, tprint("% sample count", name)) continue;
        a := segment_sample_for(pair.from, pair.from_t, pair.d);
        b := segment_sample_for(pair.to, pair.to_t, pair.d);
        check(length(curve[0] - a) < 0.001, tprint("% starts at the donor", name));
        check(length(curve[63] - b) < 0.001, tprint("% ends at the recipient", name));

        // Outside the myocardium by at least its radius, and hugging it.
        worst := FLOAT32_MAX;
        highest := 0.0;
        for i: 1..62 {
            d := myocardium_surface_distance(curve[i]);
            worst = min(worst, d);
            highest = max(highest, d);
        }
        check(worst >= COLLATERAL_RADIUS, tprint("% stays outside the myocardium (min % mm)", name, worst));
        check(highest < COLLATERAL_RADIUS + COLLATERAL_LIFT + 3, tprint("% hugs the epicardium (max % mm)", name, highest));

        // Smooth: no kink between neighbouring chords, roughly even spacing.
        kink := 0.0;
        for i: 2..61  kink = max(kink, angle_deg(curve[i] - curve[i - 2], curve[i + 2] - curve[i]));
        check(kink < 35, tprint("% is smooth (worst turn % deg)", name, kink));
        chord := length(b - a);
        len := 0.0;
        for 1..63  len += length(curve[it] - curve[it - 1]);
        check(len < chord * 2.2 + 10, tprint("% is not a detour (% mm for a % mm chord)", name, len, chord));

        m: Mesh_Data;
        defer mesh_reset(*m);
        case_add_collateral(*c, col);
        build_collateral_mesh(*c, *m);
        check_mesh_basics(*m, name);
        cyan := true;
        for m.vertices  if length(it.color - COLLATERAL_COLOR) > 0.0001  cyan = false;
        check(cyan, tprint("% is cyan", name));
    }

    // Ends on segments the dominance lacks: nothing.
    c := dominance_case(.LEFT);
    defer case_reset(*c);
    col := Collateral.{from_segment = .LAD_MID, from_t = 0.5, to_segment = .PDA, to_t = 0.5};
    collateral_curve(*c, col, 16, *curve);
    check(curve.count == 0, "collateral to a missing segment has no curve");
    case_add_collateral(*c, col);
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_collateral_mesh(*c, *m);
    check(m.vertices.count == 0, "and no mesh");
    id := case_add_collateral(*c, .{from_segment = .CX_DIST, from_t = 0.5, to_segment = .LPL2, to_t = 0.6});
    build_collateral_mesh(*c, *m, only_id = id);
    check(m.vertices.count > 0, "only_id builds that collateral");
    build_collateral_mesh(*c, *m, only_id = id + 1000);
    check(m.vertices.count == 0, "only_id filters collaterals");
    collateral_curve(*c, c.collaterals[1], 1, *curve);
    check(curve.count == 2, "samples < 2 gives 2 points");
}

test_graft_sources :: () {
    lima := default_graft_source(.LIMA);
    rima := default_graft_source(.RIMA);
    check(lima.x > 15 && rima.x < -15, "LIMA left, RIMA right");
    check(lima.z > 20 && rima.z > 20, "mammary sources are anterior");
    check(myocardium_surface_distance(lima) > 10 && myocardium_surface_distance(rima) > 10, "mammary sources are outside the heart");

    Source :: struct { kind: Graft_Kind; configuration: Graft_Configuration; }
    for src: Source.[.{.SVG, .IN_SITU}, .{.RADIAL, .IN_SITU}, .{.LIMA, .FREE}, .{.RIMA, .FREE}] {
        g := Graft.{kind = src.kind, configuration = src.configuration};
        s := graft_source(g);
        points, radii := aorta_centerline();
        best := FLOAT32_MAX;
        best_r := 0.0;
        for points {
            d := length(s - it);
            if d < best { best = d; best_r = radii[it_index]; }
        }
        check(abs(best - best_r) < 1.5, tprint("% source lies on the aortic wall", graft_display_name(g)));
    }

    // A free graft keeps its clicked aortic source; an in situ one ignores a source point.
    p := Vector3.{-20, 50, 10};
    check(graft_source(.{kind = .RIMA, configuration = .FREE, has_source_point = true, source_point = p}) == p, "a free RIMA starts at its source point");
    check(graft_source(.{kind = .RIMA, has_source_point = true, source_point = p}) == rima, "an in situ RIMA starts at the mammary origin");
}

test_graft_curves :: () {
    curve: [..] Vector3;
    defer array_reset(*curve);
    for d: DOMINANCES {
        c := dominance_case(d);
        defer case_reset(*c);
        for kind: Graft_Kind.[.LIMA, .RIMA, .SVG, .RADIAL] {
            for s: segment_list(d) {
                for t: float.[0.2, 0.8] {
                    g := Graft.{kind = kind, target_segment = s, target_t = t};
                    graft_curve(*c, g, 64, *curve);
                    if !check(curve.count == 64, "graft curve sample count") continue;
                    target := segment_sample_for(s, t, d);
                    check(length(curve[0] - graft_source(g)) < 0.001, "curve starts at the source");
                    check(length(curve[63] - target) < 0.001, "curve ends at the anastomosis");
                    outside := true;
                    worst := FLOAT32_MAX;
                    for i: 1..62 {
                        dist := myocardium_surface_distance(curve[i]);
                        worst = min(worst, dist);
                        if !(dist > 0) outside = false;
                    }
                    check(outside, tprint("% -> % @ % (%) stays outside the myocardium (min %)", kind, segment_name(s), t, d, worst));
                }
            }
        }
    }

    // Explicit SVG source is honoured.
    c: Case;
    defer case_reset(*c);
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

    lima := case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.4});
    case_add_graft(*c, .{kind = .SVG, target_segment = .PDA, target_t = 0.5});
    build_graft_mesh(*c, *m);
    check_mesh_basics(*m, "graft mesh");
    cyan, handle, other := 0, 0, 0;
    for m.vertices {
        if      length(it.color - GRAFT_COLOR) < 0.0001        cyan += 1;
        else if length(it.color - GRAFT_HANDLE_COLOR) < 0.0001 handle += 1;
        else other += 1;
    }
    check(cyan > 0 && handle > 0 && other == 0, "conduits are cyan with lighter handles");
    both := m.vertices.count;
    build_graft_mesh(*c, *m, only_id = lima);
    check(m.vertices.count > 0 && m.vertices.count < both, "only_id builds that graft");

    // A graft on a segment the dominance lacks is not drawn.
    case_set_dominance(*c, .LEFT);
    build_graft_mesh(*c, *m);
    check(m.vertices.count > 0 && m.vertices.count < both, "left dominance drops the graft to the PDA");
}

test_pick_capsules :: () {
    caps: [..] Capsule;
    defer array_reset(*caps);
    for d: DOMINANCES {
        c := dominance_case(d);
        defer case_reset(*c);
        collect_pick_capsules(*caps, *c);
        seen: [SEGMENT_COUNT] bool;
        aorta := 0;
        valid := true;
        for caps {
            if it.is_aorta { aorta += 1; continue; }
            seen[cast(int) it.segment] = true;
            if !(it.radius > 0) || it.t0 < 0 || it.t1 > 1 || it.t0 > it.t1  valid = false;
            if !capsule_is_coronary(it)  valid = false;
        }
        check(valid, "capsule radii and t ranges are valid");
        check(aorta > 0, "aorta is pickable");
        for 1..SEGMENT_COUNT - 1 {
            s := cast(Segment) it;
            check(seen[it] == segment_exists(s, d), tprint("% has pick capsules in % dominance iff it exists there", segment_name(s), d));
        }
    }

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

    // Grafts and collaterals get their own capsules, told apart by id.
    c := dominance_case(.LEFT);
    defer case_reset(*c);
    graft_id := case_add_graft(*c, .{kind = .SVG, target_segment = .OM1, target_t = 0.5});
    case_add_graft(*c, .{kind = .SVG, target_segment = .PDA, target_t = 0.5});   // not in left dominance
    col_id := case_add_collateral(*c, .{from_segment = .CX_DIST, from_t = 0.5, to_segment = .LPL2, to_t = 0.6});
    collect_pick_capsules(*caps, *c);
    graft_caps, col_caps, wrong := 0, 0, 0;
    for caps {
        if it.graft_id == graft_id  graft_caps += 1;
        else if it.graft_id != 0    wrong += 1;
        if it.collateral_id == col_id  col_caps += 1;
        if (it.graft_id || it.collateral_id) && (it.segment != .NONE || it.is_aorta || capsule_is_coronary(it))  wrong += 1;
    }
    check(graft_caps > 10 && col_caps > 10 && wrong == 0, tprint("graft and collateral capsules (% / %, % wrong)", graft_caps, col_caps, wrong));

    // A ray at the collateral's middle picks it with CONDUIT, never with CORONARY.
    curve: [..] Vector3;
    defer array_reset(*curve);
    collateral_curve(*c, c.collaterals[0], 32, *curve);
    p := curve[16];
    n := myocardium_surface_normal(p);
    r := Ray.{p + n * 60, -n};
    hit := pick_capsules(r, caps, .CONDUIT);
    check(hit.hit && hit.collateral_id == col_id, "CONDUIT picks the collateral");
    hit = pick_capsules(r, caps, .CORONARY);
    check(!hit.hit || (hit.collateral_id == 0 && hit.graft_id == 0 && hit.segment != .NONE), "CORONARY never returns a conduit");
}

angle_deg :: (a: Vector3, b: Vector3) -> float {
    return acos(clamp(dot(normalize(a), normalize(b)), -1, 1)) * 180 / PI;
}

// Branches peel off their parent tangentially (no kink at the branch point),
// and no vessel has a kink anywhere along its centreline.
test_branch_smoothness :: (d: Dominance) {
    for s: segment_list(d) {
        c := centerline_for(s, d);
        name := tprint("% (%)", segment_name(s), d);
        if c.parent != .NONE {
            _, parent_tangent := segment_sample_for(c.parent, c.parent_t, d);
            take_off := angle_deg(parent_tangent, c.points[1] - c.points[0]);
            limit := 40.0;                                                  // side branches
            if segment_continuation(c.parent) == s  limit = 8;              // same vessel, next segment
            if s == .PDA                            limit = 85;             // turns down the posterior IV groove at the crux
            check(take_off <= limit, tprint("% leaves % within % deg of its tangent (got %)", name, segment_name(c.parent), limit, take_off));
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
    aorta_mesh: Mesh_Data;
    defer mesh_reset(*aorta_mesh);
    build_great_vessel_mesh(.AORTA, *aorta_mesh);
    for d: DOMINANCES  for s: Segment.[.RCA_PROX, .LM] {
        c := centerline_for(s, d);
        name := tprint("% (%)", segment_name(s), d);
        ostium := c.points[0];

        best := FLOAT32_MAX;
        best_s := 0.0;
        cum := 0.0;
        wall := 0.0;
        for i: 0..points.count - 2 {
            a := points[i];
            ab := points[i + 1] - a;
            h := clamp(dot(ostium - a, ab) / dot(ab, ab), 0, 1);
            dist := length(ostium - (a + ab * h));
            if dist < best { best = dist; wall = lerp(radii[i], radii[i + 1], h); best_s = cum + length(ab) * h; }
            cum += length(ab);
        }
        check(abs(best - wall) <= 3, tprint("% ostium is on the aortic wall (% mm from it)", name, best - wall));
        // Deep enough in the aortic wall (sinus flare included) to hide the open start.
        nearest := aorta_mesh.vertices[0];
        for aorta_mesh.vertices  if length_squared(it.position - ostium) < length_squared(nearest.position - ostium)  nearest = it;
        depth := -dot(ostium - nearest.position, nearest.normal);
        check(depth >= c.radii[0], tprint("% ostium is buried % mm in the aortic wall (radius %)", name, depth, c.radii[0]));
        check(best_s < 40, tprint("% ostium is on the aortic root (% mm up the aorta)", name, best_s));
        dist := myocardium_surface_distance(ostium);
        check(dist > 0 && dist <= c.radii[0] + 2, tprint("% ostium is right at the heart surface (% mm off it)", name, dist));

        // Within 12 mm the vessel lies on the epicardium.
        p := segment_sample_for(s, min(12 / c.length_mm, 1), d);
        on := myocardium_surface_distance(p);
        check(on < c.radii[0] + 1.2, tprint("% is on the epicardium 12 mm from the ostium (% mm off)", name, on));
    }
}

// The aortic root ends just under the epicardium instead of running on as a
// buried cylinder.
test_aortic_root :: () {
    m: Mesh_Data;
    defer mesh_reset(*m);
    build_great_vessel_mesh(.AORTA, *m);
    points := aorta_centerline();
    deepest := 0.0;
    for m.vertices {
        if length(it.color - GREAT_VESSEL_COLOR) > 0.0001 continue;
        if it.position.y > points[0].y + 40 continue;   // the root, not the arch branches' buried starts
        deepest = min(deepest, myocardium_surface_distance(it.position));
    }
    check(deepest > -1.5, tprint("aortic root is clipped at the myocardium (deepest vertex % mm inside)", deepest));

    // The sinus flare: just above the junction the wall bulges out.
    dir := Vector3.{0, 0, 1};
    junction := aortic_root_junction_s(dir);
    check(aortic_sinus_flare(0) > 1 && aortic_sinus_flare(20) == 0, "sinus flare fades out above the junction");
    check(junction > -20 && junction < 40, tprint("root junction is found (% mm)", junction));
}

// Where the great vessels show (outside the myocardium), no vessel's wall is inside another.
test_great_vessels_apart :: () {
    parts: [GREAT_VESSEL_COUNT] Mesh_Data;
    defer for * parts  mesh_reset(it);
    for * parts  build_great_vessel_mesh(cast(Great_Vessel) it_index, it);
    for a: 0..GREAT_VESSEL_COUNT - 1  for b: 0..GREAT_VESSEL_COUNT - 1 {
        if a == b continue;
        deepest := 0.0;
        for parts[a].vertices {
            if length(it.color - GREAT_VESSEL_COLOR) > 0.0001 continue;
            if myocardium_surface_distance(it.position) < 0 continue;
            deepest = min(deepest, great_vessel_surface_distance(cast(Great_Vessel) b, it.position));
        }
        check(deepest > -0.2, tprint("% wall stays out of % (% mm deep)", cast(Great_Vessel) a, cast(Great_Vessel) b, deepest));
    }

    // Every open edge of a vein (where its tube meets the atrium) lies under the
    // epicardium, so no gap shows between the tube and the heart. (The arch
    // branches and the pulmonary arteries start inside their parent tube instead.)
    for v: Great_Vessel.[.SVC, .IVC, .PULMONARY_VEINS] {
        m := *parts[v];
        // Vertices are welded by position (caps and rims have their own copies).
        welded := NewArray(m.vertices.count, u32,, temp);
        first: Table(u64, u32);
        defer deinit(*first);
        for m.vertices {
            q := it.position * 100;
            key := ((cast(u64) (cast(s64) floor(q.x + 0.5) + 0x10_0000)) << 42) | ((cast(u64) (cast(s64) floor(q.y + 0.5) + 0x10_0000)) << 21) | cast(u64) (cast(s64) floor(q.z + 0.5) + 0x10_0000);
            found := table_find_pointer(*first, key);
            if found  welded[it_index] = found.*;
            else { welded[it_index] = cast(u32) it_index; table_add(*first, key, cast(u32) it_index); }
        }
        uses: Table(u64, s32);
        defer deinit(*uses);
        i := 0;
        while i < m.indices.count {
            for e: 0..2 {
                a, b := welded[m.indices[i + e]], welded[m.indices[i + (e + 1) % 3]];
                if a == b continue;
                key := ((cast(u64) min(a, b)) << 32) | cast(u64) max(a, b);
                found := table_find_pointer(*uses, key);
                if found  found.* += 1; else table_add(*uses, key, 1);
            }
            i += 3;
        }
        highest := -FLOAT32_MAX;
        for count, key: uses {
            if count != 1 continue;
            for vertex: u32.[cast(u32) (key >> 32), cast(u32) (key & 0xffff_ffff)]  highest = max(highest, myocardium_surface_distance(m.vertices[vertex].position));
        }
        check(highest < 0.1, tprint("% open edges lie under the epicardium (highest % mm)", v, highest));
    }
}

// Coronaries lie clear of the great vessels (but for the ostia, buried in the aortic
// sinus) and of each other away from the branch points.
test_coronary_clearance :: (d: Dominance) {
    segments := segment_list(d);
    junctions: [..] Vector3;
    junctions.allocator = temp;
    for s: segments  array_add(*junctions, centerline_for(s, d).points[0]);

    for s: segments {
        c := centerline_for(s, d);
        for g: 0..GREAT_VESSEL_COUNT - 1 {
            worst := FLOAT32_MAX;
            for p, i: c.points {
                ostium := (s == .LM || s == .RCA_PROX) && g == xx Great_Vessel.AORTA && i < 8;
                if !ostium  worst = min(worst, great_vessel_surface_distance(cast(Great_Vessel) g, p) - c.radii[i]);
            }
            check(worst > 0, tprint("% (%) keeps clear of % (gap % mm)", segment_name(s), d, cast(Great_Vessel) g, worst));
        }
    }

    for sa, ia: segments  for sb, ib: segments {
        if ib <= ia continue;
        A := centerline_for(sa, d);
        B := centerline_for(sb, d);
        worst := FLOAT32_MAX;
        for pa, i: A.points  for pb, j: B.points {
            gap := length(pa - pb) - A.radii[i] - B.radii[j];
            if gap >= worst continue;
            near_junction := false;
            for q: junctions  if length(pa - q) < 10 && length(pb - q) < 10 { near_junction = true; break; }
            if !near_junction  worst = gap;
        }
        check(worst > 0, tprint("% and % (%) do not touch away from a branch point (gap % mm)", segment_name(sa), segment_name(sb), d, worst));
    }
}

// No face is turned against its neighbours' orientation.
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
    for Pair.[.{.LIMA, .LAD_PROX}, .{.LIMA, .LAD_MID}, .{.LIMA, .LAD_DIST}, .{.LIMA, .D1}, .{.LIMA, .D2},
              .{.RIMA, .LAD_PROX}, .{.RIMA, .LAD_MID}, .{.RIMA, .RCA_MID}] {
        for t: float.[0.3, 0.7] {
            g := Graft.{kind = it.kind, target_segment = it.target, target_t = t};
            graft_curve(*c, g, 64, *curve);
            name := tprint("% -> % @ %", it.kind, segment_name(it.target), t);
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
    for target: Segment.[.LAD_MID, .D1, .OM1, .RCA_MID, .PDA] {
        g := Graft.{kind = .SVG, target_segment = target, target_t = 0.5};
        graft_curve(*c, g, 64, *curve);
        points := aorta_centerline();
        nearest := points[0];
        for points  if length(it - curve[0]) < length(nearest - curve[0])  nearest = it;
        out := normalize(curve[0] - nearest);
        a := angle_deg(curve[2] - curve[0], out);
        check(a < 35, tprint("SVG -> % leaves the aorta square to the wall (% deg off the normal)", segment_name(target), a));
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
