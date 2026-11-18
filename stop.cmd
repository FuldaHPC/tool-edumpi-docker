@echo off
rem EduMPI-Demo beenden (stop.cmd -Purge entfernt alles).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0stop.ps1" %*
if errorlevel 1 pause
