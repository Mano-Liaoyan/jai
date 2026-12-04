// Tests for src/analysis/perfusion.jai: the §5 rule over the SYNTAX topology,
// respecting dominance.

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
    test_dominance();
    test_left_main_threshold();
    test_collaterals_do_not_change_state();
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
    for d: Dominance.[.RIGHT, .LEFT] {
        case_set_dominance(*c, d);
        p := run(*c);
        all_normal := true;
        for p  if it != .NORMAL  all_normal = false;
        check(all_normal, tprint("no findings -> all NORMAL (% dominance)", d));
    }
}

test_ancestor_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 80});
    p := run(*c);
    for s: Segment.[.LAD_PROX, .LAD_MID, .LAD_DIST, .D1, .D1A, .D2, .D2A] {
        check(state(p, s) == .AT_RISK, tprint("LAD prox disease puts % AT_RISK", segment_name(s)));
    }
    check(state(p, .LM) == .NORMAL,      "ancestor LM stays NORMAL");
    check(state(p, .CX_PROX) == .NORMAL, "sibling CX prox stays NORMAL");
    check(state(p, .IM) == .NORMAL,      "sibling IM stays NORMAL");
    check(state(p, .OM1) == .NORMAL,     "CX branches stay NORMAL");
    check(state(p, .RCA_PROX) == .NORMAL, "other tree stays NORMAL");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LM, t = 0.5, severity_pct = 90});
    p = run(*c);
    for s: Segment.[.LM, .LAD_PROX, .LAD_MID, .LAD_DIST, .D1, .D1A, .D2, .D2A, .IM, .CX_PROX, .OM1, .CX_DIST, .OM2, .LPL1, .LPL2, .LPL3] {
        check(state(p, s) == .AT_RISK, tprint("LM disease puts % AT_RISK", segment_name(s)));
    }
    check(state(p, .PDA) == .NORMAL && state(p, .RPL2) == .NORMAL, "LM disease spares the RCA");
}

test_threshold :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 69});
    p := run(*c);
    check(state(p, .RCA_MID) == .NORMAL && state(p, .PDA) == .NORMAL, "69% is not significant");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 70});
    p = run(*c);
    check(state(p, .RCA_MID) == .AT_RISK && state(p, .PDA) == .AT_RISK, "70% is significant");
    for s: Segment.[.RPL, .RPL1, .RPL2, .RPL3]  check(state(p, s) == .AT_RISK, tprint("% downstream of RCA mid", segment_name(s)));
    check(state(p, .RCA_PROX) == .NORMAL, "proximal to the 70% stays NORMAL");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 100});
    p = run(*c);
    check(state(p, .RCA_DIST) == .AT_RISK, "occlusion is significant");
}

test_graft_past_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.3});
    p := run(*c);
    check(state(p, .LAD_MID) == .REPERFUSED,  "graft past the stenosis reperfuses LAD mid");
    check(state(p, .LAD_DIST) == .REPERFUSED, "and its descendant LAD dist");
    check(state(p, .D2) == .REPERFUSED,       "and its branch D2");
    check(state(p, .D1A) == .REPERFUSED,      "D1a leaves LAD mid at 0.4, past the graft at 0.3");
    check(state(p, .D2A) == .REPERFUSED,      "and D2a");
    check(state(p, .LAD_PROX) == .AT_RISK,    "the stenosed LAD prox itself stays AT_RISK");
    check(state(p, .D1) == .AT_RISK,          "D1 branches before the graft: AT_RISK");

    // Graft later on the same segment as the stenosis.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.2, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .RCA_MID, target_t = 0.7});
    p = run(*c);
    check(state(p, .RCA_MID) == .REPERFUSED, "graft distal on the same segment reperfuses it");
    check(state(p, .PDA) == .REPERFUSED, "and the PDA");
    check(state(p, .RPL3) == .REPERFUSED, "and the posterolaterals");
}

test_graft_before_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_MID, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_PROX, target_t = 0.5});
    p := run(*c);
    check(state(p, .LAD_MID) == .AT_RISK,  "graft proximal to the stenosis does not help");
    check(state(p, .LAD_DIST) == .AT_RISK, "nor downstream");
    check(state(p, .LAD_PROX) == .NORMAL,  "the grafted LAD prox itself was never blocked");
    check(state(p, .D1A) == .NORMAL,       "D1a leaves LAD mid at 0.4, before the lesion at 0.5");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.8, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .RCA_MID, target_t = 0.3});
    p = run(*c);
    check(state(p, .RCA_MID) == .AT_RISK, "graft before the stenosis on the same segment -> AT_RISK");
}

test_sibling_graft :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .D1, target_t = 0.3});
    p := run(*c);
    check(state(p, .D1) == .REPERFUSED,      "the grafted diagonal is reperfused");
    check(state(p, .LAD_MID) == .AT_RISK,    "sibling graft on D1 does not help LAD mid");
    check(state(p, .LAD_DIST) == .AT_RISK,   "nor LAD dist");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_DIST, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .SVG, target_segment = .RPL, target_t = 0.5});
    p = run(*c);
    check(state(p, .RPL) == .REPERFUSED,  "RPL grafted");
    check(state(p, .RPL1) == .AT_RISK,    "RPL1 leaves the RPL at 0.3, before the graft");
    check(state(p, .RPL2) == .REPERFUSED, "RPL2 leaves at 0.6, past the graft");
    check(state(p, .PDA) == .AT_RISK,     "sibling PDA stays AT_RISK");
}

test_stenosis_after_graft :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .LAD_DIST, t = 0.5, severity_pct = 75});
    p := run(*c);
    check(state(p, .LAD_MID) == .REPERFUSED, "between graft and second lesion: REPERFUSED");
    check(state(p, .LAD_DIST) == .AT_RISK,   "stenosis after the graft -> AT_RISK again");
    check(state(p, .D2A) == .REPERFUSED,     "D2a leaves LAD dist at 0.3, before the second lesion");

    // Same segment: stenosis, graft, stenosis.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.1, severity_pct = 80});
    case_add_graft(*c, .{kind = .SVG, target_segment = .CX_DIST, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.95, severity_pct = 80});
    p = run(*c);
    check(state(p, .CX_DIST) == .AT_RISK, "later stenosis on the same segment wins");
    check(state(p, .OM2) == .AT_RISK, "OM2 leaves CX dist at 0.15, between the first lesion and the graft");
    check(state(p, .LPL1) == .REPERFUSED, "LPL1 leaves CX dist at 0.55, before the second lesion");
    check(state(p, .LPL3) == .REPERFUSED, "LPL3 leaves at 0.9, before the second lesion");

    // A sub-threshold lesion after a graft changes nothing.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 80});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.3});
    case_add_stenosis(*c, .{segment = .LAD_DIST, t = 0.5, severity_pct = 69});
    p = run(*c);
    check(state(p, .LAD_DIST) == .REPERFUSED, "69% after a graft keeps REPERFUSED");
}

test_same_position :: () {
    c: Case;
    defer case_reset(*c);
    // The graft is added first, but at the same position the stenosis is processed first.
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.5});
    case_add_stenosis(*c, .{segment = .LAD_MID, t = 0.5, severity_pct = 90});
    p := run(*c);
    check(state(p, .LAD_MID) == .REPERFUSED, "stenosis then graft at the same position -> REPERFUSED");
    check(state(p, .LAD_DIST) == .REPERFUSED, "and downstream");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_MID, t = 0.5, severity_pct = 90});
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.5});
    p = run(*c);
    check(state(p, .LAD_MID) == .REPERFUSED, "order in the Case does not matter");
}

test_branch_point_on_parent :: () {
    c: Case;
    defer case_reset(*c);
    // LPL1 leaves CX dist at t = 0.55: lesions beyond that do not affect it.
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.7, severity_pct = 90});
    p := run(*c);
    check(state(p, .CX_DIST) == .AT_RISK, "CX dist itself AT_RISK");
    check(state(p, .LPL1) == .NORMAL, "stenosis past LPL1's branch point spares LPL1");
    check(state(p, .OM2) == .NORMAL, "and OM2 (0.15)");
    check(state(p, .LPL2) == .AT_RISK && state(p, .LPL3) == .AT_RISK, "LPL2 (0.75) and LPL3 (0.9) are downstream");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.4, severity_pct = 90});
    p = run(*c);
    check(state(p, .LPL1) == .AT_RISK, "stenosis before LPL1's branch point affects LPL1");

    // OM2 (12b) leaves close to the start of 13: a lesion in proximal 13 spares it.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.2, severity_pct = 90});
    p = run(*c);
    check(state(p, .OM2) == .NORMAL && state(p, .LPL1) == .AT_RISK, "a proximal CX dist lesion (t 0.2) spares OM2, not LPL1");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.4, severity_pct = 90});
    case_add_graft(*c, .{kind = .SVG, target_segment = .CX_DIST, target_t = 0.8});
    p = run(*c);
    check(state(p, .CX_DIST) == .REPERFUSED, "graft on CX dist past the lesion");
    check(state(p, .LPL1) == .AT_RISK, "graft past LPL1's branch point does not reach LPL1");
    check(state(p, .LPL3) == .REPERFUSED, "but reaches LPL3 (0.9)");

    // A stenosis exactly at a branch point is before the branch.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .CX_DIST, t = 0.55, severity_pct = 90});
    p = run(*c);
    check(state(p, .LPL1) == .AT_RISK, "stenosis at the branch point affects the branch");
}

test_graft_without_stenosis :: () {
    c: Case;
    defer case_reset(*c);
    case_add_graft(*c, .{kind = .LIMA, target_segment = .LAD_MID, target_t = 0.5});
    p := run(*c);
    check(state(p, .LAD_MID) == .NORMAL, "graft leaves NORMAL unchanged");
    check(state(p, .LAD_DIST) == .NORMAL, "downstream too");
}

test_dominance :: () {
    c: Case;
    defer case_reset(*c);

    // Right dominance: 15 does not exist, so it stays NORMAL even under CX disease.
    case_add_stenosis(*c, .{segment = .CX_PROX, t = 0.5, severity_pct = 90});
    p := run(*c);
    check(state(p, .CX_DIST) == .AT_RISK, "CX dist at risk");
    check(state(p, .LPDA) == .NORMAL, "15 does not exist in right dominance");

    // Left dominance: the LPDA hangs off the CX; the RCA has no PDA/RPL.
    case_set_dominance(*c, .LEFT);
    p = run(*c);
    check(state(p, .LPDA) == .AT_RISK, "left dominance: CX disease reaches the LPDA");
    check(state(p, .LPL2) == .AT_RISK, "and the LPLs");

    case_reset(*c);
    case_set_dominance(*c, .LEFT);
    case_add_stenosis(*c, .{segment = .RCA_PROX, t = 0.5, severity_pct = 95});
    case_add_stenosis(*c, .{segment = .PDA, t = 0.5, severity_pct = 95});   // not in left dominance: ignored
    p = run(*c);
    check(state(p, .RCA_DIST) == .AT_RISK, "left dominance: RCA disease still marks the (small) RCA");
    check(state(p, .PDA) == .NORMAL && state(p, .RPL1) == .NORMAL, "4/16a don't exist in left dominance: NORMAL");
    check(state(p, .LPDA) == .NORMAL, "the LPDA comes from the CX, not the RCA");

    // A finding on a non-existent segment does nothing.
    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LPDA, t = 0.5, severity_pct = 90});
    p = run(*c);
    all_normal := true;
    for p  if it != .NORMAL  all_normal = false;
    check(all_normal, "right dominance: an LPDA finding changes nothing");
    check(state(p, .NONE) == .NORMAL, "index 0 is NORMAL");
}

// The left main is significant from 50 %, every other segment from 70 %.
test_left_main_threshold :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .LM, t = 0.5, severity_pct = 50});
    p := run(*c);
    check(state(p, .LM) == .AT_RISK && state(p, .LAD_DIST) == .AT_RISK && state(p, .CX_DIST) == .AT_RISK, "50 % left main puts the left system at risk");
    check(state(p, .RCA_MID) == .NORMAL, "not the right coronary");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LM, t = 0.5, severity_pct = 49});
    p = run(*c);
    check(state(p, .LM) == .NORMAL, "49 % left main is not significant");

    case_reset(*c);
    case_add_stenosis(*c, .{segment = .LAD_PROX, t = 0.5, severity_pct = 60});
    p = run(*c);
    check(state(p, .LAD_PROX) == .NORMAL, "60 % elsewhere is not significant");
    check(stenosis_is_significant(.LM, 50) && !stenosis_is_significant(.LAD_PROX, 69) && stenosis_is_significant(.RCA_PROX, 70), "stenosis_is_significant");
}

test_collaterals_do_not_change_state :: () {
    c: Case;
    defer case_reset(*c);
    case_add_stenosis(*c, .{segment = .RCA_MID, t = 0.5, severity_pct = 100});
    case_add_collateral(*c, .{from_segment = .LAD_DIST, from_t = 0.8, to_segment = .PDA, to_t = 0.5, flow = .RETROGRADE, rentrop_grade = 3});
    p := run(*c);
    check(state(p, .PDA) == .AT_RISK, "a collateral does not reperfuse");
    check(state(p, .LAD_DIST) == .NORMAL, "nor does it affect the donor");
}
