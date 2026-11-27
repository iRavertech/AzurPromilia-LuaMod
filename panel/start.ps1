<#
  start.ps1 -- framework-side start: everything the framework needs around an injection.

    1. deploy   LuaMod\Mods\*  ->  <game>\AzurPromilia_Game\Mods\   (additive copy; runtime
                state under Mods\data is never part of the source tree, so nothing is lost)
    2. panel    start panel.ps1 hidden; the ";" key in game shows / hides it
    3. inject   hand over to LuaMod\inject.ps1 (the loader's own launcher, unchanged)

  The loader's launcher only injects; it does not copy the framework and does not start
  the panel. Use this script (or the .bat next to it) when either is wanted.

  usage:
      start.ps1                 deploy + panel + inject
      start.ps1 -NoInject       deploy + panel only (e.g. the injector is already waiting)
      start.ps1 -NoPanel        deploy (+ inject) without the panel
      start.ps1 -GameRoot <p>   folder that contains AzurPromilia_Game (default: LuaMod\..)
#>
param(
    [string]$GameRoot = "",
    [switch]$NoInject,
    [switch]$NoPanel
)
$ErrorActionPreference = "Stop"
$luamod = Split-Path $PSScriptRoot -Parent
if (-not $GameRoot) { $GameRoot = Split-Path $luamod -Parent }
$gameDir = Join-Path $GameRoot "AzurPromilia_Game"
$modsSrc = Join-Path $luamod "Mods"
$modsDst = Join-Path $gameDir "Mods"

if (-not (Test-Path $gameDir)) { throw "game folder not found: $gameDir" }
if (-not (Test-Path (Join-Path $modsSrc "main.lua"))) { throw "framework not found: $modsSrc" }

# 1. deploy
New-Item -ItemType Directory -Force -Path $modsDst | Out-Null
Copy-Item (Join-Path $modsSrc '*') $modsDst -Recurse -Force
$count = (Get-ChildItem -Recurse -File $modsSrc -Filter *.lua | Measure-Object).Count
Write-Host "[ok] framework deployed: $count lua files -> $modsDst"

# 2. panel
if (-not $NoPanel) {
    $panel = Join-Path $PSScriptRoot "panel.ps1"
    Start-Process powershell -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$panel`"",
        '-StartHidden', '-ModsDir', "`"$modsDst`"")
    Write-Host "[ok] panel started in the background (press ; in game to show / hide it)"
}

# 3. inject
if (-not $NoInject) {
    $inject = Join-Path $luamod "inject.ps1"
    if (Test-Path $inject) {
        Write-Host ""
        & $inject
    } else {
        Write-Host "[!] loader launcher not found: $inject"
        Write-Host "    start the injection the usual way; the framework and the panel are ready."
    }
}
