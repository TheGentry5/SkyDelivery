@echo off
setlocal
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0stop.ps1" %*
set "EXITCODE=%ERRORLEVEL%"
echo.
if not "%EXITCODE%"=="0" (
    echo Stop failed, exit code: %EXITCODE%
) else (
    echo Stop finished.
)
pause
exit /b %EXITCODE%
