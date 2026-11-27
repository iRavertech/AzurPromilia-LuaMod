@echo off
rem Opens the LuaMod control panel. Normally inject\run.ps1 starts it hidden and the ";" key
rem in game shows / hides it; use this only to open it by hand.
start "" powershell -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0panel.ps1" %*
