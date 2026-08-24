@echo off
chcp 65001 > nul
rem Wrapper: double-click to run setup-aas-token.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-aas-token.ps1"
echo.
pause
