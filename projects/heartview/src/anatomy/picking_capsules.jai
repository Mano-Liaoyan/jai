// Capsules for CPU ray picking: one per centreline interval of every built
// segment, plus the ascending aorta and arch (is_aorta = true).

Capsule :: struct { a, b: Vector3; radius: float; segment: Segment; t0, t1: float; is_aorta: bool; }

collect_pick_capsules :: (out: *[..] Capsule) {
    anatomy_init();
    array_reset_keeping_memory(out);

    for topo: SEGMENT_TOPOLOGY {
        if !topo.built continue;
        c := centerline(topo.segment);
        if c.points.count < 2 || c.length_mm <= 0 continue;
        s := 0.0;
        for i: 0..c.points.count - 2 {
            a := c.points[i];
            b := c.points[i + 1];
            step := length(b - a);
            cap: Capsule;
            cap.a       = a;
            cap.b       = b;
            cap.radius  = max(c.radii[i], c.radii[i + 1]);
            cap.segment = topo.segment;
            cap.t0      = clamp(s / c.length_mm, 0, 1);
            cap.t1      = clamp((s + step) / c.length_mm, 0, 1);
            if i == c.points.count - 2  cap.t1 = 1;
            array_add(out, cap);
            s += step;
        }
    }

    points, radii := aorta_centerline();
    total := polyline_length(points);
    STRIDE :: 3;
    s := 0.0;
    i := 0;
    while i < points.count - 1 {
        j := min(i + STRIDE, points.count - 1);
        step := 0.0;
        for k: i..j - 1  step += length(points[k + 1] - points[k]);
        cap: Capsule;
        cap.a        = points[i];
        cap.b        = points[j];
        cap.radius   = max(radii[i], radii[j]);
        cap.segment  = .NONE;
        cap.t0       = s / total;
        cap.t1       = (s + step) / total;
        cap.is_aorta = true;
        array_add(out, cap);
        s += step;
        i = j;
    }
}
