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

// Cache keys for meshes built from the Case: FNV-1a over the bytes of each input.
// Mix only plain values (floats, enums, vectors), field by field, never a struct
// with padding or strings.
KEY_SEED :: 0xcbf29ce484222325;

key_mix :: (key: u64, value: $T) -> u64 {
    #assert type_info(T).type != .STRUCT || T == Vector3 || T == Vector4;
    k := key;
    bytes := cast(*u8) *value;
    for 0..size_of(T) - 1 {
        k ^= cast(u64) bytes[it];
        k *= 0x100000001b3;
    }
    return k;
}
