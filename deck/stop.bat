@echo off
rem Stop the deck server (also the hidden one started at login)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autostart.ps1" -Stop
pause
