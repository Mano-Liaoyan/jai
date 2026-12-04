// CPU ray picking: pure math, headless (compiled into the test executable, so no
// Vulkan / ImGui / Window_Creation / Input here). See docs/design.md §7 "Picking".
//
// Conventions:
//   - Screen coordinates are pixels with the origin at the top-left of the window.
//   - view / proj are the matrices given to the renderer (Frame_View): Math's
//     make_look_at_matrix and an OpenGL-style make_projection_matrix (y up, depth -1..1).
//   - Ray.dir is unit length; distances are in model units (mm).

Ray :: struct {
    origin: Vector3;
    dir:    Vector3;   // unit length
}

Pick_Filter :: enum u8 { ANY; CORONARY; AORTA; CONDUIT; }   // CONDUIT: graft bodies and collaterals

Pick_Hit :: struct {
    hit:      bool;
    index:    int = -1;   // index into the capsule array
    distance: float;      // along the ray
    point:    Vector3;    // hit point on the capsule surface
    segment:  Segment;    // NONE for the aorta, grafts and collaterals
    t:        float;      // 0..1 along the segment (or the aorta, graft or collateral)
    is_aorta: bool;
    graft_id:      u32;   // != 0: the body of this graft
    collateral_id: u32;   // != 0: this collateral
}

// Pixel (x, y) -> world-space ray through it, starting on the near plane.
screen_to_ray :: (x: float, y: float, width: float, height: float, view: Matrix4, proj: Matrix4) -> Ray {
    ray: Ray;
    ray.dir = .{0, 0, -1};
    if width <= 0 || height <= 0 return ray;

    ndc_x := 2 * x / width - 1;
    ndc_y := 1 - 2 * y / height;
    ok, inv := inverse(proj * view);
    if !ok return ray;

    near := inv * Vector4.{ndc_x, ndc_y, -1, 1};
    far  := inv * Vector4.{ndc_x, ndc_y,  1, 1};
    if near.w == 0 || far.w == 0 return ray;
    a := near.xyz / near.w;
    b := far.xyz / far.w;
    ray.origin = a;
    ray.dir    = normalize(b - a, fallback = .{0, 0, -1});
    return ray;
}

// World point -> pixel. visible is false behind the camera.
world_to_screen :: (p: Vector3, width: float, height: float, view: Matrix4, proj: Matrix4) -> Vector2, visible: bool {
    clip := proj * view * Vector4.{p.x, p.y, p.z, 1};
    if clip.w <= 0.000001 return .{}, false;
    ndc := clip.xyz / clip.w;
    return .{(ndc.x + 1) * 0.5 * width, (1 - ndc.y) * 0.5 * height}, true;
}

// Nearest hit distance with a sphere. An origin inside the sphere hits at 0.
ray_sphere :: (ray: Ray, center: Vector3, radius: float) -> hit: bool, distance: float {
    oc := ray.origin - center;
    c := dot(oc, oc) - radius * radius;
    if c <= 0 return true, 0;
    b := dot(oc, ray.dir);
    if b > 0 return false, 0;   // outside and pointing away
    h := b * b - c;
    if h < 0 return false, 0;
    return true, -b - sqrt(h);
}

// Nearest hit distance with the capsule (segment a-b swept by radius). An origin
// inside the capsule hits at 0. Works for rays parallel to the axis and for a == b.
ray_capsule :: (ray: Ray, a: Vector3, b: Vector3, radius: float) -> hit: bool, distance: float {
    d := point_segment_distance(ray.origin, a, b);
    if d <= radius return true, 0;

    // The capsule is the union of a finite cylinder and two end spheres; with the
    // origin outside all of them, the first entry is the minimum of their entries.
    found := false;
    best  := FLOAT32_MAX;

    ba   := b - a;
    baba := dot(ba, ba);
    if baba > 0.0000001 {
        oa   := ray.origin - a;
        bard := dot(ba, ray.dir);
        baoa := dot(ba, oa);
        rdoa := dot(ray.dir, oa);
        oaoa := dot(oa, oa);
        k2 := baba - bard * bard;                 // |ba|^2 sin^2(angle): 0 when parallel
        if k2 > 0.000001 * baba {
            k1 := baba * rdoa - baoa * bard;
            k0 := baba * oaoa - baoa * baoa - radius * radius * baba;
            h  := k1 * k1 - k2 * k0;
            if h >= 0 {
                t := (-k1 - sqrt(h)) / k2;
                y := baoa + t * bard;             // axial position * |ba|
                if t >= 0 && y >= 0 && y <= baba {
                    found = true;
                    best  = t;
                }
            }
        }
    }

    hit_a, t_a := ray_sphere(ray, a, radius);
    if hit_a && t_a < best { found = true; best = t_a; }
    hit_b, t_b := ray_sphere(ray, b, radius);
    if hit_b && t_b < best { found = true; best = t_b; }

    if !found return false, 0;
    return true, best;
}

// Nearest capsule along the ray that passes the filter.
pick_capsules :: (ray: Ray, capsules: [] Capsule, filter := Pick_Filter.ANY) -> Pick_Hit {
    result: Pick_Hit;
    best := FLOAT32_MAX;
    for cap: capsules {
        if filter == .CORONARY && !capsule_is_coronary(cap) continue;
        if filter == .AORTA    && !cap.is_aorta continue;
        if filter == .CONDUIT  && cap.graft_id == 0 && cap.collateral_id == 0 continue;
        if !ray_may_hit_capsule(ray, cap) continue;
        hit, distance := ray_capsule(ray, cap.a, cap.b, cap.radius);
        if !hit || distance >= best continue;
        best = distance;
        result.hit      = true;
        result.index    = it_index;
        result.distance = distance;
    }
    if !result.hit return result;

    cap := capsules[result.index];
    result.point    = ray.origin + ray.dir * result.distance;
    result.segment  = cap.segment;
    result.is_aorta = cap.is_aorta;
    result.graft_id      = cap.graft_id;
    result.collateral_id = cap.collateral_id;
    _, u := point_segment_distance(result.point, cap.a, cap.b);
    result.t = clamp(lerp(cap.t0, cap.t1, u), 0, 1);
    return result;
}

// Cheap conservative reject: false only if the ray cannot touch the capsule's bounding
// sphere. Most of the ~800 capsules fail this, so hover picking under a moving cursor
// stays well under a millisecond even in a debug build. Scalar math on purpose: in a
// debug build every Vector3 operator is a call.
ray_may_hit_capsule :: inline (ray: Ray, cap: Capsule) -> bool {
    mx := (cap.a.x + cap.b.x) * 0.5;
    my := (cap.a.y + cap.b.y) * 0.5;
    mz := (cap.a.z + cap.b.z) * 0.5;
    hx := (cap.b.x - cap.a.x) * 0.5;
    hy := (cap.b.y - cap.a.y) * 0.5;
    hz := (cap.b.z - cap.a.z) * 0.5;
    // (|h| + r)^2 <= 2 (|h|^2 + r^2): a slightly larger sphere, no square root.
    r2 := 2 * (hx * hx + hy * hy + hz * hz + cap.radius * cap.radius);
    ox := ray.origin.x - mx;
    oy := ray.origin.y - my;
    oz := ray.origin.z - mz;
    c := ox * ox + oy * oy + oz * oz - r2;
    if c <= 0 return true;   // origin inside the sphere
    b := ox * ray.dir.x + oy * ray.dir.y + oz * ray.dir.z;
    if b > 0 return false;   // outside and pointing away
    return b * b - c >= 0;
}

// The position t on `segment` whose centerline point is closest to the ray (used to
// slide a graft anastomosis along its target segment). ok is false when the
// segment has no capsules.
nearest_segment_t :: (ray: Ray, capsules: [] Capsule, segment: Segment) -> t: float, distance: float, ok: bool {
    best := FLOAT32_MAX;
    best_t := 0.0;
    found := false;
    for cap: capsules {
        if !capsule_is_coronary(cap) || cap.segment != segment continue;
        u, d := segment_ray_closest(ray, cap.a, cap.b);
        if d < best {
            best   = d;
            best_t = lerp(cap.t0, cap.t1, u);
            found  = true;
        }
    }
    return clamp(best_t, 0, 1), best, found;
}

// Distance from p to segment a-b, and the segment parameter u (0..1) of the closest point.
point_segment_distance :: (p: Vector3, a: Vector3, b: Vector3) -> distance: float, u: float {
    ab := b - a;
    denom := dot(ab, ab);
    u := 0.0;
    if denom > 0.0000001  u = clamp(dot(p - a, ab) / denom, 0, 1);
    return length(p - (a + ab * u)), u;
}

// Closest approach between the ray and segment a-b: the segment parameter u (0..1)
// and the distance. The ray parameter is clamped to >= 0.
segment_ray_closest :: (ray: Ray, a: Vector3, b: Vector3) -> u: float, distance: float {
    d1 := b - a;           // segment direction
    d2 := ray.dir;         // unit
    r  := a - ray.origin;
    aa := dot(d1, d1);
    if aa < 0.0000001 {
        s := max(dot(a - ray.origin, d2), 0);
        return 0, length(ray.origin + d2 * s - a);
    }
    bb := dot(d1, d2);
    cc := dot(d1, r);
    ff := dot(d2, r);
    denom := aa - bb * bb;   // aa * 1 - bb^2

    // Unclamped closest points of the two lines, then clamp and re-solve.
    u := 0.0;
    if denom > 0.0000001 * aa  u = clamp((bb * ff - cc) / denom, 0, 1);
    s := bb * u + ff;        // ray parameter for that u
    if s < 0 {               // closest point would be behind the origin
        s = 0;
        u = clamp(-cc / aa, 0, 1);
    }
    p := a + d1 * u;
    q := ray.origin + d2 * s;
    return u, length(p - q);
}
