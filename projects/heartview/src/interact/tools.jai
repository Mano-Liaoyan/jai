// Tool state machine: Select / Add stenosis / Add graft. See docs/design.md §7 "Tools".
//
// Input-agnostic: main.jai turns mouse gestures into world rays and calls
// tools_click / tools_begin_drag / tools_drag / tools_end_drag, so the --selftest
// mode can drive exactly the same code. The Add stenosis popup lives in the UI;
// it reads Tool_State.pending_stenosis and calls tools_confirm_stenosis /
// tools_cancel_stenosis.

Tool :: enum u8 { SELECT; ADD_STENOSIS; ADD_GRAFT; }

Selection_Kind :: enum u8 { NONE; STENOSIS; GRAFT; }

Tool_State :: struct {
    tool:       Tool;
    graft_kind: Graft_Kind;

    selection_kind: Selection_Kind;
    selection_id:   u32;

    // Add graft, SVG / RADIAL: the aorta was clicked, waiting for the coronary click.
    has_pending_source: bool;
    pending_source:     Vector3;

    // Add stenosis: a vessel was clicked; the UI shows the popup while this is set.
    has_pending_stenosis:  bool;
    pending_stenosis:      Stenosis;
    open_stenosis_popup:   bool;   // one-shot request for the UI to call OpenPopup

    // Select: the graft whose anastomosis handle is being dragged (0 = none).
    dragging_graft: u32;

    // Last user-facing feedback ("Click the ascending aorta first", ...). Static strings only.
    feedback: string;
}

TOOL_DEFAULT_SEVERITY :: 70.0;
TOOL_DEFAULT_LENGTH   :: 6.0;
STENOSIS_PICK_RADIUS  :: 4.0;    // mm, around a stenosis center
HANDLE_PICK_SLACK     :: 1.5;    // mm added to the graft handle sphere

tool_name :: (t: Tool) -> string {
    if t == {
        case .SELECT;       return "Select";
        case .ADD_STENOSIS; return "Add stenosis";
    }
    return "Add graft";
}

graft_kind_name :: (k: Graft_Kind) -> string {
    if k == {
        case .LIMA; return "LIMA";
        case .RIMA; return "RIMA";
        case .SVG;  return "SVG";
    }
    return "RADIAL";
}

graft_kind_is_in_situ :: (k: Graft_Kind) -> bool {
    return k == .LIMA || k == .RIMA;
}

// One line of guidance for the status bar.
tools_hint :: (ts: *Tool_State) -> string {
    if ts.dragging_graft return "Dragging the anastomosis along its target segment. Release to drop.";
    if ts.tool == {
        case .SELECT;
            if ts.selection_kind != .NONE return "Delete removes the selection. Drag a graft handle to slide the anastomosis.";
            return "Click a stenosis or a graft handle to select it. Drag to orbit, right/middle drag to pan, wheel to zoom.";
        case .ADD_STENOSIS;
            return "Click a coronary segment to place a stenosis.";
        case .ADD_GRAFT;
            if graft_kind_is_in_situ(ts.graft_kind) return tprint("% graft: click a coronary segment for the anastomosis. Esc cancels.", graft_kind_name(ts.graft_kind));
            if ts.has_pending_source return tprint("% graft: now click the coronary target. Esc cancels.", graft_kind_name(ts.graft_kind));
            return tprint("% graft: click the ascending aorta for the proximal anastomosis. Esc cancels.", graft_kind_name(ts.graft_kind));
    }
    return "";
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

// Esc: drops the pending graft source, the stenosis popup and any drag; in Select
// with nothing pending it clears the selection.
tools_cancel :: (ts: *Tool_State) {
    nothing_pending := !ts.has_pending_source && !ts.has_pending_stenosis && !ts.dragging_graft;
    ts.has_pending_source   = false;
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
    ts.dragging_graft       = 0;
    ts.feedback = "";
    if nothing_pending && ts.tool == .SELECT  tools_select(ts, .NONE, 0);
}

tools_select :: (ts: *Tool_State, kind: Selection_Kind, id: u32) {
    ts.selection_kind = kind;
    ts.selection_id   = ifx kind == .NONE then 0 else id;
}

// Drops the selection if the selected object no longer exists (after Open, delete, ...).
tools_validate :: (ts: *Tool_State, c: *Case) {
    if ts.selection_kind == .STENOSIS && !case_find_stenosis(c, ts.selection_id)  tools_select(ts, .NONE, 0);
    if ts.selection_kind == .GRAFT    && !case_find_graft(c, ts.selection_id)     tools_select(ts, .NONE, 0);
    if ts.dragging_graft && !case_find_graft(c, ts.dragging_graft)  ts.dragging_graft = 0;
}

// Resets everything that refers to the old Case (used after Open).
tools_reset_for_new_case :: (ts: *Tool_State) {
    ts.has_pending_source   = false;
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
    ts.dragging_graft       = 0;
    tools_select(ts, .NONE, 0);
}

tools_delete_selected :: (ts: *Tool_State, c: *Case) -> bool {
    removed := false;
    if ts.selection_kind == .STENOSIS  removed = case_remove_stenosis(c, ts.selection_id);
    if ts.selection_kind == .GRAFT     removed = case_remove_graft(c, ts.selection_id);
    tools_select(ts, .NONE, 0);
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
        if !segment_is_built(g.target_segment) continue;
        hit, d := ray_sphere(ray, graft_handle_position(g), GRAFT_HANDLE_RADIUS + HANDLE_PICK_SLACK);
        if hit && d < best.distance  best = .{.GRAFT, g.id, d};
    }
    for s: c.stenoses {
        if !segment_is_built(s.segment) continue;
        _, _, r := segment_sample(s.segment, s.t);
        hit, d := ray_sphere(ray, stenosis_position(s), max(STENOSIS_PICK_RADIUS, r + 2));
        if hit && d < best.distance  best = .{.STENOSIS, s.id, d};
    }
    return best;
}

// A click (press and release without dragging) in the 3D view.
tools_click :: (ts: *Tool_State, c: *Case, capsules: [] Capsule, ray: Ray) {
    ts.feedback = "";
    if ts.tool == {
        case .SELECT;
            obj := pick_case_object(ray, c);
            if obj.kind != .NONE {
                tools_select(ts, obj.kind, obj.id);
                return;
            }
            // Clicking a vessel inside a stenosis also selects it.
            hit := pick_capsules(ray, capsules, .CORONARY);
            if hit.hit {
                for s: c.stenoses {
                    if s.segment != hit.segment continue;
                    cl := centerline(s.segment);
                    if !cl continue;
                    if abs(s.t - hit.t) * cl.length_mm <= max(s.length_mm, 2) * 0.5 + 1 {
                        tools_select(ts, .STENOSIS, s.id);
                        return;
                    }
                }
            }
            tools_select(ts, .NONE, 0);

        case .ADD_STENOSIS;
            hit := pick_capsules(ray, capsules, .CORONARY);
            if !hit.hit {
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
            if !graft_kind_is_in_situ(ts.graft_kind) && !ts.has_pending_source {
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
            if !hit.hit {
                ts.feedback = "No coronary segment under the cursor.";
                return;
            }
            g: Graft;
            g.kind           = ts.graft_kind;
            g.target_segment = hit.segment;
            g.target_t       = hit.t;
            if !graft_kind_is_in_situ(ts.graft_kind) {
                g.source_point     = ts.pending_source;
                g.has_source_point = true;
            }
            id := case_add_graft(c, g);
            ts.has_pending_source = false;
            // Switch to Select so the new anastomosis can be dragged right away.
            ts.tool = .SELECT;
            tools_select(ts, .GRAFT, id);
    }
}

tools_confirm_stenosis :: (ts: *Tool_State, c: *Case, severity_pct: float, length_mm: float) -> u32 {
    if !ts.has_pending_stenosis return 0;
    s := ts.pending_stenosis;
    s.severity_pct = clamp(severity_pct, 0, 100);
    s.length_mm    = clamp(length_mm, 0.5, 40);
    id := case_add_stenosis(c, s);
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
    tools_select(ts, .STENOSIS, id);
    return id;
}

tools_cancel_stenosis :: (ts: *Tool_State) {
    ts.has_pending_stenosis = false;
    ts.open_stenosis_popup  = false;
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
