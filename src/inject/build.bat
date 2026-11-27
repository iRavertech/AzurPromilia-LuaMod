@echo off
REM ============================================================================
REM  LuaMod payload build  �? outputs THE payload, exactly one copy:
REM      E:\BlueStar\AzurPromilia\LuaMod\payload\StarCore.dll
REM  (that file is what 启动注入.bat feeds to StarCoreInject.exe)
REM
REM  usage:  build.bat            build payload only
REM          build.bat tests      also build the offline test tools into src\build-tests\
REM ============================================================================
setlocal
cd /d "%~dp0"

set VCVARS="C:\Program Files (x86)\Microsoft Visual Studio\2019\Community\VC\Auxiliary\Build\vcvars64.bat"
if not exist %VCVARS% set VCVARS="C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"

call %VCVARS% >nul

set OUTDIR=..\..\payload
if not exist "%OUTDIR%" mkdir "%OUTDIR%"

REM --- payload (single deliverable) ---
cl /nologo /O2 /MT /LD /Fe:%OUTDIR%\StarCore.dll ap_luamod.c hook_x64.c ildump_core.c luanative.c /link user32.lib
if errorlevel 1 goto fail
echo [ok] %OUTDIR%\StarCore.dll

REM --- optional offline test tools ---
if /i not "%~1"=="tests" goto done

set TESTDIR=..\build-tests
if not exist "%TESTDIR%" mkdir "%TESTDIR%"
cl /nologo /O2 /MT /Fe:%TESTDIR%\test_hook.exe  test_hook.c hook_x64.c
cl /nologo /O2 /MT /Fe:%TESTDIR%\host_stub.exe  host_stub.c
cl /nologo /O2 /MT /Fe:%TESTDIR%\injector.exe   injector.c
cl /nologo /O2 /MT /Fe:%TESTDIR%\injector2.exe  injector2.c /link advapi32.lib
cl /nologo /O2 /MT /Fe:%TESTDIR%\test_syntax.exe ..\test_syntax.c
if errorlevel 1 goto fail
echo [ok] %TESTDIR%\*.exe

:done
REM keep the tree clean: no .obj in the source folder
del /q *.obj 2>nul
exit /b 0

:fail
echo [x] build failed
exit /b 1
