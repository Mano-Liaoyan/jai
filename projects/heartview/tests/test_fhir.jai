// Tests for src/fhir/import.jai and export.jai: the sample bundle, export ->
// import round trips (string and file), reference resolution and every
// import robustness rule in docs/design.md §8.

#import "String";

tests_fhir :: () {
    test_import_sample();
    test_round_trip_string();
    test_round_trip_file();
    test_export_shape();
    test_references();
    test_unknown_resources();
    test_non_stenosis_observation();
    test_rejected_segments();
    test_severity_clamp();
    test_missing_position();
    test_graft_robustness();
    test_bundle_types();
    test_failures_leave_case_untouched();
}

#scope_file

SAMPLE_PATH :: "samples/patient_3vd.json";

sample_path :: () -> string {
    return tprint("%1%2", TEST_PROJECT_DIR, SAMPLE_PATH);
}

// ---- Bundle text builders for the robustness tests ----

PATIENT_ENTRY :: #string END
    {"fullUrl": "urn:uuid:00000000-0000-4000-8000-000000000001",
     "resource": {"resourceType": "Patient", "id": "p1", "identifier": [{"value": "HV-T"}],
                  "name": [{"family": "Test", "given": ["Robust"]}]}}
END

bundle :: (entries: .. string, type := "collection", with_patient := true) -> string {
    builder: String_Builder;
    builder.allocator = temp;
    print_to_builder(*builder, "{\"resourceType\": \"Bundle\", \"type\": \"%\", \"entry\": [\n", type);
    first := true;
    if with_patient {
        append(*builder, PATIENT_ENTRY);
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

service_request :: (kind := "SVG", segment := "7", target_t := "0.6", source := "1,2,3") -> string {
    builder: String_Builder;
    builder.allocator = temp;
    append(*builder, "{\"resourceType\": \"ServiceRequest\", \"status\": \"draft\", \"intent\": \"plan\", \"extension\": [");
    if target_t.count print_to_builder(*builder, "{\"url\": \"%\", \"valueDecimal\": %}", FHIR_EXT_TARGET_T, target_t);
    if source.count {
        if target_t.count append(*builder, ", ");
        print_to_builder(*builder, "{\"url\": \"%\", \"valueString\": \"%\"}", FHIR_EXT_SOURCE, source);
    }
    print_to_builder(*builder, "], \"code\": {\"coding\": [{\"system\": \"%\", \"code\": \"cabg-graft\"}]}", FHIR_CS_FINDING);
    if kind.count print_to_builder(*builder, ", \"orderDetail\": [{\"coding\": [{\"system\": \"%\", \"code\": \"%\"}]}]", FHIR_CS_GRAFT, kind);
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

    check(c.grafts.count == 0, "sample has no grafts");
    check(c.stenoses.count == 4, tprint("sample: 4 stenoses, got %", c.stenoses.count));
    if c.stenoses.count != 4 return;

    Expected :: struct { segment: Segment; pct: float; t: float; length: float; id: string; }
    expected := Expected.[
        .{.P_LAD, 80, 0.4,  8,   "hv-sten-plad"},
        .{.M_LCX, 75, 0.35, 6,   "hv-sten-mlcx"},
        .{.M_RCA, 90, 0.5,  10,  "hv-sten-mrca"},
        .{.D1,    40, 0.3,  4.5, "hv-sten-d1"},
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
    check(severity_band(c.stenoses[3].severity_pct) == .MINIMAL, "D1 40% is minimal");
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

    case_add_stenosis(c, .{segment = .P_LAD, t = 0.123456, severity_pct = 72.345, length_mm = 7.25, fhir_id = "obs-1"});
    case_add_stenosis(c, .{segment = .OM2,   t = 1,        severity_pct = 100,    length_mm = 3.3});   // no fhir id
    case_add_stenosis(c, .{segment = .R_PLB, t = 0,        severity_pct = 0,      length_mm = 12,  fhir_id = "obs-3"});

    case_add_graft(c, .{kind = .LIMA,   target_segment = .M_LAD, target_t = 0.42, fhir_id = "sr-lima"});
    case_add_graft(c, .{kind = .RIMA,   target_segment = .P_RCA, target_t = 0.9,  has_source_point = true, source_point = .{-25, 40.5, 30}});
    case_add_graft(c, .{kind = .SVG,    target_segment = .OM1,   target_t = 0.333333, has_source_point = true, source_point = .{12.345678, -3.25, 0.001}, fhir_id = "sr-svg"});
    case_add_graft(c, .{kind = .RADIAL, target_segment = .RAMUS, target_t = 0.05, fhir_id = "sr-radial"});
    case_add_graft(c, .{kind = .SVG,    target_segment = .D_RCA, target_t = 0.75});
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
    check(back.stenoses.count == 3 && back.grafts.count == 5, "round trip: counts");
    check(cases_equal(*original, *back), "export -> import gives an equal Case");

    for g: back.grafts  check(g.has_source_point == original.grafts[it_index].has_source_point, tprint("graft % has_source_point", it_index));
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
    check(json_array_count(json_get(root, "entry")) == 1 + 3 + 5, "one entry per resource");
    check(begins_with(text, "{\n  \"resourceType\": \"Bundle\",\n"), "pretty, 2-space indent");
    check(ends_with(text, "}\n"), "trailing newline");

    patient_url := json_get_string(root, "entry", 0, "fullUrl");
    check(begins_with(patient_url, "urn:uuid:") && patient_url.count == 9 + 36, tprint("urn:uuid fullUrl %", patient_url));
    uuid := slice(patient_url, 9, 36);
    check(uuid[8] == #char "-" && uuid[13] == #char "-" && uuid[14] == #char "4" && uuid[18] == #char "-" && uuid[23] == #char "-", "UUID v4 layout");
    variant := uuid[19];
    check(variant == #char "8" || variant == #char "9" || variant == #char "a" || variant == #char "b", "UUID variant");
    check(json_get_string(root, "entry", 1, "fullUrl") != patient_url, "fullUrls are unique");

    obs := json_get(root, "entry", 1, "resource");
    check(json_get_string(obs, "resourceType") == "Observation" && json_get_string(obs, "status") == "final", "Observation status final");
    check(json_get_string(obs, "subject", "reference") == patient_url, "Observation subject references the Patient fullUrl");
    check(json_get_string(obs, "bodySite", "coding", 0, "code") == "6", "Observation bodySite segment code");
    check(json_get_string(obs, "bodySite", "coding", 0, "display") == "Proximal LAD", "segment display");
    check(json_get_string(obs, "valueQuantity", "code") == "%" && json_get_string(obs, "valueQuantity", "system") == FHIR_UCUM, "valueQuantity UCUM %");
    severity, _ := json_get_number(obs, "valueQuantity", "value");
    check(json_number_text(severity) == "72.345", tprint("severity written shortest (%)", json_number_text(severity)));
    check(json_get_string(obs, "component", 1, "valueQuantity", "code") == "1", "position unit 1");
    check(json_get(json_get(root, "entry", 2, "resource"), "id") == null, "no id is written for an empty fhir_id");

    lima := json_get(root, "entry", 4, "resource");
    check(json_get_string(lima, "resourceType") == "ServiceRequest", "graft is a ServiceRequest");
    check(json_get_string(lima, "status") == "draft" && json_get_string(lima, "intent") == "plan", "draft plan");
    check(json_get_string(lima, "code", "text") == "LIMA to Mid LAD", tprint("code.text (%)", json_get_string(lima, "code", "text")));
    check(json_get_string(lima, "orderDetail", 0, "coding", 0, "code") == "LIMA", "orderDetail graft kind");
    check(json_get_string(lima, "bodySite", 0, "coding", 0, "code") == "7", "graft target segment");
    check(json_array_count(json_get(lima, "extension")) == 1, "LIMA without source: only the target extension");
    check(json_get_string(lima, "extension", 0, "url") == FHIR_EXT_TARGET_T, "target extension url");

    svg := json_get(root, "entry", 6, "resource");
    check(json_get_string(svg, "extension", 1, "url") == FHIR_EXT_SOURCE, "SVG source extension");
    check(json_get_string(svg, "extension", 1, "valueString") == "12.345678,-3.25,0.001",
          tprint("source point text (%)", json_get_string(svg, "extension", 1, "valueString")));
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
                            observation(segment = "17"), observation(segment = "7x")), *c);
    check(c.stenoses.count == 1 && c.stenoses[0].segment == .RAMUS, "only segment 17 is accepted");
    check(r.skipped_resources == 7, tprint("7 rejected findings (got %)", r.skipped_resources));
    check(has_warning(*r, "not built in v1"), "15/18 warning");
    check(has_warning(*r, "\"99\""), "99 warning");
    check(has_warning(*r, "no SCCT segment"), "missing segment warning");
    check(r.warnings.count == 7, tprint("one warning per rejection (got %)", r.warnings.count));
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
        check(g.kind == .SVG && g.target_segment == .M_LAD && g.has_source_point, "SVG with a source point");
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

    r = import_text(bundle(observation(), with_patient = false), *c);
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
