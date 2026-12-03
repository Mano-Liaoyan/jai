// Tooltip, modal popups and the import report window.

ui_hover_tooltip :: () {
    if !app.mouse_in_view || app.gesture != .NONE return;
    // The selftest's parked cursor is not ImGui's mouse: place the tooltip by hand.
    if selftest.hold_mouse  ImGui.SetNextWindowPos(.{app.mouse_x + 16, app.mouse_y + 10});
    c := *app.the_case;
    if app.hover_object.kind == .STENOSIS {
        s := case_find_stenosis(c, app.hover_object.id);
        if s {
            ImGui.SetTooltip("Seg % - %\n% stenosis (%), % mm", cast(int) s.segment, segment_name(s.segment),
                             pct(s.severity_pct), band_label(severity_band(s.severity_pct)),
                             formatFloat(s.length_mm, trailing_width = 1, zero_removal = .NO));
            return;
        }
    }
    if app.hover_object.kind == .GRAFT {
        g := case_find_graft(c, app.hover_object.id);
        if g {
            ImGui.SetTooltip("%\nDrag to slide the anastomosis", graft_label(g));
            return;
        }
    }
    if !app.hover.hit return;
    if app.hover.is_aorta {
        ImGui.SetTooltip("Ascending aorta");
    } else {
        ImGui.SetTooltip("Seg % - %", cast(int) app.hover.segment, segment_name(app.hover.segment));
    }
}

STENOSIS_POPUP :: "Add stenosis";

ui_stenosis_popup :: () {
    ts := *app.tools;
    if ts.open_stenosis_popup {
        ts.open_stenosis_popup = false;
        ImGui.OpenPopup(STENOSIS_POPUP);
    }
    center := ImGui.ImVec2.{cast(float) app.width * 0.5, cast(float) app.height * 0.5};
    ImGui.SetNextWindowPos(center, .Appearing, .{0.5, 0.5});
    if !ImGui.BeginPopupModal(STENOSIS_POPUP, null, .AlwaysAutoResize | .NoSavedSettings) return;

    if !ts.has_pending_stenosis {
        ImGui.CloseCurrentPopup();   // cancelled elsewhere (Esc in the 3D view, tool change)
        ImGui.EndPopup();
        return;
    }
    s := *ts.pending_stenosis;
    ImGui.Text("Seg % - %", cast(int) s.segment, segment_name(s.segment));
    ImGui.TextColored(UI_DIM, "at % of the segment", pct(s.t * 100));
    ImGui.Spacing();
    ImGui.SetNextItemWidth(240);
    ImGui.SliderFloat("Severity", *s.severity_pct, 0, 100, "%.0f %%");
    ImGui.SetNextItemWidth(240);
    ImGui.SliderFloat("Length", *s.length_mm, 1, 30, "%.1f mm");
    band := severity_band(s.severity_pct);
    ui_chip("##band", severity_band_color(band));
    ImGui.SameLine();
    ImGui.Text("%", band_label(band));
    if s.severity_pct >= SIGNIFICANT_STENOSIS_PCT {
        ImGui.SameLine();
        ImGui.TextColored(UI_DIM, "(significant: downstream at risk)");
    }
    ImGui.Spacing();
    if ImGui.Button("OK", .{110, 0}) || ImGui.IsKeyPressed(.Enter, false) {
        tools_confirm_stenosis(ts, *app.the_case, s.severity_pct, s.length_mm);
        ImGui.CloseCurrentPopup();
    }
    ImGui.SameLine();
    if ImGui.Button("Cancel", .{110, 0}) || ImGui.IsKeyPressed(.Escape, false) {
        tools_cancel_stenosis(ts);
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}

ui_import_report :: () {
    if !app.show_import_report return;
    r := *app.last_import;
    ImGui.SetNextWindowPos(.{cast(float) app.width * 0.5, cast(float) app.height * 0.35}, .Appearing, .{0.5, 0.5});
    ImGui.SetNextWindowSize(.{560, 0}, .Appearing);
    if ImGui.Begin("Import report", *app.show_import_report, .NoSavedSettings | .NoCollapse) {
        ImGui.TextWrapped("%", app.last_import_path);
        if r.ok  ImGui.Text("Opened.");
        else     ImGui.TextColored(UI_ERROR, "Not opened; the current case is unchanged.");
        ImGui.Text("% errors, % warnings, % skipped resources", r.errors.count, r.warnings.count, r.skipped_resources);
        if r.errors.count || r.warnings.count {
            ImGui.Separator();
            ImGui.BeginChild("##messages", .{0, min(18.0 * (r.errors.count + r.warnings.count) + 12, 260)}, false);
            for r.errors {
                ImGui.PushTextWrapPos(0);
                ImGui.TextColored(UI_ERROR, "error: %", it);
                ImGui.PopTextWrapPos();
            }
            for r.warnings {
                ImGui.PushTextWrapPos(0);
                ImGui.TextColored(UI_AMBER, "warning: %", it);
                ImGui.PopTextWrapPos();
            }
            ImGui.EndChild();
        }
        if ImGui.Button("Dismiss", .{110, 0})  app.show_import_report = false;
    }
    ImGui.End();
}

ERROR_POPUP :: "Error";

ui_error_popup :: () {
    if app.open_error_popup {
        app.open_error_popup = false;
        ImGui.OpenPopup(ERROR_POPUP);
    }
    ImGui.SetNextWindowPos(.{cast(float) app.width * 0.5, cast(float) app.height * 0.4}, .Appearing, .{0.5, 0.5});
    if !ImGui.BeginPopupModal(ERROR_POPUP, null, .AlwaysAutoResize | .NoSavedSettings) return;
    ImGui.PushTextWrapPos(480);
    ImGui.TextColored(UI_ERROR, "%", app.error_text);
    ImGui.PopTextWrapPos();
    if ImGui.Button("OK", .{110, 0}) || ImGui.IsKeyPressed(.Enter, false) || ImGui.IsKeyPressed(.Escape, false) {
        ImGui.CloseCurrentPopup();
    }
    ImGui.EndPopup();
}
