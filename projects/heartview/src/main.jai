// heartview: real-time 3D viewer for the heart and coronary arteries, with stenoses,
// bypass graft planning and FHIR R4 JSON exchange. Research prototype, not for
// diagnostic use. Spec: docs/design.md.
//
// Wiring, once per frame:
//   window events -> ImGui frame -> 3D input (camera, picking, tools)
//   -> UI panels -> Case changed? (revision) -> perfusion -> coronary / graft meshes
//   -> render.
//
// Command line:
//   heartview.exe [case.json] [--size WxH] [--camera yaw,pitch,distance[,x,y,z]] [--selftest [--keep-open]] [--bench [seconds]]
// Without a path, samples/patient_3vd.json is opened. --camera sets the initial view
// (degrees, degrees, mm; handy for screenshots). --selftest drives the tools
// programmatically through the same gesture code as the mouse and exits with 0 / 1.
// --bench runs a scripted hover / orbit / zoom / pan session and prints frame timings
// (src/bench.jai).

#import "Basic";
#import "Math";
#import "String";
#import "File";
#import "File_Utilities";
#import "Window_Creation";
#import "Input";
#import "Windows";
#import "Windows_Utf8";
#import "System";

#load "case.jai";
#load "mesh.jai";
#load "anatomy/coronary_tree.jai";
#load "anatomy/graft.jai";
#load "anatomy/great_vessels.jai";
#load "anatomy/heart_shape.jai";
#load "anatomy/picking_capsules.jai";
#load "anatomy/tube.jai";
#load "analysis/perfusion.jai";
#load "fhir/json.jai";
#load "fhir/import.jai";
#load "fhir/export.jai";
#load "render/render.jai";
#load "interact/camera.jai";
#load "interact/picking.jai";
#load "interact/tools.jai";
#load "ui/ui.jai";
#load "ui/panels.jai";
#load "ui/popups.jai";
#load "selftest.jai";
#load "bench.jai";

WINDOW_WIDTH  :: 1600;
WINDOW_HEIGHT :: 900;
WINDOW_TITLE  :: "heartview - Research prototype - not for diagnostic use";
DEFAULT_CASE  :: "samples/patient_3vd.json";
CLICK_SLOP_PX :: 4.0;    // a press that moves less than this is a click, not a drag

SOURCE_PROJECT_DIR :: #run path_strip_filename(trim_right(#filepath, "/\\"));   // .../heartview/ at compile time

Gesture :: enum u8 { NONE; ORBIT_OR_CLICK; PAN; HANDLE_DRAG; }
Hover_Tube :: struct { mesh: Mesh_Handle; exists: bool; built: bool; revision: u64; }
Mouse_Button :: enum u8 { LEFT; RIGHT; MIDDLE; }

App :: struct {
    window: Window_Type;
    width:  s32 = WINDOW_WIDTH;
    height: s32 = WINDOW_HEIGHT;
    quit:   bool;
    exit_code: s32;

    the_case: Case;
    perf: [SEGMENT_COUNT] Perfusion_State;
    scene_built:    bool;
    scene_revision: u64;

    // GPU meshes. The static ones are built once at startup.
    myocardium:    Mesh_Handle;
    great_vessels: Mesh_Handle;
    coronary:      Mesh_Handle;
    grafts:        Mesh_Handle;
    has_coronary, has_grafts_mesh, has_grafts: bool;
    scratch: Mesh_Data;

    // Hover highlight tubes, one per segment, each built the first time that segment is
    // hovered after a Case change (a rebuild is 2-4 ms in a debug build; sweeping the
    // cursor over the tree re-hovers the same segments again and again).
    hover_tube_segment: Segment;
    hover_tubes: [SEGMENT_COUNT] Hover_Tube;
    scene_builds, hover_tube_builds: int;   // counters for --bench

    capsules: [..] Capsule;
    heart_center: Vector3;
    heart_radius: float;

    camera: Orbit_Camera;
    tools:  Tool_State;

    // Mouse gesture state (pixels, window client area).
    gesture: Gesture;
    gesture_button: Mouse_Button;
    press_x, press_y: float;
    last_x, last_y:   float;
    gesture_moved:    bool;
    mouse_x, mouse_y: float;
    mouse_in_view:    bool;    // over the 3D view, not over ImGui

    hover:        Pick_Hit;     // coronary / aorta under the mouse
    hover_object: Object_Hit;   // stenosis marker / graft handle under the mouse

    // UI state.
    path_buffer: [1024] u8;
    status_text: string;        // heap
    last_import: Import_Result;
    last_import_path: string;   // heap
    show_import_report: bool;
    error_text: string;         // heap
    open_error_popup: bool;
    frame_ms_avg := 16.0;
    project_dir: string;        // heap, with a trailing slash
}

app: App;

main :: () {
    SetProcessDPIAware();

    args := get_command_line_arguments();
    case_path := "";
    camera_arg := "";
    window_w, window_h: s32 = WINDOW_WIDTH, WINDOW_HEIGHT;
    for args {
        if it_index == 0 continue;
        if it == "--camera" && it_index + 1 < args.count { camera_arg = args[it_index + 1]; continue; }
        if it == "--size" && it_index + 1 < args.count {
            parts := split(args[it_index + 1], "x");
            if parts.count == 2 {
                w, ok_w := string_to_int(parts[0]);
                h, ok_h := string_to_int(parts[1]);
                if ok_w && ok_h && w >= 640 && h >= 480 { window_w, window_h = cast(s32) w, cast(s32) h; }
            }
            continue;
        }
        if it == "--bench" {
            bench.enabled = true;
            if it_index + 1 < args.count {
                seconds, ok := string_to_float(args[it_index + 1]);
                if ok && seconds > 0  bench.seconds = seconds;
            }
            continue;
        }
        if it_index > 1 && (args[it_index - 1] == "--camera" || args[it_index - 1] == "--size") continue;
        if it_index > 1 && args[it_index - 1] == "--bench" {
            _, ok := string_to_float(it);
            if ok continue;
        }
        if it == "--selftest"  { selftest.enabled = true; continue; }
        if it == "--keep-open" { selftest.keep_open = true; continue; }
        if begins_with(it, "--") { print("Unknown option %\n", it); continue; }
        if !case_path.count case_path = it;
    }

    app.project_dir = find_project_dir();
    if !case_path.count  case_path = default_case_path();
    set_path_field(case_path);

    app.window = create_window(window_w, window_h, WINDOW_TITLE);
    if !app.window {
        fatal_error("Could not create the window.");
    }

    ok, error := renderer_init(app.window, window_w, window_h);
    if !ok {
        fatal_error(tprint("The renderer could not start:\n\n%\n\nheartview needs a Vulkan 1.1 capable GPU and driver.", error));
    }
    print("heartview: renderer on %\n", renderer_device_name());

    // §6 background: #14181f (top) -> #1d2430 (bottom).
    renderer_set_background_gradient(rgb(0x14, 0x18, 0x1f), rgb(0x1d, 0x24, 0x30));
    ui_setup_style();

    build_static_scene();
    camera_frame(*app.camera, app.heart_center, app.heart_radius, cast(float) window_w / cast(float) window_h);
    if camera_arg.count  apply_camera_arg(camera_arg);

    app_open(case_path);

    last_time := seconds_since_init();
    while !app.quit {
        bench_begin_frame();
        pace_frame();
        bench_mark(.PACE);
        update_window_events();
        for get_window_resizes() {
            if it.window == app.window renderer_resize(it.width, it.height);
        }
        _, _, w, h := get_dimensions(app.window, false);
        app.width, app.height = cast(s32) w, cast(s32) h;

        now := seconds_since_init();
        dt  := cast(float) (now - last_time);
        last_time = now;
        app.frame_ms_avg = lerp(app.frame_ms_avg, dt * 1000, 0.05);
        bench_mark(.EVENTS);

        imgui_new_frame(dt);
        bench_mark(.IMGUI);

        handle_input();
        selftest_update();
        bench_update();
        bench_mark(.INPUT);
        update_hover();
        bench_mark(.HOVER);

        ui_build();
        bench_mark(.UI);

        sync_scene();
        update_hover_tube();
        bench_mark(.SCENE);
        render_scene();
        bench_mark(.RENDER);

        bench.current.temp_kb = cast(float) context.temporary_storage.total_bytes_occupied / 1024;
        reset_temporary_storage();
        bench_end_frame();
    }

    renderer_shutdown();
    exit(app.exit_code);
}

// ---------------------------------------------------------------------------
// Frame pacing. With MAILBOX presentation (see gfx_choose_present_mode) nothing waits
// for the display, so the loop caps itself slightly above the refresh rate of the
// window's monitor: MAILBOX then shows the newest frame at every vblank, no vblank goes
// without a new frame, and the GPU is not run at hundreds of frames per second. With a
// FIFO swapchain that really waits for vblank the cap never triggers.

// cap = refresh rate * this. The margin absorbs timer and CPU jitter: at 1.05 (15.9 ms
// frames at 60 Hz) --bench still saw 4-7% of the presents more than 16.7 ms apart.
PACE_MARGIN :: 1.25;

Pacer :: struct {
    last_target: float64;
    refresh_hz:  float = 60;
    frames_since_query: int = 1000000;
    timer:       HANDLE;
    timer_tried: bool;
}
pacer: Pacer;

pace_frame :: () {
    p := *pacer;
    p.frames_since_query += 1;
    if p.frames_since_query >= 60 {   // the window may have moved to another monitor
        p.frames_since_query = 0;
        p.refresh_hz = monitor_refresh_hz(app.window);
    }
    if !p.timer_tried {
        p.timer_tried = true;
        // At normal priority the timer wake-ups of a windowed process come late on
        // Windows 11 (measured on the dev laptop, 14 ms waits: p99 15.8 ms late at
        // NORMAL, 1.7 ms at ABOVE_NORMAL, 0.7 ms at HIGHEST; --bench at ABOVE_NORMAL
        // still overslept by up to 10 ms now and then). The thread sleeps for most of
        // each frame, so the higher priority costs other programs next to nothing.
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
        p.timer = CreateWaitableTimerExW(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        if !p.timer  timeBeginPeriod(1);   // older Windows: make Sleep(1) mean about 1 ms
    }

    cap := pacer_cap_fps();
    // A fixed cadence: a slow frame is followed by a shorter wait, so one CPU spike
    // doesn't push every later frame back. More than a frame behind: start over.
    period := 1.0 / cap;
    now    := seconds_since_init();
    target := p.last_target + period;
    if now > target + period  target = now;
    p.last_target = target;
    SPIN_S :: 0.001;
    remaining := target - now;
    if remaining > SPIN_S {
        if p.timer {
            due: LARGE_INTEGER;
            due.QuadPart = -cast(s64) ((remaining - SPIN_S) * 10_000_000);   // relative, 100 ns units
            SetWaitableTimer(p.timer, *due, 0, null, null, 0);
            WaitForSingleObject(p.timer, INFINITE);
        } else {
            Sleep(cast(s32) ((remaining - SPIN_S) * 1000));
        }
    }
    while seconds_since_init() < target {}   // the last millisecond: timers are not that precise
}

pacer_cap_fps :: () -> float {
    return pacer.refresh_hz * PACE_MARGIN;
}

// Refresh rate of the monitor showing most of the window; 60 if unknown.
monitor_refresh_hz :: (window: HWND) -> float {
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

CREATE_WAITABLE_TIMER_HIGH_RESOLUTION :: 0x2;
TIMER_ALL_ACCESS :: 0x1F0003;
pacer_kernel32 :: #library,system "kernel32";
CreateWaitableTimerExW :: (attributes: *void, name: *u16, flags: u32, access: u32) -> HANDLE #foreign pacer_kernel32;

// ---------------------------------------------------------------------------
// Files

app_open :: (path: string) -> bool {
    import_result_free(*app.last_import);
    app.last_import = fhir_import_file(path, *app.the_case);
    free(app.last_import_path);
    app.last_import_path = copy_string(path);

    r := *app.last_import;
    if r.ok {
        tools_reset_for_new_case(*app.tools);
        set_status("Opened %: % stenoses, % grafts", path_filename(path), app.the_case.stenoses.count, app.the_case.grafts.count);
    } else {
        set_status("Could not open %; the current case is unchanged.", path_filename(path));
    }
    // Errors and warnings get the report window; a plain skip count only the status line.
    app.show_import_report = r.errors.count > 0 || r.warnings.count > 0;
    print("heartview: open %: %, % errors, % warnings, % skipped\n", path, ifx r.ok then "ok" else "FAILED",
          r.errors.count, r.warnings.count, r.skipped_resources);
    for r.errors   print("  error: %\n", it);
    for r.warnings print("  warning: %\n", it);
    return r.ok;
}

app_save :: (path: string) -> bool {
    ok, error := fhir_export_file(path, *app.the_case);
    if ok {
        set_status("Saved %: % stenoses, % grafts", path_filename(path), app.the_case.stenoses.count, app.the_case.grafts.count);
    } else {
        show_error("Save failed: %", error);
        set_status("Save failed.");
    }
    print("heartview: save %: %\n", path, ifx ok then "ok" else error);
    return ok;
}

path_field_text :: () -> string {
    return trim(to_string(app.path_buffer.data));
}

set_path_field :: (path: string) {
    n := min(path.count, app.path_buffer.count - 1);
    memcpy(app.path_buffer.data, path.data, n);
    app.path_buffer[n] = 0;
}

set_status :: (format: string, args: .. Any) {
    free(app.status_text);
    app.status_text = sprint(format, ..args);
}

show_error :: (format: string, args: .. Any) {
    free(app.error_text);
    app.error_text = sprint(format, ..args);
    app.open_error_popup = true;
}

// The heartview folder: next to bin/ when run from there, else the source tree
// this executable was compiled from.
find_project_dir :: () -> string {
    exe_dir := trim_right(path_strip_filename(get_path_of_running_executable()), "/\\");
    parent  := path_strip_filename(exe_dir);
    if parent.count && file_exists(tprint("%samples", parent)) return copy_string(parent);
    return copy_string(SOURCE_PROJECT_DIR);
}

default_case_path :: () -> string {
    if file_exists(DEFAULT_CASE) return DEFAULT_CASE;
    return tprint("%1%2", app.project_dir, DEFAULT_CASE);
}

// "yaw,pitch,distance[,x,y,z]": degrees, degrees, mm, optional target in model mm.
// Missing parts keep the framed values.
apply_camera_arg :: (text: string) {
    parts := split(text, ",");
    values: [3] float;
    have:   [3] bool;
    for parts {
        if it_index >= 3 break;
        v, ok := string_to_float(trim(it));
        if ok { values[it_index] = v; have[it_index] = true; }
    }
    if have[0]  app.camera.yaw   = values[0] * PI / 180;
    if have[1]  app.camera.pitch = clamp(values[1] * PI / 180, -CAMERA_MAX_PITCH, CAMERA_MAX_PITCH);
    if have[2]  app.camera.distance = clamp(values[2], CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE);
    if parts.count >= 6 {
        x, ok_x := string_to_float(trim(parts[3]));
        y, ok_y := string_to_float(trim(parts[4]));
        z, ok_z := string_to_float(trim(parts[5]));
        if ok_x && ok_y && ok_z  app.camera.target = .{x, y, z};
    }
}

fatal_error :: (message: string) {
    print("heartview: %\n", message);
    MessageBoxW(app.window, utf8_to_wide(message,, temp), utf8_to_wide("heartview",, temp), 0x10 /* MB_ICONERROR */);
    exit(1);
}

// ---------------------------------------------------------------------------
// Scene

build_static_scene :: () {
    start := seconds_since_init();
    anatomy_init();

    build_myocardium_mesh(*app.scratch);
    lo := Vector3.{ FLOAT32_MAX,  FLOAT32_MAX,  FLOAT32_MAX};
    hi := Vector3.{-FLOAT32_MAX, -FLOAT32_MAX, -FLOAT32_MAX};
    grow :: (m: *Mesh_Data) #expand {
        for m.vertices {
            lo.x = min(lo.x, it.position.x); lo.y = min(lo.y, it.position.y); lo.z = min(lo.z, it.position.z);
            hi.x = max(hi.x, it.position.x); hi.y = max(hi.y, it.position.y); hi.z = max(hi.z, it.position.z);
        }
    }
    grow(*app.scratch);
    app.myocardium = mesh_upload(*app.scratch);

    build_great_vessels_mesh(*app.scratch);
    grow(*app.scratch);
    app.great_vessels = mesh_upload(*app.scratch);

    collect_pick_capsules(*app.capsules);

    app.heart_center = (lo + hi) * 0.5;
    app.heart_radius = length(hi - lo) * 0.5 * 0.85;   // the box corners are empty space
    print("heartview: static scene built in % ms (% pick capsules)\n",
          formatFloat((seconds_since_init() - start) * 1000, trailing_width = 0), app.capsules.count);
}

// Perfusion and the coronary / graft meshes follow the Case revision.
sync_scene :: () {
    if app.scene_built && app.scene_revision == app.the_case.revision return;
    app.scene_built    = true;
    app.scene_revision = app.the_case.revision;
    app.scene_builds  += 1;

    tools_validate(*app.tools, *app.the_case);
    analyze_perfusion(*app.the_case, *app.perf);

    build_coronary_mesh(*app.the_case, app.perf, *app.scratch);
    upload_or_update(*app.coronary, *app.has_coronary, *app.scratch);

    build_graft_mesh(*app.the_case, *app.scratch);
    app.has_grafts = app.scratch.indices.count > 0;
    if app.has_grafts  upload_or_update(*app.grafts, *app.has_grafts_mesh, *app.scratch);
}

upload_or_update :: (h: *Mesh_Handle, exists: *bool, m: *Mesh_Data) {
    if exists.* {
        mesh_update(h.*, m);
    } else {
        h.* = mesh_upload(m);
        exists.* = true;
    }
}

// §6 hover: the hovered segment's tube is redrawn slightly larger with tint 1.3.
update_hover_tube :: () {
    s := ifx app.hover.hit && !app.hover.is_aorta then app.hover.segment else .NONE;
    if app.gesture == .HANDLE_DRAG || app.gesture == .PAN || (app.gesture == .ORBIT_OR_CLICK && app.gesture_moved)  s = .NONE;
    if s == .NONE {
        app.hover_tube_segment = .NONE;
        return;
    }
    app.hover_tube_segment = s;
    tube := *app.hover_tubes[cast(int) s];
    if tube.built && tube.revision == app.the_case.revision return;
    tube.built    = true;
    tube.revision = app.the_case.revision;
    app.hover_tube_builds += 1;

    build_segment_highlight(*app.the_case, s, app.perf[cast(int) s], *app.scratch);
    upload_or_update(*tube.mesh, *tube.exists, *app.scratch);
}

build_segment_highlight :: (c: *Case, s: Segment, state: Perfusion_State, out: *Mesh_Data) {
    mesh_reset(out);
    cl := centerline(s);
    if !cl || !cl.built return;
    base := perfusion_color(state);
    n := max(24, cast(int) (cl.length_mm / 0.5));
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    for i: 0..n {
        t := cast(float) i / cast(float) n;
        p := segment_sample(s, t);
        color := base;
        for st: c.stenoses {
            if st.segment != s continue;
            d := abs(t - st.t) * cl.length_mm;
            reach := max(st.length_mm, 0.5);
            if d >= reach continue;
            u := 1 - d / reach;
            color = lerp(color, severity_band_color(severity_band(st.severity_pct)), u * u * (3 - 2 * u));
        }
        array_add(*rings, .{p, stenosed_radius(c, s, t) + 0.15, color});
    }
    tube_sweep(out, rings, 12, cap_start = true, cap_end = true);
}

current_matrices :: () -> view: Matrix4, proj: Matrix4 {
    aspect := ifx app.height > 0 then cast(float) app.width / cast(float) app.height else 1.0;
    return camera_view(app.camera), camera_projection(app.camera, aspect);
}

mouse_ray :: (x: float, y: float) -> Ray {
    view, proj := current_matrices();
    return screen_to_ray(x, y, cast(float) app.width, cast(float) app.height, view, proj);
}

render_scene :: () {
    view, proj := current_matrices();
    fv: Frame_View;
    fv.view       = view;
    fv.proj       = proj;
    fv.camera_pos = camera_eye(app.camera);
    fv.light_dir  = camera_light_dir(app.camera);

    if !begin_frame(fv, rgb(0x14, 0x18, 0x1f)) {
        sleep_milliseconds(10);   // minimized
        return;
    }

    WHITE :: Vector4.{1, 1, 1, 1};
    draw_mesh(app.great_vessels, Matrix4_Identity, WHITE, .OPAQUE);
    if app.has_coronary  draw_mesh(app.coronary, Matrix4_Identity, WHITE, .OPAQUE);
    if app.has_grafts    draw_mesh(app.grafts,   Matrix4_Identity, WHITE, .OPAQUE);
    if app.hover_tube_segment != .NONE && app.hover_tubes[cast(int) app.hover_tube_segment].exists {
        draw_mesh(app.hover_tubes[cast(int) app.hover_tube_segment].mesh, Matrix4_Identity, .{1.3, 1.3, 1.3, 1}, .OPAQUE);
    }
    // The myocardium vertex color already carries alpha 0.30.
    draw_mesh(app.myocardium, Matrix4_Identity, WHITE, .TRANSLUCENT);

    draw_overlay_lines();
    end_frame();
}

// Selection rings, the pending SVG/RADIAL source and the hovered object, drawn on top.
draw_overlay_lines :: () {
    _, right, up := camera_basis(app.camera);
    lines: [..] Vector3;
    lines.allocator = temp;

    ring :: (center: Vector3, radius: float) #expand {
        SIDES :: 32;
        for i: 0..SIDES - 1 {
            a0 := cast(float) i       / SIDES * TAU;
            a1 := cast(float) (i + 1) / SIDES * TAU;
            array_add(*lines, center + (right * cos(a0) + up * sin(a0)) * radius);
            array_add(*lines, center + (right * cos(a1) + up * sin(a1)) * radius);
        }
    }

    ts := *app.tools;
    if ts.selection_kind == .STENOSIS {
        s := case_find_stenosis(*app.the_case, ts.selection_id);
        if s  ring(stenosis_position(s), 6);
    } else if ts.selection_kind == .GRAFT {
        g := case_find_graft(*app.the_case, ts.selection_id);
        if g  ring(graft_handle_position(g), GRAFT_HANDLE_RADIUS + 3);
    }
    if lines.count  draw_lines(lines, .{1, 0.85, 0.35, 1});

    lines.count = 0;
    if app.hover_object.kind == .STENOSIS {
        s := case_find_stenosis(*app.the_case, app.hover_object.id);
        if s  ring(stenosis_position(s), 4.5);
    } else if app.hover_object.kind == .GRAFT {
        g := case_find_graft(*app.the_case, app.hover_object.id);
        if g  ring(graft_handle_position(g), GRAFT_HANDLE_RADIUS + 1.5);
    }
    if lines.count  draw_lines(lines, .{1, 1, 1, 0.7});

    if ts.tool == .ADD_GRAFT && ts.has_pending_source {
        lines.count = 0;
        p := ts.pending_source;
        ring(p, 3);
        array_add(*lines, p - right * 5, p + right * 5, p - up * 5, p + up * 5);
        // Rubber band toward the cursor at the source's depth.
        if app.mouse_in_view {
            ray := mouse_ray(app.mouse_x, app.mouse_y);
            forward := camera_basis(app.camera);
            denom := dot(ray.dir, forward);
            if denom > 0.0001 {
                s := dot(p - ray.origin, forward) / denom;
                array_add(*lines, p, ray.origin + ray.dir * s);
            }
        }
        draw_lines(lines, GRAFT_VENOUS_COLOR);
    }
}

// ---------------------------------------------------------------------------
// Input

handle_input :: () {
    mx, my, ok := get_mouse_pointer_position(app.window, false);
    synthetic := selftest.hold_mouse || bench.enabled;   // a driver owns the cursor
    if ok && !synthetic {
        app.mouse_x = cast(float) mx;
        app.mouse_y = cast(float) my;
    }
    ui_mouse := imgui_wants_mouse();
    ui_keys  := imgui_wants_keyboard();
    inside := app.mouse_x >= 0 && app.mouse_y >= 0 && app.mouse_x < cast(float) app.width && app.mouse_y < cast(float) app.height;
    app.mouse_in_view = (inside && !ui_mouse) || synthetic;

    for events_this_frame {
        if it.type == .QUIT  app.quit = true;

        if it.type == .MOUSE_WHEEL && !ui_mouse && inside {
            typical := ifx it.typical_wheel_delta then it.typical_wheel_delta else 120;
            camera_zoom(*app.camera, cast(float) it.wheel_delta / cast(float) typical);
        }

        if it.type != .KEYBOARD continue;

        button: Mouse_Button;
        is_mouse := true;
        if it.key_code == {
            case .MOUSE_BUTTON_LEFT;   button = .LEFT;
            case .MOUSE_BUTTON_RIGHT;  button = .RIGHT;
            case .MOUSE_BUTTON_MIDDLE; button = .MIDDLE;
            case; is_mouse = false;
        }
        if is_mouse {
            if it.key_pressed {
                if !ui_mouse && inside  app_mouse_down(button, app.mouse_x, app.mouse_y);
            } else {
                app_mouse_up(button, app.mouse_x, app.mouse_y);
            }
            continue;
        }

        if it.key_pressed && !ui_keys  app_key(it.key_code, it.ctrl_pressed);
    }

    if app.gesture != .NONE  app_mouse_move(app.mouse_x, app.mouse_y);

    // A release outside the window may never arrive as an event.
    if app.gesture != .NONE && !selftest.enabled && !bench.enabled {
        code := ifx app.gesture_button == .LEFT then Key_Code.MOUSE_BUTTON_LEFT
                else ifx app.gesture_button == .RIGHT then Key_Code.MOUSE_BUTTON_RIGHT
                else Key_Code.MOUSE_BUTTON_MIDDLE;
        if !(input_button_states[code] & .DOWN)  app_mouse_up(app.gesture_button, app.mouse_x, app.mouse_y);
    }
}

app_key :: (key: Key_Code, ctrl: bool) {
    if ctrl {
        if key == cast(Key_Code) #char "S"  app_save(path_field_text());
        if key == cast(Key_Code) #char "O"  app_open(path_field_text());
        return;
    }
    if key == {
        case cast(Key_Code) #char "1"; tools_set_tool(*app.tools, .SELECT);
        case cast(Key_Code) #char "2"; tools_set_tool(*app.tools, .ADD_STENOSIS);
        case cast(Key_Code) #char "3"; tools_set_tool(*app.tools, .ADD_GRAFT);
        case cast(Key_Code) #char "F";
            camera_frame(*app.camera, app.heart_center, app.heart_radius, cast(float) app.width / max(cast(float) app.height, 1));
        case .DELETE;
            if app.tools.selection_kind != .NONE  tools_delete_selected(*app.tools, *app.the_case);
        case .ESCAPE;
            tools_cancel(*app.tools);
            if app.gesture == .HANDLE_DRAG  app.gesture = .NONE;
    }
}

// The gesture entry points. Real mouse input and --selftest both come through here.
app_mouse_down :: (button: Mouse_Button, x: float, y: float) {
    if app.gesture != .NONE return;
    app.gesture_button = button;
    app.press_x, app.press_y = x, y;
    app.last_x,  app.last_y  = x, y;
    app.gesture_moved = false;
    if button == .LEFT {
        if tools_begin_drag(*app.tools, *app.the_case, mouse_ray(x, y))  app.gesture = .HANDLE_DRAG;
        else                                                            app.gesture = .ORBIT_OR_CLICK;
    } else {
        app.gesture = .PAN;
    }
}

app_mouse_move :: (x: float, y: float) {
    dx := x - app.last_x;
    dy := y - app.last_y;
    if dx == 0 && dy == 0 return;
    app.last_x, app.last_y = x, y;

    if !app.gesture_moved {
        if abs(x - app.press_x) > CLICK_SLOP_PX || abs(y - app.press_y) > CLICK_SLOP_PX  app.gesture_moved = true;
    }
    if app.gesture == {
        case .ORBIT_OR_CLICK;
            if app.gesture_moved  camera_rotate(*app.camera, dx, dy);
        case .PAN;
            camera_pan(*app.camera, dx, dy, cast(float) app.height);
        case .HANDLE_DRAG;
            tools_drag(*app.tools, *app.the_case, app.capsules, mouse_ray(x, y));
    }
}

app_mouse_up :: (button: Mouse_Button, x: float, y: float) {
    if app.gesture == .NONE || button != app.gesture_button return;
    app_mouse_move(x, y);
    if app.gesture == .ORBIT_OR_CLICK && !app.gesture_moved {
        tools_click(*app.tools, *app.the_case, app.capsules, mouse_ray(x, y));
    }
    if app.gesture == .HANDLE_DRAG  tools_end_drag(*app.tools);
    app.gesture = .NONE;
}

update_hover :: () {
    app.hover = .{};
    app.hover_object = .{};
    if !app.mouse_in_view && !selftest.enabled return;
    if app.gesture == .PAN || app.gesture == .HANDLE_DRAG || (app.gesture == .ORBIT_OR_CLICK && app.gesture_moved) return;
    ray := mouse_ray(app.mouse_x, app.mouse_y);
    filter := Pick_Filter.ANY;
    if app.tools.tool == .ADD_STENOSIS  filter = .CORONARY;
    if app.tools.tool == .ADD_GRAFT {
        needs_aorta := !graft_kind_is_in_situ(app.tools.graft_kind) && !app.tools.has_pending_source;
        filter = ifx needs_aorta then .AORTA else .CORONARY;
    }
    app.hover = pick_capsules(ray, app.capsules, filter);
    if app.tools.tool == .SELECT  app.hover_object = pick_case_object(ray, *app.the_case);
}

// ---------------------------------------------------------------------------

rgb :: (r: int, g: int, b: int) -> Vector4 {
    return .{cast(float) r / 255, cast(float) g / 255, cast(float) b / 255, 1};
}

// Deep copy through the Case mutators (they copy strings).
case_copy :: (dst: *Case, src: *Case) {
    case_reset(dst);
    case_set_patient(dst, src.patient);
    for src.stenoses  case_add_stenosis(dst, it);
    for src.grafts    case_add_graft(dst, it);
}
