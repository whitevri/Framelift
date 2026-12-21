# Framelift
A new tool made by Claude Sonnet 5.5, Which is a Windows Debloater tool, designed to speed windows 11 or 10 up
**One-click Windows debloat and FPS tuner.** FrameLift turns off Windows bloat, telemetry and background junk that eats CPU, RAM and disk, and applies safe gaming tweaks. It makes a restore point first, and every setting can be undone.

> Open source and transparent: every tweak is listed in plain language with a risk rating. Nothing is hidden or downloaded.

## Features

- **One button.** Press **OPTIMIZE MY PC** to apply the recommended Gaming preset.
- **Safe by design.**
  - Creates a System Restore point before changing anything.
  - Records the original value of every registry setting, service and scheduled task it touches.
  - **Undo everything** puts them back.
- **Advanced mode.** Tick exactly the tweaks and apps you want, or pick a preset: Safe, Gaming or Max.
- **Command line support** for scripting.
- **Plain text.** A single PowerShell script with no dependencies and no network access.

## What it changes

| Category | Examples |
|---|---|
| Gaming | Game Mode on, Game DVR background recording off, Ultimate Performance power plan, mouse acceleration off, game scheduler priority, lighter visual effects |
| Background load | Store apps no longer run in the background, Edge startup boost off, Widgets / Copilot / Recall off, Start-menu ads off, no peer-to-peer update uploads, OneDrive auto-start off, rarely used services set to Manual |
| Privacy | Minimum telemetry, DiagTrack and telemetry scheduled tasks off, ad ID and activity history off, error reporting off |
| Cleanup | Temp files cleared |
| Optional (medium risk) | GPU scheduling, power throttling off, Fast Startup off, SysMain off, Windows Search indexing off |
| Apps (selectable) | News, Weather, Solitaire, Clipchamp, Cortana, Skype, consumer Teams, Candy Crush, TikTok, Spotify, Netflix and other sponsored apps |

**FrameLift never touches** Windows Defender, Windows Update, the Microsoft Store, or any Xbox / Game Pass component.

## Install

**Option A: build the app**
1. Download `FrameLift.ps1`, `Run-FrameLift.bat` and `Build-FrameLift-EXE.bat` into one folder.
2. Double-click `Build-FrameLift-EXE.bat`. It uses the free [PS2EXE](https://github.com/MScholtes/PS2EXE) compiler to create `FrameLift.exe`. Internet is needed once.
3. Run `FrameLift.exe`. It asks for admin rights automatically.

**Option B: no build**
Double-click `Run-FrameLift.bat`.

## Command line

```powershell
.\FrameLift.ps1 -Preset Gaming -NoGui                 # apply a preset: Safe | Gaming | Max
.\FrameLift.ps1 -Preset Safe -IncludeApps -NoGui      # also remove the default bloatware apps
.\FrameLift.ps1 -Undo -NoGui                          # revert everything FrameLift changed
.\FrameLift.ps1 -Advanced                             # open the full checklist
```

| Preset | Contents |
|---|---|
| Safe | Low-risk privacy and background cleanup |
| Gaming | Safe plus FPS and latency tweaks (recommended) |
| Max | Everything, including optional medium-risk items |

Log: `%ProgramData%\FrameLift\framelift.log`
Undo data: `%ProgramData%\FrameLift\backup.json`

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built in)
- Administrator rights

## Notes and limitations

- **Removed apps are not auto-restored.** Reinstall them from the Microsoft Store.
- Some tweaks need a restart or a sign-out to take effect.
- "Ultimate Performance" and "power throttling off" are meant for desktops and will reduce laptop battery life.
- The compiled `.exe` is unsigned, so Windows SmartScreen or antivirus may warn about it. You can read the full source in `FrameLift.ps1`.
- Gains vary by hardware. Expect lower background CPU/RAM use and a cleaner system more than big FPS jumps.

## Disclaimer

This tool changes Windows settings. It is provided as is, with no warranty. Use it at your own risk, and keep the restore point it creates.

## License

MIT
