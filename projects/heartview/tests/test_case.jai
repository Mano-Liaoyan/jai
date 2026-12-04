// Tests for src/case.jai: mutators (stenoses, grafts, collaterals, dominance),
// revision, ownership, cases_equal, severity bands.

tests_case :: () {
    test_segment_names();
    test_severity_band();
    test_dominance();
    test_stenosis_mutators();
    test_graft_mutators();
    test_collateral_mutators();
    test_patient_and_reset();
    test_string_ownership();
    test_cases_equal();
    test_graft_names();
    test_stenosis_storage();
}

#scope_file

test_segment_names :: () {
    // Names and codes in detail live in test_segments.jai; this is the Case-facing smoke test.
    check(segment_name(.LAD_MID) == "LAD mid", "segment_name LAD_MID");
    check(segment_code(.LAD_MID) == "7", "segment_code LAD_MID");
    check(segment_name(cast(Segment) 42) == "Unknown", "out-of-range segment name");
}

test_severity_band :: () {
    check(severity_band(0)    == .MILD,     "0 -> MILD");
    check(severity_band(39.9) == .MILD,     "39.9 -> MILD");
    check(severity_band(40)   == .MODERATE, "40 -> MODERATE");
    check(severity_band(69.9) == .MODERATE, "69.9 -> MODERATE");
    check(severity_band(70)   == .SEVERE,   "70 -> SEVERE");
    check(severity_band(99.9) == .SEVERE,   "99.9 -> SEVERE");
    check(severity_band(100)  == .SEVERE,   "100 -> SEVERE");
    check(!is_occluded(99.9) && is_occluded(100), "is_occluded only at 100");
    check(SIGNIFICANT_STENOSIS_PCT == 70.0, "significant threshold");
}

test_dominance :: () {
    c: Case;
    defer case_reset(*c);
    check(c.dominance == .RIGHT, "a fresh Case is right-dominant");
    case_set_dominance(*c, .LEFT);
    check(c.dominance == .LEFT && c.revision == 1, "set_dominance stores and bumps revision");
    case_add_stenosis(*c, .{segment = .PDA, severity_pct = 80});
    case_set_dominance(*c, .RIGHT);
    case_set_dominance(*c, .LEFT);
    check(c.stenoses.count == 1, "switching dominance keeps findings");
    case_reset(*c);
    check(c.dominance == .RIGHT, "reset restores right dominance");
}

test_stenosis_mutators :: () {
    c: Case;
    defer case_reset(*c);

    check(c.next_id == 1 && c.revision == 0, "fresh Case defaults");

    a := case_add_stenosis(*c, .{id = 999, segment = .LAD_PROX, t = 0.3, severity_pct = 80});
    check(a == 1, "first id is 1, incoming id ignored");
    check(c.revision == 1, "add bumps revision");
    check(c.stenoses.count == 1 && c.stenoses[0].id == a, "stenosis stored");
    check_near(c.stenoses[0].length_mm, 6, msg = "default length_mm");

    b := case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 90});
    d := case_add_stenosis(*c, .{segment = .D1, t = 0.2, severity_pct = 40});
    check(b == 2 && d == 3, "ids increase");
    check(c.revision == 3, "revision after three adds");

    found := case_find_stenosis(*c, b);
    check(found != null && found.segment == .RCA_MID, "find existing");
    if found {
        found.severity_pct = 95;
        case_touch(*c);
    }
    check(c.revision == 4, "touch bumps revision");
    check_near(c.stenoses[1].severity_pct, 95, msg = "edit through find pointer");

    check(case_find_stenosis(*c, 77) == null, "find missing returns null");
    check(!case_remove_stenosis(*c, 77), "remove missing returns false");
    check(c.revision == 4, "failed remove does not bump revision");

    check(case_remove_stenosis(*c, a), "remove existing");
    check(c.revision == 5, "remove bumps revision");
    check(c.stenoses.count == 2, "count after remove");
    check(c.stenoses[0].id == b && c.stenoses[1].id == d, "remove keeps order");
    check(case_find_stenosis(*c, a) == null, "removed stenosis is gone");
    check(!case_remove_stenosis(*c, a), "second remove fails");

    e := case_add_stenosis(*c, .{segment = .LM, severity_pct = 30});
    check(e == 4, "ids are never reused");
}

test_graft_mutators :: () {
    c: Case;
    defer case_reset(*c);

    s := case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.3, severity_pct = 80});
    g1 := case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.4});
    g2 := case_add_graft(*c, .{kind = .SVG, has_source_point = true, source_point = .{1, 2, 3}, target_segment = .OM1, target_t = 0.5});
    check(s == 1 && g1 == 2 && g2 == 3, "stenoses and grafts share the id counter");
    check(c.revision == 3, "graft add bumps revision");

    found := case_find_graft(*c, g2);
    check(found != null && found.kind == .SVG && found.has_source_point, "find existing graft");
    check(case_find_graft(*c, 99) == null, "find missing graft returns null");
    check(case_find_graft(*c, s) == null, "a stenosis id is not a graft id");
    check(!case_remove_graft(*c, 99), "remove missing graft returns false");
    check(c.revision == 3, "failed graft remove does not bump revision");

    check(case_remove_graft(*c, g1), "remove existing graft");
    check(c.revision == 4, "graft remove bumps revision");
    check(c.grafts.count == 1 && c.grafts[0].id == g2, "remaining graft");
}

test_collateral_mutators :: () {
    c: Case;
    defer case_reset(*c);

    k: Collateral;
    check(k.rentrop_grade == -1 && k.flow == .ANTEGRADE, "Collateral defaults: not graded");

    s  := case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 100});
    k1 := case_add_collateral(*c, .{id = 77, from_segment = .LAD_DIST, from_t = 0.6, to_segment = .PDA, to_t = 0.5,
                                    flow = .RETROGRADE, rentrop_grade = 2, fhir_id = "col-1"});
    k2 := case_add_collateral(*c, .{from_segment = .CX_DIST, from_t = 0.9, to_segment = .LPL2, to_t = 0.2, flow = .ANTEGRADE});
    check(s == 1 && k1 == 2 && k2 == 3, "collaterals share the id counter, incoming id ignored");
    check(c.revision == 3, "collateral add bumps revision");
    check(c.collaterals.count == 2, "collaterals stored");

    found := case_find_collateral(*c, k1);
    check(found != null && found.to_segment == .PDA && found.rentrop_grade == 2 && found.fhir_id == "col-1", "find existing collateral");
    if found {
        found.rentrop_grade = 3;
        case_touch(*c);
    }
    check(c.collaterals[0].rentrop_grade == 3 && c.revision == 4, "edit through find pointer");
    check(case_find_collateral(*c, 99) == null, "find missing collateral returns null");
    check(case_find_collateral(*c, s) == null, "a stenosis id is not a collateral id");
    check(!case_remove_collateral(*c, 99), "remove missing collateral returns false");
    check(c.revision == 4, "failed collateral remove does not bump revision");

    check(case_remove_collateral(*c, k1), "remove existing collateral");
    check(c.revision == 5, "collateral remove bumps revision");
    check(c.collaterals.count == 1 && c.collaterals[0].id == k2, "remaining collateral");

    case_reset(*c);
    check(c.collaterals.count == 0, "reset empties collaterals");
}

test_patient_and_reset :: () {
    c: Case;
    case_set_patient(*c, .{fhir_id = "p1", mrn = "HV-0001", family_name = "Test", given_name = "Heart", birth_date = "1960-01-01", gender = "female"});
    check(c.revision == 1, "set_patient bumps revision");
    check(c.patient.mrn == "HV-0001" && c.patient.given_name == "Heart", "patient stored");

    // Setting the patient from its own fields must not read freed memory.
    case_set_patient(*c, c.patient);
    check(c.patient.family_name == "Test" && c.patient.gender == "female", "self-assign keeps values");

    case_add_stenosis(*c, .{segment = .LAD_PROX, severity_pct = 80, fhir_id = "obs-1"});
    case_add_graft(*c, .{kind = .RIMA, target_segment = .RCA_PROX});
    case_add_collateral(*c, .{from_segment = .LAD_DIST, to_segment = .PDA, fhir_id = "col-1"});
    case_set_dominance(*c, .LEFT);
    before := c.revision;

    case_reset(*c);
    check(c.revision > before, "reset bumps revision");
    check(c.stenoses.count == 0 && c.grafts.count == 0 && c.collaterals.count == 0, "reset empties lists");
    check(c.dominance == .RIGHT, "reset restores right dominance");
    check(c.patient.mrn == "" && c.patient.fhir_id == "", "reset clears patient");
    check(c.next_id == 1, "reset restarts ids");
    check(case_add_stenosis(*c, .{segment = .LM}) == 1, "ids restart at 1");
    case_reset(*c);
}

test_string_ownership :: () {
    c: Case;
    defer case_reset(*c);

    source := copy_string("obs-123");
    defer free(source);
    graft_source := copy_string("sr-9");
    defer free(graft_source);
    collateral_source := copy_string("col-5");
    defer free(collateral_source);
    mrn := copy_string("HV-0001");
    defer free(mrn);

    id  := case_add_stenosis(*c, .{segment = .CX_DIST, severity_pct = 75, fhir_id = source});
    gid := case_add_graft(*c, .{kind = .RADIAL, target_segment = .OM2, fhir_id = graft_source});
    kid := case_add_collateral(*c, .{from_segment = .LAD_DIST, to_segment = .PDA, fhir_id = collateral_source});
    case_set_patient(*c, .{mrn = mrn});

    source.data[0] = #char "X";
    graft_source.data[0] = #char "X";
    collateral_source.data[0] = #char "X";
    mrn.data[0] = #char "X";

    s := case_find_stenosis(*c, id);
    check(s != null && s.fhir_id == "obs-123", "stenosis fhir_id is a copy");
    check(s != null && s.fhir_id.data != source.data, "stenosis fhir_id has its own memory");
    g := case_find_graft(*c, gid);
    check(g != null && g.fhir_id == "sr-9", "graft fhir_id is a copy");
    k := case_find_collateral(*c, kid);
    check(k != null && k.fhir_id == "col-5", "collateral fhir_id is a copy");
    check(c.patient.mrn == "HV-0001", "patient strings are copies");
}

make_sample :: (c: *Case) {
    case_set_patient(c, .{fhir_id = "p1", mrn = "HV-0001", family_name = "Test", given_name = "Heart", birth_date = "1960-01-01", gender = "male"});
    case_add_stenosis(c, .{segment = .LAD_PROX, t = 0.3, severity_pct = 80, length_mm = 8, fhir_id = "obs-1"});
    case_add_stenosis(c, .{segment = .RCA_MID, t = 0.5, severity_pct = 90});
    case_add_graft(c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.4});
    case_add_graft(c, .{kind = .SVG, has_source_point = true, source_point = .{10, 20, 30}, target_segment = .OM1, target_t = 0.6, fhir_id = "sr-1"});
    case_add_collateral(c, .{from_segment = .LAD_DIST, from_t = 0.7, to_segment = .PDA, to_t = 0.4, flow = .RETROGRADE, rentrop_grade = 2, fhir_id = "col-1"});
}

test_cases_equal :: () {
    a, b: Case;
    defer case_reset(*a);
    defer case_reset(*b);

    check(cases_equal(*a, *b), "empty cases are equal");

    make_sample(*a);
    make_sample(*b);
    check(cases_equal(*a, *b), "same content is equal");
    check(cases_equal(*a, *a), "a case equals itself");

    // ids, next_id and revision are ignored.
    for * b.stenoses    it.id += 100;
    for * b.grafts      it.id += 100;
    for * b.collaterals it.id += 100;
    b.next_id  = 500;
    b.revision = 12345;
    check(cases_equal(*a, *b), "ids/next_id/revision ignored");

    // Float tolerance is 1e-3.
    b.stenoses[0].t += 0.0005;
    check(cases_equal(*a, *b), "difference within eps is equal");
    b.stenoses[0].t += 0.01;
    check(!cases_equal(*a, *b), "difference beyond eps is unequal");
    b.stenoses[0].t = a.stenoses[0].t;
    check(cases_equal(*a, *b), "restored");

    // source_point only matters when has_source_point is set.
    b.grafts[0].source_point = .{5, 5, 5};
    check(cases_equal(*a, *b), "source_point ignored without has_source_point");
    b.grafts[1].source_point.y += 1;
    check(!cases_equal(*a, *b), "source_point compared with has_source_point");
    b.grafts[1].source_point.y = a.grafts[1].source_point.y;

    // Each field matters.
    {
        b.stenoses[1].severity_pct = 70;
        check(!cases_equal(*a, *b), "severity differs");
        b.stenoses[1].severity_pct = a.stenoses[1].severity_pct;

        b.stenoses[0].segment = .LAD_MID;
        check(!cases_equal(*a, *b), "segment differs");
        b.stenoses[0].segment = a.stenoses[0].segment;

        b.stenoses[0].length_mm = 6;
        check(!cases_equal(*a, *b), "length differs");
        b.stenoses[0].length_mm = a.stenoses[0].length_mm;

        b.grafts[0].kind = .RIMA;
        check(!cases_equal(*a, *b), "graft kind differs");
        b.grafts[0].kind = a.grafts[0].kind;

        b.grafts[0].target_t = 0.9;
        check(!cases_equal(*a, *b), "graft target_t differs");
        b.grafts[0].target_t = a.grafts[0].target_t;

        // The configuration matters for LIMA / RIMA only.
        lima := ifx a.grafts[0].kind == .LIMA then 0 else 1;
        svg  := 1 - lima;
        b.grafts[lima].configuration = .FREE;
        check(!cases_equal(*a, *b), "LIMA configuration differs");
        b.grafts[lima].configuration = a.grafts[lima].configuration;
        b.grafts[svg].configuration = .FREE;
        check(cases_equal(*a, *b), "an SVG's configuration is ignored");
        b.grafts[svg].configuration = a.grafts[svg].configuration;

        b.dominance = .LEFT;
        check(!cases_equal(*a, *b), "dominance differs");
        b.dominance = a.dominance;

        k  := *b.collaterals[0];
        ka := a.collaterals[0];
        k.from_segment = .LAD_MID;
        check(!cases_equal(*a, *b), "collateral from_segment differs");
        k.from_segment = ka.from_segment;
        k.from_t += 0.0005;
        check(cases_equal(*a, *b), "collateral from_t within eps");
        k.from_t += 0.01;
        check(!cases_equal(*a, *b), "collateral from_t differs");
        k.from_t = ka.from_t;
        k.to_segment = .RPL;
        check(!cases_equal(*a, *b), "collateral to_segment differs");
        k.to_segment = ka.to_segment;
        k.to_t = 0.9;
        check(!cases_equal(*a, *b), "collateral to_t differs");
        k.to_t = ka.to_t;
        k.flow = .ANTEGRADE;
        check(!cases_equal(*a, *b), "collateral flow differs");
        k.flow = ka.flow;
        k.rentrop_grade = -1;
        check(!cases_equal(*a, *b), "collateral grade differs");
        k.rentrop_grade = ka.rentrop_grade;
        old_id := k.fhir_id;
        k.fhir_id = "col-2";
        check(!cases_equal(*a, *b), "collateral fhir_id differs");
        k.fhir_id = old_id;

        check(cases_equal(*a, *b), "all restored");
    }

    // Strings are compared by content.
    c: Case;
    defer case_reset(*c);
    make_sample(*c);
    case_set_patient(*c, .{fhir_id = "p1", mrn = "HV-0002", family_name = "Test", given_name = "Heart", birth_date = "1960-01-01", gender = "male"});
    check(!cases_equal(*a, *c), "patient mrn differs");

    // Ordered lists: same items in a different order are unequal.
    d: Case;
    defer case_reset(*d);
    case_set_patient(*d, a.patient);
    case_add_stenosis(*d, a.stenoses[1]);
    case_add_stenosis(*d, a.stenoses[0]);
    for a.grafts       case_add_graft(*d, it);
    for a.collaterals  case_add_collateral(*d, it);
    check(!cases_equal(*a, *d), "stenosis order matters");

    // Different counts.
    e: Case;
    defer case_reset(*e);
    make_sample(*e);
    case_remove_graft(*e, e.grafts[1].id);
    check(!cases_equal(*a, *e), "graft count differs");
    check(!cases_equal(*e, *a), "graft count differs (swapped)");

    f: Case;
    defer case_reset(*f);
    make_sample(*f);
    case_remove_collateral(*f, f.collaterals[0].id);
    check(!cases_equal(*a, *f), "collateral count differs");
    check(!cases_equal(*f, *a), "collateral count differs (swapped)");
}

test_graft_names :: () {
    check(graft_display_name(.{kind = .RIMA}) == "RIMA", "in situ RIMA");
    check(graft_display_name(.{kind = .RIMA, configuration = .FREE}) == "Free RIMA", "Free RIMA");
    check(graft_display_name(.{kind = .SVG, configuration = .FREE}) == "SVG", "an SVG is never called free");
    check(!graft_is_aortic(.{kind = .LIMA}) && graft_is_aortic(.{kind = .LIMA, configuration = .FREE}), "a free LIMA is aortic, an in situ one is not");
    check(graft_is_aortic(.{kind = .SVG}) && graft_is_aortic(.{kind = .RADIAL}), "SVG and RADIAL are aorto-coronary");
}

// Severity is stored in whole percent; the length stays within the stenosis range.
test_stenosis_storage :: () {
    c: Case;
    defer case_reset(*c);
    id := case_add_stenosis(*c, .{segment = .LAD_MID, t = 0.5, severity_pct = 69.6, length_mm = 100});
    s := case_find_stenosis(*c, id);
    check(s.severity_pct == 70 && severity_band(s.severity_pct) == .SEVERE, "69.6 % is stored as 70 % (severe)");
    check(s.length_mm == STENOSIS_LENGTH_MAX_MM, "length clamped to the maximum");
    check(severity_quantize(99.5) == 100 && is_occluded(severity_quantize(99.5)), "99.5 % rounds to an occlusion");
    check(severity_quantize(-3) == 0 && severity_quantize(140) == 100, "clamped to 0..100");
}
