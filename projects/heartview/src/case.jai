// Case data model: the patient, stenoses and planned grafts. This is the contract
// shared by every area. See docs/design.md §4.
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
//     interact/picking.jai) must never import Vulkan, ImGui, Window_Creation,
//     Input or anything else that needs a window or a GPU: they are compiled
//     into the test executable.

Segment :: enum u8 {   // value == SCCT segment number
    NONE :: 0;
    P_RCA :: 1; M_RCA :: 2; D_RCA :: 3; R_PDA :: 4; LM :: 5; P_LAD :: 6; M_LAD :: 7;
    D_LAD :: 8; D1 :: 9; D2 :: 10; P_LCX :: 11; OM1 :: 12; M_LCX :: 13; OM2 :: 14;
    L_PDA :: 15; R_PLB :: 16; RAMUS :: 17; L_PLB :: 18;
}
SEGMENT_COUNT :: 19;   // index by cast(int) Segment; 0 unused

segment_name :: (s: Segment) -> string {   // "Mid LAD"
    index := cast(int) s;
    if index < 0 || index >= SEGMENT_COUNT return "Unknown";
    return SEGMENT_NAMES[index];
}

segment_short_name :: (s: Segment) -> string {   // "mLAD"
    index := cast(int) s;
    if index < 0 || index >= SEGMENT_COUNT return "?";
    return SEGMENT_SHORT_NAMES[index];
}

Severity_Band :: enum u8 { MINIMAL; MODERATE; SEVERE; OCCLUDED; } // <50, 50-69, 70-99, 100
SIGNIFICANT_STENOSIS_PCT :: 70.0;

severity_band :: (pct: float) -> Severity_Band {
    if pct >= 100 return .OCCLUDED;
    if pct >= SIGNIFICANT_STENOSIS_PCT return .SEVERE;
    if pct >= 50 return .MODERATE;
    return .MINIMAL;
}

Stenosis :: struct {
    id:           u32;
    segment:      Segment;
    t:            float;    // 0..1 along the segment centerline (arc-length parameter)
    severity_pct: float;    // 0..100 diameter reduction
    length_mm:    float = 6;
    fhir_id:      string;   // source Observation id; "" if created in app
}

Graft_Kind   :: enum u8 { LIMA; RIMA; SVG; RADIAL; }
Graft :: struct {
    id:             u32;
    kind:           Graft_Kind;
    source_point:   Vector3;  // model space; meaningful for SVG/RADIAL
    has_source_point: bool;   // false -> anatomy supplies the default for this kind
    target_segment: Segment;
    target_t:       float;    // 0..1 anastomosis position
    fhir_id:        string;
}

Patient :: struct { fhir_id, mrn, family_name, given_name, birth_date, gender: string; }

Case :: struct {
    patient:  Patient;
    stenoses: [..] Stenosis;
    grafts:   [..] Graft;
    next_id:  u32 = 1;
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
    array_reset(*c.stenoses);
    array_reset(*c.grafts);
    c.next_id = 1;
    case_touch(c);
}

// Assigns a fresh id (the incoming s.id is ignored) and returns it.
case_add_stenosis :: (c: *Case, s: Stenosis) -> u32 {
    copy := s;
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

// Compares content: patient strings, then stenoses and grafts as ordered lists.
// Ignores id, next_id and revision. Floats compare with CASE_FLOAT_EPS.
// A graft's source_point is only compared when has_source_point is true.
cases_equal :: (a: *Case, b: *Case) -> bool {
    pa := *a.patient;
    pb := *b.patient;
    if pa.fhir_id     != pb.fhir_id     return false;
    if pa.mrn         != pb.mrn         return false;
    if pa.family_name != pb.family_name return false;
    if pa.given_name  != pb.given_name  return false;
    if pa.birth_date  != pb.birth_date  return false;
    if pa.gender      != pb.gender      return false;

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
    return true;
}

CASE_FLOAT_EPS :: 0.001;   // 1e-3 (Jai has no exponent literals)

#scope_file

SEGMENT_NAMES :: string.[
    "None",
    "Proximal RCA", "Mid RCA", "Distal RCA", "R-PDA", "Left main",
    "Proximal LAD", "Mid LAD", "Distal LAD", "First diagonal", "Second diagonal",
    "Proximal LCx", "Obtuse marginal 1", "Mid/distal LCx", "Obtuse marginal 2",
    "L-PDA", "R-posterolateral branch", "Ramus intermedius", "L-posterolateral branch",
];

SEGMENT_SHORT_NAMES :: string.[
    "-",
    "pRCA", "mRCA", "dRCA", "R-PDA", "LM",
    "pLAD", "mLAD", "dLAD", "D1", "D2",
    "pLCx", "OM1", "mLCx", "OM2",
    "L-PDA", "R-PLB", "RI", "L-PLB",
];

#assert SEGMENT_NAMES.count == SEGMENT_COUNT;
#assert SEGMENT_SHORT_NAMES.count == SEGMENT_COUNT;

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
