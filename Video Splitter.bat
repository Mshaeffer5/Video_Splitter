@echo off
rem ===========================================================
rem  Video Splitter - double-click this file.
rem  You can also drag a video straight onto it.
rem ===========================================================
setlocal

set "APP=%~dp0app\VideoSplitter.ps1"

if not exist "%APP%" (
    echo.
    echo   The "app" folder is missing.
    echo.
    echo   Keep "Video Splitter.bat" and the "app" folder together
    echo   in the same place, then try again.
    echo.
    pause
    exit /b 1
)

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell.exe"

rem %~1 strips any quotes Explorer added, then we re-add our own. A bare %1
rem would let an & or ^ in the path be re-parsed as a command separator.
if "%~1"=="" (
    start "" "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%APP%"
) else (
    start "" "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%APP%" "%~1"
)
exit /b 0
