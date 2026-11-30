@echo off
rem Remove the deck server from Windows login auto-start
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autostart.ps1" -Disable
pause
