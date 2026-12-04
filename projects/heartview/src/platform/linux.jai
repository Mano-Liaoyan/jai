// Linux side of the platform layer (src/platform/platform.jai lists the calls), on X11
// (Window_Creation's backend; under Wayland through XWayland): the Xft.dpi scale, the
// window frame through the window manager (EWMH), the screen's refresh rate (XRandR),
// clock_nanosleep for the frame cap, and message boxes and file dialogs through kdialog
// or zenity.

// ---------------------------------------------------------------------------
// DPI. X11 has one scale for the whole screen: the desktop publishes it as Xft.dpi in
// the X resource database (KDE and GNOME both do, also for XWayland clients). Window
// sizes are physical pixels.

platform_init :: () {
}

window_dpi :: (window: Window_Type) -> u32 {
    if !x_global_display return 96;
    resources := XResourceManagerString(x_global_display);
    if !resources return 96;
    text := to_string(resources);
    for line: split(text, "\n",, temp) {
        found, _, value := split_from_left(line, "Xft.dpi:");
        if !found continue;
        value = trim(value);
        dpi, ok := string_to_float(value);
        if ok && dpi >= 48 && dpi <= 768  return cast(u32) (dpi + 0.5);
    }
    return 96;
}

window_is_minimized :: (window: Window_Type) -> bool {
    if !x_global_display return false;
    attributes: XWindowAttributes;
    if !XGetWindowAttributes(x_global_display, window, *attributes) return false;
    IS_VIEWABLE :: 2;
    return attributes.map_state != IS_VIEWABLE;
}

// ---------------------------------------------------------------------------
// The window frame (src/window_frame.jai). The window asks the window manager for no
// decorations (_MOTIF_WM_HINTS); maximize, restore and minimize are EWMH requests, and a
// press on heartview's title bar or resize border hands the move or resize to the window
// manager (_NET_WM_MOVERESIZE), so it snaps and tiles as with its own title bar.

SYSTEM_WINDOW_HIT_TEST :: false;   // heartview starts moves and resizes (window_frame_update)
SYSTEM_WINDOW_BORDER   :: false;   // no frame from the window manager: the UI draws a 1 px border

window_frame_init :: (window: Window_Type, width: s32, height: s32, maximized: bool) {
    d := x_global_display;
    if !d return;
    // _MOTIF_WM_HINTS: flags = MWM_HINTS_DECORATIONS, decorations = none.
    hints := s64.[2, 0, 0, 0, 0];
    motif := atom("_MOTIF_WM_HINTS");
    XChangeProperty(d, window, motif, motif, 32, PropModeReplace, cast(*u8) hints.data, hints.count);

    size: XSizeHints;
    size.flags      = P_MIN_SIZE;
    size.min_width  = WINDOW_MIN_WIDTH;
    size.min_height = WINDOW_MIN_HEIGHT;
    XSetWMNormalHints(d, window, *size);

    if maximized  send_wm_state(window, NET_WM_STATE_ADD);
    XFlush(d);
}

window_is_maximized :: (window: Window_Type) -> bool {
    d := x_global_display;
    if !d return false;
    type: Atom;
    format: s32;
    count, after: u64;
    data: *u8;
    if XGetWindowProperty(d, window, atom("_NET_WM_STATE"), 0, 64, False, XA_ATOM, *type, *format, *count, *after, *data) != Success  return false;
    if !data return false;
    defer XFree(data);
    vert, horz := atom("_NET_WM_STATE_MAXIMIZED_VERT"), atom("_NET_WM_STATE_MAXIMIZED_HORZ");
    atoms := cast(*Atom) data;   // format 32 comes as C longs
    has_vert, has_horz := false, false;
    for i: 0..cast(s64) count - 1 {
        if atoms[i] == vert  has_vert = true;
        if atoms[i] == horz  has_horz = true;
    }
    return has_vert && has_horz;
}

window_minimize :: (window: Window_Type) {
    d := x_global_display;
    if !d return;
    XIconifyWindow(d, window, DefaultScreen(d));
    XFlush(d);
}

window_toggle_maximized :: (window: Window_Type) {
    if !x_global_display return;
    send_wm_state(window, NET_WM_STATE_TOGGLE);
    XFlush(x_global_display);
}

// Hands the pointer to the window manager, which moves (.CAPTION) or resizes the window
// until the button is released.
window_begin_move_resize :: (window: Window_Type, hit: Window_Hit) {
    d := x_global_display;
    if !d return;
    direction: s64;
    if hit == {
        case .TOP_LEFT;     direction = 0;
        case .TOP;          direction = 1;
        case .TOP_RIGHT;    direction = 2;
        case .RIGHT;        direction = 3;
        case .BOTTOM_RIGHT; direction = 4;
        case .BOTTOM;       direction = 5;
        case .BOTTOM_LEFT;  direction = 6;
        case .LEFT;         direction = 7;
        case .CAPTION;      direction = 8;   // _NET_WM_MOVERESIZE_MOVE
        case; return;
    }
    root, child: Window;
    root_x, root_y, win_x, win_y: s32;
    mask: u32;
    XQueryPointer(d, window, *root, *child, *root_x, *root_y, *win_x, *win_y, *mask);
    XUngrabPointer(d, CurrentTime);

    event: XEvent;
    event.xclient.type         = ClientMessage;
    event.xclient.window       = window;
    event.xclient.message_type = atom("_NET_WM_MOVERESIZE");
    event.xclient.format       = 32;
    event.xclient.data.l[0]    = root_x;
    event.xclient.data.l[1]    = root_y;
    event.xclient.data.l[2]    = direction;
    event.xclient.data.l[3]    = 1;   // Button1
    event.xclient.data.l[4]    = 1;   // source: a normal application
    XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, *event);
    XFlush(d);
}

// The resize cursor for a window edge or corner; the default arrow for .CLIENT.
window_set_hit_cursor :: (window: Window_Type, hit: Window_Hit) {
    d := x_global_display;
    if !d return;
    shape: u32;
    if hit == {
        case .LEFT;         shape = 70;    // XC_left_side
        case .RIGHT;        shape = 96;    // XC_right_side
        case .TOP;          shape = 138;   // XC_top_side
        case .BOTTOM;       shape = 16;    // XC_bottom_side
        case .TOP_LEFT;     shape = 134;   // XC_top_left_corner
        case .TOP_RIGHT;    shape = 136;   // XC_top_right_corner
        case .BOTTOM_LEFT;  shape = 12;    // XC_bottom_left_corner
        case .BOTTOM_RIGHT; shape = 14;    // XC_bottom_right_corner
        case;
            XUndefineCursor(d, window);
            XFlush(d);
            return;
    }
    if !resize_cursors[hit]  resize_cursors[hit] = XCreateFontCursor(d, shape);
    XDefineCursor(d, window, resize_cursors[hit]);
    XFlush(d);
}

// ---------------------------------------------------------------------------
// Frame pacing: a precise sleep for the frame cap (pace_frame in main.jai). Linux
// timers wake up within tens of microseconds at normal priority.

precise_sleep_init :: () {
}

precise_sleep :: (seconds: float64) {
    if seconds <= 0 return;
    ns := cast(s64) (seconds * 1_000_000_000);
    request: timespec;
    request.tv_sec  = ns / 1_000_000_000;
    request.tv_nsec = ns % 1_000_000_000;
    clock_nanosleep(.MONOTONIC, 0, *request, null);
}

// Refresh rate of the window's screen (XRandR); 60 if unknown.
monitor_refresh_hz :: (window: Window_Type) -> float {
    if !x_global_display return 60;
    config := XRRGetScreenInfo(x_global_display, DefaultRootWindow(x_global_display));
    if !config return 60;
    defer XRRFreeScreenConfigInfo(config);
    hz := cast(float) XRRConfigCurrentRate(config);
    if hz <= 1  return 60;
    if hz == 59 || hz == 29 || hz == 119 || hz == 143  hz += 0.94;   // integer-rounded NTSC-style rates
    return clamp(hz, 30, 500);
}

// ---------------------------------------------------------------------------

// The arguments, already UTF-8. Heap; lives for the program.
command_line_arguments_utf8 :: () -> [] string {
    return get_command_line_arguments();
}

// The value of an environment variable (temp), "" if unset.
get_environment_variable :: (name: string) -> string {
    value := getenv(temp_c_string(name));
    if !value return "";
    return copy_string(to_string(value),, temp);
}

// A modal error message through kdialog or zenity, when one is installed. The message
// has always been printed to stdout first.
error_box :: (window: Window_Type, message: string) {
    tool := dialog_tool();
    if tool == .KDIALOG  run_command("kdialog", "--title", "heartview", "--error", message);
    if tool == .ZENITY   run_command("zenity", "--error", "--title=heartview", "--no-markup", tprint("--text=%", message));
}

// A sans-serif font from fontconfig (fc-match), regular and semibold; "" when
// fontconfig isn't there. The pattern asks for the characters the UI writes beyond
// Latin-1 (en dash, ellipsis, arrow, minus, <= >=), so a desktop font without them
// (Roboto has no arrow) gives way to one that has them.
system_ui_font_paths :: () -> regular: string, semibold: string {
    UI_CHARSET :: ":charset=2013 2026 2192 2212 2264 2265";
    return fc_match(tprint("sans-serif%", UI_CHARSET)), fc_match(tprint("sans-serif:semibold%", UI_CHARSET));
}
SYSTEM_UI_FONT_NAME :: "the system sans-serif font";

// ---------------------------------------------------------------------------
// File dialogs through kdialog (preferred on KDE) or zenity. They are modal: the frame
// loop waits while one is open.

// Returns the chosen path (heap) or "" when cancelled or when neither tool is
// installed. initial_path: a file whose folder (and, for Save, name) the dialog starts with.
file_dialog_open :: (owner: Window_Type, title: string, initial_path: string) -> string {
    return run_file_dialog(title, initial_path, save = false);
}

file_dialog_save :: (owner: Window_Type, title: string, initial_path: string) -> string {
    return run_file_dialog(title, initial_path, save = true);
}

#scope_file

#import "X11";
#import "POSIX";
#import "Process";

// The static ImGui library (modules/ImGui/linux/ImGui.a) calls the C math library.
libm :: #library,system,link_always "libm";

resize_cursors: [#run enum_highest_value(Window_Hit) + 1] Cursor;

P_MIN_SIZE :: 1 << 4;   // XSizeHints.flags: PMinSize
NET_WM_STATE_REMOVE :: 0;
NET_WM_STATE_ADD    :: 1;
NET_WM_STATE_TOGGLE :: 2;

atom :: (name: string) -> Atom {
    return XInternAtom(x_global_display, temp_c_string(name), False);
}

// _NET_WM_STATE request for both maximized states.
send_wm_state :: (window: Window, action: s64) {
    d := x_global_display;
    event: XEvent;
    event.xclient.type         = ClientMessage;
    event.xclient.window       = window;
    event.xclient.message_type = atom("_NET_WM_STATE");
    event.xclient.format       = 32;
    event.xclient.data.l[0]    = action;
    event.xclient.data.l[1]    = cast(s64) atom("_NET_WM_STATE_MAXIMIZED_VERT");
    event.xclient.data.l[2]    = cast(s64) atom("_NET_WM_STATE_MAXIMIZED_HORZ");
    event.xclient.data.l[3]    = 1;   // source: a normal application
    XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, *event);
}

libXrandr :: #library,system "libXrandr";
XRRGetScreenInfo        :: (display: *Display, window: Window) -> *void #foreign libXrandr;
XRRConfigCurrentRate    :: (config: *void) -> s16 #foreign libXrandr;
XRRFreeScreenConfigInfo :: (config: *void) #foreign libXrandr;

Dialog_Tool :: enum u8 { NONE; KDIALOG; ZENITY; }

dialog_tool :: () -> Dialog_Tool {
    kde := contains(get_environment_variable("XDG_CURRENT_DESKTOP"), "KDE");
    has_kdialog := executable_in_path("kdialog");
    has_zenity  := executable_in_path("zenity");
    if has_kdialog && (kde || !has_zenity)  return .KDIALOG;
    if has_zenity  return .ZENITY;
    return .NONE;
}

executable_in_path :: (name: string) -> bool {
    for split(get_environment_variable("PATH"), ":",, temp) {
        if it.count && file_exists(tprint("%/%", it, name))  return true;
    }
    return false;
}

fc_match :: (pattern: string) -> string {
    if !executable_in_path("fc-match") return "";
    result, output := run_command("fc-match", "-f", "%{file}", pattern, capture_and_return_output = true);
    if result.type != .EXITED || result.exit_code != 0 return "";
    return copy_string(trim(output),, temp);
}

run_file_dialog :: (title: string, initial_path: string, save: bool) -> string {
    absolute := initial_path;
    if absolute.count && absolute[0] != #char "/" {
        absolute = tprint("%/%", trim_right(get_working_directory(), "/"), absolute);
    }
    start := ifx save then absolute else path_strip_filename(absolute);
    if !start.count  start = get_working_directory();

    result: Process_Result;
    output: string;
    tool := dialog_tool();
    if tool == .KDIALOG {
        mode := ifx save then "--getsavefilename" else "--getopenfilename";
        result, output = run_command("kdialog", "--title", title, mode, start, "*.json|FHIR JSON Bundle (*.json)\n*|All files", capture_and_return_output = true);
    } else if tool == .ZENITY {
        args: [..] string;
        args.allocator = temp;
        array_add(*args, "zenity", "--file-selection", tprint("--title=%", title), tprint("--filename=%", start),
                  "--file-filter=FHIR JSON Bundle (*.json) | *.json", "--file-filter=All files | *");
        if save  array_add(*args, "--save");
        result, output = run_command(..args, capture_and_return_output = true);
    } else {
        print("heartview: no file dialog: install kdialog or zenity\n");
        return "";
    }
    if result.type != .EXITED || result.exit_code != 0 return "";   // cancelled
    path := trim(output);
    if !path.count return "";
    // As on Windows, a saved file without an extension gets .json.
    if save && !contains(path_filename(path), ".")  return sprint("%.json", path);
    return copy_string(path);
}
