// Tube sweep along a sampled curve with rotation-minimizing (parallel-transport)
// frames, flat end caps, a UV sphere, and small curve helpers shared by the
// anatomy files.

Tube_Ring :: struct {
    center: Vector3;
    radius: float;
    color:  Vector4;
}

// Appends a tube through `rings` to `out`. Frames use the double-reflection
// rotation-minimizing method, so the surface never twists. `start_normal`, when
// non-zero, seeds the first frame (so continuing tubes line up); the returned
// vector is the transported normal at the last ring.
tube_sweep :: (out: *Mesh_Data, rings: [] Tube_Ring, sides: int,
               start_normal := Vector3.{}, cap_start := false, cap_end := false) -> end_normal: Vector3 {
    if rings.count < 2 || sides < 3 return start_normal;

    tangents := NewArray(rings.count, Vector3,, temp);
    for rings {
        a := rings[max(it_index - 1, 0)].center;
        b := rings[min(it_index + 1, rings.count - 1)].center;
        tangents[it_index] = normalize(b - a, fallback = .{0, 1, 0});
    }

    t0 := tangents[0];
    n := start_normal - t0 * dot(start_normal, t0);
    if length_squared(n) < 0.000001  n = perpendicular_to(t0);
    n = normalize(n);

    base := cast(u32) out.vertices.count;
    S    := cast(u32) sides;
    // The vertices and indices are written in place (the tubes have tens of thousands
    // of vertices; per-vertex appends dominate a debug build).
    array_reserve(*out.vertices, out.vertices.count + rings.count * sides + 2 * (sides + 1));
    array_reserve(*out.indices, out.indices.count + (rings.count - 1) * sides * 6 + 2 * sides * 3);
    array_resize(*out.vertices, out.vertices.count + rings.count * sides, initialize = false);
    vertex := out.vertices.data + base;
    around := NewArray(sides, Vector2,, temp);   // (cos, sin) per side
    for * around {
        angle := TAU * cast(float) it_index / cast(float) sides;
        it.* = .{cos(angle), sin(angle)};
    }

    for ring, i: rings {
        t := tangents[i];
        if i > 0 {
            // Double reflection (Wang et al. 2008).
            v1 := ring.center - rings[i - 1].center;
            c1 := dot(v1, v1);
            if c1 > 0.0000001 {
                tp := tangents[i - 1];
                rl := n  - v1 * (2 / c1 * dot(v1, n));
                tl := tp - v1 * (2 / c1 * dot(v1, tp));
                v2 := t - tl;
                c2 := dot(v2, v2);
                n = ifx c2 > 0.0000001 then rl - v2 * (2 / c2 * dot(v2, rl)) else rl;
            }
            n = normalize(n - t * dot(n, t), fallback = perpendicular_to(t));
        }
        b := cross(t, n);

        // Radius slope tilts the normals so stenosis dips shade correctly.
        slope := 0.0;
        {
            ia := max(i - 1, 0);
            ib := min(i + 1, rings.count - 1);
            ds := length(rings[ib].center - rings[ia].center);
            if ds > 0.0001  slope = (rings[ib].radius - rings[ia].radius) / ds;
        }

        for around {
            dir := n * it.x + b * it.y;
            vertex.position = ring.center + dir * ring.radius;
            vertex.normal   = normalize(dir - t * slope);
            vertex.color    = ring.color;
            vertex += 1;
        }
    }

    first_index := out.indices.count;
    array_resize(*out.indices, first_index + (rings.count - 1) * sides * 6, initialize = false);
    index := out.indices.data + first_index;
    for i: 0..cast(u32) rings.count - 2 {
        r0 := base + i * S;
        r1 := r0 + S;
        for k: 0..S - 1 {
            k1 := ifx k + 1 == S then 0 else k + 1;
            index[0] = r0 + k;  index[1] = r0 + k1; index[2] = r1 + k;
            index[3] = r0 + k1; index[4] = r1 + k1; index[5] = r1 + k;
            index += 6;
        }
    }

    if cap_start  add_cap(out, rings[0], -tangents[0], base, S, flip = true);
    if cap_end    add_cap(out, rings[rings.count - 1], tangents[rings.count - 1], base + cast(u32) (rings.count - 1) * S, S, flip = false);
    return n;
}

// Appends a UV sphere (outward normals, CCW).
mesh_add_sphere :: (out: *Mesh_Data, center: Vector3, radius: float, color: Vector4, stacks := 20, slices := 32) {
    base := cast(u32) out.vertices.count;
    for i: 0..stacks {
        phi := PI * cast(float) i / cast(float) stacks;
        for j: 0..slices - 1 {
            theta := TAU * cast(float) j / cast(float) slices;
            dir := Vector3.{sin(phi) * cos(theta), cos(phi), sin(phi) * sin(theta)};
            v: Vertex;
            v.position = center + dir * radius;
            v.normal   = dir;
            v.color    = color;
            array_add(*out.vertices, v);
        }
    }
    S := cast(u32) slices;
    for i: 0..cast(u32) stacks - 1 {
        for j: 0..S - 1 {
            j1 := (j + 1) % S;
            a := base + i * S + j;        b := base + i * S + j1;
            c := base + (i + 1) * S + j;  d := base + (i + 1) * S + j1;
            // theta grows toward +z from +x, phi grows downward: (a, b, c) faces outward.
            if i != 0           array_add(*out.indices, a, b, c);
            if i != stacks - 1  array_add(*out.indices, b, d, c);
        }
    }
}

perpendicular_to :: (t: Vector3) -> Vector3 {
    axis := ifx abs(t.y) < 0.9 then Vector3.{0, 1, 0} else Vector3.{1, 0, 0};
    return normalize(cross(axis, t));
}

// Centripetal-free uniform Catmull-Rom through `knots`, `per_span` samples per span.
catmull_rom_sample :: (knots: [] Vector3, per_span: int, out: *[..] Vector3) {
    if knots.count < 2 { if knots.count == 1 array_add(out, knots[0]); return; }
    for i: 0..knots.count - 2 {
        p0 := knots[max(i - 1, 0)];
        p1 := knots[i];
        p2 := knots[i + 1];
        p3 := knots[min(i + 2, knots.count - 1)];
        for s: 0..per_span - 1 {
            u  := cast(float) s / cast(float) per_span;
            u2 := u * u;
            u3 := u2 * u;
            p := (p1 * 2 + (p2 - p0) * u + (p0 * 2 - p1 * 5 + p2 * 4 - p3) * u2 + (p1 * 3 - p0 - p2 * 3 + p3) * u3) * 0.5;
            array_add(out, p);
        }
    }
    array_add(out, knots[knots.count - 1]);
}

polyline_length :: (points: [] Vector3) -> float {
    total := 0.0;
    for 1..points.count - 1  total += length(points[it] - points[it - 1]);
    return total;
}

// Position at arc length s along a polyline with cumulative lengths `cum`.
polyline_at :: (points: [] Vector3, cum: [] float, s: float) -> Vector3 {
    if points.count == 1 || s <= 0 return points[0];
    if s >= cum[cum.count - 1] return points[points.count - 1];
    lo := 0;
    hi := cum.count - 1;
    while hi - lo > 1 {
        mid := (lo + hi) / 2;
        if cum[mid] <= s lo = mid; else hi = mid;
    }
    span := cum[hi] - cum[lo];
    u := ifx span > 0 then (s - cum[lo]) / span else 0.0;
    return lerp(points[lo], points[hi], u);
}

polyline_cumulative_lengths :: (points: [] Vector3, out: *[..] float) {
    array_reset(out);
    array_reserve(out, points.count);
    total := 0.0;
    for points {
        if it_index > 0  total += length(it - points[it_index - 1]);
        array_add(out, total);
    }
}

#scope_file

add_cap :: (out: *Mesh_Data, ring: Tube_Ring, normal: Vector3, ring_base: u32, S: u32, flip: bool) {
    // Own vertices so the cap gets a flat normal.
    first := cast(u32) out.vertices.count;
    c: Vertex;
    c.position = ring.center;
    c.normal   = normal;
    c.color    = ring.color;
    array_add(*out.vertices, c);
    for k: 0..S - 1 {
        v := out.vertices[ring_base + k];
        v.normal = normal;
        array_add(*out.vertices, v);
    }
    for k: 0..S - 1 {
        a := first + 1 + k;
        b := first + 1 + (k + 1) % S;
        if flip  array_add(*out.indices, first, b, a);
        else     array_add(*out.indices, first, a, b);
    }
}
