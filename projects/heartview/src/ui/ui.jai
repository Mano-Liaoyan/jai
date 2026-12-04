// ImGui UI: theme, fonts, layout and shared widgets. See docs/design.md §6 and §7.
// Uses the ImGui bindings exported by src/render/render.jai (ImGui :: #import "ImGui").
// Type scale and spacing: src/ui/style.jai.
//
// Layout (logical px x DPI scale, recomputed every frame from the window size):
//
//   +---------------------------------------------------------------+
//   | top bar: product, view name, patient header, help "?"     56  |
//   +----------------+----------------------------------------------+
//   | Case log       | 3D viewport: "Procedure summary", perfusion  |
//   | (about 28 %)   | toggle, tool banner, callouts, legend pill   |
//   +----------------+----------------------------------------------+
//   | footer: disclaimer, status, Open..., Export FHIR          56  |
//   +---------------------------------------------------------------+
//
// The 3D view (camera, picking, projection aspect) uses ui.view, not the window.

UI_LEFT_FRACTION  :: 0.28;
UI_LEFT_MIN       :: 360.0;
UI_LEFT_MAX       :: 560.0;

// Theme colors (§6).
UI_BG_TOP_BAR   :: #run ui_hex(0x2b2b2b);
UI_BG_PANEL     :: #run ui_hex(0x1f1f1f);
UI_BG_CARD      :: #run ui_hex(0x262626);
UI_BG_CARD_HOVER :: #run ui_hex(0x2d2d2d);
UI_BG_CARD_SELECTED :: #run ui_hex(0x2c3134);
UI_BG_FRAME     :: #run ui_hex(0x2a2a2a);
UI_BG_POPUP     :: #run ui_hex(0x262626);
UI_BG_CALLOUT   :: #run ui_hex(0x232323, 0.94);
UI_BORDER       :: #run ui_hex(0x3a3a3a);
UI_TEXT         :: #run ui_hex(0xe6e6e6);
UI_TEXT_DIM     :: #run ui_hex(0xbcbcbc);   // data on a sub-line (callout targets)
UI_MUTED        :: #run ui_hex(0x9a9a9a);   // secondary text: labels, sub-lines, notices
UI_FAINT        :: #run ui_hex(0x6b6b6b);
UI_PRIMARY      :: #run ui_hex(0x2f7fd6);
UI_PRIMARY_HOVER :: #run ui_hex(0x3f8fe6);
UI_PRIMARY_ACTIVE :: #run ui_hex(0x2a6fbd);
UI_SECONDARY    :: #run ui_hex(0x333333);
UI_SECONDARY_HOVER :: #run ui_hex(0x3d3d3d);
UI_SECONDARY_ACTIVE :: #run ui_hex(0x474747);
UI_CYAN         :: #run ui_hex(0x19c3d3);
UI_AMBER        :: #run ui_hex(0xf2a516);
UI_RED          :: #run ui_hex(0xe5352b);
UI_ERROR_TEXT   :: #run ui_hex(0xf07068);

ui_disclaimer :: () -> string {
    return tprint("Research prototype % not for diagnostic use", EN_DASH());
}

// The few typographic characters the UI draws. The ImGui default font (the fallback
// when no TrueType font loads) has Latin-1 only, so with it they become ASCII.
EN_DASH  :: () -> string { return ifx ui.latin1_font then "-" else "\u2013"; }
ELLIPSIS :: () -> string { return ifx ui.latin1_font then "..." else "\u2026"; }
ARROW    :: () -> string { return ifx ui.latin1_font then "->" else "\u2192"; }
PRODUCT_NAME :: "heartview";
VIEW_NAME    :: "Procedure planning";

View_Rect :: struct { x, y, w, h: float; }

Ui_State :: struct {
    scale: float = 1;          // UI scale the fonts and style were built for
    scale_override: float;     // --ui-scale (> 0: used instead of the window's DPI scale)
    window_dpi: u32 = 96;      // the window's DPI (WM_DPICHANGED keeps it current)
    fonts: [#run enum_highest_value(Type_Style) + 1] *ImGui.ImFont;
    digit_w: [#run enum_highest_value(Type_Style) + 1] float;   // the widest digit, for tabular numbers
    font_source: string;       // what was loaded, for the help popover
    latin1_font: bool;         // the ImGui default font is in use (no glyphs above U+00FF)
    font_override: string;     // --font / HEARTVIEW_FONT (heap)
    fonts_built: bool;

    top_h, footer_h, left_w: float;
    view: View_Rect;           // the 3D viewport, window pixels

    show_perfusion: bool;      // §6 overlay, off by default
    tool_banner_shown: bool;          // this frame
    tool_banner_pos:  Vector2;        // top-left, window pixels
    tool_banner_size: Vector2;        // as last drawn
    tool_banner_width: float;         // its content width
    hover_card: Finding_Ref;   // the finding card or callout under the mouse this frame
    open_import_report: bool;  // one-shot request for OpenPopup
    collateral_popup_flow: Collateral_Flow;
    collateral_popup_grade: s8 = -1;
}

ui: Ui_State;

PANEL_FLAGS :: ImGui.WindowFlags.NoMove | .NoResize | .NoCollapse | .NoSavedSettings | .NoBringToFrontOnFocus | .NoTitleBar | .NoScrollbar | .NoScrollWithMouse;
OVERLAY_FLAGS :: ImGui.WindowFlags.NoDecoration | .NoMove | .NoSavedSettings | .NoFocusOnAppearing | .NoBringToFrontOnFocus | .NoNav | .NoBackground;

// The UI scale: --ui-scale, else the window's DPI / 96.
ui_target_scale :: () -> float {
    if ui.scale_override > 0 return ui.scale_override;
    return ifx ui.window_dpi > 0 then cast(float) ui.window_dpi / 96 else 1.0;
}

// Fonts and style for the current UI scale. Call before imgui_new_frame (outside
// begin_frame / end_frame); cheap when nothing changed.
ui_update_fonts_and_style :: () {
    scale := ui_target_scale();
    if ui.fonts_built && abs(scale - ui.scale) < 0.01 return;
    ui.scale = scale;
    ui_load_fonts(scale);
    ui_setup_style(scale);
    ui.fonts_built = true;
}

// Per frame, before input: panel sizes and the 3D viewport rectangle.
ui_update_layout :: (width: float, height: float) {
    s := ui.scale;
    ui.top_h    = floor(UI_TOP_BAR_H * s);
    ui.footer_h = floor(UI_FOOTER_H * s);
    ui.left_w   = floor(clamp(width * UI_LEFT_FRACTION, UI_LEFT_MIN * s, UI_LEFT_MAX * s));
    if ui.left_w > width * 0.5  ui.left_w = floor(width * 0.5);
    ui.view.x = ui.left_w;
    ui.view.y = ui.top_h;
    ui.view.w = max(width - ui.left_w, 1);
    ui.view.h = max(height - ui.top_h - ui.footer_h, 1);
}

ui_build :: () {
    ui.hover_card = .{};
    ui_top_bar();
    ui_case_log_panel();
    ui_footer();
    ui_viewport_overlay();
    ui_hover_tooltip();
    ui_stenosis_popup();
    ui_collateral_popup();
    ui_import_report();
    ui_error_popup();
}

// ---------------------------------------------------------------------------
// Fonts: Segoe UI from the Windows fonts folder, or --font / HEARTVIEW_FONT, or the
// ImGui default. Nothing is shipped with the project.

// Basic Latin, Latin-1, Latin Extended-A and -B (patient names), General Punctuation
// (dashes, bullet, ellipsis), Arrows, minus, <= >=.
ui_glyph_ranges: [13] ImGui.ImWchar = .[0x20, 0xFF, 0x100, 0x24F, 0x2000, 0x206F, 0x2190, 0x21FF, 0x2212, 0x2212, 0x2264, 0x2265, 0];

ui_load_fonts :: (scale: float) {
    io := ImGui.GetIO();
    io.Fonts.Clear(io.Fonts);

    regular, semibold := ui_font_paths();
    loaded := false;
    if regular.count {
        // The type scale is in em; ImGui sizes a font by its line height.
        line_per_em: [2] float;
        line_per_em[Font_Weight.REGULAR]  = font_file_line_height_per_em(regular);
        line_per_em[Font_Weight.SEMIBOLD] = font_file_line_height_per_em(semibold);
        for * line_per_em  if it.* <= 0  it.* = 1;
        for spec, style: TYPE_SCALE {
            // Styles with the same size and weight share one font.
            ui.fonts[style] = null;
            for earlier: 0..style - 1  if TYPE_SCALE[earlier].size == spec.size && TYPE_SCALE[earlier].weight == spec.weight  ui.fonts[style] = ui.fonts[earlier];
            if ui.fonts[style] continue;
            path := ifx spec.weight == .SEMIBOLD then semibold else regular;
            ui.fonts[style] = io.Fonts.AddFontFromFileTTF(io.Fonts, temp_c_string(path), ui_font_pixels(spec, scale, line_per_em[spec.weight]), null, ui_glyph_ranges.data);
        }
        loaded = true;
        for ui.fonts  if !it  loaded = false;
        ui.latin1_font = false;
        free(ui.font_source);
        ui.font_source = ifx regular == semibold then copy_string(path_filename(regular))
                         else sprint("% / %", path_filename(regular), path_filename(semibold));
    }
    if !loaded {
        // The built-in bitmap font, one size per style (it has no weights).
        io.Fonts.Clear(io.Fonts);
        for spec, style: TYPE_SCALE {
            config: ImGui.ImFontConfig;
            ImGui.ImFontConfig.Constructor(*config);
            config.SizePixels = ui_font_pixels(spec, scale, 1);
            ui.fonts[style] = io.Fonts.AddFontDefault(io.Fonts, *config);
        }
        free(ui.font_source);
        ui.font_source = copy_string("ImGui default (ProggyClean)");
        ui.latin1_font = true;
    }
    io.FontDefault = ui.fonts[Type_Style.BODY];
    if !imgui_rebuild_fonts() {
        // The atlas could not be uploaded: start over with the built-in font only.
        io.Fonts.Clear(io.Fonts);
        default := io.Fonts.AddFontDefault(io.Fonts);
        for * ui.fonts  it.* = default;
        io.FontDefault = default;
        free(ui.font_source);
        ui.font_source = copy_string("ImGui default (ProggyClean)");
        ui.latin1_font = true;
        imgui_rebuild_fonts();
    }
    for ui.fonts {
        widest := 0.0;
        for digit: 0..9  widest = max(widest, text_size(cast(Type_Style) it_index, tprint("%", digit)).x);
        ui.digit_w[it_index] = widest;
    }
    print("heartview: UI font %, scale %\n", ui.font_source,formatFloat(scale, trailing_width = 2, zero_removal = .NO));
}

// The ImGui size (line height) of a style at a scale, whole pixels: the glyphs are
// rasterized at it.
ui_font_pixels :: (spec: Type_Spec, scale: float, line_per_em: float) -> float {
    return max(floor(spec.size * line_per_em * scale + 0.5), 6);
}

// Regular and semibold font files; "" when none exists. An override is used for both.
ui_font_paths :: () -> regular: string, semibold: string {
    override := ui.font_override;
    if !override.count {
        env := get_environment_variable("HEARTVIEW_FONT");
        if env.count  override = env;
    }
    if override.count {
        problem := ifx file_exists(override) then font_file_problem(override) else "it was not found";
        if !problem return override, override;
        print("heartview: font % is not usable (%), using Segoe UI\n", override, problem);
    }
    windir := get_environment_variable("WINDIR");
    if !windir.count  windir = "C:\\Windows";
    regular  := tprint("%\\Fonts\\segoeui.ttf", windir);
    semibold := tprint("%\\Fonts\\seguisb.ttf", windir);
    if !file_exists(regular) || font_file_problem(regular) return "", "";
    if !file_exists(semibold) || font_file_problem(semibold)  semibold = regular;
    return regular, semibold;
}

// The value of an environment variable (temp), "" if unset.
get_environment_variable :: (name: string) -> string {
    buffer: [1024] u16;
    n := GetEnvironmentVariableW(utf8_to_wide(name,, temp), buffer.data, buffer.count);
    if n == 0 || n >= buffer.count return "";
    value := wide_to_utf8(buffer.data, cast(s32) n,, temp);
    return value;
}

ui_kernel32 :: #library,system "kernel32";
GetEnvironmentVariableW :: (name: *u16, buffer: *u16, size: u32) -> u32 #foreign ui_kernel32;

ui_push_font :: (style: Type_Style) {
    ImGui.PushFont(ui.fonts[style]);
}

// ---------------------------------------------------------------------------
// Style (§6): dark greys, rounding 4-8, no window borders, subtle #3a3a3a separators,
// 4 px grid spacing (style.jai), muted #9a9a9a and primary #e6e6e6 text.

ui_setup_style :: (s: float) {
    style := ImGui.GetStyle();
    // Fields, sliders and segmented controls are UI_ROW_H tall: the frame padding
    // centers the body line in that height.
    frame_pad_y := max(floor((UI_ROW_H * s - font_height(.BODY)) * 0.5), 2 * s);
    style.WindowPadding     = .{16 * s, 16 * s};
    style.WindowRounding    = 0;
    style.WindowBorderSize  = 0;
    style.WindowMinSize     = .{32 * s, 32 * s};
    style.ChildRounding     = UI_ROUNDING * s;
    style.ChildBorderSize   = 0;
    style.PopupRounding     = UI_ROUNDING * s;
    style.PopupBorderSize   = 1;
    style.FramePadding      = .{UI_CONTROL_PAD_X * s, frame_pad_y};
    style.FrameRounding     = 4 * s;
    style.FrameBorderSize   = 0;
    style.ItemSpacing       = .{UI_ITEM_GAP * s, UI_ITEM_GAP * s};
    style.ItemInnerSpacing  = .{UI_ITEM_GAP * s, UI_ITEM_GAP * s};
    style.CellPadding       = .{8 * s, 4 * s};
    style.IndentSpacing     = 16 * s;
    style.ScrollbarSize     = 8 * s;
    style.ScrollbarRounding = 4 * s;
    style.GrabMinSize       = 12 * s;
    style.GrabRounding      = 4 * s;
    style.TabRounding       = 4 * s;
    style.SeparatorTextBorderSize = 1;
    style.SeparatorTextPadding    = .{0, 4 * s};
    style.DisplaySafeAreaPadding  = .{4 * s, 4 * s};
    style.ButtonTextAlign   = .{0.5, 0.5};

    c := *style.Colors;
    c.*[ImGui.Col.Text]                 = UI_TEXT;
    c.*[ImGui.Col.TextDisabled]         = UI_FAINT;
    c.*[ImGui.Col.WindowBg]             = UI_BG_PANEL;
    c.*[ImGui.Col.ChildBg]              = .{0, 0, 0, 0};
    c.*[ImGui.Col.PopupBg]              = UI_BG_POPUP;
    c.*[ImGui.Col.Border]               = UI_BORDER;
    c.*[ImGui.Col.BorderShadow]         = .{0, 0, 0, 0};
    c.*[ImGui.Col.FrameBg]              = UI_BG_FRAME;
    c.*[ImGui.Col.FrameBgHovered]       = ui_hex(0x323232);
    c.*[ImGui.Col.FrameBgActive]        = ui_hex(0x383838);
    c.*[ImGui.Col.TitleBg]              = UI_BG_TOP_BAR;
    c.*[ImGui.Col.TitleBgActive]        = UI_BG_TOP_BAR;
    c.*[ImGui.Col.TitleBgCollapsed]     = UI_BG_TOP_BAR;
    c.*[ImGui.Col.MenuBarBg]            = UI_BG_TOP_BAR;
    c.*[ImGui.Col.ScrollbarBg]          = .{0, 0, 0, 0};
    c.*[ImGui.Col.ScrollbarGrab]        = ui_hex(0x3a3a3a);
    c.*[ImGui.Col.ScrollbarGrabHovered] = ui_hex(0x4a4a4a);
    c.*[ImGui.Col.ScrollbarGrabActive]  = ui_hex(0x555555);
    c.*[ImGui.Col.CheckMark]            = UI_PRIMARY_HOVER;
    c.*[ImGui.Col.SliderGrab]           = UI_PRIMARY;
    c.*[ImGui.Col.SliderGrabActive]     = UI_PRIMARY_HOVER;
    c.*[ImGui.Col.Button]               = UI_SECONDARY;
    c.*[ImGui.Col.ButtonHovered]        = UI_SECONDARY_HOVER;
    c.*[ImGui.Col.ButtonActive]         = UI_SECONDARY_ACTIVE;
    c.*[ImGui.Col.Header]               = ui_hex(0x333333);
    c.*[ImGui.Col.HeaderHovered]        = ui_hex(0x3a3a3a);
    c.*[ImGui.Col.HeaderActive]         = ui_hex(0x424242);
    c.*[ImGui.Col.Separator]            = UI_BORDER;
    c.*[ImGui.Col.SeparatorHovered]     = UI_BORDER;
    c.*[ImGui.Col.SeparatorActive]      = UI_BORDER;
    c.*[ImGui.Col.ResizeGrip]           = .{0, 0, 0, 0};
    c.*[ImGui.Col.ResizeGripHovered]    = .{0, 0, 0, 0};
    c.*[ImGui.Col.ResizeGripActive]     = .{0, 0, 0, 0};
    c.*[ImGui.Col.TableHeaderBg]        = UI_BG_CARD;
    c.*[ImGui.Col.TableBorderStrong]    = UI_BORDER;
    c.*[ImGui.Col.TableBorderLight]     = ui_hex(0x303030);
    c.*[ImGui.Col.TableRowBg]           = .{0, 0, 0, 0};
    c.*[ImGui.Col.TableRowBgAlt]        = .{1, 1, 1, 0.025};
    c.*[ImGui.Col.TextSelectedBg]       = ui_hex(0x2f7fd6, 0.35);
    c.*[ImGui.Col.NavHighlight]         = UI_PRIMARY;
    c.*[ImGui.Col.ModalWindowDimBg]     = .{0, 0, 0, 0.55};
}

// ---------------------------------------------------------------------------
// Helpers

ui_hex :: (hex: u32, alpha := 1.0) -> Vector4 {
    return .{cast(float) ((hex >> 16) & 0xff) / 255, cast(float) ((hex >> 8) & 0xff) / 255, cast(float) (hex & 0xff) / 255, alpha};
}

col32 :: (c: Vector4, alpha_mul := 1.0) -> u32 {
    r := cast(u32) (clamp(c.x, 0, 1) * 255 + 0.5);
    g := cast(u32) (clamp(c.y, 0, 1) * 255 + 0.5);
    b := cast(u32) (clamp(c.z, 0, 1) * 255 + 0.5);
    a := cast(u32) (clamp(c.w * alpha_mul, 0, 1) * 255 + 0.5);
    return (a << 24) | (b << 16) | (g << 8) | r;
}

// tprint into a C string for the ImGui label parameters.
cstr :: (format: string, args: .. Any) -> *u8 {
    s := tprint(format, ..args);
    return temp_c_string(s);
}

// "80 %" (Jai's print has no %% escape, so the sign goes in as an argument).
pct :: (value: float) -> string {
    return tprint("%1 %2", formatFloat(value, trailing_width = 0), "%");
}

// "8 mm", "4.5 mm": one decimal, dropped when it is zero.
mm :: (value: float) -> string {
    tenths := cast(int) floor(value * 10 + 0.5);
    if tenths % 10 == 0 return tprint("% mm", tenths / 10);
    return tprint("% mm", formatFloat(cast(float) tenths / 10, trailing_width = 1, zero_removal = .NO));
}

band_label :: (b: Severity_Band) -> string {
    if b == {
        case .MILD;     return "Mild";
        case .MODERATE; return "Moderate";
    }
    return "Severe";
}

stenosis_label :: (s: Stenosis) -> string {
    if is_occluded(s.severity_pct) return "Occlusion";
    return band_label(severity_band(s.severity_pct));
}

rentrop_label :: (grade: s8) -> string {
    if grade < 0 || grade > 3 return "Not graded";
    return tprint("Rentrop %", grade);
}

RENTROP_DESCRIPTIONS :: string.[
    "No filling of any collateral vessels",
    "Filling of side branches only",
    "Partial filling of the epicardial vessel",
    "Complete filling of the epicardial vessel",
];

graft_title :: (g: Graft) -> string {
    return tprint("% % %", graft_display_name(g), ARROW(), segment_name(g.target_segment));
}

collateral_title :: (k: Collateral) -> string {
    return tprint("% % %", segment_name(k.from_segment), ARROW(), segment_name(k.to_segment));
}

text_size :: (style: Type_Style, text: string) -> Vector2 {
    font := ui.fonts[style];
    if !font return .{};
    if !text.count return .{0, font.FontSize};   // "" may have no data: ImGui would strlen(null)
    return font.CalcTextSizeA(font, font.FontSize, FLOAT32_MAX, 0, text.data, text.data + text.count);
}

draw_text :: (dl: *ImGui.ImDrawList, style: Type_Style, pos: Vector2, color: Vector4, text: string) {
    font := ui.fonts[style];
    if !font || !text.count return;
    dl.AddText(dl, font, font.FontSize, pos, col32(color), text);
}

// The line height of a style, window pixels.
font_height :: (style: Type_Style) -> float {
    font := ui.fonts[style];
    return ifx font then font.FontSize else 13;
}

// `text` cut to fit `max_width` with an ellipsis (temp); as is when it fits.
fit_text :: (style: Type_Style, text: string, max_width: float) -> string {
    if text_size(style, text).x <= max_width return text;
    ellipsis := ELLIPSIS();
    room := max_width - text_size(style, ellipsis).x;
    n := text.count;
    while n > 0 {
        n -= 1;
        while n > 0 && (text[n] & 0xC0) == 0x80  n -= 1;   // a UTF-8 boundary
        head := trim_right(slice(text, 0, n));
        if text_size(style, head).x <= room return tprint("%1%2", head, ellipsis);
    }
    return ifx room >= 0 then ellipsis else "";
}

// Text of different styles on one line shares a baseline. The baseline that centers
// `style`'s line on `mid`, and drawing on a baseline (returns the x after the text).
baseline_centered :: (style: Type_Style, mid: float) -> float {
    font := ui.fonts[style];
    if !font return floor(mid);
    return floor(mid - font.FontSize * 0.5 + font.Ascent);
}

draw_text_on_baseline :: (dl: *ImGui.ImDrawList, style: Type_Style, x: float, baseline: float, color: Vector4, text: string) -> float {
    font := ui.fonts[style];
    if !font return x;
    draw_text(dl, style, .{floor(x), floor(baseline - font.Ascent)}, color, text);
    return x + text_size(style, text).x;
}

// The top of `style`'s line when its baseline is at `baseline`.
line_top_for_baseline :: (style: Type_Style, baseline: float) -> float {
    font := ui.fonts[style];
    return ifx font then floor(baseline - font.Ascent) else baseline;
}

// Tabular numbers: every digit takes the width of the widest one, so values in a
// right-aligned column line up digit for digit whatever the font's figures.
numeric_width :: (style: Type_Style, text: string) -> float {
    w := 0.0;
    for 0..text.count - 1 {
        c := text[it];
        if c >= #char "0" && c <= #char "9"  w += ui.digit_w[style];
        else                                 w += text_size(style, slice(text, it, 1)).x;
    }
    return w;
}

// Draws `text` with tabular digits, its right edge at `right`. Past the first
// non-ASCII byte the rest is drawn as one run.
draw_numeric :: (dl: *ImGui.ImDrawList, style: Type_Style, right: float, y: float, color: Vector4, text: string) {
    x := right - numeric_width(style, text);
    for 0..text.count - 1 {
        c := text[it];
        if c >= 0x80 {
            draw_text(dl, style, .{floor(x), y}, color, slice(text, it, text.count - it));
            break;
        }
        ch := slice(text, it, 1);
        w := text_size(style, ch).x;
        if c >= #char "0" && c <= #char "9" {
            draw_text(dl, style, .{floor(x + (ui.digit_w[style] - w) * 0.5), y}, color, ch);
            x += ui.digit_w[style];
        } else {
            draw_text(dl, style, .{floor(x), y}, color, ch);
            x += w;
        }
    }
}

// ---------------------------------------------------------------------------
// Widgets

Button_Kind :: enum u8 { SECONDARY; PRIMARY; }

// A button with the body font, UI_BUTTON_H tall unless `size` says otherwise.
ui_button :: (label: string, kind := Button_Kind.SECONDARY, size := Vector2.{0, 0}, active := false) -> bool {
    normal, hover, pressed: Vector4;
    if kind == {
        case .PRIMARY;   normal, hover, pressed = UI_PRIMARY, UI_PRIMARY_HOVER, UI_PRIMARY_ACTIVE;
        case;            normal, hover, pressed = UI_SECONDARY, UI_SECONDARY_HOVER, UI_SECONDARY_ACTIVE;
    }
    if active  normal, hover = ui_hex(0x24405f), ui_hex(0x2a4a6d);
    ImGui.PushStyleColor(.Button, normal);
    ImGui.PushStyleColor(.ButtonHovered, hover);
    ImGui.PushStyleColor(.ButtonActive, pressed);
    ImGui.PushStyleColor(.Text, ifx kind == .PRIMARY || active then Vector4.{1, 1, 1, 1} else UI_TEXT);
    if active {
        ImGui.PushStyleColor(.Border, UI_PRIMARY);
        ImGui.PushStyleVar(.FrameBorderSize, 1);
    }
    button_size := size;
    if button_size.y <= 0  button_size.y = floor(UI_BUTTON_H * ui.scale);
    clicked := ImGui.Button(temp_c_string(label), button_size);
    if active {
        ImGui.PopStyleVar();
        ImGui.PopStyleColor();
    }
    ImGui.PopStyleColor(4);
    return clicked;
}

// A segmented control: one rounded track, the current option raised. Returns the
// (possibly new) index.
ui_segmented :: (id: string, options: [] string, current: int, width: float, font := Type_Style.BODY) -> int {
    s := ui.scale;
    h := floor(max(UI_ROW_H * s, font_height(font) + 8 * s));
    pos := ImGui.GetCursorScreenPos();
    dl := ImGui.GetWindowDrawList();
    dl.AddRectFilled(dl, pos, pos + Vector2.{width, h}, col32(UI_BG_FRAME), 5 * s);
    result := current;
    // Segment widths follow the labels; the spare width is shared out evenly.
    widths: [8] float;
    total := 0.0;
    for options {
        widths[it_index] = text_size(font, it).x + 16 * s;
        total += widths[it_index];
    }
    spare := max(width - total, 0) / cast(float) options.count;
    squeeze := ifx total > width then width / total else 1.0;
    for 0..options.count - 1  widths[it] = widths[it] * squeeze + spare;
    ImGui.PushID(temp_c_string(id));
    x := pos.x;
    for options {
        seg_w := widths[it_index];
        p0 := Vector2.{x, pos.y};
        x += seg_w;
        ImGui.SetCursorScreenPos(p0);
        ImGui.PushID(cast(s32) it_index);
        if ImGui.InvisibleButton("##seg", .{seg_w, h})  result = it_index;
        hovered := ImGui.IsItemHovered();
        ImGui.PopID();
        inset := 2 * s;
        if it_index == current {
            dl.AddRectFilled(dl, p0 + Vector2.{inset, inset}, p0 + Vector2.{seg_w - inset, h - inset}, col32(ui_hex(0x454545)), 4 * s);
        } else if hovered {
            dl.AddRectFilled(dl, p0 + Vector2.{inset, inset}, p0 + Vector2.{seg_w - inset, h - inset}, col32(ui_hex(0x343434)), 4 * s);
        }
        size := text_size(font, it);
        color := ifx it_index == current then UI_TEXT else UI_MUTED;
        draw_text(dl, font, .{floor(p0.x + (seg_w - size.x) * 0.5), floor(p0.y + (h - size.y) * 0.5)}, color, it);
    }
    ImGui.PopID();
    ImGui.SetCursorScreenPos(pos);
    ImGui.Dummy(.{width, h});
    return result;
}

toggle_track_height :: () -> float { return floor(20 * ui.scale); }
toggle_track_width  :: () -> float { return floor(36 * ui.scale); }

// The width of ui_toggle with this label.
toggle_width :: (label: string) -> float {
    return toggle_track_width() + floor(UI_ITEM_GAP * ui.scale) + text_size(.BODY, label).x;
}

// An iOS-style switch with a label to its right. Returns true when toggled.
ui_toggle :: (id: string, value: *bool, label: string) -> bool {
    s := ui.scale;
    h := toggle_track_height();
    w := toggle_track_width();
    pos := ImGui.GetCursorScreenPos();
    label_size := text_size(.BODY, label);
    total := Vector2.{toggle_width(label), max(h, label_size.y)};
    clicked := ImGui.InvisibleButton(temp_c_string(id), total);
    if clicked  value.* = !value.*;
    hovered := ImGui.IsItemHovered();
    dl := ImGui.GetWindowDrawList();
    y := pos.y + (total.y - h) * 0.5;
    track := ifx value.* then UI_PRIMARY else ifx hovered then ui_hex(0x4a4a4a) else ui_hex(0x3c3c3c);
    dl.AddRectFilled(dl, .{pos.x, y}, .{pos.x + w, y + h}, col32(track), h * 0.5);
    knob_x := ifx value.* then pos.x + w - h * 0.5 else pos.x + h * 0.5;
    dl.AddCircleFilled(dl, .{knob_x, y + h * 0.5}, h * 0.5 - 2.5 * s, col32(.{1, 1, 1, 1}), 20);
    draw_text(dl, .BODY, .{pos.x + w + floor(UI_ITEM_GAP * s), floor(pos.y + (total.y - label_size.y) * 0.5)}, ifx value.* || hovered then UI_TEXT else UI_MUTED, label);
    return clicked;
}

ui_dot :: (dl: *ImGui.ImDrawList, center: Vector2, radius: float, color: Vector4) {
    dl.AddCircleFilled(dl, center, radius, col32(color), 16);
}

// A small person glyph (head + shoulders), drawn, so no icon font is needed.
ui_person_icon :: (dl: *ImGui.ImDrawList, center: Vector2, size: float, color: Vector4) {
    c := col32(color);
    dl.AddCircleFilled(dl, center + Vector2.{0, -size * 0.24}, size * 0.21, c, 16);
    // Shoulders: the top half of a disc.
    body := center + Vector2.{0, size * 0.5};
    dl.PushClipRect(dl, body - Vector2.{size, size}, body + Vector2.{size, 0}, true);
    dl.AddCircleFilled(dl, body, size * 0.42, c, 24);
    dl.PopClipRect(dl);
}

// A warning triangle with an exclamation mark.
ui_warning_icon :: (dl: *ImGui.ImDrawList, center: Vector2, size: float, color: Vector4) {
    h := size * 0.9;
    a := center + Vector2.{0, -h * 0.5};
    b := center + Vector2.{size * 0.55, h * 0.5};
    c := center + Vector2.{-size * 0.55, h * 0.5};
    dl.AddTriangleFilled(dl, a, b, c, col32(color));
    dark := col32(ui_hex(0x1f1f1f));
    w := max(1.5, size * 0.12);
    dl.AddRectFilled(dl, center + Vector2.{-w * 0.5, -h * 0.12}, center + Vector2.{w * 0.5, h * 0.22}, dark);
    dl.AddRectFilled(dl, center + Vector2.{-w * 0.5, h * 0.29}, center + Vector2.{w * 0.5, h * 0.29 + w}, dark);
}

// ---------------------------------------------------------------------------
// Patient header formatting

MONTH_ABBREVIATIONS :: string.["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// FHIR date "YYYY", "YYYY-MM" or "YYYY-MM-DD" -> year, month 1..12 (0 = unknown), day (0 = unknown).
parse_fhir_date :: (text: string) -> year: int, month: int, day: int, ok: bool {
    parts := split(trim(text), "-",, temp);
    if parts.count < 1 || parts.count > 3 return 0, 0, 0, false;
    values: [3] int;
    for parts {
        v, ok, rest := string_to_int(it);
        if !ok || rest.count return 0, 0, 0, false;
        values[it_index] = v;
    }
    year  := values[0];
    month := ifx parts.count >= 2 then values[1] else 0;
    day   := ifx parts.count >= 3 then values[2] else 0;
    if year < 1 || month < 0 || month > 12 || day < 0 || day > 31 return 0, 0, 0, false;
    return year, month, day, true;
}

// "12/Apr/1958 (68Y)": the date as written in the record and the age in whole years
// on `today` (year, month 1..12, day). Unknown month or day: the youngest possible age.
format_birth_date :: (birth_date: string, today_year: int, today_month: int, today_day: int) -> string {
    year, month, day, ok := parse_fhir_date(birth_date);
    if !ok return ifx birth_date.count then birth_date else EN_DASH();
    date: string;
    if day && month       date = tprint("%/%/%", formatInt(day, minimum_digits = 2), MONTH_ABBREVIATIONS[month - 1], year);
    else if month         date = tprint("%/%", MONTH_ABBREVIATIONS[month - 1], year);
    else                  date = tprint("%", year);
    m := ifx month then month else 12;
    d := ifx day then day else 31;
    age := today_year - year;
    if today_month < m || (today_month == m && today_day < d)  age -= 1;
    if age < 0 return date;
    return tprint("% (%Y)", date, age);
}

today :: () -> year: int, month: int, day: int {
    now := to_calendar(current_time_consensus(), .LOCAL);
    return now.year, now.month_starting_at_0 + 1, now.day_of_month_starting_at_0 + 1;
}
