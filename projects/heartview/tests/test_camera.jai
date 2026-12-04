// Tests for src/interact/camera.jai: the arcball camera (§7) and its matrices,
// together with the picking rays of src/interact/picking.jai, in both projections.

tests_camera :: () {
    test_view_matrix_layout();
    test_ray_round_trip(perspective = false);
    test_ray_round_trip(perspective = true);
    test_ortho_rays_parallel();
    test_arcball_unit_and_return();
    test_arcball_direction();
    test_zoom_toward_cursor(perspective = false);
    test_zoom_toward_cursor(perspective = true);
    test_perspective_eye_stays_outside();
    test_pan_follows_mouse();
    test_projection_toggle_keeps_size();
    test_damping_and_reset();
    test_home_view_fit(perspective = false);
    test_home_view_fit(perspective = true);
    test_yaw_pitch_round_trip();
    test_case_home_view();
}

#scope_file

W :: 1600.0;
H :: 900.0;
CENTER :: Vector3.{5, -8, 3};

framed_camera :: (perspective: bool) -> Arcball_Camera {
    c: Arcball_Camera;
    camera_frame(*c, CENTER, 80, camera_fit_viewport(W, H));
    camera_set_perspective(*c, perspective);
    return c;
}

matrices :: (c: Arcball_Camera) -> Matrix4, Matrix4 {
    return camera_view(c), camera_projection(c, W / H);
}

test_view_matrix_layout :: () {
    c := framed_camera(false);
    c.goal.offset = .{12, -7};
    camera_drag_begin(*c, 800, 450, W, H);
    camera_drag_to(*c, 950, 380);
    camera_drag_end(*c);
    camera_snap(*c);
    view := camera_view(c);
    pv := view * Vector4.{CENTER.x, CENTER.y, CENTER.z, 1};
    check_near(pv.x, 12, 0.001, "the pivot sits at the pan offset (x)");
    check_near(pv.y, -7, 0.001, "the pivot sits at the pan offset (y)");
    check_near(pv.z, -CAMERA_ORTHO_EYE_DISTANCE, 0.01, "the pivot sits at the eye distance");
    eye := camera_eye(c);
    pe := view * Vector4.{eye.x, eye.y, eye.z, 1};
    check(length(pe.xyz) < 0.01, "camera_eye maps to the view-space origin");
    forward, right, up := camera_basis(c);
    check_near(dot(forward, right), 0, 0.0001, "basis is orthogonal (forward, right)");
    check_near(dot(forward, up), 0, 0.0001, "basis is orthogonal (forward, up)");
    check(length(cross(right, up) + forward) < 0.0001, "right x up = -forward (right-handed)");
}

test_ray_round_trip :: (perspective: bool) {
    c := framed_camera(perspective);
    camera_set_yaw_pitch(*c, 1.12, -0.48);
    c.goal.offset = .{-15, 9};
    camera_snap(*c);
    view, proj := matrices(c);
    mode := ifx perspective then "perspective" else "ortho";

    _, visible := world_to_screen(CENTER, W, H, view, proj);
    check(visible, tprint("% pivot is visible", mode));

    points := Vector3.[CENTER, .{30, -50, 20}, .{-45, 35, -30}, .{60, 60, 60}, .{-70, -20, 80}];
    max_miss := 0.0;
    for p: points {
        s, vis := world_to_screen(p, W, H, view, proj);
        check(vis, tprint("% test point visible", mode));
        ray := screen_to_ray(s.x, s.y, W, H, view, proj);
        check_near(length(ray.dir), 1, 0.00001, tprint("% ray direction is unit length", mode));
        v := p - ray.origin;
        along := dot(v, ray.dir);
        check(along > 0, tprint("% point is in front of the ray origin", mode));
        max_miss = max(max_miss, length(v - ray.dir * along));
        back := world_to_screen(ray.origin + ray.dir * along, W, H, view, proj);
        check_near(back.x, s.x, 0.05, tprint("% re-projected pixel x", mode));
        check_near(back.y, s.y, 0.05, tprint("% re-projected pixel y", mode));
    }
    check(max_miss < 0.02, tprint("% rays pass through the points (max miss % mm)", mode, max_miss));
}

test_ortho_rays_parallel :: () {
    c := framed_camera(false);
    camera_set_yaw_pitch(*c, -0.64, 0.32);
    view, proj := matrices(c);
    forward := camera_basis(c);
    a := screen_to_ray(100, 100, W, H, view, proj);
    b := screen_to_ray(1500, 800, W, H, view, proj);
    check_near(dot(a.dir, forward), 1, 0.00001, "ortho rays look along the view direction (corner 1)");
    check_near(dot(b.dir, forward), 1, 0.00001, "ortho rays look along the view direction (corner 2)");
    // In ortho, a pixel is 2 * half_height / H mm wide everywhere.
    c2 := screen_to_ray(110, 100, W, H, view, proj);
    check_near(length(c2.origin - a.origin), 10 * 2 * c.shown.half_height / H, 0.001, "ortho pixel size");
}

test_arcball_unit_and_return :: () {
    c := framed_camera(false);
    start := c.goal.rotation;
    camera_drag_begin(*c, 700, 400, W, H);
    path := Vector2.[.{760, 380}, .{900, 300}, .{1250, 150}, .{1580, 40}, .{300, 880}, .{20, 20}, .{820, 470}];
    for path {
        camera_drag_to(*c, it.x, it.y);
        check_near(length(c.goal.rotation), 1, 0.00001, "the arcball rotation stays a unit quaternion");
    }
    camera_drag_to(*c, 700, 400);   // back to the press point
    camera_drag_end(*c);
    check(abs(dot(c.goal.rotation, start)) > 0.999999, "a drag there and back returns to the start orientation");

    // Many separate drags keep it unit too.
    for i: 0..199 {
        x := 800 + 300 * sin(cast(float) i * 0.37);
        y := 450 + 200 * cos(cast(float) i * 0.23);
        camera_drag_begin(*c, x, y, W, H);
        camera_drag_to(*c, x + 37, y - 21);
        camera_drag_end(*c);
    }
    check_near(length(c.goal.rotation), 1, 0.00001, "unit after 200 drags");
}

test_arcball_direction :: () {
    // Dragging right turns the front of the heart to the right: a point in front of the
    // pivot moves right on screen. The pivot itself stays put.
    c := framed_camera(false);
    front := CENTER + Vector3.{0, 0, 40};
    view, proj := matrices(c);
    before := world_to_screen(front, W, H, view, proj);
    pivot_before := world_to_screen(CENTER, W, H, view, proj);
    camera_drag_begin(*c, 800, 450, W, H);
    camera_drag_to(*c, 900, 450);
    camera_snap(*c);
    view, proj = matrices(c);
    after := world_to_screen(front, W, H, view, proj);
    pivot_after := world_to_screen(CENTER, W, H, view, proj);
    check(after.x > before.x + 5, "drag right moves the front of the heart right");
    check(length(pivot_after - pivot_before) < 0.01, "rotation is about the pivot");
    check(c.yaw < -0.05, "drag right decreases the derived yaw (the eye moves toward -X)");
}

test_zoom_toward_cursor :: (perspective: bool) {
    c := framed_camera(perspective);
    mode := ifx perspective then "perspective" else "ortho";
    x, y := 1200.0, 300.0;
    view, proj := matrices(c);
    ray := screen_to_ray(x, y, W, H, view, proj);
    // The point under the cursor on the pivot plane.
    forward := camera_basis(c);
    s := dot(CENTER - ray.origin, forward) / dot(ray.dir, forward);
    p := ray.origin + ray.dir * s;
    old := c.goal.half_height;
    camera_zoom_at(*c, 3, x, y, W, H);
    camera_snap(*c);
    check(c.goal.half_height < old, tprint("% wheel up zooms in", mode));
    view, proj = matrices(c);
    q := world_to_screen(p, W, H, view, proj);
    check_near(q.x, x, 0.05, tprint("% the point under the cursor stays under it (x)", mode));
    check_near(q.y, y, 0.05, tprint("% the point under the cursor stays under it (y)", mode));
}

// framed_camera's bounding sphere: CENTER, radius 80.
eye_clearance :: (c: Arcball_Camera) -> float {
    return length(camera_eye(c) - CENTER) - 80;
}

test_perspective_eye_stays_outside :: () {
    c := framed_camera(true);
    for 1..60  camera_zoom_at(*c, 1, 1300, 200, W, H);
    camera_snap(*c);
    check(eye_clearance(c) >= CAMERA_EYE_MARGIN - 0.01, tprint("perspective zoom at the cursor stops outside the heart (clearance % mm)", eye_clearance(c)));
    camera_pan(*c, -300, 180, H);
    for 1..60  camera_zoom(*c, 1);
    camera_snap(*c);
    check(eye_clearance(c) >= CAMERA_EYE_MARGIN - 0.01, "perspective zoom after a pan stops outside the heart");
    check(c.goal.half_height > CAMERA_MIN_HALF_HEIGHT, "the perspective limit is above the ortho minimum");

    camera_set_distance(*c, 30);
    check(eye_clearance(c) >= CAMERA_EYE_MARGIN - 0.01, "camera_set_distance cannot put the eye inside the heart");

    camera_set_pivot(*c, CENTER + Vector3.{60, 0, 0});
    camera_set_distance(*c, 30);
    check(eye_clearance(c) >= CAMERA_EYE_MARGIN - 0.01, "with an off-center pivot the eye stays outside the heart");

    o := framed_camera(false);
    for 1..60  camera_zoom(*o, 1);
    check_near(o.goal.half_height, CAMERA_MIN_HALF_HEIGHT, 0.001, "ortho zooms in to the ortho minimum");
    camera_toggle_projection(*o);
    camera_snap(*o);
    check(eye_clearance(o) >= CAMERA_EYE_MARGIN - 0.01, "toggling to perspective while zoomed in backs the eye out of the heart");
}

test_pan_follows_mouse :: () {
    c := framed_camera(false);
    view, proj := matrices(c);
    a := world_to_screen(CENTER, W, H, view, proj);
    camera_pan(*c, 40, -25, H);
    camera_snap(*c);
    view, proj = matrices(c);
    b := world_to_screen(CENTER, W, H, view, proj);
    check_near(b.x - a.x, 40, 0.01, "pan moves the content with the mouse (x)");
    check_near(b.y - a.y, -25, 0.01, "pan moves the content with the mouse (y)");
}

test_projection_toggle_keeps_size :: () {
    c := framed_camera(false);
    edge := CENTER + rotate(Vector3.{30, 0, 0}, conjugate(c.shown.rotation));   // on the pivot plane
    view, proj := matrices(c);
    o := world_to_screen(edge, W, H, view, proj);
    camera_toggle_projection(*c);
    check(c.perspective, "P toggles to perspective");
    view, proj = matrices(c);
    p := world_to_screen(edge, W, H, view, proj);
    check_near(p.x, o.x, 0.05, "the pivot plane keeps its size when toggling (x)");
    check_near(p.y, o.y, 0.05, "the pivot plane keeps its size when toggling (y)");
    camera_toggle_projection(*c);
    check(!c.perspective, "P toggles back to ortho");
}

test_damping_and_reset :: () {
    c := framed_camera(false);
    home := c.goal;
    camera_drag_begin(*c, 800, 450, W, H);
    camera_drag_to(*c, 1100, 450);
    camera_drag_end(*c);
    check(abs(dot(c.shown.rotation, c.goal.rotation)) < 0.9999, "the shown pose lags the goal (damped)");
    moving := true;
    frames := 0;
    while moving && frames < 300 { moving = camera_update(*c, 1.0 / 60); frames += 1; }
    check(!moving, "the damped camera comes to rest (no inertia)");
    check(frames < 30, tprint("it settles quickly (% frames at 60 fps)", frames));
    check(abs(dot(c.shown.rotation, c.goal.rotation)) > 0.999999, "at rest the shown pose is the goal");

    camera_reset(*c, CENTER, 80, camera_fit_viewport(W, H));
    check(c.animating, "reset animates");
    camera_update(*c, 0.1);
    check(abs(dot(c.shown.rotation, home.rotation)) < 0.9999, "mid-animation the pose is in between");
    for 1..60  camera_update(*c, 1.0 / 60);
    check(!c.animating, "the reset animation ends");
    check(abs(dot(c.shown.rotation, home.rotation)) > 0.999999, "reset ends at the anterior home view");
    check_near(c.yaw, 0, 0.0001, "home view yaw is 0");
}

// The home view puts the bounding sphere inside the fit's free rectangle, centered, and
// follows a new fit until something moves the camera.
test_home_view_fit :: (perspective: bool) {
    mode := ifx perspective then "perspective" else "ortho";
    RADIUS :: 80.0;
    fit := camera_fit_viewport(W, H);
    fit.left, fit.top, fit.right, fit.bottom = 40, 160, W - 40, H - 120;   // a title band above, a legend below
    c: Arcball_Camera;
    c.perspective = perspective;
    camera_frame(*c, CENTER, RADIUS, fit);
    sphere_inside :: (c: Arcball_Camera, fit: Camera_Fit) -> bool, Vector2 {
        view, proj := camera_view(c), camera_projection(c, fit.width / fit.height);
        _, right, up := camera_basis(c);
        center := world_to_screen(CENTER, fit.width, fit.height, view, proj);
        inside := true;
        for i: 0..63 {
            a := cast(float) i / 64 * 2 * PI;
            // The silhouette of the sphere seen from the eye lies within RADIUS * 1.04 of
            // the pivot plane circle at this fov and distance.
            p := CENTER + (right * cos(a) + up * sin(a)) * RADIUS * 1.04;
            q := world_to_screen(p, fit.width, fit.height, view, proj);
            if q.x < fit.left || q.x > fit.right || q.y < fit.top || q.y > fit.bottom  inside = false;
        }
        return inside, center;
    }
    inside, center := sphere_inside(c, fit);
    check(inside, tprint("% home view: the heart's sphere stays inside the free rectangle", mode));
    check_near(center.x, (fit.left + fit.right) * 0.5, 0.05, tprint("% home view: centered in the free rectangle (x)", mode));
    check_near(center.y, (fit.top + fit.bottom) * 0.5, 0.05, tprint("% home view: centered in the free rectangle (y)", mode));

    // A taller title band (a larger UI scale): the home view follows.
    taller := fit;
    taller.top = 260;
    camera_set_fit(*c, taller);
    inside, center = sphere_inside(c, taller);
    check(inside && abs(center.y - (taller.top + taller.bottom) * 0.5) < 0.05, tprint("% camera_set_fit refits the home view", mode));
    // After a pan the camera is the user's: a new fit leaves it alone.
    camera_pan(*c, 30, 10, H);
    moved := c.goal;
    camera_set_fit(*c, fit);
    check(c.goal.offset.x == moved.offset.x && c.goal.offset.y == moved.offset.y && c.goal.half_height == moved.half_height,
          tprint("% camera_set_fit keeps a view the user moved", mode));
}

test_yaw_pitch_round_trip :: () {
    c: Arcball_Camera;
    camera_set_yaw_pitch(*c, 35 * PI / 180, 25 * PI / 180);
    check_near(c.yaw,   35 * PI / 180, 0.0001, "yaw round trip");
    check_near(c.pitch, 25 * PI / 180, 0.0001, "pitch round trip");
    // The eye then sits in that direction from the pivot.
    c.perspective = true;
    camera_set_distance(*c, 300);
    dir := normalize(camera_eye(c) - c.pivot);
    want := Vector3.{sin(c.yaw) * cos(c.pitch), sin(c.pitch), cos(c.yaw) * cos(c.pitch)};
    check(length(dir - want) < 0.0001, "eye direction matches yaw / pitch");
    check_near(length(camera_eye(c) - c.pivot), 300, 0.01, "camera_set_distance sets the perspective eye distance");
}

// A case opens in the anterior view unless all its grafts and collaterals are hidden
// there: the left-dominant sample's posterior CX dist -> LPL2 collateral turns the view.
test_case_home_view :: () {
    anatomy_init();
    center := Vector3.{0, 0, 0};
    c: Case;
    defer case_reset(*c);

    yaw, pitch := case_home_view(*c, center);
    check(yaw == 0 && pitch == CAMERA_HOME_PITCH, "an empty case opens in the anterior view");

    r := fhir_import_file("samples/patient_3vd.json", *c);
    import_result_free(*r);
    yaw, pitch = case_home_view(*c, center);
    check(yaw == 0 && pitch == CAMERA_HOME_PITCH, "the 3vd sample (anterior collateral) opens in the anterior view");

    r = fhir_import_file("samples/patient_left_dominant.json", *c);
    import_result_free(*r);
    check(c.collaterals.count == 1, "the left-dominant sample has its collateral");
    yaw, pitch = case_home_view(*c, center);
    check(abs(yaw) > PI / 2, tprint("the left-dominant sample opens from behind (yaw % deg)", yaw * 180 / PI));
    curve: [..] Vector3;
    curve.allocator = temp;
    collateral_curve(*c, c.collaterals[0], 33, *curve);
    mid := curve[curve.count / 2];
    check(!point_visible_from(mid, view_direction(0, CAMERA_HOME_PITCH)), "its collateral is hidden in the anterior view");
    check(point_visible_from(mid, view_direction(yaw, pitch)), "and visible in its home view");
}
