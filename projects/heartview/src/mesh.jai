// CPU-side mesh data shared by anatomy (producer) and render (consumer).
// Contract file: see docs/design.md §4. Loaded with #load; the loader provides
// #import "Basic" and #import "Math" (see the convention note in case.jai).

Vertex :: struct {
    position: Vector3;
    normal:   Vector3;
    color:    Vector4;   // linear RGBA; renderer multiplies by the per-draw tint
}

Mesh_Data :: struct {
    vertices: [..] Vertex;
    indices:  [..] u32;  // triangle list, counter-clockwise front faces
}

mesh_reset :: (m: *Mesh_Data) {
    array_reset(*m.vertices);
    array_reset(*m.indices);
}
