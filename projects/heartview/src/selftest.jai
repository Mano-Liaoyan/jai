// --selftest: drives the real app end to end, one step every few frames, through the
// same gesture entry points as the mouse (app_mouse_down / move / up, app_key), with
// screen positions computed from the live camera. The window renders throughout.
//
//   heartview --selftest                   run, print PASS/FAIL lines, exit 0 or 1
//   heartview --selftest --keep-open       same, then keep running (for screenshots)
//
// Steps: sample loaded and perfusion as expected (overlay off) -> LIMA to mid LAD by
// clicking -> LAD territory REPERFUSED -> drag the anastomosis handle -> SVG from the
// aorta to mid RCA (with an Esc cancel first), a free RIMA from the aorta to D1 -> add a stenosis through the popup and
// delete it -> select a stenosis by clicking -> rotate and frame -> add a collateral
// with the tool (donor click, Esc, donor and recipient clicks, the flow / grade popup)
// -> callouts for every graft and collateral, not overlapping, here and in a sweep of
// window sizes and UI scales (the fonts rebuilt at each scale), where the home view also
// keeps the heart clear of the title, the Perfusion switch and the legend -> perfusion overlay on
// and off -> export to .build/out.json and reopen: the Case (grafts, collaterals)
// survives -> the left-dominant sample round-trips with its dominance and collateral
// -> reopen .build/out.json for screenshots.

Selftest :: struct {
    enabled:   bool;
    keep_open: bool;
    step:      int;
    wait:      int = 5;      // frames before the first step (let the window settle)
    checks:    int;
    failures:  int;
    done:      bool;
    snapshot:  Case;
    lima_id:   u32;
    collateral_id: u32;
    scene_builds_before: int;
    hold_mouse: bool;   // --keep-open: park the synthetic cursor over a vessel (hover + tooltip)
    bench_start: float64;
    sweep_index: int = -1;   // the callout layout sweep (CALLOUT_SWEEP) while >= 0
    sweep_scale_override: float;
}

selftest: Selftest;

BENCH_FRAMES :: 179;

// Window sizes (physical px) and UI scales the callout layout is checked at.
Sweep_Case :: struct { width, height: float; scale: float; }
CALLOUT_SWEEP :: Sweep_Case.[
    .{1280,  720, 1},   .{1600,  900, 1},   .{1920, 1080, 1},   .{2560, 1440, 1},   .{1024, 640, 1},
    .{1920, 1080, 1.25}, .{2560, 1440, 1.25},
    .{1920, 1080, 1.5},  .{2560, 1440, 1.5},  .{1280,  720, 1.5},
    .{1600,  900, 2},    .{1920, 1080, 2},    .{3840, 2160, 2},    .{1280, 720, 2},   .{640, 480, 2},
];

selftest_update :: () {
    st := *selftest;
    if !st.enabled || st.done return;
    if st.wait > 0 {
        st.wait -= 1;
        return;
    }
    sync_scene();   // checks see the perfusion of the current revision
    if st.sweep_index >= 0 {
        st_callout_sweep();
        return;
    }

    step := st.step;
    st.step += 1;
    st.wait  = 2;   // render a couple of frames between steps
    c := *app.the_case;

    if step == {
      case 0;
        print("[selftest] sample: %, % stenoses, % grafts\n", app.last_import_path, c.stenoses.count, c.grafts.count);
        st_check(app.last_import.ok, "the sample opens");
        st_check(c.stenoses.count == 4 && c.grafts.count == 0, "the sample has 4 stenoses and no grafts");
        st_check(c.patient.family_name == "Test", "patient family name is Test");
        st_perf(.LAD_PROX, .AT_RISK);  st_perf(.LAD_MID, .AT_RISK);  st_perf(.LAD_DIST, .AT_RISK);
        st_perf(.RCA_MID, .AT_RISK);  st_perf(.PDA, .AT_RISK);  st_perf(.CX_DIST, .AT_RISK);
        st_perf(.LM, .NORMAL);      st_perf(.RCA_PROX, .NORMAL);   st_perf(.D1, .AT_RISK);   // D1 leaves the pLAD after its 80% lesion
        st_perf(.OM1, .NORMAL);
        st_check(!ui.show_perfusion && !app.scene_overlay, "the perfusion overlay is off by default");
        st_check(c.collaterals.count == 1 && app.callout_anchors.count == 1, "the sample collateral has a callout anchor");
        // Hover picking at a projected point reports that segment.
        x, y := st_screen(.LAD_MID, 0.5);
        app.mouse_x, app.mouse_y = x, y;
        update_hover();
        st_check(app.hover.hit && app.hover.segment == .LAD_MID, tprint("hover over mid LAD reports Seg 7 (got %)", app.hover.segment));

      case 1;
        // Add graft: LIMA, one click on the mid LAD.
        app_key(cast(Key_Code) #char "3", false);
        tools_set_graft_kind(*app.tools, .LIMA);
        st_check(app.tools.tool == .ADD_GRAFT, "key 3 selects Add graft");
        st_click(.LAD_MID, 0.5);
        st_check(c.grafts.count == 1, "a LIMA click on the mid LAD adds one graft");
        if c.grafts.count == 1 {
            g := c.grafts[0];
            st.lima_id = g.id;
            st_check(g.kind == .LIMA && g.target_segment == .LAD_MID && !g.has_source_point, tprint("graft is LIMA to Mid LAD (got % to %)", g.kind, g.target_segment));
            st_check(abs(g.target_t - 0.5) < 0.08, tprint("anastomosis near t=0.5 (got %)", g.target_t));
        }
        st_check(app.tools.tool == .SELECT && app.tools.selection_kind == .GRAFT, "after adding, Select is active and the graft is selected");

      case 2;
        st_perf(.LAD_MID, .REPERFUSED);  st_perf(.LAD_DIST, .REPERFUSED);  st_perf(.D2, .REPERFUSED);
        st_perf(.LAD_PROX, .AT_RISK);     st_perf(.D1, .AT_RISK);   // sibling of the grafted branch: no help
        st_check(object_mesh(.GRAFT, st.lima_id) != null, "the LIMA has its own mesh (outline and highlight object)");

      case 3;
        // Drag the handle from t=0.5 to t=0.8 along the mid LAD.
        g := case_find_graft(c, st.lima_id);
        if !g { st_check(false, "LIMA graft still exists"); return; }
        x0, y0 := st_screen(.LAD_MID, g.target_t);
        x1, y1 := st_screen(.LAD_MID, 0.8);
        app_mouse_down(.LEFT, x0, y0);
        st_check(app.gesture == .HANDLE_DRAG, "pressing on the graft handle starts a handle drag");
        for i: 1..8 {
            f := cast(float) i / 8;
            app_mouse_move(lerp(x0, x1, f), lerp(y0, y1, f));
        }
        app_mouse_up(.LEFT, x1, y1);
        g = case_find_graft(c, st.lima_id);
        st_check(g && g.target_segment == .LAD_MID && abs(g.target_t - 0.8) < 0.06, tprint("dragged anastomosis to t~0.8 on the same segment (got %)", ifx g then g.target_t else -1));
        st_check(app.gesture == .NONE, "drag ended");

      case 4;
        st_perf(.LAD_MID, .REPERFUSED);  st_perf(.LAD_DIST, .REPERFUSED);
        // SVG: click the aorta, cancel with Esc, then aorta again and the mid RCA.
        app_key(cast(Key_Code) #char "3", false);
        tools_set_graft_kind(*app.tools, .SVG);
        st_click_point(default_graft_source(.SVG));
        st_check(app.tools.has_pending_source, "SVG: clicking the aorta sets the proximal anastomosis");
        app_key(.ESCAPE, false);
        st_check(!app.tools.has_pending_source, "Esc cancels the pending SVG");
        before := c.grafts.count;
        st_click(.RCA_MID, 0.5);
        st_check(c.grafts.count == before && app.tools.feedback.count > 0, "SVG: a coronary click before the aorta adds nothing");
        st_click_point(default_graft_source(.SVG));
        st_click(.RCA_MID, 0.8);
        st_check(c.grafts.count == before + 1, "SVG: aorta then mid RCA adds a graft");
        if c.grafts.count == before + 1 {
            g := c.grafts[c.grafts.count - 1];
            st_check(g.kind == .SVG && g.has_source_point && g.target_segment == .RCA_MID, tprint("graft is SVG with a source point to Mid RCA (got % to %)", g.kind, g.target_segment));
        }

        // Free RIMA: the In situ / Free choice; a free mammary graft starts on the aorta too.
        app_key(cast(Key_Code) #char "3", false);
        tools_set_graft_kind(*app.tools, .RIMA);
        st_check(!tools_graft_needs_aorta(*app.tools), "in situ RIMA: one click on the target");
        tools_set_graft_configuration(*app.tools, .FREE);
        st_check(tools_graft_needs_aorta(*app.tools), "free RIMA: the aorta comes first");
        before = c.grafts.count;
        st_click_point(default_graft_source(.RIMA, .FREE));
        st_click(.D1, 0.6);
        st_check(c.grafts.count == before + 1, "free RIMA: aorta then D1 adds a graft");
        if c.grafts.count == before + 1 {
            g := c.grafts[c.grafts.count - 1];
            st_check(g.kind == .RIMA && g.configuration == .FREE && g.has_source_point && g.target_segment == .D1,
                     tprint("graft is a free RIMA with an aortic source to D1 (got % % to %)", g.kind, g.configuration, g.target_segment));
            st_check(graft_display_name(g) == "Free RIMA", "its callout says Free RIMA");
        }
        tools_set_graft_configuration(*app.tools, .IN_SITU);

      case 5;
        st_perf(.RCA_MID, .REPERFUSED);  st_perf(.RCA_DIST, .REPERFUSED);  st_perf(.PDA, .REPERFUSED);
        // Add stenosis through the popup (opened by the UI this frame), then delete it.
        app_key(cast(Key_Code) #char "2", false);
        st_click(.D2, 0.5);
        st_check(app.tools.has_pending_stenosis && app.tools.pending_stenosis.segment == .D2, "Add stenosis: clicking D2 opens the popup");

      case 6;
        before := c.stenoses.count;
        id := tools_confirm_stenosis(*app.tools, c, 60, 5);
        st_check(c.stenoses.count == before + 1 && id != 0, "OK in the popup adds the stenosis");
        s := case_find_stenosis(c, id);
        st_check(s && s.segment == .D2 && severity_band(s.severity_pct) == .MODERATE, "new stenosis is a moderate D2 lesion");
        st_check(app.tools.selection_kind == .STENOSIS && app.tools.selection_id == id, "the new stenosis is selected");
        app_key(.DELETE, false);
        st_check(c.stenoses.count == before && !case_find_stenosis(c, id), "Delete removes the selected stenosis");

      case 7;
        // Select a stenosis by clicking its marker.
        app_key(cast(Key_Code) #char "1", false);
        target: *Stenosis;
        for * c.stenoses  if it.segment == .LAD_PROX  target = it;
        if target {
            st_click_point(stenosis_position(target));
            st_check(app.tools.selection_kind == .STENOSIS && app.tools.selection_id == target.id, "clicking the pLAD stenosis selects it");
        } else {
            st_check(false, "the sample has a pLAD stenosis");
        }
        // Camera: a drag rotates, F frames again.
        yaw := app.camera.yaw;
        bx, by := ui.view.x + 40, ui.view.y + ui.view.h * 0.5;   // empty background
        app_mouse_down(.LEFT, bx, by);
        app_mouse_move(bx + 60, by);
        app_mouse_up(.LEFT, bx + 60, by);
        st_check(abs(app.camera.yaw - yaw) > 0.1, "a left drag rotates the camera");
        app_key(cast(Key_Code) #char "F", false);
        st_check(abs(app.camera.yaw) < 0.0001, "F frames the heart (anterior view)");

      case 8;
        // Add collateral: donor click, Esc, then donor and recipient clicks.
        app_key(cast(Key_Code) #char "4", false);
        st_check(app.tools.tool == .ADD_COLLATERAL, "key 4 selects Add collateral");
        st_click(.LAD_DIST, 0.4);
        st_check(app.tools.has_pending_donor && app.tools.pending_donor_segment == .LAD_DIST, "the first click sets the donor (LAD dist)");
        app_key(.ESCAPE, false);
        st_check(!app.tools.has_pending_donor && app.tools.tool == .ADD_COLLATERAL, "Esc drops the donor and keeps the tool");
        st_click(.LAD_DIST, 0.4);
        tools_set_dominance(*app.tools, c, .LEFT);
        st_check(!app.tools.has_pending_donor && app.tools.tool == .ADD_COLLATERAL, "a dominance switch drops the pending donor and keeps the tool");
        tools_set_dominance(*app.tools, c, .RIGHT);
        st_click(.LAD_DIST, 0.4);
        st_click(.RCA_MID, 0.4);
        st_check(app.tools.has_pending_collateral, "the recipient click opens the flow / grade popup");
        k := app.tools.pending_collateral;
        st_check(k.from_segment == .LAD_DIST && k.to_segment == .RCA_MID, tprint("donor LAD dist, recipient RCA mid (got % -> %)", k.from_segment, k.to_segment));

      case 9;
        // The popup's Add: antegrade, Rentrop 2.
        before := c.collaterals.count;
        st.collateral_id = tools_confirm_collateral(*app.tools, c, .ANTEGRADE, 2);
        st_check(c.collaterals.count == before + 1 && st.collateral_id != 0, "Add in the popup adds the collateral");
        k := case_find_collateral(c, st.collateral_id);
        st_check(k && k.flow == .ANTEGRADE && k.rentrop_grade == 2, "the collateral is antegrade, Rentrop 2");
        st_check(app.tools.tool == .SELECT && tools_is_selected(*app.tools, .COLLATERAL, st.collateral_id), "after adding, Select is active and the collateral is selected");

      case 10;
        st_perf(.LAD_DIST, .REPERFUSED);   // collaterals don't change perfusion
        st_check(object_mesh(.COLLATERAL, st.collateral_id) != null, "the new collateral has its own mesh");
        st_check(app.callout_anchors.count == c.grafts.count + c.collaterals.count, tprint("a callout anchor per graft and collateral (% for %)", app.callout_anchors.count, c.grafts.count + c.collaterals.count));
        callouts := callout_layout();
        st_check(callouts.count >= 1, tprint("callouts are shown (% visible)", callouts.count));
        overlap := false;
        inside := true;
        v := ui.view;
        for i: 0..callouts.count - 1 {
            a := callouts[i];
            if a.x < v.x || a.y < v.y || a.x + a.size.x > v.x + v.w || a.y + a.size.y > v.y + v.h  inside = false;
            for j: i + 1..callouts.count - 1 {
                b := callouts[j];
                if a.x < b.x + b.size.x && b.x < a.x + a.size.x && a.y < b.y + b.size.y && b.y < a.y + a.size.y  overlap = true;
            }
        }
        st_check(!overlap, "callout boxes don't overlap");
        st_check(inside, "callout boxes stay inside the viewport");
        // The same at other window sizes and scales (st_callout_sweep, next frames).
        st.sweep_scale_override = ui.scale_override;
        st.sweep_index = 0;
        ui.scale_override = CALLOUT_SWEEP[0].scale;
        st.wait = 0;
        // Perfusion overlay on: the coronary mesh is rebuilt with the state colors.
        st.scene_builds_before = app.scene_builds;
        ui.show_perfusion = true;

      case 11;
        st_check(app.scene_overlay && app.scene_builds > st.scene_builds_before, "toggling Perfusion on rebuilds the coronary mesh with the overlay");
        ui.show_perfusion = false;

      case 12;
        st_check(!app.scene_overlay, "toggling Perfusion off removes the overlay");
        // Export, reopen, compare.
        out_path := tprint("%.build/out.json", app.project_dir);
        make_directory_if_it_does_not_exist(tprint("%.build", app.project_dir));
        case_copy(*st.snapshot, c);
        st_check(app_save(out_path), tprint("exported %", out_path));
        st_check(app_open(out_path), "reopened the exported file");
        st_check(cases_equal(*st.snapshot, c), "the reopened Case equals the exported one");
        st_check(c.grafts.count == 3 && c.collaterals.count == 2, tprint("the three grafts and both collaterals survive the round trip (got %, %)", c.grafts.count, c.collaterals.count));
        lima_ok := false;
        for c.grafts  if it.kind == .LIMA && it.target_segment == .LAD_MID && abs(it.target_t - 0.8) < 0.06  lima_ok = true;
        st_check(lima_ok, "the LIMA to mid LAD graft is in the reopened case");
        free_ok := false;
        for c.grafts  if it.kind == .RIMA && it.configuration == .FREE && it.target_segment == .D1  free_ok = true;
        st_check(free_ok, "the free RIMA to D1 is in the reopened case");
        collateral_ok := false;
        for c.collaterals  if it.from_segment == .LAD_DIST && it.to_segment == .RCA_MID && it.flow == .ANTEGRADE && it.rentrop_grade == 2  collateral_ok = true;
        st_check(collateral_ok, "the added collateral is in the reopened case");
        st_check(app.last_import.errors.count == 0 && app.last_import.warnings.count == 0, "reopen has no errors or warnings");

      case 13;
        // The left-dominant sample: dominance and its collateral round-trip too.
        left_path := tprint("%samples/patient_left_dominant.json", app.project_dir);
        st_check(app_open(left_path), "opened the left-dominant sample");
        st_check(c.dominance == .LEFT && c.collaterals.count == 1, tprint("left dominance with one collateral (got %, %)", c.dominance, c.collaterals.count));
        if c.collaterals.count == 1 {
            k := c.collaterals[0];
            st_check(k.from_segment == .CX_DIST && k.to_segment == .LPL2 && k.flow == .ANTEGRADE, "CX dist -> LPL2, antegrade");
        }
        out_left := tprint("%.build/out_left.json", app.project_dir);
        case_copy(*st.snapshot, c);
        st_check(app_save(out_left), tprint("exported %", out_left));
        st_check(app_open(out_left), "reopened the left-dominant export");
        st_check(cases_equal(*st.snapshot, c) && c.dominance == .LEFT, "the left-dominant Case (dominance, collateral) survives the round trip");

      case 14;
        st_check(app.callout_anchors.count == 1, "the left-dominant collateral has a callout anchor");
        st_check(app_open(tprint("%.build/out.json", app.project_dir)), "reopened .build/out.json");

      case 15;
        st_perf(.LAD_MID, .REPERFUSED);  st_perf(.LAD_DIST, .REPERFUSED);  st_perf(.RCA_DIST, .REPERFUSED);
        // Leave the LIMA selected for screenshots.
        for c.grafts  if it.kind == .LIMA  tools_select(*app.tools, .GRAFT, it.id);
        if st.keep_open {
            // Hover the distal LAD: highlighted tube plus its tooltip.
            app.mouse_x, app.mouse_y = st_screen(.LAD_DIST, 0.2);
            st.hold_mouse = true;
            update_hover();
            st_check(app.hover.hit && app.hover.segment == .LAD_DIST, "hover over the distal LAD");
        }

      case 16;
        // Steady-state frame time: the next BENCH_FRAMES frames change nothing.
        st.bench_start = seconds_since_init();
        st.wait = BENCH_FRAMES;

      case 17;
        ms := (seconds_since_init() - st.bench_start) * 1000 / (BENCH_FRAMES + 1);
        print("[selftest] GPU %, % x %, mean frame time over % frames: % ms\n", renderer_device_name(), app.width, app.height,
              BENCH_FRAMES + 1, formatFloat(ms, trailing_width = 2));

      case;
        st.done = true;
        print("[selftest] % checks, % failed: %\n", st.checks, st.failures, ifx st.failures then "SELFTEST FAILED" else "SELFTEST PASSED");
        app.exit_code = ifx st.failures then cast(s32) 1 else 0;
        if !st.keep_open  app.quit = true;
    }
}

#scope_file

// One CALLOUT_SWEEP case per call. A new scale is set first; the fonts are rebuilt at
// the start of the next frame. Then the layout of a window of that size is computed
// (the real window keeps its size; the camera is framed for it, then restored) and
// checked: the home view keeps the heart's projected bounds off the title block, the
// Perfusion switch and the legend pill, in ortho and perspective (where the fit leaves
// room); the callouts don't overlap and stay inside the viewport, and, in a window of
// at least 1280 x 720 logical px, there is a box for every visible anchor.
st_callout_sweep :: () {
    st := *selftest;
    st.wait = 0;
    e := CALLOUT_SWEEP[st.sweep_index];
    if abs(ui.scale - e.scale) > 0.001 {
        ui.scale_override = e.scale;
        return;
    }
    saved := ui;
    saved_camera := app.camera;
    ui_update_layout(e.width, e.height);
    v := ui.view;

    // The home view (F) of this window: the heart clear of the title, the Perfusion
    // switch and the legend, in both projections.
    fit, clear := view_home_fit();
    size := tprint("% x % at % %", e.width, e.height, formatFloat(e.scale * 100, trailing_width = 0), "%");
    if clear {
        title_lo, title_hi := viewport_title_rect();
        legend_lo, legend_hi := legend_rect();
        toggle_lo := Vector2.{perfusion_toggle_left(), viewport_title_top()};
        toggle_hi := Vector2.{v.x + v.w - UI_OVERLAY_INSET * ui.scale, perfusion_toggle_bottom()};
        for perspective: bool.[false, true] {
            app.camera.perspective = perspective;
            camera_frame(*app.camera, app.heart_center, app.heart_radius, fit);
            lo, hi := heart_screen_bounds();
            touches :: (a_lo: Vector2, a_hi: Vector2, b_lo: Vector2, b_hi: Vector2) -> bool {
                return a_lo.x < b_hi.x && b_lo.x < a_hi.x && a_lo.y < b_hi.y && b_lo.y < a_hi.y;
            }
            ok := !touches(lo, hi, title_lo, title_hi) && !touches(lo, hi, legend_lo, legend_hi) && !touches(lo, hi, toggle_lo, toggle_hi) &&
                  lo.x >= v.x && hi.x <= v.x + v.w && lo.y >= v.y && hi.y <= v.y + v.h;
            st_check(ok, tprint("% home view at %: the heart (y % to %) clears the title (to %) and the legend (from %)",
                                ifx perspective then "perspective" else "ortho", size, cast(int) lo.y, cast(int) hi.y, cast(int) title_hi.y, cast(int) legend_lo.y));
        }
        app.camera.perspective = false;
        camera_frame(*app.camera, app.heart_center, app.heart_radius, fit);
    } else {
        print("[selftest] % leaves the heart no room clear of the overlays: home view on the whole viewport\n", size);
    }

    callouts := callout_layout();
    visible := 0;
    for app.callout_anchors {
        p, ok := project_to_window(it.world);
        if ok && in_view(p.x, p.y)  visible += 1;
    }
    overlap, inside := false, true;
    for i: 0..callouts.count - 1 {
        a := callouts[i];
        if a.x < v.x || a.y < v.y || a.x + a.size.x > v.x + v.w || a.y + a.size.y > v.y + v.h  inside = false;
        if a.y < viewport_header_bottom() || a.y + a.size.y > legend_top()  inside = false;
        for j: i + 1..callouts.count - 1 {
            b := callouts[j];
            if a.x < b.x + b.size.x && b.x < a.x + a.size.x && a.y < b.y + b.size.y && b.y < a.y + a.size.y  overlap = true;
        }
    }
    roomy := e.width / e.scale >= 1280 && e.height / e.scale >= 720;
    compact := 0;
    for callouts  if it.compact  compact += 1;
    what := tprint("%: % of % callouts (% collapsed)", size, callouts.count, visible, compact);
    st_check(!overlap && inside && (!roomy || callouts.count == visible),
             tprint("callout layout at %, no overlap, inside the viewport", what));
    ui.top_h, ui.footer_h, ui.left_w, ui.view = saved.top_h, saved.footer_h, saved.left_w, saved.view;
    app.camera = saved_camera;

    st.sweep_index += 1;
    if st.sweep_index >= CALLOUT_SWEEP.count {
        st.sweep_index = -1;
        ui.scale_override = st.sweep_scale_override;   // back to the window's scale next frame
        st.wait = 2;
    }
}

// The window-pixel bounding box of the heart and great vessels (their silhouette samples).
heart_screen_bounds :: () -> lo: Vector2, hi: Vector2 {
    lo := Vector2.{FLOAT32_MAX, FLOAT32_MAX};
    hi := Vector2.{-FLOAT32_MAX, -FLOAT32_MAX};
    for app.silhouette_points {
        p := project_to_window(it);
        lo.x, lo.y = min(lo.x, p.x), min(lo.y, p.y);
        hi.x, hi.y = max(hi.x, p.x), max(hi.y, p.y);
    }
    return lo, hi;
}

st_check :: (ok: bool, what: string) {
    selftest.checks += 1;
    if !ok selftest.failures += 1;
    print("[selftest] % %\n", ifx ok then "PASS" else "FAIL", what);
}

st_perf :: (s: Segment, expected: Perfusion_State) {
    got := app.perf[cast(int) s];
    st_check(got == expected, tprint("% is % (got %)", segment_name(s), expected, got));
}

st_screen_point :: (p: Vector3) -> float, float {
    v := project_to_window(p);
    return v.x, v.y;
}

st_screen :: (s: Segment, t: float) -> float, float {
    p := segment_sample(s, t);
    x, y := st_screen_point(p);
    return x, y;
}

st_click_point :: (p: Vector3) {
    x, y := st_screen_point(p);
    app_mouse_down(.LEFT, x, y);
    app_mouse_up(.LEFT, x, y);
}

st_click :: (s: Segment, t: float) {
    p := segment_sample(s, t);
    st_click_point(p);
}
