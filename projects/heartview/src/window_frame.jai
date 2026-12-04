// The window frame (docs/design.md §6.4): heartview draws its own title bar on every OS.
// The system frame is removed (src/platform/: window_frame_init) and the top bar is the
// title bar: its empty parts move the window, a double-click on them maximizes or
// restores, and the caption buttons (– □ ×, drawn by ui_top_bar) minimize, maximize and
// close. Outside the maximized state the window edges resize it.
//
// Moving and resizing are always the window manager's own (snapping, tiling, restore on
// drag). On Windows the system asks where the mouse is (WM_NCHITTEST, answered with
// window_hit_test) and does the rest. On Linux heartview asks the window manager to start
// the move or resize itself (_NET_WM_MOVERESIZE) on a press: window_frame_update.

Window_Hit :: enum u8 {
    CLIENT;        // heartview handles the mouse
    CAPTION;       // the empty title bar: moves the window
    LEFT; RIGHT; TOP; BOTTOM;
    TOP_LEFT; TOP_RIGHT; BOTTOM_LEFT; BOTTOM_RIGHT;
}

Frame_Rect :: struct { x, y, w, h: float; }

WINDOW_FRAME_MAX_CONTROLS :: 8;

Window_Frame :: struct {
    // From the last UI frame (window pixels).
    caption_h: float;                                  // the top bar's height
    controls: [WINDOW_FRAME_MAX_CONTROLS] Frame_Rect;  // buttons in the top bar (not draggable)
    control_count: int;
    width, height: float;                              // the window
    border: float;                                     // resize border, px
    maximized: bool;

    // Linux (window_frame_update).
    took_press: bool;           // this frame's left press started a move or resize
    pending_move: bool;         // a press on the caption, waiting for the drag threshold
    press_x, press_y: float;
    last_caption_click: float64 = -100;
    last_click_x, last_click_y: float;
    cursor_hit: Window_Hit;     // the resize cursor that is shown
}

window_frame: Window_Frame;

WINDOW_MIN_WIDTH  :: 640;     // physical px, also the smallest --size
WINDOW_MIN_HEIGHT :: 480;
WINDOW_RESIZE_BORDER :: 6.0;    // logical px, inside the window
WINDOW_RESIZE_CORNER :: 16.0;   // logical px along each edge from a corner: diagonal resize
WINDOW_DRAG_THRESHOLD :: 4.0;   // px a press on the caption moves before the window moves

// Called by ui_top_bar each frame.
window_frame_begin_controls :: (caption_h: float) {
    window_frame.caption_h = caption_h;
    window_frame.control_count = 0;
}

window_frame_add_control :: (x: float, y: float, w: float, h: float) {
    f := *window_frame;
    if f.control_count >= WINDOW_FRAME_MAX_CONTROLS return;
    f.controls[f.control_count] = .{x, y, w, h};
    f.control_count += 1;
}

// What the mouse at (x, y) in window pixels is over. #c_call: the Windows window
// procedure calls it, so it uses nothing but window_frame.
window_hit_test :: (x: float, y: float, maximized: bool) -> Window_Hit #c_call {
    f := *window_frame;
    if x < 0 || y < 0 || x >= f.width || y >= f.height return .CLIENT;
    if !maximized {
        b := f.border;
        c := f.border / WINDOW_RESIZE_BORDER * WINDOW_RESIZE_CORNER;
        left   := x < b;
        right  := x >= f.width - b;
        top    := y < b;
        bottom := y >= f.height - b;
        if top || bottom || left || right {
            near_left   := x < c;
            near_right  := x >= f.width - c;
            near_top    := y < c;
            near_bottom := y >= f.height - c;
            if (top && near_left)    || (left && near_top)       return .TOP_LEFT;
            if (top && near_right)   || (right && near_top)      return .TOP_RIGHT;
            if (bottom && near_left) || (left && near_bottom)    return .BOTTOM_LEFT;
            if (bottom && near_right) || (right && near_bottom)  return .BOTTOM_RIGHT;
            if top    return .TOP;
            if bottom return .BOTTOM;
            if left   return .LEFT;
            return .RIGHT;
        }
    }
    if y < f.caption_h {
        for i: 0..f.control_count - 1 {
            r := f.controls[i];
            if x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h  return .CLIENT;
        }
        return .CAPTION;
    }
    return .CLIENT;
}

// Per frame, after imgui_new_frame and before handle_input: the window size and state,
// and on Linux the presses that move or resize the window, the double-click that
// maximizes it and the resize cursors.
window_frame_update :: (mouse_x: float, mouse_y: float) {
    f := *window_frame;
    f.width     = cast(float) app.width;
    f.height    = cast(float) app.height;
    f.border    = max(floor(WINDOW_RESIZE_BORDER * cast(float) ui.window_dpi / 96), 2);
    f.maximized = window_is_maximized(app.window);
    f.took_press = false;

    #if !SYSTEM_WINDOW_HIT_TEST {
        if selftest.enabled || bench.enabled return;   // a driver owns the mouse

        hover := window_hit_test(mouse_x, mouse_y, f.maximized);
        cursor := ifx hover == .CAPTION then Window_Hit.CLIENT else hover;
        if cursor != f.cursor_hit {
            f.cursor_hit = cursor;
            window_set_hit_cursor(app.window, cursor);
        }

        left_down := (input_button_states[Key_Code.MOUSE_BUTTON_LEFT] & .DOWN) != 0;
        for events_this_frame {
            if it.type != .KEYBOARD || it.key_code != .MOUSE_BUTTON_LEFT || !it.key_pressed continue;
            hit := window_hit_test(mouse_x, mouse_y, f.maximized);
            if hit == .CLIENT continue;
            f.took_press = true;
            if hit != .CAPTION {
                start_system_drag(hit);
                continue;
            }
            // The caption: a double-click maximizes or restores; a press that then moves
            // past the threshold moves the window.
            now := seconds_since_init();
            double := now - f.last_caption_click < DOUBLE_CLICK_SECONDS &&
                      abs(mouse_x - f.last_click_x) < DOUBLE_CLICK_SLOP_PX && abs(mouse_y - f.last_click_y) < DOUBLE_CLICK_SLOP_PX;
            if double {
                f.last_caption_click = -100;
                f.pending_move = false;
                window_toggle_maximized(app.window);
            } else {
                f.last_caption_click = now;
                f.last_click_x, f.last_click_y = mouse_x, mouse_y;
                f.pending_move = true;
                f.press_x, f.press_y = mouse_x, mouse_y;
            }
        }
        if f.pending_move {
            if !left_down {
                f.pending_move = false;
            } else if abs(mouse_x - f.press_x) > WINDOW_DRAG_THRESHOLD || abs(mouse_y - f.press_y) > WINDOW_DRAG_THRESHOLD {
                f.pending_move = false;
                start_system_drag(.CAPTION);
            }
        }
    }
}

#scope_file

#if !SYSTEM_WINDOW_HIT_TEST {
    // The window manager takes the pointer over until the button is released, and the
    // release never reaches heartview: release the button for ImGui and Input here.
    start_system_drag :: (hit: Window_Hit) {
        window_begin_move_resize(app.window, hit);
        imgui_release_mouse_buttons();
        input_button_states[Key_Code.MOUSE_BUTTON_LEFT] = 0;
        window_frame.cursor_hit = .CLIENT;
        window_set_hit_cursor(app.window, .CLIENT);
    }
}
