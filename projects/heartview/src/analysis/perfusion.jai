// Perfusion analysis: a walk from each segment's ostium to its end. See
// docs/design.md §5 for the precise rule. Uses only the SYNTAX topology in
// src/segments.jai (segment_parent / segment_list), so anatomy_init is not
// required. Only segments that exist in the case's dominance are analyzed;
// every other entry is NORMAL. Collaterals don't change the state (§5).

Perfusion_State :: enum u8 { NORMAL; AT_RISK; REPERFUSED; }

analyze_perfusion :: (c: *Case, out: *[SEGMENT_COUNT] Perfusion_State) {
    for * out.*  it.* = .NORMAL;

    for s: segment_list(c.dominance) {
        index := cast(int) s;

        // Path from the root to s, root first. limit[i] is where the path leaves
        // path[i] (the next segment's parent_t); 1 for s itself (we go to its end).
        path:  [SEGMENT_COUNT] Segment;
        limit: [SEGMENT_COUNT] float;
        depth := 0;
        {
            chain: [SEGMENT_COUNT] Segment;
            chain_t: [SEGMENT_COUNT] float;   // parent_t of chain[i] on its parent
            n := 0;
            cur := s;
            while cur != .NONE && n < SEGMENT_COUNT {
                chain[n] = cur;
                parent, parent_t := segment_parent(cur);
                chain_t[n] = parent_t;
                n += 1;
                cur = parent;
            }
            // Reverse into root-first order.
            for i: 0..n - 1 {
                path[i]  = chain[n - 1 - i];
                limit[i] = ifx i == n - 1 then 1.0 else chain_t[n - 2 - i];
            }
            depth = n;
        }

        events: [..] Perfusion_Event;
        events.allocator = temp;
        for i: 0..depth - 1 {
            seg := path[i];
            for st: c.stenoses {
                if st.segment != seg || st.t > limit[i] continue;
                array_add(*events, .{depth_index = i, t = st.t, is_graft = false, segment = seg, severity = st.severity_pct});
            }
            for g: c.grafts {
                if g.target_segment != seg || g.target_t > limit[i] continue;
                array_add(*events, .{depth_index = i, t = g.target_t, is_graft = true});
            }
        }
        sort_events(events);

        BLOCKED :: 3;   // internal state beyond the public enum
        state := cast(int) Perfusion_State.NORMAL;
        for events {
            if it.is_graft {
                if state == BLOCKED  state = cast(int) Perfusion_State.REPERFUSED;
            } else if stenosis_is_significant(it.segment, it.severity) {
                state = BLOCKED;
            }
        }
        if state == BLOCKED  state = cast(int) Perfusion_State.AT_RISK;
        out.*[index] = cast(Perfusion_State) state;
    }
}

#scope_file

Perfusion_Event :: struct {
    depth_index: int;    // position of the segment on the path, root = 0
    t:           float;  // position on that segment
    is_graft:    bool;
    segment:     Segment;
    severity:    float;
}

// Insertion sort by (depth, t); a stenosis comes before a graft at the same
// position. Stable, so equal events keep the Case order.
sort_events :: (events: [] Perfusion_Event) {
    before :: (a: Perfusion_Event, b: Perfusion_Event) -> bool {
        if a.depth_index != b.depth_index return a.depth_index < b.depth_index;
        if a.t != b.t return a.t < b.t;
        return !a.is_graft && b.is_graft;
    }
    for i: 1..events.count - 1 {
        e := events[i];
        j := i - 1;
        while j >= 0 && before(e, events[j]) {
            events[j + 1] = events[j];
            j -= 1;
        }
        events[j + 1] = e;
    }
}
