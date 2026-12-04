// Overlays on the 3D viewport (§6): the "Procedure summary" title, the perfusion
// toggle, the tool banner, the graft / collateral callouts with leader lines, and
// the stenosis legend pill.

ui_viewport_overlay :: () {
    s := ui.scale;
    bg := ImGui.GetBackgroundDrawList();

    // Title and a one-line case summary.
    tx := viewport_title_left();
    ty := viewport_title_top();
    room := viewport_title_room();
    draw_text(bg, .TITLE, .{tx, ty}, UI_TEXT, fit_text(.TITLE, VIEWPORT_TITLE, room));
    draw_text(bg, .SECONDARY, .{tx, floor(ty + font_height(.TITLE) + UI_LINE_GAP * s)}, UI_MUTED, fit_text(.SECONDARY, viewport_summary(), room));

    ui_perfusion_toggle();
    ui_tool_banner();
    ui_callouts();
    ui_legend_pill(bg);
}

plural :: (n: int, one: string, many: string) -> string {
    return tprint("% %", n, ifx n == 1 then one else many);
}

VIEWPORT_TITLE :: "Procedure summary";

viewport_summary :: () -> string {
    c := *app.the_case;
    return tprint("% dominance  ·  %  ·  %  ·  %", ifx c.dominance == .RIGHT then "Right" else "Left",
                  plural(c.stenoses.count, "stenosis", "stenoses"), plural(c.grafts.count, "graft", "grafts"),
                  plural(c.collaterals.count, "collateral", "collaterals"));
}

// The overlays' bands, from the fonts and the viewport (window pixels), so the callout
// layout and the camera's home view don't depend on what was drawn last frame.
viewport_title_top :: () -> float {
    return floor(ui.view.y + UI_PANEL_PAD_Y * ui.scale);
}

viewport_title_left :: () -> float {
    return floor(ui.view.x + UI_OVERLAY_INSET * ui.scale);
}

// The width the title and summary may take: they stop short of the Perfusion switch.
viewport_title_room :: () -> float {
    return perfusion_toggle_left() - UI_GROUP_GAP * ui.scale - viewport_title_left();
}

// The title block as drawn: "Procedure summary" and the summary line.
viewport_title_rect :: () -> lo: Vector2, hi: Vector2 {
    room := viewport_title_room();
    w := max(text_size(.TITLE, fit_text(.TITLE, VIEWPORT_TITLE, room)).x, text_size(.SECONDARY, fit_text(.SECONDARY, viewport_summary(), room)).x);
    return .{viewport_title_left(), viewport_title_top()}, .{viewport_title_left() + w, viewport_header_bottom()};
}

// Below "Procedure summary" and its summary line.
viewport_header_bottom :: () -> float {
    return viewport_title_top() + floor(font_height(.TITLE) + UI_LINE_GAP * ui.scale + font_height(.SECONDARY));
}

perfusion_toggle_height :: () -> float {
    return floor(max(toggle_track_height(), font_height(.BODY)) + 2 * UI_ITEM_GAP * ui.scale);
}

perfusion_toggle_bottom :: () -> float {
    return viewport_title_top() + perfusion_toggle_height();
}

PERFUSION_LABEL :: "Perfusion";

perfusion_toggle_left :: () -> float {
    s := ui.scale;
    return floor(ui.view.x + ui.view.w - UI_OVERLAY_INSET * s - toggle_width(PERFUSION_LABEL) - 2 * UI_OVERLAY_PAD * s - 2);
}

legend_height :: () -> float {
    return floor(max(UI_ROW_H * ui.scale, font_height(.SECONDARY) + 2 * UI_ITEM_GAP * ui.scale));
}

// The top of the stenosis legend pill.
legend_top :: () -> float {
    v := ui.view;
    return floor(v.y + v.h - UI_PANEL_PAD_Y * ui.scale - legend_height());
}

// The legend pill, centered at the bottom; wider while the perfusion overlay is on.
legend_rect :: () -> lo: Vector2, hi: Vector2 {
    v := ui.view;
    w := legend_width();
    x := floor(v.x + (v.w - w) * 0.5);
    return .{x, legend_top()}, .{x + w, legend_top() + legend_height()};
}

// The part of the viewport the camera's home view fits the heart into (camera_frame,
// camera_reset, camera_set_fit), so the heart never sits under the overlays: below the
// title block and the Perfusion switch, above the legend pill, a group gap from each,
// and the overlay inset from the sides. The callout columns reserve no room: their
// boxes sit at the sides over whatever is there, leaders pointing in. When less than
// a quarter of the viewport's height or width would be left (a tiny window at a large
// UI scale), the whole viewport within the inset, and `clear` is false.
view_home_fit :: () -> Camera_Fit, clear: bool {
    s := ui.scale;
    v := ui.view;
    gap := UI_GROUP_GAP * s;
    inset := UI_OVERLAY_INSET * s;
    fit := camera_fit_viewport(v.w, v.h);
    fit.left   = inset;
    fit.right  = v.w - inset;
    fit.top    = max(viewport_header_bottom(), perfusion_toggle_bottom()) + gap - v.y;
    fit.bottom = legend_top() - gap - v.y;
    if fit.bottom - fit.top < v.h * 0.25 || fit.right - fit.left < v.w * 0.25 {
        fit.top, fit.bottom = inset, v.h - inset;
        if fit.right - fit.left < v.w * 0.25  fit.left, fit.right = 0, v.w;
        return fit, false;
    }
    return fit, true;
}

#scope_file

overlay_begin :: (name: string, pos: Vector2, pivot: Vector2, padding: Vector2) -> bool {
    s := ui.scale;
    ImGui.SetNextWindowPos(pos, .Always, pivot);
    ImGui.PushStyleColor(.WindowBg, UI_BG_CALLOUT);
    ImGui.PushStyleColor(.Border, UI_BORDER);
    ImGui.PushStyleVar(.WindowPadding, padding);
    ImGui.PushStyleVar(.WindowRounding, 6 * s);
    ImGui.PushStyleVar(.WindowBorderSize, 1);
    open := ImGui.Begin(temp_c_string(name), null, OVERLAY_FLAGS & ~.NoBackground | .AlwaysAutoResize);
    ImGui.PopStyleVar(3);
    ImGui.PopStyleColor(2);
    return open;
}

ui_perfusion_toggle :: () {
    s := ui.scale;
    v := ui.view;
    // The box is perfusion_toggle_height() tall: the padding centers the switch row.
    row := max(toggle_track_height(), font_height(.BODY));
    pad := Vector2.{UI_OVERLAY_PAD * s, (perfusion_toggle_height() - row) * 0.5};
    overlay_begin("##perfusion", .{v.x + v.w - UI_OVERLAY_INSET * s, viewport_title_top()}, .{1, 0}, pad);
    ui_toggle("##perfusiontoggle", *ui.show_perfusion, PERFUSION_LABEL);
    if ImGui.IsItemHovered(.DelayNormal) {
        ui_simple_tooltip("Tint segments downstream of a >= 70 % lesion, >= 50 % in the left main\n(at risk), and those a graft reaches past it (reperfused).");
    }
    ImGui.End();
}

// While an add tool is active: what it expects next, the conduit choice for grafts,
// any feedback, and Cancel. It goes into a corner of the viewport that the heart does
// not cover: top-right under the Perfusion toggle, else top-left under the summary,
// else a bottom corner, at the widest width (400 down to 280 px) that stays clear; a
// narrow banner wraps its text and stacks the graft choices. Failing all of these, the
// spot the heart covers least. The callouts of that side stack around it.
ui_tool_banner :: () {
    s  := ui.scale;
    v  := ui.view;
    ts := *app.tools;
    ui.tool_banner_shown = false;
    if ts.tool == .SELECT return;
    prompt, step, steps := tools_prompt(ts);

    margin := UI_OVERLAY_INSET * s;
    gap := UI_GROUP_GAP * s;
    best: Vector2;
    width: float;
    best_count := S64_MAX;
    for w: float.[400, 360, 320, 280] {
        content_w := floor(w * s);
        size := Vector2.{content_w + 2 * UI_CARD_PAD_X * s, ifx w >= 360 then 128 * s else 176 * s};   // estimate until drawn at this width
        if content_w == ui.tool_banner_width && ui.tool_banner_size.y > 0  size = ui.tool_banner_size;
        corners := Vector2.[
            .{v.x + v.w - margin - size.x, perfusion_toggle_bottom() + gap},
            .{v.x + margin, viewport_header_bottom() + gap},
            .{v.x + v.w - margin - size.x, legend_top() - gap - size.y},
            .{v.x + margin, legend_top() - gap - size.y},
        ];
        for corners {
            count := silhouette_points_in(it, it + size + Vector2.{8 * s, 8 * s});
            if count < best_count { best, width, best_count = it, content_w, count; }
            if count == 0 break;
        }
        if best_count == 0 break;
    }
    ui.tool_banner_shown = true;
    ui.tool_banner_pos   = best;
    ui.tool_banner_width = width;
    overlay_begin("##toolbanner", best, .{0, 0}, .{UI_CARD_PAD_X * s, UI_OVERLAY_PAD * s});
    dl := ImGui.GetWindowDrawList();
    pos := ImGui.GetCursorScreenPos();
    ImGui.Dummy(.{width, 1});   // fixes the banner width
    ImGui.SetCursorScreenPos(pos);
    // Title row, as tall as the Cancel button: the tool name and the step on one baseline.
    row_h := floor(UI_ROW_H * s);
    baseline := baseline_centered(.BODY_STRONG, pos.y + row_h * 0.5);
    indent := floor(16 * s);
    ui_dot(dl, .{pos.x + 4 * s, pos.y + row_h * 0.5}, 4 * s, UI_PRIMARY_HOVER);
    x := draw_text_on_baseline(dl, .BODY_STRONG, pos.x + indent, baseline, UI_TEXT, tool_name(ts.tool));
    if steps > 1  draw_text_on_baseline(dl, .SECONDARY, x + floor(UI_ITEM_GAP * s), baseline, UI_MUTED, tprint("Step % of %", step, steps));
    // Cancel, right-aligned: "Cancel" plus an Esc key cap.
    cancel_label := "Cancel";
    cap := "Esc";
    cs := text_size(.SECONDARY, cancel_label);
    ks := text_size(.SECONDARY, cap);
    inset := floor(UI_ITEM_GAP * s);
    cancel_w := cs.x + ks.x + 8 * s + 3 * inset;
    cpos := Vector2.{pos.x + width - cancel_w + inset, pos.y};
    ImGui.SetCursorScreenPos(cpos);
    if ImGui.InvisibleButton("##cancel", .{cancel_w, row_h})  tools_cancel(ts);
    cancel_hovered := ImGui.IsItemHovered();
    if cancel_hovered  dl.AddRectFilled(dl, cpos, cpos + Vector2.{cancel_w, row_h}, col32(UI_SECONDARY), 4 * s);
    kx := draw_text_on_baseline(dl, .SECONDARY, cpos.x + inset, baseline, ifx cancel_hovered then UI_TEXT else UI_MUTED, cancel_label) + inset;
    ty := line_top_for_baseline(.SECONDARY, baseline);
    dl.AddRect(dl, .{kx, ty - 1 * s}, .{kx + ks.x + 8 * s, ty + ks.y + 1 * s}, col32(ui_hex(0x4a4a4a)), 3 * s);
    draw_text_on_baseline(dl, .SECONDARY, kx + 4 * s, baseline, UI_MUTED, cap);

    ImGui.SetCursorScreenPos(pos + Vector2.{indent, row_h + UI_LINE_GAP * s});
    ImGui.PushTextWrapPos(ImGui.GetCursorPosX() + width - indent);
    ImGui.PushStyleColor(.Text, ifx ts.feedback.count then UI_AMBER else UI_MUTED);
    ImGui.TextWrapped("%", ifx ts.feedback.count then ts.feedback else prompt);
    ImGui.PopStyleColor();
    ImGui.PopTextWrapPos();

    if ts.tool == .ADD_GRAFT {
        ImGui.SetCursorScreenPos(.{pos.x + indent, ImGui.GetCursorScreenPos().y + UI_LINE_GAP * s});
        kinds := string.["LIMA", "RIMA", "SVG", "RADIAL"];
        kinds_w, choice_w := floor(224 * s), floor(136 * s);
        choice_gap := UI_OVERLAY_PAD * s;
        kind := ui_segmented("graftkind", kinds, cast(int) ts.graft_kind, kinds_w, .SECONDARY);
        if kind != cast(int) ts.graft_kind  tools_set_graft_kind(ts, cast(Graft_Kind) kind);
        if indent + kinds_w + choice_gap + choice_w <= width  ImGui.SameLine(0, choice_gap);
        else                                                 ImGui.SetCursorScreenPos(.{pos.x + indent, ImGui.GetCursorScreenPos().y});
        if graft_is_mammary(ts.graft_kind) {
            configuration := ui_segmented("graftconfig", .["In situ", "Free"], cast(int) ts.graft_configuration, choice_w, .SECONDARY);
            if configuration != cast(int) ts.graft_configuration  tools_set_graft_configuration(ts, cast(Graft_Configuration) configuration);
        } else {
            ImGui.SetCursorPosY(ImGui.GetCursorPosY() + floor((UI_ROW_H * s - font_height(.SECONDARY)) * 0.5));
            ui_push_font(.SECONDARY);
            ImGui.TextColored(UI_FAINT, "aorto-coronary");
            ImGui.PopFont();
        }
    }
    ui.tool_banner_size = ImGui.GetWindowSize();
    ImGui.End();
}

// How many of the heart's silhouette sample points project into the rectangle.
silhouette_points_in :: (lo: Vector2, hi: Vector2) -> s64 {
    view, proj := view_matrices();
    v := ui.view;
    count := 0;
    for app.silhouette_points {
        q, visible := world_to_screen(it, v.w, v.h, view, proj);
        if !visible continue;
        x, y := q.x + v.x, q.y + v.y;
        if x >= lo.x && x <= hi.x && y >= lo.y && y <= hi.y  count += 1;
    }
    return count;
}

// ---------------------------------------------------------------------------
// Callouts: one box per graft and collateral at the side of the viewport nearest the
// item, with a leader line to the item's 3D midpoint. Hidden while the midpoint is
// off-screen. Clicking one selects the item.
//
// The boxes are measured with the real fonts and never overlap, at any window size and
// DPI scale. Each side is a column between the summary (or the Perfusion switch, or the
// tool banner) and the legend, stacked by anchor y. When a column is too short for its
// boxes, in this order: boxes move to the other side while that has room; the gaps
// shrink to UI_LINE_GAP; the boxes of the column collapse to their first line; boxes
// farthest from the selection are hidden. When the two columns would touch (a narrow
// viewport), both sides share one column.

#scope_export

Callout_Line :: struct { text: string; suffix: string; }

Callout :: struct {
    kind:   Selection_Kind;
    id:     u32;
    anchor: Vector2;
    lines:  [4] Callout_Line;
    line_count: int;
    compact: bool;   // only the first line is shown
    size:   Vector2;
    right:  bool;
    x, y:   float;   // the box, window pixels
}

// The vertical room of the two columns, window pixels.
Callout_Bounds :: struct {
    top, bottom: [2] float;   // [0] left, [1] right
}

// The callouts of the visible grafts and collaterals with their boxes placed
// (x, y, size), in temp memory. Boxes that can't fit are left out. Also used by the
// selftest.
callout_layout :: () -> [..] Callout {
    s := ui.scale;
    v := ui.view;
    c := *app.the_case;
    callouts: [..] Callout;
    callouts.allocator = temp;

    for app.callout_anchors {
        p, visible := project_to_window(it.world);
        margin := 4 * s;
        if !visible || p.x < v.x + margin || p.x > v.x + v.w - margin || p.y < v.y + margin || p.y > v.y + v.h - margin  continue;
        co: Callout;
        co.kind, co.id, co.anchor = it.kind, it.id, p;
        if it.kind == .GRAFT {
            g := case_find_graft(c, it.id);
            if !g continue;
            add_line(*co, graft_display_name(g), "(Graft)");
            if graft_is_aortic(g)  add_line(*co, "Aorta", "");
            add_line(*co, segment_name(g.target_segment), "");
        } else {
            k := case_find_collateral(c, it.id);
            if !k continue;
            add_line(*co, segment_name(k.from_segment), "(Collateral)");
            add_line(*co, segment_name(k.to_segment), "");
            add_line(*co, collateral_flow_name(k.flow), "(Flow)");
            if k.rentrop_grade >= 0  add_line(*co, tprint("Rentrop %", k.rentrop_grade), "(Grade)");
        }
        co.size  = callout_size(*co);
        co.right = p.x > v.x + v.w * 0.5;
        array_add(*callouts, co);
    }
    if !callouts.count return callouts;

    gap := UI_GROUP_GAP * s;
    bounds: Callout_Bounds;
    top := viewport_header_bottom() + gap;
    bottom := legend_top() - gap;
    bounds.top[0], bounds.bottom[0] = top, bottom;
    bounds.top[1], bounds.bottom[1] = max(top, perfusion_toggle_bottom() + gap), bottom;
    if ui.tool_banner_shown {
        // The banner's corner of its side: that column stacks below or above it.
        side := ifx ui.tool_banner_pos.x > v.x + v.w * 0.5 then 1 else 0;
        banner_top    := ui.tool_banner_pos.y;
        banner_bottom := banner_top + ui.tool_banner_size.y;
        if banner_top < v.y + v.h * 0.5  bounds.top[side]    = max(bounds.top[side], banner_bottom + gap);
        else                             bounds.bottom[side] = min(bounds.bottom[side], banner_top - gap);
    }
    callout_place(*callouts, bounds);
    return callouts;
}

// Places the measured callouts into the two columns (see above); removes the ones
// that don't fit. Needs the fonts (a collapsed box is measured again).
callout_place :: (callouts: *[..] Callout, bounds: Callout_Bounds) {
    s := ui.scale;
    v := ui.view;
    inset   := UI_OVERLAY_INSET * s;
    gap     := UI_ITEM_GAP * s;
    min_gap := UI_LINE_GAP * s;
    leader  := 2 * UI_ITEM_GAP * s;   // room for a leader stub between facing columns

    // Anchor y order (then id, so the order is stable).
    quick_sort(callouts.*, (a: Callout, b: Callout) -> s64 {
        if a.anchor.y < b.anchor.y return -1;
        if a.anchor.y > b.anchor.y return 1;
        return cast(s64) a.id - cast(s64) b.id;
    });
    // A box wider than the viewport allows can't be shown.
    i := 0;
    while i < callouts.count {
        if callouts.*[i].size.x > v.w - 2 * inset  array_ordered_remove_by_index(callouts, i);
        else                                       i += 1;
    }

    room :: (side: int) -> float #expand { return max(bounds.bottom[side] - bounds.top[side], 0); }
    need :: (side: int, gap: float) -> float #expand {
        total, n := 0.0, 0;
        for callouts.*  if (cast(int) it.right) == side { total += it.size.y; n += 1; }
        return total + gap * max(n - 1, 0);
    }
    widest :: (side: int) -> float #expand {
        w := 0.0;
        for callouts.*  if (cast(int) it.right) == side  w = max(w, it.size.x);
        return w;
    }
    columns_fit_side_by_side :: () -> bool #expand {
        return widest(0) + widest(1) + 2 * inset + leader <= v.w;
    }

    // 1. Spill: move the box whose anchor is nearest the other side while that side has room.
    for side: 0..1 {
        other := 1 - side;
        while need(side, gap) > room(side) {
            best := -1;
            for callouts.* {
                if (cast(int) it.right) != side continue;
                if need(other, gap) + it.size.y + gap > room(other) continue;
                if best < 0 || (ifx side == 0 then it.anchor.x > callouts.*[best].anchor.x else it.anchor.x < callouts.*[best].anchor.x)  best = it_index;
            }
            if best < 0 break;
            callouts.*[best].right = other == 1;
            if !columns_fit_side_by_side() { callouts.*[best].right = side == 1; break; }
        }
    }

    // A narrow viewport: one shared column, whatever the side.
    shared := !columns_fit_side_by_side();
    columns := ifx shared then 1 else 2;
    column_top, column_bottom: [2] float;
    for 0..1  column_top[it], column_bottom[it] = bounds.top[it], bounds.bottom[it];
    if shared {
        column_top[0]    = max(bounds.top[0], bounds.top[1]);
        column_bottom[0] = min(bounds.bottom[0], bounds.bottom[1]);
    }
    in_column :: (right: bool, column: int) -> bool #expand { return shared || (cast(int) right) == column; }
    column_need :: (column: int, gap: float) -> float #expand {
        total, n := 0.0, 0;
        for callouts.*  if in_column(it.right, column) { total += it.size.y; n += 1; }
        return total + gap * max(n - 1, 0);
    }

    selected := -1;
    for callouts.*  if tools_is_selected(*app.tools, it.kind, it.id)  selected = it_index;

    for column: 0..columns - 1 {
        available := max(column_bottom[column] - column_top[column], 0);
        // 2. Collapse to the first line, 3. hide, while even the tightest gaps overflow.
        if column_need(column, min_gap) > available {
            for * callouts.*  if in_column(it.right, column) && !it.compact {
                it.compact = true;
                it.size = callout_size(it);
            }
        }
        while column_need(column, min_gap) > available {
            // The box farthest (in the stacking order) from the selection, else the last.
            victim := -1;
            pivot := ifx selected >= 0 then callouts.*[selected].anchor.y else -FLOAT32_MAX;
            for callouts.* {
                if !in_column(it.right, column) || (selected >= 0 && tools_is_selected(*app.tools, it.kind, it.id)) continue;
                if victim < 0 || abs(it.anchor.y - pivot) >= abs(callouts.*[victim].anchor.y - pivot)  victim = it_index;
            }
            if victim < 0 {
                // Only the selected box is left and it doesn't fit either.
                victim = selected;
            }
            array_ordered_remove_by_index(callouts, victim);
            selected = -1;
            for callouts.*  if tools_is_selected(*app.tools, it.kind, it.id)  selected = it_index;
        }

        // 4. The gap: UI_ITEM_GAP, less if that's what fits.
        n := 0;
        heights := 0.0;
        for callouts.*  if in_column(it.right, column) { n += 1; heights += it.size.y; }
        if !n continue;
        column_gap := gap;
        if n > 1 && heights + gap * (n - 1) > available  column_gap = max((available - heights) / (n - 1), min_gap);

        // 5. Stack: each box centered on its anchor if it can, pushed down past the
        // previous one, then back up from the bottom. The boxes fit, so the top holds.
        y := column_top[column];
        for * callouts.* {
            if !in_column(it.right, column) continue;
            it.y = max(it.anchor.y - it.size.y * 0.5, y);
            y = it.y + it.size.y + column_gap;
        }
        limit := column_bottom[column];
        for < index: 0..callouts.count - 1 {
            co := *callouts.*[index];
            if !in_column(co.right, column) continue;
            if co.y + co.size.y > limit  co.y = limit - co.size.y;
            limit = co.y - column_gap;
        }
        for * callouts.*  if in_column(it.right, column)  it.y = floor(max(it.y, column_top[column]));
    }
    for * callouts.*  it.x = floor(ifx it.right then v.x + v.w - inset - it.size.x else v.x + inset);
}

#scope_file

ui_callouts :: () {
    s := ui.scale;
    callouts := callout_layout();
    bg := ImGui.GetBackgroundDrawList();
    for * co: callouts {
        x, y := co.x, co.y;
        selected := tools_is_selected(*app.tools, co.kind, co.id);

        ImGui.SetNextWindowPos(.{x, y});
        ImGui.SetNextWindowSize(co.size);
        ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{0, 0});
        ImGui.Begin(cstr("##callout%_%", cast(int) co.kind, co.id), null, OVERLAY_FLAGS);
        ImGui.PopStyleVar();
        clicked := ImGui.InvisibleButton("##box", co.size);
        hovered := ImGui.IsItemHovered();
        if clicked  tools_select(*app.tools, co.kind, co.id);
        if hovered  ui.hover_card = .{co.kind, co.id};
        dl := ImGui.GetWindowDrawList();
        draw_callout_box(dl, co, .{x, y}, selected, hovered);
        ImGui.End();

        // Leader: a short horizontal stub out of the box, then straight to the anchor.
        edge := ifx co.right then x else x + co.size.x;
        stub := ifx co.right then -14 * s else 14 * s;
        ly := y + floor(callout_first_line_center(co));
        line_color := ifx selected then UI_CYAN else ifx hovered then ui_hex(0xc8c8c8) else ui_hex(0x8a8a8a, 0.9);
        thickness := ifx selected then 1.5 * s else 1.0 * s;
        bg.AddLine(bg, .{edge, ly}, .{edge + stub, ly}, col32(line_color), thickness);
        bg.AddLine(bg, .{edge + stub, ly}, co.anchor, col32(line_color), thickness);
        bg.AddCircleFilled(bg, co.anchor, 4 * s, col32(ui_hex(0x181818)), 16);
        bg.AddCircleFilled(bg, co.anchor, 2.5 * s, col32(ifx selected then UI_CYAN else ui_hex(0xd0d0d0)), 16);
    }
}

add_line :: (co: *Callout, text: string, suffix: string) {
    if co.line_count >= co.lines.count return;
    co.lines[co.line_count] = .{text, suffix};
    co.line_count += 1;
}

CALLOUT_ACCENT :: 4.0;   // the selected box's accent bar

// The first line is the body-strong title, the others secondary sub-lines; suffixes
// ("(Graft)", "(Flow)") are secondary and muted.
line_style :: (index: int) -> Type_Style { return ifx index == 0 then .BODY_STRONG else .SECONDARY; }

shown_lines :: (co: *Callout) -> int { return ifx co.compact then min(co.line_count, 1) else co.line_count; }

callout_size :: (co: *Callout) -> Vector2 {
    s := ui.scale;
    w, h := 0.0, 0.0;
    for 0..shown_lines(co) - 1 {
        line := co.lines[it];
        lw := text_size(line_style(it), line.text).x;
        if line.suffix.count  lw += UI_LINE_GAP * 1.5 * s + text_size(.SECONDARY, line.suffix).x;
        w = max(w, lw);
        h += font_height(line_style(it));
        if it  h += UI_LINE_GAP * s;
    }
    pad_y := ifx co.compact then UI_ITEM_GAP else UI_OVERLAY_PAD - 2;   // 10: the text block's ascent and descent look even
    return .{floor(w + (UI_OVERLAY_PAD * 2 + CALLOUT_ACCENT) * s), floor(h + pad_y * 2 * s)};
}

callout_pad_y :: (co: *Callout) -> float {
    lines_h := 0.0;
    for 0..shown_lines(co) - 1  lines_h += font_height(line_style(it)) + ifx it then UI_LINE_GAP * ui.scale else 0;
    return floor((co.size.y - lines_h) * 0.5);
}

callout_first_line_center :: (co: *Callout) -> float {
    return callout_pad_y(co) + font_height(.BODY_STRONG) * 0.5;
}

draw_callout_box :: (dl: *ImGui.ImDrawList, co: *Callout, pos: Vector2, selected: bool, hovered: bool) {
    s := ui.scale;
    rounding := UI_ROUNDING * s;
    bg := ifx selected then ui_hex(0x263034, 0.96) else ifx hovered then ui_hex(0x2c2c2c, 0.96) else UI_BG_CALLOUT;
    dl.AddRectFilled(dl, pos, pos + co.size, col32(bg), rounding);
    dl.AddRect(dl, pos, pos + co.size, col32(ifx selected then ui_hex(0x19c3d3, 0.55) else UI_BORDER), rounding);
    if selected  dl.AddRectFilled(dl, pos, pos + Vector2.{CALLOUT_ACCENT * s, co.size.y}, col32(UI_CYAN), rounding, .RoundCornersLeft);
    x := pos.x + (UI_OVERLAY_PAD + CALLOUT_ACCENT * 0.5) * s;
    y := pos.y + callout_pad_y(co);
    for 0..shown_lines(co) - 1 {
        line := co.lines[it];
        style := line_style(it);
        baseline := y + ui.fonts[style].Ascent;
        after := draw_text_on_baseline(dl, style, x, baseline, ifx it == 0 then UI_TEXT else UI_TEXT_DIM, line.text);
        if line.suffix.count  draw_text_on_baseline(dl, .SECONDARY, after + UI_LINE_GAP * 1.5 * s, baseline, UI_MUTED, line.suffix);
        y += font_height(style) + UI_LINE_GAP * s;
    }
}

// ---------------------------------------------------------------------------
// The stenosis legend pill at the bottom center; with the perfusion overlay on, it
// also explains the overlay colors.

Legend_Item :: struct { color: Vector4; text: string; }

LEGEND_LABEL      :: "Stenosis";
LEGEND_PERF_LABEL :: "Perfusion";

legend_items :: () -> [3] Legend_Item {
    band_range :: (lo: int, hi: int) -> string { return tprint("%1%2%3 %4", lo, EN_DASH(), hi, "%"); }
    return .[.{severity_band_color(.MILD),     band_range(0, 39)},
             .{severity_band_color(.MODERATE), band_range(40, 69)},
             .{severity_band_color(.SEVERE),   band_range(70, 100)}];
}

legend_perf_items :: () -> [2] Legend_Item {
    return .[.{perfusion_color(.AT_RISK), "At risk"}, .{perfusion_color(.REPERFUSED), "Reperfused"}];
}

legend_item_gap :: () -> float { return UI_GROUP_GAP * ui.scale; }
legend_dot_r    :: () -> float { return 4.5 * ui.scale; }
legend_dot_gap  :: () -> float { return UI_ITEM_GAP * ui.scale; }
legend_pad_x    :: () -> float { return UI_GROUP_GAP * ui.scale; }

legend_list_width :: (list: [] Legend_Item) -> float {
    total := 0.0;
    for list  total += legend_dot_r() * 2 + legend_dot_gap() + text_size(.SECONDARY, it.text).x + legend_item_gap();
    return total;
}

legend_width :: () -> float {
    item_gap := legend_item_gap();
    items, perf_items := legend_items(), legend_perf_items();
    w := legend_pad_x() * 2 + text_size(.SECONDARY, LEGEND_LABEL).x + item_gap + legend_list_width(items) - item_gap;
    if ui.show_perfusion  w += 2 * item_gap + text_size(.SECONDARY, LEGEND_PERF_LABEL).x + legend_list_width(perf_items);
    return floor(w);
}

ui_legend_pill :: (dl: *ImGui.ImDrawList) {
    s := ui.scale;
    items, perf_items := legend_items(), legend_perf_items();
    item_gap := legend_item_gap();
    dot_r := legend_dot_r();
    dot_gap := legend_dot_gap();
    pad_x := legend_pad_x();
    h := legend_height();
    lo, hi := legend_rect();
    x, y := lo.x, lo.y;
    w := hi.x - lo.x;
    dl.AddRectFilled(dl, .{x, y}, .{x + w, y + h}, col32(UI_BG_CALLOUT), h * 0.5);
    dl.AddRect(dl, .{x, y}, .{x + w, y + h}, col32(UI_BORDER), h * 0.5);

    mid := y + h * 0.5;
    text_h := font_height(.SECONDARY);
    cx := x + pad_x;
    draw_items :: (title: string, list: [] Legend_Item) #expand {
        draw_text(dl, .SECONDARY, .{floor(cx), floor(mid - text_h * 0.5)}, UI_MUTED, title);
        cx += text_size(.SECONDARY, title).x + item_gap;
        for list {
            ui_dot(dl, .{cx + dot_r, mid}, dot_r, it.color);
            cx += dot_r * 2 + dot_gap;
            draw_text(dl, .SECONDARY, .{floor(cx), floor(mid - text_h * 0.5)}, UI_TEXT, it.text);
            cx += text_size(.SECONDARY, it.text).x + item_gap;
        }
    }
    draw_items(LEGEND_LABEL, items);
    if ui.show_perfusion {
        dl.AddLine(dl, .{floor(cx), mid - 9 * s}, .{floor(cx), mid + 9 * s}, col32(UI_BORDER), 1);
        cx += item_gap;
        draw_items(LEGEND_PERF_LABEL, perf_items);
    }
}
