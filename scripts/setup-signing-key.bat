@echo off
chcp 65001 > nul
rem Wrapper: double-click to run setup-signing-key.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-signing-key.ps1"
echo.
pause
