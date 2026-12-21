@echo off
rem Double-click launcher: bypasses the execution-policy prompt and asks for admin rights.
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0FrameLift.ps1" %*
