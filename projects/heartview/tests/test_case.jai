// Tests for src/case.jai: mutators, revision, ownership, cases_equal, severity bands.

tests_case :: () {
    test_segment_names();
    test_severity_band();
    test_stenosis_mutators();
    test_graft_mutators();
    test_patient_and_reset();
    test_string_ownership();
    test_cases_equal();
}

#scope_file

test_segment_names :: () {
    check(segment_name(.M_LAD) == "Mid LAD", "segment_name M_LAD");
    check(segment_short_name(.M_LAD) == "mLAD", "segment_short_name M_LAD");
    check(segment_name(.P_RCA) == "Proximal RCA", "segment_name P_RCA");
    check(segment_name(.L_PLB) == "L-posterolateral branch", "segment_name L_PLB");
    check(segment_short_name(.RAMUS) == "RI", "segment_short_name RAMUS");
    check(cast(int) Segment.L_PLB == SEGMENT_COUNT - 1, "SEGMENT_COUNT matches the last segment");
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        check(segment_name(s).count > 0 && segment_name(s) != "Unknown", tprint("segment % has a name", it));
        check(segment_short_name(s).count > 0 && segment_short_name(s) != "?", tprint("segment % has a short name", it));
    }
    check(segment_name(cast(Segment) 42) == "Unknown", "out-of-range segment name");
}

test_severity_band :: () {
    check(severity_band(0)    == .MINIMAL,  "0 -> MINIMAL");
    check(severity_band(49.9) == .MINIMAL,  "49.9 -> MINIMAL");
    check(severity_band(50)   == .MODERATE, "50 -> MODERATE");
    check(severity_band(69.9) == .MODERATE, "69.9 -> MODERATE");
    check(severity_band(70)   == .SEVERE,   "70 -> SEVERE");
    check(severity_band(99.9) == .SEVERE,   "99.9 -> SEVERE");
    check(severity_band(100)  == .OCCLUDED, "100 -> OCCLUDED");
    check(SIGNIFICANT_STENOSIS_PCT == 70.0, "significant threshold");
}

test_stenosis_mutators :: () {
    c: Case;
    defer case_reset(*c);

    check(c.next_id == 1 && c.revision == 0, "fresh Case defaults");

    a := case_add_stenosis(*c, .{id = 999, segment = .P_LAD, t = 0.3, severity_pct = 80});
    check(a == 1, "first id is 1, incoming id ignored");
    check(c.revision == 1, "add bumps revision");
    check(c.stenoses.count == 1 && c.stenoses[0].id == a, "stenosis stored");
    check_near(c.stenoses[0].length_mm, 6, msg = "default length_mm");

    b := case_add_stenosis(*c, .{segment = .M_RCA, t = 0.5, severity_pct = 90});
    d := case_add_stenosis(*c, .{segment = .D1, t = 0.2, severity_pct = 40});
    check(b == 2 && d == 3, "ids increase");
    check(c.revision == 3, "revision after three adds");

    found := case_find_stenosis(*c, b);
    check(found != null && found.segment == .M_RCA, "find existing");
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

    s := case_add_stenosis(*c, .{segment = .P_LAD, t = 0.3, severity_pct = 80});
    g1 := case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.4});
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

test_patient_and_reset :: () {
    c: Case;
    case_set_patient(*c, .{fhir_id = "p1", mrn = "HV-0001", family_name = "Test", given_name = "Heart", birth_date = "1960-01-01", gender = "female"});
    check(c.revision == 1, "set_patient bumps revision");
    check(c.patient.mrn == "HV-0001" && c.patient.given_name == "Heart", "patient stored");

    // Setting the patient from its own fields must not read freed memory.
    case_set_patient(*c, c.patient);
    check(c.patient.family_name == "Test" && c.patient.gender == "female", "self-assign keeps values");

    case_add_stenosis(*c, .{segment = .P_LAD, severity_pct = 80, fhir_id = "obs-1"});
    case_add_graft(*c, .{kind = .RIMA, target_segment = .P_RCA});
    before := c.revision;

    case_reset(*c);
    check(c.revision > before, "reset bumps revision");
    check(c.stenoses.count == 0 && c.grafts.count == 0, "reset empties lists");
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
    mrn := copy_string("HV-0001");
    defer free(mrn);

    id := case_add_stenosis(*c, .{segment = .M_LCX, severity_pct = 75, fhir_id = source});
    gid := case_add_graft(*c, .{kind = .RADIAL, target_segment = .OM2, fhir_id = graft_source});
    case_set_patient(*c, .{mrn = mrn});

    source.data[0] = #char "X";
    graft_source.data[0] = #char "X";
    mrn.data[0] = #char "X";

    s := case_find_stenosis(*c, id);
    check(s != null && s.fhir_id == "obs-123", "stenosis fhir_id is a copy");
    check(s != null && s.fhir_id.data != source.data, "stenosis fhir_id has its own memory");
    g := case_find_graft(*c, gid);
    check(g != null && g.fhir_id == "sr-9", "graft fhir_id is a copy");
    check(c.patient.mrn == "HV-0001", "patient strings are copies");
}

make_sample :: (c: *Case) {
    case_set_patient(c, .{fhir_id = "p1", mrn = "HV-0001", family_name = "Test", given_name = "Heart", birth_date = "1960-01-01", gender = "male"});
    case_add_stenosis(c, .{segment = .P_LAD, t = 0.3, severity_pct = 80, length_mm = 8, fhir_id = "obs-1"});
    case_add_stenosis(c, .{segment = .M_RCA, t = 0.5, severity_pct = 90});
    case_add_graft(c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.4});
    case_add_graft(c, .{kind = .SVG, has_source_point = true, source_point = .{10, 20, 30}, target_segment = .OM1, target_t = 0.6, fhir_id = "sr-1"});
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
    for * b.stenoses  it.id += 100;
    for * b.grafts    it.id += 100;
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

        b.stenoses[0].segment = .M_LAD;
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
    for a.grafts  case_add_graft(*d, it);
    check(!cases_equal(*a, *d), "stenosis order matters");

    // Different counts.
    e: Case;
    defer case_reset(*e);
    make_sample(*e);
    case_remove_graft(*e, e.grafts[1].id);
    check(!cases_equal(*a, *e), "graft count differs");
    check(!cases_equal(*e, *a), "graft count differs (swapped)");
}
