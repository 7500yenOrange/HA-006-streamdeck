@echo off
rem Save the current state to the change history (Git in WSL Ubuntu)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0git.ps1" -Save
pause
