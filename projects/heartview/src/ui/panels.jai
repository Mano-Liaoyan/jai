// The fixed panels (§6): top bar with the patient header, the help popover and the
// window's caption buttons (it is the window's title bar, src/window_frame.jai), the left
// "Case log" panel, and the footer with the disclaimer and the file buttons.

ui_top_bar :: () {
    s := ui.scale;
    w := cast(float) app.width;
    h := ui.top_h;
    ImGui.SetNextWindowPos(.{0, 0});
    ImGui.SetNextWindowSize(.{w, h});
    ImGui.PushStyleColor(.WindowBg, UI_BG_TOP_BAR);
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{0, 0});
    ImGui.Begin("##topbar", null, PANEL_FLAGS);
    ImGui.PopStyleVar();
    ImGui.PopStyleColor();

    dl := ImGui.GetWindowDrawList();
    mid := floor(h * 0.5);
    x := floor(UI_PANEL_PAD_X * s);
    // The patient header sits on the body line's baseline, the product on the title's.
    baseline := baseline_centered(.BODY, mid);
    title_baseline := baseline_centered(.TITLE, mid);
    // Right to left: the caption buttons flush with the window's top-right corner (so a
    // maximized window's corner pixel is Close), then the help button. Neither moves the
    // window; the rest of the bar does.
    button_w  := floor(UI_CAPTION_BUTTON_W * s);
    caption_x := w - 3 * button_w;
    r := floor(16 * s);   // the help button
    center := Vector2.{caption_x - floor(UI_GROUP_GAP * s) - r, mid};
    limit := center.x - r - floor(UI_PANEL_PAD_X * s);
    window_frame_begin_controls(h);
    window_frame_add_control(caption_x, 0, w - caption_x, h);
    window_frame_add_control(center.x - r, center.y - r, 2 * r, 2 * r);
    // At the smallest sizes and largest scales the header gives way to the buttons.
    ImGui.PushClipRect(.{0, 0}, .{max(center.x - r - floor(UI_ITEM_GAP * s), 0), h}, true);

    p := *app.the_case.patient;
    name := "No patient";
    if p.family_name.count && p.given_name.count  name = tprint("%, %", p.family_name, p.given_name);
    else if p.family_name.count                   name = p.family_name;
    else if p.given_name.count                    name = p.given_name;
    year, month, day := today();
    fields := string.["ID", "Date of birth", "Sex at birth"];
    values := string.[
        ifx p.mrn.count then p.mrn else EN_DASH(),
        format_birth_date(p.birth_date, year, month, day),
        ifx p.gender.count then p.gender else EN_DASH(),
    ];
    field_gap, label_gap := floor(32 * s), floor(8 * s);
    field_w :: (i: int) -> float #expand {
        return field_gap + text_size(.SECONDARY, fields[i]).x + label_gap + text_size(.BODY, values[i]).x;
    }

    // What fits, in order of importance: product, patient name, ID, date of birth,
    // sex at birth, then the view name.
    product_w := floor(36 * s) + text_size(.TITLE, PRODUCT_NAME).x;
    view_w    := floor(12 * s) + text_size(.BODY, VIEW_NAME).x;
    divider_w := floor(48 * s);
    patient_w := floor(28 * s) + text_size(.BODY_STRONG, name).x;
    used := x + product_w + divider_w + patient_w;
    field_count := 0;
    while field_count < fields.count && used + field_w(field_count) <= limit {
        used += field_w(field_count);
        field_count += 1;
    }
    show_view_name := field_count == fields.count && used + view_w <= limit;

    // Product mark and name, then the view name.
    ui_logo(dl, .{x + 12 * s, mid}, 24 * s);
    x += floor(36 * s);
    x = draw_text_on_baseline(dl, .TITLE, x, title_baseline, UI_TEXT, PRODUCT_NAME);
    if show_view_name {
        x += floor(12 * s);
        x = draw_text_on_baseline(dl, .BODY, x, title_baseline, UI_MUTED, VIEW_NAME);
    }
    x += floor(24 * s);
    dl.AddLine(dl, .{x, mid - 12 * s}, .{x, mid + 12 * s}, col32(ui_hex(0x454545)), 1);
    x += floor(24 * s);

    // Patient header: icon, "Family, Given", then muted labels with their values.
    ui_person_icon(dl, .{x + 9 * s, mid}, 18 * s, UI_MUTED);
    x += floor(28 * s);
    x = draw_text_on_baseline(dl, .BODY_STRONG, x, baseline, UI_TEXT, fit_text(.BODY_STRONG, name, limit - x));
    for 0..field_count - 1 {
        x += field_gap;
        x = draw_text_on_baseline(dl, .SECONDARY, x, baseline, UI_MUTED, fields[it]);
        x += label_gap;
        x = draw_text_on_baseline(dl, .BODY, x, baseline, UI_TEXT, values[it]);
    }
    ImGui.PopClipRect();

    // Help "?".
    ImGui.SetCursorScreenPos(center - Vector2.{r, r});
    if ImGui.InvisibleButton("##help", .{r * 2, r * 2})  ImGui.OpenPopup("##helppopover");
    hovered := ImGui.IsItemHovered();
    open := ImGui.IsPopupOpen("##helppopover");
    dl.AddCircleFilled(dl, center, r, col32(ifx hovered || open then ui_hex(0x454545) else ui_hex(0x383838)), 32);
    q := text_size(.BODY_STRONG, "?");
    draw_text(dl, .BODY_STRONG, .{floor(center.x - q.x * 0.5), floor(center.y - q.y * 0.5)}, UI_TEXT, "?");
    if hovered && !open  ui_simple_tooltip("Controls and shortcuts");

    ui_help_popover(center.x + r, h + floor(UI_ITEM_GAP * s));

    ui_caption_buttons(dl, caption_x, button_w, h);
    ImGui.End();
}

#scope_file

// Minimize, maximize / restore and close, drawn the same on every OS: thin line icons,
// a light wash on hover and a red Close.
ui_caption_buttons :: (dl: *ImGui.ImDrawList, x: float, button_w: float, h: float) {
    s := ui.scale;
    t := max(floor(s), 1.0);    // icon stroke, whole pixels
    half := floor(5 * s);       // icons are 10 logical px
    o := ifx cast(int) t % 2 then 0.5 else 0.0;   // odd strokes on pixel centers
    maximized := window_frame.maximized;
    for b: 0..2 {
        pos := Vector2.{x + b * button_w, 0};
        ImGui.SetCursorScreenPos(pos);
        ImGui.PushID(cast(s32) b);
        clicked := ImGui.InvisibleButton("##caption", .{button_w, h});
        ImGui.PopID();
        hovered := ImGui.IsItemHovered();
        held    := ImGui.IsItemActive();
        close   := b == 2;

        if hovered || held {
            bg := ifx close then ui_hex(0xc42b1c, ifx held then 0.85 else 1.0)
                  else ui_hex(0xffffff, ifx held then 0.05 else 0.09);
            dl.AddRectFilled(dl, pos, pos + Vector2.{button_w, h}, col32(bg));
        }
        color := col32(ifx close && (hovered || held) then ui_hex(0xffffff) else UI_TEXT);
        cx := floor(pos.x + button_w * 0.5);
        cy := floor(h * 0.5);
        if b == {
          case 0;   // minimize: a dash
            dl.AddLine(dl, .{cx - half, cy + o}, .{cx + half, cy + o}, color, t);
          case 1;
            if maximized {
                // restore: a square with a second one behind it, up and to the right
                g := floor(2 * s);
                dl.AddRect(dl, .{cx - half, cy - half + g}, .{cx + half - g, cy + half}, color, 0, .None, t);
                dl.AddLine(dl, .{cx - half + g + o, cy - half + g}, .{cx - half + g + o, cy - half + o}, color, t);
                dl.AddLine(dl, .{cx - half + g, cy - half + o}, .{cx + half - o, cy - half + o}, color, t);
                dl.AddLine(dl, .{cx + half - o, cy - half}, .{cx + half - o, cy + half - g - o}, color, t);
                dl.AddLine(dl, .{cx + half, cy + half - g - o}, .{cx + half - g, cy + half - g - o}, color, t);
            } else {
                // maximize: a square
                dl.AddRect(dl, .{cx - half, cy - half}, .{cx + half, cy + half}, color, 0, .None, t);
            }
          case 2;   // close: a cross
            dl.AddLine(dl, .{cx - half, cy - half}, .{cx + half, cy + half}, color, t);
            dl.AddLine(dl, .{cx - half, cy + half}, .{cx + half, cy - half}, color, t);
        }

        if hovered && !held && ImGui.IsItemHovered(.DelayNormal) {
            ui_simple_tooltip(ifx b == 0 then "Minimize" else ifx b == 1 then (ifx maximized then "Restore" else "Maximize") else "Close");
        }
        if clicked {
            if b == 0       window_minimize(app.window);
            else if b == 1  window_toggle_maximized(app.window);
            else            app.quit = true;
        }
    }
}

// The product mark: a cyan ring around a small heart-shaped pair of dots.
ui_logo :: (dl: *ImGui.ImDrawList, center: Vector2, size: float) {
    s := ui.scale;
    dl.AddCircleFilled(dl, center, size * 0.5, col32(ui_hex(0x19c3d3, 0.16)), 32);
    dl.AddCircle(dl, center, size * 0.5, col32(UI_CYAN), 32, 1.5 * s);
    // A stylized ECG pulse through the ring.
    pts := Vector2.[
        .{-0.42, 0.05}, .{-0.16, 0.05}, .{-0.06, -0.26}, .{0.06, 0.30}, .{0.16, 0.05}, .{0.42, 0.05},
    ];
    for 0..pts.count - 2 {
        a := center + pts[it] * size;
        b := center + pts[it + 1] * size;
        dl.AddLine(dl, a, b, col32(UI_CYAN), 1.6 * s);
    }
}

Help_Row :: struct { keys: string; action: string; }

HELP_CAMERA :: Help_Row.[
    .{"Left drag",            "Rotate about the heart center"},
    .{"Right / middle drag",  "Pan"},
    .{"Wheel",                "Zoom toward the cursor"},
    .{"Double-click empty",   "Reset to the anterior view"},
    .{"F",                    "Frame the heart"},
    .{"P",                    "Orthographic / perspective"},
];
HELP_TOOLS :: Help_Row.[
    .{"1",                    "Select"},
    .{"2",                    "Add stenosis: click a vessel"},
    .{"3",                    "Add graft: (aorta, then) target"},
    .{"4",                    "Add collateral: donor, then recipient"},
    .{"Esc",                  "Cancel the pending step or tool"},
];
HELP_SELECTION :: Help_Row.[
    .{"Click",                "Select a finding, graft or callout"},
    .{"Drag graft handle",    "Slide the anastomosis"},
    .{"Delete",               "Delete the selection"},
];
HELP_FILE :: Help_Row.[
    .{"Ctrl+O",               "Open a FHIR R4 JSON Bundle"},
    .{"Ctrl+S",               "Export FHIR"},
];

ui_help_popover :: (right: float, top: float) {
    s := ui.scale;
    ImGui.SetNextWindowPos(.{right, top}, .Always, .{1, 0});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{UI_MODAL_PAD * s, UI_POPOVER_PAD * s});
    ImGui.PushStyleVar(.ItemSpacing, ImGui.ImVec2.{UI_ITEM_GAP * s, UI_ITEM_GAP * s});
    defer ImGui.PopStyleVar(2);
    if !ImGui.BeginPopup("##helppopover", .AlwaysAutoResize | .NoSavedSettings) return;

    ui_push_font(.SECTION);
    ImGui.Text("Controls");
    ImGui.PopFont();
    key_w := floor(176 * s);
    titles := string.["Camera", "Tools", "Selection", "File"];
    sections := ([] Help_Row).[HELP_CAMERA, HELP_TOOLS, HELP_SELECTION, HELP_FILE];
    for section: sections {
        ImGui.Dummy(.{1, UI_LINE_GAP * s});
        ui_push_font(.SECONDARY);
        ImGui.TextColored(UI_MUTED, "%", titles[it_index]);
        ImGui.PopFont();
        for row: section {
            start := ImGui.GetCursorPosX();
            ui_keycaps(row.keys);
            ImGui.SameLine(start + key_w);
            ImGui.Text("%", row.action);
        }
    }
    ImGui.Dummy(.{1, UI_LINE_GAP * s});
    ImGui.Separator();
    stats := renderer_frame_stats();
    ui_push_font(.SECONDARY);
    gpu := ifx stats.gpu_ms >= 0 then tprint(", GPU % ms per frame", formatFloat(stats.gpu_ms, trailing_width = 2, zero_removal = .NO)) else "";
    ImGui.TextColored(UI_FAINT, "%1%2", renderer_device_name(), gpu);
    ImGui.TextColored(UI_FAINT, "Font: %", ui.font_source);
    ImGui.PopFont();
    ImGui.EndPopup();
}

// Keyboard keys ("F", "Esc", "Ctrl+O", "Delete") as rounded key caps; mouse
// gestures ("Left drag") as plain muted text.
ui_keycaps :: (keys: string) {
    s := ui.scale;
    is_key := keys.count <= 3 || keys == "Delete" || begins_with(keys, "Ctrl+");
    if !is_key {
        ImGui.TextColored(UI_MUTED, "%", keys);
        return;
    }
    dl := ImGui.GetWindowDrawList();
    size := text_size(.SECONDARY, keys);
    pos := ImGui.GetCursorScreenPos();
    line_h := ImGui.GetTextLineHeight();
    box := Vector2.{max(size.x + 12 * s, line_h + 2 * s), line_h};
    dl.AddRectFilled(dl, pos, pos + box, col32(ui_hex(0x333333)), 4 * s);
    dl.AddRect(dl, pos, pos + box, col32(ui_hex(0x4a4a4a)), 4 * s);
    draw_text(dl, .SECONDARY, .{floor(pos.x + (box.x - size.x) * 0.5), floor(pos.y + (line_h - size.y) * 0.5)}, UI_TEXT, keys);
    ImGui.Dummy(box);
}

#scope_export

ui_simple_tooltip :: (text: string) {
    s := ui.scale;
    ImGui.PushStyleVar(.WindowPadding, UI_TOOLTIP_PAD * s);
    ImGui.BeginTooltip();
    ui_push_font(.SECONDARY);
    ImGui.Text("%", text);
    ImGui.PopFont();
    ImGui.EndTooltip();
    ImGui.PopStyleVar();
}

// ---------------------------------------------------------------------------
// Left panel: "Case log".

Finding_Ref :: struct { kind: Selection_Kind; id: u32; }

ui_case_log_panel :: () {
    s := ui.scale;
    c  := *app.the_case;
    ts := *app.tools;
    x, y := 0.0, ui.top_h;
    w := ui.left_w;
    h := cast(float) app.height - ui.top_h - ui.footer_h;
    ImGui.SetNextWindowPos(.{x, y});
    ImGui.SetNextWindowSize(.{w, h});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{UI_PANEL_PAD_X * s, UI_PANEL_PAD_Y * s});
    ImGui.Begin("##caselog", null, PANEL_FLAGS);
    ImGui.PopStyleVar();
    dl := ImGui.GetWindowDrawList();
    dl.AddLine(dl, .{w - 1, y}, .{w - 1, y + h}, col32(UI_BORDER), 1);

    findings: [..] Finding_Ref;
    findings.allocator = temp;
    for c.stenoses     array_add(*findings, .{.STENOSIS, it.id});
    for c.grafts       array_add(*findings, .{.GRAFT, it.id});
    for c.collaterals  array_add(*findings, .{.COLLATERAL, it.id});
    // Ids come from one counter, so id order is the order the events were logged.
    quick_sort(findings, (a: Finding_Ref, b: Finding_Ref) -> s64 { return cast(s64) a.id - cast(s64) b.id; });

    // Header: "Case log" and the event count on its baseline.
    avail := ImGui.GetContentRegionAvail().x;
    origin := ImGui.GetCursorScreenPos();
    left, right := origin.x, origin.x + avail;
    header_baseline := origin.y + ui.fonts[Type_Style.SECTION].Ascent;
    draw_text_on_baseline(dl, .SECTION, left, header_baseline, UI_TEXT, "Case log");
    count_text := ifx findings.count == 1 then "1 event" else tprint("% events", findings.count);
    draw_text_on_baseline(dl, .SECONDARY, right - text_size(.SECONDARY, count_text).x, header_baseline, UI_MUTED, count_text);
    row_y := origin.y + floor(font_height(.SECTION) + UI_HEADER_GAP * s);

    // Dominance: a label and the segmented control on one control row.
    row_h := floor(UI_ROW_H * s);
    // A narrow panel: the control shrinks to 128, then the label to "Dominance".
    dominance_label := "Coronary dominance";
    seg_w := floor(min(176 * s, avail - text_size(.BODY, dominance_label).x - UI_GROUP_GAP * s));
    if seg_w < 128 * s {
        dominance_label = "Dominance";
        seg_w = floor(clamp(avail - text_size(.BODY, dominance_label).x - UI_GROUP_GAP * s, 96 * s, 176 * s));
    }
    draw_text(dl, .BODY, .{left, floor(row_y + (row_h - font_height(.BODY)) * 0.5)}, UI_MUTED, fit_text(.BODY, dominance_label, avail - seg_w - UI_ITEM_GAP * s));
    ImGui.SetCursorScreenPos(.{right - seg_w, row_y});
    dominance := ui_segmented("dominance", .["Right", "Left"], cast(int) c.dominance, seg_w);
    if dominance != cast(int) c.dominance  tools_set_dominance(ts, c, cast(Dominance) dominance);
    row_y += row_h + floor(UI_GROUP_GAP * s);

    // Add-event buttons. The active add tool is shown pressed.
    gap := floor(UI_ITEM_GAP * s);
    button_w := floor((avail - 2 * gap) / 3);
    button_h := floor(UI_BUTTON_H * s);
    Add_Button :: struct { label: string; tool: Tool; tip: string; }
    buttons :: Add_Button.[
        .{"Stenosis",   .ADD_STENOSIS,   "Add a stenosis: click a coronary segment (2)"},
        .{"Graft",      .ADD_GRAFT,      "Plan a bypass graft (3)"},
        .{"Collateral", .ADD_COLLATERAL, "Document a collateral: donor, then recipient (4)"},
    ];
    // "+ Collateral" while it fits the button; else the plain names.
    plus := text_size(.BODY, "+ Collateral").x + 2 * UI_CONTROL_PAD_X * s <= button_w;
    for buttons {
        ImGui.SetCursorScreenPos(.{left + it_index * (button_w + gap), row_y});
        label := ifx plus then tprint("+ %", it.label) else it.label;
        if ui_button(label, size = .{button_w, button_h}, active = ts.tool == it.tool) {
            tools_set_tool(ts, ifx ts.tool == it.tool then Tool.SELECT else it.tool);
        }
        if ImGui.IsItemHovered(.DelayNormal)  ui_simple_tooltip(it.tip);
    }
    row_y += button_h + floor(UI_GROUP_GAP * s);

    dl.AddLine(dl, .{left, row_y}, .{right, row_y}, col32(UI_BORDER), 1);
    row_y += floor(UI_GROUP_GAP * s);
    ImGui.SetCursorScreenPos(.{left, row_y});

    // Findings.
    delete_kind: Selection_Kind;
    delete_id: u32;
    ImGui.BeginChild("##cards", .{0, 0}, false, .NoBackground);
    if !findings.count {
        ui_empty_state();
    } else {
        for findings {
            ImGui.PushID(cast(s32) it.id);
            if ui_finding_card(it)  delete_kind, delete_id = it.kind, it.id;
            ImGui.PopID();
        }
    }
    ImGui.EndChild();
    ImGui.End();

    if delete_id  tools_delete(ts, c, delete_kind, delete_id);
}

#scope_file

ui_empty_state :: () {
    s := ui.scale;
    avail := ImGui.GetContentRegionAvail();
    dl := ImGui.GetWindowDrawList();
    pos := ImGui.GetCursorScreenPos();
    center := Vector2.{pos.x + avail.x * 0.5, pos.y + 70 * s};
    dl.AddCircle(dl, center, 22 * s, col32(ui_hex(0x3a3a3a)), 40, 1.5 * s);
    dl.AddLine(dl, center - Vector2.{8 * s, 0}, center + Vector2.{8 * s, 0}, col32(UI_FAINT), 1.5 * s);
    dl.AddLine(dl, center - Vector2.{0, 8 * s}, center + Vector2.{0, 8 * s}, col32(UI_FAINT), 1.5 * s);
    line1 := "Case log empty, add an event to start.";
    line2 := "Use the buttons above, or press 2, 3 or 4.";
    t1 := text_size(.BODY, line1);
    t2 := text_size(.SECONDARY, line2);
    draw_text(dl, .BODY,      .{floor(center.x - t1.x * 0.5), floor(center.y + 40 * s)}, UI_MUTED, line1);
    draw_text(dl, .SECONDARY, .{floor(center.x - t2.x * 0.5), floor(center.y + 40 * s + t1.y + UI_LINE_GAP * s)}, UI_FAINT, line2);
    ImGui.Dummy(.{avail.x, 170 * s});
}

// One finding as a card: band dot, segment display name, value, type line, hover and
// selected states, a delete button; the selected card expands into an editor.
// Returns true when its delete button was clicked.
ui_finding_card :: (ref: Finding_Ref) -> bool {
    s := ui.scale;
    c  := *app.the_case;
    ts := *app.tools;

    dot_color := UI_CYAN;
    title, value, subtitle: string;
    in_dominance := true;
    if ref.kind == {
      case .STENOSIS;
        st := case_find_stenosis(c, ref.id);
        if !st return false;
        dot_color = severity_band_color(severity_band(st.severity_pct));
        title     = segment_name(st.segment);
        value     = pct(st.severity_pct);
        subtitle  = tprint("Stenosis · % · %", stenosis_label(st), mm(st.length_mm));
        in_dominance = segment_exists(st.segment, c.dominance);
      case .GRAFT;
        g := case_find_graft(c, ref.id);
        if !g return false;
        title    = segment_name(g.target_segment);
        value    = graft_display_name(g);
        subtitle = ifx graft_is_aortic(g) then "Graft · aorto-coronary" else "Graft · in situ";
        in_dominance = segment_exists(g.target_segment, c.dominance);
      case .COLLATERAL;
        k := case_find_collateral(c, ref.id);
        if !k return false;
        title    = collateral_title(k);
        value    = ifx k.rentrop_grade >= 0 then tprint("Rentrop %", k.rentrop_grade) else "";
        subtitle = tprint("Collateral · %", collateral_flow_name(k.flow));
        in_dominance = segment_exists(k.from_segment, c.dominance) && segment_exists(k.to_segment, c.dominance);
    }
    if !in_dominance  subtitle = tprint("% · not in % dominance", subtitle, ifx c.dominance == .RIGHT then "right" else "left");

    selected := tools_is_selected(ts, ref.kind, ref.id);
    pos   := ImGui.GetCursorScreenPos();
    width := ImGui.GetContentRegionAvail().x;
    head_h := floor(UI_CARD_H * s);
    editor_h := ifx selected then card_editor_height(ref) else 0.0;
    card_h := head_h + editor_h;

    // Hovered also while the mouse button is held on the card or its delete button (the
    // held item is active, which a plain IsWindowHovered treats as blocking).
    hovered := ImGui.IsMouseHoveringRect(pos, pos + Vector2.{width, card_h}) && ImGui.IsWindowHovered(.AllowWhenBlockedByActiveItem);

    // The delete button sits on the card's click area. It is submitted first: where two
    // items overlap, ImGui gives the hover and the click to the earlier one, so a click on
    // it deletes instead of selecting. It shows while the card is hovered or selected.
    del_size := floor(UI_ROW_H * s);
    del_pos  := Vector2.{pos.x + width - floor(UI_ITEM_GAP * s) - del_size, floor(pos.y + (head_h - del_size) * 0.5)};
    show_delete := hovered || selected;
    delete, del_hovered := false, false;
    if show_delete {
        ImGui.SetCursorScreenPos(del_pos);
        delete = ImGui.InvisibleButton("##delete", .{del_size, del_size});
        del_hovered = ImGui.IsItemHovered();
    }
    ImGui.SetCursorScreenPos(pos);
    clicked := ImGui.InvisibleButton("##card", .{width, head_h});
    hovered_3d := app.hover_finding.kind == ref.kind && app.hover_finding.id == ref.id;
    if hovered  ui.hover_card = ref;

    dl := ImGui.GetWindowDrawList();
    bg := ifx selected then UI_BG_CARD_SELECTED else ifx hovered || hovered_3d then UI_BG_CARD_HOVER else UI_BG_CARD;
    rounding := UI_ROUNDING * s;
    dl.AddRectFilled(dl, pos, pos + Vector2.{width, card_h}, col32(bg), rounding);
    if selected {
        dl.AddRect(dl, pos, pos + Vector2.{width, card_h}, col32(ui_hex(0x19c3d3, 0.35)), rounding);
        dl.AddRectFilled(dl, pos, pos + Vector2.{3 * s, card_h}, col32(UI_CYAN), rounding, .RoundCornersLeft);
    }

    // Left: the band dot, then the title over the type line.
    pad := floor(UI_CARD_PAD_X * s);
    dot_r := 5 * s;
    dot_x := pos.x + pad + dot_r;
    ui_dot(dl, .{dot_x, pos.y + head_h * 0.5}, dot_r, ifx in_dominance then dot_color else UI_FAINT);
    if ref.kind != .STENOSIS  dl.AddCircle(dl, .{dot_x, pos.y + head_h * 0.5}, dot_r, col32(ui_hex(0xffffff, 0.35)), 16, 1);
    text_x := floor(pos.x + pad + 2 * dot_r + 12 * s);
    title_h := font_height(.BODY);
    sub_h   := font_height(.SECONDARY);
    gap := floor(UI_LINE_GAP * s);
    top := floor(pos.y + (head_h - title_h - sub_h - gap) * 0.5);

    // Right: the value column, then the slot of the delete button, so values line up
    // whether or not the button shows.
    value_right := del_pos.x - floor(UI_LINE_GAP * s);
    value_w := ifx value.count then numeric_width(.NUMERIC, value) + floor(12 * s) else 0.0;

    draw_text(dl, .BODY, .{text_x, top}, ifx in_dominance then UI_TEXT else UI_MUTED, fit_text(.BODY, title, value_right - value_w - text_x));
    draw_text(dl, .SECONDARY, .{text_x, floor(top + title_h + gap)}, UI_MUTED, fit_text(.SECONDARY, subtitle, value_right - text_x));
    if value.count {
        // On the title's baseline.
        baseline := top + ui.fonts[Type_Style.BODY].Ascent;
        draw_numeric(dl, .NUMERIC, value_right, line_top_for_baseline(.NUMERIC, baseline), ifx in_dominance then UI_TEXT else UI_MUTED, value);
    }
    if show_delete {
        if del_hovered {
            dl.AddRectFilled(dl, del_pos, del_pos + Vector2.{del_size, del_size}, col32(ui_hex(0x3d3d3d)), 4 * s);
            ui_simple_tooltip("Delete (Del)");
        }
        cx := del_pos + Vector2.{del_size * 0.5, del_size * 0.5};
        k := 4.5 * s;
        xc := col32(ifx del_hovered then UI_ERROR_TEXT else UI_MUTED);
        dl.AddLine(dl, cx - Vector2.{k, k}, cx + Vector2.{k, k}, xc, 1.5 * s);
        dl.AddLine(dl, cx + Vector2.{-k, k}, cx + Vector2.{k, -k}, xc, 1.5 * s);
    }
    if clicked && !delete  tools_select(ts, ref.kind, ref.id);

    if selected  card_editor(ref, pos + Vector2.{text_x - pos.x, head_h}, value_right - text_x);

    ImGui.SetCursorScreenPos(pos + Vector2.{0, card_h});
    ImGui.Dummy(.{width, floor(UI_ITEM_GAP * s) - ImGui.GetStyle().ItemSpacing.y});
    return delete;
}

// The editor of the selected card: one control row per field, below the card's head.
card_editor_height :: (ref: Finding_Ref) -> float {
    s := ui.scale;
    rows := 1;
    if ref.kind == .STENOSIS    rows = 3;
    if ref.kind == .COLLATERAL  rows = 2;
    if ref.kind == .GRAFT {
        g := case_find_graft(*app.the_case, ref.id);
        if g && graft_is_mammary(g.kind)  rows = 2;   // Conduit and Anastomosis
    }
    return floor(rows * editor_row_h() + UI_GROUP_GAP * s - UI_ITEM_GAP * s);
}

editor_row_h :: () -> float {
    return floor(UI_ROW_H * ui.scale + UI_ITEM_GAP * ui.scale);
}

// The editor rows of the selected card, laid out from `origin` (screen px).
card_editor :: (ref: Finding_Ref, origin: Vector2, width: float) {
    s := ui.scale;
    c := *app.the_case;
    row_h := editor_row_h();
    control_h := floor(UI_ROW_H * s);
    labels :: string.["Severity", "Length", "Position", "Conduit", "Anastomosis", "Flow", "Rentrop"];
    label_w := 0.0;
    for labels  label_w = max(label_w, text_size(.BODY, it).x);
    label_w = floor(label_w + UI_GROUP_GAP * s);
    row := 0;
    begin_row :: (label: string) #expand {
        y := origin.y + row * row_h;
        dl := ImGui.GetWindowDrawList();
        draw_text(dl, .BODY, .{origin.x, floor(y + (control_h - font_height(.BODY)) * 0.5)}, UI_MUTED, label);
        ImGui.SetCursorScreenPos(.{origin.x + label_w, y});
        ImGui.SetNextItemWidth(width - label_w);
        row += 1;
    }

    if ref.kind == {
      case .STENOSIS;
        st := case_find_stenosis(c, ref.id);
        if !st return;
        changed := false;
        begin_row("Severity");
        if ImGui.SliderFloat("##severity", *st.severity_pct, 0, 100, "%.0f %%") { st.severity_pct = severity_quantize(st.severity_pct); changed = true; }
        begin_row("Length");
        changed |= ImGui.SliderFloat("##length", *st.length_mm, STENOSIS_LENGTH_MIN_MM, STENOSIS_LENGTH_MAX_MM, "%.1f mm");
        begin_row("Position");
        position := st.t * 100;
        if ImGui.SliderFloat("##position", *position, 0, 100, "%.0f %%") { st.t = clamp(position / 100, 0, 1); changed = true; }
        if changed  case_touch(c);

      case .GRAFT;
        g := case_find_graft(c, ref.id);
        if !g return;
        if graft_is_mammary(g.kind) {
            begin_row("Conduit");
            configuration := ui_segmented("configuration", .["In situ", "Free"], cast(int) g.configuration, width - label_w, .SECONDARY);
            if configuration != cast(int) g.configuration {
                // A free graft starts at the default aortic source; drag-free, like a new one.
                g.configuration    = cast(Graft_Configuration) configuration;
                g.has_source_point = false;
                case_touch(c);
            }
            if ImGui.IsItemHovered()  ui_simple_tooltip("In situ: from the mammary origin. Free: anastomosed to the aorta.");
        }
        begin_row("Anastomosis");
        position := g.target_t * 100;
        if ImGui.SliderFloat("##anastomosis", *position, 0, 100, "%.0f %%") {
            g.target_t = clamp(position / 100, 0, 1);
            case_touch(c);
        }

      case .COLLATERAL;
        k := case_find_collateral(c, ref.id);
        if !k return;
        begin_row("Flow");
        flow := ui_segmented("flow", .["Antegrade", "Retrograde"], cast(int) k.flow, width - label_w, .SECONDARY);
        if flow != cast(int) k.flow { k.flow = cast(Collateral_Flow) flow; case_touch(c); }
        begin_row("Rentrop");
        grade := ui_segmented("grade", .[EN_DASH(), "0", "1", "2", "3"], k.rentrop_grade + 1, width - label_w, .SECONDARY);
        if grade != k.rentrop_grade + 1 { k.rentrop_grade = cast(s8) (grade - 1); case_touch(c); }
        if ImGui.IsItemHovered()  ui_simple_tooltip(tprint("Rentrop grade of collateral filling (% = not graded)", EN_DASH()));
    }
}

#scope_export

// ---------------------------------------------------------------------------
// Footer: disclaimer (always visible), status, Open..., Export FHIR.

ui_footer :: () {
    s := ui.scale;
    w := cast(float) app.width;
    h := ui.footer_h;
    y := cast(float) app.height - h;
    ImGui.SetNextWindowPos(.{0, y});
    ImGui.SetNextWindowSize(.{w, h});
    ImGui.PushStyleVar(.WindowPadding, ImGui.ImVec2.{0, 0});
    ImGui.Begin("##footer", null, PANEL_FLAGS);
    ImGui.PopStyleVar();
    dl := ImGui.GetWindowDrawList();
    dl.AddLine(dl, .{0, y}, .{w, y}, col32(UI_BORDER), 1);
    mid := y + floor(h * 0.5);
    baseline := baseline_centered(.SECONDARY, mid);

    x := floor(UI_PANEL_PAD_X * s);
    ui_warning_icon(dl, .{x + 8 * s, mid}, 16 * s, UI_AMBER);
    x += floor(28 * s);
    x = draw_text_on_baseline(dl, .SECONDARY, x, baseline, ui_hex(0xc8c8c8), ui_disclaimer());

    // Buttons on the right.
    button_h := floor(UI_BUTTON_H * s);
    button_pad := 2 * floor(20 * s);
    export_w := floor(text_size(.BODY, "Export FHIR").x + button_pad);
    open_label := tprint("Open%", ELLIPSIS());
    open_w   := floor(text_size(.BODY, open_label).x + button_pad);
    bx := w - floor(UI_PANEL_PAD_X * s) - export_w;
    by := y + floor((h - button_h) * 0.5);
    ImGui.SetCursorScreenPos(.{bx - open_w - floor(UI_ITEM_GAP * s), by});
    if ui_button(open_label, size = .{open_w, button_h})  app_open_dialog();
    if ImGui.IsItemHovered(.DelayNormal)  ui_simple_tooltip("Open a FHIR R4 JSON Bundle (Ctrl+O)");
    ImGui.SetCursorScreenPos(.{bx, by});
    if ui_button("Export FHIR", .PRIMARY, .{export_w, button_h})  app_export_dialog();
    if ImGui.IsItemHovered(.DelayNormal)  ui_simple_tooltip("Export the case as a FHIR R4 JSON Bundle (Ctrl+S)");

    // Status in between: last file action, and the import report when there is one.
    status_right := bx - open_w - floor(UI_ITEM_GAP * s + UI_PANEL_PAD_X * s);
    sx := x + floor(2 * UI_PANEL_PAD_X * s);
    if app.status_text.count && sx < status_right {
        divider_x := sx - floor(UI_PANEL_PAD_X * s);
        dl.AddLine(dl, .{divider_x, mid - 10 * s}, .{divider_x, mid + 10 * s}, col32(ui_hex(0x3a3a3a)), 1);
        dl.PushClipRect(dl, .{sx, y}, .{status_right, y + h}, true);
        sx = draw_text_on_baseline(dl, .SECONDARY, sx, baseline, UI_MUTED, fit_text(.SECONDARY, app.status_text, status_right - sx));
        dl.PopClipRect(dl);
        r := *app.last_import;
        if r.errors.count || r.warnings.count || r.skipped_resources {
            link := "Import report";
            size := text_size(.SECONDARY, link);
            lx := sx + floor(12 * s);
            if lx + size.x < status_right {
                row_h := floor(UI_ROW_H * s);
                ImGui.SetCursorScreenPos(.{lx, floor(mid - row_h * 0.5)});
                if ImGui.InvisibleButton("##importreport", .{size.x, row_h})  ui.open_import_report = true;
                link_color := ifx ImGui.IsItemHovered() then UI_PRIMARY_HOVER else ui_hex(0x5a9de8);
                draw_text_on_baseline(dl, .SECONDARY, lx, baseline, link_color, link);
                underline := baseline + floor(2 * s);
                dl.AddLine(dl, .{lx, underline}, .{lx + size.x, underline}, col32(link_color, 0.6), 1);
            }
        }
    }
    ImGui.End();
}
