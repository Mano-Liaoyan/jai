// FHIR R4 JSON Bundle -> Case. See docs/design.md §8.
//
// The importer never crashes on bad input and never half-updates the Case:
// it maps the bundle into a temporary Case and swaps it in only when there
// are no errors. Warnings do not make the import fail.
//
// skipped_resources counts every resource in the bundle that did not become
// part of the Case: unknown resource types, Observations that are not a
// stenosis, collateral or dominance finding, ServiceRequests without the graft
// code, extra Patients, extra or unreadable dominance Observations, and
// findings rejected with a warning (a missing or non-SYNTAX segment, another
// patient's subject, a missing value...). A finding on a segment the case's
// dominance lacks is kept, with a warning (segment_from_concept).
//
// Dominance is read first (in a pre-pass), so findings can be checked against
// it wherever the dominance Observation sits in the bundle. Without one the
// Case is right-dominant, with a warning.
//
// Import_Result owns its strings (heap); release them with import_result_free.

#import "File";

FHIR_CS_FINDING   :: "http://heartview.local/fhir/CodeSystem/finding";
FHIR_CS_SEGMENT   :: "http://heartview.local/fhir/CodeSystem/syntax-segment";
FHIR_CS_GRAFT     :: "http://heartview.local/fhir/CodeSystem/graft-kind";
FHIR_CS_GRAFT_CONFIGURATION :: "http://heartview.local/fhir/CodeSystem/graft-configuration";   // in-situ | free (LIMA / RIMA)
FHIR_CS_COLLATERAL_FLOW :: "http://heartview.local/fhir/CodeSystem/collateral-flow";
FHIR_CS_DOMINANCE       :: "http://heartview.local/fhir/CodeSystem/coronary-dominance";
FHIR_EXT_SOURCE   :: "http://heartview.local/fhir/StructureDefinition/graft-source-point";
FHIR_EXT_TARGET_T :: "http://heartview.local/fhir/StructureDefinition/graft-target-position";
FHIR_UCUM         :: "http://unitsofmeasure.org";

FHIR_CODE_STENOSIS        :: "coronary-stenosis";
FHIR_CODE_STENOSIS_LENGTH :: "stenosis-length";
FHIR_CODE_POSITION        :: "segment-position";
FHIR_CODE_GRAFT           :: "cabg-graft";
FHIR_CODE_COLLATERAL      :: "coronary-collateral";
FHIR_CODE_COLLATERAL_FROM :: "collateral-from";
FHIR_CODE_COLLATERAL_TO   :: "collateral-to";
FHIR_CODE_COLLATERAL_FROM_POSITION :: "collateral-from-position";
FHIR_CODE_COLLATERAL_TO_POSITION   :: "collateral-to-position";
FHIR_CODE_COLLATERAL_FLOW :: "collateral-flow";
FHIR_CODE_RENTROP         :: "rentrop-grade";
FHIR_CODE_DOMINANCE       :: "coronary-dominance";

FHIR_DEFAULT_POSITION :: 0.5;   // used when a finding has no position

Import_Result :: struct {
    ok:                bool;
    errors:            [..] string;
    warnings:          [..] string;
    skipped_resources: int;
}

import_result_free :: (r: *Import_Result) {
    for r.errors   free(it);
    for r.warnings free(it);
    array_reset(*r.errors);
    array_reset(*r.warnings);
}

// On any failure (unreadable file, malformed JSON, not a usable Bundle) the
// Case is left untouched.
fhir_import_file :: (path: string, c: *Case) -> Import_Result {
    text, read_ok := read_entire_file(path, log_errors = false);
    if !read_ok {
        result: Import_Result;
        array_add(*result.errors, sprint("could not read the file '%'", path));
        return result;
    }
    defer free(text);
    return fhir_import_string(text, c);
}

fhir_import_string :: (text: string, c: *Case) -> Import_Result {
    result: Import_Result;

    arena: Json_Arena;
    defer json_arena_release(*arena);

    root: *Json_Value;
    parsed: bool;
    parse_error: Json_Error;
    {
        push_allocator(json_arena_allocator(*arena));
        root, parsed, parse_error = json_parse(text);
    }
    if !parsed {
        array_add(*result.errors, sprint("malformed JSON at %", json_error_string(parse_error)));
        return result;
    }

    // Everything below allocates on the caller's allocator: the temp Case and
    // the result strings must outlive the arena.
    temp_case: Case;
    import_bundle(root, *temp_case, *result);
    if result.errors.count {
        case_reset(*temp_case);
        return result;
    }

    case_reset(c);
    revision := c.revision;
    c.* = temp_case;
    c.revision = revision + 1;
    result.ok = true;
    return result;
}

#scope_file

ACCEPTED_BUNDLE_TYPES :: string.["collection", "transaction", "document", "searchset"];

Import_State :: struct {
    result:           *Import_Result;
    tmp:              *Case;
    has_patient:      bool;
    patient_full_url: string;
    patient_id:       string;
}

warn :: (state: *Import_State, format: string, args: .. Any) {
    array_add(*state.result.warnings, sprint(format, ..args));
}

skip :: (state: *Import_State, format: string, args: .. Any) {
    warn(state, format, ..args);
    state.result.skipped_resources += 1;
}

import_bundle :: (root: *Json_Value, tmp: *Case, result: *Import_Result) {
    if root.type != .OBJECT {
        array_add(*result.errors, sprint("expected a FHIR Bundle object, found a JSON %", root.type));
        return;
    }
    resource_type := json_get_string(root, "resourceType");
    if resource_type != "Bundle" {
        array_add(*result.errors, sprint("expected resourceType \"Bundle\", found \"%\"", resource_type));
        return;
    }
    bundle_type, has_type := json_get_string(root, "type");
    if !has_type || !array_find(ACCEPTED_BUNDLE_TYPES, bundle_type) {
        array_add(*result.errors, sprint("unsupported Bundle type \"%\" (expected collection, transaction, document or searchset)", bundle_type));
        return;
    }

    state: Import_State;
    state.result = result;
    state.tmp    = tmp;

    entries := json_object_get(root, "entry");
    if !entries {
        warn(*state, "the Bundle has no entries");
        return;
    }
    if entries.type != .ARRAY {
        array_add(*result.errors, copy_string("Bundle.entry is not an array"));
        return;
    }

    // Pass 1: the (first) Patient, so references can be resolved in any order.
    patient_entry := -1;
    for entry: entries.array {
        resource := json_object_get(entry, "resource");
        if json_get_string(resource, "resourceType") != "Patient" continue;
        patient_entry = it_index;
        state.has_patient      = true;
        state.patient_full_url = json_get_string(entry, "fullUrl");
        state.patient_id       = json_get_string(resource, "id");
        import_patient(*state, resource);
        break;
    }
    if !state.has_patient warn(*state, "the Bundle has no Patient resource");

    // Pass 1b: dominance, so findings can be checked against it in any order.
    has_dominance := false;
    for entry: entries.array {
        resource := json_object_get(entry, "resource");
        if json_get_string(resource, "resourceType") != "Observation" continue;
        if !has_code(json_object_get(resource, "code"), FHIR_CS_FINDING, FHIR_CODE_DOMINANCE) continue;
        label := resource_label(resource, it_index);
        if has_dominance {
            skip(*state, "% is an additional coronary-dominance Observation; only the first one is used", label);
            continue;
        }
        if import_dominance(*state, resource, label)  has_dominance = true;
    }
    if !has_dominance warn(*state, "the Bundle has no coronary-dominance Observation; assuming right dominance");

    // Pass 2: findings in bundle order.
    for entry: entries.array {
        resource := json_object_get(entry, "resource");
        if !resource || resource.type != .OBJECT {
            skip(*state, "entry % has no resource object; skipped", it_index);
            continue;
        }
        type := json_get_string(resource, "resourceType");
        label := resource_label(resource, it_index);
        if type == {
            case "Patient";
                if it_index != patient_entry  skip(*state, "% is an additional Patient; only the first one is imported", label);
            case "Observation";
                code := json_object_get(resource, "code");
                if has_code(code, FHIR_CS_FINDING, FHIR_CODE_DOMINANCE)  continue;   // handled in pass 1b
                if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL) import_collateral(*state, resource, label);
                else                                                     import_stenosis(*state, resource, label);
            case "ServiceRequest"; import_graft(*state, resource, label);
            case;                  state.result.skipped_resources += 1;   // unknown or irrelevant type
        }
    }
}

resource_label :: (resource: *Json_Value, entry_index: int) -> string {
    type := json_get_string(resource, "resourceType");
    if !type.count type = "resource";
    id, has_id := json_get_string(resource, "id");
    if has_id && id.count return tprint("%/%", type, id);
    return tprint("% (entry %)", type, entry_index);
}

import_patient :: (state: *Import_State, resource: *Json_Value) {
    p: Patient;
    p.fhir_id     = json_get_string(resource, "id");
    p.mrn         = json_get_string(resource, "identifier", 0, "value");
    p.family_name = json_get_string(resource, "name", 0, "family");
    p.given_name  = json_get_string(resource, "name", 0, "given", 0);
    p.birth_date  = json_get_string(resource, "birthDate");
    p.gender      = json_get_string(resource, "gender");
    case_set_patient(state.tmp, p);
}

// True when the subject points at the imported Patient (Patient/<id>, a full
// URL ending in /Patient/<id>, or the Patient entry's fullUrl such as
// urn:uuid:...). A missing subject is accepted with a warning.
subject_ok :: (state: *Import_State, resource: *Json_Value, label: string) -> bool {
    reference, has_reference := json_get_string(resource, "subject", "reference");
    if !has_reference || !reference.count {
        warn(state, "% has no subject reference; assigned to the bundle's patient", label);
        return true;
    }
    if state.has_patient {
        if state.patient_full_url.count && reference == state.patient_full_url return true;
        if state.patient_id.count {
            relative := tprint("Patient/%", state.patient_id);
            if reference == relative return true;
            if ends_with(reference, tprint("/%", relative)) return true;
        }
    }
    skip(state, "% references \"%\", which is not the bundle's Patient; skipped", label, reference);
    return false;
}

// Codings of a CodeableConcept, or of every concept when given an array of them
// (ServiceRequest.bodySite and orderDetail are arrays, Observation.bodySite is not).
find_code :: (concept: *Json_Value, system: string) -> code: string, found: bool {
    if !concept return "", false;
    if concept.type == .ARRAY {
        for concept.array {
            inner_code, inner_found := find_code(it, system);
            if inner_found return inner_code, true;
        }
        return "", false;
    }
    codings := json_object_get(concept, "coding");
    if !codings || codings.type != .ARRAY return "", false;
    for codings.array {
        if json_get_string(it, "system") != system continue;
        code, has_code := json_get_string(it, "code");
        if has_code return code, true;
    }
    return "", false;
}

has_code :: (concept: *Json_Value, system: string, code: string) -> bool {
    if !concept return false;
    if concept.type == .ARRAY {
        for concept.array  if has_code(it, system, code)  return true;
        return false;
    }
    codings := json_object_get(concept, "coding");
    if !codings || codings.type != .ARRAY return false;
    for codings.array {
        if json_get_string(it, "system") == system && json_get_string(it, "code") == code return true;
    }
    return false;
}

// Rejects (with a warning, counted as skipped) anything that is not a SYNTAX
// segment: missing or an unknown code. A segment the case's dominance lacks (15 in
// right dominance, 4/16 in left dominance) is kept with a warning: the finding stays
// in the Case, isn't drawn or picked, exports as usual and shows again when the
// dominance is switched. `what` names the element in the warnings ("bodySite",
// "collateral-from").
segment_from_concept :: (state: *Import_State, concept: *Json_Value, label: string, what: string) -> Segment, bool {
    code, found := find_code(concept, FHIR_CS_SEGMENT);
    if !found {
        skip(state, "% has no SYNTAX segment in %; skipped", label, what);
        return .NONE, false;
    }
    segment, ok := segment_from_code(code);
    if !ok {
        skip(state, "% has segment code \"%\" in %, which is not a SYNTAX segment; skipped", label, code, what);
        return .NONE, false;
    }
    dominance := state.tmp.dominance;
    if !segment_exists(segment, dominance) {
        warn(state, "% is on segment % (%), which is not shown in % dominance; kept",
             label, segment_code(segment), segment_name(segment), dominance_code(dominance));
    }
    return segment, true;
}

segment_from_resource :: (state: *Import_State, resource: *Json_Value, label: string) -> Segment, bool {
    segment, ok := segment_from_concept(state, json_object_get(resource, "bodySite"), label, "bodySite");
    return segment, ok;
}

clamp_with_warning :: (state: *Import_State, value: float64, low: float64, high: float64, what: string, label: string) -> float {
    if value >= low && value <= high return cast(float) value;
    clamped := ifx value < low then low else high;
    warn(state, "% has % %; clamped to %", label, what, json_number_text(value), json_number_text(clamped));
    return cast(float) clamped;
}

import_stenosis :: (state: *Import_State, resource: *Json_Value, label: string) {
    if !has_code(json_object_get(resource, "code"), FHIR_CS_FINDING, FHIR_CODE_STENOSIS) {
        skip(state, "% is not a coronary-stenosis, coronary-collateral or coronary-dominance finding; skipped", label);
        return;
    }
    if !subject_ok(state, resource, label) return;
    segment, segment_ok := segment_from_resource(state, resource, label);
    if !segment_ok return;

    severity, has_severity := json_get_number(resource, "valueQuantity", "value");
    if !has_severity {
        skip(state, "% has no numeric valueQuantity.value (severity); skipped", label);
        return;
    }

    s: Stenosis;
    s.segment      = segment;
    s.severity_pct = clamp_with_warning(state, severity, 0, 100, "severity", label);
    whole := severity_quantize(s.severity_pct);
    if whole != s.severity_pct {
        warn(state, "% has severity % %; rounded to % % (whole percent)", label, json_number_text(severity), "%", json_number_text(whole), "%");
        s.severity_pct = whole;
    }
    s.fhir_id      = json_get_string(resource, "id");

    has_position := false;
    for component: json_array_items(json_object_get(resource, "component")) {
        code := json_object_get(component, "code");
        value, has_value := json_get_number(component, "valueQuantity", "value");
        if has_code(code, FHIR_CS_FINDING, FHIR_CODE_STENOSIS_LENGTH) {
            if !has_value {
                warn(state, "% has a stenosis-length without a value; using % mm", label, s.length_mm);
            } else {
                s.length_mm = clamp_with_warning(state, value, STENOSIS_LENGTH_MIN_MM, STENOSIS_LENGTH_MAX_MM, "stenosis length (mm)", label);
            }
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_POSITION) && has_value {
            s.t = clamp_with_warning(state, value, 0, 1, "segment-position", label);
            has_position = true;
        }
    }
    if !has_position {
        s.t = FHIR_DEFAULT_POSITION;
        warn(state, "% has no segment-position; using %", label, FHIR_DEFAULT_POSITION);
    }

    case_add_stenosis(state.tmp, s);
}

import_graft :: (state: *Import_State, resource: *Json_Value, label: string) {
    if !has_code(json_object_get(resource, "code"), FHIR_CS_FINDING, FHIR_CODE_GRAFT) {
        skip(state, "% is not a cabg-graft plan; skipped", label);
        return;
    }
    if !subject_ok(state, resource, label) return;

    kind_code, has_kind := find_code(json_object_get(resource, "orderDetail"), FHIR_CS_GRAFT);
    if !has_kind {
        skip(state, "% has no graft kind in orderDetail; skipped", label);
        return;
    }
    g: Graft;
    if kind_code == {
        case "LIMA";   g.kind = .LIMA;
        case "RIMA";   g.kind = .RIMA;
        case "SVG";    g.kind = .SVG;
        case "RADIAL"; g.kind = .RADIAL;
        case;
            skip(state, "% has unknown graft kind \"%\"; skipped", label, kind_code);
            return;
    }

    configuration_code, has_configuration := find_code(json_object_get(resource, "orderDetail"), FHIR_CS_GRAFT_CONFIGURATION);
    if has_configuration && graft_is_mammary(g.kind) {
        lower := to_lower_copy(configuration_code,, temp);
        if lower == "free"          g.configuration = .FREE;
        else if lower != "in-situ"  warn(state, "% has graft configuration \"%\" (expected in-situ or free); using in-situ", label, configuration_code);
    }

    segment, segment_ok := segment_from_resource(state, resource, label);
    if !segment_ok return;
    g.target_segment = segment;
    g.fhir_id        = json_get_string(resource, "id");

    has_target := false;
    for extension: json_array_items(json_object_get(resource, "extension")) {
        url := json_get_string(extension, "url");
        if url == FHIR_EXT_TARGET_T {
            value, ok := json_get_number(extension, "valueDecimal");
            if ok {
                g.target_t = clamp_with_warning(state, value, 0, 1, "target position", label);
                has_target = true;
            }
        } else if url == FHIR_EXT_SOURCE {
            text, ok := json_get_string(extension, "valueString");
            point, point_ok := parse_point(text);
            if ok && point_ok && !source_point_in_range(point) {
                warn(state, "% has graft source point \"%\" outside +-% mm; using the default source", label, text, FHIR_MAX_SOURCE_MM);
            } else if ok && point_ok {
                g.source_point     = point;
                g.has_source_point = true;
            } else {
                warn(state, "% has an unreadable graft source point \"%\"; using the default source", label, text);
            }
        }
    }
    if !has_target {
        g.target_t = FHIR_DEFAULT_POSITION;
        warn(state, "% has no target position; using %", label, FHIR_DEFAULT_POSITION);
    }

    case_add_graft(state.tmp, g);
}

// The first coronary-dominance Observation. False (skipped, with a warning)
// when it is unreadable or belongs to another patient.
import_dominance :: (state: *Import_State, resource: *Json_Value, label: string) -> bool {
    if !subject_ok(state, resource, label) return false;
    code, found := find_code(json_object_get(resource, "valueCodeableConcept"), FHIR_CS_DOMINANCE);
    if !found {
        // Lenient: also accept a plain valueString.
        code, found = json_get_string(resource, "valueString");
    }
    if !found {
        skip(state, "% has no dominance in valueCodeableConcept; skipped", label);
        return false;
    }
    dominance, ok := dominance_from_code(code);
    if !ok {
        skip(state, "% has dominance \"%\" (expected right or left); skipped", label, code);
        return false;
    }
    case_set_dominance(state.tmp, dominance);
    return true;
}

import_collateral :: (state: *Import_State, resource: *Json_Value, label: string) {
    if !subject_ok(state, resource, label) return;

    k: Collateral;
    k.fhir_id = json_get_string(resource, "id");
    from_concept, to_concept: *Json_Value;
    has_from_t, has_to_t, has_flow, has_grade: bool;
    grade: float64;

    for component: json_array_items(json_object_get(resource, "component")) {
        code := json_object_get(component, "code");
        number, has_number := json_get_number(component, "valueQuantity", "value");
        if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL_FROM) {
            from_concept = json_object_get(component, "valueCodeableConcept");
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL_TO) {
            to_concept = json_object_get(component, "valueCodeableConcept");
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL_FROM_POSITION) && has_number {
            k.from_t = clamp_with_warning(state, number, 0, 1, "collateral-from-position", label);
            has_from_t = true;
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL_TO_POSITION) && has_number {
            k.to_t = clamp_with_warning(state, number, 0, 1, "collateral-to-position", label);
            has_to_t = true;
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_COLLATERAL_FLOW) {
            flow, found := find_code(json_object_get(component, "valueCodeableConcept"), FHIR_CS_COLLATERAL_FLOW);
            if !found  flow, found = json_get_string(component, "valueString");   // lenient
            lower := to_lower_copy(flow,, temp);
            if lower == "antegrade"       { k.flow = .ANTEGRADE;  has_flow = true; }
            else if lower == "retrograde" { k.flow = .RETROGRADE; has_flow = true; }
            else if found  warn(state, "% has unknown collateral flow \"%\"", label, flow);
        } else if has_code(code, FHIR_CS_FINDING, FHIR_CODE_RENTROP) {
            grade, has_grade = json_get_number(component, "valueInteger");
            if !has_grade  warn(state, "% has a rentrop-grade without a valueInteger; not graded", label);
        }
    }

    if !from_concept {
        skip(state, "% has no collateral-from segment; skipped", label);
        return;
    }
    if !to_concept {
        skip(state, "% has no collateral-to segment; skipped", label);
        return;
    }
    from_ok, to_ok: bool;
    k.from_segment, from_ok = segment_from_concept(state, from_concept, label, "collateral-from");
    if !from_ok return;
    k.to_segment, to_ok = segment_from_concept(state, to_concept, label, "collateral-to");
    if !to_ok return;

    if !has_from_t {
        k.from_t = FHIR_DEFAULT_POSITION;
        warn(state, "% has no collateral-from-position; using %", label, FHIR_DEFAULT_POSITION);
    }
    if !has_to_t {
        k.to_t = FHIR_DEFAULT_POSITION;
        warn(state, "% has no collateral-to-position; using %", label, FHIR_DEFAULT_POSITION);
    }
    if !has_flow {
        k.flow = .RETROGRADE;
        warn(state, "% has no readable collateral-flow; assuming retrograde", label);
    }
    if has_grade {
        if grade >= 0 && grade <= 3 && grade == cast(float64) cast(int) grade {
            k.rentrop_grade = cast(s8) grade;
        } else {
            warn(state, "% has Rentrop grade %, expected an integer 0..3; not graded", label, json_number_text(grade));
        }
    }

    case_add_collateral(state.tmp, k);
}

// "x,y,z" in millimeters; spaces around the numbers are allowed.
parse_point :: (text: string) -> Vector3, bool {
    result: Vector3;
    rest := text;
    for axis: 0..2 {
        comma := find_index_from_left(rest, ",");
        part := rest;
        if axis < 2 {
            if comma < 0 return .{}, false;
            part = slice(rest, 0, comma);
            rest = slice(rest, comma + 1, rest.count - comma - 1);
        } else if comma >= 0 {
            return .{}, false;
        }
        part = trim(part);
        value, ok, remainder := string_to_float64(part);
        if !part.count || !ok || remainder.count || value != value return .{}, false;
        result.component[axis] = cast(float) value;
    }
    return result, true;
}

// Source points are model mm around the heart; anything finite within this box is accepted.
FHIR_MAX_SOURCE_MM :: 500.0;
source_point_in_range :: (p: Vector3) -> bool {
    for p.component  if !(abs(it) <= FHIR_MAX_SOURCE_MM) return false;   // also false for NaN and Inf
    return true;
}

// The elements of an array value, or an empty view for anything else.
json_array_items :: (v: *Json_Value) -> [] *Json_Value {
    empty: [] *Json_Value;
    if !v || v.type != .ARRAY return empty;
    return v.array;
}
