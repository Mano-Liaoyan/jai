// --bench [seconds]: a headless-style performance run of the real app. After a short
// warm-up it repeats a scripted mouse session for `seconds` (default 10) and prints
// per-stage CPU times, GPU times and frame-to-frame times, then exits with 0.
//
// The script goes through the same code as the mouse: the synthetic cursor replaces
// the real one in handle_input(), and presses / releases go through app_mouse_down /
// app_mouse_up, so hover picking, the hover tube, orbit, zoom and pan all run as they
// would under a real drag. One cycle (about 5 s at 60 fps):
//   HOVER  90 frames  the cursor sweeps over the heart (picking, hover tube rebuilds)
//   ORBIT 150 frames  left drag, up to ~12 px per frame
//   ZOOM   40 frames  wheel in, then out, with the cursor over the heart
//   PAN    40 frames  right drag
//
// Report: for every stage p50 / p95 / p99 / max in ms; per phase the frame-to-frame
// p50 / p99 / max and the number of frames over 16.7 ms; the slowest frames with their
// stage breakdown. "frame" is the time between two consecutive presents (what the
// display sees); the stages are the CPU time of each part of the main loop.

Bench_Stage :: enum u8 {
    PACE;      // pace_frame: sleeping to hold the frame cap
    EVENTS;    // update_window_events, resizes
    IMGUI;     // imgui_new_frame
    INPUT;     // handle_input, the selftest / bench drivers
    HOVER;     // update_hover (ray picking)
    UI;        // ui_build
    SCENE;     // sync_scene, update_hover_tube (mesh rebuilds)
    RENDER;    // render_scene, all of it (the next five are parts of it)
    FENCE;     //   waiting for the frame slot's fence
    ACQUIRE;   //   vkAcquireNextImageKHR (+ swapchain recreation)
    RECORD;    //   uploads, ImGui.Render, command recording
    SUBMIT;    //   vkQueueSubmit
    PRESENT;   //   vkQueuePresentKHR
    TEMP;      // reset_temporary_storage
    GPU;       // GPU span of a frame (timestamp queries)
    FRAME;     // present-to-present: the time between two consecutive vkQueuePresentKHR
}

Bench_Phase :: enum u8 { WARMUP; HOVER; ORBIT; ZOOM; PAN; }

Bench_Frame :: struct {
    phase: Bench_Phase;
    ms: [#run enum_highest_value(Bench_Stage) + 1] float;
    scene_builds: s32;
    hover_builds: s32;
    temp_kb: float;
}

Bench :: struct {
    enabled: bool;
    seconds := 10.0;
    done:    bool;

    phase:       Bench_Phase;
    phase_frame: int;
    start:       float64;
    cursor_x, cursor_y: float;
    press_x, press_y:   float;

    frames:      [..] Bench_Frame;
    current:     Bench_Frame;
    last_mark:   float64;
    recording:   bool;
    scene_builds_seen, hover_builds_seen: int;
    presents_seen:     int;
    last_present_time: float64;
}

bench: Bench;

BENCH_WARMUP_FRAMES :: 30;
BENCH_SLOW_MS       :: 16.7;

bench_begin_frame :: () {
    b := *bench;
    if !b.enabled return;
    now := seconds_since_init();
    if b.recording  array_add(*b.frames, b.current);
    b.recording   = b.phase != .WARMUP && !b.done;
    b.last_mark   = now;
    b.current     = .{phase = b.phase};
}

// Charges the time since the previous mark to `stage`.
bench_mark :: (stage: Bench_Stage) {
    b := *bench;
    if !b.enabled return;
    now := seconds_since_init();
    b.current.ms[stage] += cast(float) ((now - b.last_mark) * 1000);
    b.last_mark = now;
}

bench_end_frame :: () {
    b := *bench;
    if !b.enabled return;
    bench_mark(.TEMP);
    stats := renderer_frame_stats();
    b.current.ms[Bench_Stage.FENCE]   = stats.fence_wait_ms;
    b.current.ms[Bench_Stage.ACQUIRE] = stats.acquire_ms;
    b.current.ms[Bench_Stage.RECORD]  = stats.record_ms;
    b.current.ms[Bench_Stage.SUBMIT]  = stats.submit_ms;
    b.current.ms[Bench_Stage.PRESENT] = stats.present_ms;
    b.current.ms[Bench_Stage.GPU]     = stats.gpu_ms;
    b.current.ms[Bench_Stage.FRAME]   = -1;
    if stats.presents != b.presents_seen {
        if b.presents_seen  b.current.ms[Bench_Stage.FRAME] = cast(float) ((stats.last_present_time - b.last_present_time) * 1000);
        b.presents_seen     = stats.presents;
        b.last_present_time = stats.last_present_time;
    }
    b.current.scene_builds = cast(s32) (app.scene_builds - b.scene_builds_seen);
    b.current.hover_builds = cast(s32) (app.hover_tube_builds - b.hover_builds_seen);
    b.scene_builds_seen = app.scene_builds;
    b.hover_builds_seen = app.hover_tube_builds;
}

// Called once per frame from the main loop, after handle_input().
bench_update :: () {
    b := *bench;
    if !b.enabled || b.done return;

    f := b.phase_frame;
    b.phase_frame += 1;

    view, proj := current_matrices();
    center := world_to_screen(app.heart_center, cast(float) app.width, cast(float) app.height, view, proj);
    radius := cast(float) app.height * 0.22;

    if b.phase == {
      case .WARMUP;
        b.cursor_x, b.cursor_y = center.x, center.y;
        if f + 1 >= BENCH_WARMUP_FRAMES {
            b.start = seconds_since_init();
            bench_enter(.HOVER);
        }

      case .HOVER;
        b.cursor_x = center.x + radius * sin(cast(float) f * 0.07);
        b.cursor_y = center.y + radius * 0.8 * sin(cast(float) f * 0.11);
        if f + 1 >= 90 {
            app_mouse_down(.LEFT, b.cursor_x, b.cursor_y);
            b.press_x, b.press_y = b.cursor_x, b.cursor_y;
            bench_enter(.ORBIT);
        }

      case .ORBIT;
        // app_mouse_move happens in the next handle_input, as with the real cursor.
        b.cursor_x = b.press_x + 300 * sin(cast(float) f * 0.04);
        b.cursor_y = b.press_y + 60 * sin(cast(float) f * 0.05);
        if f + 1 >= 150 {
            app_mouse_up(.LEFT, b.cursor_x, b.cursor_y);
            b.cursor_x, b.cursor_y = center.x + radius * 0.3, center.y;
            bench_enter(.ZOOM);
        }

      case .ZOOM;
        if f % 2 == 0  camera_zoom(*app.camera, ifx f < 20 then 1.0 else -1.0);
        if f + 1 >= 40 {
            app_mouse_down(.RIGHT, b.cursor_x, b.cursor_y);
            b.press_x, b.press_y = b.cursor_x, b.cursor_y;
            bench_enter(.PAN);
        }

      case .PAN;
        b.cursor_x = b.press_x + 120 * sin(cast(float) f * 0.157);
        b.cursor_y = b.press_y + 40 * sin(cast(float) f * 0.1);
        if f + 1 >= 40 {
            app_mouse_up(.RIGHT, b.press_x, b.press_y);
            if seconds_since_init() - b.start >= b.seconds {
                bench_report();
                b.done = true;
                app.quit = true;
            } else {
                bench_enter(.HOVER);
            }
        }
    }
    app.mouse_x, app.mouse_y = b.cursor_x, b.cursor_y;
}

#scope_file

#import "Sort";

bench_enter :: (phase: Bench_Phase) {
    bench.phase = phase;
    bench.phase_frame = 0;
}

Summary :: struct { count: int; p50, p95, p99, max: float; slow: int; }

summarize :: (frames: [] Bench_Frame, stage: Bench_Stage, phase_filter := -1) -> Summary {
    values: [..] float;
    values.allocator = temp;
    for frames {
        if phase_filter >= 0 && cast(int) it.phase != phase_filter continue;
        v := it.ms[stage];
        if v < 0 continue;   // unknown (GPU time before the first readback)
        array_add(*values, v);
    }
    s: Summary;
    s.count = values.count;
    if !values.count return s;
    quick_sort(values, (a: float, b: float) -> s64 { return ifx a < b then -1 else ifx a > b then 1 else 0; });
    pick :: (p: float) -> float #expand { return values[min(values.count - 1, cast(int) (p * values.count))]; }
    s.p50 = pick(0.50);
    s.p95 = pick(0.95);
    s.p99 = pick(0.99);
    s.max = values[values.count - 1];
    for values  if it > BENCH_SLOW_MS  s.slow += 1;
    return s;
}

pad :: (text: string, width: int) -> string {
    if text.count >= width return text;
    spaces := "                                ";
    return tprint("%1%2", text, slice(spaces, 0, width - text.count));
}

ms :: (v: float) -> string { return tprint("%", formatFloat(v, width = 7, trailing_width = 2, zero_removal = .NO)); }

bench_report :: () {
    frames := bench.frames;
    elapsed := seconds_since_init() - bench.start;
    stats := renderer_frame_stats();
    print("[bench] % build, GPU %, % x %, present mode %, % frames in % s\n",
          ifx BUILD_DEBUG then "debug" else "release", renderer_device_name(), app.width, app.height,
          stats.present_mode, formatFloat(pacer.refresh_hz * PACE_MARGIN, trailing_width = 1), frames.count, formatFloat(elapsed, trailing_width = 1));

    print("[bench] stage        p50      p95      p99      max   (ms, all frames)\n");
    for stage: enum_values_as_enum(Bench_Stage) {
        s := summarize(frames, stage);
        if !s.count continue;
        print("[bench]   %  % % % %\n", pad(tprint("%", stage), 8), ms(s.p50), ms(s.p95), ms(s.p99), ms(s.max));
    }

    print("[bench] phase      frames    p50      p99      max   >16.7 ms   (present-to-present)\n");
    for phase: enum_values_as_enum(Bench_Phase) {
        if phase == .WARMUP continue;
        s := summarize(frames, .FRAME, cast(int) phase);
        print("[bench]   %  %  % % %   %\n", pad(tprint("%", phase), 6), pad(tprint("%", s.count), 5),
              ms(s.p50), ms(s.p99), ms(s.max), s.slow);
    }
    all := summarize(frames, .FRAME);
    print("[bench]   ALL     %  % % %   %\n", all.count, ms(all.p50), ms(all.p99), ms(all.max), all.slow);

    // The slowest frames, with where the time went.
    order: [..] int;
    order.allocator = temp;
    for frames  array_add(*order, it_index);
    quick_sort(order, (a: int, b: int) -> s64 {
        fa := bench.frames[a].ms[Bench_Stage.FRAME];
        fb := bench.frames[b].ms[Bench_Stage.FRAME];
        return ifx fa > fb then -1 else ifx fa < fb then 1 else 0;
    });
    print("[bench] slowest frames (ms):\n");
    for i: 0..min(order.count, 8) - 1 {
        f := frames[order[i]];
        builder: String_Builder;
        builder.allocator = temp;
        print_to_builder(*builder, "[bench]   #% % frame %:", order[i], f.phase, formatFloat(f.ms[Bench_Stage.FRAME], trailing_width = 1));
        for stage: enum_values_as_enum(Bench_Stage) {
            if stage == .FRAME continue;
            v := f.ms[stage];
            if v >= 0.5  print_to_builder(*builder, " %=%", to_lower_copy(tprint("%", stage),, temp), formatFloat(v, trailing_width = 1));
        }
        if f.scene_builds  print_to_builder(*builder, " scene_rebuilds=%", f.scene_builds);
        if f.hover_builds  print_to_builder(*builder, " hover_tube_rebuilds=%", f.hover_builds);
        print("%\n", builder_to_string(*builder,, temp));
    }

    hover_builds, scene_builds := 0, 0;
    temp_kb := 0.0;
    for frames { hover_builds += it.hover_builds; scene_builds += it.scene_builds; temp_kb = max(temp_kb, it.temp_kb); }
    print("[bench] hover tube rebuilds %, scene rebuilds %, swapchain recreations %, temporary storage per frame <= % KB\n",
          hover_builds, scene_builds, stats.swapchain_recreates, formatFloat(temp_kb, trailing_width = 1));
}
