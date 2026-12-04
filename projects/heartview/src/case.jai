// Case data model: the patient, dominance, stenoses, planned grafts and
// collaterals. This is the contract shared by every area. See docs/design.md
// §4.
//
// Src-loading convention (applies to every file under src/):
//   - src files are pulled in with #load, never #import'ed as modules.
//   - The loader (src/main.jai for the app, the generated main in
//     tests/build_tests.jai for the tests) does
//         #import "Basic";
//         #import "Math";
//     before loading src files, so every src file may rely on Basic and Math.
//   - A src file that needs another *standard* module (String, File, Sort, ...)
//     #imports it itself at the top of that file. Duplicate imports are harmless.
//   - Headless files (case.jai, mesh.jai, anatomy/, analysis/, fhir/,
//     interact/picking.jai, interact/camera.jai, ui/font_file.jai) must never import Vulkan, ImGui, Window_Creation,
//     Input or anything else that needs a window or a GPU: they are compiled
//     into the test executable.

#load "segments.jai";   // Segment, Dominance and the SYNTAX topology (§3.1)

// Stenosis bands (§6): 0-39 mild, 40-69 moderate, 70-100 severe. A 100%
// lesion is SEVERE and is_occluded.
Severity_Band :: enum u8 { MILD; MODERATE; SEVERE; }
SIGNIFICANT_STENOSIS_PCT    :: 70.0;
SIGNIFICANT_LM_STENOSIS_PCT :: 50.0;   // the left main (segment 5) is significant from 50 %
MODERATE_STENOSIS_PCT       :: 40.0;

// Stenosis length range, mm: the tools, the sliders and the FHIR import all clamp to it.
STENOSIS_LENGTH_MIN_MM :: 0.5;
STENOSIS_LENGTH_MAX_MM :: 40.0;

// Flow-limiting by the clinical convention: >= 50 % in the left main, >= 70 % elsewhere.
stenosis_is_significant :: (segment: Segment, pct: float) -> bool {
    threshold := ifx segment == .LM then SIGNIFICANT_LM_STENOSIS_PCT else SIGNIFICANT_STENOSIS_PCT;
    return pct >= threshold;
}

// Severity is stored in whole percent, 0..100, so the % shown always matches the
// band, the occlusion test and the perfusion rule.
severity_quantize :: (pct: float) -> float {
    return clamp(floor(pct + 0.5), 0, 100);
}

severity_band :: (pct: float) -> Severity_Band {
    if pct >= SIGNIFICANT_STENOSIS_PCT return .SEVERE;
    if pct >= MODERATE_STENOSIS_PCT    return .MODERATE;
    return .MILD;
}

is_occluded :: (pct: float) -> bool {
    return pct >= 100;
}

Stenosis :: struct {
    id:           u32;
    segment:      Segment;
    t:            float;    // 0..1 along the segment centerline (arc-length parameter)
    severity_pct: float;    // 0..100 diameter reduction, whole percent (severity_quantize)
    length_mm:    float = 6;
    fhir_id:      string;   // source Observation id; "" if created in app
}

Graft_Kind   :: enum u8 { LIMA; RIMA; SVG; RADIAL; }
// LIMA / RIMA only: IN_SITU keeps the mammary origin, FREE is anastomosed to the aorta
// like an SVG. SVG / RADIAL are always aorto-coronary (the field is ignored for them).
Graft_Configuration :: enum u8 { IN_SITU; FREE; }
Graft :: struct {
    id:             u32;
    kind:           Graft_Kind;
    configuration:  Graft_Configuration;
    source_point:   Vector3;  // model space; meaningful for aorto-coronary grafts (graft_is_aortic)
    has_source_point: bool;   // false -> anatomy supplies the default source
    target_segment: Segment;
    target_t:       float;    // 0..1 anastomosis position
    fhir_id:        string;
}

graft_is_mammary :: (kind: Graft_Kind) -> bool {
    return kind == .LIMA || kind == .RIMA;
}

// True when the proximal anastomosis is on the aorta: SVG, RADIAL and a free LIMA / RIMA.
graft_is_aortic :: (g: Graft) -> bool {
    return !graft_is_mammary(g.kind) || g.configuration == .FREE;
}

// "LIMA", "Free RIMA", "SVG".
graft_display_name :: (g: Graft) -> string {
    name: string;
    if g.kind == {
        case .LIMA; name = "LIMA";
        case .RIMA; name = "RIMA";
        case .SVG;  name = "SVG";
        case;       name = "RADIAL";
    }
    if graft_is_mammary(g.kind) && g.configuration == .FREE  return tprint("Free %", name);
    return name;
}

Patient :: struct { fhir_id, mrn, family_name, given_name, birth_date, gender: string; }

Collateral_Flow :: enum u8 { ANTEGRADE; RETROGRADE; }
Collateral :: struct {
    id: u32;
    from_segment: Segment; from_t: float;   // donor
    to_segment:   Segment; to_t:   float;   // recipient
    flow: Collateral_Flow;
    rentrop_grade: s8 = -1;                 // 0..3, -1 = not graded
    fhir_id: string;
}

Case :: struct {
    patient:     Patient;
    dominance:   Dominance;   // RIGHT by default
    stenoses:    [..] Stenosis;
    grafts:      [..] Graft;
    collaterals: [..] Collateral;
    next_id:     u32 = 1;
    revision: u64;   // bumped by every mutating proc; consumers rebuild when it changes
}

// Mutators: all bump revision. Case owns copies of all strings (copy_string).

// Frees everything the Case owns and empties it. next_id goes back to 1, but
// revision keeps increasing so consumers still see the change.
case_reset :: (c: *Case) {
    free_patient_strings(*c.patient);
    c.patient = .{};
    for c.stenoses free_owned(it.fhir_id);
    for c.grafts   free_owned(it.fhir_id);
    for c.collaterals free_owned(it.fhir_id);
    array_reset(*c.stenoses);
    array_reset(*c.grafts);
    array_reset(*c.collaterals);
    c.dominance = .RIGHT;
    c.next_id = 1;
    case_touch(c);
}

// Assigns a fresh id (the incoming s.id is ignored) and returns it.
// Stores the severity in whole percent and the length within the stenosis range.
case_add_stenosis :: (c: *Case, s: Stenosis) -> u32 {
    copy := s;
    copy.severity_pct = severity_quantize(s.severity_pct);
    copy.length_mm    = clamp(s.length_mm, STENOSIS_LENGTH_MIN_MM, STENOSIS_LENGTH_MAX_MM);
    copy.id      = take_id(c);
    copy.fhir_id = copy_string(s.fhir_id);
    array_add(*c.stenoses, copy);
    case_touch(c);
    return copy.id;
}

// Removes while keeping the order of the remaining stenoses. False if id is missing.
case_remove_stenosis :: (c: *Case, id: u32) -> bool {
    for c.stenoses {
        if it.id != id continue;
        free_owned(it.fhir_id);
        array_ordered_remove_by_index(*c.stenoses, it_index);
        case_touch(c);
        return true;
    }
    return false;
}

// Null if missing. The caller edits through the pointer, then calls case_touch.
// If you replace fhir_id this way, assign a copy_string and free the old one.
case_find_stenosis :: (c: *Case, id: u32) -> *Stenosis {
    for * c.stenoses  if it.id == id  return it;
    return null;
}

// Assigns a fresh id (the incoming g.id is ignored) and returns it.
case_add_graft :: (c: *Case, g: Graft) -> u32 {
    copy := g;
    copy.id      = take_id(c);
    copy.fhir_id = copy_string(g.fhir_id);
    array_add(*c.grafts, copy);
    case_touch(c);
    return copy.id;
}

// Removes while keeping the order of the remaining grafts. False if id is missing.
case_remove_graft :: (c: *Case, id: u32) -> bool {
    for c.grafts {
        if it.id != id continue;
        free_owned(it.fhir_id);
        array_ordered_remove_by_index(*c.grafts, it_index);
        case_touch(c);
        return true;
    }
    return false;
}

// Null if missing. The caller edits through the pointer, then calls case_touch.
case_find_graft :: (c: *Case, id: u32) -> *Graft {
    for * c.grafts  if it.id == id  return it;
    return null;
}

// Assigns a fresh id (the incoming k.id is ignored) and returns it.
case_add_collateral :: (c: *Case, k: Collateral) -> u32 {
    copy := k;
    copy.id      = take_id(c);
    copy.fhir_id = copy_string(k.fhir_id);
    array_add(*c.collaterals, copy);
    case_touch(c);
    return copy.id;
}

// Removes while keeping the order of the remaining collaterals. False if id is missing.
case_remove_collateral :: (c: *Case, id: u32) -> bool {
    for c.collaterals {
        if it.id != id continue;
        free_owned(it.fhir_id);
        array_ordered_remove_by_index(*c.collaterals, it_index);
        case_touch(c);
        return true;
    }
    return false;
}

// Null if missing. The caller edits through the pointer, then calls case_touch.
case_find_collateral :: (c: *Case, id: u32) -> *Collateral {
    for * c.collaterals  if it.id == id  return it;
    return null;
}

// Changes the dominance. Findings on segments that don't exist in the new
// dominance are kept (switching back restores them); consumers skip them.
case_set_dominance :: (c: *Case, d: Dominance) {
    c.dominance = d;
    case_touch(c);
}

// Copies every string of p. Safe to call with p == c.patient.
case_set_patient :: (c: *Case, p: Patient) {
    old := c.patient;
    c.patient.fhir_id     = copy_string(p.fhir_id);
    c.patient.mrn         = copy_string(p.mrn);
    c.patient.family_name = copy_string(p.family_name);
    c.patient.given_name  = copy_string(p.given_name);
    c.patient.birth_date  = copy_string(p.birth_date);
    c.patient.gender      = copy_string(p.gender);
    free_patient_strings(*old);
    case_touch(c);
}

case_touch :: (c: *Case) {
    c.revision += 1;
}

// Compares content: patient strings, dominance, then stenoses, grafts and
// collaterals as ordered lists.
// Ignores id, next_id and revision. Floats compare with CASE_FLOAT_EPS.
// A graft's source_point is only compared when has_source_point is true, and its
// configuration only for LIMA / RIMA.
cases_equal :: (a: *Case, b: *Case) -> bool {
    pa := *a.patient;
    pb := *b.patient;
    if pa.fhir_id     != pb.fhir_id     return false;
    if pa.mrn         != pb.mrn         return false;
    if pa.family_name != pb.family_name return false;
    if pa.given_name  != pb.given_name  return false;
    if pa.birth_date  != pb.birth_date  return false;
    if pa.gender      != pb.gender      return false;
    if a.dominance    != b.dominance    return false;

    if a.stenoses.count != b.stenoses.count return false;
    for sa: a.stenoses {
        sb := *b.stenoses[it_index];
        if sa.segment != sb.segment                     return false;
        if !case_near(sa.t, sb.t)                       return false;
        if !case_near(sa.severity_pct, sb.severity_pct) return false;
        if !case_near(sa.length_mm, sb.length_mm)       return false;
        if sa.fhir_id != sb.fhir_id                     return false;
    }

    if a.grafts.count != b.grafts.count return false;
    for ga: a.grafts {
        gb := *b.grafts[it_index];
        if ga.kind             != gb.kind             return false;
        if graft_is_mammary(ga.kind) && ga.configuration != gb.configuration return false;
        if ga.has_source_point != gb.has_source_point return false;
        if ga.has_source_point {
            if !case_near(ga.source_point.x, gb.source_point.x) return false;
            if !case_near(ga.source_point.y, gb.source_point.y) return false;
            if !case_near(ga.source_point.z, gb.source_point.z) return false;
        }
        if ga.target_segment != gb.target_segment    return false;
        if !case_near(ga.target_t, gb.target_t)      return false;
        if ga.fhir_id != gb.fhir_id                  return false;
    }

    if a.collaterals.count != b.collaterals.count return false;
    for ka: a.collaterals {
        kb := *b.collaterals[it_index];
        if ka.from_segment  != kb.from_segment  return false;
        if !case_near(ka.from_t, kb.from_t)     return false;
        if ka.to_segment    != kb.to_segment    return false;
        if !case_near(ka.to_t, kb.to_t)         return false;
        if ka.flow          != kb.flow          return false;
        if ka.rentrop_grade != kb.rentrop_grade return false;
        if ka.fhir_id       != kb.fhir_id       return false;
    }
    return true;
}

CASE_FLOAT_EPS :: 0.001;   // 1e-3 (Jai has no exponent literals)

#scope_file

take_id :: (c: *Case) -> u32 {
    id := c.next_id;
    c.next_id += 1;
    return id;
}

free_patient_strings :: (p: *Patient) {
    free_owned(p.fhir_id);
    free_owned(p.mrn);
    free_owned(p.family_name);
    free_owned(p.given_name);
    free_owned(p.birth_date);
    free_owned(p.gender);
}

// copy_string("") returns a literal, so empty strings are never freed.
free_owned :: (s: string) {
    if s.count  free(s);
}

case_near :: (x: float, y: float) -> bool {
    d := x - y;
    if d < 0 d = -d;
    return d <= CASE_FLOAT_EPS;
}
