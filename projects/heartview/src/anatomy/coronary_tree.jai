// Coronary tree: SYNTAX segment centrelines (topology in src/segments.jai) draped over
// the epicardium along the grooves, one tree per dominance; sampling; and the
// coronary tube mesh with stenosis dips. See docs/design.md §3, §4, §6.
//
// Two trees: right dominance (the RCA reaches the crux and gives the PDA (4) and
// the posterolateral 16/16a-c; the CX ends on the posterolateral wall) and left
// dominance (a small RCA that ends past the acute margin; the CX runs on in the
// posterior AV groove to the crux, gives 14/14a/14b and the L-PDA (15)). The
// left main, LAD, diagonals and IM are the same in both. Segments that don't
// exist in a dominance have built = false in that tree.
//
// The "active" dominance selects the tree that centerline() / segment_sample()
// read (RIGHT until changed). build_coronary_mesh(c) makes c.dominance active, so
// code that follows the Case revision (tools, overlays) samples the right tree.

Centerline :: struct {
    segment:   Segment;
    built:     bool;              // the segment exists in this tree's dominance
    parent:    Segment;           // NONE for roots
    parent_t:  float;
    points:    [..] Vector3;      // >= 16 samples, roughly uniform arc length
    radii:     [..] float;        // same count, healthy lumen radius
    length_mm: float;
}

// Builds the right-dominant tree (the left one is built on first use). Safe to call repeatedly.
anatomy_init :: () {
    tree_for(.RIGHT);
}

// Selects the tree used by centerline / segment_sample / segment_is_built.
anatomy_set_dominance :: (d: Dominance) { active_dominance = d; }
anatomy_dominance :: () -> Dominance { return active_dominance; }

// True if s has a centreline in the active dominance.
segment_is_built :: (s: Segment) -> bool { return segment_exists(s, active_dominance); }

// The centreline of s in the active dominance (built = false if s doesn't exist
// there). null for NONE / out of range.
centerline :: (s: Segment) -> *Centerline { return centerline_for(s, active_dominance); }

centerline_for :: (s: Segment, d: Dominance) -> *Centerline {
    if !segment_is_valid(s) return null;
    return *tree_for(d).lines[cast(int) s];
}

// Arc-length sampling in the active dominance. t is clamped to 0..1. Unbuilt
// segments return zeros.
segment_sample :: (s: Segment, t: float) -> position: Vector3, tangent: Vector3, radius: float {
    p, tangent, r := segment_sample_for(s, t, active_dominance);
    return p, tangent, r;
}

segment_sample_for :: (s: Segment, t: float, d: Dominance) -> position: Vector3, tangent: Vector3, radius: float {
    if !segment_is_valid(s) return .{}, .{0, 1, 0}, 0;
    p, tangent, r := tree_sample(tree_for(d), s, t);
    return p, tangent, r;
}

// ---- Coronary mesh ----

// §6 colours. The renderer shows vertex colours as given (display values).
CORONARY_VESSEL_COLOR     :: Vector4.{0.227, 0.231, 0.239, 1};   // #3a3b3d
CORONARY_AT_RISK_COLOR    :: Vector4.{0.55, 0.35, 0.85, 1};      // perfusion overlay only
CORONARY_REPERFUSED_COLOR :: Vector4.{0.15, 0.75, 0.65, 1};
STENOSIS_MIN_RADIUS       :: 0.15;

// §6 band colours, display values.
severity_band_color :: (b: Severity_Band) -> Vector4 {
    if b == {
        case .MILD;     return hex_color(0x1fa35c);
        case .MODERATE; return hex_color(0xf2a516);
    }
    return hex_color(0xe5352b);   // SEVERE (and occluded)
}

perfusion_color :: (state: Perfusion_State) -> Vector4 {
    if state == .AT_RISK    return CORONARY_AT_RISK_COLOR;
    if state == .REPERFUSED return CORONARY_REPERFUSED_COLOR;
    return CORONARY_VESSEL_COLOR;
}

// 0xRRGGBB -> display RGBA.
hex_color :: (hex: u32, alpha := 1.0) -> Vector4 {
    return .{cast(float) ((hex >> 16) & 0xff) / 255.0, cast(float) ((hex >> 8) & 0xff) / 255.0, cast(float) (hex & 0xff) / 255.0, alpha};
}

// Healthy radius times the stenosis dip at segment s, parameter t (c.dominance).
stenosed_radius :: (c: *Case, s: Segment, t: float) -> float {
    tree := tree_for(c.dominance);
    _, _, r := tree_sample(tree, s, t);
    return apply_stenoses(tree, stenosis_lookup(c), s, t, r);
}

// §6 hover: segment s as a tube SEGMENT_HIGHLIGHT_GAP mm outside its stenosed radius.
SEGMENT_HIGHLIGHT_GAP :: 0.15;

build_segment_highlight_mesh :: (c: *Case, s: Segment, color: Vector4, out: *Mesh_Data) {
    mesh_reset(out);
    tree := tree_for(c.dominance);
    index := cast(int) s;
    if index <= 0 || index >= SEGMENT_COUNT || !tree.lines[index].built return;
    lookup := stenosis_lookup(c);
    n := max(24, cast(int) (tree.lines[index].length_mm / 0.5));
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    for i: 0..n {
        t := cast(float) i / cast(float) n;
        p, _, r := tree_sample(tree, s, t);
        array_add(*rings, .{p, apply_stenoses(tree, lookup, s, t, r) + SEGMENT_HIGHLIGHT_GAP, color});
    }
    tube_sweep(out, rings, CORONARY_SIDES, cap_start = true, cap_end = true);
}

// The segments of c.dominance as tubes, with stenosis dips. Flat vessel grey, or
// with perfusion_overlay the §5 state colours (perf is indexed by cast(int)
// Segment; missing entries count as NORMAL). Also makes c.dominance active.
build_coronary_mesh :: (c: *Case, perf: [] Perfusion_State, out: *Mesh_Data, perfusion_overlay := false) {
    tree := tree_for(c.dominance);
    anatomy_set_dominance(c.dominance);
    lookup := stenosis_lookup(c);
    mesh_reset(out);
    array_reserve(*out.vertices, 14000);
    array_reserve(*out.indices, 80000);

    end_normals: [SEGMENT_COUNT] Vector3;
    for s: segment_list(c.dominance) {
        if !tree.lines[cast(int) s].built continue;
        from := segment_continued_from(s);
        start_normal := ifx from != .NONE then end_normals[cast(int) from] else Vector3.{};
        end_normals[cast(int) s] = coronary_segment_tube(tree, lookup, s, coronary_color(perf, s, perfusion_overlay), start_normal, out);
    }
}

// The same tubes as build_coronary_mesh, one mesh per segment, for a view that
// edits the Case: coronary_tubes_update rebuilds only the segments whose inputs
// changed (dominance, colour, the stenoses that reach them, the start frame handed
// down by the segment they continue from) and sets `changed` on them, so the caller
// re-uploads just those. A segment the dominance lacks has an empty mesh.
Coronary_Tubes :: struct {
    segments: [SEGMENT_COUNT] Coronary_Tube;
}

Coronary_Tube :: struct {
    mesh:       Mesh_Data;
    changed:    bool;   // rebuilt by the last coronary_tubes_update
    built:      bool;   // key and end_normal describe mesh
    key:        u64;
    end_normal: Vector3;
}

// Also makes c.dominance active. Returns how many segments were rebuilt.
coronary_tubes_update :: (tubes: *Coronary_Tubes, c: *Case, perf: [] Perfusion_State, perfusion_overlay := false) -> rebuilt: int {
    tree := tree_for(c.dominance);
    anatomy_set_dominance(c.dominance);
    lookup := stenosis_lookup(c);
    rebuilt := 0;
    for * tubes.segments  it.changed = false;

    for s: segment_list(c.dominance) {
        index := cast(int) s;
        tube  := *tubes.segments[index];
        if !tree.lines[index].built continue;
        from := segment_continued_from(s);
        start_normal := ifx from != .NONE then tubes.segments[cast(int) from].end_normal else Vector3.{};
        color := coronary_color(perf, s, perfusion_overlay);

        key := key_mix(KEY_SEED, c.dominance);
        key  = key_mix(key, color);
        key  = key_mix(key, start_normal);
        for neighbour: SEGMENT_NEIGHBOURS[index]  for st: lookup.on_segment[cast(int) neighbour] {
            if neighbour == s || dip_reaches(tree, s, st)  key = stenosis_key(key, st);
        }
        if tube.built && tube.key == key continue;

        array_reset_keeping_memory(*tube.mesh.vertices);
        array_reset_keeping_memory(*tube.mesh.indices);
        tube.end_normal = coronary_segment_tube(tree, lookup, s, color, start_normal, *tube.mesh);
        tube.key     = key;
        tube.built   = true;
        tube.changed = true;
        rebuilt += 1;
    }

    // Segments of the other dominance: emptied once.
    for * tubes.segments {
        if it_index == 0 || segment_exists(cast(Segment) it_index, c.dominance) || !it.built continue;
        mesh_reset(*it.mesh);
        it.built   = false;
        it.changed = true;
        rebuilt += 1;
    }
    return rebuilt;
}

coronary_tubes_free :: (tubes: *Coronary_Tubes) {
    for * tubes.segments  mesh_reset(*it.mesh);
    tubes.* = .{};
}

// Cache keys for the per-finding meshes (stenosis rings, grafts, collaterals):
// everything such a mesh is built from, so an equal key means the same mesh.
//
// A stenosis ring hugs the dipped tube, and the dips of other lesions on the same
// vessel can reach into it, so its key also covers every stenosis on its
// continuation chain (e.g. RCA prox - mid - dist - PDA) whose dip overlaps the
// sleeve. Fills keys[i] for c.stenoses[i].
stenosis_ring_keys :: (c: *Case, keys: *[..] u64) {
    tree := tree_for(c.dominance);
    // Position along the vessel: the chain root and the arc length from it.
    root:   [SEGMENT_COUNT] Segment;
    offset: [SEGMENT_COUNT] float;
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        root[it] = s;
        while segment_continued_from(root[it]) != .NONE {
            root[it] = segment_continued_from(root[it]);
            offset[it] += tree.lines[cast(int) root[it]].length_mm;
        }
    }
    position :: (st: *Stenosis) -> float #expand {
        return offset[cast(int) st.segment] + st.t * tree.lines[cast(int) st.segment].length_mm;
    }
    on_vessel :: (st: *Stenosis) -> bool { return cast(int) st.segment > 0 && cast(int) st.segment < SEGMENT_COUNT; }

    array_reset_keeping_memory(keys);
    for * st: c.stenoses {
        key := key_mix(KEY_SEED, c.dominance);
        key  = stenosis_key(key, st);
        if on_vessel(st) {
            reach := max(st.length_mm, 0.5) * 0.5 + STENOSIS_RING_OVERHANG;
            for * other: c.stenoses {
                if other == st || !on_vessel(other) || root[cast(int) other.segment] != root[cast(int) st.segment] continue;
                if abs(position(other) - position(st)) >= reach + max(other.length_mm, 0.5) * 0.5 + 0.01 continue;
                key = stenosis_key(key, other);
            }
        }
        array_add(keys, key);
    }
}

graft_mesh_key :: (c: *Case, g: Graft) -> u64 {
    key := key_mix(KEY_SEED, c.dominance);
    key  = key_mix(key, g.kind);
    key  = key_mix(key, g.configuration);
    key  = key_mix(key, g.has_source_point);
    key  = key_mix(key, g.source_point);
    key  = key_mix(key, g.target_segment);
    key  = key_mix(key, g.target_t);
    return key;
}

collateral_mesh_key :: (c: *Case, k: Collateral) -> u64 {
    key := key_mix(KEY_SEED, c.dominance);
    key  = key_mix(key, k.from_segment);
    key  = key_mix(key, k.from_t);
    key  = key_mix(key, k.to_segment);
    key  = key_mix(key, k.to_t);
    return key;
}

// ---- Stenosis rings (§3.2, §6) ----
//
// A band-coloured sleeve at each lesion of c.dominance: it hugs the narrowed
// tube (STENOSIS_RING_GAP outside the dipped radius) over the lesion length plus
// STENOSIS_RING_OVERHANG mm on each side, with annular ends, so it reads as a
// coloured ring around the waist. An occlusion becomes a thin red thread.
// Separate geometry so the renderer can draw it as its own object.

STENOSIS_RING_GAP      :: 0.22;
STENOSIS_RING_OVERHANG :: 0.8;

// only_id != 0: just that stenosis (e.g. for a selection highlight).
build_stenosis_ring_mesh :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0) {
    tree := tree_for(c.dominance);
    lookup := stenosis_lookup(c);
    mesh_reset(out);
    centers: [..] Vector3;
    centers.allocator = temp;
    radii: [..] float;
    radii.allocator = temp;
    for * st: c.stenoses {
        if only_id && st.id != only_id continue;
        if !segment_exists(st.segment, c.dominance) continue;
        array_reset_keeping_memory(*centers);
        array_reset_keeping_memory(*radii);
        stenosis_ring_profile(tree, lookup, st, *centers, *radii);
        if centers.count < 2 continue;
        color := severity_band_color(severity_band(st.severity_pct));
        sweep_sleeve(out, centers, radii, color);
    }
}

#scope_file

Tree :: struct {
    built: bool;
    lines: [SEGMENT_COUNT] Centerline;
    cum:   [SEGMENT_COUNT][..] float;   // arc lengths per point
}

trees: [2] Tree;
active_dominance := Dominance.RIGHT;

tree_for :: (d: Dominance) -> *Tree {
    tree := *trees[cast(int) d];
    if !tree.built {
        tree.built = true;   // before building: branches sample their parents in this tree
        build_tree(tree, d);
    }
    return tree;
}

tree_sample :: (tree: *Tree, s: Segment, t: float) -> position: Vector3, tangent: Vector3, radius: float {
    index := cast(int) s;
    if index <= 0 || index >= SEGMENT_COUNT return .{}, .{0, 1, 0}, 0;
    c := *tree.lines[index];
    if !c.built || c.points.count < 2 return .{}, .{0, 1, 0}, 0;
    cum := tree.cum[index];
    target := clamp(t, 0, 1) * c.length_mm;
    n := c.points.count;
    if target >= c.length_mm {
        return c.points[n - 1], normalize(c.points[n - 1] - c.points[n - 2]), c.radii[n - 1];
    }
    lo := 0;
    hi := n - 1;
    while hi - lo > 1 {
        mid := (lo + hi) / 2;
        if cum[mid] <= target lo = mid; else hi = mid;
    }
    span := cum[hi] - cum[lo];
    u := ifx span > 0 then (target - cum[lo]) / span else 0.0;
    p := lerp(c.points[lo], c.points[hi], u);
    r := lerp(c.radii[lo], c.radii[hi], u);
    tangent := normalize(c.points[hi] - c.points[lo], fallback = .{0, 1, 0});
    return p, tangent, r;
}

// ---- Stenosis helpers: distances follow the vessel across continuation seams ----

// The stenoses of a Case grouped by segment, so a radius query only looks at the
// lesions that can reach it: those on the segment and on the two segments it
// continues from / into (a dip spans the seam). Temporary storage that points into
// c.stenoses: build one per call.
Stenosis_Lookup :: struct {
    on_segment: [SEGMENT_COUNT][..] *Stenosis;
}

stenosis_lookup :: (c: *Case) -> *Stenosis_Lookup {
    lookup := New(Stenosis_Lookup,, temp);
    for * lookup.on_segment  it.allocator = temp;
    for * c.stenoses {
        index := cast(int) it.segment;
        if index > 0 && index < SEGMENT_COUNT  array_add(*lookup.on_segment[index], it);
    }
    return lookup;
}

// Per segment: itself, the segment it continues from and the one it continues into
// (NONE when missing; lookup.on_segment[NONE] is always empty).
SEGMENT_NEIGHBOURS :: #run segment_neighbours();

segment_neighbours :: () -> [SEGMENT_COUNT][3] Segment {
    result: [SEGMENT_COUNT][3] Segment;
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        result[it] = .[s, segment_continued_from(s), segment_continuation(s)];
    }
    return result;
}

// Signed path distance in mm from (s, t) to stenosis st, which lies on s or on one
// of its SEGMENT_NEIGHBOURS; false if that neighbour is not built.
path_distance :: (tree: *Tree, s: Segment, t: float, st: *Stenosis) -> float, bool {
    len := tree.lines[cast(int) s].length_mm;
    if st.segment == s return (t - st.t) * len, true;
    other := *tree.lines[cast(int) st.segment];
    if !other.built return 0, false;
    if st.segment == SEGMENT_NEIGHBOURS[cast(int) s][1]  return t * len + (1 - st.t) * other.length_mm, true;
    return -((1 - t) * len + st.t * other.length_mm), true;
}

apply_stenoses :: (tree: *Tree, lookup: *Stenosis_Lookup, s: Segment, t: float, healthy: float) -> float {
    r := healthy;
    index := cast(int) s;
    if index <= 0 || index >= SEGMENT_COUNT return r;
    for neighbour: SEGMENT_NEIGHBOURS[index] {
        for st: lookup.on_segment[cast(int) neighbour] {
            d, ok := path_distance(tree, s, t, st);
            if !ok continue;
            half := max(st.length_mm, 0.5) * 0.5;
            if abs(d) >= half continue;
            w := 0.5 * (1 + cos(PI * d / half));
            target := max(healthy * (1 - clamp(st.severity_pct, 0, 100) / 100), STENOSIS_MIN_RADIUS);
            r = min(r, healthy - (healthy - target) * w);
        }
    }
    return r;
}

// Appends segment s as a tube to out; returns the frame normal at its end (the next
// segment of the vessel starts from it, so the seam doesn't twist).
coronary_segment_tube :: (tree: *Tree, lookup: *Stenosis_Lookup, s: Segment, color: Vector4, start_normal: Vector3, out: *Mesh_Data) -> end_normal: Vector3 {
    cl := *tree.lines[cast(int) s];
    ts: [..] float;
    ts.allocator = temp;
    ring_parameters(tree, lookup, s, cl.length_mm, *ts);
    rings: [..] Tube_Ring;
    rings.allocator = temp;
    array_reserve(*rings, ts.count);
    for t: ts {
        p, _, r := tree_sample(tree, s, t);
        array_add(*rings, .{p, apply_stenoses(tree, lookup, s, t, r), color});
    }
    sides := CORONARY_SIDES;
    is_end := segment_continuation(s) == .NONE;
    return tube_sweep(out, rings, sides, start_normal, cap_start = false, cap_end = is_end);
}

// Whether the dip of st, on a segment s continues from / into, reaches into s far
// enough to change its rings (ring_parameters densifies up to half + 0.5 mm).
dip_reaches :: (tree: *Tree, s: Segment, st: *Stenosis) -> bool {
    d0, ok := path_distance(tree, s, 0, st);
    if !ok return false;
    reach := max(st.length_mm, 0.5) * 0.5 + 0.5 + 0.01;
    return d0 < reach && d0 + tree.lines[cast(int) s].length_mm > -reach;
}

coronary_color :: (perf: [] Perfusion_State, s: Segment, perfusion_overlay: bool) -> Vector4 {
    if !perfusion_overlay return CORONARY_VESSEL_COLOR;
    state := ifx cast(int) s < perf.count then perf[cast(int) s] else .NORMAL;
    return perfusion_color(state);
}

stenosis_key :: (key: u64, st: *Stenosis) -> u64 {
    k := key_mix(key, st.segment);
    k  = key_mix(k, st.t);
    k  = key_mix(k, st.severity_pct);
    k  = key_mix(k, st.length_mm);
    return k;
}

// Ring parameters: uniform (~0.8 mm) plus dense rings inside stenosis dips.
ring_parameters :: (tree: *Tree, lookup: *Stenosis_Lookup, s: Segment, len: float, out: *[..] float) {
    array_reset_keeping_memory(out);
    n := max(16, cast(int) (len / 0.8) + 1);
    for 0..n  array_add(out, cast(float) it / cast(float) n);

    index := cast(int) s;
    if index <= 0 || index >= SEGMENT_COUNT return;
    added := false;
    for neighbour: SEGMENT_NEIGHBOURS[index] {
        for st: lookup.on_segment[cast(int) neighbour] {
            // Only the part of the dip that lies on this segment.
            d0, ok := path_distance(tree, s, 0, st);
            if !ok continue;
            reach := max(st.length_mm, 0.5) * 0.5 + 0.5;
            // d(t) = d0 + t * len; dense where |d| < reach.
            t_lo := clamp((-reach - d0) / len, 0, 1);
            t_hi := clamp(( reach - d0) / len, 0, 1);
            if t_hi <= t_lo continue;
            step := min(reach / 12, 0.35) / len;
            t := t_lo;
            while t < t_hi {
                array_add(out, t);
                t += step;
            }
            added = true;
        }
    }
    if added  sort_and_dedupe(out, 0.02 / max(len, 1));
}

sort_and_dedupe :: (values: *[..] float, min_gap: float) {
    quick_sort(values.*, (a: float, b: float) -> s64 { return ifx a < b then -1 else ifx a > b then 1 else 0; });
    w := 1;
    for i: 1..values.count - 1 {
        if values.*[i] - values.*[w - 1] > min_gap {
            values.*[w] = values.*[i];
            w += 1;
        }
    }
    values.count = w;
    if values.*[w - 1] < 1  array_add(values, 1);
}

#import "Sort";

// Walks `d_mm` along the vessel from (s, t), across continuation seams (both
// ways). Stops at a vessel end. Returns the segment and t reached.
walk_along :: (tree: *Tree, s: Segment, t: float, d_mm: float) -> Segment, float {
    seg := s;
    len := max(tree.lines[cast(int) seg].length_mm, 0.001);
    pos := t * len + d_mm;
    for 1..8 {
        if pos < 0 {
            prev := segment_continued_from(seg);
            if prev == .NONE || !tree.lines[cast(int) prev].built return seg, 0;
            seg = prev;
            len = max(tree.lines[cast(int) seg].length_mm, 0.001);
            pos += len;
        } else if pos > len {
            next := segment_continuation(seg);
            if next == .NONE || !tree.lines[cast(int) next].built return seg, 1;
            pos -= len;
            seg = next;
            len = max(tree.lines[cast(int) seg].length_mm, 0.001);
        } else {
            break;
        }
    }
    return seg, clamp(pos / len, 0, 1);
}

stenosis_ring_profile :: (tree: *Tree, lookup: *Stenosis_Lookup, st: *Stenosis, centers: *[..] Vector3, radii: *[..] float) {
    half := max(st.length_mm, 0.5) * 0.5 + STENOSIS_RING_OVERHANG;
    n := max(12, cast(int) (2 * half / 0.3));
    for i: 0..n {
        d := -half + 2 * half * cast(float) i / cast(float) n;
        s, t := walk_along(tree, st.segment, st.t, d);
        p, _, r := tree_sample(tree, s, t);
        if centers.count && length(p - centers.*[centers.count - 1]) < 0.05 continue;   // clamped at a vessel end
        array_add(centers, p);
        array_add(radii, apply_stenoses(tree, lookup, s, t, r) + STENOSIS_RING_GAP);
    }
}

// Outer surface through centers/radii plus annular ends down to the vessel
// surface (radius - gap - a little), so the sleeve is a closed-looking collar.
sweep_sleeve :: (out: *Mesh_Data, centers: [] Vector3, radii: [] float, color: Vector4) {
    SIDES :: 32;
    rings := NewArray(centers.count, Tube_Ring,, temp);
    for centers  rings[it_index] = .{it, radii[it_index], color};
    seed := perpendicular_to(normalize(centers[1] - centers[0], fallback = .{0, 1, 0}));
    end_n := tube_sweep(out, rings, SIDES, seed);

    last := centers.count - 1;
    t0 := normalize(centers[1] - centers[0], fallback = .{0, 1, 0});
    t1 := normalize(centers[last] - centers[last - 1], fallback = .{0, 1, 0});
    n0 := normalize(seed - t0 * dot(seed, t0));
    inset := STENOSIS_RING_GAP + 0.08;
    add_annulus(out, centers[0], -t0, n0, radii[0], max(radii[0] - inset, 0.05), SIDES, color, flip = true);
    add_annulus(out, centers[last], t1, end_n, radii[last], max(radii[last] - inset, 0.05), SIDES, color, flip = false);
}

// A flat ring facing `normal` between inner and outer radius, with the same
// angular layout as tube_sweep's ring (frame n, cross(t, n)). flip for the start end.
add_annulus :: (out: *Mesh_Data, center: Vector3, normal: Vector3, n: Vector3, outer: float, inner: float, sides: int, color: Vector4, flip: bool) {
    t := ifx flip then -normal else normal;
    b := cross(t, n);
    base := cast(u32) out.vertices.count;
    for k: 0..sides - 1 {
        angle := TAU * cast(float) k / cast(float) sides;
        dir := n * cos(angle) + b * sin(angle);
        array_add(*out.vertices, .{center + dir * outer, normal, color});
        array_add(*out.vertices, .{center + dir * inner, normal, color});
    }
    S := cast(u32) sides;
    for k: 0..S - 1 {
        k1 := (k + 1) % S;
        o0 := base + 2 * k; i0 := o0 + 1;
        o1 := base + 2 * k1; i1 := o1 + 1;
        if flip array_add(*out.indices, o0, i0, o1,  o1, i0, i1);
        else    array_add(*out.indices, o0, o1, i0,  o1, i1, i0);
    }
}

// ---- Centreline construction ----

SURFACE_GAP :: 0.3;   // mm between the epicardium and the vessel wall
CORONARY_SIDES :: 24; // around every coronary tube (and its hover highlight)

Start_Kind :: enum u8 { RIGHT_OSTIUM; LEFT_OSTIUM; BRANCH; }

Piece :: struct {
    segment:      Segment;
    end_fraction: float;   // of the whole vessel length; < 0: -(arc length in mm) from the start
    r0, r1:       float;
}

// Segments that are the same in both dominances (the left tree copies them).
SHARED_SEGMENTS :: Segment.[.LM, .LAD_PROX, .LAD_MID, .LAD_DIST, .D1, .D1A, .D2, .D2A, .IM];

// Knots are heart-local (y, theta): y in mm along the long axis, theta in degrees
// around it (0 anterior, 90 patient's left, -90 right, +-180 posterior). See
// heart_local_surface_hit. Measured landmarks of this heart: the right AV groove
// runs y 36 (theta -28) .. 4.5 (theta -105) .. 20 at the crux (theta -131); the
// left AV groove runs down y 37.5 (theta 86) .. 33.5 (theta 119) .. 28 (theta
// 150), then y 26-30 round the back to theta -152; the posterior
// IV groove from the crux down: (0, -126.5), (-20, -113.5), (-35, -95.5).
build_tree :: (tree: *Tree, d: Dominance) {
    for 1..SEGMENT_COUNT - 1 {
        s := cast(Segment) it;
        c := *tree.lines[it];
        c.segment  = s;
        c.built    = segment_exists(s, d);
        c.parent, c.parent_t = segment_parent(s);
    }

    if d == .RIGHT {
        build_left_anterior(tree);
    } else {
        right := tree_for(.RIGHT);
        for s: SHARED_SEGMENTS {
            i := cast(int) s;
            array_copy(*tree.lines[i].points, right.lines[i].points);
            array_copy(*tree.lines[i].radii,  right.lines[i].radii);
            array_copy(*tree.cum[i],          right.cum[i]);
            tree.lines[i].length_mm = right.lines[i].length_mm;
        }
    }

    if d == .RIGHT {
        // Dominant RCA: right AV groove, round the acute margin, to the crux.
        build_vessel(tree, .RIGHT_OSTIUM, .NONE, .AV,
            .[.{36, -28}, .{30, -50}, .{20, -72}, .{10, -94}, .{5.5, -110}, .{5, -118}, .{5, -126}],
            .[.{.RCA_PROX, 0.30, 1.9, 1.7}, .{.RCA_MID, 0.64, 1.7, 1.5}, .{.RCA_DIST, 1.0, 1.5, 1.3}], snap_knots = 5);
        // PDA (4): turns down the posterior interventricular groove at the crux.
        build_vessel(tree, .BRANCH, .RCA_DIST, .IV,
            .[.{-4, -124.5}, .{-10, -121}, .{-20, -113.5}, .{-32, -100}, .{-40, -87}],
            .[.{.PDA, 1.0, 1.1, 0.7}], takeoff_deg = 80);
        // RPL (16): on past the crux, below the posterior AV groove, over the
        // inferior LV wall, giving 16a / 16b and ending in 16c.
        build_vessel(tree, .BRANCH, .RCA_DIST, .NONE,
            .[.{5.5, -138}, .{5, -150}, .{3.5, -161}, .{1, -171}],
            .[.{.RPL, 1.0, 1.15, 0.95}], takeoff_deg = 18);
        build_vessel(tree, .BRANCH, .RPL, .NONE,
            .[.{0, -149}, .{-12, -152}, .{-24, -154}, .{-32, -155}],
            .[.{.RPL1, 1.0, 0.85, 0.6}]);
        build_vessel(tree, .BRANCH, .RPL, .NONE,
            .[.{-3, -160}, .{-14, -163}, .{-24, -165}, .{-30, -166}],
            .[.{.RPL2, 1.0, 0.85, 0.6}]);
        build_vessel(tree, .BRANCH, .RPL, .NONE,
            .[.{-6, -178}, .{-16, -182}, .{-28, -184}],
            .[.{.RPL3, 1.0, 0.8, 0.6}]);
    } else {
        // Non-dominant RCA: smaller, ends on the inferior wall past the acute margin.
        build_vessel(tree, .RIGHT_OSTIUM, .NONE, .AV,
            .[.{36, -28}, .{30, -50}, .{20, -72}, .{10, -94}, .{6, -108}],
            .[.{.RCA_PROX, 0.36, 1.5, 1.35}, .{.RCA_MID, 0.76, 1.35, 1.1}, .{.RCA_DIST, 1.0, 1.1, 0.8}]);
    }

    // Left circumflex: curves back into the left AV groove.
    if d == .RIGHT {
        build_vessel(tree, .BRANCH, .LM, .AV,
            .[.{37.5, 86}, .{37.5, 95}, .{37, 104}, .{35.5, 112}, .{33.5, 119}, .{31.5, 127}, .{29.5, 136}, .{28.5, 146}],
            .[.{.CX_PROX, -23, 1.8, 1.6}, .{.CX_DIST, 1.0, 1.6, 1.0}], takeoff_deg = 36, free_knots = 3);
    } else {
        // Dominant CX: on along the posterior AV groove to the crux.
        build_vessel(tree, .BRANCH, .LM, .AV,
            .[.{37.5, 86}, .{37.5, 95}, .{37, 104}, .{35.5, 112}, .{33.5, 119}, .{31.5, 127}, .{29.5, 136}, .{28, 150}, .{26, 170}, .{27, -170}, .{29.5, -152}, .{24, -141}, .{17.5, -134.5}, .{13, -131.5}],
            .[.{.CX_PROX, -23, 2.0, 1.85}, .{.CX_DIST, 1.0, 1.85, 1.25}], takeoff_deg = 36, snap_knots = 10, free_knots = 3);
    }
    // OM1 (12a) at the end of CX prox, down the lateral LV wall.
    build_vessel(tree, .BRANCH, .CX_PROX, .NONE,
        .[.{16, 106}, .{-4, 107}, .{-24, 108}, .{-42, 106}],
        .[.{.OM1, 1.0, 1.15, 0.8}]);

    if d == .RIGHT {
        // OM2 (12b) and the small left posterolaterals 14/14a/14b off the short CX dist.
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{12, 118}, .{-8, 121}, .{-28, 122}, .{-42, 121}],
            .[.{.OM2, 1.0, 1.0, 0.7}]);
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{10, 128}, .{-6, 132}, .{-20, 135}, .{-30, 136}],
            .[.{.LPL1, 1.0, 0.85, 0.6}]);
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{12, 139}, .{-2, 143}, .{-14, 146}, .{-22, 147}],
            .[.{.LPL2, 1.0, 0.8, 0.6}]);
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{14, 148}, .{2, 152}, .{-8, 155}, .{-15, 156}],
            .[.{.LPL3, 1.0, 0.75, 0.55}]);
    } else {
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{14, 121}, .{-6, 126}, .{-26, 129}, .{-42, 130}],
            .[.{.OM2, 1.0, 1.1, 0.75}]);
        // 14/14a/14b over the inferolateral and inferior LV wall (the RPL territory
        // in right dominance).
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{12, 177}, .{-4, 179}, .{-20, 180}, .{-32, 181}],
            .[.{.LPL1, 1.0, 1.0, 0.7}]);
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{14, -158}, .{0, -159}, .{-14, -160}, .{-26, -161}],
            .[.{.LPL2, 1.0, 0.95, 0.65}]);
        build_vessel(tree, .BRANCH, .CX_DIST, .NONE,
            .[.{14, -147}, .{2, -149}, .{-10, -150}, .{-20, -151}],
            .[.{.LPL3, 1.0, 0.9, 0.6}]);
        // L-PDA (15): from the crux down the posterior interventricular groove.
        build_vessel(tree, .BRANCH, .CX_DIST, .IV,
            .[.{2, -129}, .{-10, -121}, .{-20, -113.5}, .{-32, -100}, .{-40, -87}],
            .[.{.LPDA, 1.0, 1.15, 0.7}]);
    }

    for 1..SEGMENT_COUNT - 1 {
        c := *tree.lines[it];
        if !c.built { array_reset(*c.points); array_reset(*c.radii); c.length_mm = 0; continue; }
        polyline_cumulative_lengths(c.points, *tree.cum[it]);
        c.length_mm = tree.cum[it][tree.cum[it].count - 1];
    }
}

// Left main, LAD with its diagonals, and the intermediate: the same in both dominances.
build_left_anterior :: (tree: *Tree) {
    // Left main: from the left sinus, behind the pulmonary trunk and below the
    // left atrial appendage, to the bifurcation.
    build_vessel(tree, .LEFT_OSTIUM, .NONE, .NONE,
        .[.{43, 76.5}, .{36, 77}],
        .[.{.LM, 1.0, 2.2, 1.9}]);
    // LAD: comes forward round the left of the pulmonary root, joins the anterior
    // interventricular groove below it and runs down to the apex.
    build_vessel(tree, .BRANCH, .LM, .IV,
        .[.{31, 77}, .{27, 75.5}, .{22, 70.5}, .{17, 63}, .{10, 43}, .{-6, 23}, .{-26, 5}, .{-40, -14}, .{-54, -12}, .{-64, 0}],
        .[.{.LAD_PROX, 0.27, 1.9, 1.6}, .{.LAD_MID, 0.59, 1.6, 1.3}, .{.LAD_DIST, 1.0, 1.3, 0.8}], takeoff_deg = 0, free_knots = 4);
    // Intermediate (12): straight down the anterolateral wall, between the LAD
    // with its diagonals and the CX with its obtuse marginals.
    build_vessel(tree, .BRANCH, .LM, .NONE,
        .[.{34, 83}, .{26, 88}, .{14, 92}, .{0, 93}, .{-12, 94}, .{-22, 95}],
        .[.{.IM, 1.0, 1.0, 0.75}], takeoff_deg = 8);
    // Diagonals fan over the anterolateral LV, roughly parallel: D1 (9) at the
    // 6/7 junction, D1a (9a) from mid 7, D2 (10) at the 7/8 transition, D2a (10a)
    // from proximal 8.
    build_vessel(tree, .BRANCH, .LAD_PROX, .NONE,
        .[.{4, 50}, .{-10, 64}, .{-24, 74}, .{-34, 80}],
        .[.{.D1, 1.0, 1.1, 0.8}]);
    build_vessel(tree, .BRANCH, .LAD_MID, .NONE,
        .[.{-10, 40}, .{-22, 52}, .{-32, 60}, .{-40, 65}],
        .[.{.D1A, 1.0, 0.95, 0.7}]);
    build_vessel(tree, .BRANCH, .LAD_MID, .NONE,
        .[.{-32, 36}, .{-42, 48}, .{-50, 56}],
        .[.{.D2, 1.0, 0.95, 0.7}]);
    build_vessel(tree, .BRANCH, .LAD_DIST, .NONE,
        .[.{-46, 30}, .{-54, 40}, .{-60, 46}],
        .[.{.D2A, 1.0, 0.8, 0.6}]);
}

// Builds one vessel (one smooth curve) and splits it into SYNTAX segments.
//
// The knots, in heart-local (y, theta), are snapped into the groove and draped
// over the epicardium. The vessel starts at an ostium on the aortic sinus, or
// for BRANCH at the parent's point at parent_t of the first piece, with a
// Hermite lead-in whose start tangent is the parent's tangent (branches) or the
// outward-and-down direction from the aortic wall (ostia). The whole curve is
// then smoothed and draped onto surface + radius a few times so it has no kinks.
// snap_knots >= 0 snaps only that many knots (and the route up to the last of
// them) into the groove; the rest are free (e.g. where the CX leaves the AV
// groove for the crux). free_knots leaves the first knots (and the route up to
// the next one) free, e.g. where the LAD comes round the pulmonary root into the
// anterior IV groove.
build_vessel :: (tree: *Tree, start: Start_Kind, from: Segment, groove: Groove, knots: [] Vector2, pieces: [] Piece,
                  takeoff_deg := MAX_TAKEOFF_DEG, snap_knots := -1, free_knots := 0) {
    knots3: [..] Vector3;
    knots3.allocator = temp;

    start_point, start_tangent: Vector3;
    start_offset := 0.0;

    if start == .BRANCH {
        _, parent_t := segment_parent(pieces[0].segment);
        p, t, pr := tree_sample(tree, from, parent_t);
        start_point   = p;
        start_tangent = t;
        start_offset  = pr + SURFACE_GAP;
        y, theta := heart_local_cylinder_coords(model_to_heart(p));
        array_add(*knots3, .{y, theta, 0});
    } else {
        start_point, start_tangent = coronary_ostium(start, pieces[0].r0);
    }
    for knots  array_add(*knots3, .{it.x, unwrap_near(it.y, ifx knots3.count then knots3[knots3.count - 1].y else it.y), 0});

    // Snap knots into the groove, then interpolate (y, theta) and snap again.
    first_snapped := 1 + free_knots;   // the branch point / the first knot below the ostium stay put
    last_snapped := knots3.count - 1;
    if snap_knots >= 0  last_snapped = min(last_snapped, (knots3.count - knots.count) + snap_knots - 1);
    for first_snapped..last_snapped  knots3[it] = snap_param(groove, knots3[it], 10, 12);

    PER_SPAN :: 12;
    params: [..] Vector3;
    params.allocator = temp;
    catmull_rom_sample(knots3, PER_SPAN, *params);
    if groove != .NONE {
        last_param := ifx last_snapped >= knots3.count - 1 then params.count - 1 else last_snapped * PER_SPAN;
        first_param := ifx free_knots > 0 then first_snapped * PER_SPAN else 1;
        for * params  if it_index >= first_param && it_index <= last_param  it.* = snap_param(groove, it.*, 3, 4);
        smooth_params(params, first_fixed = start == .BRANCH);
    }

    route: [..] Vector3;
    route.allocator = temp;
    NOMINAL_OFFSET :: 1.6;
    for params {
        q := heart_local_surface_hit(it.x, it.y);
        q  = heart_local_project(q, NOMINAL_OFFSET);
        array_add(*route, heart_to_model(q));
    }
    route_cum: [..] float;
    route_cum.allocator = temp;
    polyline_cumulative_lengths(route, *route_cum);
    route_len := route_cum[route_cum.count - 1];
    route_tangent :: (route: [] Vector3, cum: [] float, s: float) -> Vector3 {
        total := cum[cum.count - 1];
        a := polyline_at(route, cum, max(s - 1.5, 0));
        b := polyline_at(route, cum, min(s + 1.5, total));
        return normalize(b - a);
    }

    // Lead-in: Hermite from the start into the route at s_join. Branches join
    // later the more they turn away from the parent.
    s_join := 0.0;
    if start == .BRANCH {
        c := dot(start_tangent, route_tangent(route, route_cum, min(8.0, route_len)));
        s_join = clamp(5 + 10 * (1 - c), 5, 16);
    }
    s_join = min(s_join, route_len * 0.5);
    p1 := polyline_at(route, route_cum, s_join);
    t1 := route_tangent(route, route_cum, s_join);
    chord := length(p1 - start_point);
    if start == .BRANCH {
        // Peel off the parent: start along its tangent, turned toward the
        // branch by at most takeoff_deg.
        start_tangent = turn_toward(start_tangent, p1 - start_point, takeoff_deg);
    }
    m0 := start_tangent * chord;
    m1 := t1 * chord;

    dense: [..] Vector3;
    dense.allocator = temp;
    steps := max(8, cast(int) (chord / 0.5));
    for i: 0..steps - 1 {
        u := cast(float) i / steps;
        // Quintic Hermite with zero curvature at both ends (G2 with the parent).
        u3 := u * u * u; u4 := u3 * u; u5 := u4 * u;
        h0 := 1 - 10*u3 + 15*u4 - 6*u5;
        h1 := u - 6*u3 + 8*u4 - 3*u5;
        h4 := -4*u3 + 7*u4 - 3*u5;
        h5 := 10*u3 - 15*u4 + 6*u5;
        array_add(*dense, start_point * h0 + m0 * h1 + m1 * h4 + p1 * h5);
    }
    lead_len := polyline_length(dense) + length(p1 - dense[dense.count - 1]);
    array_add(*dense, p1);
    for route_cum  if it > s_join + 0.25  array_add(*dense, route[it_index]);

    // Uniform ~1 mm polyline, smoothed and draped a few times.
    curve: [..] Vector3;
    curve.allocator = temp;
    {
        cum: [..] float;
        cum.allocator = temp;
        polyline_cumulative_lengths(dense, *cum);
        total := cum[cum.count - 1];
        n := max(16, cast(int) total);
        for i: 0..n  array_add(*curve, polyline_at(dense, cum, total * cast(float) i / n));
    }
    SMOOTH_ITERATIONS :: 12;
    ramp := max(2, cast(int) lead_len);   // ~1 mm per point
    for round: 0..3 {
        if round > 0  smooth_polyline(curve, ramp, SMOOTH_ITERATIONS);
        drape_vessel(curve, start, start_offset, lead_len, pieces);
        resample_uniform(curve);
    }

    // Split into SYNTAX segments, ~1 mm samples, and drape once more.
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(curve, *cum);
    total := cum[cum.count - 1];

    s_begin := 0.0;
    prev_last := start_point;
    for piece: pieces {
        s_end := piece_end(piece, total);
        seg_len := s_end - s_begin;
        n := max(16, cast(int) (seg_len / 1.0) + 1);   // intervals
        cl := *tree.lines[cast(int) piece.segment];
        array_reset(*cl.points);
        array_reset(*cl.radii);
        for i: 0..n {
            u := cast(float) i / cast(float) n;
            array_add(*cl.points, polyline_at(curve, cum, s_begin + seg_len * u));
            array_add(*cl.radii, lerp(piece.r0, piece.r1, u));
        }
        cl.points[0] = prev_last;
        for i: 1..n {
            s := s_begin + seg_len * cast(float) i / cast(float) n;
            cl.points[i] = drape_point(cl.points[i], s, cl.radii[i], start, start_offset, lead_len);
        }
        resample_uniform(cl.points);
        prev_last = cl.points[cl.points.count - 1];
        polyline_cumulative_lengths(cl.points, *tree.cum[cast(int) piece.segment]);
        cl.length_mm = tree.cum[cast(int) piece.segment][cl.points.count - 1];
        s_begin = s_end;
    }
}

piece_end :: (piece: Piece, total: float) -> float {
    if piece.end_fraction < 0 return min(-piece.end_fraction, total);
    return piece.end_fraction * total;
}

// Healthy radius at arc length s of a vessel of length total.
vessel_radius :: (pieces: [] Piece, s: float, total: float) -> float {
    begin := 0.0;
    for pieces {
        end := piece_end(it, total);
        if s <= end || it_index == pieces.count - 1 {
            span := end - begin;
            k := ifx span > 0 then clamp((s - begin) / span, 0, 1) else 0.0;
            return lerp(it.r0, it.r1, k);
        }
        begin = end;
    }
    return pieces[pieces.count - 1].r1;
}

// Puts a centreline point at surface + radius + gap. Branches start at the
// parent's offset (inside the parent tube) and blend to their own over
// BRANCH_BLEND mm. Along an ostial lead-in points are only pushed out, never
// pulled down, so the vessel can leave the aortic wall.
BRANCH_BLEND :: 6.0;
drape_point :: (p: Vector3, s: float, radius: float, start: Start_Kind, start_offset: float, lead_len: float) -> Vector3 {
    offset := radius + SURFACE_GAP;
    if start == .BRANCH && s < BRANCH_BLEND {
        k := s / BRANCH_BLEND;
        offset = lerp(start_offset, offset, k * k * (3 - 2 * k));
    }
    if start != .BRANCH && s < lead_len {
        if myocardium_surface_distance(p) < offset  return myocardium_project(p, offset);
        return p;
    }
    return myocardium_project(p, offset);
}

drape_vessel :: (curve: [] Vector3, start: Start_Kind, start_offset: float, lead_len: float, pieces: [] Piece) {
    total := polyline_length(curve);
    s := 0.0;
    prev := curve[0];
    for i: 1..curve.count - 1 {
        s += length(curve[i] - prev);
        prev = curve[i];
        curve[i] = drape_point(curve[i], s, vessel_radius(pieces, s, total), start, start_offset, lead_len);
    }
}

// Laplacian smoothing of everything past the first `ramp` points (the designed
// lead-in, which keeps its start tangent), fading in over a few points, so kinks
// along the snapped route are ironed out. The last point stays put.
smooth_polyline :: (points: [] Vector3, ramp: int, iterations: int) {
    if points.count < 3 return;
    tmp := NewArray(points.count, Vector3,, temp);
    for 1..iterations {
        for points  tmp[it_index] = it;
        for i: 1..points.count - 2 {
            k := clamp(cast(float) (i - ramp) / 6.0, 0, 1);
            w := 0.5 * k * k * (3 - 2 * k);
            points[i] = tmp[i] * (1 - w) + (tmp[i - 1] + tmp[i + 1]) * (w * 0.5);
        }
    }
}

// Unit vector `from` rotated toward `to` by at most max_deg.
MAX_TAKEOFF_DEG :: 30.0;
turn_toward :: (from: Vector3, to: Vector3, max_deg: float) -> Vector3 {
    a := normalize(from, fallback = .{0, 1, 0});
    b := normalize(to, fallback = a);
    angle := acos(clamp(dot(a, b), -1, 1));
    limit := max_deg * PI / 180;
    if angle <= limit return b;
    side := b - a * dot(a, b);
    if length_squared(side) < 0.000001 return a;
    side = normalize(side);
    return a * cos(limit) + side * sin(limit);
}

// Redistributes the points evenly by arc length along their own polyline,
// keeping both endpoints exactly.
resample_uniform :: (points: [] Vector3) {
    if points.count < 3 return;
    copy := array_copy(points,, temp);
    cum: [..] float;
    cum.allocator = temp;
    polyline_cumulative_lengths(copy, *cum);
    total := cum[cum.count - 1];
    last := points.count - 1;
    for i: 1..last - 1  points[i] = polyline_at(copy, cum, total * cast(float) i / cast(float) last);
}

// Picks the branch of theta closest to `near` (degrees).
unwrap_near :: (theta: float, near: float) -> float {
    t := theta;
    while t - near > 180  t -= 360;
    while near - t > 180  t += 360;
    return t;
}

// Moves (y, theta) so the surface point lies on the groove line. AV grooves
// are found by varying y, IV grooves by varying theta. Keeps the input when
// no crossing is found inside the window.
snap_param :: (groove: Groove, param: Vector3, y_window: float, theta_window: float) -> Vector3 {
    if groove == .NONE return param;
    eval :: (groove: Groove, y: float, theta: float) -> float {
        return groove_field(groove, heart_local_surface_hit(y, theta));
    }
    along_y := groove == .AV;
    center := ifx along_y then param.x else param.y;
    window := ifx along_y then y_window else theta_window;
    STEPS :: 8;
    best := center;
    best_dist := FLOAT32_MAX;
    prev_x := center - window;
    prev_f := ifx along_y then eval(groove, prev_x, param.y) else eval(groove, param.x, prev_x);
    for i: 1..STEPS {
        x := center - window + 2 * window * cast(float) i / STEPS;
        f := ifx along_y then eval(groove, x, param.y) else eval(groove, param.x, x);
        if (prev_f < 0) != (f < 0) {
            lo := prev_x; hi := x; flo := prev_f;
            for 1..8 {
                mid := (lo + hi) * 0.5;
                fm := ifx along_y then eval(groove, mid, param.y) else eval(groove, param.x, mid);
                if (fm < 0) == (flo < 0) { lo = mid; flo = fm; } else hi = mid;
            }
            root := (lo + hi) * 0.5;
            if abs(root - center) < best_dist { best_dist = abs(root - center); best = root; }
        }
        prev_x = x;
        prev_f = f;
    }
    if along_y return .{best, param.y, 0};
    return .{param.x, best, 0};
}

smooth_params :: (params: [] Vector3, first_fixed: bool) {
    if params.count < 5 return;
    tmp := NewArray(params.count, Vector3,, temp);
    for 1..6 {
        for params tmp[it_index] = it;
        for i: 1..params.count - 2 {
            a := tmp[max(i - 2, 0)]; b := tmp[i - 1]; c := tmp[i]; d := tmp[i + 1]; e := tmp[min(i + 2, params.count - 1)];
            params[i] = (a + b * 2 + c * 2 + d * 2 + e) * (1.0 / 8.0);
        }
        if first_fixed  params[0] = tmp[0];
    }
}


// Ostium in the aortic sinus, at the lowest height where the vessel, leaving
// the wall, rests on the epicardium (centre at radius + gap from the surface)
// right where the root comes out of the heart. Returns the point (buried in
// the aortic wall, so the tube's open start is hidden) and the start tangent:
// out of the wall along the epicardium, turned down toward the groove.
OSTIUM_BURY      :: 0.8;    // mm deeper than the vessel radius inside the (flared) aortic wall, so the open start stays hidden
OSTIUM_MAX_ABOVE :: 12.0;   // mm above the root junction, at most
coronary_ostium :: (kind: Start_Kind, radius: float) -> Vector3, Vector3 {
    dir_local := ifx kind == .RIGHT_OSTIUM then Vector3.{-0.7, 0, 0.7} else Vector3.{0.95, 0, -0.1};
    dir := heart_to_model(normalize(dir_local));
    junction := aortic_root_junction_s(dir);

    point, n, t: Vector3;
    above := 0.0;
    while true {
        axis, tangent, r := aorta_frame(junction + above);
        t = tangent;
        n = normalize(dir - t * dot(dir, t));
        point = axis + n * (r + aortic_sinus_flare(above) - (radius + OSTIUM_BURY));
        if myocardium_surface_distance(point) >= radius + SURFACE_GAP || above >= OSTIUM_MAX_ABOVE break;
        above += 0.25;
    }
    g := myocardium_surface_normal(point);
    along := n - t * 0.35;
    along -= g * dot(along, g);
    // Halfway between square out of the wall and along the epicardium.
    tangent := ifx length_squared(along) > 0.01 then normalize(n + normalize(along)) else normalize(n - t * 0.7);
    return point, tangent;
}
