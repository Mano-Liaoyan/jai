// SYNTAX score coronary segments: the single source of truth for the segment
// enum, stable codes, cath-lab display names, the parent topology and which
// segments exist in right vs left dominance. Everything else (anatomy,
// perfusion, FHIR, UI) reads this file; nobody duplicates the topology.
// See docs/design.md §3.1 (sources and the full table).
//
// Loaded by case.jai, so every place that loads case.jai gets it.

Dominance :: enum u8 { RIGHT; LEFT; }   // SYNTAX has no co-dominant option

// Enum values are internal (they are not the SYNTAX numbers; use segment_code
// for anything persisted). The order is topological: a parent always comes
// before its children.
Segment :: enum u8 {
    NONE :: 0;
    RCA_PROX;   // 1
    RCA_MID;    // 2
    RCA_DIST;   // 3
    PDA;        // 4    right dominance only
    RPL;        // 16   right dominance only
    RPL1;       // 16a  right dominance only
    RPL2;       // 16b  right dominance only
    RPL3;       // 16c  right dominance only
    LM;         // 5
    LAD_PROX;   // 6
    LAD_MID;    // 7
    LAD_DIST;   // 8
    D1;         // 9
    D1A;        // 9a
    D2;         // 10
    D2A;        // 10a
    CX_PROX;    // 11
    IM;         // 12
    OM1;        // 12a
    CX_DIST;    // 13
    OM2;        // 12b
    LPL1;       // 14
    LPL2;       // 14a
    LPL3;       // 14b
    LPDA;       // 15   left dominance only
}
SEGMENT_COUNT :: 26;   // index arrays by cast(int) Segment; 0 (NONE) unused

Segment_Info :: struct {
    segment:   Segment;
    code:      string;   // stable SYNTAX code, "1".."16c"; used by FHIR and tests
    name:      string;   // cath-lab display name, "LAD mid"
    long_name: string;   // SYNTAX definition label
    parent:    Segment;  // NONE for the two ostial roots (RCA prox, LM)
    parent_t:  float;    // where the segment leaves its parent, 0..1 along the parent
    continues: bool;     // the same vessel tube as the parent (main stem), not a side branch
    right:     bool;     // exists in right dominance
    left:      bool;     // exists in left dominance
}

SEGMENT_TABLE :: Segment_Info.[
    .{.NONE,     "",    "None",     "None",                                      .NONE,     0,    false, false, false},
    .{.RCA_PROX, "1",   "RCA prox", "Right coronary artery, proximal",           .NONE,     0,    false, true,  true},
    .{.RCA_MID,  "2",   "RCA mid",  "Right coronary artery, mid",                .RCA_PROX, 1,    true,  true,  true},
    .{.RCA_DIST, "3",   "RCA dist", "Right coronary artery, distal",             .RCA_MID,  1,    true,  true,  true},
    .{.PDA,      "4",   "PDA",      "Posterior descending (from RCA)",           .RCA_DIST, 1,    false, true,  false},
    .{.RPL,      "16",  "RPL",      "Posterolateral branch from RCA",            .RCA_DIST, 1,    false, true,  false},
    .{.RPL1,     "16a", "RPL1",     "First posterolateral branch from RCA",      .RPL,      0.3,  false, true,  false},
    .{.RPL2,     "16b", "RPL2",     "Second posterolateral branch from RCA",     .RPL,      0.6,  false, true,  false},
    .{.RPL3,     "16c", "RPL3",     "Third posterolateral branch from RCA",      .RPL,      1,    false, true,  false},
    .{.LM,       "5",   "LM",       "Left main",                                 .NONE,     0,    false, true,  true},
    .{.LAD_PROX, "6",   "LAD prox", "LAD proximal",                              .LM,       1,    true,  true,  true},
    .{.LAD_MID,  "7",   "LAD mid",  "LAD mid",                                   .LAD_PROX, 1,    true,  true,  true},
    .{.LAD_DIST, "8",   "LAD dist", "LAD apical",                                .LAD_MID,  1,    true,  true,  true},
    .{.D1,       "9",   "D1",       "First diagonal",                            .LAD_PROX, 1,    false, true,  true},
    .{.D1A,      "9a",  "D1a",      "Additional first diagonal",                 .LAD_MID,  0.4,  false, true,  true},
    .{.D2,       "10",  "D2",       "Second diagonal",                           .LAD_MID,  1,    false, true,  true},
    .{.D2A,      "10a", "D2a",      "Additional second diagonal",                .LAD_DIST, 0.3,  false, true,  true},
    .{.CX_PROX,  "11",  "CX prox",  "Proximal circumflex",                       .LM,       1,    false, true,  true},
    .{.IM,       "12",  "IM",       "Intermediate/anterolateral",                .LM,       1,    false, true,  true},
    .{.OM1,      "12a", "OM1",      "Obtuse marginal a",                         .CX_PROX,  1,    false, true,  true},
    .{.CX_DIST,  "13",  "CX dist",  "Distal circumflex",                         .CX_PROX,  1,    true,  true,  true},
    .{.OM2,      "12b", "OM2",      "Obtuse marginal b",                         .CX_DIST,  0.15, false, true,  true},
    .{.LPL1,     "14",  "LPL1",     "Left posterolateral",                       .CX_DIST,  0.55, false, true,  true},
    .{.LPL2,     "14a", "LPL2",     "Left posterolateral a",                     .CX_DIST,  0.75, false, true,  true},
    .{.LPL3,     "14b", "LPL3",     "Left posterolateral b",                     .CX_DIST,  0.9,  false, true,  true},
    .{.LPDA,     "15",  "LPDA",     "Posterior descending (from CX)",            .CX_DIST,  1,    false, false, true},
];

#assert SEGMENT_TABLE.count == SEGMENT_COUNT;
#assert #run segment_table_is_indexed();

// True for the 25 real segments (not NONE, not out of range).
segment_is_valid :: (s: Segment) -> bool {
    index := cast(int) s;
    return index >= 1 && index < SEGMENT_COUNT;
}

// "7", "9a", "16c". "" for NONE or out of range.
segment_code :: (s: Segment) -> string {
    if !segment_is_valid(s) return "";
    return SEGMENT_TABLE[cast(int) s].code;
}

// Cath-lab display name: "RCA prox", "CX dist", "LPL2". "None" for NONE, "Unknown" out of range.
segment_name :: (s: Segment) -> string {
    if s == .NONE return "None";
    if !segment_is_valid(s) return "Unknown";
    return SEGMENT_TABLE[cast(int) s].name;
}

// The SYNTAX definition label, e.g. "LAD apical" for 8. "Unknown" out of range.
segment_long_name :: (s: Segment) -> string {
    if s == .NONE return "None";
    if !segment_is_valid(s) return "Unknown";
    return SEGMENT_TABLE[cast(int) s].long_name;
}

// Parses a SYNTAX code ("7", "9a", "16C", " 12b "). Letters are case-insensitive,
// surrounding spaces are ignored. NONE, false for anything else.
segment_from_code :: (code: string) -> Segment, bool {
    text := code;
    while text.count && (text[0] == #char " " || text[0] == #char "\t") advance(*text, 1);
    while text.count && (text[text.count - 1] == #char " " || text[text.count - 1] == #char "\t") text.count -= 1;
    if !text.count return .NONE, false;
    for 1..SEGMENT_COUNT - 1 {
        candidate := SEGMENT_TABLE[it].code;
        if candidate.count != text.count continue;
        same := true;
        for i: 0..text.count - 1 {
            a := text[i];
            if a >= #char "A" && a <= #char "Z"  a += #char "a" - #char "A";
            if a != candidate[i] { same = false; break; }
        }
        if same return cast(Segment) it, true;
    }
    return .NONE, false;
}

// The segment this one branches from, and where (0..1 along the parent).
// NONE, 0 for the ostial roots and for invalid segments.
segment_parent :: (s: Segment) -> parent: Segment, parent_t: float {
    if !segment_is_valid(s) return .NONE, 0;
    info := SEGMENT_TABLE[cast(int) s];
    return info.parent, info.parent_t;
}

// The child that continues the same vessel past t = 1 (RCA prox -> RCA mid,
// LM -> LAD prox, CX prox -> CX dist, ...). NONE at a vessel end.
segment_continuation :: (s: Segment) -> Segment {
    if !segment_is_valid(s) return .NONE;
    for 1..SEGMENT_COUNT - 1 {
        info := SEGMENT_TABLE[it];
        if info.parent == s && info.continues return info.segment;
    }
    return .NONE;
}

// The segment this one continues (NONE if it starts at an ostium or is a side branch).
segment_continued_from :: (s: Segment) -> Segment {
    if !segment_is_valid(s) return .NONE;
    info := SEGMENT_TABLE[cast(int) s];
    if info.continues return info.parent;
    return .NONE;
}

// Whether the segment exists in this dominance (right: 24 segments, all but 15;
// left: 20 segments, no 4/16/16a/16b/16c). False for NONE and out of range.
segment_exists :: (s: Segment, dominance: Dominance) -> bool {
    if !segment_is_valid(s) return false;
    info := SEGMENT_TABLE[cast(int) s];
    if dominance == .LEFT return info.left;
    return info.right;
}

// Every segment that exists in this dominance, in enum (topological) order.
// The returned view points at static storage; don't free it.
segment_list :: (dominance: Dominance) -> [] Segment {
    if !segment_lists_ready {
        for d: Dominance.[.RIGHT, .LEFT] {
            list := *segment_lists[cast(int) d];
            list.count = 0;
            for 1..SEGMENT_COUNT - 1 {
                s := cast(Segment) it;
                if !segment_exists(s, d) continue;
                list.items[list.count] = s;
                list.count += 1;
            }
        }
        segment_lists_ready = true;
    }
    list := *segment_lists[cast(int) dominance];
    result: [] Segment;
    result.data  = list.items.data;
    result.count = list.count;
    return result;
}

// "right" / "left": the FHIR codes, also fine for display.
dominance_code :: (d: Dominance) -> string {
    if d == .LEFT return "left";
    return "right";
}

// "right" / "left" (case-insensitive). RIGHT, false for anything else.
dominance_from_code :: (code: string) -> Dominance, bool {
    lower := to_lower_copy(code,, temp);
    if lower == "right" return .RIGHT, true;
    if lower == "left"  return .LEFT, true;
    return .RIGHT, false;
}

#scope_file

#import "String";

Segment_List :: struct {
    items: [SEGMENT_COUNT] Segment;
    count: int;
}
segment_lists: [2] Segment_List;
segment_lists_ready := false;

segment_table_is_indexed :: () -> bool {
    for SEGMENT_TABLE  if cast(int) it.segment != it_index  return false;
    return true;
}
