@echo off
rem Build the Android app and install it on the connected device
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1" -Install
pause
