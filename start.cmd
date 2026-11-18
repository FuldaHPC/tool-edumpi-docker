@echo off
rem EduMPI-Demo starten (Doppelklick oder: start.cmd -Yes -Nodes 2). Umgeht die PowerShell-ExecutionPolicy nur fuer dieses Skript.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
if errorlevel 1 pause
