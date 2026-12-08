# heartview: design

A real-time 3D viewer for the heart and its coronary arteries, built like a game in Jai
with Vulkan and Dear ImGui. Cardiologists see stenoses, document collaterals, plan bypass
grafts (CABG) and exchange the case as HL7 FHIR R4 JSON.

**Positioning:** research/teaching prototype, not a medical device. The footer and the
window title always read `Research prototype – not for diagnostic use`.

## 1. Goals and scope

1. Procedural heart as dark schematic line art: an opaque myocardium, the great vessels
   and a right- or left-dominant coronary tree labelled with the SYNTAX segments (§3).
2. Stenoses, added by clicking a vessel or imported: the tube narrows and carries a ring
   in its severity band colour (§6).
3. Grafts: LIMA / RIMA (in situ, or free and aorto-coronary) or SVG / RADIAL
   (aorto-coronary) to a point on a coronary segment; the anastomosis can be dragged
   along the segment.
4. Collaterals: donor and recipient points, flow, Rentrop grade. Documented findings;
   they don't change perfusion.
5. Perfusion overlay: a topological rule marks segments NORMAL / AT_RISK / REPERFUSED (§5).
6. FHIR R4 JSON Bundle import and export that round-trips to an equal Case (§8).
7. 60 fps at 1080p on an Intel iGPU with its anti-aliasing defaults (§9; GPU time at most
   8 ms): `--bench` shows no frame over 16.7 ms while orbiting, in debug and release, on
   both GPUs of the dev laptop.
8. Shaders are compiled by the build metaprogram. The README reports build times.

Out of scope: DICOM/CT, flow physics/FFR, undo, several open cases, FHIR servers (files
only), co-dominance (SYNTAX has no such option).

## 2. Module layout

```text
build.jai                   debug / release / run / -out; shaders/*.hlsl -> embedded SPIR-V (§9)
src/main.jai                window, CLI, frame loop and pacing, scene sync, input gestures, open/export
src/window_frame.jai        the self-drawn title bar: hit test, moves and resizes through the system (§6.4)
src/segments.jai            SYNTAX segment table, topology, dominance (§3.1); the only copy of the topology
src/case.jai                Case data model and mutators (§4); loads segments.jai
src/mesh.jai                Vertex / Mesh_Data
src/anatomy/                heart shape, great vessels, coronary centrelines and tubes, stenosis rings,
                            grafts, collaterals, tube sweeping, pick capsules
src/analysis/perfusion.jai  perfusion rule (§5)
src/fhir/                   json.jai (parser/writer), import.jai, export.jai (§8)
src/render/                 the only code that touches Vulkan or the ImGui renderer backend (§9)
src/interact/               camera.jai (arcball), picking.jai (ray math), tools.jai (tool state machine)
src/ui/                     style.jai (type scale, spacing), font_file.jai (font file check), theme and fonts, top bar,
                            Case log, footer, viewport overlays, popups
src/platform/               the OS layer: platform.jai (the calls), windows.jai, linux.jai (§7)
src/selftest.jai, bench.jai --selftest and --bench drivers
shaders/                    mesh.hlsl, regions.hlsl, composite.hlsl, smaa_edges.hlsl, smaa_weights.hlsl,
                            smaa_blend.hlsl, final.hlsl, lines.hlsl, imgui.hlsl; common.hlsli, smaa.hlsli
shaders/smaa/               the reference SMAA (github.com/iryoku/smaa, MIT): SMAA.hlsl, AreaTex.h,
                            SearchTex.h, LICENSE.txt, unmodified (§9)
samples/                    patient_3vd.json, patient_left_dominant.json (§8)
tests/                      build_tests.jai (metaprogram), harness.jai, test_<area>.jai (§10)
docs/                       this file; ui_preview.png, look_preview.png, anatomy_preview.png and
                            anatomy_preview_left_dominant.png (front | left | posterior)
```

`src/` files are pulled in with `#load` by `main.jai` and by the main that
`tests/build_tests.jai` generates. The loader imports `Basic` and `Math`; a file that
needs another module imports it itself. Headless files (`case.jai`, `segments.jai`,
`mesh.jai`, `anatomy/`, `analysis/`, `fhir/`, `interact/picking.jai`,
`interact/camera.jai`, `ui/font_file.jai`) never import Vulkan, ImGui, Window_Creation or
Input: they are compiled into the tests. Only Jai distribution modules are used; ImGui links
statically (`ImGui.lib` / `ImGui.a`) and Vulkan uses the system loader, so no shared
libraries are copied. heartview builds and runs on Windows and Linux (X11 / XWayland);
OS calls go through `src/platform/` (§7).

## 3. Anatomy

### 3.1 Segment model (SYNTAX)

The coronary tree is the SYNTAX score tree (the ARTS-modified AHA classification).
Sources:
- SYNTAX score tutorial, "Definitions" / Appendix I:
  <https://syntaxscore.org/index.php/tutorial/definitions>
- The official calculator's segment table and dominance rules (`meDiffuseTableArray` /
  `fillDiffuseTableArray` in <https://syntaxscore.org/calculator/syntaxscore/javascript/frameset.js>)
- Sianos G. et al., "The SYNTAX Score: an angiographic tool grading the complexity of
  coronary artery disease", EuroIntervention 2005;1:219-227 (cited by the tutorial).

Dominance: right = the PDA is a branch of the RCA (4); left = it is a branch of the left
coronary artery (15). The calculator hides 4, 16, 16a–c in left dominance and 15 in right
dominance; everything else, 14/14a/14b included, exists in both: **24 segments in right
dominance, 20 in left**. Segments a dominance lacks get no mesh, no pick capsule and no
perfusion state.

Enum values are internal, in topological order; persist `segment_code`. Parents and
dominance come from the sources; `parent_t`, the cath-lab names and the main-stem flags
(the child that continues the parent's tube) are modelling choices. Of note: 12b sits on
proximal 13 (13 is defined to start after the most distal OM, so strictly 12b leaves near
the 11/13 junction), and 14/14a/14b are siblings along 13, not a chain.

| Code | Enum | Name | `segment_long_name` | Definition (tutorial) | Parent @ t | R | L |
|------|------|------|---------------------|-----------------------|------------|:-:|:-:|
| 1   | RCA_PROX | RCA prox | Right coronary artery, proximal | ostium to half the distance to the acute margin | root (right ostium) | x | x |
| 2   | RCA_MID  | RCA mid  | Right coronary artery, mid | to the acute margin | 1 @ 1, main stem | x | x |
| 3   | RCA_DIST | RCA dist | Right coronary artery, distal | acute margin to the PDA origin | 2 @ 1, main stem | x | x |
| 4   | PDA      | PDA      | Posterior descending (from RCA) | | 3 @ 1 | x | |
| 16  | RPL      | RPL      | Posterolateral branch from RCA | distal to the crux | 3 @ 1 | x | |
| 16a | RPL1     | RPL1     | First posterolateral branch from RCA | from 16 | 16 @ 0.3 | x | |
| 16b | RPL2     | RPL2     | Second posterolateral branch from RCA | from 16 | 16 @ 0.6 | x | |
| 16c | RPL3     | RPL3     | Third posterolateral branch from RCA | from 16 | 16 @ 1 | x | |
| 5   | LM       | LM       | Left main | ostium through the LAD/LCX bifurcation | root (left ostium) | x | x |
| 6   | LAD_PROX | LAD prox | LAD proximal | to and including the first major septal | 5 @ 1, main stem | x | x |
| 7   | LAD_MID  | LAD mid  | LAD mid | | 6 @ 1, main stem | x | x |
| 8   | LAD_DIST | LAD dist | LAD apical | | 7 @ 1, main stem | x | x |
| 9   | D1       | D1       | First diagonal | from 6 or 7 | 6 @ 1 | x | x |
| 9a  | D1A      | D1a      | Additional first diagonal | from 6 or 7, before 8 | 7 @ 0.4 | x | x |
| 10  | D2       | D2       | Second diagonal | from 8 or the 7/8 transition | 7 @ 1 | x | x |
| 10a | D2A      | D2a      | Additional second diagonal | from 8 | 8 @ 0.3 | x | x |
| 11  | CX_PROX  | CX prox  | Proximal circumflex | to and including the OM1 origin | 5 @ 1 | x | x |
| 12  | IM       | IM       | Intermediate/anterolateral | third LM branch | 5 @ 1 | x | x |
| 12a | OM1      | OM1      | Obtuse marginal a | first CX side branch to the obtuse margin | 11 @ 1 | x | x |
| 13  | CX_DIST  | CX dist  | Distal circumflex | distal to the most distal OM, in the AV groove | 11 @ 1, main stem | x | x |
| 12b | OM2      | OM2      | Obtuse marginal b | second branch, same direction as 12a | 13 @ 0.25 | x | x |
| 14  | LPL1     | LPL1     | Left posterolateral | | 13 @ 0.55 | x | x |
| 14a | LPL2     | LPL2     | Left posterolateral a | distal from 14, same direction | 13 @ 0.75 | x | x |
| 14b | LPL3     | LPL3     | Left posterolateral b | distal from 14 and 14a | 13 @ 0.9 | x | x |
| 15  | LPDA     | LPDA     | Posterior descending (from CX) | left dominance | 13 @ 1 | | x |

### 3.2 Geometry

- Model space in **mm**, right-handed: +Y toward the base (up), +Z anterior (toward the
  default viewer), +X the patient's left; origin near the heart centroid. The heart is
  about 120 mm base to apex, the apex pointing down, left and forward.
- Shapes and coronary routes are authored in a heart-local frame (long axis +y = base,
  +z anterior, +x left), tilted into model space by Rz 38° then Rx −22°
  (`heart_to_model` / `model_to_heart`). Route knots are (y mm, θ°) around the long
  axis: θ 0 anterior, 90 left, −90 right, ±180 posterior.
- Chambers: tapered-ellipsoid LV and RV, the RA with its appendage, and the right
  ventricular outflow tract rising up and to the left to the pulmonary valve, which lies
  anterior, superior and left of the aortic valve. The left atrium lies behind the aortic
  root, its roof rising a little to the left; its appendage sits on the upper left
  border, under the left pulmonary artery and beside the pulmonary trunk, tip forward.
- One centreline tree per dominance; LM, LAD, diagonals and IM are shared. The LM
  (about 14 mm) leaves the left sinus behind the pulmonary trunk and below the left
  atrial appendage; the LAD comes forward round the left of the pulmonary root into the
  anterior IV groove and down to the apex; the IM runs down the anterolateral wall
  between the diagonals and the obtuse marginals; the CX turns down into the left AV
  groove. Right: the
  RCA runs in the right AV groove to the crux and gives the PDA (posterior IV groove)
  and the RPL with 16a–c; the short CX gives OM2 and three small 14/14a/14b on the
  lateral wall. Left: a small RCA ends past the acute margin; the CX (13) runs on in the
  posterior AV groove to the crux, gives 14/14a/14b over the inferolateral wall and
  ends as the LPDA in the posterior IV groove.
- Vessels hug the epicardium (centreline at surface + radius + 0.3 mm); main vessels
  are snapped into the AV / IV grooves. A branch leaves its parent along a Hermite
  lead-in on the parent's tangent (take-off at most 30° unless a vessel sets its own,
  e.g. the CX 36° and the PDA 80°). The RCA and LM ostia are
  buried in the aortic sinus wall. Start radii: LM 2.2 mm, proximal 1.5–2.0, mid and
  distal 1.1–1.75, branches 0.8–1.15, tapering along each vessel.
- Stenosis: a smooth cosine dip of the radius centred at `t`, `length_mm` wide, down to
  `radius * (1 - severity_pct/100)` but at least 0.15 mm, so an occlusion is a thread.
  Its ring is a sleeve 0.22 mm outside the narrowed lumen in the band colour, 0.8 mm
  longer than the lesion at each end.
- Great vessels, one mesh and object id each, none passing through another: aorta
  (root in the sinus, ascending to the right, arch running back over the pulmonary
  bifurcation with brachiocephalic, left common carotid and left subclavian stubs,
  descending behind the left atrium, left of the midline); pulmonary trunk (Ø 25 mm,
  anterior and left of the aortic root, dividing under the arch) with the LPA under the
  distal arch and the RPA behind the ascending aorta and the SVC; SVC, IVC; four
  pulmonary veins into the left atrium, a superior and an inferior on each side, the
  left ones a little higher. Each vessel starts inside the heart and is cut where it
  comes out of the epicardium, so it meets the heart without a gap. Every open end
  shows a dark lumen ring.
- Tessellation: the myocardium is a marching-tetrahedra surface on a 1.25 mm grid
  (about 180k triangles, built in parallel); tubes have 24 sides (coronaries), 32
  (grafts, stenosis rings) and 48–96 (great vessels).
- Grafts: a cubic Bezier from source to anastomosis, control points pushed out so the
  conduit stays off the myocardium; radius 2.0 mm, a 3.0 mm handle sphere at the
  anastomosis. An in situ LIMA/RIMA starts at a fixed internal-mammary point (±25 mm X,
  40 mm above the AV groove, +42 mm Z: on the inner chest wall, in front of the heart)
  and heads down the wall before lying down along the target. Aorto-coronary grafts
  (SVG, RADIAL, and a free LIMA/RIMA) start at the clicked aortic point (`has_source_point`), else at a default
  point on the anterior-right ascending aorta (RADIAL a little higher), with the tube
  starting inside the aortic wall so the anastomosis looks flush.
- Collaterals: a 0.8 mm tube along a great-circle arc around the heart centre, draped
  on the epicardium and lifted up to 1.6 mm at mid-arc. None when an end is not in the
  case's dominance.

## 4. Contracts

```jai
// src/mesh.jai
Vertex    :: struct { position: Vector3; normal: Vector3; color: Vector4; }   // display RGBA, times the draw tint
Mesh_Data :: struct { vertices: [..] Vertex; indices: [..] u32; }             // triangle list, CCW front faces
mesh_reset :: (m: *Mesh_Data);

// src/segments.jai
Dominance :: enum u8 { RIGHT; LEFT; }
Segment :: enum u8 {   // topological order; persist segment_code, not the value
    NONE :: 0;
    RCA_PROX; RCA_MID; RCA_DIST; PDA; RPL; RPL1; RPL2; RPL3;    // 1 2 3 4 16 16a 16b 16c
    LM; LAD_PROX; LAD_MID; LAD_DIST; D1; D1A; D2; D2A;          // 5 6 7 8 9 9a 10 10a
    CX_PROX; IM; OM1; CX_DIST; OM2; LPL1; LPL2; LPL3; LPDA;     // 11 12 12a 13 12b 14 14a 14b 15
}
SEGMENT_COUNT :: 26;   // index arrays by cast(int) Segment; 0 unused
segment_is_valid :: (s: Segment) -> bool;
segment_code :: (s: Segment) -> string;   segment_name :: (s: Segment) -> string;   segment_long_name :: (s: Segment) -> string;
segment_from_code      :: (code: string) -> Segment, bool;   // case-insensitive, trims spaces
segment_parent         :: (s: Segment) -> parent: Segment, parent_t: float;
segment_continuation   :: (s: Segment) -> Segment;   // main-stem child; NONE at a vessel end
segment_continued_from :: (s: Segment) -> Segment;
segment_exists         :: (s: Segment, dominance: Dominance) -> bool;
segment_list           :: (dominance: Dominance) -> [] Segment;   // enum order, static storage
dominance_code :: (d: Dominance) -> string;   dominance_from_code :: (code: string) -> Dominance, bool;   // "right"/"left"

// src/case.jai
Severity_Band :: enum u8 { MILD; MODERATE; SEVERE; }   // 0-39, 40-69, 70-100 %
SIGNIFICANT_STENOSIS_PCT :: 70.0;   SIGNIFICANT_LM_STENOSIS_PCT :: 50.0;   MODERATE_STENOSIS_PCT :: 40.0;
STENOSIS_LENGTH_MIN_MM :: 0.5;   STENOSIS_LENGTH_MAX_MM :: 40.0;   // tools, sliders and import clamp to it
stenosis_is_significant :: (segment: Segment, pct: float) -> bool;   // >= 50 % in the LM (5), >= 70 % elsewhere
severity_quantize :: (pct: float) -> float;   // whole percent, 0..100
severity_band :: (pct: float) -> Severity_Band;   is_occluded :: (pct: float) -> bool;   // pct >= 100
Stenosis :: struct {
    id: u32;  segment: Segment;
    t: float;              // 0..1 along the segment centreline (arc length)
    severity_pct: float;   // 0..100 diameter reduction, whole percent (case_add_stenosis quantizes)
    length_mm: float = 6;
    fhir_id: string;       // source resource id; "" if created in the app
}
Graft_Kind :: enum u8 { LIMA; RIMA; SVG; RADIAL; }
Graft_Configuration :: enum u8 { IN_SITU; FREE; }   // LIMA / RIMA only; SVG / RADIAL ignore it
Graft :: struct {
    id: u32;  kind: Graft_Kind;  configuration: Graft_Configuration;
    source_point: Vector3;  has_source_point: bool;   // aorto-coronary grafts; false: the default source
    target_segment: Segment;  target_t: float;        // anastomosis
    fhir_id: string;
}
graft_is_mammary :: (kind: Graft_Kind) -> bool;   // LIMA, RIMA
graft_is_aortic  :: (g: Graft) -> bool;           // SVG, RADIAL, a free LIMA / RIMA
graft_display_name :: (g: Graft) -> string;       // "LIMA", "Free RIMA", "SVG" (temp)
Collateral_Flow :: enum u8 { ANTEGRADE; RETROGRADE; }
Collateral :: struct {
    id: u32;
    from_segment: Segment; from_t: float;   // donor
    to_segment:   Segment; to_t:   float;   // recipient
    flow: Collateral_Flow;
    rentrop_grade: s8 = -1;                 // 0..3, -1 = not graded
    fhir_id: string;
}
Patient :: struct { fhir_id, mrn, family_name, given_name, birth_date, gender: string; }
Case :: struct {
    patient: Patient;  dominance: Dominance;   // RIGHT by default
    stenoses: [..] Stenosis;  grafts: [..] Graft;  collaterals: [..] Collateral;
    next_id: u32 = 1;   // one counter for all findings
    revision: u64;      // bumped by every mutator; consumers rebuild when it changes
}
// Mutators bump revision; the Case owns copies of all strings. add assigns and returns the
// id; remove keeps the order; find returns null if missing (edit, then case_touch).
case_reset :: (c: *Case);   // empty, RIGHT, next_id 1
case_add_stenosis   :: (c: *Case, s: Stenosis) -> u32;     case_remove_stenosis   :: (c: *Case, id: u32) -> bool;   case_find_stenosis   :: (c: *Case, id: u32) -> *Stenosis;
case_add_graft      :: (c: *Case, g: Graft) -> u32;        case_remove_graft      :: (c: *Case, id: u32) -> bool;   case_find_graft      :: (c: *Case, id: u32) -> *Graft;
case_add_collateral :: (c: *Case, k: Collateral) -> u32;   case_remove_collateral :: (c: *Case, id: u32) -> bool;   case_find_collateral :: (c: *Case, id: u32) -> *Collateral;
case_set_dominance :: (c: *Case, d: Dominance);   // keeps findings the new dominance lacks
case_set_patient   :: (c: *Case, p: Patient);
case_touch         :: (c: *Case);
cases_equal        :: (a: *Case, b: *Case) -> bool;
// cases_equal: patient, dominance, ordered findings with fhir_id; ignores id, next_id and
// revision; source_point only when has_source_point, configuration only for LIMA / RIMA;
// floats within 1e-3.

// src/anatomy/
Centerline :: struct {
    segment: Segment;  built: bool;        // built: exists in this tree's dominance
    parent: Segment;  parent_t: float;     // NONE for roots
    points: [..] Vector3;  radii: [..] float;   // >= 16 samples, ~uniform arc length; healthy radius
    length_mm: float;
}
anatomy_init :: ();   // right-dominant tree; the left one is built on first use
anatomy_set_dominance :: (d: Dominance);   anatomy_dominance :: () -> Dominance;   // the tree the next procs read
segment_is_built :: (s: Segment) -> bool;
centerline     :: (s: Segment) -> *Centerline;   centerline_for :: (s: Segment, d: Dominance) -> *Centerline;
segment_sample     :: (s: Segment, t: float) -> position: Vector3, tangent: Vector3, radius: float;
segment_sample_for :: (s: Segment, t: float, d: Dominance) -> position: Vector3, tangent: Vector3, radius: float;
stenosed_radius      :: (c: *Case, s: Segment, t: float) -> float;
default_graft_source :: (kind: Graft_Kind, configuration := Graft_Configuration.IN_SITU) -> Vector3;
graft_source :: (g: Graft) -> Vector3;
build_myocardium_mesh    :: (out: *Mesh_Data);   // closed, outward normals
Great_Vessel :: enum u8 { AORTA; PULMONARY_ARTERY; SVC; IVC; PULMONARY_VEINS; }   // GREAT_VESSEL_COUNT :: 5
build_great_vessel_mesh  :: (v: Great_Vessel, out: *Mesh_Data);
// c.dominance segments with stenosis dips; perfusion colours only with the flag. Makes c.dominance active.
build_coronary_mesh      :: (c: *Case, perf: [] Perfusion_State, out: *Mesh_Data, perfusion_overlay := false);
// The same tubes, one mesh per segment: rebuilds only the segments whose inputs changed
// (dominance, colour, the stenoses that reach them, the start frame of the segment they
// continue) and sets `changed` on them. Returns how many were rebuilt.
Coronary_Tubes :: struct { segments: [SEGMENT_COUNT] Coronary_Tube; }   // Coronary_Tube: mesh, changed, ...
coronary_tubes_update :: (tubes: *Coronary_Tubes, c: *Case, perf: [] Perfusion_State, perfusion_overlay := false) -> rebuilt: int;
build_segment_highlight_mesh :: (c: *Case, s: Segment, color: Vector4, out: *Mesh_Data);   // the hover tube
build_stenosis_ring_mesh :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0);   // only_id != 0: just that one
build_graft_mesh         :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0);
graft_curve              :: (c: *Case, g: Graft, samples: int, out: *[..] Vector3);
build_collateral_mesh    :: (c: *Case, out: *Mesh_Data, only_id: u32 = 0);
collateral_curve         :: (c: *Case, col: Collateral, samples: int, out: *[..] Vector3);   // empty if an end is missing
// What a finding's mesh is built from: equal keys, equal meshes (a ring's key includes the
// other lesions on its vessel).
stenosis_ring_keys  :: (c: *Case, keys: *[..] u64);   // one per stenosis, in Case order
graft_mesh_key      :: (c: *Case, g: Graft) -> u64;   collateral_mesh_key :: (c: *Case, k: Collateral) -> u64;
severity_band_color :: (b: Severity_Band) -> Vector4;   perfusion_color :: (state: Perfusion_State) -> Vector4;
Capsule :: struct {   // CPU picking; rebuild when the Case revision changes
    a, b: Vector3; radius: float;
    segment: Segment; t0, t1: float;   // NONE for the aorta, grafts and collaterals
    is_aorta: bool;                    // ascending aorta and arch
    graft_id, collateral_id: u32;      // != 0: that graft's body / that collateral
}
capsule_is_coronary   :: (cap: Capsule) -> bool;
collect_pick_capsules :: (out: *[..] Capsule, c: *Case);

// src/analysis/perfusion.jai
Perfusion_State :: enum u8 { NORMAL; AT_RISK; REPERFUSED; }
analyze_perfusion :: (c: *Case, out: *[SEGMENT_COUNT] Perfusion_State);   // reads only src/segments.jai

// src/fhir/
Import_Result :: struct { ok: bool; errors: [..] string; warnings: [..] string; skipped_resources: int; }
fhir_import_file   :: (path: string, c: *Case) -> Import_Result;   // on failure the Case is untouched
fhir_import_string :: (text: string, c: *Case) -> Import_Result;   import_result_free :: (r: *Import_Result);
fhir_export_string :: (c: *Case) -> string;
fhir_export_file   :: (path: string, c: *Case) -> ok: bool, error: string;
```

### Renderer (src/render/)
```jai
Mesh_Handle :: struct { index: u32; generation: u32; }   // zero value = no mesh
Material    :: enum u8 { OPAQUE; XRAY; }
//   OPAQUE: lit fill + outlines. XRAY: OPAQUE where visible; where hidden behind opaque geometry
//   a faint ghost (low-alpha fill + silhouette), and never thinner than 1 px (§9).
Frame_View :: struct { view: Matrix4; proj: Matrix4; camera_pos: Vector3; light_dir: Vector3; viewport: Vector4; }
// proj: OpenGL-style (y up, depth -1..1), ortho or perspective, placing the view into the
// viewport in window NDC; the renderer adds the Vulkan clip fix-up. light_dir points toward
// the light. viewport: the 3D rectangle in window px (x, y, w, h; zero = the whole window),
// the only part rendered in 3D.
MAX_OBJECT_ID :: 0xBFFF;   MAX_HIGHLIGHTS :: 4;

renderer_init     :: (window: Window_Type, width: s32, height: s32) -> ok: bool, error: string;
renderer_shutdown :: ();
renderer_resize   :: (width: s32, height: s32);
mesh_upload :: (m: *Mesh_Data) -> Mesh_Handle;   // copies; m may be freed after
mesh_update :: (h: Mesh_Handle, m: *Mesh_Data);  // safe with frames in flight
mesh_free   :: (h: Mesh_Handle);
begin_frame :: (fv: Frame_View, clear: Vector4) -> bool;   // false while minimized: skip the frame
draw_mesh   :: (h: Mesh_Handle, model: Matrix4, tint: Vector4, material: Material, object_id: u16 = 0);
    // Outlines where the object id changes; draws sharing an id 1..MAX_OBJECT_ID are one
    // object; 0 = a fresh id per draw (not highlightable).
highlight_object :: (object_id: u16, color: Vector4, glow := true);
    // This frame, up to MAX_HIGHLIGHTS: outlines take color, the fill and x-ray ghost are
    // tinted toward it; glow adds a soft halo.
draw_lines :: (points: [] Vector3, color: Vector4);   // line list, on top, anti-aliased
end_frame  :: ();   // outlines, overlay lines, ImGui, submit, present
imgui_new_frame :: (dt: float);   imgui_rebuild_fonts :: () -> bool;   // font atlas re-upload (waits for the GPU)
imgui_wants_mouse :: () -> bool;  imgui_wants_keyboard :: () -> bool;   // gate 3D input

Render_Style :: struct {   // the renderer's look: these defaults (§6)
    ambient, diffuse, specular, rim: float;                        // 0.78, 0.40, 0.03, -0.18
    line_color: Vector4; line_width: float;                        // #c8c8c8, 1 px (at least 1)
    boundary_strength, crease_angle_deg, crease_strength: float;   // 1.0, 55, 0.65
    xray_color: Vector4; xray_line_alpha, xray_color_mix: float;   // (0.80, 0.82, 0.85, a 0.06), 0.30, 0.35
    glow_radius, glow_strength, highlight_fill: float;             // 6 px, 0.6, 0.12
    overlay_line_width: float;                                     // 1.5 px
}
renderer_dpi_scale :: () -> float;   renderer_device_name :: () -> string;
renderer_failure :: () -> string;   // "" while it works; else why it stopped (submit or fence wait failed)
renderer_set_render_scale :: (scale: float);   // 1..2, from the next frame
renderer_render_scale :: () -> float;   renderer_msaa_samples :: () -> int;
renderer_frame_stats :: () -> Frame_Stats;
// Frame_Stats: CPU fence_wait/acquire/record/submit/present ms; GPU gpu_ms and its parts
// gpu_pass_ms[GPU_PASS_NAMES] (scene, xray, regions, outlines, smaa_edges, smaa_weights,
// smaa_blend, final, overlay; -1 if unknown); present_mode, presents, swapchain_recreates.
```
Shading: `color * (ambient + diffuse * wrap(n·l)² + rim * (1 - n·v)²) + specular`,
`wrap(x) = x/2 + 1/2`. Pixel sizes are logical px times the DPI scale (window DPI / 96);
the outline width is at least 1 px and not rounded (the outlines are analytic, §9).

## 5. Perfusion rule

For each segment S of `segment_list(c.dominance)`, take the path from its root ostium to
the **end** of S along `segment_parent`. Every segment on it exists in that dominance, so
findings on segments the dominance lacks never take part. Segments outside the
dominance, and index 0, are NORMAL. Collaterals are ignored.

Events on the path: every stenosis on an ancestor A with `t` at or before the point where
the path leaves A (the next segment's `parent_t`), every stenosis on S, and every graft
anastomosis at those same positions. Sort them by position along the path (at equal
positions a stenosis before a graft, else Case order). Start NORMAL. A significant
stenosis (`stenosis_is_significant`: ≥ 50 % in the left main, ≥ 70 % elsewhere) sets
BLOCKED. A graft, in situ or aorto-coronary, turns BLOCKED into REPERFUSED and leaves the
other states alone; a later significant stenosis sets BLOCKED again. After the last event
BLOCKED becomes AT_RISK. Grafts on sibling branches don't help.

## 6. Visual style and UI

Dark schematic line art. The swapchain is UNORM without sRGB conversion, so every colour
below is a display value.
- Flat dark-grey surfaces with soft, low-contrast shading, outlined by thin light-grey
  lines at silhouettes, creases and object boundaries.
- Myocardium and great vessels are OPAQUE. Coronaries, stenosis rings, grafts,
  collaterals and the hover tube are XRAY, so posterior vessels show as faint ghosts.
- Hover: the hovered segment's tube is redrawn 0.15 mm larger with a cyan outline
  (`highlight_object` without glow); a hovered finding, card or callout outlines that
  finding's object. The selection glows.
- Each stenosis ring, graft and collateral is its own mesh and object id (100+, 1100+,
  2100+ by index; myocardium 1, coronaries 3, hover tube 5, great vessels 10–14).

| Item | Value |
|------|-------|
| Background | `#181818` |
| Outlines | `#c8c8c8`, 1 px |
| Myocardium / great vessels / coronaries | `#2a2b2c` / `#333437` / `#3a3b3d` |
| Grafts, collaterals, pending-click markers | cyan `#19c3d3`; graft handle `#73e0ed` |
| Highlight (hover outline, selection glow) | `#59e6ff` |
| Stenosis bands | MILD 0–39 % `#1fa35c`, MODERATE 40–69 % `#f2a516`, SEVERE 70–100 % `#e5352b`; an occlusion is a thin red thread |
| Perfusion overlay (off by default) | AT_RISK violet `#8c59d9`, REPERFUSED teal `#26bfa6` |

Layout (logical px times the UI scale, §6.2):
- **Top bar** (56 px, `#2b2b2b`), also the window's title bar (§6.4): the product mark, "heartview", the view name
  "Procedure planning", then the patient: person icon, `Family, Given`, `ID <mrn>`,
  `Date of birth 12/Apr/1958 (68Y)` (age in whole years on today's local date) and
  `Sex at birth <gender>`, all on one baseline. What doesn't fit before the help button
  is left out, in this order: the view name, sex at birth, date of birth, ID; the name
  is cut with an ellipsis last. At the right a "?" popover lists the controls by group
  (Camera, Tools, Selection, File), the GPU with its frame time and the UI font.
- **Case log** (left, 28 % of the width within 360–560 px, `#1f1f1f`): the event count,
  the dominance selector (Right / Left), the add buttons (Stenosis / Graft / Collateral,
  pressed while their tool is active), then one card per finding in id order: band
  colour dot (cyan for grafts and collaterals), segment name, value (stenosis %, conduit
  kind such as "LIMA" or "Free RIMA", Rentrop grade) and a type line ("Stenosis · Severe ·
  8 mm", "Graft · in situ", "Graft · aorto-coronary", "Collateral · Antegrade"). Values are right-aligned in one
  column with tabular digits; the delete button (on hover) has its own slot right of it,
  so the column doesn't move. Cards have hover and selected (cyan accent bar) states; the
  selected one expands into an editor, one 32 px control row per field (severity
  0–100 % in whole percent, length 0.5–40 mm, position; for a LIMA / RIMA the conduit, In
  situ or Free, and for every graft the anastomosis position; flow and Rentrop grade).
  A finding on a segment the dominance lacks keeps its card, with "not in left
  dominance" on its type line; it isn't drawn or picked in 3D. Text that doesn't fit is
  cut with an ellipsis. Empty: "Case log empty, add an event to start."
- **Viewport**: "Procedure summary" with a one-line summary (dominance, counts) at top
  left, the "Perfusion" switch at top right, the tool banner while an add tool is active
  (§7): in the first corner the heart doesn't cover (top right under the switch, top
  left under the summary, bottom right, bottom left above the legend), at the widest of
  400 / 360 / 320 / 280 px that stays clear; a narrow banner wraps its text and stacks
  the graft choices; failing all, the spot the heart covers least.
  **Callouts**: a box per graft and collateral of the dominance at the nearer side edge,
  with a leader line to the curve's midpoint, e.g. `LIMA (Graft) / LAD mid`, `SVG
  (Graft) / Aorta / RCA mid`, `Free RIMA (Graft) / Aorta / D1`, `CX dist (Collateral) /
  LPL2 / Antegrade (Flow) / Rentrop 2 (Grade)` (title line body-strong, sub-lines
  secondary). Boxes hide while the anchor is
  outside the viewport; a click selects, the selected one has a cyan accent bar and
  leader. The stenosis legend pill sits at bottom centre (plus At risk / Reperfused
  while the overlay is on).
- **Callout layout**: measured with the real fonts, so it holds at any window size and
  scale. Each side is a column from below the summary (right: below the Perfusion
  switch; either: past the tool banner in its corner) to above the legend, with the
  boxes in anchor-y order, each centred on its anchor where it can be, never
  overlapping. When a column is too short: boxes move to the other side while it has
  room; the gaps shrink from 8 to 4 px; the column's boxes collapse to their title line;
  then the boxes farthest from the selection are hidden. When the two columns would
  touch (a narrow viewport), both sides share one column. `--selftest` checks this at 15
  window sizes and scales.
- **Heart framing**: the camera's home view (§7) fits the heart into the part of the
  viewport the overlays leave free (`view_home_fit`): below the title block and the
  Perfusion switch and above the legend pill, 16 px from each, and 24 px from the sides.
  The callout columns reserve no room; their boxes sit at the sides over whatever is
  there. When less than a quarter of the viewport's height or width would be left (a
  tiny window at a large UI scale), the whole viewport is used. `--selftest` checks at
  the same 15 sizes and scales, in both projections, that the heart's projected bounds
  don't touch the title block, the Perfusion switch or the legend pill.
- **Footer** (56 px): the disclaimer with a warning icon, the last file status (cut
  with an ellipsis, with an "Import report" link when there is one), a secondary
  "Open…" and a primary `#2f7fd6` "Export FHIR" button.

### 6.1 Typography

The system UI font (`system_ui_font_paths`, `src/platform/`): on Windows Segoe UI from
`%WINDIR%\Fonts\segoeui.ttf` and `seguisb.ttf` (semibold), on Linux the files
fontconfig picks for `sans-serif` and `sans-serif:semibold` with a `charset` of the
characters the UI writes beyond Latin-1 (U+2013, 2026, 2192, 2212, 2264, 2265), so a
desktop font that lacks them (Roboto: no arrow) is passed over; `--font <ttf>`
or `HEARTVIEW_FONT` overrides both with one file. Every file is checked first
(`src/ui/font_file.jai`), since ImGui asserts on data that is not a font and its
stb_truetype reads table offsets unchecked: a TrueType / OpenType signature (or a
collection, font 0), a table directory and `cmap`, `head`, `hhea`, `hmtx` tables inside
the file and long enough, and glyph outlines (`glyf` + `loca`, or `CFF `). An override
that fails the check is reported on stdout and the system font is used; when that fails
too (or a semibold file alone does, the regular one serves for both), the ImGui default
font, which has Latin-1 only: the UI then writes `-`, `...` and `->` for the en dash,
ellipsis and arrow. If the font atlas can't be uploaded, the UI starts over with the
default font alone. No fonts or third-party branding ship with the project. The scale is one table,
`TYPE_SCALE` in `src/ui/style.jai`, and every text names a style; no call site picks a
size. Sizes are em px at 100 % (CSS font size); ImGui sizes a font by its line height,
so each is loaded at size × (hhea ascender − descender) / unitsPerEm (1.33 for Segoe UI), times the UI scale, rounded to whole pixels: each style is its own ImGui font,
rasterized at its real size (no `FontGlobalScale`), so text stays crisp.

| Style | Size, weight | Colour | Used for |
|-------|--------------|--------|----------|
| TITLE | 22 semibold | `#e6e6e6` | the product name, "Procedure summary" |
| SECTION | 17 semibold | `#e6e6e6` | "Case log", the help popover and modal titles |
| BODY | 16 regular | `#e6e6e6`; form labels muted | card titles, buttons, controls, form labels, header values |
| BODY_STRONG | 16 semibold | `#e6e6e6` | patient name, callout and tooltip titles, tool banner title |
| SECONDARY | 14 regular | muted `#9a9a9a` (callout data `#bcbcbc`) | header labels (ID, Date of birth), card type lines, summary line, callout sub-lines and suffixes, legend, footer notice and status, tooltips, key caps |
| NUMERIC | 16 semibold, tabular | `#e6e6e6` | card values (80 %, LIMA, Rentrop 2), right-aligned |

Hierarchy comes from weight and colour as much as size: a title or value is semibold
and bright, its context is regular, smaller and muted. Text of different styles on one
line shares a baseline. Tabular figures: every digit is drawn in the cell of the widest
digit, so right-aligned values line up digit for digit whatever the font.

### 6.2 Spacing

A 4 px grid (`src/ui/style.jai`), logical px times the UI scale:

| Token | px | Used for |
|-------|----|----------|
| Top bar, footer | 56 | bar heights |
| Caption button | 46 | width of minimize / maximize / close, the top bar's full height |
| Panel padding | 24 × 20 | Case log, bar insets; viewport overlays 24 from the edges |
| Header gap | 16 | a section header (or modal title block) to its content |
| Group gap | 16 | between control groups; Case log separator above and below |
| Item gap | 8 | between buttons, cards, form rows; ImGui item spacing |
| Line gap | 4 | between the lines of one block (title and sub-line) |
| Row | 32 | minimum height of anything clickable: fields, sliders, segmented controls, delete buttons, links |
| Button | 36 | primary and secondary buttons (Case log, footer, modals; modal buttons at least 112 wide) |
| Card | 64 | a finding card's head; padding 16 |
| Overlay padding | 12 | callouts, tool banner, Perfusion switch, import messages |
| Modal padding | 24 | modals; popover 24 × 16; tooltips 12 × 8 |
| Rounding | 6 | cards, callouts, popovers; controls 4, modals 8 |

Theme: no window borders, `#3a3a3a` separators, text `#e6e6e6`, muted `#9a9a9a`,
faint `#6b6b6b`, cards `#262626`, secondary buttons `#333333`; segmented controls and
switches are drawn by the UI. Modals have Cancel and a primary action (Esc / Enter).

### 6.3 DPI

Window sizes are physical pixels. The UI scale is the window's DPI / 96, or
`--ui-scale S` (0.5–4) to see another scale on any monitor.

- **Windows**: per-monitor DPI aware (`SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)`).
  On `WM_DPICHANGED` the window takes the rectangle Windows suggests for the new DPI,
  and the next frame rebuilds the fonts and the style at the new scale
  (`ui_update_fonts_and_style`, `imgui_rebuild_fonts`); the renderer reads the DPI for
  its line widths when it recreates the swapchain.
- **Linux** (X11 / XWayland): one scale for the whole X screen, the desktop's `Xft.dpi`
  from the X resource database, read at startup.

### 6.4 Window frame

heartview draws its own title bar, the same on every OS: the top bar is the title bar.
The window opens maximized (a fixed size with `--size`, and under `--selftest` /
`--bench`; restored it is 1600×900, centered on Windows, at least 640×480).

- **Caption buttons**: minimize, maximize / restore and close at the right end, each 46
  px wide and the bar's full height, flush with the top-right corner (a maximized
  window's corner pixel is Close). Icons are 10 px line drawings with whole-pixel
  strokes: a dash, a square (restore: two offset squares), a cross. Hover washes the
  button white at 9 % (5 % while pressed); Close turns `#c42b1c` with a white cross.
  Tooltips "Minimize", "Maximize" / "Restore", "Close" after the normal delay. The help
  button sits 16 px to their left; the header is clipped before it.
- **Behavior** (`src/window_frame.jai`): `window_hit_test` sorts a window point into
  client, caption (the top bar outside its buttons) and the eight resize zones (6 px
  inside each edge, diagonal within 16 px of a corner; none when maximized). Moving and
  resizing are the window manager's own, so snapping, tiling and drag-to-restore work as
  for any window:
  - **Windows**: the window keeps `WS_OVERLAPPEDWINDOW`; `WM_NCCALCSIZE` makes the whole
    window client area (a maximized one is inset by the frame it hangs over the monitor
    with), `WM_NCHITTEST` answers from `window_hit_test`, `WM_GETMINMAXINFO` sets the
    minimum size, and `DwmExtendFrameIntoClientArea` (1 px) keeps the shadow; Windows 11
    adds the rounded corners and border. Double-click to maximize is the system's.
  - **Linux** (X11): `_MOTIF_WM_HINTS` asks for no decorations, `WM_NORMAL_HINTS` for
    the minimum size; maximize / restore are `_NET_WM_STATE` requests and minimize
    `XIconifyWindow`. `window_frame_update` reads each press: on a resize zone it hands
    the resize to the window manager at once (`_NET_WM_MOVERESIZE`), on the caption once
    the pointer moves 4 px (a click alone does nothing), and a second caption click
    within 0.4 s and 6 px toggles maximize. The window manager keeps the release, so
    ImGui and Input are told the button is up. Resize zones show the X resize cursors,
    and since nothing else draws an edge, a 1 px `#454545` border surrounds the window
    while it is not maximized.

## 7. Interaction

- **Viewport**: the 3D view is the rectangle between the panels. Camera, picking and the
  projection aspect use it; the projection passed to the renderer maps it into the
  full-window framebuffer. 3D input is ignored while ImGui wants the mouse or keyboard.
  A press that moves less than 4 px is a click.
- **Camera** (`src/interact/camera.jai`): quaternion arcball about the heart centre (no
  gimbal or pole lock). Left drag rotates; right or middle drag pans (the pivot plane
  follows the cursor); the wheel zooms toward the cursor (×0.88 half-height per step,
  8–1200 mm). `F` jumps to the anterior home view (slightly from above); a double-click
  on empty space (0.4 s, 6 px) animates there in 0.4 s; opening a case jumps to its home
  view (anterior, or the side its grafts and collaterals are on when the myocardium
  hides all of them from the front). The home view fits the heart's bounding sphere
  (1 / 1.08 of the narrower side) into the free part of the viewport (§6, heart framing)
  and centres it there with the pan offset (`camera_home_pose` with a `Camera_Fit`). A
  resize or a new UI scale refits it while the camera is still at home
  (`camera_set_fit`); a view the user moved stays as it is. `P` toggles orthographic
  (default) and perspective (30° vertical FOV); zoom is a half-height at the pivot, so
  toggling keeps the heart's size. In perspective the eye stays at least
  `CAMERA_EYE_MARGIN` (15 mm) outside the heart's bounding sphere: the zoom stops there,
  and toggling to perspective while zoomed in closer backs the eye out to it.
  Exponential damping (τ 35 ms), no inertia.
- **Tools** (`src/interact/tools.jai`): the add buttons or keys `1` Select, `2` Add
  stenosis, `3` Add graft, `4` Add collateral. While an add tool is active, a banner in a
  corner of the viewport (§6) names it and shows "Step n of m", what to click, any
  feedback ("Click the ascending aorta first (proximal anastomosis).") and Cancel. Add
  tools are one-shot: once the finding is added, Select is active with it selected.
  - **Select**: click a stenosis (its marker, or the vessel within the lesion), a graft
    handle or conduit, a collateral, a card or a callout; empty space clears. `Delete`
    removes the selection. Dragging a graft handle slides `target_t` to the point of
    its target segment nearest the mouse ray.
  - **Add stenosis**: click a coronary segment; a popup sets severity (0–100 % in whole
    percent, default 70) and length (0.5–40 mm, default 6), shows the band and, when
    significant (≥ 50 % in the left main, ≥ 70 % elsewhere), "significant: downstream
    territory at risk"; Add or Cancel.
  - **Add graft**: the banner picks the conduit, and for LIMA / RIMA In situ or Free.
    In situ LIMA / RIMA: one click on the target segment. SVG / RADIAL and a free LIMA /
    RIMA: the aorta first (proximal anastomosis), then the target.
  - **Add collateral**: click the donor point, then the recipient (at least 4 mm away
    on the same segment); a popup sets the flow (default retrograde) and the Rentrop
    grade (not graded or 0–3, with its definition), Add or Cancel.
  - A pending SVG/RADIAL source or collateral donor is a cyan marker with a rubber band
    to the cursor.
  - `Esc` drops a pending click, popup or drag; with nothing pending it leaves an add
    tool for Select, and in Select it clears the selection.
- **Hover** picks with the tool's filter (coronaries for stenosis and collateral tools,
  the aorta for the first SVG/RADIAL click). The tooltip shows a segment's name and
  `Segment 7 · LAD mid` (code and `segment_long_name`), "Ascending aorta", or a
  description of the hovered stenosis, graft or collateral.
- **Picking**: a CPU ray against `collect_pick_capsules` and spheres around graft handles
  and stenosis markers, nearest hit; no GPU readback.
- **Files**: "Open…" (`Ctrl+O`) and "Export FHIR" (`Ctrl+S`) open modal file dialogs in
  the folder of the current file: on Windows `GetOpenFileNameW` / `GetSaveFileNameW`, on
  Linux kdialog (preferred on KDE) or zenity; Export suggests `<MRN>.json`, and a name
  without an extension gets `.json`. An
  import with errors or warnings opens the Import report (status, file, counts,
  messages); with only skipped resources the footer links to it.
- **Command line** (README): on Windows the arguments are read from `GetCommandLineW` /
  `CommandLineToArgvW` and converted to UTF-8, so a case path with any characters opens;
  on Linux they arrive as UTF-8.
- **Platform layer**: everything above that depends on the OS (DPI, frame-cap sleep,
  refresh rate, command line, environment, message box, system font, file dialogs) is
  in `src/platform/windows.jai` and `src/platform/linux.jai` behind the same calls,
  listed in `src/platform/platform.jai`.

## 8. FHIR R4 mapping

heartview claims no implementation guide, so clinical codes use local code systems; no
SNOMED CT / LOINC codes are claimed. R4 `value[x]` has no `code` type, so flow and
dominance are `valueCodeableConcept`s.

```
CS_FINDING         = http://heartview.local/fhir/CodeSystem/finding
                     coronary-stenosis, stenosis-length, segment-position, cabg-graft, coronary-collateral,
                     collateral-from, collateral-from-position, collateral-to, collateral-to-position,
                     collateral-flow, rentrop-grade, coronary-dominance
CS_SEGMENT         = http://heartview.local/fhir/CodeSystem/syntax-segment       code = segment_code, display = segment_name
CS_GRAFT           = http://heartview.local/fhir/CodeSystem/graft-kind           LIMA, RIMA, SVG, RADIAL
CS_GRAFT_CONFIG    = http://heartview.local/fhir/CodeSystem/graft-configuration  in-situ, free (LIMA / RIMA)
CS_COLLATERAL_FLOW = http://heartview.local/fhir/CodeSystem/collateral-flow      antegrade, retrograde
CS_DOMINANCE       = http://heartview.local/fhir/CodeSystem/coronary-dominance   right, left
EXT_SOURCE         = http://heartview.local/fhir/StructureDefinition/graft-source-point     valueString "x,y,z" (mm, model space)
EXT_TARGET_T       = http://heartview.local/fhir/StructureDefinition/graft-target-position  valueDecimal 0..1
UCUM               = http://unitsofmeasure.org
```

- **Bundle**: export `type: "collection"`, each entry `fullUrl: "urn:uuid:<v4>"`, in the
  order Patient, dominance, stenoses, grafts, collaterals (Case order). `id` is written
  only when the Case has a `fhir_id`. Floats are the shortest decimal that reads back as
  the same float32. Import accepts collection, transaction, document and searchset.
- **Patient**: `id`, `identifier[0].value` (MRN), `name[0].family`, `name[0].given[0]`, `birthDate`, `gender`.
- **Dominance** → Observation, always exported: `status: final`,
  `code CS_FINDING#coronary-dominance`, `subject`, `valueCodeableConcept CS_DOMINANCE#right|left`.
- **Stenosis** → Observation: `status: final`, `code CS_FINDING#coronary-stenosis` (text
  "LAD mid stenosis"), `subject`, `bodySite CS_SEGMENT#<code>`, `valueQuantity {value:
  pct (whole percent), unit "%", system UCUM, code "%"}`, `component[]`: `stenosis-length` →
  valueQuantity mm (`code "mm"`), `segment-position` → valueQuantity `{value: t, unit
  "1", code "1"}`.
- **Graft** → ServiceRequest: `status: draft`, `intent: plan`, `code CS_FINDING#cabg-graft`
  (text "LIMA to LAD mid", "Free RIMA to D1"), `subject`, `bodySite[0]
  CS_SEGMENT#<target>`, `orderDetail[0] CS_GRAFT#<kind>`, for LIMA / RIMA `orderDetail[1]
  CS_GRAFT_CONFIG#in-situ|free` ("In situ graft" / "Free graft"), extensions EXT_TARGET_T
  and, when `has_source_point`, EXT_SOURCE.
- **Collateral** → Observation: `status: final`, `code CS_FINDING#coronary-collateral`
  (text "LAD mid to PDA (retrograde)"), `subject`, no top-level value, `component[]` in
  order: `collateral-from` → valueCodeableConcept `CS_SEGMENT#<code>`,
  `collateral-from-position` → valueQuantity `{value: from_t, unit "1", code "1"}`,
  `collateral-to`, `collateral-to-position` (the same for the recipient),
  `collateral-flow` → valueCodeableConcept `CS_COLLATERAL_FLOW#…`, and only when graded
  `rentrop-grade` → valueInteger 0..3.
- **Subject** resolves as `Patient/<id>`, a full URL ending in it, or the Patient
  entry's fullUrl. A missing subject is accepted with a warning; another patient's
  reference skips the finding.

Import robustness: the importer never crashes. It maps into a temporary Case that is
swapped in only without errors; warnings don't fail an import.
- Errors: unreadable file, malformed JSON (with line and column), a root that is not a
  Bundle, an unsupported Bundle type, a non-array `entry`.
- The first Patient is imported, later ones skipped; none gives a warning.
- Dominance is read in a pre-pass, so it may sit anywhere. The first readable one wins;
  later and unreadable ones (anything but right/left, case-insensitive; a plain
  `valueString` is accepted) are skipped with a warning. Without one: right, with a warning.
- Unknown resource types are skipped (counted, no warning). Skipped with a warning:
  other Observations and ServiceRequests, a finding whose segment code is missing or not
  SYNTAX ("18", "7x"), a stenosis without a numeric severity, a graft without a known
  kind.
- A finding on a segment the case's dominance lacks (15 in right; 4, 16, 16a–c in left)
  is kept, with the warning "… is on segment 15 (LPDA), which is not shown in right
  dominance; kept". It stays in the Case and the Case log, isn't drawn or pickable in
  3D, takes no part in perfusion, exports as usual and shows again when the dominance is
  switched.
- Clamped with a warning: severity to 0..100, stenosis length to 0.5..40 mm
  (`STENOSIS_LENGTH_MIN_MM` / `_MAX_MM`, the same range as the tools and sliders),
  positions to 0..1. Severity is then rounded to whole percent, with a warning when that
  changes it ("rounded to 63 % (whole percent)"). A missing position (stenosis, graft,
  either collateral end) is 0.5, a missing flow retrograde, a stenosis-length without a
  value 6 mm, each with a warning. A graft configuration other than in-situ / free warns
  and is in situ; a source point that can't be read or lies outside ±500 mm warns and
  the default source is used. A Rentrop grade that isn't an integer 0..3 warns and is
  "not graded".
- `skipped_resources` counts every resource that did not become part of the Case.

JSON (`src/fhir/json.jai`): a tagged `Json_Value` (null / bool / number float64 / string
/ array / object with ordered keys); a parser with UTF-8 pass-through, `\uXXXX` escapes
including surrogate pairs and a depth limit of 128; a writer with 2-space indentation;
path lookups `json_get(v, "a", "b", 0, "c") -> *Json_Value` (null if missing),
`json_get_string`, `json_get_number`.

Samples (synthetic patients):
- `patient_3vd.json`: "Test, Heart", MRN HV-0001, right dominance: LAD prox (6) 80 %, CX
  dist (13) 75 %, RCA mid (2) 90 %, D1 (9) 40 %, and a septal collateral LAD mid (7) →
  PDA (4), retrograde, Rentrop 2. No grafts; one Encounter, skipped on import.
- `patient_left_dominant.json`: "Test, Left", MRN HV-0002, left dominance: CX prox (11)
  60 %, LPL1 (14) 50 %, LPL2 (14a) 100 %, LPDA (15) 70 %, LAD mid (7) 75 %, RCA mid (2)
  30 %, and a CX dist (13) → LPL2 (14a) antegrade collateral, not graded.

## 9. Rendering

- **Device**: Vulkan 1.1 through the distribution's `Vulkan` module, a surface from
  `Window_Creation`'s window: Win32 (`VK_KHR_win32_surface`, the HWND) on Windows, Xlib
  (`VK_KHR_xlib_surface`, declared in `vk_device.jai` since the module's Linux bindings
  lack it) on Linux. A GPU qualifies with Vulkan 1.1, `VK_KHR_swapchain`, a
  graphics queue that can present to the window and the `independentBlend` feature
  (enabled on the device: the x-ray pipelines blend the colour attachment and leave the
  G-buffer untouched, so each attachment has its own blend state). The discrete GPU is
  preferred; `HEARTVIEW_GPU=integrated` prefers the integrated one. 2 frames in flight; the swapchain is recreated on resize,
  out-of-date or suboptimal. Debug builds enable `VK_LAYER_KHRONOS_validation` when it is
  installed (messages to stderr).
- **Present and pacing**: MAILBOX when available, else FIFO
  (`HEARTVIEW_PRESENT=fifo|mailbox|immediate` forces a supported mode). The loop caps
  itself at 1.25 × the refresh rate of the window's monitor (re-read every 60 frames; on
  Linux the X screen's, from XRandR) with a precise sleep and a final 1 ms spin: on
  Windows a high-resolution waitable timer on a main thread at
  `THREAD_PRIORITY_HIGHEST`, on Linux `clock_nanosleep` at normal priority. Why: with FIFO on the NVIDIA GPU of the hybrid dev laptop
  the frame fence waited 50–550 ms; at normal priority timer wake-ups came up to 15 ms
  late; the margin lets a CPU spike of a few ms still make the next vblank.
- **Shaders**: `shaders/*.hlsl` with `vs_main` / `ps_main`. `build.jai` runs dxc (Windows:
  the distribution's `modules/dxc_compiler/lib/dxc.exe`; Linux: `dxc` on PATH) `-spirv -fvk-use-dx-layout
  -fspv-target-env=vulkan1.1 -WX -T vs_6_0|ps_6_0` in parallel and embeds the words as
  `SPIRV_<NAME>_VS` / `_PS` constants; no .spv is read at runtime. The .spv cache in
  `.build/shaders` is rebuilt when an FNV-1a hash of the `.hlsl` and `.hlsli` files under
  `shaders/` (subfolders hold includes only) and `build.jai` changes. A dxc error or
  warning fails the build.
- **Anti-aliasing**, all vendor-neutral: MSAA, analytic outlines, SMAA 1x and
  supersampling. The preview shows render scale 1 (the integrated GPU's default)
  without and with SMAA, zoomed 3x: ![MSAA and outlines / with SMAA 1x](aa_preview.png)
  - **MSAA**: 8x on a discrete GPU when the limits (framebuffer colour and depth,
    sampled colour) and `vkGetPhysicalDeviceImageFormatProperties` of every scene
    attachment with its usage allow it, else 4x (guaranteed by Vulkan). An integrated GPU
    uses 4x: on the Intel iGPU 8x costs about 1 ms more and passes the 8 ms budget (§1).
  - **Render scale** 1..2 (supersampling): 1.5 on a discrete GPU, 1 on an integrated
    one; `HEARTVIEW_RENDER_SCALE`, `--render-scale` or `renderer_set_render_scale`
    override it. Scene targets larger than 768 MB or the image size limit lower it.
- **Viewport rectangle**: the scene targets cover only `Frame_View.viewport` at the
  render scale. The renderer maps the projection from window NDC into the rectangle;
  `draw_lines` maps back into the window.
- **Object indices**: every object drawn in a frame gets a compact index 1..255 in
  first-draw order (0 = background; past 255 the last index is shared), so one G-buffer
  byte holds it. Highlights are matched by index.
- **Pass 1, scene** (MSAA): colour (`A2B10G10R10` if supported with linear filtering,
  else `RGBA8`), a G-buffer `RGBA8` (rg octahedral view-space normal, b object index)
  and a transient `D32_SFLOAT` depth. Colour and G-buffer resolve to 1x. Order: opaque
  and the visible part of XRAY (writing the G-buffer), then the hidden part of XRAY
  (depth test GREATER, blended, no G-buffer write). XRAY vertices move out along the
  normal so the tube is at least 1 output px wide at its depth: thin distal branches
  stay continuous instead of breaking into dots.
- **Regions** (`regions.hlsl`, `R32_UINT`): a region is one object, and within it
  normals closer than the crease band's lower angle. Per pixel the MSAA samples are
  sorted into at most two regions A (the larger) and B; the texel packs both objects,
  the sample count of A and A's normal (6 + 6 bit octahedral). Pixels whose 1x average
  equals sample 0 skip the samples.
- **Outlines** (`composite.hlsl`): analytic. From each pixel the region is followed
  along ±x and ±y up to `ceil(width / 2 + 1/2)` px (at most 3); the border is where the
  fraction of the pixel's region drops below 1/2, placed within a partly covered pixel at
  (fraction − 1/2) scaled by the edge's slope from the coverage gradient. The two axis
  distances combine into the perpendicular one (1/d² = 1/dx² + 1/dy²), and the pixel
  takes the box-filtered coverage of a line of the outline width (`line_width` × DPI ×
  render scale) centred on the border. So the lines are smooth, equally wide at every
  angle, and move with the geometry rather than snapping between pixels. An object
  change is a boundary or silhouette (`boundary_strength`); a normal turning by more
  than `crease_angle_deg` (smoothstep over the 8° below it) is a crease, which also
  catches occluding contours, so no depth edges are needed. Neighbours come from four
  Gathers in a pinwheel; pixels inside a region exit early. The highlight glow is added
  here too.
- **SMAA 1x**: the reference implementation by Jimenez, Echevarria, Masia, Navarro and
  Gutierrez (github.com/iryoku/smaa, MIT license), on the composite, before ImGui. Its
  `SMAA.hlsl` is in `shaders/smaa/` unmodified, with the license; `smaa.hlsli` configures
  it through its porting API (`SMAA_CUSTOM_SL`: `Texture2D`, `SampleLevel` with the
  bilinear and nearest clamp samplers, `[flatten]` / `[branch]`; `SMAA_RT_METRICS` from
  the frame UBO) and `SMAA_PRESET_HIGH`: threshold 0.1, 16 orthogonal and 8 diagonal
  search steps, corner rounding 25, no predication. The passes are the reference's: the
  vertex shaders compute its offsets (`SMAA*VS`) and the pixel shaders call
  `SMAAColorEdgeDetectionPS`, `SMAABlendingWeightCalculationPS` (subsample indices 0)
  and `SMAANeighborhoodBlendingPS`. The lookup textures are the reference's
  precomputed `AreaTex.h` (160 × 560, uploaded as `R8G8_UNORM`) and `SearchTex.h`
  (64 × 16, `R8_UNORM`); `build.jai` reads the byte arrays as data and embeds them
  (cached in `.build/smaa` while the headers are unchanged). Edges are detected on
  colour, not luma: hue-only edges such as a red stenosis ring on a violet AT_RISK
  vessel in the perfusion view differ by under the 0.1 threshold in luma but not per
  channel, and the composite is gamma-space as the reference requires. Depth or object
  predication would not help: the geometric edges are already smooth from MSAA and the
  outlines, and SMAA is there for what they don't cover, colour edges and the x-ray
  ghosts, which write neither depth nor object index.
- **Final** (`final.hlsl`), into the swapchain inside the viewport rectangle: at
  render scale 1 the SMAA blending; above it the SMAA output downsampled with an exact
  area (box) filter, each source texel weighted by its overlap with the output pixel,
  which keeps 1 px lines crisp. Then a 1/255 dither. The rest of the swapchain is
  cleared; `draw_lines` (instanced anti-aliased quads) and ImGui follow at full window
  size.
- **Per-draw data** (model matrix, tint, shading mode, object index, minimum width) is in
  push constants; the frame UBO holds matrices, camera, light, Render_Style, the
  viewport mapping and highlights. An ortho projection is detected from the matrix
  (`_44 = 1`, `_43 = 0`); the view vector is then constant.
- **GPU timestamps** per pass (`Frame_Stats.gpu_pass_ms`, printed by `--bench`). At
  1920 × 1080 (`--bench`, p50, ms):

  | GPU (MSAA, scale) | scene | xray | regions | outlines | SMAA e / w / b | final | overlay | total |
  |---|---|---|---|---|---|---|---|---|
  | RTX A1000 (8x, 1.5) | 0.34 | 0.19 | 0.07 | 0.21 | 0.08 / 0.08 / 0.07 | 0.06 | 0.04 | 1.14 |
  | Intel iGPU (4x, 1.0) | 1.35 | 1.57 | 0.31 | 2.03 | 0.34 / 0.39 / – | 0.54 | 0.51 | 7.03 |

  At render scale 1 the neighbourhood blending is part of `final`.
- **Memory**: meshes are ranges in big device-local blocks (first-fit free list with
  coalescing), uploaded through staging; a freed range is reused once its frames completed.
- **ImGui**: the distribution's `ImGui` module (1.89.6, static; on Linux it needs `libm`); the Vulkan backend is
  Jai code, platform input comes from Jai's `Input` module.
- **Scene sync** (`main.jai`): myocardium and great vessels are built once. When the
  Case revision or the overlay toggle changes, perfusion and the pick capsules are
  recomputed, and only the meshes whose inputs changed are rebuilt into their GPU
  meshes: the coronary tree is one mesh per segment (`coronary_tubes_update`), and each
  stenosis ring, graft and collateral has its own mesh with a key of what it is built
  from (`stenosis_ring_keys`, `graft_mesh_key`, `collateral_mesh_key`); unchanged keys
  keep their mesh, and the meshes of findings that are gone are freed. So a slider or
  handle drag rebuilds the segments the edit reaches and the edited finding. A hover tube
  is built on a segment's first hover after a change. `--bench` counts the scene syncs
  and the coronary segment and finding meshes they rebuilt.
- **Failure**: if the window or `renderer_init` fails (no qualifying GPU among them), a
  MessageBox shows the error and the program exits with code 1. If `vkQueueSubmit` or
  the frame fence wait fails later (device lost, out of memory), the renderer stops:
  `renderer_failure` says why and `begin_frame` returns false; the main loop then shows
  "The GPU stopped rendering" with the reason in a MessageBox and exits with code 1
  (unsaved changes are lost). A failed submit queued nothing, so waiting on its fence
  or presenting would hang.

## 10. Testing

- `jai tests/build_tests.jai` compiles `harness.jai`, every `tests/test_<area>.jai` and
  the headless `src/` files (§2) into `bin/heartview_tests` (`.exe` on Windows; intermediates in
  `.build/tests`) and runs it; the exit code is nonzero on a build or check failure.
  `- -filter <text>` runs the areas whose name contains it; `- -norun` only builds.
- Each test file defines `tests_<area> :: ()`; the metaprogram scans the directory and
  generates the main, so a new file needs no registration.
- `check :: (cond: bool, msg := "", loc := #caller_location) -> bool` records the result
  and prints file:line on failure; `check_near :: (a: float, b: float, eps := 0.0001,
  msg := "", loc := #caller_location) -> bool`.
- Areas: **segments** (table, codes, topology, dominance), **case** (mutators, ids,
  revision, `cases_equal`), **json** (parse and print, escapes, numbers, error positions),
  **fhir** (sample import, export → import round trip, robustness), **perfusion**
  (ancestor stenosis, graft before or past it, sibling graft, stenosis after graft,
  branch points, dominance), **anatomy** (both trees continuous with the parent at
  `parent_t` within 0.5 mm, radii > 0, no kinks, tangent take-off, ostia in the sinuses,
  vessels outside the myocardium; closed CCW meshes with unit normals; rings, grafts,
  collaterals, capsules), **picking** (ray vs sphere and capsule, nearest pick, drag
  re-projection, screen ↔ ray), **camera** (arcball, pan, zoom at the cursor, the eye
  outside the heart in perspective, the home view inside its fit and refitted, both
  projections), **fonts** (`font_file.jai`: real and corrupt files, line height per em).
- `heartview --selftest` drives the real app through the mouse gesture code and
  exits 0 or 1 (steps in the README). The look is checked on screenshots
  (`--selftest --keep-open`, `--camera`) against §6; `--bench` checks pacing (§1).
