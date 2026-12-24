@echo off
chcp 65001 >nul
title mocha 16GB repartition
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0repartition-16gb.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (
  echo [FAILED] exit code %RC%
  echo See messages above. No further steps were taken.
) else (
  echo [DONE] You can close this window.
)
pause
exit /b %RC%
