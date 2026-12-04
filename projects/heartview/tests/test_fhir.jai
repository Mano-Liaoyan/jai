// Tests for src/fhir/import.jai and export.jai: the sample bundles, export ->
// import round trips (string and file, collaterals and dominance included),
// reference resolution and every import robustness rule in docs/design.md §8
// and §4.

#import "String";

tests_fhir :: () {
    test_import_sample();
    test_import_left_dominant_sample();
    test_round_trip_string();
    test_round_trip_left_dominant();
    test_round_trip_file();
    test_export_shape();
    test_references();
    test_unknown_resources();
    test_non_stenosis_observation();
    test_rejected_segments();
    test_dominance_import();
    test_wrong_dominance_warnings();
    test_collateral_robustness();
    test_severity_clamp();
    test_missing_position();
    test_graft_robustness();
    test_import_ranges();
    test_bundle_types();
    test_failures_leave_case_untouched();
}

#scope_file

SAMPLE_PATH      :: "samples/patient_3vd.json";
LEFT_SAMPLE_PATH :: "samples/patient_left_dominant.json";

sample_path :: () -> string {
    return tprint("%1%2", TEST_PROJECT_DIR, SAMPLE_PATH);
}

left_sample_path :: () -> string {
    return tprint("%1%2", TEST_PROJECT_DIR, LEFT_SAMPLE_PATH);
}

// ---- Bundle text builders for the robustness tests ----

PATIENT_ENTRY :: #string END
    {"fullUrl": "urn:uuid:00000000-0000-4000-8000-000000000001",
     "resource": {"resourceType": "Patient", "id": "p1", "identifier": [{"value": "HV-T"}],
                  "name": [{"family": "Test", "given": ["Robust"]}]}}
END

// With a right-dominance Observation unless dominance is "" (it references
// Patient/p1, so leave it out when with_patient is false).
bundle :: (entries: .. string, type := "collection", with_patient := true, dominance := "right") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    print_to_builder(*builder, "{\"resourceType\": \"Bundle\", \"type\": \"%\", \"entry\": [\n", type);
    first := true;
    if with_patient {
        append(*builder, PATIENT_ENTRY);
        first = false;
    }
    if dominance.count {
        if !first append(*builder, ",\n");
        print_to_builder(*builder, "    {\"resource\": %}", dominance_observation(dominance));
        first = false;
    }
    for entries {
        if !first append(*builder, ",\n");
        print_to_builder(*builder, "    {\"resource\": %}", it);
        first = false;
    }
    append(*builder, "\n]}\n");
    return builder_to_string(*builder,, temp);
}

// An Observation; empty strings leave the corresponding element out.
observation :: (segment := "7", severity := "75", position := "0.25", length := "5", code := "coronary-stenosis",
                subject := "Patient/p1", id := "") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    append(*builder, "{\"resourceType\": \"Observation\", \"status\": \"final\"");
    if id.count print_to_builder(*builder, ", \"id\": \"%\"", id);
    print_to_builder(*builder, ", \"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_FINDING, code);
    if subject.count  print_to_builder(*builder, ", \"subject\": {\"reference\": \"%\"}", subject);
    if segment.count  print_to_builder(*builder, ", \"bodySite\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_SEGMENT, segment);
    if severity.count print_to_builder(*builder, ", \"valueQuantity\": {\"value\": %1, \"unit\": \"%3\", \"system\": \"%2\", \"code\": \"%3\"}", severity, FHIR_UCUM, "%");
    append(*builder, ", \"component\": [");
    if length.count {
        print_to_builder(*builder, "{\"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"stenosis-length\"}]}, \"valueQuantity\": {\"value\": %, \"code\": \"mm\"}}", FHIR_CS_FINDING, length);
    }
    if position.count {
        if length.count append(*builder, ", ");
        print_to_builder(*builder, "{\"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"segment-position\"}]}, \"valueQuantity\": {\"value\": %, \"code\": \"1\"}}", FHIR_CS_FINDING, position);
    }
    append(*builder, "]}");
    return builder_to_string(*builder,, temp);
}

dominance_observation :: (value := "right", subject := "Patient/p1", id := "") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    append(*builder, "{\"resourceType\": \"Observation\", \"status\": \"final\"");
    if id.count print_to_builder(*builder, ", \"id\": \"%\"", id);
    print_to_builder(*builder, ", \"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"coronary-dominance\"}]}", FHIR_CS_FINDING);
    if subject.count print_to_builder(*builder, ", \"subject\": {\"reference\": \"%\"}", subject);
    if value.count   print_to_builder(*builder, ", \"valueCodeableConcept\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_DOMINANCE, value);
    append(*builder, "}");
    return builder_to_string(*builder,, temp);
}

// A collateral Observation; empty strings leave the corresponding component out.
collateral_observation :: (from := "7", from_t := "0.5", to := "4", to_t := "0.6", flow := "retrograde", grade := "2", id := "") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    append(*builder, "{\"resourceType\": \"Observation\", \"status\": \"final\"");
    if id.count print_to_builder(*builder, ", \"id\": \"%\"", id);
    print_to_builder(*builder, ", \"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"coronary-collateral\"}]}", FHIR_CS_FINDING);
    append(*builder, ", \"subject\": {\"reference\": \"Patient/p1\"}, \"component\": [");
    parts: [..] string;
    parts.allocator = temp;
    component :: (parts: *[..] string, code: string, value: string) {
        array_add(parts, tprint("{\"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}, %}", FHIR_CS_FINDING, code, value));
    }
    if from.count   component(*parts, "collateral-from", tprint("\"valueCodeableConcept\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_SEGMENT, from));
    if from_t.count component(*parts, "collateral-from-position", tprint("\"valueQuantity\": {\"value\": %, \"code\": \"1\"}", from_t));
    if to.count     component(*parts, "collateral-to", tprint("\"valueCodeableConcept\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_SEGMENT, to));
    if to_t.count   component(*parts, "collateral-to-position", tprint("\"valueQuantity\": {\"value\": %, \"code\": \"1\"}", to_t));
    if flow.count   component(*parts, "collateral-flow", tprint("\"valueCodeableConcept\": {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_COLLATERAL_FLOW, flow));
    if grade.count  component(*parts, "rentrop-grade", tprint("\"valueInteger\": %", grade));
    append(*builder, join(..parts, ", ",, temp));
    append(*builder, "]}");
    return builder_to_string(*builder,, temp);
}

service_request :: (kind := "SVG", segment := "7", target_t := "0.6", source := "1,2,3", configuration := "") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    append(*builder, "{\"resourceType\": \"ServiceRequest\", \"status\": \"draft\", \"intent\": \"plan\", \"extension\": [");
    if target_t.count print_to_builder(*builder, "{\"url\": \"%\", \"valueDecimal\": %}", FHIR_EXT_TARGET_T, target_t);
    if source.count {
        if target_t.count append(*builder, ", ");
        print_to_builder(*builder, "{\"url\": \"%\", \"valueString\": \"%\"}", FHIR_EXT_SOURCE, source);
    }
    print_to_builder(*builder, "], \"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"cabg-graft\"}]}", FHIR_CS_FINDING);
    if kind.count {
        print_to_builder(*builder, ", \"orderDetail\": [{\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_GRAFT, kind);
        if configuration.count  print_to_builder(*builder, ", {\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}", FHIR_CS_GRAFT_CONFIGURATION, configuration);
        append(*builder, "]");
    }
    print_to_builder(*builder, ", \"subject\": {\"reference\": \"Patient/p1\"}, \"bodySite\": [{\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}]}", FHIR_CS_SEGMENT, segment);
    return builder_to_string(*builder,, temp);
}

import_text :: (text: string, c: *Case, loc := #caller_location) -> Import_Result {
    r := fhir_import_string(text, c);
    if !r.ok {
        for r.errors print("    import error: %\n", it);
    }
    check(r.ok && r.errors.count == 0, "import should succeed", loc);
    return r;
}

has_warning :: (r: *Import_Result, fragment: string) -> bool {
    for r.warnings  if contains(it, fragment)  return true;
    return false;
}

// ---- Tests ----

test_import_sample :: () {
    c: Case;
    r := fhir_import_file(sample_path(), *c);
    defer { import_result_free(*r); case_reset(*c); }

    for r.errors print("    sample error: %\n", it);
    for r.warnings print("    sample warning: %\n", it);
    check(r.ok, "sample imports");
    check(r.errors.count == 0, "sample: no errors");
    check(r.warnings.count == 0, "sample: no warnings");
    check(r.skipped_resources == 1, tprint("sample: one skipped resource (the Encounter), got %", r.skipped_resources));

    p := c.patient;
    check(p.fhir_id == "hv-patient-0001", "patient id");
    check(p.mrn == "HV-0001", "patient MRN");
    check(p.family_name == "Test" && p.given_name == "Heart", "patient name");
    check(p.birth_date == "1958-04-12", "patient birth date");
    check(p.gender == "male", "patient gender");

    check(c.dominance == .RIGHT, "sample is right-dominant");
    check(c.grafts.count == 0, "sample has no grafts");
    check(c.collaterals.count == 1, tprint("sample: 1 collateral, got %", c.collaterals.count));
    if c.collaterals.count == 1 {
        k := c.collaterals[0];
        check(k.from_segment == .LAD_MID && k.to_segment == .PDA, "septal collateral LAD mid -> PDA");
        check_near(k.from_t, 0.5, 0.001, "collateral donor position");
        check_near(k.to_t, 0.5, 0.001, "collateral recipient position");
        check(k.flow == .RETROGRADE && k.rentrop_grade == 2, "retrograde, Rentrop 2");
        check(k.fhir_id == "hv-col-septal" && k.id != 0, "collateral ids");
    }
    check(c.stenoses.count == 4, tprint("sample: 4 stenoses, got %", c.stenoses.count));
    if c.stenoses.count != 4 return;

    Expected :: struct { segment: Segment; pct: float; t: float; length: float; id: string; }
    expected := Expected.[
        .{.LAD_PROX, 80, 0.4,  8,   "hv-sten-plad"},
        .{.CX_DIST,  75, 0.35, 6,   "hv-sten-cxdist"},
        .{.RCA_MID,  90, 0.5,  10,  "hv-sten-mrca"},
        .{.D1,       40, 0.3,  4.5, "hv-sten-d1"},
    ];
    for expected {
        s := c.stenoses[it_index];
        check(s.segment == it.segment, tprint("stenosis % segment (got %)", it_index, s.segment));
        check_near(s.severity_pct, it.pct, 0.001, tprint("stenosis % severity", it_index));
        check_near(s.t, it.t, 0.001, tprint("stenosis % position", it_index));
        check_near(s.length_mm, it.length, 0.001, tprint("stenosis % length", it_index));
        check(s.fhir_id == it.id, tprint("stenosis % fhir id", it_index));
        check(s.id != 0, "stenosis got an app id");
    }
    check(severity_band(c.stenoses[0].severity_pct) == .SEVERE, "pLAD 80% is severe");
    check(severity_band(c.stenoses[3].severity_pct) == .MODERATE, "D1 40% is moderate");
}

test_import_left_dominant_sample :: () {
    c: Case;
    r := fhir_import_file(left_sample_path(), *c);
    defer { import_result_free(*r); case_reset(*c); }

    for r.errors print("    left sample error: %\n", it);
    for r.warnings print("    left sample warning: %\n", it);
    check(r.ok && r.errors.count == 0 && r.warnings.count == 0, "left sample imports cleanly");
    check(r.skipped_resources == 0, tprint("left sample: nothing skipped (got %)", r.skipped_resources));
    check(c.dominance == .LEFT, "left sample is left-dominant");
    check(c.patient.mrn == "HV-0002" && c.patient.given_name == "Left", "left sample patient");

    check(c.stenoses.count == 6, tprint("left sample: 6 stenoses, got %", c.stenoses.count));
    found_lpl2, found_lpda := false;
    for c.stenoses {
        if it.segment == .LPL2 && is_occluded(it.severity_pct)  found_lpl2 = true;
        if it.segment == .LPDA                                  found_lpda = true;
        check(segment_exists(it.segment, .LEFT), tprint("% exists in left dominance", segment_name(it.segment)));
    }
    check(found_lpl2, "LPL2 (14a) occlusion");
    check(found_lpda, "LPDA (15) lesion");

    check(c.collaterals.count == 1, "left sample: 1 collateral");
    if c.collaterals.count == 1 {
        k := c.collaterals[0];
        check(k.from_segment == .CX_DIST && k.to_segment == .LPL2 && k.flow == .ANTEGRADE, "CX dist -> LPL2, antegrade");
        check(k.rentrop_grade == -1, "not graded");
        check_near(k.from_t, 0.75, 0.001, "donor position");
    }
}

// A Case with patient, stenoses and one graft of every kind, with and
// without source points, and awkward float values.
make_full_case :: (c: *Case) {
    p: Patient;
    p.fhir_id     = "pat-42";
    p.mrn         = "HV-0042";
    p.family_name = "Test \"Quote\"";
    p.given_name  = "J\xC3\xA9r\xC3\xB4me";
    p.birth_date  = "1960-01-31";
    p.gender      = "female";
    case_set_patient(c, p);

    case_add_stenosis(c, .{segment = .LAD_PROX, t = 0.123456, severity_pct = 72.345, length_mm = 7.25, fhir_id = "obs-1"});
    case_add_stenosis(c, .{segment = .OM2,   t = 1,        severity_pct = 100,    length_mm = 3.3});   // no fhir id
    case_add_stenosis(c, .{segment = .RPL, t = 0,        severity_pct = 0,      length_mm = 12,  fhir_id = "obs-3"});

    case_add_graft(c, .{kind = .LIMA,   target_segment = .LAD_MID, target_t = 0.42, fhir_id = "sr-lima"});
    case_add_graft(c, .{kind = .RIMA,   configuration = .FREE, target_segment = .RCA_PROX, target_t = 0.9,  has_source_point = true, source_point = .{-25, 40.5, 30}});
    case_add_graft(c, .{kind = .SVG,    target_segment = .OM1,   target_t = 0.333333, has_source_point = true, source_point = .{12.345678, -3.25, 0.001}, fhir_id = "sr-svg"});
    case_add_graft(c, .{kind = .RADIAL, target_segment = .IM, target_t = 0.05, fhir_id = "sr-radial"});
    case_add_graft(c, .{kind = .SVG,    target_segment = .RCA_DIST, target_t = 0.75});

    case_add_collateral(c, .{from_segment = .LAD_MID, from_t = 0.4, to_segment = .RPL2, to_t = 0.6,
                             flow = .RETROGRADE, rentrop_grade = 0, fhir_id = "col-1"});
    case_add_collateral(c, .{from_segment = .CX_DIST, from_t = 0.987654, to_segment = .D2A, to_t = 0.1, flow = .ANTEGRADE});   // not graded, no id
}

// Left dominance with findings on left-only segments.
make_left_case :: (c: *Case) {
    case_set_patient(c, .{fhir_id = "pat-l", mrn = "HV-L"});
    case_set_dominance(c, .LEFT);
    case_add_stenosis(c, .{segment = .LPDA, t = 0.4, severity_pct = 70, length_mm = 7, fhir_id = "obs-lpda"});
    case_add_stenosis(c, .{segment = .LPL3, t = 0.2, severity_pct = 100, length_mm = 5});
    case_add_graft(c, .{kind = .SVG, target_segment = .LPDA, target_t = 0.5});
    case_add_collateral(c, .{from_segment = .CX_DIST, from_t = 0.75, to_segment = .LPL2, to_t = 0.5, flow = .ANTEGRADE, rentrop_grade = 3});
}

test_round_trip_string :: () {
    original: Case;
    make_full_case(*original);
    defer case_reset(*original);

    text := fhir_export_string(*original);
    defer free(text);

    back: Case;
    r := import_text(text, *back);
    defer { import_result_free(*r); case_reset(*back); }

    for r.warnings print("    round-trip warning: %\n", it);
    check(r.warnings.count == 0, "round trip: no warnings");
    check(r.skipped_resources == 0, "round trip: nothing skipped");
    check(back.stenoses.count == 3 && back.grafts.count == 5 && back.collaterals.count == 2, "round trip: counts");
    check(cases_equal(*original, *back), "export -> import gives an equal Case");
    if back.collaterals.count == 2 {
        check(back.collaterals[0].rentrop_grade == 0, "Rentrop 0 survives (it is not 'not graded')");
        check(back.collaterals[1].rentrop_grade == -1, "not graded survives");
        check(back.collaterals[1].from_t == original.collaterals[1].from_t, "float32 collateral position survives exactly");
    }

    for g: back.grafts  check(g.has_source_point == original.grafts[it_index].has_source_point, tprint("graft % has_source_point", it_index));
    for g: back.grafts  check(g.configuration == original.grafts[it_index].configuration, tprint("graft % configuration", it_index));
    if back.grafts.count == 5 {
        check(back.grafts[2].source_point.x == original.grafts[2].source_point.x, "float32 source point survives exactly");
        check(back.stenoses[0].t == original.stenoses[0].t, "float32 position survives exactly");
    }

    // Importing the export again (a second generation) stays equal.
    text2 := fhir_export_string(*back);
    defer free(text2);
    third: Case;
    r2 := import_text(text2, *third);
    check(cases_equal(*original, *third), "second-generation round trip");
    import_result_free(*r2);
    case_reset(*third);

    // An empty Case round-trips too.
    empty: Case;
    empty_text := fhir_export_string(*empty);
    empty_back: Case;
    r3 := import_text(empty_text, *empty_back);
    check(cases_equal(*empty, *empty_back), "empty Case round trip");
    free(empty_text);
    import_result_free(*r3);
    case_reset(*empty_back);
}

test_round_trip_left_dominant :: () {
    original: Case;
    make_left_case(*original);
    defer case_reset(*original);

    text := fhir_export_string(*original);
    defer free(text);
    back: Case;
    r := import_text(text, *back);
    defer { import_result_free(*r); case_reset(*back); }
    for r.warnings print("    left round-trip warning: %\n", it);
    check(r.warnings.count == 0 && r.skipped_resources == 0, "left round trip: no warnings, nothing skipped");
    check(back.dominance == .LEFT, "dominance survives the round trip");
    check(back.stenoses.count == 2 && back.grafts.count == 1 && back.collaterals.count == 1, "left round trip: counts");
    check(cases_equal(*original, *back), "left-dominant export -> import gives an equal Case");
}

test_round_trip_file :: () {
    original: Case;
    make_full_case(*original);
    defer case_reset(*original);

    path := tprint("%.build/fhir_round_trip.json", TEST_PROJECT_DIR);
    ok, error := fhir_export_file(path, *original);
    check(ok, tprint("fhir_export_file: %", error));

    back: Case;
    r := fhir_import_file(path, *back);
    check(r.ok, "fhir_import_file of the exported file");
    check(cases_equal(*original, *back), "file round trip gives an equal Case");
    import_result_free(*r);
    case_reset(*back);

    // The sample also survives import -> export -> import.
    sample: Case;
    r1 := fhir_import_file(sample_path(), *sample);
    sample_out := tprint("%.build/fhir_sample_reexport.json", TEST_PROJECT_DIR);
    ok2, error2 := fhir_export_file(sample_out, *sample);
    check(r1.ok && ok2, tprint("re-export the sample: %", error2));
    again: Case;
    r2 := fhir_import_file(sample_out, *again);
    check(r2.ok && cases_equal(*sample, *again), "sample re-export round trip");
    import_result_free(*r1);
    import_result_free(*r2);
    case_reset(*sample);
    case_reset(*again);

    // And the left-dominant sample.
    r1 = fhir_import_file(left_sample_path(), *sample);
    ok2, error2 = fhir_export_file(sample_out, *sample);
    check(r1.ok && ok2, tprint("re-export the left sample: %", error2));
    r2 = fhir_import_file(sample_out, *again);
    check(r2.ok && again.dominance == .LEFT && cases_equal(*sample, *again), "left sample re-export round trip");
    import_result_free(*r1);
    import_result_free(*r2);
    case_reset(*sample);
    case_reset(*again);

    bad_ok, bad_error := fhir_export_file(tprint("%.build/no_such_dir/x/out.json", TEST_PROJECT_DIR), *original);
    check(!bad_ok && bad_error.count > 0, "export to a missing directory reports an error");
}

test_export_shape :: () {
    c: Case;
    make_full_case(*c);
    defer case_reset(*c);
    text := fhir_export_string(*c);
    defer free(text);

    root, ok := json_parse(text);
    check(ok, "export is valid JSON");
    if !ok return;
    defer json_free(root);

    check(json_get_string(root, "resourceType") == "Bundle", "resourceType Bundle");
    check(json_get_string(root, "type") == "collection", "type collection");
    check(json_array_count(json_get(root, "entry")) == 1 + 1 + 3 + 5 + 2, "one entry per resource (patient, dominance, findings)");
    check(begins_with(text, "{\n  \"resourceType\": \"Bundle\",\n"), "pretty, 2-space indent");
    check(ends_with(text, "}\n"), "trailing newline");

    patient_url := json_get_string(root, "entry", 0, "fullUrl");
    check(begins_with(patient_url, "urn:uuid:") && patient_url.count == 9 + 36, tprint("urn:uuid fullUrl %", patient_url));
    uuid := slice(patient_url, 9, 36);
    check(uuid[8] == #char "-" && uuid[13] == #char "-" && uuid[14] == #char "4" && uuid[18] == #char "-" && uuid[23] == #char "-", "UUID v4 layout");
    variant := uuid[19];
    check(variant == #char "8" || variant == #char "9" || variant == #char "a" || variant == #char "b", "UUID variant");
    check(json_get_string(root, "entry", 1, "fullUrl") != patient_url, "fullUrls are unique");

    dom := json_get(root, "entry", 1, "resource");
    check(json_get_string(dom, "resourceType") == "Observation" && json_get_string(dom, "status") == "final", "dominance is an Observation");
    check(json_get_string(dom, "code", "coding", 0, "code") == FHIR_CODE_DOMINANCE, "dominance code");
    check(json_get_string(dom, "subject", "reference") == patient_url, "dominance subject");
    check(json_get_string(dom, "valueCodeableConcept", "coding", 0, "system") == FHIR_CS_DOMINANCE, "dominance value system");
    check(json_get_string(dom, "valueCodeableConcept", "coding", 0, "code") == "right", "dominance value right");

    obs := json_get(root, "entry", 2, "resource");
    check(json_get_string(obs, "resourceType") == "Observation" && json_get_string(obs, "status") == "final", "Observation status final");
    check(json_get_string(obs, "subject", "reference") == patient_url, "Observation subject references the Patient fullUrl");
    check(json_get_string(obs, "bodySite", "coding", 0, "system") == FHIR_CS_SEGMENT, "bodySite uses the syntax-segment code system");
    check(ends_with(FHIR_CS_SEGMENT, "/CodeSystem/syntax-segment"), "syntax-segment code system URL");
    check(json_get_string(obs, "bodySite", "coding", 0, "code") == "6", "Observation bodySite segment code");
    check(json_get_string(obs, "bodySite", "coding", 0, "display") == "LAD prox", "segment display");
    check(json_get_string(obs, "valueQuantity", "code") == "%" && json_get_string(obs, "valueQuantity", "system") == FHIR_UCUM, "valueQuantity UCUM %");
    severity, _ := json_get_number(obs, "valueQuantity", "value");
    check(json_number_text(severity) == "72", tprint("severity written in whole percent (%)", json_number_text(severity)));
    check(json_get_string(obs, "component", 1, "valueQuantity", "code") == "1", "position unit 1");
    check(json_get_string(json_get(root, "entry", 4, "resource"), "bodySite", "coding", 0, "code") == "16", "RPL is code 16");
    check(json_get(json_get(root, "entry", 3, "resource"), "id") == null, "no id is written for an empty fhir_id");

    lima := json_get(root, "entry", 5, "resource");
    check(json_get_string(lima, "resourceType") == "ServiceRequest", "graft is a ServiceRequest");
    check(json_get_string(lima, "status") == "draft" && json_get_string(lima, "intent") == "plan", "draft plan");
    check(json_get_string(lima, "code", "text") == "LIMA to LAD mid", tprint("code.text (%)", json_get_string(lima, "code", "text")));
    check(json_get_string(lima, "orderDetail", 0, "coding", 0, "code") == "LIMA", "orderDetail graft kind");
    check(json_get_string(lima, "bodySite", 0, "coding", 0, "code") == "7", "graft target segment");
    check(json_array_count(json_get(lima, "extension")) == 1, "LIMA without source: only the target extension");
    check(json_get_string(lima, "extension", 0, "url") == FHIR_EXT_TARGET_T, "target extension url");
    check(json_get_string(lima, "orderDetail", 1, "coding", 0, "system") == FHIR_CS_GRAFT_CONFIGURATION, "LIMA configuration code system");
    check(ends_with(FHIR_CS_GRAFT_CONFIGURATION, "/CodeSystem/graft-configuration"), "graft-configuration code system URL");
    check(json_get_string(lima, "orderDetail", 1, "coding", 0, "code") == "in-situ", "LIMA is in situ");
    rima := json_get(root, "entry", 6, "resource");
    check(json_get_string(rima, "orderDetail", 1, "coding", 0, "code") == "free", "free RIMA configuration code");
    check(json_get_string(rima, "code", "text") == "Free RIMA to RCA prox", tprint("free RIMA code.text (%)", json_get_string(rima, "code", "text")));

    svg := json_get(root, "entry", 7, "resource");
    check(json_array_count(json_get(svg, "orderDetail")) == 1, "SVG has no configuration (always aorto-coronary)");
    check(json_get_string(svg, "extension", 1, "url") == FHIR_EXT_SOURCE, "SVG source extension");
    check(json_get_string(svg, "extension", 1, "valueString") == "12.345678,-3.25,0.001",
          tprint("source point text (%)", json_get_string(svg, "extension", 1, "valueString")));

    col := json_get(root, "entry", 10, "resource");
    check(json_get_string(col, "resourceType") == "Observation" && json_get_string(col, "id") == "col-1", "collateral is an Observation");
    check(json_get_string(col, "code", "coding", 0, "code") == FHIR_CODE_COLLATERAL, "collateral code");
    check(json_get_string(col, "code", "text") == "LAD mid to RPL2 (retrograde)", tprint("collateral code.text (%)", json_get_string(col, "code", "text")));
    check(json_get_string(col, "subject", "reference") == patient_url, "collateral subject");
    check(json_array_count(json_get(col, "component")) == 6, "from, from-position, to, to-position, flow, grade");
    check(json_get_string(col, "component", 0, "code", "coding", 0, "code") == FHIR_CODE_COLLATERAL_FROM, "first component: collateral-from");
    check(json_get_string(col, "component", 0, "valueCodeableConcept", "coding", 0, "code") == "7", "donor segment code");
    check(json_get_string(col, "component", 1, "code", "coding", 0, "code") == FHIR_CODE_COLLATERAL_FROM_POSITION, "collateral-from-position");
    check(json_get_string(col, "component", 2, "valueCodeableConcept", "coding", 0, "code") == "16b", "recipient segment code");
    check(json_get_string(col, "component", 2, "valueCodeableConcept", "coding", 0, "display") == "RPL2", "recipient display");
    check(json_get_string(col, "component", 4, "valueCodeableConcept", "coding", 0, "system") == FHIR_CS_COLLATERAL_FLOW, "flow code system");
    check(json_get_string(col, "component", 4, "valueCodeableConcept", "coding", 0, "code") == "retrograde", "flow code");
    grade, has_grade := json_get_number(col, "component", 5, "valueInteger");
    check(has_grade && grade == 0, "Rentrop grade 0 as valueInteger");
    ungraded := json_get(root, "entry", 11, "resource");
    check(json_array_count(json_get(ungraded, "component")) == 5, "an ungraded collateral has no rentrop-grade component");
    check(json_get(ungraded, "id") == null, "and no id without a fhir_id");
}

test_references :: () {
    // Patient without an id: findings resolve only through the urn:uuid fullUrl.
    PATIENT_BY_UUID :: #string END
{"resourceType": "Bundle", "type": "collection", "entry": [
  {"fullUrl": "urn:uuid:aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", "resource": {"resourceType": "Patient", "identifier": [{"value": "U-1"}]}},
  {"fullUrl": "urn:uuid:11111111-2222-4333-8444-555555555555", "resource": %1}
]}
END
    c: Case;
    good := tprint(PATIENT_BY_UUID, observation(subject = "urn:uuid:aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"));
    r := import_text(good, *c);
    check(c.stenoses.count == 1 && r.skipped_resources == 0, "reference resolved by urn:uuid fullUrl");
    check(c.patient.mrn == "U-1" && c.patient.fhir_id == "", "patient without id");
    import_result_free(*r);

    other := tprint(PATIENT_BY_UUID, observation(subject = "urn:uuid:99999999-2222-4333-8444-555555555555"));
    r = import_text(other, *c);
    check(c.stenoses.count == 0 && r.skipped_resources == 1 && has_warning(*r, "not the bundle's Patient"), "unknown urn:uuid subject is skipped");
    import_result_free(*r);

    // Patient/<id> and absolute .../Patient/<id> references.
    r = import_text(bundle(observation(subject = "Patient/p1"), observation(subject = "http://example.org/fhir/Patient/p1"), observation(subject = "Patient/p2")), *c);
    check(c.stenoses.count == 2, tprint("Patient/<id> references resolve (got %)", c.stenoses.count));
    check(r.skipped_resources == 1 && has_warning(*r, "Patient/p2"), "Patient/p2 is not ours");
    import_result_free(*r);

    // Missing subject: accepted, with a warning.
    r = import_text(bundle(observation(subject = "")), *c);
    check(c.stenoses.count == 1 && has_warning(*r, "no subject"), "missing subject is accepted with a warning");
    import_result_free(*r);
    case_reset(*c);
}

test_unknown_resources :: () {
    c: Case;
    r := import_text(bundle("{\"resourceType\": \"Encounter\", \"status\": \"finished\"}",
                            "{\"resourceType\": \"Medication\"}",
                            observation(),
                            "{\"resourceType\": \"ImagingStudy\", \"status\": \"available\"}"), *c);
    check(r.skipped_resources == 3, tprint("three unknown resources skipped (got %)", r.skipped_resources));
    check(c.stenoses.count == 1, "the stenosis is still imported");
    check(c.patient.given_name == "Robust", "patient imported");
    import_result_free(*r);
    case_reset(*c);
}

test_non_stenosis_observation :: () {
    c: Case;
    r := import_text(bundle("{\"resourceType\": \"Observation\", \"id\": \"bp\", \"status\": \"final\", \"code\": {\"text\": \"Blood pressure\"}, \"valueQuantity\": {\"value\": 120}}",
                            observation(code = "stenosis-length"),
                            observation()), *c);
    check(c.stenoses.count == 1, "only the stenosis Observation is imported");
    check(r.skipped_resources == 2, "non-stenosis Observations are skipped and counted");
    check(r.warnings.count == 2 && has_warning(*r, "Observation/bp") && has_warning(*r, "not a coronary-stenosis"), "with a warning each");
    import_result_free(*r);
    case_reset(*c);
}

test_rejected_segments :: () {
    c: Case;
    r := import_text(bundle(observation(segment = "15"), observation(segment = "18"), observation(segment = "99"),
                            observation(segment = "0"), observation(segment = "abc"), observation(segment = ""),
                            observation(segment = "9a"), observation(segment = "7x"), observation(segment = "16D"),
                            observation(segment = "16C")), *c);
    check(c.stenoses.count == 3, tprint("15, 9a and 16C are accepted (got %)", c.stenoses.count));
    if c.stenoses.count == 3  check(c.stenoses[0].segment == .LPDA && c.stenoses[1].segment == .D1A && c.stenoses[2].segment == .RPL3, "15 -> LPDA, 9a -> D1a, 16C -> RPL3");
    check(r.skipped_resources == 7, tprint("7 rejected findings (got %)", r.skipped_resources));
    check(has_warning(*r, "segment 15 (LPDA), which is not shown in right dominance; kept"), "15 in right dominance is kept with a warning");
    check(has_warning(*r, "\"18\" in bodySite, which is not a SYNTAX segment"), "18 is not a SYNTAX segment");
    check(has_warning(*r, "\"99\""), "99 warning");
    check(has_warning(*r, "no SYNTAX segment in bodySite"), "missing segment warning");
    check(r.warnings.count == 8, tprint("one warning per rejection (got %)", r.warnings.count));
    import_result_free(*r);

    // A segment code from another code system is not a SYNTAX segment.
    foreign := replace(observation(), "/CodeSystem/syntax-segment", "/CodeSystem/other-segment",, temp);
    r = import_text(bundle(foreign), *c);
    check(c.stenoses.count == 0 && has_warning(*r, "no SYNTAX segment"), "a segment from another code system is not read");
    import_result_free(*r);
    case_reset(*c);
}

test_dominance_import :: () {
    c: Case;

    // Missing: right dominance, with a warning.
    r := import_text(bundle(observation(), dominance = ""), *c);
    check(c.dominance == .RIGHT && c.stenoses.count == 1, "no dominance Observation -> right");
    check(has_warning(*r, "no coronary-dominance Observation; assuming right dominance"), "missing dominance warning");
    check(r.warnings.count == 1 && r.skipped_resources == 0, "only that warning");
    import_result_free(*r);

    // Left, with the dominance Observation after the findings (pre-pass).
    r = import_text(bundle(observation(segment = "15"), dominance_observation("left", id = "dom"), dominance = ""), *c);
    check(c.dominance == .LEFT, "left dominance read");
    check(c.stenoses.count == 1 && c.stenoses[0].segment == .LPDA, "15 is accepted in left dominance wherever the dominance sits");
    check(r.warnings.count == 0 && r.skipped_resources == 0, "clean");
    import_result_free(*r);

    // Additional dominance Observations are skipped; the first one wins.
    r = import_text(bundle(dominance_observation("left"), dominance_observation("right", id = "dom-2"), dominance = ""), *c);
    check(c.dominance == .LEFT, "the first dominance wins");
    check(r.skipped_resources == 1 && has_warning(*r, "Observation/dom-2 is an additional coronary-dominance"), "second one skipped");
    import_result_free(*r);

    // Unreadable values: skipped, then right dominance.
    r = import_text(bundle(dominance_observation("codominant", id = "bad"), dominance_observation(""), dominance = ""), *c);
    check(c.dominance == .RIGHT, "unreadable dominance -> right");
    check(r.skipped_resources == 2, tprint("both unreadable dominance Observations skipped (got %)", r.skipped_resources));
    check(has_warning(*r, "dominance \"codominant\" (expected right or left)"), "codominant warning");
    check(has_warning(*r, "no dominance in valueCodeableConcept"), "missing value warning");
    check(has_warning(*r, "assuming right dominance"), "then the default");
    import_result_free(*r);

    // An unreadable first one does not block a later valid one.
    r = import_text(bundle(dominance_observation("x"), dominance_observation("left"), dominance = ""), *c);
    check(c.dominance == .LEFT && r.skipped_resources == 1, "a later valid dominance is used");
    import_result_free(*r);

    // Another patient's dominance is ignored.
    r = import_text(bundle(dominance_observation("left", subject = "Patient/p2"), dominance = ""), *c);
    check(c.dominance == .RIGHT && has_warning(*r, "Patient/p2"), "another patient's dominance is skipped");
    import_result_free(*r);

    // Lenient: valueString.
    LENIENT :: "{\"resourceType\": \"Observation\", \"code\": {\"coding\": [{\"system\": \"http://heartview.local/fhir/CodeSystem/finding\", \"code\": \"coronary-dominance\"}]}, \"subject\": {\"reference\": \"Patient/p1\"}, \"valueString\": \"Left\"}";
    r = import_text(bundle(LENIENT, dominance = ""), *c);
    check(c.dominance == .LEFT && r.warnings.count == 0, "valueString dominance is accepted");
    import_result_free(*r);
    case_reset(*c);
}

test_wrong_dominance_warnings :: () {
    c: Case;
    // Left dominance: 4 and 16/16a-c don't exist.
    r := import_text(bundle(observation(segment = "4"), observation(segment = "16a"), observation(segment = "14a"),
                            service_request(segment = "16"), service_request(segment = "15"),
                            collateral_observation(from = "7", to = "4"), collateral_observation(from = "13", to = "14a"),
                            dominance = "left"), *c);
    check(c.dominance == .LEFT, "left");
    check(c.stenoses.count == 3 && c.stenoses[0].segment == .PDA && c.stenoses[1].segment == .RPL1 && c.stenoses[2].segment == .LPL2,
          "every stenosis is kept, also on 4 and 16a");
    check(c.grafts.count == 2 && c.grafts[0].target_segment == .RPL && c.grafts[1].target_segment == .LPDA, "both grafts are kept");
    check(c.collaterals.count == 2 && c.collaterals[0].to_segment == .PDA && c.collaterals[1].to_segment == .LPL2, "both collaterals are kept");
    check(r.skipped_resources == 0, tprint("nothing is skipped (got %)", r.skipped_resources));
    check(has_warning(*r, "segment 4 (PDA), which is not shown in left dominance; kept"), "4 warning");
    check(has_warning(*r, "segment 16a (RPL1), which is not shown in left dominance; kept"), "16a warning");
    check(has_warning(*r, "segment 16 (RPL), which is not shown in left dominance; kept"), "graft warning");
    check(r.warnings.count == 4, tprint("one warning each (got %)", r.warnings.count));
    import_result_free(*r);

    // Right dominance: 15 doesn't exist, also as a collateral donor.
    r = import_text(bundle(collateral_observation(from = "15", to = "3"), service_request(segment = "15")), *c);
    check(c.collaterals.count == 1 && c.grafts.count == 1, "15 is kept in right dominance");
    check(r.skipped_resources == 0 && r.warnings.count == 2 && has_warning(*r, "not shown in right dominance; kept"), "right dominance warnings");
    import_result_free(*r);
    case_reset(*c);

    // Findings hidden by a dominance switch survive export -> import and show again
    // when the dominance is switched back: the 3vd sample's LAD -> PDA collateral.
    sample: Case;
    r = fhir_import_file(sample_path(), *sample);
    check(r.ok && sample.dominance == .RIGHT, "3vd sample, right dominance");
    import_result_free(*r);
    case_set_dominance(*sample, .LEFT);
    points: [..] Vector3;
    points.allocator = temp;
    hidden := -1;
    for sample.collaterals  if it.to_segment == .PDA  hidden = it_index;
    check(hidden >= 0, "the sample has a collateral to the PDA");
    if hidden >= 0  collateral_curve(*sample, sample.collaterals[hidden], 9, *points);
    check(points.count == 0, "in left dominance the PDA collateral is not drawn");
    back: Case;
    r = fhir_import_string(fhir_export_string(*sample), *back);
    check(r.ok && back.dominance == .LEFT && cases_equal(*sample, *back), "left -> export -> import keeps every finding");
    check(has_warning(*r, "not shown in left dominance; kept"), "with a warning for the hidden collateral");
    import_result_free(*r);
    case_set_dominance(*back, .RIGHT);
    points.count = 0;
    if hidden >= 0  collateral_curve(*back, back.collaterals[hidden], 9, *points);
    check(points.count == 9, tprint("back in right dominance the collateral is drawn again (got % points)", points.count));
    case_reset(*sample);
    case_reset(*back);
}

// Values the app can't draw or round-trip are brought into range, with a warning.
test_import_ranges :: () {
    c: Case;
    defer case_reset(*c);
    r := import_text(bundle(observation(length = "1e9"), observation(length = "0"), observation(length = "-3"),
                            observation(length = "12.5"), observation(severity = "72.4"), observation(severity = "69.5")), *c);
    check(c.stenoses.count == 6, tprint("6 stenoses (got %)", c.stenoses.count));
    if c.stenoses.count == 6 {
        check(c.stenoses[0].length_mm == STENOSIS_LENGTH_MAX_MM, tprint("1e9 mm clamped to % mm", STENOSIS_LENGTH_MAX_MM));
        check(c.stenoses[1].length_mm == STENOSIS_LENGTH_MIN_MM && c.stenoses[2].length_mm == STENOSIS_LENGTH_MIN_MM, "0 and -3 mm clamped to the minimum");
        check(c.stenoses[3].length_mm == 12.5, "12.5 mm kept");
        check(c.stenoses[4].severity_pct == 72, "72.4 % stored as 72 %");
        check(c.stenoses[5].severity_pct == 70 && severity_band(c.stenoses[5].severity_pct) == .SEVERE, "69.5 % rounds to 70 %, shown and banded as severe");
    }
    check(has_warning(*r, "stenosis length (mm) 1000000000; clamped to 40"), "length clamp warning");
    check(has_warning(*r, "rounded to 72 % (whole percent)"), "severity rounding warning");
    check(r.warnings.count == 5, tprint("one warning per adjusted value (got %)", r.warnings.count));
    import_result_free(*r);

    // Graft source points: finite and within +-500 mm, else the default source.
    r = import_text(bundle(service_request(source = "1e9,0,0"), service_request(source = "0,-501,0"),
                           service_request(source = "-20,480,15")), *c);
    check(c.grafts.count == 3, "3 grafts");
    if c.grafts.count == 3 {
        check(!c.grafts[0].has_source_point && !c.grafts[1].has_source_point, "far-away source points fall back to the default");
        check(c.grafts[2].has_source_point, "a source point within 500 mm is kept");
    }
    check(has_warning(*r, "outside +-500 mm"), "source range warning");
    import_result_free(*r);

    // Flow codes are case-insensitive, like the dominance.
    r = import_text(bundle(collateral_observation(flow = "ANTEGRADE"), collateral_observation(flow = "Retrograde")), *c);
    check(c.collaterals.count == 2 && c.collaterals[0].flow == .ANTEGRADE && c.collaterals[1].flow == .RETROGRADE, "flow codes in any case");
    check(r.warnings.count == 0, "and without warnings");
    import_result_free(*r);

    // An entry without a resource counts as skipped.
    NO_RESOURCE :: #string END
{"resourceType": "Bundle", "type": "collection", "entry": [{"fullUrl": "urn:uuid:x"}, {"resource": 5}]}
END
    r = import_text(NO_RESOURCE, *c);
    check(r.skipped_resources == 2 && has_warning(*r, "entry 0 has no resource object; skipped"), tprint("entries without a resource are skipped (got %)", r.skipped_resources));
    import_result_free(*r);
}

test_collateral_robustness :: () {
    c: Case;
    r := import_text(bundle(collateral_observation(id = "k1"),
                            collateral_observation(flow = "antegrade", grade = ""),
                            collateral_observation(from_t = "", to_t = "1.5"),
                            collateral_observation(flow = ""),
                            collateral_observation(flow = "sideways"),
                            collateral_observation(grade = "4"),
                            collateral_observation(grade = "1.5"),
                            collateral_observation(from = ""),
                            collateral_observation(to = ""),
                            collateral_observation(to = "99")), *c);
    check(c.collaterals.count == 7, tprint("7 collaterals imported (got %)", c.collaterals.count));
    if c.collaterals.count == 7 {
        k := c.collaterals[0];
        check(k.from_segment == .LAD_MID && k.to_segment == .PDA && k.flow == .RETROGRADE && k.rentrop_grade == 2 && k.fhir_id == "k1", "full collateral");
        check_near(k.from_t, 0.5, 0.0001, "from_t");
        check_near(k.to_t, 0.6, 0.0001, "to_t");
        check(c.collaterals[1].flow == .ANTEGRADE && c.collaterals[1].rentrop_grade == -1, "antegrade, not graded");
        check_near(c.collaterals[2].from_t, 0.5, 0.0001, "missing from position -> 0.5");
        check_near(c.collaterals[2].to_t, 1, 0.0001, "to position clamped to 1");
        check(c.collaterals[3].flow == .RETROGRADE, "missing flow -> retrograde");
        check(c.collaterals[4].flow == .RETROGRADE, "unknown flow -> retrograde");
        check(c.collaterals[5].rentrop_grade == -1 && c.collaterals[6].rentrop_grade == -1, "bad grades -> not graded");
    }
    check(r.skipped_resources == 3, tprint("missing from, missing to, bad segment skipped (got %)", r.skipped_resources));
    check(has_warning(*r, "no collateral-from-position; using 0.5"), "missing position warning");
    check(has_warning(*r, "collateral-to-position 1.5; clamped to 1"), "position clamp warning");
    check(has_warning(*r, "no readable collateral-flow; assuming retrograde"), "missing flow warning");
    check(has_warning(*r, "unknown collateral flow \"sideways\""), "unknown flow warning");
    check(has_warning(*r, "Rentrop grade 4, expected an integer 0..3"), "grade range warning");
    check(has_warning(*r, "Rentrop grade 1.5"), "non-integer grade warning");
    check(has_warning(*r, "no collateral-from segment"), "missing donor warning");
    check(has_warning(*r, "no collateral-to segment"), "missing recipient warning");
    check(has_warning(*r, "\"99\" in collateral-to"), "bad recipient code warning");
    import_result_free(*r);
    case_reset(*c);
}

test_severity_clamp :: () {
    c: Case;
    r := import_text(bundle(observation(severity = "120"), observation(severity = "-5"), observation(severity = "100"), observation(severity = "")), *c);
    check(c.stenoses.count == 3, "missing severity is rejected, the rest imported");
    if c.stenoses.count == 3 {
        check_near(c.stenoses[0].severity_pct, 100, 0.001, "120 clamped to 100");
        check_near(c.stenoses[1].severity_pct, 0, 0.001, "-5 clamped to 0");
        check_near(c.stenoses[2].severity_pct, 100, 0.001, "100 kept");
    }
    check(has_warning(*r, "severity 120; clamped to 100"), "clamp warning");
    check(has_warning(*r, "severity -5; clamped to 0"), "negative clamp warning");
    check(has_warning(*r, "no numeric valueQuantity"), "missing severity warning");
    check(r.warnings.count == 3, tprint("warnings (got %)", r.warnings.count));
    import_result_free(*r);
    case_reset(*c);
}

test_missing_position :: () {
    c: Case;
    r := import_text(bundle(observation(position = ""), observation(position = "", length = ""), observation(position = "1.5")), *c);
    check(c.stenoses.count == 3, "all imported");
    if c.stenoses.count == 3 {
        check_near(c.stenoses[0].t, 0.5, 0.0001, "missing position -> 0.5");
        check_near(c.stenoses[1].t, 0.5, 0.0001, "missing position and length -> 0.5");
        check_near(c.stenoses[1].length_mm, 6, 0.0001, "missing length -> default 6 mm");
        check_near(c.stenoses[2].t, 1, 0.0001, "position 1.5 clamped to 1");
    }
    check(has_warning(*r, "no segment-position"), "missing position warning");
    check(has_warning(*r, "segment-position 1.5; clamped to 1"), "position clamp warning");
    import_result_free(*r);
    case_reset(*c);
}

test_graft_robustness :: () {
    c: Case;
    r := import_text(bundle(service_request(),
                            service_request(kind = "LIMA", source = ""),
                            service_request(kind = "BOGUS"),
                            service_request(kind = ""),
                            service_request(target_t = ""),
                            service_request(source = "1,2"),
                            service_request(segment = "18")), *c);
    check(c.grafts.count == 4, tprint("4 grafts imported (got %)", c.grafts.count));
    if c.grafts.count == 4 {
        g := c.grafts[0];
        check(g.kind == .SVG && g.target_segment == .LAD_MID && g.has_source_point, "SVG with a source point");
        check_near(g.target_t, 0.6, 0.0001, "target position");
        check_near(g.source_point.x, 1, 0.0001, "source x");
        check_near(g.source_point.z, 3, 0.0001, "source z");
        check(c.grafts[1].kind == .LIMA && !c.grafts[1].has_source_point, "LIMA without a source point");
        check_near(c.grafts[2].target_t, 0.5, 0.0001, "missing target position -> 0.5");
        check(!c.grafts[3].has_source_point, "unreadable source point falls back to the default");
    }
    check(r.skipped_resources == 3, tprint("bad kind, missing kind, segment 18 skipped (got %)", r.skipped_resources));
    check(has_warning(*r, "unknown graft kind \"BOGUS\""), "unknown kind warning");
    check(has_warning(*r, "no graft kind"), "missing kind warning");
    check(has_warning(*r, "unreadable graft source point"), "bad source warning");
    check(has_warning(*r, "no target position"), "missing target warning");
    import_result_free(*r);
    case_reset(*c);

    // Configuration: case-insensitive, LIMA / RIMA only, in situ by default.
    r = import_text(bundle(service_request(kind = "RIMA", configuration = "FREE"),
                           service_request(kind = "LIMA", configuration = "in-situ"),
                           service_request(kind = "LIMA"),
                           service_request(kind = "SVG", configuration = "free"),
                           service_request(kind = "RIMA", configuration = "sideways")), *c);
    check(c.grafts.count == 5, tprint("5 grafts with configurations (got %)", c.grafts.count));
    if c.grafts.count == 5 {
        check(c.grafts[0].configuration == .FREE && graft_is_aortic(c.grafts[0]), "\"FREE\" RIMA is a free, aortic graft");
        check(c.grafts[1].configuration == .IN_SITU && !graft_is_aortic(c.grafts[1]), "in-situ LIMA");
        check(c.grafts[2].configuration == .IN_SITU, "a LIMA without a configuration is in situ");
        check(c.grafts[3].configuration == .IN_SITU && graft_is_aortic(c.grafts[3]), "an SVG ignores the configuration and stays aorto-coronary");
        check(c.grafts[4].configuration == .IN_SITU, "an unknown configuration falls back to in situ");
    }
    check(has_warning(*r, "graft configuration \"sideways\""), "unknown configuration warning");
    check(r.warnings.count == 1, tprint("one warning (got %)", r.warnings.count));
    import_result_free(*r);
    case_reset(*c);
}

test_bundle_types :: () {
    for string.["collection", "transaction", "document", "searchset"] {
        c: Case;
        r := import_text(bundle(observation(), type = it), *c);
        check(r.ok && c.stenoses.count == 1, tprint("Bundle type % accepted", it));
        import_result_free(*r);
        case_reset(*c);
    }
    c: Case;
    r := fhir_import_string(bundle(observation(), type = "history"), *c);
    check(!r.ok && r.errors.count == 1 && contains(r.errors[0], "history"), "Bundle type history rejected");
    import_result_free(*r);

    r = import_text(bundle(observation(), with_patient = false, dominance = ""), *c);
    check(has_warning(*r, "no Patient"), "bundle without Patient warns");
    check(c.stenoses.count == 0 && r.skipped_resources == 1, "Patient/p1 reference cannot resolve without a Patient");
    import_result_free(*r);

    r = import_text("{\"resourceType\": \"Bundle\", \"type\": \"collection\"}", *c);
    check(has_warning(*r, "no entries"), "bundle without entries warns");
    import_result_free(*r);
    case_reset(*c);
}

test_failures_leave_case_untouched :: () {
    reference: Case;
    loaded: Case;
    r0 := fhir_import_file(sample_path(), *reference);
    r1 := fhir_import_file(sample_path(), *loaded);
    check(r0.ok && r1.ok, "sample loads");
    import_result_free(*r0);
    import_result_free(*r1);
    defer { case_reset(*reference); case_reset(*loaded); }

    Failure :: struct { text: string; fragment: string; }
    failures := Failure.[
        .{"{\"resourceType\": \"Bundle\",\n  \"type\": \"collection\",\n  \"entry\": [\n", "line 4, column 1"},
        .{"{\"resourceType\": \"Bundle\" \"type\": 1}", "line 1, column 27"},
        .{"", "line 1, column 1"},
        .{"[1, 2, 3]", "expected a FHIR Bundle"},
        .{"{\"resourceType\": \"Patient\", \"id\": \"x\"}", "expected resourceType \"Bundle\""},
        .{"{\"resourceType\": \"Bundle\"}", "unsupported Bundle type"},
        .{"{\"resourceType\": \"Bundle\", \"type\": \"collection\", \"entry\": {}}", "not an array"},
    ];
    for failures {
        revision := loaded.revision;
        r := fhir_import_string(it.text, *loaded);
        check(!r.ok && r.errors.count == 1, tprint("failure % reports one error", it_index));
        if r.errors.count  check(contains(r.errors[0], it.fragment), tprint("error \"%\" mentions \"%\"", r.errors[0], it.fragment));
        check(loaded.revision == revision, "revision unchanged on failure");
        check(cases_equal(*loaded, *reference) && loaded.stenoses.count == 4, tprint("failure % leaves the Case untouched", it_index));
        import_result_free(*r);
    }
    check(contains(fhir_import_string_error_first("{\"a\": tru"), "malformed JSON at line 1, column"), "malformed JSON error format");

    r := fhir_import_file(tprint("%samples/does_not_exist.json", TEST_PROJECT_DIR), *loaded);
    check(!r.ok && r.errors.count == 1 && contains(r.errors[0], "could not read"), "missing file fails");
    check(cases_equal(*loaded, *reference), "missing file leaves the Case untouched");
    import_result_free(*r);

    // A successful import replaces the content and bumps the revision.
    revision := loaded.revision;
    r = import_text(bundle(observation()), *loaded);
    check(loaded.revision > revision, "successful import bumps the revision");
    check(loaded.stenoses.count == 1 && loaded.patient.fhir_id == "p1", "successful import replaces the Case");
    check(loaded.stenoses[0].id == 1 && loaded.next_id == 2, "ids restart from 1");
    import_result_free(*r);
}

fhir_import_string_error_first :: (text: string) -> string {
    c: Case;
    r := fhir_import_string(text, *c);
    defer import_result_free(*r);
    if !r.errors.count return "";
    return copy_temporary_string(r.errors[0]);
}
