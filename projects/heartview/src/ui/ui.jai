// ImGui panels: shared style, layout and helpers. See docs/design.md §7 "Panels".
// Uses the ImGui bindings exported by src/render/render.jai (ImGui :: #import "ImGui").
//
// Layout (pixels, recomputed every frame from the window size):
//   top bar (disclaimer banner + file + tools), left "Case" panel, right
//   "Perfusion" panel, bottom status line. The 3D view is everything else.

UI_TOP_BAR_HEIGHT :: 74.0;
UI_STATUS_HEIGHT  :: 26.0;
UI_LEFT_WIDTH     :: 360.0;
UI_RIGHT_WIDTH    :: 330.0;

UI_AMBER      :: Vector4.{0.98, 0.72, 0.16, 1};
UI_AMBER_TEXT :: Vector4.{0.10, 0.07, 0.00, 1};
UI_ERROR      :: Vector4.{1.00, 0.45, 0.40, 1};
UI_DIM        :: Vector4.{0.62, 0.66, 0.72, 1};

DISCLAIMER :: "Research prototype - not for diagnostic use";

PANEL_FLAGS :: ImGui.WindowFlags.NoMove | .NoResize | .NoCollapse | .NoSavedSettings | .NoBringToFrontOnFocus;

ui_setup_style :: () {
    style := ImGui.GetStyle();
    style.WindowRounding    = 0;
    style.ChildRounding     = 3;
    style.FrameRounding     = 3;
    style.GrabRounding      = 3;
    style.PopupRounding     = 4;
    style.WindowBorderSize  = 0;
    style.FramePadding      = .{7, 4};
    style.ItemSpacing       = .{8, 6};
    style.CellPadding       = .{6, 3};
    style.WindowPadding     = .{10, 8};

    // Blue-grey panels that sit well on the §6 background, slightly translucent.
    c := *style.Colors;
    c.*[ImGui.Col.WindowBg]         = .{0.09, 0.11, 0.14, 0.92};
    c.*[ImGui.Col.PopupBg]          = .{0.10, 0.12, 0.16, 0.98};
    c.*[ImGui.Col.TitleBg]          = .{0.12, 0.15, 0.20, 1};
    c.*[ImGui.Col.TitleBgActive]    = .{0.14, 0.18, 0.25, 1};
    c.*[ImGui.Col.FrameBg]          = .{0.16, 0.19, 0.25, 1};
    c.*[ImGui.Col.FrameBgHovered]   = .{0.21, 0.25, 0.33, 1};
    c.*[ImGui.Col.FrameBgActive]    = .{0.24, 0.29, 0.38, 1};
    c.*[ImGui.Col.Button]           = .{0.20, 0.25, 0.34, 1};
    c.*[ImGui.Col.ButtonHovered]    = .{0.27, 0.34, 0.46, 1};
    c.*[ImGui.Col.ButtonActive]     = .{0.32, 0.41, 0.56, 1};
    c.*[ImGui.Col.Header]           = .{0.24, 0.31, 0.44, 1};
    c.*[ImGui.Col.HeaderHovered]    = .{0.28, 0.36, 0.50, 1};
    c.*[ImGui.Col.HeaderActive]     = .{0.32, 0.41, 0.56, 1};
    c.*[ImGui.Col.TableRowBgAlt]    = .{1, 1, 1, 0.03};
    c.*[ImGui.Col.CheckMark]        = UI_AMBER;
    c.*[ImGui.Col.SliderGrab]       = .{0.55, 0.65, 0.85, 1};
    c.*[ImGui.Col.SliderGrabActive] = UI_AMBER;
}

ui_build :: () {
    ui_top_bar();
    ui_left_panel();
    ui_right_panel();
    ui_status_line();
    ui_hover_tooltip();
    ui_stenosis_popup();
    ui_import_report();
    ui_error_popup();
}

// tprint into a C string for the ImGui label parameters.
cstr :: (format: string, args: .. Any) -> *u8 {
    s := tprint(format, ..args);
    return temp_c_string(s);
}

// A small square color chip (no picker, no tooltip).
ui_chip :: (id: string, color: Vector4, size := 12.0) {
    ImGui.ColorButton(temp_c_string(id), .{color.x, color.y, color.z, 1}, .NoTooltip | .NoPicker | .NoDragDrop, .{size, size});
}

perfusion_label :: (p: Perfusion_State) -> string {
    if p == {
        case .AT_RISK;    return "AT RISK";
        case .REPERFUSED; return "REPERFUSED";
    }
    return "NORMAL";
}

band_label :: (b: Severity_Band) -> string {
    if b == {
        case .MINIMAL;  return "Minimal";
        case .MODERATE; return "Moderate";
        case .SEVERE;   return "Severe";
    }
    return "Occluded";
}

// Text-friendly version of a 3D color (the vertex colors are fairly dark).
ui_text_color :: (c: Vector4) -> Vector4 {
    return .{min(c.x * 1.25 + 0.08, 1), min(c.y * 1.25 + 0.08, 1), min(c.z * 1.25 + 0.08, 1), 1};
}

// "80%" (Jai's print has no %% escape, so the sign goes in as an argument).
pct :: (value: float) -> string {
    return tprint("%1%2", formatFloat(value, trailing_width = 0), "%");
}

graft_label :: (g: Graft) -> string {
    return tprint("% to %", graft_kind_name(g.kind), segment_name(g.target_segment));
}
