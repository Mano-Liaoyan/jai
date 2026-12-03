// Orbit camera around a target point. See docs/design.md §7 "Camera".
// Pure math: the caller feeds it mouse deltas in pixels and wheel steps.
//
// yaw = 0, pitch = 0 is the default anterior view: the camera sits on +Z
// (the patient's front) and looks toward -Z, with +Y up.

Orbit_Camera :: struct {
    target:   Vector3;
    yaw:      float;          // radians around +Y; positive moves the camera toward +X
    pitch:    float;          // radians; positive looks from above
    distance: float = 320;    // mm from target to eye
    fov:      float = 40.0 * PI / 180.0;   // vertical
    near:     float = 2;
    far:      float = 4000;
}

CAMERA_ROTATE_SPEED :: 0.008;    // radians per pixel
CAMERA_ZOOM_STEP    :: 0.88;     // distance factor per wheel step
CAMERA_MIN_DISTANCE :: 60.0;
CAMERA_MAX_DISTANCE :: 2000.0;
CAMERA_MAX_PITCH    :: 85.0 * PI / 180.0;

camera_eye :: (c: Orbit_Camera) -> Vector3 {
    cp := cos(c.pitch);
    offset := Vector3.{sin(c.yaw) * cp, sin(c.pitch), cos(c.yaw) * cp};
    return c.target + offset * c.distance;
}

// Unit vectors: forward (eye -> target), right and up on screen.
camera_basis :: (c: Orbit_Camera) -> forward: Vector3, right: Vector3, up: Vector3 {
    forward := normalize(c.target - camera_eye(c), fallback = .{0, 0, -1});
    right   := normalize(cross(forward, .{0, 1, 0}), fallback = .{1, 0, 0});
    up      := cross(right, forward);
    return forward, right, up;
}

camera_view :: (c: Orbit_Camera) -> Matrix4 {
    return make_look_at_matrix(camera_eye(c), c.target, .{0, 1, 0}, x_is_forward = false);
}

// OpenGL-style projection with default depth range, as the renderer expects.
camera_projection :: (c: Orbit_Camera, aspect: float) -> Matrix4 {
    return make_projection_matrix(c.fov, ifx aspect > 0 then aspect else 1.0, c.near, c.far);
}

// Points from the scene toward the light: over the viewer's upper-left shoulder, so
// the lighting stays the same while orbiting.
camera_light_dir :: (c: Orbit_Camera) -> Vector3 {
    forward, right, up := camera_basis(c);
    return normalize(-forward + up * 0.65 - right * 0.35);
}

// Drag right turns the heart to the right; drag down tilts its top toward the viewer.
camera_rotate :: (c: *Orbit_Camera, dx_px: float, dy_px: float) {
    c.yaw   -= dx_px * CAMERA_ROTATE_SPEED;
    c.pitch  = clamp(c.pitch + dy_px * CAMERA_ROTATE_SPEED, -CAMERA_MAX_PITCH, CAMERA_MAX_PITCH);
    while c.yaw >  PI  c.yaw -= TAU;
    while c.yaw < -PI  c.yaw += TAU;
}

// The content follows the mouse: one pixel moves the target plane by one pixel.
camera_pan :: (c: *Orbit_Camera, dx_px: float, dy_px: float, viewport_height: float) {
    if viewport_height <= 0 return;
    _, right, up := camera_basis(c.*);
    mm_per_px := 2 * c.distance * cast(float) tan(cast(float64) (c.fov * 0.5)) / viewport_height;
    c.target += (up * dy_px - right * dx_px) * mm_per_px;
}

// steps > 0 zooms in.
camera_zoom :: (c: *Orbit_Camera, steps: float) {
    c.distance = clamp(c.distance * pow(CAMERA_ZOOM_STEP, steps), CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE);
}

// Default anterior view of a bounding sphere, fitted to the narrower field of view.
camera_frame :: (c: *Orbit_Camera, center: Vector3, radius: float, aspect: float) {
    c.target = center;
    c.yaw    = 0;
    c.pitch  = 0.12;
    half_v := c.fov * 0.5;
    half_h := atan(cast(float) tan(cast(float64) half_v) * max(aspect, 0.1));
    half   := min(half_v, half_h);
    c.distance = clamp(radius / sin(half) * 1.05, CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE);
}
