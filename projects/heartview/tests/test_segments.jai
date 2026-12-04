// Tests for src/segments.jai: the SYNTAX segment table (docs/design.md §3.1).

tests_segments :: () {
    test_table_shape();
    test_codes();
    test_names();
    test_topology_is_tree();
    test_dominance_existence();
    test_continuation();
    test_segment_lists();
    test_dominance_codes();
}

#scope_file

ALL_CODES :: string.["1", "2", "3", "4", "16", "16a", "16b", "16c", "5", "6", "7", "8", "9", "9a", "10", "10a",
                     "11", "12", "12a", "13", "12b", "14", "14a", "14b", "15"];

test_table_shape :: () {
    check(SEGMENT_COUNT == 26, "25 SYNTAX segments plus NONE");
    check(cast(int) Segment.LPDA == SEGMENT_COUNT - 1, "SEGMENT_COUNT matches the last segment");
    check(!segment_is_valid(.NONE) && !segment_is_valid(cast(Segment) 42), "NONE and out of range are invalid");
    for 1..SEGMENT_COUNT - 1  check(segment_is_valid(cast(Segment) it), tprint("segment % is valid", it));
    check(ALL_CODES.count == SEGMENT_COUNT - 1, "code list covers every segment");
}

test_codes :: () {
    for ALL_CODES {
        s := cast(Segment) (it_index + 1);
        check(segment_code(s) == it, tprint("enum % has code % (got %)", s, it, segment_code(s)));
        back, ok := segment_from_code(it);
        check(ok && back == s, tprint("code % round-trips", it));
    }
    check(segment_code(.NONE) == "" && segment_code(cast(Segment) 42) == "", "no code for NONE / out of range");

    s, ok := segment_from_code("16C");
    check(ok && s == .RPL3, "letters are case-insensitive");
    s, ok = segment_from_code(" 12b ");
    check(ok && s == .OM2, "surrounding spaces are ignored");
    for string.["", "0", "17", "18", "99", "abc", "9b", "7x", "16d", "-1", "1 2"] {
        s, ok = segment_from_code(it);
        check(!ok && s == .NONE, tprint("\"%\" is not a SYNTAX code", it));
    }

    check(segment_code(.LAD_DIST) == "8" && segment_code(.OM1) == "12a" && segment_code(.IM) == "12", "spot-check codes");
}

test_names :: () {
    check(segment_name(.RCA_PROX) == "RCA prox", "RCA prox");
    check(segment_name(.LAD_MID) == "LAD mid", "LAD mid");
    check(segment_name(.CX_DIST) == "CX dist", "CX dist");
    check(segment_name(.LPL2) == "LPL2", "LPL2 is 14a");
    check(segment_name(.PDA) == "PDA" && segment_name(.LPDA) == "LPDA", "PDA names");
    check(segment_name(.NONE) == "None" && segment_name(cast(Segment) 42) == "Unknown", "NONE / out of range");
    check(segment_long_name(.LAD_DIST) == "LAD apical", "SYNTAX label for 8");

    for a: 1..SEGMENT_COUNT - 1 {
        sa := cast(Segment) a;
        check(segment_name(sa).count > 0 && segment_long_name(sa).count > 0, tprint("% has names", segment_code(sa)));
        for b: a + 1..SEGMENT_COUNT - 1 {
            sb := cast(Segment) b;
            if segment_name(sa) == segment_name(sb)            check(false, tprint("display name % is shared by % and %", segment_name(sa), segment_code(sa), segment_code(sb)));
            if segment_long_name(sa) == segment_long_name(sb)  check(false, tprint("long name % is shared", segment_long_name(sa)));
            if segment_code(sa) == segment_code(sb)            check(false, tprint("code % is shared", segment_code(sa)));
        }
    }
}

test_topology_is_tree :: () {
    roots := 0;
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        parent, parent_t := segment_parent(s);
        if parent == .NONE {
            roots += 1;
            check(s == .RCA_PROX || s == .LM, tprint("% is an ostial root", segment_name(s)));
            continue;
        }
        check(segment_is_valid(parent), tprint("% has a valid parent", segment_name(s)));
        check(cast(int) parent < it, tprint("% comes after its parent (topological order)", segment_name(s)));
        check(parent_t >= 0 && parent_t <= 1, tprint("% parent_t in 0..1", segment_name(s)));

        // The parent chain reaches a root without cycles.
        steps := 0;
        cur := s;
        while cur != .NONE && steps <= SEGMENT_COUNT {
            cur = segment_parent(cur);
            steps += 1;
        }
        check(cur == .NONE, tprint("% reaches a root", segment_name(s)));
    }
    check(roots == 2, "exactly two roots (RCA and LM)");

    p, t := segment_parent(.NONE);
    check(p == .NONE && t == 0, "NONE has no parent");

    // Spot-check the SYNTAX definitions.
    expect :: (s: Segment, parent: Segment, loc := #caller_location) {
        got := segment_parent(s);
        check(got == parent, tprint("% branches from % (got %)", segment_name(s), segment_name(parent), segment_name(got)), loc);
    }
    expect(.RCA_MID, .RCA_PROX);  expect(.RCA_DIST, .RCA_MID);  expect(.PDA, .RCA_DIST);  expect(.RPL, .RCA_DIST);
    expect(.RPL1, .RPL);          expect(.RPL2, .RPL);          expect(.RPL3, .RPL);
    expect(.LAD_PROX, .LM);       expect(.CX_PROX, .LM);        expect(.IM, .LM);
    expect(.D1, .LAD_PROX);       expect(.D1A, .LAD_MID);       expect(.D2, .LAD_MID);    expect(.D2A, .LAD_DIST);
    expect(.OM1, .CX_PROX);       expect(.CX_DIST, .CX_PROX);   expect(.OM2, .CX_DIST);
    expect(.LPL1, .CX_DIST);      expect(.LPL2, .CX_DIST);      expect(.LPL3, .CX_DIST);  expect(.LPDA, .CX_DIST);

    // Branch points along the distal CX are in distal order.
    _, om2  := segment_parent(.OM2);
    _, lpl1 := segment_parent(.LPL1);
    _, lpl2 := segment_parent(.LPL2);
    _, lpl3 := segment_parent(.LPL3);
    _, lpda := segment_parent(.LPDA);
    check(om2 < lpl1 && lpl1 < lpl2 && lpl2 < lpl3 && lpl3 <= lpda, "OM2, LPL1-3 and LPDA leave the CX in distal order");
}

test_dominance_existence :: () {
    right, left := 0, 0;
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        if segment_exists(s, .RIGHT) right += 1;
        if segment_exists(s, .LEFT)  left  += 1;
        // Every parent exists in the same dominance as its child.
        parent := segment_parent(s);
        if parent == .NONE continue;
        for d: Dominance.[.RIGHT, .LEFT] {
            if segment_exists(s, d)  check(segment_exists(parent, d), tprint("% exists in % dominance, so does its parent", segment_name(s), d));
        }
    }
    check(right == 24, tprint("right dominance has 24 segments (got %)", right));
    check(left == 20, tprint("left dominance has 20 segments (got %)", left));

    for s: Segment.[.PDA, .RPL, .RPL1, .RPL2, .RPL3] {
        check(segment_exists(s, .RIGHT) && !segment_exists(s, .LEFT), tprint("% is right dominance only", segment_name(s)));
    }
    check(segment_exists(.LPDA, .LEFT) && !segment_exists(.LPDA, .RIGHT), "15 is left dominance only");
    for s: Segment.[.RCA_PROX, .RCA_MID, .RCA_DIST, .LM, .CX_DIST, .LPL1, .LPL2, .LPL3, .IM, .D2A] {
        check(segment_exists(s, .RIGHT) && segment_exists(s, .LEFT), tprint("% exists in both", segment_name(s)));
    }
    check(!segment_exists(.NONE, .RIGHT) && !segment_exists(cast(Segment) 42, .LEFT), "NONE / out of range never exist");
}

test_continuation :: () {
    check(segment_continuation(.RCA_PROX) == .RCA_MID && segment_continuation(.RCA_MID) == .RCA_DIST, "RCA main stem");
    check(segment_continuation(.LM) == .LAD_PROX, "LM continues into the LAD");
    check(segment_continuation(.LAD_PROX) == .LAD_MID && segment_continuation(.LAD_MID) == .LAD_DIST, "LAD main stem");
    check(segment_continuation(.CX_PROX) == .CX_DIST, "CX main stem");
    check(segment_continuation(.LAD_DIST) == .NONE && segment_continuation(.D1) == .NONE, "vessel ends");
    check(segment_continued_from(.LAD_MID) == .LAD_PROX, "continued_from");
    check(segment_continued_from(.D1) == .NONE && segment_continued_from(.LM) == .NONE, "side branches and roots continue nothing");
    // Each segment is continued by at most one child.
    for p: 1..SEGMENT_COUNT - 1 {
        n := 0;
        for 1..SEGMENT_COUNT - 1  if segment_continued_from(cast(Segment) it) == cast(Segment) p  n += 1;
        check(n <= 1, tprint("% has at most one continuation", segment_name(cast(Segment) p)));
    }
}

test_segment_lists :: () {
    for d: Dominance.[.RIGHT, .LEFT] {
        list := segment_list(d);
        check(list.count == ifx d == .RIGHT then 24 else 20, tprint("% list count", d));
        ordered := true;
        all_exist := true;
        for list {
            if !segment_exists(it, d) all_exist = false;
            if it_index > 0 && cast(int) list[it_index - 1] >= cast(int) it  ordered = false;
        }
        check(all_exist && ordered, tprint("% list holds existing segments in enum order", d));
    }
    again := segment_list(.RIGHT);
    check(again.count == 24 && again[0] == .RCA_PROX, "segment_list is stable across calls");
}

test_dominance_codes :: () {
    check(dominance_code(.RIGHT) == "right" && dominance_code(.LEFT) == "left", "dominance codes");
    d, ok := dominance_from_code("left");
    check(ok && d == .LEFT, "left parses");
    d, ok = dominance_from_code("Right");
    check(ok && d == .RIGHT, "case-insensitive");
    d, ok = dominance_from_code("codominant");
    check(!ok, "co-dominance is not an option in SYNTAX");
}
