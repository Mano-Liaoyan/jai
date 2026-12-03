// The fixed panels: top bar, left "Case" panel, right "Perfusion" panel, status line.

ui_top_bar :: () {
    w := cast(float) app.width;
    ImGui.SetNextWindowPos(.{0, 0});
    ImGui.SetNextWindowSize(.{w, UI_TOP_BAR_HEIGHT});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{8, 6});
    ImGui.Begin("##topbar", null, PANEL_FLAGS | .NoTitleBar | .NoScrollbar | .NoScrollWithMouse);
    ImGui.PopStyleVar();

    // Disclaimer banner: always visible, amber.
    ImGui.PushStyleColor(.ChildBg, UI_AMBER);
    ImGui.BeginChild("##banner", .{-1, 24}, false, .NoScrollbar | .NoScrollWithMouse | .NoInputs);
    text := "RESEARCH PROTOTYPE - NOT FOR DIAGNOSTIC USE";
    size := ImGui.CalcTextSize(text);
    ImGui.SetCursorPosX(max((ImGui.GetWindowWidth() - size.x) * 0.5, 4));
    ImGui.SetCursorPosY((24 - size.y) * 0.5);
    ImGui.TextColored(UI_AMBER_TEXT, "%", text);
    ImGui.EndChild();
    ImGui.PopStyleColor();

    // File row + tools.
    ImGui.AlignTextToFramePadding();
    ImGui.Text("File");
    ImGui.SameLine();
    ImGui.SetNextItemWidth(460);
    enter := ImGui.InputText("##path", app.path_buffer.data, app.path_buffer.count, .EnterReturnsTrue);
    ImGui.SameLine();
    if ImGui.Button("Open") || enter  app_open(path_field_text());
    if ImGui.IsItemHovered()  ImGui.SetTooltip("Open the FHIR R4 JSON Bundle at this path (Ctrl+O)");
    ImGui.SameLine();
    if ImGui.Button("Save")  app_save(path_field_text());
    if ImGui.IsItemHovered()  ImGui.SetTooltip("Export the case as a FHIR R4 JSON Bundle to this path (Ctrl+S)");

    ImGui.SameLine(0, 28);
    ImGui.TextColored(UI_DIM, "Tool");
    ImGui.SameLine();
    ts := *app.tools;
    if ImGui.RadioButton("Select (1)",       ts.tool == .SELECT)        tools_set_tool(ts, .SELECT);
    ImGui.SameLine();
    if ImGui.RadioButton("Add stenosis (2)", ts.tool == .ADD_STENOSIS)  tools_set_tool(ts, .ADD_STENOSIS);
    ImGui.SameLine();
    if ImGui.RadioButton("Add graft (3)",    ts.tool == .ADD_GRAFT)     tools_set_tool(ts, .ADD_GRAFT);
    ImGui.SameLine();
    ImGui.SetNextItemWidth(90);
    kind := cast(s32) ts.graft_kind;
    if ImGui.Combo("##graftkind", *kind, "LIMA\0RIMA\0SVG\0RADIAL\0\0") {
        tools_set_graft_kind(ts, cast(Graft_Kind) kind);
        tools_set_tool(ts, .ADD_GRAFT);
    }
    if ImGui.IsItemHovered()  ImGui.SetTooltip("Graft conduit. LIMA/RIMA: in situ (one click on the target).\nSVG/RADIAL: click the aorta, then the target.");

    ImGui.SameLine(0, 28);
    if ImGui.Button("Frame (F)") {
        camera_frame(*app.camera, app.heart_center, app.heart_radius, cast(float) app.width / max(cast(float) app.height, 1));
    }
    ImGui.End();
}

ui_left_panel :: () {
    top := UI_TOP_BAR_HEIGHT;
    h := cast(float) app.height - top - UI_STATUS_HEIGHT;
    ImGui.SetNextWindowPos(.{0, top});
    ImGui.SetNextWindowSize(.{UI_LEFT_WIDTH, h});
    ImGui.Begin("Case", null, PANEL_FLAGS);

    c := *app.the_case;
    p := *c.patient;

    // Patient header.
    name := ifx p.family_name.count || p.given_name.count then tprint("%, %", p.family_name, p.given_name) else "(no patient)";
    ImGui.Text("%", name);
    ImGui.TextColored(UI_DIM, "MRN %   DOB %   %", ifx p.mrn.count then p.mrn else "-",
                      ifx p.birth_date.count then p.birth_date else "-", ifx p.gender.count then p.gender else "-");
    if app.last_import.skipped_resources || app.last_import.warnings.count || app.last_import.errors.count {
        if ImGui.SmallButton("Import report")  app.show_import_report = true;
        ImGui.SameLine();
        ImGui.TextColored(UI_DIM, "% warnings, % skipped", app.last_import.warnings.count, app.last_import.skipped_resources);
    }

    ts := *app.tools;
    delete_stenosis: u32;
    delete_graft:    u32;

    // Findings.
    ImGui.SeparatorText(cstr("Findings (%)", c.stenoses.count));
    if !c.stenoses.count  { ImGui.PushTextWrapPos(0); ImGui.TextColored(UI_DIM, "No stenoses. Use Add stenosis (2) and click a vessel."); ImGui.PopTextWrapPos(); }
    if c.stenoses.count && ImGui.BeginTable("findings", 5, .RowBg | .SizingFixedFit) {
        ImGui.TableSetupColumn("", .WidthFixed, 14);
        ImGui.TableSetupColumn("Segment", .WidthStretch);
        ImGui.TableSetupColumn("Stenosis", .WidthFixed, 64);
        ImGui.TableSetupColumn("Length", .WidthFixed, 52);
        ImGui.TableSetupColumn("", .WidthFixed, 20);
        ImGui.TableHeadersRow();
        for s: c.stenoses {
            ImGui.PushID(cast(s32) s.id);
            ImGui.TableNextRow();
            ImGui.TableSetColumnIndex(0);
            ui_chip("##band", severity_band_color(severity_band(s.severity_pct)));
            ImGui.TableSetColumnIndex(1);
            selected := ts.selection_kind == .STENOSIS && ts.selection_id == s.id;
            if ImGui.Selectable(cstr("Seg % %", cast(int) s.segment, segment_short_name(s.segment)), selected, .SpanAllColumns | .AllowItemOverlap) {
                tools_select(ts, .STENOSIS, s.id);
            }
            if ImGui.IsItemHovered()  ImGui.SetTooltip("%\n% stenosis (%) at % of the segment", segment_name(s.segment),
                                                       pct(s.severity_pct), band_label(severity_band(s.severity_pct)), pct(s.t * 100));
            ImGui.TableSetColumnIndex(2);
            ImGui.Text("%", pct(s.severity_pct));
            ImGui.TableSetColumnIndex(3);
            ImGui.Text("% mm", formatFloat(s.length_mm, trailing_width = 1, zero_removal = .NO));
            ImGui.TableSetColumnIndex(4);
            if ImGui.SmallButton("x")  delete_stenosis = s.id;
            if ImGui.IsItemHovered()  ImGui.SetTooltip("Delete this stenosis");
            ImGui.PopID();
        }
        ImGui.EndTable();
    }

    // Grafts.
    ImGui.SeparatorText(cstr("Grafts (%)", c.grafts.count));
    if !c.grafts.count  ImGui.TextColored(UI_DIM, "No grafts. Use Add graft (3).");
    if c.grafts.count && ImGui.BeginTable("grafts", 4, .RowBg | .SizingFixedFit) {
        ImGui.TableSetupColumn("", .WidthFixed, 14);
        ImGui.TableSetupColumn("Conduit", .WidthStretch);
        ImGui.TableSetupColumn("Position", .WidthFixed, 60);
        ImGui.TableSetupColumn("", .WidthFixed, 20);
        ImGui.TableHeadersRow();
        for g: c.grafts {
            ImGui.PushID(cast(s32) (100000 + g.id));
            ImGui.TableNextRow();
            ImGui.TableSetColumnIndex(0);
            ui_chip("##kind", graft_color(g.kind));
            ImGui.TableSetColumnIndex(1);
            selected := ts.selection_kind == .GRAFT && ts.selection_id == g.id;
            if ImGui.Selectable(cstr("%", graft_label(g)), selected, .SpanAllColumns | .AllowItemOverlap) {
                tools_select(ts, .GRAFT, g.id);
            }
            ImGui.TableSetColumnIndex(2);
            ImGui.Text("%", pct(g.target_t * 100));
            ImGui.TableSetColumnIndex(3);
            if ImGui.SmallButton("x")  delete_graft = g.id;
            if ImGui.IsItemHovered()  ImGui.SetTooltip("Delete this graft");
            ImGui.PopID();
        }
        ImGui.EndTable();
    }

    // Editor for the selection.
    if ts.selection_kind == .STENOSIS {
        s := case_find_stenosis(c, ts.selection_id);
        if s {
            ImGui.SeparatorText(cstr("Selected: % stenosis", segment_short_name(s.segment)));
            changed := false;
            ImGui.SetNextItemWidth(-90);
            changed |= ImGui.SliderFloat("Severity", *s.severity_pct, 0, 100, "%.0f %%");
            ImGui.SetNextItemWidth(-90);
            changed |= ImGui.SliderFloat("Length", *s.length_mm, 1, 30, "%.1f mm");
            pos := s.t * 100;
            ImGui.SetNextItemWidth(-90);
            if ImGui.SliderFloat("Position", *pos, 0, 100, "%.0f %%") { s.t = clamp(pos / 100, 0, 1); changed = true; }
            if changed  case_touch(c);
            ImGui.TextColored(ui_text_color(severity_band_color(severity_band(s.severity_pct))), "%", band_label(severity_band(s.severity_pct)));
            ImGui.SameLine();
            if s.fhir_id.count  ImGui.TextColored(UI_DIM, "  FHIR Observation/%", s.fhir_id);
            else                ImGui.TextColored(UI_DIM, "  created in app");
            if ImGui.Button("Delete stenosis (Del)")  delete_stenosis = s.id;
        }
    } else if ts.selection_kind == .GRAFT {
        g := case_find_graft(c, ts.selection_id);
        if g {
            ImGui.SeparatorText(cstr("Selected: %", graft_label(g)));
            pos := g.target_t * 100;
            ImGui.SetNextItemWidth(-90);
            if ImGui.SliderFloat("Anastomosis", *pos, 0, 100, "%.0f %%") {
                g.target_t = clamp(pos / 100, 0, 1);
                case_touch(c);
            }
            ImGui.TextColored(UI_DIM, "Or drag the handle in the 3D view.");
            if ImGui.Button("Delete graft (Del)")  delete_graft = g.id;
        }
    }

    ImGui.End();

    if delete_stenosis  case_remove_stenosis(c, delete_stenosis);
    if delete_graft     case_remove_graft(c, delete_graft);
    if delete_stenosis || delete_graft  tools_validate(ts, c);
}

ui_right_panel :: () {
    top := UI_TOP_BAR_HEIGHT;
    h := cast(float) app.height - top - UI_STATUS_HEIGHT;
    ImGui.SetNextWindowPos(.{cast(float) app.width - UI_RIGHT_WIDTH, top});
    ImGui.SetNextWindowSize(.{UI_RIGHT_WIDTH, h});
    ImGui.Begin("Perfusion", null, PANEL_FLAGS);

    ImGui.SeparatorText("Legend");
    for state: Perfusion_State.[.NORMAL, .AT_RISK, .REPERFUSED] {
        ui_chip(tprint("##p%", it_index), perfusion_color(state));
        ImGui.SameLine();
        ImGui.Text("%", perfusion_label(state));
        if it_index < 2  ImGui.SameLine(0, 14);
    }
    ImGui.TextColored(UI_DIM, "Stenosis band (diameter reduction)");
    BANDS :: Severity_Band.[.MINIMAL, .MODERATE, .SEVERE, .OCCLUDED];
    BAND_RANGES :: string.["<50", "50-69", "70-99", "100"];
    for band: BANDS {
        ui_chip(tprint("##b%", it_index), severity_band_color(band));
        ImGui.SameLine();
        ImGui.Text("%", BAND_RANGES[it_index]);
        if it_index < 3  ImGui.SameLine(0, 12);
    }
    ui_chip("##ga", GRAFT_ARTERIAL_COLOR);
    ImGui.SameLine();
    ImGui.Text("LIMA / RIMA");
    ImGui.SameLine(0, 14);
    ui_chip("##gv", GRAFT_VENOUS_COLOR);
    ImGui.SameLine();
    ImGui.Text("SVG / RADIAL");

    at_risk, reperfused := 0, 0;
    for 1..SEGMENT_COUNT - 1 {
        if !segment_is_built(cast(Segment) it) continue;
        if app.perf[it] == .AT_RISK    at_risk += 1;
        if app.perf[it] == .REPERFUSED reperfused += 1;
    }
    ImGui.SeparatorText(cstr("Segments (% at risk, % reperfused)", at_risk, reperfused));
    if ImGui.BeginTable("segments", 3, .RowBg | .SizingFixedFit | .BordersInnerH) {
        ImGui.TableSetupColumn("#", .WidthFixed, 20);
        ImGui.TableSetupColumn("Segment", .WidthStretch);
        ImGui.TableSetupColumn("Status", .WidthFixed, 84);
        ImGui.TableHeadersRow();
        for 1..SEGMENT_COUNT - 1 {
            s := cast(Segment) it;
            ImGui.TableNextRow();
            ImGui.TableSetColumnIndex(0);
            ImGui.Text("%", it);
            ImGui.TableSetColumnIndex(1);
            hovered := app.hover.hit && !app.hover.is_aorta && app.hover.segment == s;
            if hovered ImGui.TextColored(.{1, 1, 1, 1}, "%", segment_name(s));
            else       ImGui.Text("%", segment_name(s));
            ImGui.TableSetColumnIndex(2);
            if !segment_is_built(s) {
                ImGui.TextColored(UI_DIM, "not built");
            } else {
                state := app.perf[it];
                ImGui.TextColored(ui_text_color(perfusion_color(state)), "%", perfusion_label(state));
            }
        }
        ImGui.EndTable();
    }
    ImGui.PushTextWrapPos(0);
    ImGui.TextColored(UI_DIM, "Right-dominant SCCT 18-segment model; 15 and 18 exist only in left-dominant anatomy.");
    ImGui.PopTextWrapPos();
    ImGui.Spacing();
    ImGui.TextColored(UI_DIM, "GPU: %", renderer_device_name());
    ImGui.End();
}

ui_status_line :: () {
    ImGui.SetNextWindowPos(.{0, cast(float) app.height - UI_STATUS_HEIGHT});
    ImGui.SetNextWindowSize(.{cast(float) app.width, UI_STATUS_HEIGHT});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{8, 5});
    ImGui.Begin("##status", null, PANEL_FLAGS | .NoTitleBar | .NoScrollbar | .NoScrollWithMouse);
    ImGui.PopStyleVar();
    ms := app.frame_ms_avg;
    ImGui.Text("% fps  % ms", formatFloat(1000 / max(ms, 0.001), trailing_width = 0), formatFloat(ms, trailing_width = 2));
    ImGui.SameLine(0, 20);
    ImGui.TextColored(UI_AMBER, "%", tool_name(app.tools.tool));
    ImGui.SameLine();
    feedback := app.tools.feedback;
    if feedback.count  ImGui.TextColored(UI_ERROR, "%", feedback);
    else               ImGui.Text("%", tools_hint(*app.tools));
    if app.status_text.count {
        // Right-aligned, unless the hint already uses that space.
        text := tprint("%", app.status_text);
        w := ImGui.CalcTextSize(text).x;
        ImGui.SameLine(0, 20);
        x := ImGui.GetWindowWidth() - w - 12;
        if x > ImGui.GetCursorPosX()  ImGui.SetCursorPosX(x);
        ImGui.TextColored(UI_DIM, "%", text);
    }
    ImGui.End();
}
