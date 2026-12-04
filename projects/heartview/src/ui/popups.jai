// The hover tooltip, the Add stenosis / Add collateral popups, the import report and
// the error modal.

ui_hover_tooltip :: () {
    if !app.mouse_in_view || app.gesture != .NONE return;
    if ImGui.IsPopupOpen("", .AnyPopupId | .AnyPopupLevel) return;
    c := *app.the_case;

    title, detail: string;
    hit := app.hover;
    obj := app.hover_finding;
    if obj.kind == .STENOSIS {
        st := case_find_stenosis(c, obj.id);
        if st {
            title  = segment_name(st.segment);
            detail = tprint("Segment %  ·  % stenosis  ·  %  ·  %", segment_code(st.segment), pct(st.severity_pct), stenosis_label(st), mm(st.length_mm));
        }
    } else if obj.kind == .GRAFT {
        g := case_find_graft(c, obj.id);
        if g {
            title  = graft_title(g);
            detail = tprint("Graft  ·  segment %  ·  drag the handle to slide the anastomosis", segment_code(g.target_segment));
        }
    } else if obj.kind == .COLLATERAL {
        k := case_find_collateral(c, obj.id);
        if k {
            title  = collateral_title(k);
            detail = tprint("Collateral  ·  %  ·  %", collateral_flow_name(k.flow), rentrop_label(k.rentrop_grade));
        }
    } else if hit.hit {
        if hit.is_aorta {
            title  = "Ascending aorta";
            detail = ifx app.tools.tool == .ADD_GRAFT then "Click to place the proximal anastomosis" else "";
        } else if hit.graft_id {
            g := case_find_graft(c, hit.graft_id);
            if g  title, detail = graft_title(g), "Graft";
        } else if hit.collateral_id {
            k := case_find_collateral(c, hit.collateral_id);
            if k  title, detail = collateral_title(k), "Collateral";
        } else if hit.segment != .NONE {
            title  = segment_name(hit.segment);
            detail = tprint("Segment %  ·  %", segment_code(hit.segment), segment_long_name(hit.segment));
        }
    }
    if !title.count return;

    s := ui.scale;
    // The selftest's parked cursor is not ImGui's mouse: place the tooltip by hand.
    if selftest.hold_mouse  ImGui.SetNextWindowPos(.{app.mouse_x + 16 * s, app.mouse_y + 12 * s});
    ImGui.PushStyleVar(.WindowPadding, UI_TOOLTIP_PAD * s);
    ImGui.PushStyleVar(.ItemSpacing, ImGui.ImVec2.{UI_ITEM_GAP * s, UI_LINE_GAP * s});
    ImGui.BeginTooltip();
    ui_push_font(.BODY_STRONG);
    ImGui.Text("%", title);
    ImGui.PopFont();
    if detail.count {
        ui_push_font(.SECONDARY);
        ImGui.TextColored(UI_MUTED, "%", detail);
        ImGui.PopFont();
    }
    ImGui.EndTooltip();
    ImGui.PopStyleVar(2);
}

// ---------------------------------------------------------------------------

STENOSIS_POPUP   :: "Add stenosis";
COLLATERAL_POPUP :: "Add collateral";

modal_begin :: (name: string) -> bool {
    s := ui.scale;
    v := ui.view;
    ImGui.SetNextWindowPos(.{v.x + v.w * 0.5, v.y + v.h * 0.42}, .Appearing, .{0.5, 0.5});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{UI_MODAL_PAD * s, UI_MODAL_PAD * s});
    ImGui.PushStyleVar(.WindowRounding, 8 * s);
    ImGui.PushStyleVar(.ItemSpacing, ImGui.ImVec2.{UI_ITEM_GAP * s, UI_ITEM_GAP * s});
    ImGui.PushStyleColor(.Border, UI_BORDER);
    open := ImGui.BeginPopupModal(temp_c_string(name), null, .AlwaysAutoResize | .NoSavedSettings | .NoTitleBar);
    ImGui.PopStyleColor();
    ImGui.PopStyleVar(3);
    return open;
}

// The title (section style), an optional muted sub-line, then the header gap.
modal_title :: (title: string, subtitle: string) {
    s := ui.scale;
    ui_push_font(.SECTION);
    ImGui.Text("%", title);
    ImGui.PopFont();
    if subtitle.count {
        ImGui.SetCursorPosY(ImGui.GetCursorPosY() - (UI_ITEM_GAP - UI_LINE_GAP) * s);
        ui_push_font(.SECONDARY);
        ImGui.TextColored(UI_MUTED, "%", subtitle);
        ImGui.PopFont();
    }
    ImGui.Dummy(.{1, (UI_HEADER_GAP - 2 * UI_ITEM_GAP) * s});
}

// A label column plus a control, for the popup forms.
form_label :: (label: string, label_w: float) {
    y := ImGui.GetCursorPosY();
    ImGui.SetCursorPosY(y + ImGui.GetStyle().FramePadding.y);
    ImGui.TextColored(UI_MUTED, "%", label);
    ImGui.SameLine(label_w);
    ImGui.SetCursorPosY(y);
}

// OK / Cancel, right-aligned. Enter = OK, Esc = Cancel.
modal_buttons :: (ok_label: string, width: float) -> ok: bool, cancel: bool {
    s := ui.scale;
    ImGui.Dummy(.{1, (UI_GROUP_GAP - 2 * UI_ITEM_GAP) * s});
    bw := modal_button_width(.["Cancel", ok_label]);
    bh := floor(UI_BUTTON_H * s);
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + width - bw * 2 - UI_ITEM_GAP * s);
    cancel := ui_button("Cancel", size = .{bw, bh}) || ImGui.IsKeyPressed(.Escape, false);
    ImGui.SameLine();
    ok := ui_button(ok_label, .PRIMARY, .{bw, bh}) || ImGui.IsKeyPressed(.Enter, false);
    return ok, cancel;
}

// One width for a modal's buttons: at least 112, room for the longest label.
modal_button_width :: (labels: [] string) -> float {
    s := ui.scale;
    w := 112 * s;
    for labels  w = max(w, text_size(.BODY, it).x + 2 * 20 * s);
    return floor(w);
}

ui_stenosis_popup :: () {
    s  := ui.scale;
    ts := *app.tools;
    if ts.open_stenosis_popup {
        ts.open_stenosis_popup = false;
        ImGui.OpenPopup(STENOSIS_POPUP);
    }
    if !modal_begin(STENOSIS_POPUP) return;
    if !ts.has_pending_stenosis {
        ImGui.CloseCurrentPopup();   // cancelled elsewhere (Esc in the 3D view, tool change)
        ImGui.EndPopup();
        return;
    }
    st := *ts.pending_stenosis;
    width := floor(400 * s);
    label_w := floor(96 * s);
    modal_title("Add stenosis", tprint("% (segment %) at % of the segment", segment_name(st.segment), segment_code(st.segment), pct(st.t * 100)));

    form_label("Severity", label_w);
    ImGui.SetNextItemWidth(width - label_w);
    if ImGui.SliderFloat("##severity", *st.severity_pct, 0, 100, "%.0f %%")  st.severity_pct = severity_quantize(st.severity_pct);
    form_label("Length", label_w);
    ImGui.SetNextItemWidth(width - label_w);
    ImGui.SliderFloat("##length", *st.length_mm, STENOSIS_LENGTH_MIN_MM, STENOSIS_LENGTH_MAX_MM, "%.1f mm");

    // The band this lands in.
    dl := ImGui.GetWindowDrawList();
    // The band, and whether it is significant (on the same baseline, else below).
    right := ImGui.GetCursorScreenPos().x + width;
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + label_w);
    pos := ImGui.GetCursorScreenPos();
    line_h := ImGui.GetTextLineHeight();
    ui_dot(dl, .{pos.x + 5 * s, pos.y + line_h * 0.5}, 5 * s, severity_band_color(severity_band(st.severity_pct)));
    baseline := pos.y + ui.fonts[Type_Style.BODY].Ascent;
    x := draw_text_on_baseline(dl, .BODY, pos.x + 16 * s, baseline, UI_TEXT, stenosis_label(st));
    lines := 1;
    if stenosis_is_significant(st.segment, st.severity_pct) {
        hint := "significant: downstream territory at risk";
        x += UI_ITEM_GAP * s;
        if x + text_size(.SECONDARY, hint).x > right {
            x = pos.x + 16 * s;
            baseline += line_h + UI_LINE_GAP * s;
            lines = 2;
        }
        draw_text_on_baseline(dl, .SECONDARY, x, baseline, UI_MUTED, hint);
    }
    ImGui.Dummy(.{1, lines * line_h + (lines - 1) * UI_LINE_GAP * s});

    ok, cancel := modal_buttons("Add", width);
    if ok {
        tools_confirm_stenosis(ts, *app.the_case, st.severity_pct, st.length_mm);
        ImGui.CloseCurrentPopup();
    } else if cancel {
        tools_cancel_stenosis(ts);
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}

ui_collateral_popup :: () {
    s  := ui.scale;
    ts := *app.tools;
    if ts.open_collateral_popup {
        ts.open_collateral_popup = false;
        ui.collateral_popup_flow  = ts.pending_collateral.flow;
        ui.collateral_popup_grade = ts.pending_collateral.rentrop_grade;
        ImGui.OpenPopup(COLLATERAL_POPUP);
    }
    if !modal_begin(COLLATERAL_POPUP) return;
    if !ts.has_pending_collateral {
        ImGui.CloseCurrentPopup();
        ImGui.EndPopup();
        return;
    }
    k := ts.pending_collateral;
    width := floor(440 * s);
    label_w := floor(96 * s);
    modal_title("Add collateral", tprint("Donor % (segment %)  %  recipient % (segment %)",
                segment_name(k.from_segment), segment_code(k.from_segment), ARROW(), segment_name(k.to_segment), segment_code(k.to_segment)));

    form_label("Flow", label_w);
    flow := ui_segmented("flow", .["Antegrade", "Retrograde"], cast(int) ui.collateral_popup_flow, width - label_w);
    ui.collateral_popup_flow = cast(Collateral_Flow) flow;
    form_label("Rentrop", label_w);
    grade := ui_segmented("grade", .["Not graded", "0", "1", "2", "3"], ui.collateral_popup_grade + 1, width - label_w);
    ui.collateral_popup_grade = cast(s8) (grade - 1);
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + label_w);
    ui_push_font(.SECONDARY);
    g := ui.collateral_popup_grade;
    ImGui.TextColored(UI_MUTED, "%", ifx g >= 0 && g <= 3 then RENTROP_DESCRIPTIONS[g] else "Collateral filling not assessed");
    ImGui.PopFont();

    ok, cancel := modal_buttons("Add", width);
    if ok {
        tools_confirm_collateral(ts, *app.the_case, ui.collateral_popup_flow, ui.collateral_popup_grade);
        ImGui.CloseCurrentPopup();
    } else if cancel {
        tools_cancel_collateral(ts);
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}

// ---------------------------------------------------------------------------

IMPORT_POPUP :: "Import report";

ui_import_report :: () {
    s := ui.scale;
    if ui.open_import_report {
        ui.open_import_report = false;
        ImGui.OpenPopup(IMPORT_POPUP);
    }
    if !modal_begin(IMPORT_POPUP) return;
    r := *app.last_import;
    width := floor(560 * s);

    title, color := "Opened", Vector4.{0.12, 0.64, 0.36, 1};
    if !r.ok                          title, color = "Could not open the file", UI_RED;
    else if r.warnings.count          title, color = "Opened with warnings", UI_AMBER;
    dl := ImGui.GetWindowDrawList();
    pos := ImGui.GetCursorScreenPos();
    header_h := font_height(.SECTION);
    ui_dot(dl, .{pos.x + 6 * s, pos.y + header_h * 0.5 + 1 * s}, 6 * s, color);
    ImGui.SetCursorScreenPos(pos + Vector2.{20 * s, 0});
    ui_push_font(.SECTION);
    ImGui.Text("%", title);
    ImGui.PopFont();
    ImGui.SetCursorPosY(ImGui.GetCursorPosY() - (UI_ITEM_GAP - UI_LINE_GAP) * s);
    ui_push_font(.SECONDARY);
    ImGui.PushTextWrapPos(ImGui.GetCursorPosX() + width);
    ImGui.TextColored(UI_MUTED, "%", app.last_import_path);
    ImGui.PopTextWrapPos();
    ImGui.PopFont();
    if !r.ok  ImGui.TextColored(UI_MUTED, "The current case is unchanged.");

    // Counts.
    ImGui.Dummy(.{1, (UI_HEADER_GAP - 2 * UI_ITEM_GAP) * s});
    counts := tprint("%  ·  %  ·  %", plural(r.errors.count, "error", "errors"), plural(r.warnings.count, "warning", "warnings"),
                     plural(r.skipped_resources, "skipped resource", "skipped resources"));
    ImGui.Text("%", counts);

    if r.errors.count || r.warnings.count {
        line_h := ImGui.GetTextLineHeightWithSpacing();
        list_h := min(line_h * cast(float) (r.errors.count + r.warnings.count) * 2 + 2 * UI_OVERLAY_PAD * s, 320 * s);   // room for two lines each
        ImGui.PushStyleColor(.ChildBg, ui_hex(0x1e1e1e));
        ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{UI_OVERLAY_PAD * s, UI_OVERLAY_PAD * s});
        ImGui.BeginChild("##messages", .{width, list_h}, false, .AlwaysUseWindowPadding);
        message :: (text: string, kind: string, kind_color: Vector4) #expand {
            ImGui.TextColored(kind_color, "%", kind);
            ImGui.SameLine(floor(88 * s));
            ImGui.PushTextWrapPos(0);
            ImGui.Text("%", text);
            ImGui.PopTextWrapPos();
        }
        for r.errors    message(it, "Error", UI_ERROR_TEXT);
        for r.warnings  message(it, "Warning", UI_AMBER);
        ImGui.EndChild();
        ImGui.PopStyleVar();
        ImGui.PopStyleColor();
    } else {
        ImGui.Dummy(.{width, 1});
    }
    if r.skipped_resources {
        ui_push_font(.SECONDARY);
        ImGui.TextColored(UI_FAINT, "Skipped resources are types heartview does not read (for example an Encounter).");
        ImGui.PopFont();
    }

    ImGui.Dummy(.{1, (UI_GROUP_GAP - 2 * UI_ITEM_GAP) * s});
    bw := modal_button_width(.["Close"]);
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + width - bw);
    if ui_button("Close", .PRIMARY, .{bw, 0}) || ImGui.IsKeyPressed(.Escape, false) || ImGui.IsKeyPressed(.Enter, false) {
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}

ERROR_POPUP :: "Error";

ui_error_popup :: () {
    s := ui.scale;
    if app.open_error_popup {
        app.open_error_popup = false;
        ImGui.OpenPopup(ERROR_POPUP);
    }
    if !modal_begin(ERROR_POPUP) return;
    width := floor(440 * s);
    modal_title("Something went wrong", "");
    ImGui.PushTextWrapPos(ImGui.GetCursorPosX() + width);
    ImGui.Text("%", app.error_text);
    ImGui.PopTextWrapPos();
    ImGui.Dummy(.{1, (UI_GROUP_GAP - 2 * UI_ITEM_GAP) * s});
    bw := modal_button_width(.["OK"]);
    ImGui.SetCursorPosX(ImGui.GetCursorPosX() + width - bw);
    if ui_button("OK", .PRIMARY, .{bw, 0}) || ImGui.IsKeyPressed(.Enter, false) || ImGui.IsKeyPressed(.Escape, false) {
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}
