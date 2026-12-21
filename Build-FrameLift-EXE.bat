@echo off
rem Builds FrameLift.exe (one-button app, asks for admin automatically) from FrameLift.ps1.
rem Needs internet once, to download the free PS2EXE compiler from the PowerShell Gallery.
cd /d "%~dp0"
if not exist "%~dp0FrameLift.ps1" (
  echo FrameLift.ps1 must be in the same folder as this file.
  pause & exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "try { Set-PSRepository PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue; if (-not (Get-Module -ListAvailable ps2exe)) { Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber }; Import-Module ps2exe; Invoke-ps2exe -inputFile '%~dp0FrameLift.ps1' -outputFile '%~dp0FrameLift.exe' -noConsole -requireAdmin -title 'FrameLift' -product 'FrameLift'; Write-Host ''; Write-Host 'Done: FrameLift.exe created next to this file.' -ForegroundColor Green } catch { Write-Host $_.Exception.Message -ForegroundColor Red }"
pause
