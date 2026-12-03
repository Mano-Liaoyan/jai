# heartview

A real-time 3D viewer for the heart and its coronary arteries, built like a game in
Jai with Vulkan and Dear ImGui. It shows a procedural heart: a translucent myocardium,
the aorta and pulmonary trunk, and a right-dominant coronary tree labeled with the SCCT
18-segment model. You can add stenoses, plan bypass grafts (LIMA / RIMA / SVG / RADIAL),
see which territory is at risk or reperfused, and exchange the case as an HL7 FHIR R4
JSON Bundle.

> **Research prototype - not for diagnostic use.** heartview is a teaching and
> research toy. It is not a medical device, the anatomy is procedural (not patient
> imaging), and the perfusion view is a simple topological rule, not physiology.
> The banner at the top of the window says this permanently.

The full spec is [docs/design.md](docs/design.md).

## Build, run, test

From the repository root (`C:\dev\jai`), with `jai` = `C:\Jai\jai-beta-2-032\bin\jai.exe`:

```sh
jai projects/heartview/build.jai                # debug build    -> projects/heartview/bin/heartview.exe
jai projects/heartview/build.jai - -release     # optimized build (same exe name)
jai projects/heartview/build.jai - -run         # build, then run
jai projects/heartview/tests/build_tests.jai    # build bin/heartview_tests.exe and run every test area
jai projects/heartview/tests/build_tests.jai - -filter picking   # one area
```

The build metaprogram also compiles `shaders/*.hlsl` to SPIR-V with the bundled
`dxc` and embeds the words in the executable, so there is no separate shader step and
no `.spv` file at runtime. Build warnings count as failures.

In VS Code (profile **Jai**), open `jai.code-workspace` or this folder:
`Ctrl+Shift+B` builds, `F5` builds and debugs, and `Ctrl+F5` builds and runs without
the debugger (the working directory is this folder).

### Command line

```text
heartview.exe [case.json] [--size WxH] [--camera yaw,pitch,distance[,x,y,z]] [--selftest [--keep-open]] [--bench [seconds]]
```

- `case.json`: the FHIR Bundle to open. Default: `samples/patient_3vd.json` (a fake
  patient with three-vessel disease: pLAD 80%, mLCx 75%, mRCA 90%, D1 40%).
- `--size 1920x1080`: initial window size (default 1600x900).
- `--camera 35,25,190`: initial view: yaw and pitch in degrees, distance in mm, and an
  optional target point in model mm. Handy for screenshots.
- `--selftest`: drives the real app end to end and exits with 0 (pass) or 1 (fail).
  It goes through the same gesture code as the mouse, with screen positions computed
  from the live camera: it checks the sample's perfusion, adds a LIMA to the mid LAD by
  clicking, checks that the LAD territory turns REPERFUSED, drags the anastomosis
  handle along the segment, adds an SVG from the aorta (with an Esc cancel first), adds
  a stenosis through the popup and deletes it, selects a stenosis by clicking, orbits and
  frames the camera, saves to `.build/out.json`, reopens it and checks the Case is
  unchanged (grafts included), then measures the steady-state frame time.
  `--keep-open` keeps the window running afterwards, with a synthetic hover on the
  distal LAD, for screenshots.
- `--bench [seconds]`: a scripted mouse session for `seconds` (default 10), then exit
  with 0. It repeats: the cursor sweeps over the heart (hover picking and highlight),
  a left-drag orbit, wheel zoom in and out, a right-drag pan, all through the same code
  as the real mouse. It prints p50 / p95 / p99 / max for every stage of the frame loop
  (events, ImGui, input, hover picking, UI, scene / mesh rebuilds, render with fence wait,
  acquire, recording, submit and present, GPU time from timestamp queries), then per
  phase the present-to-present time and the number of frames over 16.7 ms, and the
  slowest frames with their breakdown. Run it in both builds and on both GPUs.
- `HEARTVIEW_GPU=integrated` (environment) picks the integrated GPU.
- `HEARTVIEW_PRESENT=fifo|mailbox|immediate` (environment) forces a Vulkan present mode
  when the GPU supports it, for comparisons. The default is MAILBOX when available,
  else FIFO (see Performance).

If the renderer cannot start (no Vulkan 1.1 GPU or driver), a message box shows the
error and the program exits with code 1. A bad or malformed case file never crashes the
app: the current case stays as it was and the Import report window lists the errors,
warnings and skipped resources.

## Controls

| Input | Action |
|---|---|
| Left drag | Orbit around the heart |
| Right or middle drag | Pan |
| Wheel | Zoom |
| `F` / Frame button | Frame the heart (anterior view) |
| `1` / `2` / `3` | Tools: Select / Add stenosis / Add graft |
| Graft kind combo | LIMA, RIMA (in situ), SVG, RADIAL (aorto-coronary) |
| `Delete` | Delete the selected stenosis or graft |
| `Esc` | Cancel the pending graft or popup; in Select, clear the selection |
| `Ctrl+O` / `Ctrl+S` | Open / Save the path in the File field |

- **Select**: click a stenosis or a graft's anastomosis handle (the sphere at the end
  of the conduit). Drag a handle to slide the anastomosis along its target segment.
  The left panel edits the selection (severity, length, position).
- **Add stenosis**: click a vessel; the popup asks for severity (0-100%) and length
  (mm). OK adds it.
- **Add graft**: LIMA / RIMA need one click on the target coronary. SVG / RADIAL need a
  click on the ascending aorta first (the proximal anastomosis), then the target.
  After a graft is added, the tool switches to Select so you can drag the handle.
- Hovering a vessel highlights its tube and shows `Seg 7 - Mid LAD`.

Colors: coronaries are red (NORMAL), violet (AT_RISK, downstream of a >= 70% lesion)
or teal (REPERFUSED by a graft past the lesion). Near a stenosis the tube blends toward
its band color: yellow < 50%, orange 50-69%, red 70-99%, white 100%. LIMA / RIMA
conduits are gold, SVG / RADIAL light blue.

## FHIR mapping (summary)

A case is a FHIR R4 JSON `Bundle` (export `type: collection`; import also accepts
transaction, document and searchset): one `Patient`, one `Observation` per stenosis
(SCCT segment in `bodySite`, severity as `valueQuantity` %, length and position as
`component`s) and one `ServiceRequest` (`status: draft`, `intent: plan`) per planned
graft, with the conduit kind in `orderDetail` and the anastomosis position and source
point as extensions. Clinical codes use local `http://heartview.local/fhir/...` code
systems; no SNOMED CT / LOINC codes are claimed. Export then import gives an equal
Case. See [docs/design.md §8](docs/design.md#8-fhir-r4-mapping) for the exact mapping.

## Source layout

```text
build.jai               app build + shader compilation (dxc -> embedded SPIR-V)
src/main.jai            window, frame loop, wiring (Case -> perfusion -> meshes -> render), file open/save
src/selftest.jai        --selftest driver
src/bench.jai           --bench driver and report
src/case.jai, mesh.jai  data contracts
src/anatomy/            procedural heart, coronary centerlines, tubes, grafts, pick capsules
src/analysis/           perfusion rule
src/fhir/               JSON parser/writer, FHIR import/export
src/render/             Vulkan renderer and ImGui backend (the only Vulkan code)
src/interact/           orbit camera, ray picking (headless, tested), tool state machine
src/ui/                 ImGui panels, popups, tooltip
tests/                  headless tests, one file per area
```

## Build times and performance

Measured on Windows 11 with jai beta 2.032 on a laptop (Intel Raptor Lake-S, NVIDIA
RTX A1000), wall clock of the whole `jai ...` command, shader cache warm:

| Build | Wall time | Compiler's own report |
|---|---|---|
| Debug (`jai build.jai`) | 1.9-2.2 s | 1.0-1.5 s (front end ~0.25 s, LLVM ~0.5 s, link ~0.6 s) |
| Debug, shader cache deleted (all 8 dxc runs) | 2.2 s | |
| Release (`- -release`) | 19-25 s | 17.2-18.6 s |
| Tests (`tests/build_tests.jai`, build and run) | 5.0 s | 1.1 s to build |

Startup builds the static meshes once: about 2.0-2.5 s in a debug build and about
0.4 s in a release build. The coronary and graft meshes are rebuilt only when the case
changes.

### Frame pacing

The swapchain uses MAILBOX when the driver offers it (the NVIDIA GPU does; the Intel
iGPU offers only FIFO and IMMEDIATE), and the main loop caps itself at 1.25 x the refresh
rate of the window's monitor (75 fps at 60 Hz) with a high-resolution waitable timer, on
a main thread raised to `THREAD_PRIORITY_HIGHEST` (it sleeps most of each frame). Why:

- With FIFO on the NVIDIA GPU of this hybrid laptop (the monitors hang off the Intel
  GPU, so every frame is copied across), the presentation engine returned swapchain
  images at a few Hz: the frame fence waited 50-550 ms while the GPU work took 0.3 ms.
  MAILBOX never waits for the display.
- At normal priority, timer wake-ups of a windowed process came up to 15 ms late on
  Windows 11, which turned the cap itself into hitches.
- The cap sits above the refresh rate so a CPU spike of a few ms still makes the next
  vblank; MAILBOX simply drops the extra frames.

`--selftest` still prints a mean steady-state frame time, but it is now the cap
(about 13.3 ms at 60 Hz); use `--bench` and its GPU line for the real cost.

### `--bench` results

1600x900, 4x MSAA, 10 s, frames over 16.7 ms counted present to present. "Before" is
the same code with the old behavior restored (FIFO, no cap, normal priority, hover
tube rebuilt on every segment change, no bounding-sphere reject in hover picking).

| Build, GPU | Before: orbit p50 / p99 / max (ms) | >16.7 ms | After: orbit p50 / p99 / max (ms) | >16.7 ms (all phases) |
|---|---|---|---|---|
| Debug, NVIDIA | 33 / 554 / 557 | 75 of 150 | 13.3 / 13.9 / 14.3 | 0 of 959 |
| Debug, Intel | 3.3 / 4.8 / 8.2 (uncapped) | 0 of 1350 | 13.3 / 14.1 / 14.3 | 0 of 959 |
| Release, NVIDIA | 46 / 266 / 295 | 147 of 150 | 13.3 / 14.1 / 14.3 | 0 of 959 |
| Release, Intel | 3.3 / 5.7 / 12.9 (uncapped) | 0 of 1350 | 13.3 / 13.8 / 14.1 | 0 of 959 |

GPU time per frame: about 0.3 ms on the NVIDIA GPU and 5-6 ms (p99 10 ms) on the Intel
iGPU. CPU time per frame without the pacing sleep: about 1 ms in a debug build and
0.6 ms in a release build. The biggest remaining CPU item is the first hover of a
segment after a Case change, which builds that segment's highlight tube: up to 2.4 ms
in a debug build and 0.6 ms in a release build. Hover picking is 0.13 ms (debug) at
p99. The debug build is fast enough for 60 fps, so `Ctrl+F5` needs no special build.
