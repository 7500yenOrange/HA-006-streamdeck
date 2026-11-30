@echo off
rem Show the saved change history
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0git.ps1" -Log
pause
