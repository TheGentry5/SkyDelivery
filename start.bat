@echo off
setlocal
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
set "EXITCODE=%ERRORLEVEL%"
echo.
if not "%EXITCODE%"=="0" (
    echo Startup failed, exit code: %EXITCODE%
) else (
    echo Startup finished.
)
pause
exit /b %EXITCODE%
