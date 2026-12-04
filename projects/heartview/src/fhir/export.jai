// Case -> FHIR R4 JSON Bundle (type "collection"). See docs/design.md §8.
//
// Layout: one Patient entry, one coronary-dominance Observation, then one
// Observation per stenosis, one ServiceRequest per graft and one Observation
// per collateral, in Case order, so export -> import gives a Case for which
// cases_equal is true. Every entry gets a fresh random
// "urn:uuid:<v4>" fullUrl and findings reference the Patient through it.
// A resource "id" is written only when the Case has a fhir_id for it (an empty
// fhir_id stays empty after the round trip). Floats are written as the
// shortest decimal that reads back as the same float32.
//
// The JSON tree is built in a Json_Arena; only the returned text is allocated
// with context.allocator.

#import "File";

// The Bundle as pretty JSON (2-space indent) with a trailing newline. The
// caller owns the string (context.allocator).
fhir_export_string :: (c: *Case) -> string {
    arena: Json_Arena;
    defer json_arena_release(*arena);

    root: *Json_Value;
    {
        push_allocator(json_arena_allocator(*arena));
        root = build_bundle(c);
    }
    text := json_write(root);
    result := sprint("%\n", text);
    free(text);
    return result;
}

// error is in temporary storage.
fhir_export_file :: (path: string, c: *Case) -> ok: bool, error: string {
    text := fhir_export_string(c);
    defer free(text);
    if !write_entire_file(path, text) return false, tprint("could not write the file '%'", path);
    return true, "";
}

// A random (version 4) UUID such as "3f2b8c1e-9a4d-4e7f-b2c3-5d6e7f8a9b0c",
// allocated in temporary storage. Not cryptographic.
fhir_new_uuid :: () -> string {
    a := next_random();
    b := next_random();
    a = (a & 0xffff_ffff_ffff_0fff) | 0x0000_0000_0000_4000;   // version 4
    b = (b & 0x3fff_ffff_ffff_ffff) | 0x8000_0000_0000_0000;   // variant 10xx
    hex :: (value: u64, digits: int) -> FormatInt #expand {
        return FormatInt.{value = value, base = 16, minimum_digits = digits};
    }
    return tprint("%-%-%-%-%",
                  hex(a >> 32, 8), hex((a >> 16) & 0xffff, 4), hex(a & 0xffff, 4),
                  hex(b >> 48, 4), hex(b & 0xffff_ffff_ffff, 12));
}

#scope_file

GRAFT_CODES    :: string.["LIMA", "RIMA", "SVG", "RADIAL"];
GRAFT_DISPLAYS :: string.["Left internal mammary artery", "Right internal mammary artery", "Saphenous vein graft", "Radial artery"];

random_state:  u64;
random_seeded: bool;

// splitmix64, seeded from the wall clock on first use.
next_random :: () -> u64 {
    if !random_seeded {
        nanoseconds := to_nanoseconds(current_time_consensus());
        random_state  = cast,no_check(u64) nanoseconds ^ 0x9e37_79b9_7f4a_7c15;
        random_seeded = true;
    }
    random_state += 0x9e37_79b9_7f4a_7c15;
    z := random_state;
    z = (z ^ (z >> 30)) * 0xbf58_476d_1ce4_e5b9;
    z = (z ^ (z >> 27)) * 0x94d0_49bb_1331_11eb;
    return z ^ (z >> 31);
}

str :: (s: string) -> *Json_Value { return json_new_string(s); }
num :: (f: float) -> *Json_Value { return json_new_number(json_number_from_float32(f)); }

float_text :: (f: float) -> string {
    return json_number_text(json_number_from_float32(f));
}

coding :: (system: string, code: string, display: string) -> *Json_Value {
    v := json_new_object();
    json_set(v, "system", str(system));
    json_set(v, "code", str(code));
    if display.count json_set(v, "display", str(display));
    return v;
}

// A CodeableConcept with one coding and an optional text.
concept :: (system: string, code: string, display: string, text := "") -> *Json_Value {
    v := json_new_object();
    codings := json_set(v, "coding", json_new_array());
    json_append(codings, coding(system, code, display));
    if text.count json_set(v, "text", str(text));
    return v;
}

quantity :: (value: float, unit: string, code: string) -> *Json_Value {
    v := json_new_object();
    json_set(v, "value", num(value));
    json_set(v, "unit", str(unit));
    json_set(v, "system", str(FHIR_UCUM));
    json_set(v, "code", str(code));
    return v;
}

segment_concept :: (s: Segment) -> *Json_Value {
    return concept(FHIR_CS_SEGMENT, segment_code(s), segment_name(s));
}

reference :: (url: string) -> *Json_Value {
    v := json_new_object();
    json_set(v, "reference", str(url));
    return v;
}

set_if :: (obj: *Json_Value, key: string, value: string) {
    if value.count json_set(obj, key, str(value));
}

add_entry :: (entries: *Json_Value, full_url: string, resource: *Json_Value) {
    entry := json_append(entries, json_new_object());
    json_set(entry, "fullUrl", str(full_url));
    json_set(entry, "resource", resource);
}

new_full_url :: () -> string {
    return tprint("urn:uuid:%", fhir_new_uuid());
}

build_bundle :: (c: *Case) -> *Json_Value {
    bundle := json_new_object();
    json_set(bundle, "resourceType", str("Bundle"));
    json_set(bundle, "type", str("collection"));
    entries := json_set(bundle, "entry", json_new_array());

    patient_url := new_full_url();
    add_entry(entries, patient_url, build_patient(*c.patient));
    add_entry(entries, new_full_url(), build_dominance(c.dominance, patient_url));
    for c.stenoses    add_entry(entries, new_full_url(), build_observation(it, patient_url));
    for c.grafts      add_entry(entries, new_full_url(), build_service_request(it, patient_url));
    for c.collaterals add_entry(entries, new_full_url(), build_collateral(it, patient_url));
    return bundle;
}

build_patient :: (p: *Patient) -> *Json_Value {
    v := json_new_object();
    json_set(v, "resourceType", str("Patient"));
    set_if(v, "id", p.fhir_id);
    if p.mrn.count {
        identifiers := json_set(v, "identifier", json_new_array());
        identifier := json_append(identifiers, json_new_object());
        json_set(identifier, "value", str(p.mrn));
    }
    if p.family_name.count || p.given_name.count {
        names := json_set(v, "name", json_new_array());
        name := json_append(names, json_new_object());
        set_if(name, "family", p.family_name);
        if p.given_name.count {
            given := json_set(name, "given", json_new_array());
            json_append(given, str(p.given_name));
        }
    }
    set_if(v, "gender", p.gender);
    set_if(v, "birthDate", p.birth_date);
    return v;
}

finding_component :: (components: *Json_Value, code: string, display: string) -> *Json_Value {
    component := json_append(components, json_new_object());
    json_set(component, "code", concept(FHIR_CS_FINDING, code, display));
    return component;
}

build_dominance :: (d: Dominance, patient_url: string) -> *Json_Value {
    v := json_new_object();
    json_set(v, "resourceType", str("Observation"));
    json_set(v, "status", str("final"));
    json_set(v, "code", concept(FHIR_CS_FINDING, FHIR_CODE_DOMINANCE, "Coronary dominance"));
    json_set(v, "subject", reference(patient_url));
    display := ifx d == .LEFT then "Left dominance" else "Right dominance";
    json_set(v, "valueCodeableConcept", concept(FHIR_CS_DOMINANCE, dominance_code(d), display));
    return v;
}

build_collateral :: (k: Collateral, patient_url: string) -> *Json_Value {
    flow_code := ifx k.flow == .ANTEGRADE then "antegrade" else "retrograde";
    v := json_new_object();
    json_set(v, "resourceType", str("Observation"));
    set_if(v, "id", k.fhir_id);
    json_set(v, "status", str("final"));
    json_set(v, "code", concept(FHIR_CS_FINDING, FHIR_CODE_COLLATERAL, "Coronary collateral",
                                tprint("% to % (%)", segment_name(k.from_segment), segment_name(k.to_segment), flow_code)));
    json_set(v, "subject", reference(patient_url));

    components := json_set(v, "component", json_new_array());
    from := finding_component(components, FHIR_CODE_COLLATERAL_FROM, "Collateral donor segment");
    json_set(from, "valueCodeableConcept", segment_concept(k.from_segment));
    from_t := finding_component(components, FHIR_CODE_COLLATERAL_FROM_POSITION, "Donor position along segment");
    json_set(from_t, "valueQuantity", quantity(k.from_t, "1", "1"));
    to := finding_component(components, FHIR_CODE_COLLATERAL_TO, "Collateral recipient segment");
    json_set(to, "valueCodeableConcept", segment_concept(k.to_segment));
    to_t := finding_component(components, FHIR_CODE_COLLATERAL_TO_POSITION, "Recipient position along segment");
    json_set(to_t, "valueQuantity", quantity(k.to_t, "1", "1"));
    flow := finding_component(components, FHIR_CODE_COLLATERAL_FLOW, "Collateral flow direction");
    json_set(flow, "valueCodeableConcept", concept(FHIR_CS_COLLATERAL_FLOW, flow_code, ifx k.flow == .ANTEGRADE then "Antegrade" else "Retrograde"));
    if k.rentrop_grade >= 0 {
        grade := finding_component(components, FHIR_CODE_RENTROP, "Rentrop grade");
        json_set(grade, "valueInteger", json_new_number(cast(float64) k.rentrop_grade));
    }
    return v;
}

build_observation :: (s: Stenosis, patient_url: string) -> *Json_Value {
    v := json_new_object();
    json_set(v, "resourceType", str("Observation"));
    set_if(v, "id", s.fhir_id);
    json_set(v, "status", str("final"));
    json_set(v, "code", concept(FHIR_CS_FINDING, FHIR_CODE_STENOSIS, "Coronary artery stenosis",
                                tprint("% stenosis", segment_name(s.segment))));
    json_set(v, "subject", reference(patient_url));
    json_set(v, "bodySite", segment_concept(s.segment));
    json_set(v, "valueQuantity", quantity(s.severity_pct, "%", "%"));

    components := json_set(v, "component", json_new_array());
    length := json_append(components, json_new_object());
    json_set(length, "code", concept(FHIR_CS_FINDING, FHIR_CODE_STENOSIS_LENGTH, "Stenosis length"));
    json_set(length, "valueQuantity", quantity(s.length_mm, "mm", "mm"));
    position := json_append(components, json_new_object());
    json_set(position, "code", concept(FHIR_CS_FINDING, FHIR_CODE_POSITION, "Position along segment"));
    json_set(position, "valueQuantity", quantity(s.t, "1", "1"));
    return v;
}

build_service_request :: (g: Graft, patient_url: string) -> *Json_Value {
    kind_index := cast(int) g.kind;
    kind_code    := ifx kind_index < GRAFT_CODES.count then GRAFT_CODES[kind_index] else "";
    kind_display := ifx kind_index < GRAFT_CODES.count then GRAFT_DISPLAYS[kind_index] else "";

    v := json_new_object();
    json_set(v, "resourceType", str("ServiceRequest"));
    set_if(v, "id", g.fhir_id);

    extensions := json_set(v, "extension", json_new_array());
    target := json_append(extensions, json_new_object());
    json_set(target, "url", str(FHIR_EXT_TARGET_T));
    json_set(target, "valueDecimal", num(g.target_t));
    if g.has_source_point {
        source := json_append(extensions, json_new_object());
        json_set(source, "url", str(FHIR_EXT_SOURCE));
        p := g.source_point;
        json_set(source, "valueString", str(tprint("%,%,%", float_text(p.x), float_text(p.y), float_text(p.z))));
    }

    json_set(v, "status", str("draft"));
    json_set(v, "intent", str("plan"));
    json_set(v, "code", concept(FHIR_CS_FINDING, FHIR_CODE_GRAFT, "Coronary artery bypass graft",
                                tprint("% to %", graft_display_name(g), segment_name(g.target_segment))));
    order_details := json_set(v, "orderDetail", json_new_array());
    json_append(order_details, concept(FHIR_CS_GRAFT, kind_code, kind_display));
    if graft_is_mammary(g.kind) {
        free := g.configuration == .FREE;
        json_append(order_details, concept(FHIR_CS_GRAFT_CONFIGURATION, ifx free then "free" else "in-situ",
                                           ifx free then "Free graft" else "In situ graft"));
    }
    json_set(v, "subject", reference(patient_url));
    body_sites := json_set(v, "bodySite", json_new_array());
    json_append(body_sites, segment_concept(g.target_segment));
    return v;
}
