# Build helper for VS Code when the repo root folder is open (not the workspace).
# Finds the project that contains -Path (the active editor file), then runs that
# project's build.jai, exactly like the per-project tasks do.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File .vscode/jai.ps1 -Mode debug -Path <file>
#
# Modes: debug | release | run | debug-prep
#   debug-prep = debug build, then point .build/vscode-debug at the project and
#                copy bin/<name>.exe to bin/vscode-debug.exe, so the root
#                "Debug (MSVC)" launch config can use one fixed program path.
#
# If -Path is not inside projects/<name>/, the last-built project is used;
# if there is none, you are asked to pick one.
param(
    [ValidateSet('debug', 'release', 'run', 'debug-prep')]
    [string]$Mode = 'debug',
    [string]$Path = ''
)
$ErrorActionPreference = 'Stop'

$root     = Split-Path -Parent $PSScriptRoot
$projects = Join-Path $root 'projects'
$state    = Join-Path $root '.build'
$lastFile = Join-Path $state 'vscode-last-project.txt'
$link     = Join-Path $state 'vscode-debug'
$jai      = 'C:\Jai\jai-beta-2-032\bin\jai.exe'
if (-not (Test-Path -LiteralPath $jai)) { $jai = 'jai' }   # fall back to PATH

function Find-Project([string]$p) {
    if (-not $p) { return $null }
    $dir = [IO.Path]::GetFullPath($p)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { $dir = [IO.Path]::GetDirectoryName($dir) }
    $prefix = $projects.TrimEnd('\') + '\'
    while ($dir -and $dir.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path -LiteralPath (Join-Path $dir 'build.jai')) { return $dir }
        $dir = [IO.Path]::GetDirectoryName($dir)
    }
    return $null
}

$project = Find-Project $Path
if (-not $project -and (Test-Path -LiteralPath $lastFile)) {
    $last = Join-Path $projects ([IO.File]::ReadAllText($lastFile).Trim())
    if (Test-Path -LiteralPath (Join-Path $last 'build.jai')) {
        $project = $last
        Write-Host "Active file is not inside projects/; using last project '$(Split-Path -Leaf $last)'."
    }
}
if (-not $project) {
    $all = @(Get-ChildItem -LiteralPath $projects -Directory |
             Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'build.jai') })
    if ($all.Count -eq 0) { Write-Host "No projects with a build.jai under $projects"; exit 1 }
    if ($all.Count -eq 1) {
        $project = $all[0].FullName
    } else {
        Write-Host 'Active file is not inside projects/. Pick a project:'
        for ($i = 0; $i -lt $all.Count; $i++) { Write-Host "  $($i + 1)) $($all[$i].Name)" }
        $n = 0
        if (-not [int]::TryParse((Read-Host 'Number'), [ref]$n) -or $n -lt 1 -or $n -gt $all.Count) {
            Write-Host 'Cancelled.'; exit 1
        }
        $project = $all[$n - 1].FullName
    }
}

$name = Split-Path -Leaf $project
if (-not (Test-Path -LiteralPath $state)) { [void][IO.Directory]::CreateDirectory($state) }
[IO.File]::WriteAllText($lastFile, $name)

$buildArgs = @('build.jai')
if ($Mode -eq 'release') { $buildArgs += @('-', '-release') }
if ($Mode -eq 'run')     { $buildArgs += @('-', '-run') }

Write-Host "> [$name] jai $($buildArgs -join ' ')"
Set-Location -LiteralPath $project      # same cwd as the per-project tasks
& $jai @buildArgs
$code = $LASTEXITCODE
if ($code -ne 0 -or $Mode -ne 'debug-prep') { exit $code }

# debug-prep: expose this project at a fixed path for launch.json.
$exe = Join-Path $project "bin\$name.exe"
if (-not (Test-Path -LiteralPath $exe)) { Write-Host "Missing $exe"; exit 1 }
if (Test-Path -LiteralPath $link) {
    $item = Get-Item -LiteralPath $link -Force
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Write-Host "$link exists and is not a junction; remove it."; exit 1
    }
    [IO.Directory]::Delete($link)       # removes the junction only, never the target
}
New-Item -ItemType Junction -Path $link -Target $project | Out-Null
Copy-Item -LiteralPath $exe -Destination (Join-Path $project 'bin\vscode-debug.exe') -Force
Write-Host "Debug target: projects/$name/bin/$name.exe"
exit 0
