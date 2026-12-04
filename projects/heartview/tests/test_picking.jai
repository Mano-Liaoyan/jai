// Tests for src/interact/picking.jai: ray vs sphere / capsule, nearest pick, the
// drag re-projection helper and the screen <-> ray round trip.

tests_picking :: () {
    test_capsule_hit_and_miss();
    test_capsule_caps_and_parallel();
    test_capsule_origin_inside();
    test_nearest_of_several();
    test_pick_filter();
    test_nearest_segment_t();
    test_screen_ray_round_trip();
    test_real_anatomy_pick();
}

#scope_file

ray :: (origin: Vector3, dir: Vector3) -> Ray {
    return .{origin, normalize(dir)};
}

capsule :: (a: Vector3, b: Vector3, r: float, s := Segment.LAD_MID, t0 := 0.0, t1 := 1.0, aorta := false) -> Capsule {
    c: Capsule;
    c.a, c.b, c.radius = a, b, r;
    c.segment  = ifx aorta then .NONE else s;
    c.t0, c.t1 = t0, t1;
    c.is_aorta = aorta;
    return c;
}

A :: Vector3.{0, 0, 0};
B :: Vector3.{10, 0, 0};

test_capsule_hit_and_miss :: () {
    hit, d := ray_capsule(ray(.{5, 0, 10}, .{0, 0, -1}), A, B, 1);
    check(hit, "ray straight at the side hits");
    check_near(d, 9, 0.001, "side hit distance");

    hit, d = ray_capsule(ray(.{5, 0.6, 10}, .{0, 0, -1}), A, B, 1);
    check(hit, "off-center ray within the radius hits");
    check_near(d, 10 - sqrt(1 - 0.36), 0.001, "off-center hit distance");

    hit = ray_capsule(ray(.{5, 1.5, 10}, .{0, 0, -1}), A, B, 1);
    check(!hit, "ray passing above the capsule misses");

    hit = ray_capsule(ray(.{5, 0, 10}, .{0, 0, 1}), A, B, 1);
    check(!hit, "capsule behind the ray origin misses");

    hit = ray_capsule(ray(.{12, 0, 10}, .{0, 0, -1}), A, B, 1);
    check(!hit, "ray beyond the end cap misses");

    // Oblique hit.
    hit, d = ray_capsule(ray(.{0, 10, 10}, .{5, -10, -10}), A, B, 1);
    check(hit, "oblique ray hits");
    p := Vector3.{0, 10, 10} + normalize(Vector3.{5, -10, -10}) * d;
    dist := point_segment_distance(p, A, B);
    check_near(dist, 1, 0.001, "oblique hit point lies on the surface");
}

test_capsule_caps_and_parallel :: () {
    // Ray along the axis: enters through the cap sphere at a.
    hit, d := ray_capsule(ray(.{-10, 0, 0}, .{1, 0, 0}), A, B, 1);
    check(hit, "parallel ray on the axis hits");
    check_near(d, 9, 0.001, "parallel ray enters at the cap");

    hit, d = ray_capsule(ray(.{-10, 0.5, 0}, .{1, 0, 0}), A, B, 1);
    check(hit, "parallel ray inside the radius hits the cap");
    check_near(d, 10 - sqrt(1 - 0.25), 0.001, "parallel off-axis cap distance");

    hit = ray_capsule(ray(.{-10, 1.5, 0}, .{1, 0, 0}), A, B, 1);
    check(!hit, "parallel ray outside the radius misses");

    hit, d = ray_capsule(ray(.{20, 0, 0}, .{-1, 0, 0}), A, B, 1);
    check(hit, "parallel ray from the other side hits");
    check_near(d, 9, 0.001, "enters at the b cap");

    // End cap from the side, past the cylinder part.
    hit, d = ray_capsule(ray(.{10.5, 0, 10}, .{0, 0, -1}), A, B, 1);
    check(hit, "ray through the rounded end hits");
    check_near(d, 10 - sqrt(1 - 0.25), 0.001, "rounded end distance");

    // Degenerate capsule (a == b) is a sphere.
    hit, d = ray_capsule(ray(.{0, 0, 10}, .{0, 0, -1}), A, A, 2);
    check(hit, "a == b behaves as a sphere");
    check_near(d, 8, 0.001, "sphere distance");
}

test_capsule_origin_inside :: () {
    hit, d := ray_capsule(ray(.{5, 0, 0.5}, .{0, 0, 1}), A, B, 1);
    check(hit, "origin inside the capsule counts as a hit");
    check_near(d, 0, 0.0001, "inside hit distance is 0");

    hit, d = ray_capsule(ray(.{-0.5, 0, 0}, .{-1, 0, 0}), A, B, 1);
    check(hit && d == 0, "origin inside the cap sphere is a hit at 0");

    hit, d = ray_sphere(ray(.{0, 0, 0.5}, .{0, 1, 0}), A, 1);
    check(hit && d == 0, "origin inside a sphere is a hit at 0");
}

test_nearest_of_several :: () {
    caps := Capsule.[
        capsule(.{0, 0, -5}, .{10, 0, -5}, 1, .RCA_PROX),
        capsule(.{0, 0,  5}, .{10, 0,  5}, 1, .LAD_MID, 0.2, 0.6),
        capsule(.{0, 0,  0}, .{10, 0,  0}, 1, .D1),
        capsule(.{0, 5,  9}, .{10, 5,  9}, 1, .OM1),   // in front but off the ray
    ];
    r := ray(.{2.5, 0, 20}, .{0, 0, -1});
    hit := pick_capsules(r, caps);
    check(hit.hit, "a hit among several");
    check(hit.index == 1 && hit.segment == .LAD_MID, tprint("the nearest capsule wins (got index %)", hit.index));
    check_near(hit.distance, 14, 0.001, "nearest distance");
    check_near(hit.point.z, 6, 0.001, "hit point on the near surface");
    check_near(hit.t, 0.3, 0.001, "segment t interpolates t0..t1");

    // Reverse direction: the far side becomes the nearest.
    hit = pick_capsules(ray(.{2.5, 0, -20}, .{0, 0, 1}), caps);
    check(hit.hit && hit.segment == .RCA_PROX, "from behind the other capsule is nearest");

    miss := pick_capsules(ray(.{2.5, 20, 20}, .{0, 0, -1}), caps);
    check(!miss.hit && miss.index == -1, "no hit reports index -1");

    empty: [] Capsule;
    check(!pick_capsules(r, empty).hit, "empty capsule list never hits");
}

test_pick_filter :: () {
    caps := Capsule.[
        capsule(.{0, 0, 5}, .{10, 0, 5}, 3, aorta = true),
        capsule(.{0, 0, 0}, .{10, 0, 0}, 1, .LAD_MID),
    ];
    r := ray(.{5, 0, 20}, .{0, 0, -1});
    check(pick_capsules(r, caps, .ANY).is_aorta, "ANY takes the nearer aorta");
    h := pick_capsules(r, caps, .CORONARY);
    check(h.hit && !h.is_aorta && h.segment == .LAD_MID, "CORONARY skips the aorta");
    h = pick_capsules(r, caps, .AORTA);
    check(h.hit && h.is_aorta && h.segment == .NONE, "AORTA only the aorta");
}

test_nearest_segment_t :: () {
    caps := Capsule.[
        capsule(.{0, 0, 0},  .{10, 0, 0}, 1, .LAD_MID, 0, 0.5),
        capsule(.{10, 0, 0}, .{20, 0, 0}, 1, .LAD_MID, 0.5, 1),
        capsule(.{0, 0, 2},  .{20, 0, 2}, 1, .D2),
    ];
    // The ray passes above x = 15 and doesn't touch the capsule: still re-projects.
    t, d, ok := nearest_segment_t(ray(.{15, 6, 30}, .{0, 0, -1}), caps, .LAD_MID);
    check(ok, "segment found");
    check_near(t, 0.75, 0.001, "t of the closest point");
    check_near(d, 6, 0.001, "closest distance");

    t, d, ok = nearest_segment_t(ray(.{-30, 0, 10}, .{0, 0, -1}), caps, .LAD_MID);
    check(ok && t == 0, "beyond the start clamps to 0");
    t, d, ok = nearest_segment_t(ray(.{50, 0, 10}, .{0, 0, -1}), caps, .LAD_MID);
    check(ok && t == 1, "beyond the end clamps to 1");
    _, _, ok = nearest_segment_t(ray(.{0, 0, 10}, .{0, 0, -1}), caps, .OM1);
    check(!ok, "a segment without capsules is not ok");

    // segment_ray_closest: the ray behind its origin is not used.
    u, dist := segment_ray_closest(ray(.{5, 0, 10}, .{0, 0, 1}), A, B);
    check_near(u, 0.5, 0.001, "closest u with the ray pointing away");
    check_near(dist, 10, 0.001, "distance to the ray origin");
}

test_screen_ray_round_trip :: () {
    W :: 1600.0;
    H :: 900.0;
    eye    := Vector3.{40, 60, 300};
    target := Vector3.{0, -4, 0};
    view := make_look_at_matrix(eye, target, .{0, 1, 0}, x_is_forward = false);
    proj := make_projection_matrix(40 * PI / 180, W / H, 2, 4000);

    center, visible := world_to_screen(target, W, H, view, proj);
    check(visible, "target is in front of the camera");
    check_near(center.x, W / 2, 0.05, "target projects to the screen center (x)");
    check_near(center.y, H / 2, 0.05, "target projects to the screen center (y)");

    r := screen_to_ray(W / 2, H / 2, W, H, view, proj);
    check_near(dot(r.dir, normalize(target - eye)), 1, 0.00001, "center ray looks at the target");
    check_near(length(r.dir), 1, 0.00001, "ray direction is unit length");

    // Up on screen is +Y in the world: a point above the target has a smaller pixel y.
    above := world_to_screen(target + Vector3.{0, 20, 0}, W, H, view, proj);
    check(above.y < center.y, "screen y grows downward");
    right := world_to_screen(target + Vector3.{20, 0, 0}, W, H, view, proj);
    check(right.x > center.x, "+X is to the right in the anterior view");

    points := Vector3.[.{0, 0, 0}, .{30, -50, 20}, .{-45, 35, -30}, .{60, 60, 60}, .{-70, -20, 80}];
    max_miss := 0.0;
    for p: points {
        s, vis := world_to_screen(p, W, H, view, proj);
        check(vis, "test point visible");
        ray := screen_to_ray(s.x, s.y, W, H, view, proj);
        // Distance from p to the ray line.
        v := p - ray.origin;
        along := dot(v, ray.dir);
        miss := length(v - ray.dir * along);
        check(along > 0, "point is in front of the ray origin");
        max_miss = max(max_miss, miss);

        back := world_to_screen(ray.origin + ray.dir * along, W, H, view, proj);
        check_near(back.x, s.x, 0.05, "re-projected pixel x");
        check_near(back.y, s.y, 0.05, "re-projected pixel y");
    }
    check(max_miss < 0.02, tprint("unprojected rays pass through the points (max miss % mm)", max_miss));

    behind, vis := world_to_screen(eye + Vector3.{0, 0, 100}, W, H, view, proj);
    check(!vis, "a point behind the camera is not visible");
}

// The real anatomy: a ray straight at a centerline point picks that segment.
test_real_anatomy_pick :: () {
    caps: [..] Capsule;
    defer array_reset(*caps);
    c: Case;
    defer case_reset(*c);
    collect_pick_capsules(*caps, *c);
    check(caps.count > 100, "anatomy provides capsules");

    p, tangent := segment_sample(.LAD_MID, 0.5);
    normal := normalize(myocardium_surface_normal(p));
    r := ray(p + normal * 80, -normal);
    hit := pick_capsules(r, caps, .CORONARY);
    check(hit.hit && hit.segment == .LAD_MID, tprint("outward ray at mid LAD picks it (got %)", hit.segment));
    check_near(hit.t, 0.5, 0.05, "and reports t near 0.5");

    t, _, ok := nearest_segment_t(r, caps, .LAD_MID);
    check(ok, "re-projection onto the mid LAD works");
    check_near(t, 0.5, 0.03, "re-projected t near 0.5");
}
