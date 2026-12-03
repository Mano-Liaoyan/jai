// Tests for src/analysis/perfusion.jai: the §5 rule.

tests_perfusion :: () {
    test_healthy();
    test_ancestor_stenosis();
    test_threshold();
    test_graft_past_stenosis();
    test_graft_before_stenosis();
    test_sibling_graft();
    test_stenosis_after_graft();
    test_same_position();
    test_branch_point_on_parent();
    test_graft_without_stenosis();
    test_unbuilt_segments();
}

#scope_file

run :: (c: *Case) -> [SEGMENT_COUNT] Perfusion_State {
    out: [SEGMENT_COUNT] Perfusion_State;
    for * out  it.* = .REPERFUSED;   // must be overwritten
    analyze_perfusion(c, *out);
    return out;
}

state :: (p: [SEGMENT_COUNT] Perfusion_State, s: Segment) -> Perfusion_State {
    return p[cast(int) s];
}

test_healthy :: () {
    c: Case;
    defer case_reset(*c);
    p := run(*c);
    all_normal := true;
    for p  if it != .NORMAL  all_normal = false;
    check(all_normal, "no findings -> all NORMAL");
}

test_ancestor_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.5, severity_pct = 80});
    p := run(*c);
    check(state(p, .P_LAD) == .AT_RISK, "stenosed segment itself is AT_RISK");
    check(state(p, .M_LAD) == .AT_RISK, "descendant mLAD AT_RISK");
    check(state(p, .D_LAD) == .AT_RISK, "descendant dLAD AT_RISK");
    check(state(p, .D1) == .AT_RISK,    "descendant D1 AT_RISK");
    check(state(p, .D2) == .AT_RISK,    "descendant D2 AT_RISK");
    check(state(p, .LM) == .NORMAL,     "ancestor LM stays NORMAL");
    check(state(p, .P_LCX) == .NORMAL,  "sibling pLCx stays NORMAL");
    check(state(p, .RAMUS) == .NORMAL,  "sibling ramus stays NORMAL");
    check(state(p, .OM1) == .NORMAL,    "LCx branches stay NORMAL");
    check(state(p, .P_RCA) == .NORMAL,  "other tree stays NORMAL");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LM, t = 0.5, severity_pct = 90});
    p = run(*c);
    for s: Segment.[.LM, .P_LAD, .M_LAD, .D_LAD, .D1, .D2, .RAMUS, .P_LCX, .OM1, .M_LCX, .OM2] {
        check(state(p, s) == .AT_RISK, tprint("LM disease puts % AT_RISK", segment_short_name(s)));
    }
    check(state(p, .R_PDA) == .NORMAL, "LM disease spares the RCA");
}

test_threshold :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.5, severity_pct = 69});
    p := run(*c);
    check(state(p, .M_RCA) == .NORMAL && state(p, .R_PDA) == .NORMAL, "69% is not significant");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.5, severity_pct = 70});
    p = run(*c);
    check(state(p, .M_RCA) == .AT_RISK && state(p, .R_PDA) == .AT_RISK, "70% is significant");
    check(state(p, .P_RCA) == .NORMAL, "proximal to the 70% stays NORMAL");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.5, severity_pct = 100});
    p = run(*c);
    check(state(p, .D_RCA) == .AT_RISK, "occlusion is significant");
}

test_graft_past_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.4});
    p := run(*c);
    check(state(p, .M_LAD) == .REPERFUSED, "graft past the stenosis reperfuses mLAD");
    check(state(p, .D_LAD) == .REPERFUSED, "and its descendant dLAD");
    check(state(p, .D2) == .REPERFUSED,    "and its branch D2");
    check(state(p, .P_LAD) == .AT_RISK,    "the stenosed pLAD itself stays AT_RISK");
    check(state(p, .D1) == .AT_RISK,       "D1 branches before the graft: AT_RISK");

    // Graft later on the same segment as the stenosis.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.2, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .M_RCA, target_t = 0.7});
    p = run(*c);
    check(state(p, .M_RCA) == .REPERFUSED, "graft distal on the same segment reperfuses it");
    check(state(p, .R_PDA) == .REPERFUSED, "and the PDA");
}

test_graft_before_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_LAD, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .P_LAD, target_t = 0.5});
    p := run(*c);
    check(state(p, .M_LAD) == .AT_RISK, "graft proximal to the stenosis does not help");
    check(state(p, .D_LAD) == .AT_RISK, "nor downstream");
    check(state(p, .P_LAD) == .NORMAL,  "the grafted pLAD itself was never blocked");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_RCA, t = 0.8, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .M_RCA, target_t = 0.3});
    p = run(*c);
    check(state(p, .M_RCA) == .AT_RISK, "graft before the stenosis on the same segment -> AT_RISK");
}

test_sibling_graft :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .D1, target_t = 0.3});
    p := run(*c);
    check(state(p, .D1) == .REPERFUSED, "the grafted diagonal is reperfused");
    check(state(p, .M_LAD) == .AT_RISK, "sibling graft on D1 does not help mLAD");
    check(state(p, .D_LAD) == .AT_RISK, "nor dLAD");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .D_RCA, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .SVG, target_segment = .R_PLB, target_t = 0.5});
    p = run(*c);
    check(state(p, .R_PLB) == .REPERFUSED, "PLB grafted");
    check(state(p, .R_PDA) == .AT_RISK, "sibling PDA stays AT_RISK");
}

test_stenosis_after_graft :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .D_LAD, t = 0.5, severity_pct = 75});
    p := run(*c);
    check(state(p, .M_LAD) == .REPERFUSED, "between graft and second lesion: REPERFUSED");
    check(state(p, .D_LAD) == .AT_RISK,    "stenosis after the graft -> AT_RISK again");

    // Same segment: stenosis, graft, stenosis.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_LCX, t = 0.1, severity_pct = 80});
    case_add_graft(*c, .{kind = .SVG, target_segment = .M_LCX, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .M_LCX, t = 0.9, severity_pct = 80});
    p = run(*c);
    check(state(p, .M_LCX) == .AT_RISK, "later stenosis on the same segment wins");
    check(state(p, .OM2) == .REPERFUSED, "OM2 leaves mLCx at 0.6, before the second lesion");

    // A sub-threshold lesion after a graft changes nothing.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .P_LAD, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .D_LAD, t = 0.5, severity_pct = 69});
    p = run(*c);
    check(state(p, .D_LAD) == .REPERFUSED, "69% after a graft keeps REPERFUSED");
}

test_same_position :: () {
    c: Case;
    defer case_reset(*c);
    // The graft is added first, but at the same position the stenosis is processed first.
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.5});
    case_add_stenosis(*c, .{segment = .M_LAD, t = 0.5, severity_pct = 90});
    p := run(*c);
    check(state(p, .M_LAD) == .REPERFUSED, "stenosis then graft at the same position -> REPERFUSED");
    check(state(p, .D_LAD) == .REPERFUSED, "and downstream");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_LAD, t = 0.5, severity_pct = 90});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.5});
    p = run(*c);
    check(state(p, .M_LAD) == .REPERFUSED, "order in the Case does not matter");
}

test_branch_point_on_parent :: () {
    c: Case;
    defer case_reset(*c);
    // OM2 leaves mLCx at t = 0.6: lesions beyond that do not affect it.
    case_add_stenosis(*c, .{segment = .M_LCX, t = 0.8, severity_pct = 90});
    p := run(*c);
    check(state(p, .M_LCX) == .AT_RISK, "mLCx itself AT_RISK");
    check(state(p, .OM2) == .NORMAL, "stenosis past OM2's branch point spares OM2");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_LCX, t = 0.4, severity_pct = 90});
    p = run(*c);
    check(state(p, .OM2) == .AT_RISK, "stenosis before OM2's branch point affects OM2");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .M_LCX, t = 0.4, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .M_LCX, target_t = 0.8});
    p = run(*c);
    check(state(p, .M_LCX) == .REPERFUSED, "graft on mLCx past the lesion");
    check(state(p, .OM2) == .AT_RISK, "graft past OM2's branch point does not reach OM2");
}

test_graft_without_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_graft(*c, .{kind = .LIMA, target_segment = .M_LAD, target_t = 0.5});
    p := run(*c);
    check(state(p, .M_LAD) == .NORMAL, "graft leaves NORMAL unchanged");
    check(state(p, .D_LAD) == .NORMAL, "downstream too");
}

test_unbuilt_segments :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .L_PDA, t = 0.5, severity_pct = 90});
    case_add_stenosis(*c, .{segment = .LM, t = 0.5, severity_pct = 90});
    p := run(*c);
    check(state(p, .L_PDA) == .NORMAL && state(p, .L_PLB) == .NORMAL, "unbuilt segments stay NORMAL");
    check(state(p, .NONE) == .NORMAL, "index 0 is NORMAL");
}
