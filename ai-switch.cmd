@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ai-switch.ps1" %*
exit /b %errorlevel%
