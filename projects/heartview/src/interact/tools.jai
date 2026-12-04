// Tool state machine: Select / Add stenosis / Add graft / Add collateral. See
// docs/design.md §7 "Tools".
//
// Input-agnostic: main.jai turns mouse gestures into world rays and calls
// tools_click / tools_begin_drag / tools_drag / tools_end_drag, so the --selftest
// mode can drive exactly the same code. The Add stenosis and Add collateral popups
// live in the UI; they read Tool_State.pending_stenosis / pending_collateral and call
// tools_confirm_* / tools_cancel_*.
//
// Every add tool is one-shot: when the finding is added, the tool goes back to Select
// with the new finding selected.

Tool :: enum u8 { SELECT; ADD_STENOSIS; ADD_GRAFT; ADD_COLLATERAL; }

Selection_Kind :: enum u8 { NONE; STENOSIS; GRAFT; COLLATERAL; }

Tool_State :: struct {
    tool:       Tool;
    graft_kind: Graft_Kind;
    graft_configuration: Graft_Configuration;   // LIMA / RIMA: in situ or free

    selection_kind: Selection_Kind;
    selection_id:   u32;

    // Add graft, aorto-coronary: the aorta was clicked, waiting for the coronary click.
    has_pending_source: bool;
    pending_source:     Vector3;

    // Add stenosis: a vessel was clicked; the UI shows the popup while this is set.
    has_pending_stenosis:  bool;
    pending_stenosis:      Stenosis;
    open_stenosis_popup:   bool;   // one-shot request for the UI to call OpenPopup

    // Add collateral: the donor point was clicked, waiting for the recipient click.
    has_pending_donor:     bool;
    pending_donor_segment: Segment;
    pending_donor_t:       float;
    pending_donor_point:   Vector3;
    // Both ends clicked; the UI shows the flow / grade popup while this is set.
    has_pending_collateral: bool;
    pending_collateral:     Collateral;
    open_collateral_popup:  bool;

    // Select: the graft whose anastomosis handle is being dragged (0 = none).
    dragging_graft: u32;

    // Last user-facing feedback ("Click the ascending aorta first", ...). Static strings only.
    feedback: string;
}

TOOL_DEFAULT_SEVERITY :: 70.0;
TOOL_DEFAULT_LENGTH   :: 6.0;
STENOSIS_PICK_RADIUS  :: 4.0;    // mm, around a stenosis center
HANDLE_PICK_SLACK     :: 1.5;    // mm added to the graft handle sphere
COLLATERAL_MIN_SPAN   :: 4.0;    // mm between donor and recipient on the same segment

tool_name :: (t: Tool) -> string {
    if t == {
        case .SELECT;         return "Select";
        case .ADD_STENOSIS;   return "Add stenosis";
        case .ADD_GRAFT;      return "Add graft";
    }
    return "Add collateral";
}

// The graft the Add graft tool places: conduit and configuration.
tools_graft_template :: (ts: *Tool_State) -> Graft {
    g: Graft;
    g.kind          = ts.graft_kind;
    g.configuration = ifx graft_is_mammary(ts.graft_kind) then ts.graft_configuration else .IN_SITU;
    return g;
}

// True while the Add graft tool waits for the aorta click (proximal anastomosis).
tools_graft_needs_aorta :: (ts: *Tool_State) -> bool {
    return ts.tool == .ADD_GRAFT && graft_is_aortic(tools_graft_template(ts)) && !ts.has_pending_source;
}

collateral_flow_name :: (f: Collateral_Flow) -> string {
    return ifx f == .ANTEGRADE then "Antegrade" else "Retrograde";
}

// What the active tool expects next, for the tool banner. step / steps count the
// clicks of a multi-click tool (steps = 1 for single-click tools, 0 in Select).
tools_prompt :: (ts: *Tool_State) -> text: string, step: int, steps: int {
    if ts.has_pending_stenosis    return "Set the severity and length.", 1, 1;
    if ts.has_pending_collateral  return "Set the flow and the Rentrop grade.", 2, 2;
    if ts.tool == {
        case .ADD_STENOSIS;
            return "Click a coronary segment to place the stenosis.", 1, 1;
        case .ADD_GRAFT;
            if !graft_is_aortic(tools_graft_template(ts)) return "Click the target coronary segment for the anastomosis.", 1, 1;
            if ts.has_pending_source return "Click the target coronary segment for the distal anastomosis.", 2, 2;
            return "Click the ascending aorta for the proximal anastomosis.", 1, 2;
        case .ADD_COLLATERAL;
            if ts.has_pending_donor return "Click the recipient point on a coronary segment.", 2, 2;
            return "Click the donor point on a coronary segment.", 1, 2;
    }
    return "", 0, 0;
}

tools_set_tool :: (ts: *Tool_State, tool: Tool) {
    if ts.tool == tool return;
    tools_cancel(ts);
    ts.tool = tool;
    ts.feedback = "";
}

tools_set_graft_kind :: (ts: *Tool_State, kind: Graft_Kind) {
    if ts.graft_kind != kind  ts.has_pending_source = false;
    ts.graft_kind = kind;
}

tools_set_graft_configuration :: (ts: *Tool_State, configuration: Graft_Configuration) {
    if ts.graft_configuration != configuration  ts.has_pending_source = false;
    ts.graft_configuration = configuration;
}

// Esc: drops the pending clicks, the popups and any drag. With nothing pending it
// leaves an add tool for Select, and in Select it clears the selection.
tools_cancel :: (ts: *Tool_State) {
    nothing_pending := !ts.has_pending_source && !ts.has_pending_stenosis && !ts.has_pending_donor &&
                       !ts.has_pending_collateral && !ts.dragging_graft;
    tools_drop_pending(ts);
    ts.feedback = "";
    if nothing_pending {
        if ts.tool == .SELECT  tools_select(ts, .NONE, 0);
        else                   ts.tool = .SELECT;
    }
}

tools_select :: (ts: *Tool_State, kind: Selection_Kind, id: u32) {
    ts.selection_kind = kind;
    ts.selection_id   = ifx kind == .NONE then 0 else id;
}

tools_is_selected :: (ts: *Tool_State, kind: Selection_Kind, id: u32) -> bool {
    return kind != .NONE && ts.selection_kind == kind && ts.selection_id == id;
}

// Drops the selection if the selected object no longer exists (after Open, delete, ...).
tools_validate :: (ts: *Tool_State, c: *Case) {
    if ts.selection_kind == .STENOSIS   && !case_find_stenosis(c, ts.selection_id)    tools_select(ts, .NONE, 0);
    if ts.selection_kind == .GRAFT      && !case_find_graft(c, ts.selection_id)       tools_select(ts, .NONE, 0);
    if ts.selection_kind == .COLLATERAL && !case_find_collateral(c, ts.selection_id)  tools_select(ts, .NONE, 0);
    if ts.dragging_graft && !case_find_graft(c, ts.dragging_graft)  ts.dragging_graft = 0;
}

// Switches the case's dominance. Pending clicks (a collateral donor, an open popup)
// may sit on a segment the new dominance lacks, so they are dropped; the tool stays.
tools_set_dominance :: (ts: *Tool_State, c: *Case, d: Dominance) {
    if c.dominance == d return;
    tools_drop_pending(ts);
    case_set_dominance(c, d);
}

// Resets everything that refers to the old Case (used after Open).
tools_reset_for_new_case :: (ts: *Tool_State) {
    tools_drop_pending(ts);
    ts.tool = .SELECT;
    tools_select(ts, .NONE, 0);
}

tools_delete_selected :: (ts: *Tool_State, c: *Case) -> bool {
    removed := tools_delete(ts, c, ts.selection_kind, ts.selection_id);
    tools_select(ts, .NONE, 0);
    return removed;
}

tools_delete :: (ts: *Tool_State, c: *Case, kind: Selection_Kind, id: u32) -> bool {
    removed := false;
    if kind == {
        case .STENOSIS;   removed = case_remove_stenosis(c, id);
        case .GRAFT;      removed = case_remove_graft(c, id);
        case .COLLATERAL; removed = case_remove_collateral(c, id);
    }
    tools_validate(ts, c);
    return removed;
}

// World position of a graft's anastomosis handle.
graft_handle_position :: (g: Graft) -> Vector3 {
    p := segment_sample(g.target_segment, g.target_t);
    return p;
}

stenosis_position :: (s: Stenosis) -> Vector3 {
    p := segment_sample(s.segment, s.t);
    return p;
}

Object_Hit :: struct {
    kind:     Selection_Kind;
    id:       u32;
    distance: float;
}

// Nearest graft handle or stenosis marker along the ray.
pick_case_object :: (ray: Ray, c: *Case) -> Object_Hit {
    best: Object_Hit;
    best.distance = FLOAT32_MAX;
    for g: c.grafts {
        if !segment_is_built(g.target_segment) || !segment_exists(g.target_segment, c.dominance) continue;
        hit, d := ray_sphere(ray, graft_handle_position(g), GRAFT_HANDLE_RADIUS + HANDLE_PICK_SLACK);
        if hit && d < best.distance  best = .{.GRAFT, g.id, d};
    }
    for s: c.stenoses {
        if !segment_is_built(s.segment) || !segment_exists(s.segment, c.dominance) continue;
        _, _, r := segment_sample(s.segment, s.t);
        hit, d := ray_sphere(ray, stenosis_position(s), max(STENOSIS_PICK_RADIUS, r + 2));
        if hit && d < best.distance  best = .{.STENOSIS, s.id, d};
    }
    return best;
}

// What Select would pick under the ray: a graft handle or stenosis marker, else a
// graft or collateral body, else a vessel inside a stenosis.
pick_selectable :: (ray: Ray, c: *Case, capsules: [] Capsule) -> Object_Hit {
    obj := pick_case_object(ray, c);
    if obj.kind != .NONE return obj;
    hit := pick_capsules(ray, capsules);
    if !hit.hit return .{};
    if hit.graft_id       return .{.GRAFT, hit.graft_id, hit.distance};
    if hit.collateral_id  return .{.COLLATERAL, hit.collateral_id, hit.distance};
    if hit.is_aorta || hit.segment == .NONE return .{};
    for s: c.stenoses {
        if s.segment != hit.segment continue;
        cl := centerline(s.segment);
        if !cl continue;
        if abs(s.t - hit.t) * cl.length_mm <= max(s.length_mm, 2) * 0.5 + 1  return .{.STENOSIS, s.id, hit.distance};
    }
    return .{};
}

// A click (press and release without dragging) in the 3D view.
tools_click :: (ts: *Tool_State, c: *Case, capsules: [] Capsule, ray: Ray) {
    ts.feedback = "";
    if ts.tool == {
        case .SELECT;
            obj := pick_selectable(ray, c, capsules);
            tools_select(ts, obj.kind, obj.id);

        case .ADD_STENOSIS;
            hit := pick_capsules(ray, capsules, .CORONARY);
            if !hit.hit || !segment_exists(hit.segment, c.dominance) {
                ts.feedback = "No coronary segment under the cursor.";
                return;
            }
            s: Stenosis;
            s.segment      = hit.segment;
            s.t            = hit.t;
            s.severity_pct = TOOL_DEFAULT_SEVERITY;
            s.length_mm    = TOOL_DEFAULT_LENGTH;
            ts.pending_stenosis     = s;
            ts.has_pending_stenosis = true;
            ts.open_stenosis_popup  = true;

        case .ADD_GRAFT;
            if tools_graft_needs_aorta(ts) {
                hit := pick_capsules(ray, capsules, .AORTA);
                if !hit.hit {
                    ts.feedback = "Click the ascending aorta first (proximal anastomosis).";
                    return;
                }
                ts.pending_source     = hit.point;
                ts.has_pending_source = true;
                return;
            }
            hit := pick_capsules(ray, capsules, .CORONARY);
            if !hit.hit || !segment_exists(hit.segment, c.dominance) {
                ts.feedback = "No coronary segment under the cursor.";
                return;
            }
            g := tools_graft_template(ts);
            g.target_segment = hit.segment;
            g.target_t       = hit.t;
            if graft_is_aortic(g) {
                g.source_point     = ts.pending_source;
                g.has_source_point = true;
            }
            id := case_add_graft(c, g);
            ts.has_pending_source = false;
            ts.tool = .SELECT;   // the new anastomosis can be dragged right away
            tools_select(ts, .GRAFT, id);

        case .ADD_COLLATERAL;
            hit := pick_capsules(ray, capsules, .CORONARY);
            if !hit.hit || !segment_exists(hit.segment, c.dominance) {
                ts.feedback = "No coronary segment under the cursor.";
                return;
            }
            if !ts.has_pending_donor {
                ts.pending_donor_segment = hit.segment;
                ts.pending_donor_t       = hit.t;
                ts.pending_donor_point   = segment_sample(hit.segment, hit.t);
                ts.has_pending_donor     = true;
                return;
            }
            if hit.segment == ts.pending_donor_segment {
                cl := centerline(hit.segment);
                if cl && abs(hit.t - ts.pending_donor_t) * cl.length_mm < COLLATERAL_MIN_SPAN {
                    ts.feedback = "The recipient must be away from the donor point.";
                    return;
                }
            }
            k: Collateral;
            k.from_segment  = ts.pending_donor_segment;
            k.from_t        = ts.pending_donor_t;
            k.to_segment    = hit.segment;
            k.to_t          = hit.t;
            k.flow          = .RETROGRADE;
            k.rentrop_grade = -1;
            ts.pending_collateral     = k;
            ts.has_pending_collateral = true;
            ts.open_collateral_popup  = true;
            ts.has_pending_donor      = false;
    }
}

tools_confirm_stenosis :: (ts: *Tool_State, c: *Case, severity_pct: float, length_mm: float) -> u32 {
    if !ts.has_pending_stenosis return 0;
    s := ts.pending_stenosis;
    s.severity_pct = severity_quantize(severity_pct);
    s.length_mm    = clamp(length_mm, STENOSIS_LENGTH_MIN_MM, STENOSIS_LENGTH_MAX_MM);
    id := case_add_stenosis(c, s);
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
    ts.tool = .SELECT;
    tools_select(ts, .STENOSIS, id);
    return id;
}

tools_cancel_stenosis :: (ts: *Tool_State) {
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
}

// rentrop_grade: 0..3, or -1 for not graded.
tools_confirm_collateral :: (ts: *Tool_State, c: *Case, flow: Collateral_Flow, rentrop_grade: s8) -> u32 {
    if !ts.has_pending_collateral return 0;
    k := ts.pending_collateral;
    k.flow          = flow;
    k.rentrop_grade = ifx rentrop_grade >= 0 && rentrop_grade <= 3 then rentrop_grade else -1;
    id := case_add_collateral(c, k);
    ts.has_pending_collateral = false;
    ts.open_collateral_popup  = false;
    ts.tool = .SELECT;
    tools_select(ts, .COLLATERAL, id);
    return id;
}

tools_cancel_collateral :: (ts: *Tool_State) {
    ts.has_pending_collateral = false;
    ts.open_collateral_popup  = false;
}

// Left press in Select: starts dragging a graft handle if one is under the ray.
tools_begin_drag :: (ts: *Tool_State, c: *Case, ray: Ray) -> bool {
    if ts.tool != .SELECT return false;
    obj := pick_case_object(ray, c);
    if obj.kind != .GRAFT return false;
    tools_select(ts, .GRAFT, obj.id);
    ts.dragging_graft = obj.id;
    return true;
}

// Re-projects the handle onto the target segment, at the point nearest the ray.
tools_drag :: (ts: *Tool_State, c: *Case, capsules: [] Capsule, ray: Ray) {
    if !ts.dragging_graft return;
    g := case_find_graft(c, ts.dragging_graft);
    if !g {
        ts.dragging_graft = 0;
        return;
    }
    t, _, ok := nearest_segment_t(ray, capsules, g.target_segment);
    if !ok return;
    if abs(t - g.target_t) < 0.001 return;   // don't rebuild meshes for sub-pixel moves
    g.target_t = t;
    case_touch(c);
}

tools_end_drag :: (ts: *Tool_State) {
    ts.dragging_graft = 0;
}

#scope_file

tools_drop_pending :: (ts: *Tool_State) {
    ts.has_pending_source     = false;
    ts.has_pending_stenosis   = false;
    ts.open_stenosis_popup    = false;
    ts.has_pending_donor      = false;
    ts.has_pending_collateral = false;
    ts.open_collateral_popup  = false;
    ts.dragging_graft         = 0;
}
