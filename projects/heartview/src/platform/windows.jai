// Windows side of the platform layer (src/platform/platform.jai lists the calls):
// per-monitor DPI, the window frame, the wide command line, the waitable frame timer,
// the monitor's refresh rate, message boxes, the comdlg32 file dialogs and environment
// variables.

// ---------------------------------------------------------------------------
// Per-monitor DPI (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2). Window sizes are physical pixels; the UI scale follows the
// DPI of the monitor the window is on. Moving to a monitor with another DPI sends
// WM_DPICHANGED: the window takes the size Windows suggests for the new DPI, and the
// next frame rebuilds the UI fonts at the new scale (ui_update_fonts_and_style); the
// renderer picks the DPI up when it recreates the swapchain for the new size.

platform_init :: () {
    if !SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)  SetProcessDPIAware();
}

window_dpi :: (window: Window_Type) -> u32 {
    dpi := GetDpiForWindow(window);
    return ifx dpi > 0 then dpi else 96;
}

window_is_minimized :: (window: Window_Type) -> bool {
    return IsIconic(window) != 0;
}

// Installed as context.input_handler.window_proc before the window is created.
heartview_window_proc :: (hwnd: HWND, message: u32, wParam: WPARAM, lParam: LPARAM) -> s64 #c_call {
    if message == WM_DPICHANGED {
        if hwnd == app.window  ui.window_dpi = cast(u32) (wParam & 0xFFFF);
        rect := cast(*RECT) lParam;   // the suggested window rectangle at the new DPI
        SetWindowPos(hwnd, null, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    if message == WM_NCCALCSIZE {
        // The client area is the whole window: no system title bar or border. A
        // maximized window hangs over the monitor by its (invisible) resize border on
        // every side; keep the client area on the monitor.
        if IsZoomed(hwnd) {
            dpi := GetDpiForWindow(hwnd);
            pad := GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
            fx  := GetSystemMetricsForDpi(SM_CXFRAME, dpi) + pad;
            fy  := GetSystemMetricsForDpi(SM_CYFRAME, dpi) + pad;
            r := cast(*RECT) lParam;   // wParam TRUE: NCCALCSIZE_PARAMS.rgrc[0]; FALSE: the RECT
            r.left += fx; r.right -= fx; r.top += fy; r.bottom -= fy;
        }
        return 0;
    }
    if message == WM_NCHITTEST {
        p := POINT.{cast,trunc(s16) (lParam & 0xFFFF), cast,trunc(s16) ((lParam >> 16) & 0xFFFF)};
        ScreenToClient(hwnd, *p);
        hit := window_hit_test(cast(float) p.x, cast(float) p.y, IsZoomed(hwnd) != 0);
        if hit == {
            case .CAPTION;      return HTCAPTION;
            case .LEFT;         return HTLEFT;
            case .RIGHT;        return HTRIGHT;
            case .TOP;          return HTTOP;
            case .BOTTOM;       return HTBOTTOM;
            case .TOP_LEFT;     return HTTOPLEFT;
            case .TOP_RIGHT;    return HTTOPRIGHT;
            case .BOTTOM_LEFT;  return HTBOTTOMLEFT;
            case .BOTTOM_RIGHT; return HTBOTTOMRIGHT;
        }
        return HTCLIENT;
    }
    if message == WM_GETMINMAXINFO {
        info := cast(*MINMAXINFO) lParam;
        info.ptMinTrackSize = .{WINDOW_MIN_WIDTH, WINDOW_MIN_HEIGHT};
        return 0;
    }
    return MyWindowProc(hwnd, message, wParam, lParam);
}

// ---------------------------------------------------------------------------
// The window frame (src/window_frame.jai). The window keeps WS_OVERLAPPEDWINDOW, so
// Windows still moves, snaps, maximizes, animates and resizes it as any other window,
// but WM_NCCALCSIZE gives the whole window to the client area, and WM_NCHITTEST tells
// Windows where heartview's title bar and resize borders are. DWM keeps the shadow and,
// on Windows 11, the rounded corners and the thin border.

SYSTEM_WINDOW_HIT_TEST :: true;   // Windows moves and resizes the window (WM_NCHITTEST)
SYSTEM_WINDOW_BORDER   :: true;   // DWM draws the window's border and shadow

// width x height: the window size, centered in the work area of its monitor.
window_frame_init :: (window: Window_Type, width: s32, height: s32, maximized: bool) {
    x, y: s32;
    info: MONITORINFO;
    info.cbSize = size_of(MONITORINFO);
    if GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), *info) {
        work := info.rcWork;
        x = work.left + max((work.right - work.left - width) / 2, 0);
        y = work.top + max((work.bottom - work.top - height) / 2, 0);
    }
    margins := MARGINS.{1, 1, 1, 1};   // a sliver of DWM frame under the client area: the shadow
    DwmExtendFrameIntoClientArea(window, *margins);
    SetWindowPos(window, null, x, y, width, height, SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE);
    if maximized  ShowWindow(window, SW_MAXIMIZE);
}

window_is_maximized :: (window: Window_Type) -> bool {
    return IsZoomed(window) != 0;
}

window_minimize :: (window: Window_Type) {
    ShowWindow(window, SW_MINIMIZE);
}

window_toggle_maximized :: (window: Window_Type) {
    if IsZoomed(window)  ShowWindow(window, SW_RESTORE);
    else                 ShowWindow(window, SW_MAXIMIZE);
}

// ---------------------------------------------------------------------------
// Frame pacing: a precise sleep for the frame cap (pace_frame in main.jai).

precise_sleep_init :: () {
    // At normal priority the timer wake-ups of a windowed process come late on
    // Windows 11 (measured on the dev laptop, 14 ms waits: p99 15.8 ms late at
    // NORMAL, 1.7 ms at ABOVE_NORMAL, 0.7 ms at HIGHEST; --bench at ABOVE_NORMAL
    // still overslept by up to 10 ms now and then). The thread sleeps for most of
    // each frame, so the higher priority costs other programs next to nothing.
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
    pace_timer = CreateWaitableTimerExW(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    if !pace_timer  timeBeginPeriod(1);   // older Windows: make Sleep(1) mean about 1 ms
}

precise_sleep :: (seconds: float64) {
    if pace_timer {
        due: LARGE_INTEGER;
        due.QuadPart = -cast(s64) (seconds * 10_000_000);   // relative, 100 ns units
        SetWaitableTimer(pace_timer, *due, 0, null, null, 0);
        WaitForSingleObject(pace_timer, INFINITE);
    } else {
        Sleep(cast(s32) (seconds * 1000));
    }
}

// Refresh rate of the monitor showing most of the window; 60 if unknown.
monitor_refresh_hz :: (window: Window_Type) -> float {
    monitor := MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    if !monitor return 60;
    info: MONITORINFOEXA;
    info.cbSize = size_of(MONITORINFOEXA);
    if !GetMonitorInfoA(monitor, *info.entity) return 60;
    mode: DEVMODEA;
    mode.dmSize = size_of(DEVMODEA);
    if !EnumDisplaySettingsA(info.szDevice.data, ENUM_CURRENT_SETTINGS, *mode) return 60;
    hz := cast(float) mode.dmDisplayFrequency;
    if hz <= 1  return 60;                       // "hardware default"
    if hz == 59 || hz == 29 || hz == 119 || hz == 143  hz += 0.94;   // integer-rounded NTSC-style rates
    return clamp(hz, 30, 500);
}

// ---------------------------------------------------------------------------

// The arguments as UTF-8, read from the wide command line, so paths with any
// characters (C:\TEMP\pfad_ünï\fall.json) arrive intact. Heap; lives for the program.
command_line_arguments_utf8 :: () -> [] string {
    count: s32;
    wide_args := CommandLineToArgvW(GetCommandLineW(), *count);
    if !wide_args return get_command_line_arguments();
    defer LocalFree(wide_args);

    args := NewArray(count, string);
    for * args {
        utf8, ok := wide_to_utf8(wide_args[it_index]);
        it.* = ifx ok then utf8 else "";
    }
    return args;
}

// The value of an environment variable (temp), "" if unset.
get_environment_variable :: (name: string) -> string {
    buffer: [1024] u16;
    n := GetEnvironmentVariableW(utf8_to_wide(name,, temp), buffer.data, buffer.count);
    if n == 0 || n >= buffer.count return "";
    value := wide_to_utf8(buffer.data, cast(s32) n,, temp);
    return value;
}

error_box :: (window: Window_Type, message: string) {
    MessageBoxW(window, utf8_to_wide(message,, temp), utf8_to_wide("heartview",, temp), 0x10 /* MB_ICONERROR */);
}

// Segoe UI from the Windows fonts folder; "" when it isn't there.
system_ui_font_paths :: () -> regular: string, semibold: string {
    windir := get_environment_variable("WINDIR");
    if !windir.count  windir = "C:\\Windows";
    return tprint("%\\Fonts\\segoeui.ttf", windir), tprint("%\\Fonts\\seguisb.ttf", windir);
}
SYSTEM_UI_FONT_NAME :: "Segoe UI";

// ---------------------------------------------------------------------------
// File dialogs: comdlg32 GetOpenFileNameW / GetSaveFileNameW through the Windows
// module. They are modal: the frame loop waits while one is open.

// Returns the chosen path (heap) or "" when cancelled. initial_path: a file whose
// folder (and, for Save, name) the dialog starts with.
file_dialog_open :: (owner: Window_Type, title: string, initial_path: string) -> string {
    return run_file_dialog(owner, title, initial_path, save = false);
}

file_dialog_save :: (owner: Window_Type, title: string, initial_path: string) -> string {
    return run_file_dialog(owner, title, initial_path, save = true);
}

#scope_file

#import "Windows";
#import "Windows_Utf8";

pace_timer: HANDLE;

CREATE_WAITABLE_TIMER_HIGH_RESOLUTION :: 0x2;
TIMER_ALL_ACCESS :: 0x1F0003;

platform_kernel32 :: #library,system "kernel32";
platform_user32   :: #library,system "user32";
platform_shell32  :: #library,system "shell32";
CreateWaitableTimerExW  :: (attributes: *void, name: *u16, flags: u32, access: u32) -> HANDLE #foreign platform_kernel32;
GetCommandLineW         :: () -> *u16 #foreign platform_kernel32;
GetEnvironmentVariableW :: (name: *u16, buffer: *u16, size: u32) -> u32 #foreign platform_kernel32;
CommandLineToArgvW      :: (command_line: *u16, arg_count: *s32) -> **u16 #foreign platform_shell32;
SetProcessDpiAwarenessContext :: (value: DPI_AWARENESS_CONTEXT) -> BOOL #foreign platform_user32;
GetDpiForWindow :: (hwnd: HWND) -> u32 #foreign platform_user32;
IsIconic        :: (hwnd: HWND) -> BOOL #foreign platform_user32;
IsZoomed        :: (hwnd: HWND) -> BOOL #foreign platform_user32;
GetSystemMetricsForDpi :: (index: s32, dpi: u32) -> s32 #foreign platform_user32;

platform_dwmapi :: #library,system "dwmapi";
MARGINS :: struct { left, right, top, bottom: s32; }
DwmExtendFrameIntoClientArea :: (hwnd: HWND, margins: *MARGINS) -> HRESULT #foreign platform_dwmapi;

MINMAXINFO :: struct {
    ptReserved, ptMaxSize, ptMaxPosition, ptMinTrackSize, ptMaxTrackSize: POINT;
}

HTCLIENT      :: 1;
HTCAPTION     :: 2;
HTLEFT        :: 10;
HTRIGHT       :: 11;
HTTOP         :: 12;
HTTOPLEFT     :: 13;
HTTOPRIGHT    :: 14;
HTBOTTOM      :: 15;
HTBOTTOMLEFT  :: 16;
HTBOTTOMRIGHT :: 17;

FHIR_FILE_FILTER :: "FHIR JSON Bundle (*.json)\0*.json\0All files (*.*)\0*.*\0\0";

OFN_OVERWRITEPROMPT :: 0x00000002;
OFN_HIDEREADONLY    :: 0x00000004;
OFN_PATHMUSTEXIST   :: 0x00000800;
OFN_FILEMUSTEXIST   :: 0x00001000;
OFN_EXPLORER        :: 0x00080000;

MAX_DIALOG_PATH :: 4096;

run_file_dialog :: (owner: HWND, title: string, initial_path: string, save: bool) -> string {
    buffer: [MAX_DIALOG_PATH] u16;
    absolute := absolute_windows_path(initial_path);
    slash := find_index_from_right(absolute, #char "\\");
    dir  := ifx slash >= 0 then slice(absolute, 0, slash) else "";
    name := ifx save && slash >= 0 then slice(absolute, slash + 1, absolute.count - slash - 1) else "";
    if name.count {
        wide, ok, bytes := utf8_to_wide(name,, temp);
        n := min(bytes / 2, MAX_DIALOG_PATH - 1);
        if ok  memcpy(buffer.data, wide, n * 2);
    }
    // The filter has embedded zeros: convert it piece by piece.
    filter: [..] u16;
    filter.allocator = temp;
    for split(FHIR_FILE_FILTER, "\0",, temp) {
        if !it.count continue;
        wide, ok, bytes := utf8_to_wide(it,, temp);
        if !ok continue;
        for i: 0..bytes / 2 - 1  array_add(*filter, wide[i]);
        array_add(*filter, 0);
    }
    array_add(*filter, 0);

    ofn: OPENFILENAMEW;
    ofn.lStructSize     = size_of(OPENFILENAMEW);
    ofn.hwndOwner       = owner;
    ofn.lpstrFilter     = filter.data;
    ofn.nFilterIndex    = 1;
    ofn.lpstrFile       = buffer.data;
    ofn.nMaxFile        = MAX_DIALOG_PATH;
    ofn.lpstrInitialDir = ifx dir.count then utf8_to_wide(dir,, temp) else null;
    ofn.lpstrTitle      = utf8_to_wide(title,, temp);
    ofn.lpstrDefExt     = utf8_to_wide("json",, temp);
    ofn.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_HIDEREADONLY | OFN_PATHMUSTEXIST;
    if save  ofn.Flags |= OFN_OVERWRITEPROMPT;
    else     ofn.Flags |= OFN_FILEMUSTEXIST;

    ok := ifx save then GetSaveFileNameW(*ofn) else GetOpenFileNameW(*ofn);
    if !ok return "";
    path := wide_to_utf8(buffer.data);
    return path;
}

// Backslashes, and relative paths made absolute against the working directory.
absolute_windows_path :: (path: string) -> string {
    if !path.count return "";
    p := copy_string(path,, temp);
    for i: 0..p.count - 1  if p[i] == #char "/"  p[i] = #char "\\";
    if p.count >= 2 && (p[1] == #char ":" || (p[0] == #char "\\" && p[1] == #char "\\")) return p;
    cwd := get_working_directory();
    for i: 0..cwd.count - 1  if cwd[i] == #char "/"  cwd[i] = #char "\\";
    return tprint("%\\%", trim_right(cwd, "\\"), p);
}
