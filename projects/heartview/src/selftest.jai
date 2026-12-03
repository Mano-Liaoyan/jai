// --selftest: drives the real app end to end, one step every few frames, through the
// same gesture entry points as the mouse (app_mouse_down / move / up, app_key), with
// screen positions computed from the live camera. The window renders throughout.
//
//   heartview.exe --selftest               run, print PASS/FAIL lines, exit 0 or 1
//   heartview.exe --selftest --keep-open   same, then keep running (for screenshots)
//
// Steps: sample loaded and perfusion as expected -> LIMA to mid LAD by clicking ->
// LAD territory REPERFUSED -> drag the anastomosis handle -> SVG from the aorta to
// mid RCA (with an Esc cancel first) -> add a stenosis through the popup and
// delete it -> select a stenosis by clicking -> save to .build/out.json -> reopen
// -> the Case (grafts included) survives the round trip.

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
    hold_mouse: bool;   // --keep-open: park the synthetic cursor over a vessel (hover + tooltip)
    bench_start: float64;
}

selftest: Selftest;

BENCH_FRAMES :: 179;

selftest_update :: () {
    st := *selftest;
    if !st.enabled || st.done return;
    if st.wait > 0 {
        st.wait -= 1;
        return;
    }
    sync_scene();   // checks see the perfusion of the current revision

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
        st_perf(.P_LAD, .AT_RISK);  st_perf(.M_LAD, .AT_RISK);  st_perf(.D_LAD, .AT_RISK);
        st_perf(.M_RCA, .AT_RISK);  st_perf(.R_PDA, .AT_RISK);  st_perf(.M_LCX, .AT_RISK);
        st_perf(.LM, .NORMAL);      st_perf(.P_RCA, .NORMAL);   st_perf(.D1, .AT_RISK);   // D1 leaves the pLAD after its 80% lesion
        st_perf(.OM1, .NORMAL);
        // Hover picking at a projected point reports that segment.
        x, y := st_screen(.M_LAD, 0.5);
        app.mouse_x, app.mouse_y = x, y;
        update_hover();
        st_check(app.hover.hit && app.hover.segment == .M_LAD, tprint("hover over mid LAD reports Seg 7 (got %)", app.hover.segment));

      case 1;
        // Add graft: LIMA, one click on the mid LAD.
        app_key(cast(Key_Code) #char "3", false);
        tools_set_graft_kind(*app.tools, .LIMA);
        st_check(app.tools.tool == .ADD_GRAFT, "key 3 selects Add graft");
        st_click(.M_LAD, 0.5);
        st_check(c.grafts.count == 1, "a LIMA click on the mid LAD adds one graft");
        if c.grafts.count == 1 {
            g := c.grafts[0];
            st.lima_id = g.id;
            st_check(g.kind == .LIMA && g.target_segment == .M_LAD && !g.has_source_point, tprint("graft is LIMA to Mid LAD (got % to %)", g.kind, g.target_segment));
            st_check(abs(g.target_t - 0.5) < 0.08, tprint("anastomosis near t=0.5 (got %)", g.target_t));
        }
        st_check(app.tools.tool == .SELECT && app.tools.selection_kind == .GRAFT, "after adding, Select is active and the graft is selected");

      case 2;
        st_perf(.M_LAD, .REPERFUSED);  st_perf(.D_LAD, .REPERFUSED);  st_perf(.D2, .REPERFUSED);
        st_perf(.P_LAD, .AT_RISK);     st_perf(.D1, .AT_RISK);   // sibling of the grafted branch: no help
        st_check(app.has_grafts, "the graft mesh exists");

      case 3;
        // Drag the handle from t=0.5 to t=0.8 along the mid LAD.
        g := case_find_graft(c, st.lima_id);
        if !g { st_check(false, "LIMA graft still exists"); return; }
        x0, y0 := st_screen(.M_LAD, g.target_t);
        x1, y1 := st_screen(.M_LAD, 0.8);
        app_mouse_down(.LEFT, x0, y0);
        st_check(app.gesture == .HANDLE_DRAG, "pressing on the graft handle starts a handle drag");
        for i: 1..8 {
            f := cast(float) i / 8;
            app_mouse_move(lerp(x0, x1, f), lerp(y0, y1, f));
        }
        app_mouse_up(.LEFT, x1, y1);
        g = case_find_graft(c, st.lima_id);
        st_check(g && g.target_segment == .M_LAD && abs(g.target_t - 0.8) < 0.06, tprint("dragged anastomosis to t~0.8 on the same segment (got %)", ifx g then g.target_t else -1));
        st_check(app.gesture == .NONE, "drag ended");

      case 4;
        st_perf(.M_LAD, .REPERFUSED);  st_perf(.D_LAD, .REPERFUSED);
        // SVG: click the aorta, cancel with Esc, then aorta again and the mid RCA.
        app_key(cast(Key_Code) #char "3", false);
        tools_set_graft_kind(*app.tools, .SVG);
        st_click_point(default_graft_source(.SVG));
        st_check(app.tools.has_pending_source, "SVG: clicking the aorta sets the proximal anastomosis");
        app_key(.ESCAPE, false);
        st_check(!app.tools.has_pending_source, "Esc cancels the pending SVG");
        before := c.grafts.count;
        st_click(.M_RCA, 0.5);
        st_check(c.grafts.count == before && app.tools.feedback.count > 0, "SVG: a coronary click before the aorta adds nothing");
        st_click_point(default_graft_source(.SVG));
        st_click(.M_RCA, 0.8);
        st_check(c.grafts.count == before + 1, "SVG: aorta then mid RCA adds a graft");
        if c.grafts.count == before + 1 {
            g := c.grafts[c.grafts.count - 1];
            st_check(g.kind == .SVG && g.has_source_point && g.target_segment == .M_RCA, tprint("graft is SVG with a source point to Mid RCA (got % to %)", g.kind, g.target_segment));
        }

      case 5;
        st_perf(.M_RCA, .REPERFUSED);  st_perf(.D_RCA, .REPERFUSED);  st_perf(.R_PDA, .REPERFUSED);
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
        for * c.stenoses  if it.segment == .P_LAD  target = it;
        if target {
            st_click_point(stenosis_position(target));
            st_check(app.tools.selection_kind == .STENOSIS && app.tools.selection_id == target.id, "clicking the pLAD stenosis selects it");
        } else {
            st_check(false, "the sample has a pLAD stenosis");
        }
        // Camera: a drag orbits, F frames again.
        yaw := app.camera.yaw;
        bx, by := UI_LEFT_WIDTH + 40, UI_TOP_BAR_HEIGHT + 40;   // empty background
        app_mouse_down(.LEFT, bx, by);
        app_mouse_move(bx + 60, by);
        app_mouse_up(.LEFT, bx + 60, by);
        st_check(abs(app.camera.yaw - yaw) > 0.1, "a left drag orbits the camera");
        app_key(cast(Key_Code) #char "F", false);
        st_check(abs(app.camera.yaw) < 0.0001, "F frames the heart (anterior view)");

      case 8;
        // Save, reopen, compare.
        out_path := tprint("%.build/out.json", app.project_dir);
        make_directory_if_it_does_not_exist(tprint("%.build", app.project_dir));
        case_copy(*st.snapshot, c);
        set_path_field(out_path);
        st_check(app_save(path_field_text()), tprint("saved %", out_path));
        st_check(app_open(path_field_text()), "reopened the saved file");
        st_check(cases_equal(*st.snapshot, c), "the reopened Case equals the saved one");
        st_check(c.grafts.count == 2, tprint("both grafts survive the round trip (got %)", c.grafts.count));
        lima_ok := false;
        for c.grafts  if it.kind == .LIMA && it.target_segment == .M_LAD && abs(it.target_t - 0.8) < 0.06  lima_ok = true;
        st_check(lima_ok, "the LIMA to mid LAD graft is in the reopened case");
        st_check(app.last_import.errors.count == 0 && app.last_import.warnings.count == 0, "reopen has no errors or warnings");

      case 9;
        st_perf(.M_LAD, .REPERFUSED);  st_perf(.D_LAD, .REPERFUSED);  st_perf(.D_RCA, .REPERFUSED);
        // Leave the LIMA selected for screenshots.
        for c.grafts  if it.kind == .LIMA  tools_select(*app.tools, .GRAFT, it.id);
        if st.keep_open {
            // Hover the distal LAD: highlighted tube plus the "Seg 8 - Distal LAD" tooltip.
            app.mouse_x, app.mouse_y = st_screen(.D_LAD, 0.35);
            st.hold_mouse = true;
            update_hover();
            st_check(app.hover.hit && app.hover.segment == .D_LAD, "hover over the distal LAD");
        }

      case 10;
        // Steady-state frame time: the next BENCH_FRAMES frames change nothing.
        st.bench_start = seconds_since_init();
        st.wait = BENCH_FRAMES;

      case 11;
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

st_check :: (ok: bool, what: string) {
    selftest.checks += 1;
    if !ok selftest.failures += 1;
    print("[selftest] % %\n", ifx ok then "PASS" else "FAIL", what);
}

st_perf :: (s: Segment, expected: Perfusion_State) {
    got := app.perf[cast(int) s];
    st_check(got == expected, tprint("% is % (got %)", segment_short_name(s), expected, got));
}

st_screen_point :: (p: Vector3) -> float, float {
    view, proj := current_matrices();
    v := world_to_screen(p, cast(float) app.width, cast(float) app.height, view, proj);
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
