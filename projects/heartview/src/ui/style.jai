// The type scale and the spacing of the UI (docs/design.md §6). Every text the UI draws
// names one of these styles, and every structural size comes from the table below; no
// call site picks a font size of its own. All values are logical px at 100 % (96 dpi)
// and are multiplied by the DPI scale. Each style is its own ImGui font rasterized at
// its real pixel size (ui_load_fonts), so text stays crisp at every scale.

Type_Style :: enum u8 {
    TITLE;        // the product name, "Procedure summary"
    SECTION;      // "Case log", popover and modal titles
    BODY;         // list rows, buttons, controls, values in the patient header
    BODY_STRONG;  // the emphasized line of a block: patient name, callout and tooltip titles
    SECONDARY;    // labels, sub-lines, segment codes, the legend, footer notice, tooltips (muted)
    NUMERIC;      // percentages and other values in columns: tabular (draw_numeric), right-aligned
}

Font_Weight :: enum u8 { REGULAR; SEMIBOLD; }

Type_Spec :: struct { size: float; weight: Font_Weight; }

TYPE_SCALE :: Type_Spec.[
    .{22, .SEMIBOLD},   // TITLE
    .{17, .SEMIBOLD},   // SECTION
    .{16, .REGULAR},    // BODY
    .{16, .SEMIBOLD},   // BODY_STRONG
    .{14, .REGULAR},    // SECONDARY
    .{16, .SEMIBOLD},   // NUMERIC
];

// Spacing: a 4 px grid. Layout gaps and paddings use these; icon geometry inside a
// control may use finer values.
UI_TOP_BAR_H     :: 56.0;   // top bar and footer
UI_FOOTER_H      :: 56.0;
UI_PANEL_PAD_X   :: 24.0;   // left / right padding of the panels and the bars
UI_PANEL_PAD_Y   :: 20.0;   // top padding of the Case log
UI_HEADER_GAP    :: 16.0;   // a section header to its content
UI_GROUP_GAP     :: 16.0;   // between groups of controls
UI_ITEM_GAP      :: 8.0;    // between items of a group (buttons, cards)
UI_LINE_GAP      :: 4.0;    // between the lines of one block (title and sub-line)
UI_ROW_H         :: 32.0;   // the minimum height of anything clickable; controls and sliders
UI_BUTTON_H      :: 36.0;   // buttons (primary and secondary)
UI_CARD_H        :: 64.0;   // a finding card's head (title and sub-line)
UI_CARD_PAD_X    :: 16.0;
UI_CONTROL_PAD_X :: 12.0;   // text inset in buttons and fields
UI_OVERLAY_INSET :: 24.0;   // viewport overlays from the viewport edges
UI_OVERLAY_PAD   :: 12.0;   // inside callouts, the banner and the toggle
UI_MODAL_PAD     :: 24.0;
UI_POPOVER_PAD   :: 16.0;
UI_TOOLTIP_PAD   :: Vector2.{12, 8};
UI_CAPTION_BUTTON_W :: 46.0;   // the window's minimize / maximize / close buttons, the top bar's full height
UI_ROUNDING      :: 6.0;    // cards, callouts, popovers; controls 4, modals 8
