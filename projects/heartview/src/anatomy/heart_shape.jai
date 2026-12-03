// Procedural myocardium: an implicit blend of ventricles, outflow tract and atria,
// polygonized by marching tetrahedra (closed, fold-free). Also the CPU signed distance used to drape the
// coronaries and keep grafts outside the heart. See docs/design.md §3.
//
// The shapes are authored in a "heart-local" frame (+y = base, +z = anterior,
// +x = patient's left, long axis along y) and tilted into model space so the
// apex points down, left and forward.

#import "Hash_Table";

// Signed distance (mm, approximate) to the epicardial surface; negative inside.
myocardium_surface_distance :: (p: Vector3) -> float {
    return heart_field(model_to_heart(p));
}

// Outward unit normal of the epicardium at (or near) p, from the field gradient.
myocardium_surface_normal :: (p: Vector3) -> Vector3 {
    return field_gradient(myocardium_surface_distance, p);
}

// Moves p along the field gradient until its signed distance is `offset`.
// Used to drape centerlines at surface + radius.
myocardium_project :: (p: Vector3, offset: float, iterations := 8) -> Vector3 {
    q := p;
    for 1..iterations {
        d := myocardium_surface_distance(q) - offset;
        if abs(d) < 0.002 break;
        g := myocardium_surface_normal(q);
        q -= g * d;
    }
    return q;
}

// Outermost epicardial point along the ray origin + dir * s (origin inside the heart).
myocardium_ray_hit :: (origin: Vector3, dir: Vector3) -> Vector3 {
    return heart_to_model(ray_outer_hit(model_to_heart(origin), model_to_heart(normalize(dir))));
}

heart_to_model :: (v: Vector3) -> Vector3 {
    // Rz(TILT_Z) then Rx(TILT_X).
    x1 := v.x * TILT_COS_Z - v.y * TILT_SIN_Z;
    y1 := v.x * TILT_SIN_Z + v.y * TILT_COS_Z;
    z1 := v.z;
    return .{x1, y1 * TILT_COS_X - z1 * TILT_SIN_X, y1 * TILT_SIN_X + z1 * TILT_COS_X};
}

model_to_heart :: (v: Vector3) -> Vector3 {
    y1 :=  v.y * TILT_COS_X + v.z * TILT_SIN_X;
    z1 := -v.y * TILT_SIN_X + v.z * TILT_COS_X;
    x0 :=  v.x * TILT_COS_Z + y1 * TILT_SIN_Z;
    y0 := -v.x * TILT_SIN_Z + y1 * TILT_COS_Z;
    return .{x0, y0, z1};
}

// ---- Heart-local surface helpers (used to route the coronary centrelines) ----

// Grooves where the coronaries run: AV = atria vs ventricles (RCA, LCx),
// IV = left vs right ventricle including the outflow tract (LAD, PDA).
Groove :: enum u8 { NONE; AV; IV; }

// Signed difference of the two parts that meet in the groove; zero on the groove line.
groove_field :: (g: Groove, q: Vector3) -> float {
    if g == .AV return field_atria(q) - field_ventricles(q);
    if g == .IV return field_lv(q) - smin(field_rv(q), sd_capsule(q, RVOT_A, RVOT_B, RVOT_RADIUS), 7);
    return 0;
}

heart_local_field :: (q: Vector3) -> float { return heart_field(q); }

// Point on the long-axis "spine" at height y (heart-local). Rays from it in
// direction theta reach the whole epicardium.
heart_local_axis :: (y: float) -> Vector3 {
    s := clamp((10 - y) / 70, 0, 1);
    return .{lerp(-2.0, LV_C.x, s), y, lerp(0.0, LV_C.z, s)};
}

// Heart-local epicardial point at height y and azimuth theta (degrees; 0 =
// anterior +z, 90 = patient's left +x, -90 = right, 180 = posterior).
heart_local_surface_hit :: (y: float, theta_deg: float) -> Vector3 {
    a := theta_deg * PI / 180;
    return ray_outer_hit(heart_local_axis(y), .{sin(a), 0, cos(a)});
}

// Inverse of heart_local_surface_hit's parameterization (approximately).
heart_local_cylinder_coords :: (q: Vector3) -> y: float, theta_deg: float {
    c := heart_local_axis(q.y);
    return q.y, atan2(q.x - c.x, q.z - c.z) * 180 / PI;
}

// Newton steps along the gradient to signed distance `offset` (heart-local).
heart_local_project :: (q: Vector3, offset: float) -> Vector3 { return project_local(q, offset); }

MYOCARDIUM_COLOR :: Vector4.{0.75, 0.25, 0.22, 0.30};

// Closed surface, outward unit normals, CCW front faces, ~20k triangles.
//
// Marching tetrahedra over the signed distance field on a regular grid (each
// cube split into the 6 Kuhn tetrahedra, which match across neighbouring
// cubes). The result is a closed 2-manifold that cannot fold over itself, and
// every vertex is refined onto the true surface along its grid edge.
build_myocardium_mesh :: (out: *Mesh_Data) {
    mesh_reset(out);

    g: Surface_Grid;
    g.nx = cast(int) ceil((GRID_MAX.x - GRID_MIN.x) / GRID_STEP) + 1;
    g.ny = cast(int) ceil((GRID_MAX.y - GRID_MIN.y) / GRID_STEP) + 1;
    g.nz = cast(int) ceil((GRID_MAX.z - GRID_MIN.z) / GRID_STEP) + 1;
    g.values = NewArray(g.nx * g.ny * g.nz, float);
    defer array_free(g.values);
    defer array_reset(*g.positions);
    defer array_reset(*g.triangles);
    defer deinit(*g.edge_vertex);
    table_ensure_space(*g.edge_vertex, 32768);

    for k: 0..g.nz - 1  for j: 0..g.ny - 1  for i: 0..g.nx - 1 {
        d := heart_field(grid_point(i, j, k));
        if d == 0  d = 0.00001;   // every grid point strictly inside or outside
        g.values[grid_index(*g, i, j, k)] = d;
    }

    // Kuhn decomposition: tetrahedra 0 -> e_a -> e_a + e_b -> 7 for every axis order.
    KUHN :: int.[0,1,3,7,  0,1,5,7,  0,2,3,7,  0,2,6,7,  0,4,5,7,  0,4,6,7];
    corner: [8] int;
    for k: 0..g.nz - 2  for j: 0..g.ny - 2  for i: 0..g.nx - 2 {
        any_in, any_out := false, false;
        for c: 0..7 {
            corner[c] = grid_index(*g, i + (c & 1), j + ((c >> 1) & 1), k + ((c >> 2) & 1));
            if g.values[corner[c]] < 0  any_in = true; else any_out = true;
        }
        if !any_in || !any_out continue;

        t := 0;
        while t < KUHN.count {
            inside: [4] int;  n_in := 0;
            outside: [4] int; n_out := 0;
            for q: 0..3 {
                v := corner[KUHN[t + q]];
                if g.values[v] < 0 { inside[n_in] = v; n_in += 1; } else { outside[n_out] = v; n_out += 1; }
            }
            t += 4;
            if n_in == 0 || n_out == 0 continue;

            center_in, center_out: Vector3;
            for 0..n_in - 1   center_in  += grid_corner(*g, inside[it]);
            for 0..n_out - 1  center_out += grid_corner(*g, outside[it]);
            outward := center_out / cast(float) n_out - center_in / cast(float) n_in;

            if n_in == 1 || n_out == 1 {
                lone   := ifx n_in == 1 then inside[0] else outside[0];
                others := ifx n_in == 1 then outside else inside;
                emit_triangle(*g, edge_vertex(*g, lone, others[0]), edge_vertex(*g, lone, others[1]), edge_vertex(*g, lone, others[2]), outward);
            } else {
                a, b := inside[0], inside[1];
                c, d := outside[0], outside[1];
                ac := edge_vertex(*g, a, c); ad := edge_vertex(*g, a, d);
                bd := edge_vertex(*g, b, d); bc := edge_vertex(*g, b, c);
                emit_triangle(*g, ac, ad, bd, outward);
                emit_triangle(*g, ac, bd, bc, outward);
            }
        }
    }

    array_reserve(*out.vertices, g.positions.count);
    for g.positions {
        v: Vertex;
        v.position = heart_to_model(it);
        v.normal   = heart_to_model(heart_local_normal(it));
        v.color    = MYOCARDIUM_COLOR;
        array_add(*out.vertices, v);
    }
    array_add(*out.indices, ..g.triangles);
}

#scope_file

// Heart-local grid around every primitive (plus the smooth-union bulge).
GRID_MIN  :: Vector3.{-58, -76, -48};
GRID_MAX  :: Vector3.{ 50,  64,  42};
GRID_STEP :: 3.0;

Surface_Grid :: struct {
    nx, ny, nz:  int;
    values:      [] float;
    positions:   [..] Vector3;
    triangles:   [..] u32;
    edge_vertex: Table(u64, u32);
}

grid_point :: (i: int, j: int, k: int) -> Vector3 {
    return GRID_MIN + Vector3.{cast(float) i, cast(float) j, cast(float) k} * GRID_STEP;
}

grid_index :: (g: *Surface_Grid, i: int, j: int, k: int) -> int { return (k * g.ny + j) * g.nx + i; }

grid_corner :: (g: *Surface_Grid, index: int) -> Vector3 {
    return grid_point(index % g.nx, (index / g.nx) % g.ny, index / (g.nx * g.ny));
}

// The surface vertex on grid edge (a, b), shared by every tetrahedron using it.
edge_vertex :: (g: *Surface_Grid, a: int, b: int) -> u32 {
    lo := min(a, b);
    hi := max(a, b);
    key := ((cast(u64) lo) << 32) | cast(u64) hi;
    found := table_find_pointer(*g.edge_vertex, key);
    if found return found.*;

    pa := grid_corner(g, lo);
    pb := grid_corner(g, hi);
    // Regula falsi on the true field, staying on the edge.
    u0, u1 := 0.0, 1.0;
    f0, f1 := g.values[lo], g.values[hi];
    u := f0 / (f0 - f1);
    for 1..5 {
        fu := heart_field(lerp(pa, pb, u));
        if abs(fu) < 0.001 break;
        if (fu < 0) == (f0 < 0) { u0 = u; f0 = fu; } else { u1 = u; f1 = fu; }
        u = u0 + (u1 - u0) * f0 / (f0 - f1);
    }
    index := cast(u32) g.positions.count;
    array_add(*g.positions, lerp(pa, pb, u));
    table_add(*g.edge_vertex, key, index);
    return index;
}

emit_triangle :: (g: *Surface_Grid, a: u32, b: u32, c: u32, outward: Vector3) {
    pa := g.positions[a]; pb := g.positions[b]; pc := g.positions[c];
    if dot(cross(pb - pa, pc - pa), outward) >= 0  array_add(*g.triangles, a, b, c);
    else                                            array_add(*g.triangles, a, c, b);
}

TILT_Z :: 38.0 * PI / 180.0;   // apex toward +X (patient's left)
TILT_X :: -22.0 * PI / 180.0;  // apex toward +Z (anterior)
TILT_COS_Z :: #run cos(TILT_Z);
TILT_SIN_Z :: #run sin(TILT_Z);
TILT_COS_X :: #run cos(TILT_X);
TILT_SIN_X :: #run sin(TILT_X);

// ---- Heart-local primitives (mm) ----
LV_C :: Vector3.{ 10, -10, -6 };   LV_R :: Vector3.{ 32, 58, 31 };   LV_TAPER :: 0.42;
RV_C :: Vector3.{-13,  -4,  9 };   RV_R :: Vector3.{ 32, 46, 25 };   RV_TAPER :: 0.45;
RVOT_A :: Vector3.{ -4, 12, 15 };  RVOT_B :: Vector3.{ 6, 40, 13 };  RVOT_RADIUS :: 12.0;
RA_C :: Vector3.{-34,  30, -6 };   RA_R :: Vector3.{ 16, 25, 20 };
LA_C :: Vector3.{  6,  40, -22 };  LA_R :: Vector3.{ 26, 15, 17 };
LAA_C :: Vector3.{ 26,  44,  2 };  LAA_R :: Vector3.{ 11, 6, 8 };
RAA_C :: Vector3.{-30,  42,  6 };  RAA_R :: Vector3.{ 9, 6, 8 };

GROOVE_K_IV :: 4.0;   // interventricular groove sharpness (smaller = deeper)
GROOVE_K_AV :: 3.0;   // atrioventricular groove

field_lv :: (q: Vector3) -> float { return sd_tapered_ellipsoid(q, LV_C, LV_R, LV_TAPER); }
field_rv :: (q: Vector3) -> float { return sd_tapered_ellipsoid(q, RV_C, RV_R, RV_TAPER); }

field_ventricles :: (q: Vector3) -> float {
    v := smin(field_lv(q), field_rv(q), GROOVE_K_IV);
    return smin(v, sd_capsule(q, RVOT_A, RVOT_B, RVOT_RADIUS), 7);
}

field_atria :: (q: Vector3) -> float {
    a := smin(sd_ellipsoid(q, RA_C, RA_R), sd_ellipsoid(q, LA_C, LA_R), 6);
    a  = smin(a, sd_ellipsoid(q, RAA_C, RAA_R), 3);
    return smin(a, sd_ellipsoid(q, LAA_C, LAA_R), 3);
}

heart_field :: (q: Vector3) -> float {
    return smin(field_ventricles(q), field_atria(q), GROOVE_K_AV);
}

heart_local_normal :: (q: Vector3) -> Vector3 {
    return field_gradient(heart_field, q);
}

project_local :: (p: Vector3, offset: float) -> Vector3 {
    q := p;
    for 1..6 {
        d := heart_field(q) - offset;
        if abs(d) < 0.002 break;
        q -= heart_local_normal(q) * d;
    }
    return q;
}

ray_outer_hit :: (center: Vector3, dir: Vector3) -> Vector3 {
    // Step inward from far outside until the field turns negative, then bisect.
    far := 140.0;
    s := far;
    prev := far;
    while s > 0 {
        d := heart_field(center + dir * s);
        if d < 0 break;
        prev = s;
        s -= max(d * 0.7, 0.4);
    }
    if s <= 0 return center;
    lo := s;     // inside
    hi := prev;  // outside
    for 1..14 {
        mid := (lo + hi) * 0.5;
        if heart_field(center + dir * mid) < 0  lo = mid; else hi = mid;
    }
    return center + dir * ((lo + hi) * 0.5);
}

sd_ellipsoid :: (q: Vector3, c: Vector3, r: Vector3) -> float {
    p := q - c;
    a := Vector3.{p.x / r.x, p.y / r.y, p.z / r.z};
    b := Vector3.{p.x / (r.x * r.x), p.y / (r.y * r.y), p.z / (r.z * r.z)};
    k0 := length(a);
    k1 := length(b);
    if k1 < 0.000001 return -min(r.x, r.y, r.z);
    return k0 * (k0 - 1) / k1;
}

// The lower half narrows toward the pole, giving a bullet-shaped ventricle.
sd_tapered_ellipsoid :: (q: Vector3, c: Vector3, r: Vector3, taper: float) -> float {
    p := q - c;
    if p.y < 0 {
        u := clamp(-p.y / r.y, 0, 1);
        f := 1 - taper * u * u;
        p.x /= f;
        p.z /= f;
        return sd_ellipsoid(p, .{}, r) * (0.5 + 0.5 * f);
    }
    return sd_ellipsoid(p, .{}, r);
}

sd_capsule :: (q: Vector3, a: Vector3, b: Vector3, r: float) -> float {
    pa := q - a;
    ba := b - a;
    h := clamp(dot(pa, ba) / dot(ba, ba), 0, 1);
    return length(pa - ba * h) - r;
}

smin :: (a: float, b: float, k: float) -> float {
    h := clamp(0.5 + 0.5 * (b - a) / k, 0, 1);
    return b + (a - b) * h - k * h * (1 - h);
}

field_gradient :: (f: (Vector3) -> float, p: Vector3) -> Vector3 {
    H :: 0.2;
    g := Vector3.{
        f(p + .{H, 0, 0}) - f(p - .{H, 0, 0}),
        f(p + .{0, H, 0}) - f(p - .{0, H, 0}),
        f(p + .{0, 0, H}) - f(p - .{0, 0, H}),
    };
    return normalize(g, fallback = .{0, 1, 0});
}

