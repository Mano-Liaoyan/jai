// --bench [seconds]: a headless-style performance run of the real app. After a short
// warm-up it repeats a scripted mouse session for `seconds` (default 10) and prints
// per-stage CPU times, GPU times and frame-to-frame times, then exits with 0.
//
// The script goes through the same code as the mouse: the synthetic cursor replaces
// the real one in handle_input(), and presses / releases go through app_mouse_down /
// app_mouse_up, so hover picking, the hover tube, rotation, zoom and pan all run as they
// would under a real drag. One cycle (about 6 s at 60 fps); cycles alternate between the
// orthographic and the perspective projection (the first one uses the startup projection):
//   HOVER   90 frames  the cursor sweeps over the heart (picking, hover tube rebuilds)
//   ROTATE 150 frames  left drag, up to ~12 px per frame
//   ZOOM    40 frames  wheel in, then out, with the cursor over the heart
//   PAN     40 frames  right drag
//   EDIT    60 frames  the first stenosis's severity changes every frame, as under a
//                      slider drag, then the first graft's distal anastomosis moves
//                      along its segment, as under a handle drag (each restored after)
//
// Report: for every stage p50 / p95 / p99 / max in ms; per phase the frame-to-frame
// p50 / p99 / max and the number of hitches; the slowest frames with their stage
// breakdown. "frame" is the time between two consecutive presents (what the display
// sees); the stages are the CPU time of each part of the main loop.
//
// A hitch is a frame more than 1.5 refresh intervals after the previous one (25 ms at
// 60 Hz): the display showed the same image for at least two vblanks. A fixed 16.7 ms
// threshold would count vsync-locked FIFO frames, which jitter by a fraction of a
// millisecond around the refresh interval, as slow although none was missed.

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
    GPU;       // GPU span of a frame (timestamp queries); the next nine are its passes (GPU_PASS_NAMES)
    GPU_SCENE;         //   uploads, background, opaque draws (color + G-buffer)
    GPU_XRAY;          //   x-ray ghosts, MSAA resolves
    GPU_REGIONS;       //   region summary for the outlines
    GPU_OUTLINES;      //   outlines, glow
    GPU_SMAA_EDGES;
    GPU_SMAA_WEIGHTS;
    GPU_SMAA_BLEND;    //   render scale > 1 only
    GPU_FINAL;         //   SMAA blending or the downsample into the swapchain
    GPU_OVERLAY;       //   overlay lines, ImGui
    FRAME;     // present-to-present: the time between two consecutive vkQueuePresentKHR
}

#assert cast(int) Bench_Stage.GPU_OVERLAY - cast(int) Bench_Stage.GPU_SCENE + 1 == GPU_PASS_COUNT;

Bench_Phase :: enum u8 { WARMUP; HOVER; ROTATE; ZOOM; PAN; EDIT; }

Bench_Frame :: struct {
    phase: Bench_Phase;
    perspective: bool;   // the camera projection during this frame
    ms: [#run enum_highest_value(Bench_Stage) + 1] float;
    scene_builds: s32;
    hover_builds: s32;
    coronary_builds: s32;   // coronary segment meshes rebuilt
    object_builds: s32;     // stenosis ring / graft / collateral meshes rebuilt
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
    scene_builds_seen, hover_builds_seen, coronary_builds_seen, object_builds_seen: int;
    saved_severity, saved_target_t: float;   // EDIT restores them
    presents_seen:     int;
    last_present_time: float64;
}

bench: Bench;

BENCH_WARMUP_FRAMES :: 30;
BENCH_HITCH_REFRESH_INTERVALS :: 1.5;

// The hitch threshold in ms for the monitor's refresh rate.
bench_hitch_ms :: () -> float {
    hz := ifx pacer.refresh_hz > 1 then pacer.refresh_hz else 60.0;
    return BENCH_HITCH_REFRESH_INTERVALS * 1000 / hz;
}

bench_begin_frame :: () {
    b := *bench;
    if !b.enabled return;
    now := seconds_since_init();
    if b.recording  array_add(*b.frames, b.current);
    b.recording   = b.phase != .WARMUP && !b.done;
    b.last_mark   = now;
    b.current     = .{phase = b.phase, perspective = app.camera.perspective};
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
    for stats.gpu_pass_ms  b.current.ms[cast(int) Bench_Stage.GPU_SCENE + it_index] = it;
    b.current.ms[Bench_Stage.FRAME]   = -1;
    if stats.presents != b.presents_seen {
        if b.presents_seen  b.current.ms[Bench_Stage.FRAME] = cast(float) ((stats.last_present_time - b.last_present_time) * 1000);
        b.presents_seen     = stats.presents;
        b.last_present_time = stats.last_present_time;
    }
    b.current.scene_builds = cast(s32) (app.scene_builds - b.scene_builds_seen);
    b.current.hover_builds = cast(s32) (app.hover_tube_builds - b.hover_builds_seen);
    b.current.coronary_builds = cast(s32) (app.coronary_segment_builds - b.coronary_builds_seen);
    b.current.object_builds   = cast(s32) (app.object_builds - b.object_builds_seen);
    b.scene_builds_seen    = app.scene_builds;
    b.hover_builds_seen    = app.hover_tube_builds;
    b.coronary_builds_seen = app.coronary_segment_builds;
    b.object_builds_seen   = app.object_builds;
}

// Called once per frame from the main loop, after handle_input().
bench_update :: () {
    b := *bench;
    if !b.enabled || b.done return;

    f := b.phase_frame;
    b.phase_frame += 1;

    center := project_to_window(app.heart_center);
    radius := ui.view.h * 0.25;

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
            bench_enter(.ROTATE);
        }

      case .ROTATE;
        // app_mouse_move happens in the next handle_input, as with the real cursor.
        b.cursor_x = b.press_x + 300 * sin(cast(float) f * 0.04);
        b.cursor_y = b.press_y + 60 * sin(cast(float) f * 0.05);
        if f + 1 >= 150 {
            app_mouse_up(.LEFT, b.cursor_x, b.cursor_y);
            b.cursor_x, b.cursor_y = center.x + radius * 0.3, center.y;
            bench_enter(.ZOOM);
        }

      case .ZOOM;
        if f % 2 == 0  app_zoom_at(ifx f < 20 then 1.0 else -1.0, b.cursor_x, b.cursor_y);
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
            bench_enter(.EDIT);
        }

      case .EDIT;
        // The edits go through the Case like the card sliders and the handle drag do.
        c := *app.the_case;
        if f < 30 {
            if c.stenoses.count {
                st := *c.stenoses[0];
                if f == 0  b.saved_severity = st.severity_pct;
                st.severity_pct = severity_quantize(50 + 45 * sin(cast(float) f * 0.4));
                if f == 29  st.severity_pct = b.saved_severity;
                case_touch(c);
            }
        } else if c.grafts.count {
            g := *c.grafts[0];
            if f == 30  b.saved_target_t = g.target_t;
            g.target_t = clamp(b.saved_target_t + 0.25 * sin(cast(float) (f - 30) * 0.2), 0.02, 0.98);
            if f == 59  g.target_t = b.saved_target_t;
            case_touch(c);
        }
        if f + 1 >= 60 {
            if seconds_since_init() - b.start >= b.seconds {
                bench_report();
                b.done = true;
                app.quit = true;
            } else {
                camera_toggle_projection(*app.camera);   // cycles alternate ortho / perspective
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

Summary :: struct { count: int; p50, p95, p99, max: float; hitches: int; }

summarize :: (frames: [] Bench_Frame, stage: Bench_Stage, phase_filter := -1, projection_filter := -1) -> Summary {
    values: [..] float;
    values.allocator = temp;
    for frames {
        if phase_filter >= 0 && cast(int) it.phase != phase_filter continue;
        if projection_filter >= 0 && cast(int) it.perspective != projection_filter continue;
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
    hitch_ms := bench_hitch_ms();
    for values  if it > hitch_ms  s.hitches += 1;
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
    print("[bench] % build, GPU %, % x %, present mode %, paced at % Hz, % frames in % s\n",
          ifx BUILD_DEBUG then "debug" else "release", renderer_device_name(), app.width, app.height,
          stats.present_mode, formatFloat(pacer.refresh_hz * PACE_MARGIN, trailing_width = 1), frames.count, formatFloat(elapsed, trailing_width = 1));
    print("[bench] %x MSAA, render scale %\n", renderer_msaa_samples(), formatFloat(renderer_render_scale(), trailing_width = 2, zero_removal = .NO));

    print("[bench] stage               p50      p95      p99      max   (ms, all frames)\n");
    for stage: enum_values_as_enum(Bench_Stage) {
        s := summarize(frames, stage);
        if !s.count continue;
        print("[bench]   %  % % % %\n", pad(tprint("%", stage), 16), ms(s.p50), ms(s.p95), ms(s.p99), ms(s.max));
    }

    print("[bench] phase            frames    p50      p99      max   hitches   (present-to-present; hitch = > % ms, 1.5 x the % Hz refresh)\n",
          formatFloat(bench_hitch_ms(), trailing_width = 1, zero_removal = .NO), formatFloat(pacer.refresh_hz, trailing_width = 1, zero_removal = .NO));
    for projection: 0..1 {
        name := ifx projection then "persp" else "ortho";
        for phase: enum_values_as_enum(Bench_Phase) {
            if phase == .WARMUP continue;
            s := summarize(frames, .FRAME, cast(int) phase, projection);
            if !s.count continue;
            print("[bench]   % %  %  % % %   %\n", pad(tprint("%", phase), 6), name, pad(tprint("%", s.count), 5),
                  ms(s.p50), ms(s.p99), ms(s.max), s.hitches);
        }
    }
    all := summarize(frames, .FRAME);
    print("[bench]   ALL           %  % % %   %\n", pad(tprint("%", all.count), 5), ms(all.p50), ms(all.p99), ms(all.max), all.hitches);
    for projection: 0..1 {
        g := summarize(frames, .GPU, -1, projection);
        if !g.count continue;
        builder: String_Builder;
        builder.allocator = temp;
        print_to_builder(*builder, "[bench] GPU % p50 / p99 ms: total % / %;", ifx projection then "persp" else "ortho",
                         formatFloat(g.p50, trailing_width = 2, zero_removal = .NO), formatFloat(g.p99, trailing_width = 2, zero_removal = .NO));
        for name, i: GPU_PASS_NAMES {
            s := summarize(frames, cast(Bench_Stage) (cast(int) Bench_Stage.GPU_SCENE + i), -1, projection);
            print_to_builder(*builder, " % % / %", name, formatFloat(s.p50, trailing_width = 2, zero_removal = .NO), formatFloat(s.p99, trailing_width = 2, zero_removal = .NO));
        }
        print("%\n", builder_to_string(*builder,, temp));
    }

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
        if f.coronary_builds  print_to_builder(*builder, " coronary_segment_rebuilds=%", f.coronary_builds);
        if f.object_builds  print_to_builder(*builder, " object_rebuilds=%", f.object_builds);
        print("%\n", builder_to_string(*builder,, temp));
    }

    hover_builds, scene_builds, coronary_builds, object_builds := 0, 0, 0, 0;
    temp_kb := 0.0;
    for frames {
        hover_builds    += it.hover_builds;
        scene_builds    += it.scene_builds;
        coronary_builds += it.coronary_builds;
        object_builds   += it.object_builds;
        temp_kb = max(temp_kb, it.temp_kb);
    }
    print("[bench] hover tube rebuilds %, scene syncs % (coronary segment meshes rebuilt %, finding meshes rebuilt %), swapchain recreations %, temporary storage per frame <= % KB\n",
          hover_builds, scene_builds, coronary_builds, object_builds, stats.swapchain_recreates, formatFloat(temp_kb, trailing_width = 1));
}
