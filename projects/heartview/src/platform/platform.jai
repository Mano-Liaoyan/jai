// The operating-system layer. Everything heartview needs from the OS beyond
// Window_Creation, Input and Vulkan goes through these calls, implemented once per OS:
//
//   platform_init()                                  before the window is created
//   window_dpi(window) -> u32                        96 = 100 %
//   window_is_minimized(window) -> bool
//   window_frame_init(window, width, height, maximized)   no system title bar (src/window_frame.jai)
//   window_is_maximized(window) -> bool, window_minimize(window), window_toggle_maximized(window)
//   SYSTEM_WINDOW_HIT_TEST                           true: the system asks window_hit_test (Windows);
//                                                    false: window_frame_update starts moves and resizes
//                                                    with window_begin_move_resize / window_set_hit_cursor
//   SYSTEM_WINDOW_BORDER                             true: the system draws the window's border
//   monitor_refresh_hz(window) -> float              60 if unknown
//   precise_sleep_init(), precise_sleep(seconds)     for the frame cap
//   command_line_arguments_utf8() -> [] string       heap
//   get_environment_variable(name) -> string         temp, "" if unset
//   error_box(window, message)                       modal error message
//   system_ui_font_paths() -> regular, semibold      SYSTEM_UI_FONT_NAME; "" if none
//   file_dialog_open / file_dialog_save(window, title, initial_path) -> string   heap, "" when cancelled
//
// The Vulkan surface is in src/render/vk_device.jai (gfx_create_surface).

#if OS == .WINDOWS {
    #load "windows.jai";
} else #if OS == .LINUX {
    #load "linux.jai";
} else {
    #assert false "heartview runs on Windows and Linux.";
}
