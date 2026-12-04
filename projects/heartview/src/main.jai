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
//   heartview.exe [case.json] [--size WxH] [--camera yaw,pitch,distance[,x,y,z][,ortho|persp]] [--font file.ttf] [--ui-scale S] [--render-scale S] [--selftest [--keep-open]] [--bench [seconds]]
// Without a path, samples/patient_3vd.json is opened. --camera sets the initial view
// (degrees, degrees, perspective eye distance in mm, optional pivot, projection; handy
// for screenshots). --font (or HEARTVIEW_FONT) replaces Segoe UI. --ui-scale replaces the
// monitor's DPI scale for the UI (e.g. 1.5 to see 150 %). --render-scale (or
// HEARTVIEW_RENDER_SCALE, 1 to 2) sets the 3D supersampling factor. --selftest drives the tools
// programmatically through the same gesture code as the mouse and exits with 0 / 1.
// --bench runs a scripted hover / rotate / zoom / pan session, in ortho and perspective,
// and prints frame and GPU timings (src/bench.jai).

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
#load "anatomy/collaterals.jai";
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
#load "ui/font_file.jai";
#load "ui/style.jai";
#load "ui/ui.jai";
#load "ui/panels.jai";
#load "ui/popups.jai";
#load "ui/viewport.jai";
#load "ui/file_dialog.jai";
#load "selftest.jai";
#load "bench.jai";

WINDOW_WIDTH  :: 1600;
WINDOW_HEIGHT :: 900;
WINDOW_TITLE  :: "heartview - Research prototype - not for diagnostic use";
DEFAULT_CASE  :: "samples/patient_3vd.json";
CLICK_SLOP_PX :: 4.0;    // a press that moves less than this is a click, not a drag

SOURCE_PROJECT_DIR :: #run path_strip_filename(trim_right(#filepath, "/\\"));   // .../heartview/ at compile time

Gesture :: enum u8 { NONE; ROTATE_OR_CLICK; PAN; HANDLE_DRAG; }
Hover_Tube :: struct { mesh: Mesh_Handle; exists: bool; built: bool; revision: u64; overlay: bool; }
// One stenosis ring, graft or collateral: its own mesh and object id, so each is
// outlined separately and can be highlighted on its own. key: what the mesh was
// built from (stenosis_ring_keys, graft_mesh_key, collateral_mesh_key).
Object_Mesh :: struct { mesh: Mesh_Handle; kind: Selection_Kind; id: u32; object_id: u16; key: u64; }
Callout_Anchor :: struct { kind: Selection_Kind; id: u32; world: Vector3; }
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
    scene_overlay:  bool;   // the coronary mesh carries the perfusion colors

    // GPU meshes. The static ones are built once at startup.
    myocardium:    Mesh_Handle;
    great_vessels: [GREAT_VESSEL_COUNT] Mesh_Handle;   // one outlined object each
    // The coronary tree, one mesh per segment: an edit re-uploads only the segments it changed.
    coronary_tubes: Coronary_Tubes;
    coronary:       [SEGMENT_COUNT] Mesh_Handle;
    has_coronary:   [SEGMENT_COUNT] bool;
    objects:       [..] Object_Mesh;   // stenosis rings, grafts, collaterals of the Case
    callout_anchors: [..] Callout_Anchor;   // graft / collateral midpoints (§6 callouts)
    silhouette_points: [..] Vector3;   // a sparse sample of the heart and great vessels (UI overlays keep clear of it)
    scratch: Mesh_Data;

    // Hover highlight tubes, one per segment, each built the first time that segment is
    // hovered after a Case change (sweeping the cursor over the tree re-hovers the same
    // segments again and again).
    hover_tube_segment: Segment;
    hover_tubes: [SEGMENT_COUNT] Hover_Tube;
    // Counters for --bench: scene syncs, and the meshes they rebuilt.
    scene_builds, hover_tube_builds, coronary_segment_builds, object_builds: int;

    capsules: [..] Capsule;
    heart_center: Vector3;
    heart_radius: float;

    camera: Arcball_Camera;
    tools:  Tool_State;

    // Mouse gesture state (pixels, window client area).
    gesture: Gesture;
    gesture_button: Mouse_Button;
    press_x, press_y: float;
    last_x, last_y:   float;
    gesture_moved:    bool;
    mouse_x, mouse_y: float;
    mouse_in_view:    bool;    // over the 3D viewport, not over ImGui

    hover:         Pick_Hit;     // vessel, aorta, graft or collateral under the mouse
    hover_finding: Object_Hit;   // what a Select click would pick there

    // UI state.
    current_path: string;       // heap: the last opened or exported file
    status_text: string;        // heap
    last_import: Import_Result;
    last_import_path: string;   // heap
    error_text: string;         // heap
    open_error_popup: bool;
    project_dir: string;        // heap, with a trailing slash
}

app: App;

main :: () {
    dpi_init();

    args := command_line_arguments_utf8();
    case_path := "";
    camera_arg := "";
    render_scale: float;   // 0: the renderer's default for the GPU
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
        if it == "--font" && it_index + 1 < args.count { ui.font_override = copy_string(args[it_index + 1]); continue; }
        if it == "--ui-scale" && it_index + 1 < args.count {
            scale, ok, rest := string_to_float(args[it_index + 1]);
            if ok && !rest.count && scale >= 0.5 && scale <= 4  ui.scale_override = scale;
            else  print("--ui-scale wants a number from 0.5 to 4 (got %)\n", args[it_index + 1]);
            continue;
        }
        if it == "--render-scale" && it_index + 1 < args.count {
            scale, ok, rest := string_to_float(args[it_index + 1]);
            if ok && !rest.count && scale >= 1 && scale <= 2  render_scale = scale;
            else  print("--render-scale wants a number from 1 to 2 (got %)\n", args[it_index + 1]);
            continue;
        }
        if it_index > 1 && (args[it_index - 1] == "--camera" || args[it_index - 1] == "--size" || args[it_index - 1] == "--font" || args[it_index - 1] == "--ui-scale" || args[it_index - 1] == "--render-scale") continue;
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

    context.input_handler.window_proc = heartview_window_proc;   // WM_DPICHANGED, then the Input module's
    app.window = create_window(window_w, window_h, WINDOW_TITLE);
    if !app.window {
        fatal_error("Could not create the window.");
    }
    ui.window_dpi = window_dpi(app.window);

    ok, error := renderer_init(app.window, window_w, window_h);
    if !ok {
        fatal_error(tprint("The renderer could not start:\n\n%\n\nheartview needs a Vulkan 1.1 capable GPU and driver.", error));
    }
    if render_scale > 0  renderer_set_render_scale(render_scale);
    print("heartview: renderer on %\n", renderer_device_name());

    // §6: plain #181818 background (the clear color in render_scene), default Render_Style.
    // §6: fonts and theme for the window's DPI scale (or --ui-scale).
    ui_update_fonts_and_style();
    ui_update_layout(cast(float) window_w, cast(float) window_h);

    build_static_scene();
    camera_frame(*app.camera, app.heart_center, app.heart_radius, view_home_fit());
    app_open(case_path);
    if camera_arg.count  apply_camera_arg(camera_arg);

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
        ui_update_fonts_and_style();   // rebuilds only when the UI scale changed (WM_DPICHANGED)
        ui_update_layout(cast(float) w, cast(float) h);
        camera_set_fit(*app.camera, view_home_fit());   // a resize or a new UI scale refits the home view

        now := seconds_since_init();
        dt  := cast(float) (now - last_time);
        last_time = now;
        bench_mark(.EVENTS);

        imgui_new_frame(dt);
        bench_mark(.IMGUI);

        handle_input();
        selftest_update();
        bench_update();
        camera_update(*app.camera, dt);   // damped follow / reset animation, before picking
        bench_mark(.INPUT);
        update_hover();
        bench_mark(.HOVER);

        ui_build();
        bench_mark(.UI);

        sync_scene();
        update_hover_tube();
        bench_mark(.SCENE);
        render_scene();
        if renderer_failure()  fatal_error(tprint("The GPU stopped rendering: %\n\nheartview has to close; unsaved changes are lost.", renderer_failure()));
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
        yaw, pitch := case_home_view(*app.the_case, app.heart_center);
        camera_frame(*app.camera, app.heart_center, app.heart_radius, view_home_fit(), yaw, pitch);
        set_current_path(path);
        set_status("Opened %: %, %, %", path_filename(path), plural(app.the_case.stenoses.count, "stenosis", "stenoses"),
                   plural(app.the_case.grafts.count, "graft", "grafts"), plural(app.the_case.collaterals.count, "collateral", "collaterals"));
    } else {
        set_status("Could not open %; the current case is unchanged.", path_filename(path));
    }
    // Errors and warnings open the report; a plain skip count only links it from the footer.
    if r.errors.count > 0 || r.warnings.count > 0  ui.open_import_report = true;
    print("heartview: open %: %, % errors, % warnings, % skipped\n", path, ifx r.ok then "ok" else "FAILED",
          r.errors.count, r.warnings.count, r.skipped_resources);
    for r.errors   print("  error: %\n", it);
    for r.warnings print("  warning: %\n", it);
    return r.ok;
}

app_save :: (path: string) -> bool {
    ok, error := fhir_export_file(path, *app.the_case);
    if ok {
        set_current_path(path);
        set_status("Exported %", path_filename(path));
    } else {
        show_error("Save failed: %", error);
        set_status("Save failed.");
    }
    print("heartview: save %: %\n", path, ifx ok then "ok" else error);
    return ok;
}

// Open... and Export FHIR: the native file dialogs (never in --selftest / --bench).
app_open_dialog :: () {
    if selftest.enabled || bench.enabled return;
    path := file_dialog_open(app.window, "Open a FHIR R4 JSON Bundle", app.current_path);
    if path.count  app_open(path);
    free(path);
}

app_export_dialog :: () {
    if selftest.enabled || bench.enabled return;
    // Suggest <MRN>.json next to the current file, so a sample is not overwritten by default.
    mrn := app.the_case.patient.mrn;
    name := ifx mrn.count then tprint("%.json", mrn) else "case.json";
    dir := path_strip_filename(app.current_path);
    path := file_dialog_save(app.window, "Export FHIR R4 JSON Bundle", tprint("%1%2", dir, name));
    if path.count  app_save(path);
    free(path);
}

set_current_path :: (path: string) {
    if path.data == app.current_path.data return;
    free(app.current_path);
    app.current_path = copy_string(path);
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

cmdline_kernel32 :: #library,system "kernel32";
cmdline_shell32  :: #library,system "shell32";
GetCommandLineW    :: () -> *u16 #foreign cmdline_kernel32;
CommandLineToArgvW :: (command_line: *u16, arg_count: *s32) -> **u16 #foreign cmdline_shell32;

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

// "yaw,pitch,distance[,x,y,z][,persp|ortho]": degrees, degrees, mm (the perspective eye
// distance; in ortho the same visible size), an optional rotation center in model mm
// (shown at the window center) and the projection. Missing parts keep the framed values.
apply_camera_arg :: (text: string) {
    parts: [..] string;
    parts.allocator = temp;
    for split(text, ",") {
        word := trim(it);
        if word == "persp" || word == "perspective" { camera_set_perspective(*app.camera, true);  continue; }
        if word == "ortho"                          { camera_set_perspective(*app.camera, false); continue; }
        array_add(*parts, word);
    }
    values: [3] float;
    have:   [3] bool;
    for parts {
        if it_index >= 3 break;
        v, ok := string_to_float(it);
        if ok { values[it_index] = v; have[it_index] = true; }
    }
    yaw   := ifx have[0] then values[0] * PI / 180 else app.camera.yaw;
    pitch := ifx have[1] then values[1] * PI / 180 else app.camera.pitch;
    camera_set_yaw_pitch(*app.camera, yaw, pitch);
    if have[2]  camera_set_distance(*app.camera, values[2]);
    if parts.count >= 6 {
        x, ok_x := string_to_float(parts[3]);
        y, ok_y := string_to_float(parts[4]);
        z, ok_z := string_to_float(parts[5]);
        if ok_x && ok_y && ok_z  camera_set_pivot(*app.camera, .{x, y, z});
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

    array_reset_keeping_memory(*app.silhouette_points);
    build_myocardium_mesh(*app.scratch);
    lo := Vector3.{ FLOAT32_MAX,  FLOAT32_MAX,  FLOAT32_MAX};
    hi := Vector3.{-FLOAT32_MAX, -FLOAT32_MAX, -FLOAT32_MAX};
    grow :: (m: *Mesh_Data) #expand {
        for m.vertices {
            if it_index % 16 == 0  array_add(*app.silhouette_points, it.position);
            lo.x = min(lo.x, it.position.x); lo.y = min(lo.y, it.position.y); lo.z = min(lo.z, it.position.z);
            hi.x = max(hi.x, it.position.x); hi.y = max(hi.y, it.position.y); hi.z = max(hi.z, it.position.z);
        }
    }
    grow(*app.scratch);
    app.myocardium = mesh_upload(*app.scratch);

    for * app.great_vessels {
        build_great_vessel_mesh(cast(Great_Vessel) it_index, *app.scratch);
        grow(*app.scratch);
        it.* = mesh_upload(*app.scratch);
    }

    app.heart_center = (lo + hi) * 0.5;
    app.heart_radius = length(hi - lo) * 0.5 * 0.85;   // the box corners are empty space
    print("heartview: static scene built in % ms\n", formatFloat((seconds_since_init() - start) * 1000, trailing_width = 0));
}

// Perfusion, the pick capsules, the coronary meshes and the per-object meshes (stenosis
// rings, grafts, collaterals) follow the Case revision (dominance, findings) and the
// perfusion overlay toggle. Only the meshes whose inputs changed are rebuilt, so
// dragging a slider or a graft handle in a case with hundreds of findings stays
// cheap: the coronary segments the edit reaches and the edited finding (a stenosis
// ring also follows the other lesions on its vessel).
sync_scene :: () {
    if app.scene_built && app.scene_revision == app.the_case.revision && app.scene_overlay == ui.show_perfusion return;
    app.scene_built    = true;
    app.scene_revision = app.the_case.revision;
    app.scene_overlay  = ui.show_perfusion;
    app.scene_builds  += 1;
    c := *app.the_case;

    anatomy_set_dominance(c.dominance);
    collect_pick_capsules(*app.capsules, c);
    tools_validate(*app.tools, c);
    analyze_perfusion(c, *app.perf);

    app.coronary_segment_builds += coronary_tubes_update(*app.coronary_tubes, c, app.perf, perfusion_overlay = ui.show_perfusion);
    for * app.coronary_tubes.segments {
        if it.changed  upload_or_update(*app.coronary[it_index], *app.has_coronary[it_index], *it.mesh);
    }

    // One mesh per finding. A mesh with an unchanged key is kept as it is; a changed
    // one is rebuilt into the same GPU mesh; the meshes of findings that are gone (or
    // now empty, off the dominance) are freed.
    previous: [..] Object_Mesh;
    previous.allocator = temp;
    array_copy(*previous, app.objects);
    array_reset_keeping_memory(*app.objects);
    add_object :: (kind: Selection_Kind, id: u32, index: int, base: int, key: u64, build: Code) #expand {
        object_id := ifx index < OBJECT_PER_KIND then cast(u16) (base + index) else 0;
        old: *Object_Mesh;
        for * previous  if it.kind == kind && it.id == id { old = it; break; }
        if old && old.key == key {
            array_add(*app.objects, .{old.mesh, kind, id, object_id, key});
            old.kind = .NONE;
            return;
        }
        #insert build;
        app.object_builds += 1;
        if app.scratch.indices.count == 0 return;
        h: Mesh_Handle;
        if old {
            h = old.mesh;
            old.kind = .NONE;
            mesh_update(h, *app.scratch);
        } else {
            h = mesh_upload(*app.scratch);
        }
        array_add(*app.objects, .{h, kind, id, object_id, key});
    }
    ring_keys: [..] u64;
    ring_keys.allocator = temp;
    stenosis_ring_keys(c, *ring_keys);
    for c.stenoses {
        add_object(.STENOSIS, it.id, it_index, OBJECT_RING_BASE, ring_keys[it_index], #code build_stenosis_ring_mesh(c, *app.scratch, only_id = it.id));
    }
    for c.grafts {
        add_object(.GRAFT, it.id, it_index, OBJECT_GRAFT_BASE, graft_mesh_key(c, it), #code build_graft_mesh(c, *app.scratch, only_id = it.id));
    }
    for c.collaterals {
        add_object(.COLLATERAL, it.id, it_index, OBJECT_COLLATERAL_BASE, collateral_mesh_key(c, it), #code build_collateral_mesh(c, *app.scratch, only_id = it.id));
    }
    for previous  if it.kind != .NONE  mesh_free(it.mesh);

    // Callout anchors: the midpoint of each graft and collateral of the dominance.
    array_reset_keeping_memory(*app.callout_anchors);
    curve: [..] Vector3;
    curve.allocator = temp;
    for c.grafts {
        if !segment_exists(it.target_segment, c.dominance) continue;
        graft_curve(c, it, 33, *curve);
        if curve.count  array_add(*app.callout_anchors, .{.GRAFT, it.id, curve[curve.count / 2]});
    }
    for c.collaterals {
        collateral_curve(c, it, 33, *curve);
        if curve.count  array_add(*app.callout_anchors, .{.COLLATERAL, it.id, curve[curve.count / 2]});
    }
}

upload_or_update :: (h: *Mesh_Handle, exists: *bool, m: *Mesh_Data) {
    if exists.* {
        mesh_update(h.*, m);
    } else {
        h.* = mesh_upload(m);
        exists.* = true;
    }
}

object_mesh :: (kind: Selection_Kind, id: u32) -> *Object_Mesh {
    for * app.objects  if it.kind == kind && it.id == id  return it;
    return null;
}

// §6 hover: the hovered segment's tube is redrawn slightly larger and outlined cyan.
update_hover_tube :: () {
    s := ifx app.hover.hit && capsule_hit_is_segment(app.hover) then app.hover.segment else .NONE;
    if app.gesture == .HANDLE_DRAG || app.gesture == .PAN || (app.gesture == .ROTATE_OR_CLICK && app.gesture_moved)  s = .NONE;
    if s == .NONE {
        app.hover_tube_segment = .NONE;
        return;
    }
    app.hover_tube_segment = s;
    tube := *app.hover_tubes[cast(int) s];
    if tube.built && tube.revision == app.the_case.revision && tube.overlay == ui.show_perfusion return;
    tube.built    = true;
    tube.revision = app.the_case.revision;
    tube.overlay  = ui.show_perfusion;
    app.hover_tube_builds += 1;

    base := ifx ui.show_perfusion then perfusion_color(app.perf[cast(int) s]) else CORONARY_VESSEL_COLOR;
    build_segment_highlight_mesh(*app.the_case, s, base, *app.scratch);
    upload_or_update(*tube.mesh, *tube.exists, *app.scratch);
}

capsule_hit_is_segment :: (hit: Pick_Hit) -> bool {
    return !hit.is_aorta && hit.graft_id == 0 && hit.collateral_id == 0 && hit.segment != .NONE;
}

// The 3D viewport is ui.view, not the whole window: the camera works in viewport
// pixels with the viewport's aspect, and the projection given to the renderer maps
// that rectangle into the full-window framebuffer (the panels cover the rest).

view_aspect :: () -> float {
    return ui.view.w / max(ui.view.h, 1);
}

// View and projection of the viewport alone (its own NDC).
view_matrices :: () -> view: Matrix4, proj: Matrix4 {
    return camera_view(app.camera), camera_projection(app.camera, view_aspect());
}

// The viewport projection, placed into the window's NDC.
window_projection :: () -> Matrix4 {
    _, proj := view_matrices();
    W := max(cast(float) app.width, 1);
    H := max(cast(float) app.height, 1);
    v := ui.view;
    place := Matrix4_Identity;
    place._11 = v.w / W;
    place._14 = (2 * v.x + v.w) / W - 1;
    place._22 = v.h / H;
    place._24 = 1 - (2 * v.y + v.h) / H;
    return place * proj;
}

// Window pixel -> world ray through it.
mouse_ray :: (x: float, y: float) -> Ray {
    view, proj := view_matrices();
    return screen_to_ray(x - ui.view.x, y - ui.view.y, ui.view.w, ui.view.h, view, proj);
}

// World point -> window pixel. visible is false behind the camera.
project_to_window :: (p: Vector3) -> Vector2, visible: bool {
    view, proj := view_matrices();
    q, visible := world_to_screen(p, ui.view.w, ui.view.h, view, proj);
    return q + Vector2.{ui.view.x, ui.view.y}, visible;
}

in_view :: (x: float, y: float) -> bool {
    v := ui.view;
    return x >= v.x && y >= v.y && x < v.x + v.w && y < v.y + v.h;
}

render_scene :: () {
    fv: Frame_View;
    fv.view       = camera_view(app.camera);
    fv.proj       = window_projection();
    fv.camera_pos = camera_eye(app.camera);
    fv.light_dir  = camera_light_dir(app.camera);
    fv.viewport   = .{ui.view.x, ui.view.y, ui.view.w, ui.view.h};   // only the 3D viewport is rendered

    if !begin_frame(fv, rgb(0x18, 0x18, 0x18)) {   // §6 background
        sleep_milliseconds(10);   // minimized
        return;
    }

    // §6 look: opaque myocardium; vessels, rings, grafts and collaterals as XRAY so the
    // posterior ones show through it. Object ids: one per outlined object.
    WHITE :: Vector4.{1, 1, 1, 1};
    draw_mesh(app.myocardium, Matrix4_Identity, WHITE, .OPAQUE, OBJECT_MYOCARDIUM);
    for app.great_vessels  draw_mesh(it, Matrix4_Identity, WHITE, .OPAQUE, cast(u16) (OBJECT_GREAT_VESSELS + it_index));
    for app.coronary  if app.has_coronary[it_index]  draw_mesh(it, Matrix4_Identity, WHITE, .XRAY, OBJECT_CORONARY);
    for app.objects  draw_mesh(it.mesh, Matrix4_Identity, WHITE, .XRAY, it.object_id);

    // Highlights: the selection glows; the hovered finding (3D, card or callout) and the
    // hovered segment get a cyan outline.
    ts := *app.tools;
    selected := object_mesh(ts.selection_kind, ts.selection_id);
    if selected  highlight_object(selected.object_id, LOOK_HIGHLIGHT_CYAN, glow = true);
    hovered_kind, hovered_id := app.hover_finding.kind, app.hover_finding.id;
    if ui.hover_card.kind != .NONE  hovered_kind, hovered_id = ui.hover_card.kind, ui.hover_card.id;
    if app.hover.graft_id       hovered_kind, hovered_id = Selection_Kind.GRAFT, app.hover.graft_id;
    if app.hover.collateral_id  hovered_kind, hovered_id = Selection_Kind.COLLATERAL, app.hover.collateral_id;
    hovered := object_mesh(hovered_kind, hovered_id);
    if hovered && hovered != selected  highlight_object(hovered.object_id, LOOK_HIGHLIGHT_CYAN, glow = false);
    if app.hover_tube_segment != .NONE && app.hover_tubes[cast(int) app.hover_tube_segment].exists && app.hover_finding.kind == .NONE {
        draw_mesh(app.hover_tubes[cast(int) app.hover_tube_segment].mesh, Matrix4_Identity, WHITE, .XRAY, OBJECT_HOVER);
        highlight_object(OBJECT_HOVER, LOOK_HIGHLIGHT_CYAN, glow = false);
    }

    draw_overlay_lines();
    end_frame();
}

// Object ids for draw_mesh / highlight_object (src/render/render.jai header).
OBJECT_MYOCARDIUM       :: 1;
OBJECT_CORONARY         :: 3;
OBJECT_HOVER            :: 5;
OBJECT_GREAT_VESSELS    :: 10;     // 10 .. 10 + GREAT_VESSEL_COUNT - 1, one per Great_Vessel
OBJECT_RING_BASE        :: 100;    // + index in Case.stenoses
OBJECT_GRAFT_BASE       :: 1100;   // + index in Case.grafts
OBJECT_COLLATERAL_BASE  :: 2100;   // + index in Case.collaterals
OBJECT_PER_KIND         :: 1000;   // more than this share automatic ids (no highlight)
LOOK_HIGHLIGHT_CYAN     :: Vector4.{0.35, 0.90, 1.00, 1};   // brighter than the #19c3d3 graft fill

// Pending tool clicks, drawn on top: the SVG/RADIAL proximal anastomosis and the
// collateral donor point, each with a rubber band toward the cursor.
draw_overlay_lines :: () {
    ts := *app.tools;
    p: Vector3;
    if ts.tool == .ADD_GRAFT && ts.has_pending_source            p = ts.pending_source;
    else if ts.tool == .ADD_COLLATERAL && ts.has_pending_donor   p = ts.pending_donor_point;
    else return;

    _, right, up := camera_basis(app.camera);
    lines: [..] Vector3;
    lines.allocator = temp;
    SIDES :: 32;
    radius := 3.0;
    for i: 0..SIDES - 1 {
        a0 := cast(float) i       / SIDES * TAU;
        a1 := cast(float) (i + 1) / SIDES * TAU;
        array_add(*lines, p + (right * cos(a0) + up * sin(a0)) * radius);
        array_add(*lines, p + (right * cos(a1) + up * sin(a1)) * radius);
    }
    array_add(*lines, p - right * 5, p + right * 5, p - up * 5, p + up * 5);
    if app.mouse_in_view {
        ray := mouse_ray(app.mouse_x, app.mouse_y);
        forward := camera_basis(app.camera);
        denom := dot(ray.dir, forward);
        if denom > 0.0001 {
            d := dot(p - ray.origin, forward) / denom;
            array_add(*lines, p, ray.origin + ray.dir * d);
        }
    }
    draw_lines(lines, GRAFT_COLOR);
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
    inside := in_view(app.mouse_x, app.mouse_y);
    app.mouse_in_view = (inside && !ui_mouse) || synthetic;

    for events_this_frame {
        if it.type == .QUIT  app.quit = true;

        if it.type == .MOUSE_WHEEL && !ui_mouse && inside {
            typical := ifx it.typical_wheel_delta then it.typical_wheel_delta else 120;
            app_zoom_at(cast(float) it.wheel_delta / cast(float) typical, app.mouse_x, app.mouse_y);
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
        if key == cast(Key_Code) #char "S"  app_export_dialog();
        if key == cast(Key_Code) #char "O"  app_open_dialog();
        return;
    }
    if key == {
        case cast(Key_Code) #char "1"; tools_set_tool(*app.tools, .SELECT);
        case cast(Key_Code) #char "2"; tools_set_tool(*app.tools, .ADD_STENOSIS);
        case cast(Key_Code) #char "3"; tools_set_tool(*app.tools, .ADD_GRAFT);
        case cast(Key_Code) #char "4"; tools_set_tool(*app.tools, .ADD_COLLATERAL);
        case cast(Key_Code) #char "P";
            camera_toggle_projection(*app.camera);
        case cast(Key_Code) #char "F";
            camera_frame(*app.camera, app.heart_center, app.heart_radius, view_home_fit());
        case .DELETE;
            if app.tools.selection_kind != .NONE  tools_delete_selected(*app.tools, *app.the_case);
        case .ESCAPE;
            tools_cancel(*app.tools);
            if app.gesture == .HANDLE_DRAG  app.gesture = .NONE;
    }
}

// Wheel zoom toward the cursor (window pixels).
app_zoom_at :: (steps: float, x: float, y: float) {
    camera_zoom_at(*app.camera, steps, x - ui.view.x, y - ui.view.y, ui.view.w, ui.view.h);
}

// The gesture entry points, in window pixels. Real mouse input and --selftest both
// come through here.
app_mouse_down :: (button: Mouse_Button, x: float, y: float) {
    if app.gesture != .NONE return;
    app.gesture_button = button;
    app.press_x, app.press_y = x, y;
    app.last_x,  app.last_y  = x, y;
    app.gesture_moved = false;
    if button == .LEFT {
        if tools_begin_drag(*app.tools, *app.the_case, mouse_ray(x, y))  app.gesture = .HANDLE_DRAG;
        else                                                            app.gesture = .ROTATE_OR_CLICK;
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
    v := ui.view;
    if app.gesture == {
        case .ROTATE_OR_CLICK;
            if app.gesture_moved {
                if !app.camera.dragging  camera_drag_begin(*app.camera, app.press_x - v.x, app.press_y - v.y, v.w, v.h);
                camera_drag_to(*app.camera, x - v.x, y - v.y);
            }
        case .PAN;
            camera_pan(*app.camera, dx, dy, v.h);
        case .HANDLE_DRAG;
            tools_drag(*app.tools, *app.the_case, app.capsules, mouse_ray(x, y));
    }
}

app_mouse_up :: (button: Mouse_Button, x: float, y: float) {
    if app.gesture == .NONE || button != app.gesture_button return;
    app_mouse_move(x, y);
    if app.gesture == .ROTATE_OR_CLICK && !app.gesture_moved {
        tools_click(*app.tools, *app.the_case, app.capsules, mouse_ray(x, y));
        camera_check_double_click(x, y);
    }
    if app.gesture == .ROTATE_OR_CLICK  camera_drag_end(*app.camera);
    if app.gesture == .HANDLE_DRAG  tools_end_drag(*app.tools);
    app.gesture = .NONE;
}

// §7: a double-click on empty space (no vessel, marker or heart under the cursor)
// animates the camera back to the anterior home view.
DOUBLE_CLICK_SECONDS :: 0.4;
DOUBLE_CLICK_SLOP_PX :: 6.0;
last_click: struct { time: float64 = -100; x, y: float; empty: bool; };

camera_check_double_click :: (x: float, y: float) {
    ray := mouse_ray(x, y);
    hit_sphere := ray_sphere(ray, app.heart_center, app.heart_radius * 0.8);
    empty := !hit_sphere && !pick_capsules(ray, app.capsules).hit && pick_case_object(ray, *app.the_case).kind == .NONE;
    now := seconds_since_init();
    double := empty && last_click.empty && now - last_click.time < DOUBLE_CLICK_SECONDS &&
              abs(x - last_click.x) < DOUBLE_CLICK_SLOP_PX && abs(y - last_click.y) < DOUBLE_CLICK_SLOP_PX;
    if double {
        camera_reset(*app.camera, app.heart_center, app.heart_radius, view_home_fit());
        last_click.time = -100;   // a third click starts over
        return;
    }
    last_click = .{now, x, y, empty};
}

update_hover :: () {
    app.hover = .{};
    app.hover_finding = .{};
    if !app.mouse_in_view && !selftest.enabled return;
    if app.gesture == .PAN || app.gesture == .HANDLE_DRAG || (app.gesture == .ROTATE_OR_CLICK && app.gesture_moved) return;
    ray := mouse_ray(app.mouse_x, app.mouse_y);
    filter := Pick_Filter.ANY;
    if app.tools.tool == .ADD_STENOSIS || app.tools.tool == .ADD_COLLATERAL  filter = .CORONARY;
    if app.tools.tool == .ADD_GRAFT {
        filter = ifx tools_graft_needs_aorta(*app.tools) then .AORTA else .CORONARY;
    }
    app.hover = pick_capsules(ray, app.capsules, filter);
    if app.tools.tool == .SELECT  app.hover_finding = pick_selectable(ray, *app.the_case, app.capsules);
}

// ---------------------------------------------------------------------------

rgb :: (r: int, g: int, b: int) -> Vector4 {
    return .{cast(float) r / 255, cast(float) g / 255, cast(float) b / 255, 1};
}

// Deep copy through the Case mutators (they copy strings).
case_copy :: (dst: *Case, src: *Case) {
    case_reset(dst);
    case_set_patient(dst, src.patient);
    case_set_dominance(dst, src.dominance);
    for src.stenoses     case_add_stenosis(dst, it);
    for src.grafts       case_add_graft(dst, it);
    for src.collaterals  case_add_collateral(dst, it);
}

// ---------------------------------------------------------------------------
// Per-monitor DPI (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2). Window sizes are physical pixels; the UI scale follows the
// DPI of the monitor the window is on. Moving to a monitor with another DPI sends
// WM_DPICHANGED: the window takes the size Windows suggests for the new DPI, and the
// next frame rebuilds the UI fonts at the new scale (ui_update_fonts_and_style); the
// renderer picks the DPI up when it recreates the swapchain for the new size.

dpi_init :: () {
    if !SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)  SetProcessDPIAware();
}

window_dpi :: (window: HWND) -> u32 {
    dpi := GetDpiForWindow(window);
    return ifx dpi > 0 then dpi else 96;
}

heartview_window_proc :: (hwnd: HWND, message: u32, wParam: WPARAM, lParam: LPARAM) -> s64 #c_call {
    if message == WM_DPICHANGED {
        if hwnd == app.window  ui.window_dpi = cast(u32) (wParam & 0xFFFF);
        rect := cast(*RECT) lParam;   // the suggested window rectangle at the new DPI
        SetWindowPos(hwnd, null, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    return MyWindowProc(hwnd, message, wParam, lParam);
}

#scope_file

dpi_user32 :: #library,system "user32";
SetProcessDpiAwarenessContext :: (value: DPI_AWARENESS_CONTEXT) -> BOOL #foreign dpi_user32;
GetDpiForWindow :: (hwnd: HWND) -> u32 #foreign dpi_user32;
