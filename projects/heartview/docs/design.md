# heartview: design spec (v1)

Date: 2026-12-03. Status: approved scope (Section 1), the rest decided by the main session.

A real-time 3D viewer for the heart and its coronary arteries, built like a game in Jai.
Cardiologists can see stenoses (narrowed segments), plan bypass grafts (CABG) and
exchange the case as HL7 FHIR R4 JSON.

**Positioning:** research/teaching prototype. A permanent on-screen banner reads
`Research prototype - not for diagnostic use`. It is not a medical device.

## 1. Goals and success criteria

1. Procedural heart: translucent myocardium, opaque aorta and pulmonary trunk, and a
   coronary tree labeled with the SCCT 18-segment model (right-dominant, see §3).
2. Stenoses: added by clicking a vessel or imported from FHIR. The tube narrows
   visibly and is colored by CAD-RADS band.
3. Grafts: choose LIMA / RIMA / SVG / RADIAL, click the source, then click the target
   point on a coronary artery. A smooth conduit is drawn, and the anastomosis
   (target point) can be dragged along the vessel.
4. Perfusion view: a tree walk marks segments as NORMAL / AT_RISK / REPERFUSED (§5).
5. FHIR R4 JSON Bundle import and export that round-trips: export, then import, gives
   an equal Case.
6. Runs at 60 fps on an Intel iGPU at 1080p, with 4x MSAA.
7. Jai showcase: report the debug and release build times in the README.
   Shaders are compiled in the build metaprogram, not in a separate step.

Out of scope for v1: DICOM/CT, flow physics/FFR, undo, multiple open cases, FHIR
server networking (files only), left-dominant anatomy, a native file dialog (the
path is typed into a text field).

## 2. Layout and ownership

```text
projects/heartview/
  build.jai              debug/release/run + compiles shaders/*.hlsl -> SPIR-V via dxc   [render]
  src/main.jai           window, frame loop, wiring                                       [integration]
  src/case.jai           Case data model: the contract, see §4                            [contracts]
  src/mesh.jai           Vertex / Mesh_Data: the contract, see §4                          [contracts]
  src/anatomy/*.jai      heart mesh, coronary centerlines, tube sweep, graft curve         [anatomy]
  src/analysis/perfusion.jai                                                               [anatomy]
  src/fhir/json.jai, import.jai, export.jai                                                [fhir]
  src/render/*.jai       the ONLY code that touches Vulkan or the ImGui renderer backend   [render]
  src/interact/*.jai     orbit camera, ray picking, tool state machine                     [integration]
  src/ui/*.jai           ImGui panels                                                      [integration]
  shaders/*.hlsl                                                                            [render]
  samples/patient_3vd.json                                                                  [fhir]
  tests/build_tests.jai, tests/harness.jai                                                  [contracts]
  tests/test_<area>.jai  one file per area, owned by that area's agent
  docs/design.md         this file
```

Only the owner of a file edits it. If you need a change to a contract file
(`case.jai`, `mesh.jai`, `tests/harness.jai`), keep it additive (new helper procs).
Never change existing field meaning, and mention the change in your report.

Files under `src/` are pulled in with `#load` from `main.jai` (the app) and from
`tests/build_tests.jai` (the tests). Standard modules only. Nothing outside the
Jai distribution, except that the `Vulkan` and `ImGui` modules ship their own DLLs.

## 3. Anatomy conventions

- Model space is in **millimeters**, right-handed, **+Y = toward the base (up)**,
  +Z = anterior (toward the viewer in the default camera), +X = patient's left.
  The origin is roughly the heart centroid, and the heart is about 120 mm base to apex.
  The apex points to -Y, +X, +Z (down, left, forward), as in real anatomy.
- SCCT segments and the parent topology (right-dominant):

| # | Enum | Name | Parent (branches at parent t) |
|---|------|------|-------------------------------|
| 1 | P_RCA | Proximal RCA | root (right coronary ostium on aortic root) |
| 2 | M_RCA | Mid RCA | 1 @ 1.0 |
| 3 | D_RCA | Distal RCA | 2 @ 1.0 |
| 4 | R_PDA | R-PDA | 3 @ 1.0 |
| 16 | R_PLB | R-posterolateral branch | 3 @ 1.0 |
| 5 | LM | Left main | root (left coronary ostium) |
| 6 | P_LAD | Proximal LAD | 5 @ 1.0 |
| 7 | M_LAD | Mid LAD | 6 @ 1.0 |
| 8 | D_LAD | Distal LAD | 7 @ 1.0 |
| 9 | D1 | First diagonal | 6 @ 1.0 |
| 10 | D2 | Second diagonal | 7 @ 1.0 |
| 17 | RAMUS | Ramus intermedius | 5 @ 1.0 |
| 11 | P_LCX | Proximal LCx | 5 @ 1.0 |
| 12 | OM1 | Obtuse marginal 1 | 11 @ 1.0 |
| 13 | M_LCX | Mid/distal LCx | 11 @ 1.0 |
| 14 | OM2 | Obtuse marginal 2 | 13 @ 0.6 |
| 15 | L_PDA | L-PDA | not built in v1 (left-dominant only) |
| 18 | L_PLB | L-posterolateral branch | not built in v1 (left-dominant only) |

- Vessels hug the epicardial surface: centerline points sit at about the
  myocardium surface + radius. Typical radii: LM 2.2 mm, proximal segments
  1.6–1.9, mid 1.3, distal and branches 0.8–1.1.
- A stenosis narrows the tube radius with a smooth cosine dip, centered at `t`,
  of width `length_mm`, down to `radius * (1 - severity_pct/100)` (min 0.15 mm so an
  occlusion stays visible as a thread).
- Graft sources: LIMA/RIMA are in situ, starting from a fixed point at the left/right
  internal mammary (anterior-superior, about 40 mm above the base, ±25 mm X, +30 mm Z).
  SVG/RADIAL are aorto-coronary, and their source is the point the user clicked on the
  ascending aorta. The conduit is a cubic Bezier from source to target, with control
  points pushed outward from the heart surface so it never cuts through the myocardium.
  Graft tube radius is 2.0 mm.

## 4. Contracts (exact; the contracts agent materializes these)

### src/mesh.jai
```jai
Vertex :: struct {
    position: Vector3;
    normal:   Vector3;
    color:    Vector4;   // linear RGBA; renderer multiplies by the per-draw tint
}
Mesh_Data :: struct {
    vertices: [..] Vertex;
    indices:  [..] u32;  // triangle list, counter-clockwise front faces
}
mesh_reset :: (m: *Mesh_Data);   // array_reset both
```

### src/case.jai
```jai
Segment :: enum u8 {   // value == SCCT segment number
    NONE :: 0;
    P_RCA :: 1; M_RCA :: 2; D_RCA :: 3; R_PDA :: 4; LM :: 5; P_LAD :: 6; M_LAD :: 7;
    D_LAD :: 8; D1 :: 9; D2 :: 10; P_LCX :: 11; OM1 :: 12; M_LCX :: 13; OM2 :: 14;
    L_PDA :: 15; R_PLB :: 16; RAMUS :: 17; L_PLB :: 18;
}
SEGMENT_COUNT :: 19;   // index by cast(int) Segment; 0 unused
segment_name       :: (s: Segment) -> string;   // "Mid LAD"
segment_short_name :: (s: Segment) -> string;   // "mLAD"

Severity_Band :: enum u8 { MINIMAL; MODERATE; SEVERE; OCCLUDED; } // <50, 50-69, 70-99, 100
severity_band :: (pct: float) -> Severity_Band;
SIGNIFICANT_STENOSIS_PCT :: 70.0;

Stenosis :: struct {
    id:           u32;
    segment:      Segment;
    t:            float;    // 0..1 along the segment centerline (arc-length parameter)
    severity_pct: float;    // 0..100 diameter reduction
    length_mm:    float = 6;
    fhir_id:      string;   // source Observation id; "" if created in app
}

Graft_Kind   :: enum u8 { LIMA; RIMA; SVG; RADIAL; }
Graft :: struct {
    id:             u32;
    kind:           Graft_Kind;
    source_point:   Vector3;  // model space; meaningful for SVG/RADIAL
    has_source_point: bool;   // false -> anatomy supplies the default for this kind
    target_segment: Segment;
    target_t:       float;    // 0..1 anastomosis position
    fhir_id:        string;
}

Patient :: struct { fhir_id, mrn, family_name, given_name, birth_date, gender: string; }

Case :: struct {
    patient:  Patient;
    stenoses: [..] Stenosis;
    grafts:   [..] Graft;
    next_id:  u32 = 1;
    revision: u64;   // bumped by every mutating proc; consumers rebuild when it changes
}

// Mutators: all bump revision. Case owns copies of all strings (copy_string).
case_reset            :: (c: *Case);
case_add_stenosis     :: (c: *Case, s: Stenosis) -> u32;   // assigns id, returns it
case_remove_stenosis  :: (c: *Case, id: u32) -> bool;
case_find_stenosis    :: (c: *Case, id: u32) -> *Stenosis; // null if missing; caller edits then calls case_touch
case_add_graft        :: (c: *Case, g: Graft) -> u32;
case_remove_graft     :: (c: *Case, id: u32) -> bool;
case_find_graft       :: (c: *Case, id: u32) -> *Graft;
case_set_patient      :: (c: *Case, p: Patient);
case_touch            :: (c: *Case);
cases_equal           :: (a: *Case, b: *Case) -> bool;      // ignores id/next_id/revision; float eps 1e-3
```

### tests/harness.jai + tests/build_tests.jai
- `jai tests/build_tests.jai` compiles every `tests/test_*.jai` plus `harness.jai` and
  the `src/` files it needs (everything except `main.jai`, `render/`, `ui/` and
  `interact/` files that import Vulkan/ImGui) into `bin/heartview_tests.exe`, then runs it.
  The intermediate path is `.build/tests` so it never collides with the app build.
  The exit code is nonzero on any failure.
- Discovery is done in the metaprogram: each `tests/test_<area>.jai` defines
  `tests_<area> :: ()`. The metaprogram scans the directory and generates a main that
  calls each one with `add_build_string`, so a new test file needs no registration.
- `check :: (cond: bool, msg := "", loc := #caller_location)` records pass/fail and
  prints the file:line on failure. `check_near :: (a: float, b: float, eps := 1e-4, ...)`.
- `-` `-filter <area>` runs only matching areas.

### Anatomy API (src/anatomy/, owned by the anatomy agent)
```jai
Centerline :: struct {
    segment:   Segment;
    built:     bool;              // false for L_PDA / L_PLB in v1
    parent:    Segment;           // NONE for roots
    parent_t:  float;
    points:    [..] Vector3;      // >= 16 samples, roughly uniform arc length
    radii:     [..] float;        // same count, healthy lumen radius
    length_mm: float;
}
anatomy_init     :: ();                                    // builds the static tree once
centerline       :: (s: Segment) -> *Centerline;
segment_sample   :: (s: Segment, t: float) -> position: Vector3, tangent: Vector3, radius: float;
default_graft_source :: (kind: Graft_Kind) -> Vector3;
build_myocardium_mesh   :: (out: *Mesh_Data);              // ventricles + atria blob, outward normals
build_great_vessels_mesh :: (out: *Mesh_Data);             // aorta (ascending + arch stub) + pulmonary trunk
build_coronary_mesh  :: (c: *Case, perf: [] Perfusion_State, out: *Mesh_Data);  // all built segments, stenosis dips, vertex colors (§6)
build_graft_mesh     :: (c: *Case, out: *Mesh_Data);
graft_curve          :: (c: *Case, g: Graft, samples: int, out: *[..] Vector3);
// For picking: capsules of every built segment / aorta
Capsule :: struct { a, b: Vector3; radius: float; segment: Segment; t0, t1: float; is_aorta: bool; }
collect_pick_capsules :: (out: *[..] Capsule);
```

### Perfusion (src/analysis/perfusion.jai)
```jai
Perfusion_State :: enum u8 { NORMAL; AT_RISK; REPERFUSED; }
analyze_perfusion :: (c: *Case, out: *[SEGMENT_COUNT] Perfusion_State);
```

### Renderer API (src/render/, owned by the render agent)
```jai
Mesh_Handle :: struct { index: u32; generation: u32; }
Material    :: enum u8 { OPAQUE; TRANSLUCENT; }   // translucent: alpha blend, no depth write, drawn after opaque, back faces first then front faces
Frame_View  :: struct { view: Matrix4; proj: Matrix4; camera_pos: Vector3; light_dir: Vector3; }

renderer_init     :: (window: Window_Type, width: s32, height: s32) -> ok: bool, error: string;
renderer_shutdown :: ();
renderer_resize   :: (width: s32, height: s32);
mesh_upload       :: (m: *Mesh_Data) -> Mesh_Handle;        // copies to a GPU buffer; m may be freed after
mesh_update       :: (h: Mesh_Handle, m: *Mesh_Data);       // replace contents (deferred-safe w.r.t. frames in flight)
mesh_free         :: (h: Mesh_Handle);
begin_frame       :: (fv: Frame_View, clear: Vector4) -> bool;   // false when minimized: skip the frame
draw_mesh         :: (h: Mesh_Handle, model: Matrix4, tint: Vector4, material: Material);
draw_lines        :: (points: [] Vector3, color: Vector4);  // line list, drawn on top (no depth test)
end_frame         :: ();                                     // records ImGui draw data, submits, presents
// ImGui lifecycle lives in the renderer too: imgui_new_frame() is called by main before building UI.
imgui_new_frame   :: (dt: float);
```

## 5. Perfusion rule (precise)

For each built segment S, take the path from its root ostium to S's **end**.
Events on the path are:
- every stenosis on an ancestor segment A whose `t` is before the point where the path
  leaves A (that is, before the child's `parent_t`), plus every stenosis on S itself;
- every graft anastomosis at those same positions.

Sort the events by position along the path. Start in NORMAL. A stenosis with severity
>= 70 moves the state to BLOCKED. A graft moves it from BLOCKED to REPERFUSED and
leaves NORMAL unchanged; a later >= 70 stenosis moves it back to BLOCKED. After the last
event, BLOCKED maps to AT_RISK. Grafts on sibling branches don't help. A stenosis and a
graft at the same position: the stenosis is processed first.

## 6. Visual design

- Background: dark blue-grey gradient (#14181f → #1d2430).
- Myocardium: translucent warm red `(0.75, 0.25, 0.22, 0.30)`, simple Lambert shading
  plus a rim term so the silhouette reads well.
- Aorta and pulmonary trunk: opaque, desaturated red / blue-violet.
- Coronary vertex colors: NORMAL bright red `(0.90, 0.15, 0.12)`, AT_RISK violet
  `(0.55, 0.35, 0.85)`, REPERFUSED teal `(0.15, 0.75, 0.65)`. Within ±length_mm of a
  stenosis, blend toward the band color: MINIMAL `#f2e86b`, MODERATE `#f5a623`,
  SEVERE `#ff4fd8` (magenta, so it stays distinct from the NORMAL vessel red), OCCLUDED `#ffffff`.
- Grafts: LIMA/RIMA gold, SVG/RADIAL light blue. The anastomosis is shown as a small
  sphere handle.
- Hover shows a white outline-ish highlight: the hovered segment's tube is redrawn with
  `tint (1.3,1.3,1.3,1)`, and an ImGui tooltip reads `Seg 7 - Mid LAD`.

## 7. Interaction (integration agent)

- Camera: orbit around the target. LMB drag = rotate, RMB or MMB drag = pan, wheel = zoom,
  `F` = frame the heart. Default view is anterior.
- Tools (toolbar plus keys `1` Select, `2` Add stenosis, `3` Add graft):
  - Select: click a stenosis or a graft handle to select it. Delete removes it. Drag a
    graft handle to slide `target_t` along the target segment (re-projected
    onto the segment nearest the mouse ray, same segment only).
  - Add stenosis: click a vessel, and a popup offers severity % (slider 0–100) and
    length mm, then OK or Cancel.
  - Add graft: choose the kind in the toolbar. For SVG/RADIAL, the first click must hit the
    aorta and the second a coronary segment. For LIMA/RIMA, the source is implicit, so
    one click on the coronary is enough. Esc cancels.
- Picking: a CPU ray against `collect_pick_capsules`, nearest hit. No GPU readback.
- Panels (ImGui): top bar with the disclaimer banner (always visible, amber) and the file
  path field with Open / Save. Left: patient header plus a findings list (stenoses
  with a band color chip, segment, %, delete) plus a grafts list. Right: a perfusion
  legend and a per-segment status table. Status line: fps and frame ms.

## 8. FHIR R4 mapping

Local code systems are used for everything clinical-specific, because v1 does not
claim conformance to an implementation guide. Mapping to SNOMED CT / LOINC is future
work, and no external codes are invented.

```
CS_FINDING  = "http://heartview.local/fhir/CodeSystem/finding"        codes: coronary-stenosis, stenosis-length, segment-position, cabg-graft
CS_SEGMENT  = "http://heartview.local/fhir/CodeSystem/scct-segment"   code = "1".."18", display = segment_name
CS_GRAFT    = "http://heartview.local/fhir/CodeSystem/graft-kind"     codes: LIMA, RIMA, SVG, RADIAL
EXT_SOURCE  = "http://heartview.local/fhir/StructureDefinition/graft-source-point"   valueString "x,y,z" (mm, model space)
EXT_TARGET_T= "http://heartview.local/fhir/StructureDefinition/graft-target-position" valueDecimal 0..1
UCUM        = "http://unitsofmeasure.org"
```

- Bundle: export `type: "collection"`, entries with `fullUrl: "urn:uuid:<uuid>"`. Import
  accepts collection, transaction, document and searchset.
- Patient: `id`, `identifier[0].value` (MRN), `name[0].family`, `name[0].given[0]`,
  `birthDate`, `gender`.
- Stenosis → Observation: `status: final`, `code.coding[CS_FINDING#coronary-stenosis]`,
  `subject.reference`, `bodySite.coding[CS_SEGMENT#<n>]`,
  `valueQuantity {value: pct, unit: "%", system: UCUM, code: "%"}`,
  `component[]`: `CS_FINDING#stenosis-length` → valueQuantity mm (`code "mm"`), and
  `CS_FINDING#segment-position` → valueQuantity `{value: t, unit: "1", code: "1"}`.
- Graft → ServiceRequest: `status: draft`, `intent: plan`, `code.coding[CS_FINDING#cabg-graft]`,
  `code.text: "LIMA to Mid LAD"`, `category`-free, `subject.reference`,
  `bodySite.coding[CS_SEGMENT#<target>]`, `orderDetail[0].coding[CS_GRAFT#<kind>]`,
  extensions EXT_TARGET_T and (if has_source_point) EXT_SOURCE.
- Subject references are resolved by `Patient/<id>` or by `urn:uuid` fullUrl.
- Import robustness: the importer never crashes. It returns `Import_Result {ok: bool;
  errors: [..] string; warnings: [..] string; skipped_resources: int}`.
  Unknown resource types are skipped and counted. Observations without the stenosis code
  are skipped with a warning. Segments 15/18 or out-of-range numbers are rejected with a
  warning. Severity is clamped to 0..100 with a warning. A missing position defaults to
  t=0.5. Malformed JSON fails with the line and column.
- API:
  `fhir_import_file(path: string, c: *Case) -> Import_Result` (on failure the Case is left untouched),
  `fhir_import_string(text: string, c: *Case) -> Import_Result`,
  `fhir_export_string(c: *Case) -> string`, `fhir_export_file(path, c) -> ok: bool, error: string`.
- JSON module (`src/fhir/json.jai`): a tagged-union `Json_Value` (null/bool/number
  float64/string/array/object with ordered keys), a parser with UTF-8 pass-through
  and `\uXXXX` escapes (including surrogate pairs), a pretty writer with 2-space indent,
  and helpers `json_get(obj, "a", "b", 0, "c")`-style path lookup returning `*Json_Value` or null.
- `samples/patient_3vd.json`: a synthetic patient (clearly fake name "Test, Heart",
  MRN "HV-0001") with three-vessel disease: pLAD 80%, mLCx 75%, mRCA 90%, plus D1 40%.
  It contains no grafts.

## 9. Rendering details (render agent)

- Vulkan 1.1 through the bundled `Vulkan` module. Win32 surface from `Window_Creation`'s
  HWND. Classic render pass, swapchain FIFO (vsync), 2 frames in flight, 4x MSAA color
  and depth `D32_SFLOAT`, and a swapchain recreated on resize or out-of-date.
- Validation layers are enabled in debug builds *if available*. Their absence is not an
  error, and messages go to stderr.
- Shaders: `shaders/*.hlsl` (vertex and pixel entry points `vs_main`/`ps_main`). `build.jai`
  runs the bundled `modules/dxc_compiler/lib/dxc.exe -spirv -T vs_6_0/ps_6_0 -fvk-use-dx-layout`
  at compile time and embeds the bytes into the executable as constants (no .spv files
  at runtime). **Verify first** that the bundled dxc supports `-spirv`. If it doesn't,
  stop and report back, because that changes the plan.
- Pipelines: `mesh_opaque`, `mesh_translucent` (two-pass cull front then back),
  `lines`, `imgui`. Per-draw data (model matrix and tint) goes in push constants. The
  frame UBO holds view, proj, camera_pos and light_dir.
- Mesh memory: one simple bump allocator per big VkDeviceMemory block for buffers, plus
  host-visible staging. `mesh_update` defers freeing old buffers until the frame
  that used them has completed.
- ImGui: the bundled `ImGui` module (DLL). The renderer backend is written in Jai against
  Vulkan: font atlas texture, dynamic vertex and index buffers per frame in flight.
  Platform input (mouse, keys, text, wheel, cursor) comes from Jai's `Input` module.
- Failure: if `renderer_init` fails, main shows a Windows MessageBox with the error text
  and exits with code 1.

## 10. Testing

- Headless tests (no GPU) for: case mutators and `cases_equal`; JSON parse/print
  (escapes, numbers, errors with positions); FHIR import of the sample, export → import
  round-trip equality, and robustness cases; perfusion rule cases (stenosis on ancestor,
  graft past/before the stenosis, sibling graft, stenosis after graft); anatomy
  invariants (every built segment's `points` is continuous with its parent at
  `parent_t` within 0.5 mm, radii > 0, mesh indices in range, normals unit length,
  coronary points are outside the myocardium surface); picking math (ray vs capsule).
- The renderer is verified by running the app and taking a screenshot, and the
  integration agent checks the visuals against §6.
- Every agent runs `jai tests/build_tests.jai` (tests) and/or `jai build.jai` (app) before
  reporting. Build warnings count as failures.

## 11. Work plan (main-session orchestration)

| Wave | Agent | Owns | Depends on |
|------|-------|------|------------|
| 0 | contracts | case.jai, mesh.jai, tests/harness.jai, tests/build_tests.jai, test_case.jai | none |
| 1 | anatomy | src/anatomy/, src/analysis/, test_anatomy.jai, test_perfusion.jai | 0 |
| 1 | fhir | src/fhir/, samples/, test_json.jai, test_fhir.jai | 0 |
| 1 | render | src/render/, shaders/, build.jai, a temporary main.jai test scene | 0 |
| 2 | integration | main.jai, src/interact/, src/ui/, test_picking.jai, README | 1 |
| 3 | review | read-only code review against this spec | 2 |

Agents don't commit. The main session commits after each wave.
