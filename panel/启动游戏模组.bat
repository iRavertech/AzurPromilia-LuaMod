@echo off
rem Framework start: deploy LuaMod\Mods to the game, start the panel (hidden), then run the
rem loader's launcher (LuaMod\inject.ps1). Run as administrator, BEFORE starting the game.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
echo.
pause
