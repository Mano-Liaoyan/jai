// Arcball camera around the heart. See docs/design.md §7.
// Headless (also compiled into the test executable): the caller feeds it mouse
// positions in pixels, wheel steps and the frame time. Pure math, except
// case_home_view, which asks the anatomy where a case's grafts and collaterals are.
//
// Model:
//   view(p) = rotation * (p - pivot) + (offset.x, offset.y, -eye_distance)
// - pivot: the rotation center (the heart center). Rotation always turns the heart
//   about it, wherever it sits on screen.
// - rotation: unit quaternion, world -> view. Arcball drags compose onto it, so there is
//   no gimbal or pole lock.
// - offset: view-space position of the pivot in mm (pan).
// - half_height: half the visible height at the pivot plane in mm (zoom). In ortho this
//   is the ortho scale; in perspective the eye distance is half_height / tan(fov / 2), so
//   toggling the projection keeps the size of the heart on screen.
// - Orthographic by default (perspective = false). In perspective the zoom stops where
//   the eye would enter the heart's bounding sphere (plus CAMERA_EYE_MARGIN), so the eye
//   never ends up inside the myocardium; camera_frame and camera_reset set that sphere.
// - The home view (camera_frame, camera_reset) fits the bounding sphere into a
//   Camera_Fit: the part of the viewport the UI overlays leave free. camera_set_fit
//   follows a new fit (a resize, a new UI scale) while the camera is still at home.
//
// Two poses: `goal` is where input moves the camera, `shown` is what is rendered and
// picked. camera_update(dt) moves shown toward goal: exponential damping (no overshoot,
// no inertia: when the mouse stops, the camera settles within ~0.15 s and stays), or a
// short eased animation after camera_reset. All matrix procs use `shown`, so what is
// on screen is exactly what screen_to_ray picks.
//
// Screen coordinates are pixels with the origin at the top-left of the window.
// The anterior view (yaw = 0, pitch = 0) looks from +Z toward -Z with +Y up.

Camera_Pose :: struct {
    rotation:    Quaternion;     // world -> view (identity: the anterior view)
    offset:      Vector2;        // view-space position of the pivot, mm (pan)
    half_height: float = 120;    // half the visible height at the pivot plane, mm (zoom)
}

// Where the home view puts the heart: a rectangle of the viewport, viewport pixels
// (origin top-left).
Camera_Fit :: struct {
    width, height: float;              // the viewport
    left, top, right, bottom: float;   // the free rectangle inside it
}

// The whole viewport.
camera_fit_viewport :: (width: float, height: float) -> Camera_Fit {
    return .{width, height, 0, 0, width, height};
}

Arcball_Camera :: struct {
    pivot:       Vector3;        // rotation center, model mm
    // The heart's bounding sphere, model mm (set by camera_frame / camera_reset).
    bounds_center: Vector3;
    bounds_radius: float;
    // The last home view and the fit it was made for: camera_set_fit refits it while
    // goal is still this pose.
    home:        Camera_Pose;
    home_fit:    Camera_Fit;
    goal:        Camera_Pose;
    shown:       Camera_Pose;
    perspective: bool;           // false: orthographic (default)
    fov:         float = 30.0 * PI / 180.0;   // vertical, perspective only

    // Derived from goal.rotation after every change, read-only: the direction from the
    // pivot to the eye as yaw (radians about +Y, positive toward +X) and pitch (positive
    // from above). Used by --camera and the selftest.
    yaw, pitch:  float;

    // Arcball drag in progress.
    dragging:      bool;
    drag_from:     Vector3;      // unit vector on the arcball at the press point
    drag_rotation: Quaternion;   // goal.rotation at the press
    drag_center:   Vector2;      // arcball center (the pivot on screen), px
    drag_radius:   float;        // px

    // Reset animation (camera_reset).
    animating: bool;
    anim_t:    float;            // 0..1
    anim_from: Camera_Pose;
}

CAMERA_DAMPING_TAU    :: 0.035;   // seconds: time constant of the damped follow
CAMERA_RESET_SECONDS  :: 0.40;
CAMERA_ZOOM_STEP      :: 0.88;    // half_height factor per wheel step
CAMERA_MIN_HALF_HEIGHT :: 8.0;    // mm
CAMERA_MAX_HALF_HEIGHT :: 1200.0;
CAMERA_EYE_MARGIN     :: 15.0;    // mm: the perspective eye stays this far outside the bounding sphere
CAMERA_ORTHO_EYE_DISTANCE :: 1500.0;   // mm; the ortho eye only sets the near plane
CAMERA_HOME_PITCH     :: 0.12;    // radians: the anterior home view looks slightly from above

// The smallest half_height for the current projection. In perspective the eye then
// sits at least bounds_radius + CAMERA_EYE_MARGIN from the bounds center: the eye is
// at the eye distance from the pivot plane (pan only moves it farther from the pivot),
// and the pivot may lie off the center.
camera_min_half_height :: (c: Arcball_Camera) -> float {
    if !c.perspective || c.bounds_radius <= 0 return CAMERA_MIN_HALF_HEIGHT;
    min_eye := length(c.pivot - c.bounds_center) + c.bounds_radius + CAMERA_EYE_MARGIN;
    return clamp(min_eye * tan(c.fov * 0.5), CAMERA_MIN_HALF_HEIGHT, CAMERA_MAX_HALF_HEIGHT);
}

camera_clamp_half_height :: (c: Arcball_Camera, half_height: float) -> float {
    return clamp(half_height, camera_min_half_height(c), CAMERA_MAX_HALF_HEIGHT);
}

// Distance from the eye to the pivot plane.
camera_eye_distance :: (c: Arcball_Camera, pose: Camera_Pose) -> float {
    if !c.perspective return CAMERA_ORTHO_EYE_DISTANCE;
    return pose.half_height / tan(c.fov * 0.5);
}

camera_eye :: (c: Arcball_Camera) -> Vector3 {
    p := c.shown;
    local := Vector3.{-p.offset.x, -p.offset.y, camera_eye_distance(c, p)};
    return c.pivot + rotate(local, conjugate(p.rotation));
}

// Unit vectors in world space: forward (into the screen), right and up on screen.
camera_basis :: (c: Arcball_Camera) -> forward: Vector3, right: Vector3, up: Vector3 {
    inv := conjugate(c.shown.rotation);
    return rotate(Vector3.{0, 0, -1}, inv), rotate(Vector3.{1, 0, 0}, inv), rotate(Vector3.{0, 1, 0}, inv);
}

camera_view :: (c: Arcball_Camera) -> Matrix4 {
    p := c.shown;
    m := rotation_matrix(Matrix4, p.rotation);
    t := rotate(-c.pivot, p.rotation);
    m._14 = t.x + p.offset.x;
    m._24 = t.y + p.offset.y;
    m._34 = t.z - camera_eye_distance(c, p);
    return m;
}

// OpenGL-style projection with default depth range, as the renderer expects.
camera_projection :: (c: Arcball_Camera, aspect: float) -> Matrix4 {
    a  := ifx aspect > 0 then aspect else 1.0;
    p  := c.shown;
    hh := p.half_height;
    d  := camera_eye_distance(c, p);
    if !c.perspective {
        return orthographic_projection_matrix(-hh * a, hh * a, -hh, hh, 1, d + 1500);
    }
    return make_projection_matrix(c.fov, a, max(2.0, d * 0.05), d + 1500);
}

// Points from the scene toward the light: over the viewer's upper-left shoulder, so
// the lighting stays the same while rotating.
camera_light_dir :: (c: Arcball_Camera) -> Vector3 {
    forward, right, up := camera_basis(c);
    return normalize(-forward + up * 0.65 - right * 0.35);
}

// Moves `shown` toward `goal`. Call once per frame; returns true while it still moves.
camera_update :: (c: *Arcball_Camera, dt: float) -> bool {
    dt = clamp(dt, 0, 0.1);
    if c.animating {
        c.anim_t = min(c.anim_t + dt / CAMERA_RESET_SECONDS, 1);
        e := c.anim_t * c.anim_t * (3 - 2 * c.anim_t);
        c.shown = pose_lerp(c.anim_from, c.goal, e);
        if c.anim_t >= 1 {
            c.animating = false;
            c.shown = c.goal;
        }
        return true;
    }
    if poses_close(c.shown, c.goal) {
        c.shown = c.goal;
        return false;
    }
    a := 1 - exp(-dt / CAMERA_DAMPING_TAU);
    c.shown = pose_lerp(c.shown, c.goal, a);
    return true;
}

// Jumps shown to goal (no damping), e.g. after a programmatic camera change.
camera_snap :: (c: *Arcball_Camera) {
    c.animating = false;
    c.shown = c.goal;
}

// Arcball. Begin at the press point, then call camera_drag_to with the cursor; the
// orientation depends only on the press point and the current point (a drag there and
// back returns exactly to the start).
camera_drag_begin :: (c: *Arcball_Camera, x: float, y: float, width: float, height: float) {
    c.animating     = false;
    c.dragging      = true;
    c.drag_rotation = c.goal.rotation;
    c.drag_radius   = 0.5 * max(max(width, height), 1);
    // The pivot on screen (goal pose): the sphere is centered on what rotates.
    aspect := ifx height > 0 then width / height else 1.0;
    c.drag_center = .{
        width  * 0.5 * (1 + c.goal.offset.x / (c.goal.half_height * aspect)),
        height * 0.5 * (1 - c.goal.offset.y / c.goal.half_height),
    };
    c.drag_from = arcball_vector(c, x, y);
}

camera_drag_to :: (c: *Arcball_Camera, x: float, y: float) {
    if !c.dragging return;
    to := arcball_vector(c, x, y);
    q := arcball_rotation(c.drag_from, to);
    c.goal.rotation = q * c.drag_rotation;
    normalize_or_identity(*c.goal.rotation);
    camera_update_derived(c);
}

camera_drag_end :: (c: *Arcball_Camera) {
    c.dragging = false;
}

// Unit vector on the arcball for a screen point: a sphere of drag_radius pixels around
// the pivot, continued outside by Bell's hyperbolic sheet (no jump at the rim).
arcball_vector :: (c: *Arcball_Camera, x: float, y: float) -> Vector3 {
    r  := max(c.drag_radius, 1);
    px := (x - c.drag_center.x) / r;
    py := (c.drag_center.y - y) / r;
    d2 := px * px + py * py;
    pz := ifx d2 <= 0.5 then sqrt(1 - d2) else 0.5 / sqrt(d2);
    return normalize(Vector3.{px, py, pz}, fallback = .{0, 0, 1});
}

// Shoemake's arcball quaternion: rotation by twice the angle from a to b, about a x b
// (view space). Unit length for unit a and b.
arcball_rotation :: (a: Vector3, b: Vector3) -> Quaternion {
    axis := cross(a, b);
    q := Quaternion.{axis.x, axis.y, axis.z, dot(a, b)};
    normalize_or_identity(*q);
    return q;
}

// The content follows the mouse: one pixel moves the pivot plane by one pixel.
camera_pan :: (c: *Arcball_Camera, dx_px: float, dy_px: float, viewport_height: float) {
    if viewport_height <= 0 return;
    c.animating = false;
    mm_per_px := 2 * c.goal.half_height / viewport_height;
    c.goal.offset.x += dx_px * mm_per_px;
    c.goal.offset.y -= dy_px * mm_per_px;
}

// steps > 0 zooms in, about the pivot's screen position.
camera_zoom :: (c: *Arcball_Camera, steps: float) {
    c.animating = false;
    old := c.goal.half_height;
    c.goal.half_height = camera_clamp_half_height(c, old * pow(CAMERA_ZOOM_STEP, steps));
    c.goal.offset = c.goal.offset * (c.goal.half_height / old);   // the pivot keeps its place on screen
}

// steps > 0 zooms in. The point under the cursor (on the pivot plane) stays under it.
camera_zoom_at :: (c: *Arcball_Camera, steps: float, x: float, y: float, width: float, height: float) {
    if width <= 0 || height <= 0 { camera_zoom(c, steps); return; }
    c.animating = false;
    aspect := width / height;
    nx := 2 * x / width - 1;
    ny := 1 - 2 * y / height;
    old := c.goal.half_height;
    new := camera_clamp_half_height(c, old * pow(CAMERA_ZOOM_STEP, steps));
    c.goal.offset.x += nx * (new - old) * aspect;
    c.goal.offset.y += ny * (new - old);
    c.goal.half_height = new;
}

// Switching to perspective while zoomed in closer than the perspective limit backs the
// eye out to the limit.
camera_set_perspective :: (c: *Arcball_Camera, perspective: bool) {
    c.perspective = perspective;
    camera_apply_zoom_limit(c);
}

camera_toggle_projection :: (c: *Arcball_Camera) {
    camera_set_perspective(c, !c.perspective);
}

// Moves the rotation center (model mm) to the window center, without animation.
camera_set_pivot :: (c: *Arcball_Camera, pivot: Vector3) {
    c.pivot = pivot;
    c.goal.offset = .{};
    camera_apply_zoom_limit(c);
    camera_snap(c);
}

// Pulls the goal zoom back within the limits of the current projection and pivot.
camera_apply_zoom_limit :: (c: *Arcball_Camera) {
    hh := camera_clamp_half_height(c, c.goal.half_height);
    if hh == c.goal.half_height return;
    c.goal.offset = c.goal.offset * (hh / c.goal.half_height);   // the pivot keeps its place on screen
    c.goal.half_height = hh;
}

CAMERA_HOME_MARGIN :: 1.08;   // the home view's bounding sphere fills 1 / 1.08 of the fit's narrower side

// The home view of a bounding sphere: fitted to the narrower side of the fit's free
// rectangle and centered in it (the pan offset moves the pivot there). The anterior view
// by default, or the given direction (radians, as camera_set_yaw_pitch).
camera_home_pose :: (radius: float, fit: Camera_Fit, yaw := 0.0, pitch := CAMERA_HOME_PITCH) -> Camera_Pose {
    pose: Camera_Pose;
    pose.rotation = rotation_from_yaw_pitch(yaw, pitch);
    height := max(fit.height, 1);
    free_w := max(fit.right - fit.left, 1);
    free_h := max(fit.bottom - fit.top, 1);
    pose.half_height = clamp(radius * CAMERA_HOME_MARGIN * height / min(free_w, free_h), CAMERA_MIN_HALF_HEIGHT, CAMERA_MAX_HALF_HEIGHT);
    mm_per_px := 2 * pose.half_height / height;
    pose.offset = .{
        ((fit.left + fit.right) * 0.5 - fit.width * 0.5) * mm_per_px,
        (height * 0.5 - (fit.top + fit.bottom) * 0.5) * mm_per_px,
    };
    return pose;
}

// Jumps to the home view: anterior (F), or the given direction (a case's home view on Open).
camera_frame :: (c: *Arcball_Camera, center: Vector3, radius: float, fit: Camera_Fit, yaw := 0.0, pitch := CAMERA_HOME_PITCH) {
    c.pivot = center;
    c.bounds_center = center;
    c.bounds_radius = radius;
    c.goal  = camera_home_pose(radius, fit, yaw, pitch);
    camera_apply_zoom_limit(c);
    c.home, c.home_fit = c.goal, fit;
    c.dragging = false;
    camera_snap(c);
    camera_update_derived(c);
}

// Animates to the anterior home view (double-click on empty space).
camera_reset :: (c: *Arcball_Camera, center: Vector3, radius: float, fit: Camera_Fit) {
    c.pivot     = center;
    c.bounds_center = center;
    c.bounds_radius = radius;
    c.anim_from = c.shown;
    c.goal      = camera_home_pose(radius, fit);
    camera_apply_zoom_limit(c);
    c.home, c.home_fit = c.goal, fit;
    c.dragging  = false;
    c.animating = true;
    c.anim_t    = 0;
    camera_update_derived(c);
}

// Call when the viewport or its overlays change. While the camera is still at its
// home view (nothing moved it since camera_frame / camera_reset), the home view is
// refitted to the new fit, so the heart stays clear of the overlays.
camera_set_fit :: (c: *Arcball_Camera, fit: Camera_Fit) {
    if fits_equal(fit, c.home_fit) return;
    at_home := c.bounds_radius > 0 && poses_equal(c.goal, c.home);
    c.home_fit = fit;
    if !at_home return;
    rotation := c.goal.rotation;
    c.goal = camera_home_pose(c.bounds_radius, fit);
    c.goal.rotation = rotation;
    camera_apply_zoom_limit(c);
    c.home = c.goal;
    if !c.animating  camera_snap(c);
}

// Sets the orientation from yaw / pitch (radians, as the derived fields), without animation.
camera_set_yaw_pitch :: (c: *Arcball_Camera, yaw: float, pitch: float) {
    c.goal.rotation = rotation_from_yaw_pitch(yaw, pitch);
    camera_snap(c);
    camera_update_derived(c);
}

// Sets the zoom from a perspective eye distance (the --camera "distance").
camera_set_distance :: (c: *Arcball_Camera, distance: float) {
    c.goal.half_height = camera_clamp_half_height(c, distance * tan(c.fov * 0.5));
    camera_snap(c);
}

// World -> view rotation that looks from direction (yaw, pitch) at the pivot, +Y up.
rotation_from_yaw_pitch :: (yaw: float, pitch: float) -> Quaternion {
    qy, qx: Quaternion;
    set_from_axis_and_angle(*qy, .{0, 1, 0}, -yaw);
    set_from_axis_and_angle(*qx, .{1, 0, 0}, pitch);
    q := qx * qy;
    normalize_or_identity(*q);
    return q;
}

camera_update_derived :: (c: *Arcball_Camera) {
    back := rotate(Vector3.{0, 0, 1}, conjugate(c.goal.rotation));
    c.yaw   = atan2(back.x, back.z);
    c.pitch = asin(clamp(back.y, -1, 1));
}

// The view a case opens in (yaw, pitch in radians): the anterior home view, unless
// every graft and collateral of the case's dominance is hidden behind the myocardium
// there. Then it is the view from the side they are on (e.g. a posterior collateral
// in left dominance), with the pitch kept within +-35 degrees.
case_home_view :: (c: *Case, center: Vector3) -> yaw: float, pitch: float {
    anchors: [..] Vector3;
    anchors.allocator = temp;
    curve: [..] Vector3;
    curve.allocator = temp;
    for c.grafts {
        if !segment_exists(it.target_segment, c.dominance) continue;
        graft_curve(c, it, 33, *curve);
        if curve.count  array_add(*anchors, curve[curve.count / 2]);
    }
    for c.collaterals {
        if !segment_exists(it.from_segment, c.dominance) || !segment_exists(it.to_segment, c.dominance) continue;
        collateral_curve(c, it, 33, *curve);
        if curve.count  array_add(*anchors, curve[curve.count / 2]);
    }
    if !anchors.count return 0, CAMERA_HOME_PITCH;

    anterior := view_direction(0, CAMERA_HOME_PITCH);
    for anchors  if point_visible_from(it, anterior) return 0, CAMERA_HOME_PITCH;

    mean: Vector3;
    for anchors  mean += normalize(it - center);
    d := normalize(mean, fallback = anterior);
    LIMIT :: 35.0 * PI / 180.0;
    return atan2(d.x, d.z), clamp(asin(clamp(d.y, -1, 1)), -LIMIT, LIMIT);
}

// Unit vector from the pivot toward the eye for (yaw, pitch), as camera_update_derived.
view_direction :: (yaw: float, pitch: float) -> Vector3 {
    return .{sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)};
}

// True when nothing of the myocardium lies between p and a viewer far away in `toward`.
point_visible_from :: (p: Vector3, toward: Vector3) -> bool {
    STEP :: 1.5;
    s := 4.0;   // start clear of the vessel's own tube and the surface under it
    while s < 260 {
        if myocardium_surface_distance(p + toward * s) < 0 return false;
        s += STEP;
    }
    return true;
}

#scope_file

pose_lerp :: (a: Camera_Pose, b: Camera_Pose, t: float) -> Camera_Pose {
    r: Camera_Pose;
    target := b.rotation;
    if dot(a.rotation, target) < 0  target = -target;   // shortest way round
    r.rotation = slerp(a.rotation, target, t);
    normalize_or_identity(*r.rotation);
    r.offset   = lerp(a.offset, b.offset, t);
    // Zoom in log space, so zooming in and out feel the same.
    r.half_height = exp(lerp(log(a.half_height), log(b.half_height), t));
    return r;
}

poses_equal :: (a: Camera_Pose, b: Camera_Pose) -> bool {
    return a.rotation.x == b.rotation.x && a.rotation.y == b.rotation.y && a.rotation.z == b.rotation.z && a.rotation.w == b.rotation.w &&
           a.offset.x == b.offset.x && a.offset.y == b.offset.y && a.half_height == b.half_height;
}

fits_equal :: (a: Camera_Fit, b: Camera_Fit) -> bool {
    return a.width == b.width && a.height == b.height && a.left == b.left && a.top == b.top && a.right == b.right && a.bottom == b.bottom;
}

poses_close :: (a: Camera_Pose, b: Camera_Pose) -> bool {
    if abs(dot(a.rotation, b.rotation)) < 0.999999 return false;
    hh := max(a.half_height, 1);
    if abs(a.offset.x - b.offset.x) > hh * 0.0002 || abs(a.offset.y - b.offset.y) > hh * 0.0002 return false;
    if abs(a.half_height - b.half_height) > hh * 0.0002 return false;
    return true;
}
