<#
  inject.ps1 — THE launcher (called by 启动注入.bat).

  One payload, one flow:
      payload\StarCore.dll  ->  StarCoreInject.exe (CWD = payload)  ->  AzurPromilia.exe

  Nothing else is copied or patched.  The game's Mods\ folder belongs to the framework
  and is never touched here.
#>
param(
    [string]$Injector = $env:STARCORE_INJECTOR,   # path to StarCoreInject.exe (not part of this repository)
    [string]$Exe      = "AzurPromilia.exe"
)

$ErrorActionPreference = "Stop"
$payloadDir = Join-Path $PSScriptRoot "payload"
$dll        = Join-Path $payloadDir "StarCore.dll"

# A freshly built payload is parked as StarCore.pending.dll while the game still holds
# the old file.  The game is closed at this point, so promote it before injecting.
$pending = Join-Path $payloadDir "StarCore.pending.dll"
if (Test-Path $pending) {
    try {
        Move-Item $pending $dll -Force
        Add-Content (Join-Path $PSScriptRoot "swaplog.txt") ("[" + (Get-Date -f HH:mm:ss) + "] promoted StarCore.pending.dll -> StarCore.dll (" + (Get-Item $dll).Length + " bytes)")
        Write-Host "[i] promoted pending payload into place"
    } catch {
        Write-Host "[!] could not promote $pending : $_"
    }
}

if (-not (Test-Path $dll))      { throw "payload missing: $dll   (run: src\inject\build.bat)" }
if (-not (Test-Path $Injector)) { throw "injector missing: $Injector" }

if (Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($Exe)) -ErrorAction SilentlyContinue) {
    Write-Host "[!] $Exe is already running."
    Write-Host "    StarCoreInject only injects processes that spawn while it waits,"
    Write-Host "    so close the game first and let this script wait for it."
    Write-Host ""
}

Write-Host "[i] payload : $dll  ($((Get-Item $dll).Length) bytes, $((Get-Item $dll).LastWriteTime.ToString('MM-dd HH:mm')))"
Write-Host "[i] injector: $Injector"
Write-Host "[i] target  : $Exe"
Write-Host "[i] waiting for the game process to spawn ... (press Ctrl+C to abort)"
Write-Host ""

# StarCoreInject resolves "StarCore.dll" relative to its CWD -> run it from payload\
Push-Location $payloadDir
try {
    & $Injector $Exe
} finally {
    Pop-Location
}

Write-Host ""
Write-Host "[i] loader log : <game>\AzurPromilia_Game\Mods\luamod.log"
Write-Host "[i] live script: LuaMod\dev\live.lua  -> runs when the file changes"
