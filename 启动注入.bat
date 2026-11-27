@echo off
echo ============================================
echo  AzurPromilia LuaMod  注入启动
echo   payload : LuaMod\payload\StarCore.dll
echo   流程    : 本窗口等待 AzurPromilia.exe 出现
echo             -^> 然后去启动游戏
echo ============================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0inject.ps1" %*
echo.
pause