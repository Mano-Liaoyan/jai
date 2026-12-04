# jai

A collection of independent Jai projects. Each folder under `projects/` is
self-contained: its own build script, sources, local modules, Jails config and
VS Code tasks. Projects share nothing and can be copied out on their own.

Compiler: `C:\Jai\jai-beta-2-032` (beta 2.032).

## Layout

```text
projects/<name>/          one standalone project
  build.jai               build metaprogram  -> bin/<name>.exe
  src/main.jai            entry point
  modules/                local modules (picked up by Jails)
  jails.json              language server config
  .vscode/                build tasks + debugger config
template/                 skeleton copied by new-project.sh
new-project.sh            create a new project
jai.code-workspace        VS Code multi-root workspace with every project
```

## New project

```sh
./new-project.sh mygame        # creates projects/mygame and adds it to the workspace
```

## Build & run

From anywhere (outputs always land inside the project folder):

```sh
jai projects/demo/build.jai               # debug build   -> projects/demo/bin/demo.exe
jai projects/demo/build.jai - -release    # optimized build
jai projects/demo/build.jai - -run        # build, then run
```

Arguments after the lone `-` go to the `build.jai` metaprogram, not the compiler.

## VS Code (profile: **Jai**)

There are two ways to open the repo:

**Workspace:** open `jai.code-workspace` (File > Open Workspace from File).
Each project appears as its own root folder, with its own tasks, debug config
and Jails instance (`projects/<name>/.vscode/`).

- `Ctrl+Shift+B`: pick a project's build task. Errors appear in the Problems panel.
- `F5`: pick a project's "Debug (MSVC)" config. It builds, then debugs with `jai.natvis`.

**Root folder:** open `C:\dev\jai` itself (File > Open Folder). The root
`.vscode/` tasks build **the project that contains the active editor file**
(via `.vscode/jai.ps1`, run under Windows PowerShell whatever your terminal shell is).

- `Ctrl+Shift+B`: debug build of the current project. Release and build & run
  are under Run Task.
- `F5`, "Debug (MSVC)": builds the current project and debugs it. To give
  launch.json a fixed path, the build points the `.build/vscode-debug` junction
  at the project and copies `bin/<name>.exe` to `bin/vscode-debug.exe`.
- If the active file is outside `projects/`, the last built project is used.
  If none has been built yet, you're asked to pick one in the terminal.

You can also open a single project folder directly (e.g. `code projects/demo`).
