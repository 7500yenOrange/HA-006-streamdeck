@echo off
rem Start the deck server automatically (no window) when you sign in to Windows
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autostart.ps1" -Enable
pause
