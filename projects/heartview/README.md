# heartview

A real-time 3D viewer for the heart and its coronary arteries, built like a game in
Jai with Vulkan and Dear ImGui. It shows a procedural heart drawn as dark schematic line
art: an opaque myocardium with the vessels behind it visible as a faint x-ray, the great
vessels, and a right- or left-dominant coronary tree labeled with the SYNTAX segments.
You can log stenoses and collaterals, plan bypass grafts (LIMA / RIMA / SVG / RADIAL),
see which territory is at risk or reperfused, and exchange the case as an HL7 FHIR R4
JSON Bundle.

> **Research prototype - not for diagnostic use.** heartview is a teaching and
> research toy. It is not a medical device, the anatomy is procedural (not patient
> imaging), and the perfusion view is a simple topological rule, not physiology.
> The footer of the window says this permanently.

The full spec is [docs/design.md](docs/design.md).

## Build, run, test

heartview runs on Windows and Linux (X11, or Wayland through XWayland). From the
repository root, with `jai` on PATH (Windows: `C:\Jai\jai-beta-2-032\bin\jai.exe`):

```sh
jai projects/heartview/build.jai                # debug build    -> projects/heartview/bin/heartview(.exe)
jai projects/heartview/build.jai - -release     # optimized build (same name)
jai projects/heartview/build.jai - -run         # build, then run
jai projects/heartview/tests/build_tests.jai    # build bin/heartview_tests(.exe) and run every test area
jai projects/heartview/tests/build_tests.jai - -filter picking   # one area
```

The build metaprogram also compiles `shaders/*.hlsl` to SPIR-V with dxc and embeds the
words in the executable, so there is no separate shader step and no `.spv` file at
runtime. dxc runs with `-WX`, so a shader warning fails the build. On Windows it uses the
dxc that ships with Jai; on Linux the `dxc` on PATH. `- -out NAME` writes `bin/NAME`
instead, e.g. while `heartview` is running.

Linux needs, besides a Vulkan 1.1 driver:

- **dxc**: Jai ships only the Windows one. Unpack `linux_dxc_*.tar.gz` from the
  [DirectXShaderCompiler releases](https://github.com/microsoft/DirectXShaderCompiler/releases)
  (or install the Vulkan SDK) and put its `bin/dxc` on PATH.
- **kdialog or zenity** for Open… / Export FHIR and error messages (kdialog is preferred
  on KDE). Without either, the dialogs do nothing and errors go to stdout only.
- **fontconfig** (`fc-match`) to find the UI font.
- In Jai beta 0.3.001 the Linux Vulkan bindings (`modules/Vulkan/generated_linux.jai`)
  call `NewArray(..., initialized = false)`; the parameter is `initialize`. Replace it in
  that file (`sed -i 's/initialized = false/initialize = false/g'`) until a beta fixes it.

In VS Code (profile **Jai**), open `jai.code-workspace` or this folder:
`Ctrl+Shift+B` builds, `F5` builds and debugs ("Debug (MSVC)" on Windows, "Debug (gdb)"
on Linux), and `Ctrl+F5` builds and runs without the debugger (the working directory is
this folder).

### Command line

```text
heartview [case.json] [--size WxH] [--camera yaw,pitch,distance[,x,y,z][,ortho|persp]] [--font file.ttf] [--ui-scale S] [--render-scale S] [--selftest [--keep-open]] [--bench [seconds]]
```

- `case.json`: the FHIR Bundle to open. Default: `samples/patient_3vd.json` (a fake
  right-dominant patient with three-vessel disease: LAD prox 80 %, CX dist 75 %, RCA mid
  90 %, D1 40 %, and a retrograde LAD mid → PDA collateral). The arguments are read as
  Unicode (on Windows from `GetCommandLineW`), so a path with any characters works.
- `--size 1920x1080`: open a window of this size in physical pixels (at least 640x480)
  instead of maximized. Restoring a maximized window gives 1600x900.
- `--camera 35,25,190`: initial view: yaw and pitch in degrees, the perspective eye
  distance in mm (it sets the zoom in both projections), an optional pivot point in
  model mm, and an optional `ortho` (default) or `persp`. Handy for screenshots.
- `--font file.ttf`: the UI font instead of the system one (also `HEARTVIEW_FONT`). A
  file that isn't a usable TrueType / OpenType font is reported and the system font is used.
- `--ui-scale 1.5`: the UI scale (0.5 to 4) instead of the monitor's DPI scale, e.g. to
  see the 150 % layout on a 100 % monitor, or 100 % on a high-DPI laptop. The fonts are
  rasterized at the resulting pixel sizes; the 3D line widths keep the monitor's DPI.
  The heart's home view keeps clear of the title and the legend at every scale.
- `--render-scale 1.5`: supersampling of the 3D view, 1 to 2 (also
  `HEARTVIEW_RENDER_SCALE`; the command line wins). Default 1.5 on a discrete GPU, 1 on
  an integrated one. The scene is rendered at this scale with 8x MSAA (discrete GPU,
  when supported) or 4x, outlined analytically, smoothed with SMAA 1x (the reference
  implementation, see Credits and licensing) and box-filtered down to the window.
- `--selftest`: drives the real app end to end and exits with 0 (pass) or 1 (fail).
  It goes through the same gesture code as the mouse, with screen positions computed
  from the live camera: it checks the sample's perfusion, adds a LIMA to the mid LAD by
  clicking, checks that the LAD territory turns REPERFUSED, drags the anastomosis
  handle along the segment, adds an SVG from the aorta (with an Esc cancel first) and a
  free RIMA from the aorta to D1, adds a stenosis through the popup and deletes it,
  selects a stenosis by clicking, orbits and frames the camera, adds a collateral with
  the tool (donor click, Esc, donor and recipient clicks, the flow / grade popup), checks
  that every graft and collateral has a callout and that the boxes don't overlap and stay
  inside the viewport, also for 15 window sizes from 640x480 to 3840x2160 at UI scales
  100-200 % (the fonts rebuilt at each scale), where it also checks that the home view
  (`F`) keeps the heart's projected bounds off the title, the Perfusion switch and the
  legend in both projections (all but 640x480 at 200 %, which leaves no such room),
  turns the perfusion overlay on and off, exports to `.build/out.json`, reopens it and
  checks the Case is unchanged (grafts and collaterals included), round-trips the
  left-dominant sample (dominance and collateral), reopens `.build/out.json`, then
  measures the steady-state frame time.
  `--keep-open` keeps the window running afterwards, with a synthetic hover on the
  distal LAD, for screenshots.
- `--bench [seconds]`: a scripted session of whole cycles until `seconds` (default 10)
  have passed, then exit with 0. A cycle (about 5 s) goes through the same code as the
  real mouse and the Case log: HOVER, the cursor sweeps over the heart (hover picking
  and highlight); ROTATE, a left-drag orbit; ZOOM, the wheel in and out at the cursor;
  PAN, a right-drag pan; EDIT, the first stenosis's severity changes every frame as under
  a slider drag, then the first graft's anastomosis slides along its segment as under a
  handle drag (both restored after). Cycles alternate orthographic and perspective. It
  prints p50 / p95 / p99 / max for every stage of the frame loop (events, ImGui, input,
  hover picking, UI, scene / mesh rebuilds, render with fence wait, acquire, recording,
  submit and present, GPU time from timestamp queries split into scene / x-ray / regions
  / outlines / SMAA edges, weights, blend / final / overlay), then per phase and
  projection the present-to-present time and the number of hitches (frames more than
  1.5 refresh intervals after the previous one), the slowest frames with their breakdown
  and rebuilds, and the totals: hover tube rebuilds, scene syncs with the coronary
  segment meshes and finding meshes they rebuilt, swapchain recreations and the
  temporary storage per frame. Run it in both builds and on both GPUs.
- `HEARTVIEW_GPU=integrated` (environment) picks the integrated GPU.
- `HEARTVIEW_PRESENT=fifo|mailbox|immediate` (environment) forces a Vulkan present mode
  when the GPU supports it, for comparisons. The default is MAILBOX when available,
  else FIFO (see Performance).

If the renderer cannot start (no GPU with Vulkan 1.1, a swapchain, a graphics queue
that presents to the window and the `independentBlend` feature), a message box shows
the error (it is also printed to stdout) and the program exits with code 1. If the GPU
stops later (a failed submit or frame fence wait, e.g. device lost), a message box says
so and the program exits with
code 1. A bad or malformed case file never crashes the
app: the current case stays as it was and the Import report lists the errors,
warnings and skipped resources.

## Screen

![heartview: Case log, procedure summary with graft and collateral callouts](docs/ui_preview.png)

- **Top bar**, which is also the window's title bar: heartview and the view name, the
  patient header (name, ID, date of birth with the age, sex at birth), the **?** popover
  with every control and shortcut, and the window's minimize / maximize / close
  buttons. heartview draws them itself, the same on Windows and Linux, and opens
  maximized.
- **Case log** (left): the coronary dominance (Right / Left), the add-event buttons
  (Stenosis / Graft / Collateral), and one card per finding in the order they were
  logged: band color dot, segment, value, type. Click a card to select it; the selected
  card expands into an editor (severity in whole percent, length 0.5-40 mm and position;
  for a LIMA / RIMA In situ or Free, and the anastomosis position; collateral flow and
  Rentrop grade). The × on a card deletes it. A finding on a segment the current
  dominance lacks keeps its card, marked "not in left dominance" (or right); it is
  hidden in 3D until the dominance is switched back.
- **Viewport**: "Procedure summary" with a one-line case summary, the **Perfusion**
  switch (off by default; on, segments downstream of a significant lesion, >= 70 % or
  >= 50 % in the left main, are violet, and those a graft reaches past it teal), a
  callout box per graft and collateral with a leader line to it (click one to select
  the item, e.g. "Free RIMA (Graft)"), and the stenosis legend at the bottom. The
  heart's home view fits it between the title and the legend, at any window size and
  UI scale; while the camera is still at home, a resize or a new scale refits it.
- **Footer**: the disclaimer, the last file action (with a link to the import report
  when there is one), **Open…** and **Export FHIR**.

Colors: vessels are flat grey line art. A stenosis is a ring on the narrowed tube in its
band color: green 0-39 %, amber 40-69 %, red 70-100 % (an occlusion is a thin red
thread). Grafts and collaterals are cyan; the selection glows cyan, and whatever is under
the cursor gets a cyan outline.

Type: the system UI font, in six styles (sizes in px at 100 %): on Windows Segoe UI
from the Windows fonts folder, on Linux the `sans-serif` font fontconfig picks among
those that have the en dash, ellipsis, arrow, minus and <= >= (`fc-match`, regular and
semibold). The styles are
title 22 semibold, section header 17 semibold, body 16 regular, body strong 16 semibold
(emphasis), secondary 14 regular in muted grey, and numeric 16 semibold for values,
tabular and right-aligned so they line up. `--font file.ttf` or the `HEARTVIEW_FONT`
environment variable overrides the font (one file for all styles). Font files are
checked before they are loaded (`src/ui/font_file.jai`); when no usable one is found,
the ImGui default font is used, which has Latin-1 only, so the UI writes `-`, `...` and
`->` for the en dash, ellipsis and arrow. On Windows heartview is per-monitor DPI aware: sizes follow the DPI of
the monitor the window is on, and when the window moves to a monitor with another
scale it resizes and rebuilds its fonts, so text stays crisp. On Linux the scale is the
desktop's `Xft.dpi` (one scale for the whole X screen), read at startup. The scale is in
`src/ui/style.jai` and [docs/design.md](docs/design.md) §6.

## Controls

| Input | Action |
|---|---|
| Left drag | Rotate the heart about its center (arcball) |
| Right or middle drag | Pan |
| Wheel | Zoom toward the cursor |
| Double-click on empty space | Animate back to the anterior home view |
| `P` | Toggle orthographic (default) / perspective |
| `F` | Frame the heart (anterior home view, clear of the title and the legend) |
| `1` / `2` / `3` / `4` | Tools: Select / Add stenosis / Add graft / Add collateral |
| Click | Select a stenosis, graft, collateral, card or callout; empty space clears |
| Drag a graft handle | Slide the anastomosis along its target segment |
| `Delete` | Delete the selection |
| `Esc` | Cancel the pending click or popup; again, back to Select; in Select, clear the selection |
| `Ctrl+O` / `Ctrl+S` | Open… / Export FHIR (native file dialogs) |
| Drag the top bar | Move the window (snapping and tiling as the system's) |
| Double-click the top bar | Maximize / restore |
| Drag a window edge or corner | Resize (not when maximized) |

- While an add tool is active, a banner in a corner of the viewport that the heart
  doesn't cover says what to click next ("Step 1 of 2"), shows any feedback, and has
  Cancel. After the finding is added,
  the tool goes back to Select with the new finding selected.
- **Add stenosis**: click a vessel; the popup sets severity (0-100 % in whole percent,
  default 70) and length (0.5-40 mm, default 6) and says when the lesion is significant
  (>= 50 % in the left main, >= 70 % elsewhere).
- **Add graft**: choose the conduit in the banner, and for LIMA / RIMA In situ or Free.
  An in situ LIMA / RIMA needs one click on the target coronary. SVG / RADIAL and a
  free LIMA / RIMA need a click on the ascending aorta first (the proximal
  anastomosis), then the target.
- **Add collateral**: click the donor point, then the recipient point; the popup sets
  the flow (antegrade / retrograde) and the Rentrop grade (0-3 or not graded).
- Hovering a vessel outlines it and shows its name, segment code and SYNTAX label.

## FHIR mapping (summary)

A case is a FHIR R4 JSON `Bundle` (export `type: collection`; import also accepts
transaction, document and searchset): one `Patient`, an `Observation` for the coronary
dominance, one `Observation` per stenosis (SYNTAX segment in `bodySite`, severity as
`valueQuantity` %, length and position as `component`s), one `Observation` per
collateral (donor and recipient segments and positions, flow and the optional Rentrop
grade as `component`s) and one `ServiceRequest` (`status: draft`, `intent: plan`) per
planned graft, with the conduit kind and, for LIMA / RIMA, the configuration
(`in-situ` / `free`) in `orderDetail` and the anastomosis position and source point as
extensions. Severity is stored in whole percent; import rounds other values with a
warning and clamps the stenosis length to 0.5-40 mm. A finding on a segment the case's
dominance lacks is kept with a warning ("... not shown in right dominance; kept"): it
is hidden and not pickable in 3D, and exports normally. Clinical codes use local
`http://heartview.local/fhir/...` code systems; no SNOMED CT / LOINC codes are claimed.
Export then import gives an equal Case. See [docs/design.md §8](docs/design.md#8-fhir-r4-mapping) for the exact mapping.

## Source layout

```text
build.jai               app build + shader compilation (dxc -> embedded SPIR-V), SMAA lookup textures
shaders/                HLSL passes (mesh, regions, composite, SMAA edges / weights / blend, final, lines, ImGui)
shaders/smaa/           the reference SMAA, unmodified: SMAA.hlsl, AreaTex.h, SearchTex.h, LICENSE.txt
src/main.jai            window, frame loop, viewport, wiring (Case -> perfusion -> meshes -> render), file open/export
src/window_frame.jai    the self-drawn title bar's behavior: hit test (title bar, caption buttons, resize border),
                        moves and resizes through the window manager
src/platform/           the OS layer, one file per OS (windows.jai, linux.jai): DPI, window frame, frame-cap sleep, refresh
                        rate, command line, environment, message box, system font, file dialogs
src/selftest.jai        --selftest driver
src/bench.jai           --bench driver and report
src/case.jai, mesh.jai  data contracts
src/segments.jai        SYNTAX segment table, topology and dominance
src/anatomy/            procedural heart, great vessels, coronary centerlines, tubes, stenosis rings,
                        grafts, collaterals, pick capsules
src/analysis/           perfusion rule
src/fhir/               JSON parser/writer, FHIR import/export
src/render/             Vulkan renderer and ImGui backend (the only Vulkan code)
src/interact/           arcball camera and ray picking (headless, tested), tool state machine
src/ui/                 style.jai (type scale, spacing), font_file.jai (font file check), theme and fonts, top bar,
                        Case log, footer, viewport overlays (callouts, legend), popups
tests/                  headless tests, one file per area
docs/                   design.md; previews: ui_preview.png (the UI), look_preview.png (line-art look),
                        aa_preview.png (anti-aliasing: without and with SMAA),
                        anatomy_preview.png and anatomy_preview_left_dominant.png (both dominances)
```

## Build times and performance

Measured on Windows 11 with jai beta 2.032 on a laptop (Intel Core i7-13850HX with UHD
Graphics, NVIDIA RTX A1000), wall clock of the whole `jai ...` command from the
repository root, shader cache warm unless noted:

| Build | Wall time | Compiler's own report (`Total time`) |
|---|---|---|
| Debug (`jai projects/heartview/build.jai`) | 1.1-1.2 s | 0.63-0.70 s (front end ~0.14 s, LLVM ~0.28 s, link ~0.22-0.29 s) |
| Debug, shader cache deleted (all 18 dxc runs: 9 shaders, vertex and pixel) | 1.3-1.7 s | 0.64-0.70 s |
| Debug, `.build/smaa` deleted (SMAA lookup textures converted again) | 1.8 s | 0.64-0.70 s |
| Release (`- -release`) | 7.8 s | 7.3 s (LLVM ~7.0 s) |
| Tests (`tests/build_tests.jai`, build and run) | 2.8 s | 0.51 s to build |

Startup builds the static meshes once: about 0.46 s in a debug build and about
0.09 s in a release build. The coronary and graft meshes are rebuilt only when the case
changes.

### Frame pacing

The swapchain uses MAILBOX when the driver offers it (the NVIDIA GPU does; the Intel
iGPU offers only FIFO and IMMEDIATE), and the main loop caps itself at 1.25 x the refresh
rate of the window's monitor (75 fps at 60 Hz). On Windows it sleeps with a
high-resolution waitable timer, on a main thread raised to `THREAD_PRIORITY_HIGHEST` (it
sleeps most of each frame); on Linux with `clock_nanosleep`, at normal priority, and the
refresh rate is the X screen's (XRandR). Why:

- With FIFO on the NVIDIA GPU of this hybrid laptop (the monitors hang off the Intel
  GPU, so every frame is copied across), the presentation engine returned swapchain
  images at a few Hz: the frame fence waited 50-550 ms while the GPU work took 0.3 ms.
  MAILBOX never waits for the display.
- At normal priority, timer wake-ups of a windowed process came up to 15 ms late on
  Windows 11, which turned the cap itself into hitches.
- The cap sits above the refresh rate so a CPU spike of a few ms still makes the next
  vblank; MAILBOX simply drops the extra frames.

`--selftest` prints a mean steady-state frame time, which is the cap (about 13.3 ms at
60 Hz); use `--bench` and its GPU line for the real cost.

### `--bench` results

1600x900, default anti-aliasing (NVIDIA: 8x MSAA, render scale 1.5; Intel: 4x MSAA,
render scale 1), 10 s, frame times counted present to present (the Intel iGPU presents
with FIFO, hence 16.7 ms):

| Build, GPU | Orbit p50 / p99 / max (ms) | Hitches (> 1.5 x refresh, all phases) |
|---|---|---|
| Debug, NVIDIA | 13.3 / 14.3 / 15.7 | 0 of 759 |
| Debug, Intel | 16.7 / 17.8 / 17.9 | 0 of 759 |
| Release, NVIDIA | 13.3 / 14.0 / 14.4 | 0 of 759 |
| Release, Intel | 16.7 / 17.9 / 18.0 | 0 of 759 |

GPU time per frame (p50 / p99): 0.7 / 1.2 ms on the NVIDIA GPU and 4.4 / 6.7 ms on the
Intel iGPU; at 1920x1080 (p50), 1.1 and 7.0 ms (per pass: docs/design.md §9). CPU time per frame without the pacing sleep: about 1 ms in a debug build and
0.6 ms in a release build. The biggest CPU item is the first hover of a
segment after a Case change, which builds that segment's highlight tube: up to 2.4 ms
in a debug build and 0.6 ms in a release build. Hover picking is 0.13 ms (debug) at
p99. The debug build is fast enough for 60 fps, so `Ctrl+F5` needs no special build.

## Credits and licensing

SMAA 1x is the reference implementation of SMAA (Enhanced Subpixel Morphological
Antialiasing) by Jorge Jimenez, Jose I. Echevarria, Belen Masia, Fernando Navarro and
Diego Gutierrez, from [github.com/iryoku/smaa](https://github.com/iryoku/smaa):
`SMAA.hlsl` and the precomputed lookup textures `Textures/AreaTex.h` and
`Textures/SearchTex.h`, kept unmodified in `shaders/smaa/` and configured by
`shaders/smaa.hlsli`. It is under the MIT license; the notice is in
[shaders/smaa/LICENSE.txt](shaders/smaa/LICENSE.txt) and at the top of each of those
files.
