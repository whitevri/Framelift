<#
.SYNOPSIS
  FrameLift - Windows debloat and FPS tuning tool (open, transparent alternative to "FPS Center"-style optimizers).

.DESCRIPTION
  * Every tweak is listed in plain language with a risk rating - nothing hidden.
  * Creates a System Restore point before changing anything.
  * Records the ORIGINAL value of every registry setting / service / scheduled task it touches,
    so "Undo all tweaks" puts them back exactly as they were.
  * Does NOT disable Windows Defender, Windows Update, the Microsoft Store or any Xbox / Game Pass component.
  * App removal is the only part that is not auto-undoable (reinstall from the Microsoft Store).

.EXAMPLE
  .\FrameLift.ps1                              # GUI
  .\FrameLift.ps1 -Preset Gaming -NoGui        # apply the Gaming preset from the command line
  .\FrameLift.ps1 -Preset Safe -IncludeApps -NoGui
  .\FrameLift.ps1 -Undo -NoGui                 # revert all recorded tweaks

  Presets:  Safe   = low-risk privacy / background cleanup
            Gaming = Safe + FPS and latency tweaks (recommended)
            Max    = everything, including optional/medium-risk items

  Log:     %ProgramData%\FrameLift\framelift.log
  Backup:  %ProgramData%\FrameLift\backup.json
#>
[CmdletBinding()]
param(
    [ValidateSet('Safe', 'Gaming', 'Max')][string]$Preset,
    [switch]$IncludeApps,
    [switch]$Undo,
    [switch]$NoGui,
    [switch]$Advanced
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- elevation
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and $PSCommandPath) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Preset)      { $argList += @('-Preset', $Preset) }
    if ($IncludeApps) { $argList += '-IncludeApps' }
    if ($Undo)        { $argList += '-Undo' }
    if ($NoGui)       { $argList += '-NoGui' }
    if ($Advanced)    { $argList += '-Advanced' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit
}

# ---------------------------------------------------------------- paths / logging
$script:DataDir    = Join-Path $env:ProgramData 'FrameLift'
$script:BackupFile = Join-Path $script:DataDir 'backup.json'
$script:LogFile    = Join-Path $script:DataDir 'framelift.log'
$script:LogBox     = $null
if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

function Write-Log {
    param([string]$Msg, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Msg
    Add-Content -Path $script:LogFile -Value $line
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + "`r`n")
        $script:LogBox.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    } else {
        Write-Host $line
    }
}

# ---------------------------------------------------------------- backup store (original values, for undo)
$script:Backup = New-Object System.Collections.ArrayList

function Load-Backup {
    $script:Backup.Clear()
    if (Test-Path $script:BackupFile) {
        $raw = Get-Content $script:BackupFile -Raw
        if ($raw -and $raw.Trim().Length -gt 2) {
            foreach ($e in @($raw | ConvertFrom-Json)) { if ($e) { [void]$script:Backup.Add($e) } }
        }
    }
}

function Save-Backup {
    ConvertTo-Json -InputObject @($script:Backup) -Depth 5 | Set-Content -Path $script:BackupFile -Encoding UTF8
}

function Backup-Reg {
    param([string]$Path, [string]$Name)
    # first write wins: we only ever keep the ORIGINAL value
    foreach ($b in $script:Backup) {
        if ($b.kind -eq 'reg' -and $b.path -eq $Path -and $b.name -eq $Name) { return }
    }
    $existed = $false; $val = $null; $type = $null
    if (Test-Path -LiteralPath $Path) {
        $k = Get-Item -LiteralPath $Path
        if ($k.GetValueNames() -contains $Name) {
            $existed = $true
            $val  = $k.GetValue($Name)
            $type = $k.GetValueKind($Name).ToString()
        }
    }
    [void]$script:Backup.Add([pscustomobject]@{ kind = 'reg'; path = $Path; name = $Name; existed = $existed; value = $val; type = $type })
}

function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    Backup-Reg $Path $Name
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Remove-Reg {
    param([string]$Path, [string]$Name)
    Backup-Reg $Path $Name
    Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
}

function Set-SvcStart {
    param([string]$Name, [ValidateSet('Disabled', 'Manual')][string]$Mode)
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path -LiteralPath $key)) { return }
    Backup-Reg $key 'Start'
    Backup-Reg $key 'DelayedAutostart'
    Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    Set-Service -Name $Name -StartupType $Mode
}

function Disable-Task {
    param([string]$FullPath)
    $name = Split-Path $FullPath -Leaf
    $tp   = (Split-Path $FullPath -Parent) + '\'
    $t = Get-ScheduledTask -TaskPath $tp -TaskName $name -ErrorAction SilentlyContinue
    if (-not $t) { return }
    [void]$script:Backup.Add([pscustomobject]@{ kind = 'task'; taskPath = $tp; name = $name; wasEnabled = ($t.State -ne 'Disabled') })
    Disable-ScheduledTask -TaskPath $tp -TaskName $name | Out-Null
}

function Set-UltimatePlan {
    $cur = (powercfg /getactivescheme) -join ' '
    if ($cur -match '([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})') {
        $already = $false
        foreach ($b in $script:Backup) { if ($b.kind -eq 'power') { $already = $true } }
        if (-not $already) { [void]$script:Backup.Add([pscustomobject]@{ kind = 'power'; guid = $Matches[1] }) }
    }
    $ult = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $list = (powercfg /list) -join "`n"
    $target = $null
    if ($list -match '([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})\s+\(Ultimate Performance\)') { $target = $Matches[1] }
    if (-not $target) {
        $out = (powercfg -duplicatescheme $ult 2>&1) -join ' '
        if ($LASTEXITCODE -eq 0 -and $out -match '([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})') { $target = $Matches[1] }
    }
    if (-not $target) {
        $target = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'   # High performance
        Write-Log 'Ultimate Performance not available on this PC - using High performance instead.' 'WARN'
    }
    powercfg /setactive $target | Out-Null
}

function New-RestorePoint {
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        # Windows normally allows one restore point per 24h; lift that for this run
        Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'SystemRestorePointCreationFrequency' -Value 0 -Type DWord -Force
        Checkpoint-Computer -Description 'FrameLift - before changes' -RestorePointType MODIFY_SETTINGS
        Write-Log 'System Restore point created.'
    } catch {
        Write-Log "Could not create a restore point (continuing): $($_.Exception.Message)" 'WARN'
    }
}

function Restore-All {
    Load-Backup
    if ($script:Backup.Count -eq 0) { Write-Log 'Nothing to undo - no backup found.'; return }
    Write-Log "=== Undo started ($($script:Backup.Count) recorded settings) ==="
    for ($i = $script:Backup.Count - 1; $i -ge 0; $i--) {
        $e = $script:Backup[$i]
        try {
            switch ($e.kind) {
                'reg' {
                    if ($e.existed) {
                        if (-not (Test-Path -LiteralPath $e.path)) { New-Item -Path $e.path -Force | Out-Null }
                        $v = $e.value
                        if ($e.type -eq 'DWord') { $v = [int]$v }
                        New-ItemProperty -LiteralPath $e.path -Name $e.name -Value $v -PropertyType $e.type -Force | Out-Null
                    } else {
                        Remove-ItemProperty -LiteralPath $e.path -Name $e.name -ErrorAction SilentlyContinue
                    }
                }
                'task'  { if ($e.wasEnabled) { Enable-ScheduledTask -TaskPath $e.taskPath -TaskName $e.name | Out-Null } }
                'power' { powercfg /setactive $e.guid | Out-Null }
            }
        } catch {
            Write-Log "Undo step failed ($($e.kind) $($e.name)): $($_.Exception.Message)" 'WARN'
        }
    }
    Remove-Item $script:BackupFile -Force -ErrorAction SilentlyContinue
    $script:Backup.Clear()
    Write-Log 'Undo finished. Restart your PC so services and shell settings reload. (Removed apps can be reinstalled from the Microsoft Store.)'
}

# ---------------------------------------------------------------- app removal
function Remove-App {
    param([string]$Pattern)
    $pk = Get-AppxPackage -AllUsers -Name $Pattern -ErrorAction SilentlyContinue
    foreach ($p in $pk) {
        try { Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop }
        catch {
            try { Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop }
            catch { Write-Log "Could not remove $($p.Name): $($_.Exception.Message)" 'WARN' }
        }
    }
    # stop it coming back for new user accounts
    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like $Pattern } |
        ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null }
}

# Never in this list on purpose: Microsoft Store, Xbox / Gaming Services, Calculator, Photos, Terminal, Notepad, App Installer, Edge, Security.
$script:Apps = @(
    @{ P = 'Microsoft.BingNews';                  L = 'News';                           D = $true  },
    @{ P = 'Microsoft.BingWeather';               L = 'Weather';                        D = $true  },
    @{ P = 'Microsoft.BingFinance';               L = 'Money';                          D = $true  },
    @{ P = 'Microsoft.BingSports';                L = 'Sports';                         D = $true  },
    @{ P = 'Microsoft.BingSearch';                L = 'Bing Search (Start menu)';       D = $true  },
    @{ P = 'Microsoft.GetHelp';                   L = 'Get Help';                       D = $true  },
    @{ P = 'Microsoft.Getstarted';                L = 'Tips';                           D = $true  },
    @{ P = 'Microsoft.MicrosoftOfficeHub';        L = 'Microsoft 365 (Office) hub';     D = $true  },
    @{ P = 'Microsoft.MicrosoftSolitaireCollection'; L = 'Solitaire Collection';        D = $true  },
    @{ P = 'Microsoft.People';                    L = 'People';                         D = $true  },
    @{ P = 'Microsoft.WindowsFeedbackHub';        L = 'Feedback Hub';                   D = $true  },
    @{ P = 'Microsoft.549981C3F5F10';             L = 'Cortana';                        D = $true  },
    @{ P = 'Clipchamp.Clipchamp';                 L = 'Clipchamp video editor';         D = $true  },
    @{ P = 'Microsoft.PowerAutomateDesktop';      L = 'Power Automate';                 D = $true  },
    @{ P = 'Microsoft.MixedReality.Portal';       L = 'Mixed Reality Portal';           D = $true  },
    @{ P = 'Microsoft.Microsoft3DViewer';         L = '3D Viewer';                      D = $true  },
    @{ P = 'Microsoft.MSPaint';                   L = 'Paint 3D';                       D = $true  },
    @{ P = 'Microsoft.SkypeApp';                  L = 'Skype';                          D = $true  },
    @{ P = 'MicrosoftTeams';                      L = 'Teams (consumer, old)';          D = $true  },
    @{ P = 'MSTeams';                             L = 'Teams (consumer, new)';          D = $true  },
    @{ P = '*CandyCrush*';                        L = 'Candy Crush (sponsored)';        D = $true  },
    @{ P = '*Disney*';                            L = 'Disney+ (sponsored)';            D = $true  },
    @{ P = '*Spotify*';                           L = 'Spotify (sponsored)';            D = $true  },
    @{ P = '*TikTok*';                            L = 'TikTok (sponsored)';             D = $true  },
    @{ P = '*Instagram*';                         L = 'Instagram (sponsored)';          D = $true  },
    @{ P = '*Facebook*';                          L = 'Facebook (sponsored)';           D = $true  },
    @{ P = '*Twitter*';                           L = 'Twitter/X (sponsored)';          D = $true  },
    @{ P = '*Netflix*';                           L = 'Netflix (sponsored)';            D = $true  },
    @{ P = '*PrimeVideo*';                        L = 'Prime Video (sponsored)';        D = $true  },
    @{ P = 'Microsoft.YourPhone';                 L = 'Phone Link';                     D = $false },
    @{ P = 'Microsoft.ZuneMusic';                 L = 'Media Player';                   D = $false },
    @{ P = 'Microsoft.ZuneVideo';                 L = 'Movies & TV';                    D = $false },
    @{ P = 'Microsoft.Todos';                     L = 'Microsoft To Do';                D = $false },
    @{ P = 'Microsoft.WindowsMaps';               L = 'Maps';                           D = $false },
    @{ P = 'Microsoft.OutlookForWindows';         L = 'Outlook (new)';                  D = $false }
)

# ---------------------------------------------------------------- tweaks
# Level: 1 = in Safe preset, 2 = in Gaming preset, 3 = Max only.  Risk is shown in the UI.
$script:Tweaks = @(
    # ---- Gaming / latency
    @{ Id = 'gamemode'; Cat = 'Gaming'; Level = 1; Risk = 'Low'; Name = 'Game Mode on'
       Desc = 'Tells Windows to prioritise the running game and avoid background updates during play.'
       Action = { Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1; Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1 } },
    @{ Id = 'gamedvr'; Cat = 'Gaming'; Level = 1; Risk = 'Low'; Name = 'Disable Game DVR background recording'
       Desc = 'Stops Xbox Game Bar from recording clips in the background (costs FPS). Xbox app / Game Pass keep working.'
       Action = {
           Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
           Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 0
       } },
    @{ Id = 'power'; Cat = 'Gaming'; Level = 2; Risk = 'Low'; Name = 'Ultimate Performance power plan'
       Desc = 'No CPU parking / aggressive downclocking. Best on desktops - laptops will use more battery and run warmer.'
       Action = { Set-UltimatePlan } },
    @{ Id = 'mouse'; Cat = 'Gaming'; Level = 2; Risk = 'Low'; Name = 'Disable mouse acceleration'
       Desc = 'Turns off "Enhance pointer precision" for 1:1 aim. Applies after you sign out and back in.'
       Action = {
           Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String'
           Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String'
           Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String'
       } },
    @{ Id = 'mmcss'; Cat = 'Gaming'; Level = 2; Risk = 'Low'; Name = 'Prioritise games in the scheduler'
       Desc = 'Gives the Games multimedia task high CPU/GPU priority and lowers background reservation. Small but free gain.'
       Action = {
           $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
           Set-Reg $mm 'SystemResponsiveness' 10
           Set-Reg "$mm\Tasks\Games" 'GPU Priority' 8
           Set-Reg "$mm\Tasks\Games" 'Priority' 6
           Set-Reg "$mm\Tasks\Games" 'Scheduling Category' 'High' 'String'
           Set-Reg "$mm\Tasks\Games" 'SFIO Priority' 'High' 'String'
       } },
    @{ Id = 'visualfx'; Cat = 'Gaming'; Level = 2; Risk = 'Low'; Name = 'Lighter visual effects'
       Desc = 'Turns off window animations, taskbar animations, transparency and menu delay. Frees a bit of GPU/CPU.'
       Action = {
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 2
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
           Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
           Set-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '0' 'String'
       } },
    @{ Id = 'hags'; Cat = 'Gaming'; Level = 3; Risk = 'Medium'; Name = 'Hardware-accelerated GPU scheduling'
       Desc = 'Can lower latency on newer GPUs, but a few games/drivers stutter with it. Needs a restart. Test before keeping.'
       Action = { Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2 } },
    @{ Id = 'powerthrottle'; Cat = 'Gaming'; Level = 3; Risk = 'Medium'; Name = 'Disable power throttling'
       Desc = 'Stops Windows throttling background processes to save power. Desktops only - hurts laptop battery life.'
       Action = { Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff' 1 } },
    @{ Id = 'fastboot'; Cat = 'Gaming'; Level = 3; Risk = 'Low'; Name = 'Disable Fast Startup'
       Desc = 'Makes Shut down a true full shutdown (fixes odd driver/uptime issues). Boot may be a few seconds slower on HDDs.'
       Action = { Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0 } },

    # ---- Background load
    @{ Id = 'bgapps'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Stop Store apps running in the background'
       Desc = 'Apps only run while open. Mail/Calendar-style live notifications from Store apps will stop.'
       Action = {
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0
       } },
    @{ Id = 'edge'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Edge: no startup boost / background mode'
       Desc = 'Edge stops pre-loading at login and stays closed when you close its window.'
       Action = { Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0; Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0 } },
    @{ Id = 'widgets'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Turn off Widgets / News feed'
       Desc = 'Removes the Widgets board and its background web processes.'
       Action = {
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
           try { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 0 } catch { Write-Log 'Taskbar widgets button is protected on this build - policy applied instead.' 'WARN' }
       } },
    @{ Id = 'copilot'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Turn off Copilot and Recall'
       Desc = 'Disables the Copilot sidebar and Recall screen-snapshot analysis (where present).'
       Action = {
           Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
       } },
    @{ Id = 'suggestions'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Stop Start-menu ads and silent app installs'
       Desc = 'Disables suggested apps, tips, lock-screen promos and Windows silently installing sponsored apps.'
       Action = {
           $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
           foreach ($n in 'ContentDeliveryAllowed', 'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled', 'PreInstalledAppsEverEnabled',
                          'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'RotatingLockScreenOverlayEnabled', 'SystemPaneSuggestionsEnabled',
                          'SubscribedContent-310093Enabled', 'SubscribedContent-338387Enabled', 'SubscribedContent-338388Enabled',
                          'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled') {
               Set-Reg $cdm $n 0
           }
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 0
       } },
    @{ Id = 'startupdelay'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Remove startup-app delay'
       Desc = 'Startup apps launch right away instead of waiting ~10 seconds after login.'
       Action = { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize' 'StartupDelayInMSec' 0 } },
    @{ Id = 'deliveryopt'; Cat = 'Background load'; Level = 1; Risk = 'Low'; Name = 'Delivery Optimization: no peer-to-peer uploads'
       Desc = 'Windows Update stops using your upload bandwidth to seed updates to other PCs (helps ping).'
       Action = { Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0 } },
    @{ Id = 'onedrive'; Cat = 'Background load'; Level = 2; Risk = 'Low'; Name = 'Do not auto-start OneDrive'
       Desc = 'OneDrive stays installed but no longer launches at login. Start it manually if you rely on sync.'
       Action = { Remove-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' 'OneDrive' } },
    @{ Id = 'svc_misc'; Cat = 'Background load'; Level = 2; Risk = 'Low'; Name = 'Set rarely-used services to Manual'
       Desc = 'Maps downloader, Retail Demo, Fax, Media Sharing, Geolocation. They only start if something asks for them.'
       Action = { foreach ($s in 'MapsBroker', 'RetailDemo', 'Fax', 'WMPNetworkSvc', 'lfsvc') { Set-SvcStart $s 'Manual' } } },
    @{ Id = 'sysmain'; Cat = 'Background load'; Level = 3; Risk = 'Medium'; Name = 'Disable SysMain (Superfetch)'
       Desc = 'Only worth it on SSDs. Can reduce random disk/CPU spikes; on a hard drive it can make app launches slower.'
       Action = { Set-SvcStart 'SysMain' 'Disabled' } },
    @{ Id = 'wsearch'; Cat = 'Background load'; Level = 3; Risk = 'Medium'; Name = 'Disable Windows Search indexing'
       Desc = 'Stops the indexer. File/Start-menu search becomes slower and may miss file contents. Use Everything/other search instead.'
       Action = { Set-SvcStart 'WSearch' 'Disabled' } },

    # ---- Privacy / telemetry
    @{ Id = 'telemetry'; Cat = 'Privacy / telemetry'; Level = 1; Risk = 'Low'; Name = 'Reduce telemetry'
       Desc = 'Sets telemetry to minimum, disables the DiagTrack service and the compatibility/CEIP scheduled tasks.'
       Action = {
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1
           Set-SvcStart 'DiagTrack' 'Disabled'
           Set-SvcStart 'dmwappushservice' 'Manual'
           foreach ($t in '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
                          '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
                          '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
                          '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
                          '\Microsoft\Windows\Feedback\Siuf\DmClient') { Disable-Task $t }
       } },
    @{ Id = 'adid'; Cat = 'Privacy / telemetry'; Level = 1; Risk = 'Low'; Name = 'Turn off ad ID and activity history'
       Desc = 'Disables the advertising ID, tailored experiences and Timeline/activity-feed uploads.'
       Action = {
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableActivityFeed' 0
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities' 0
           Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'UploadUserActivities' 0
       } },
    @{ Id = 'wer'; Cat = 'Privacy / telemetry'; Level = 2; Risk = 'Low'; Name = 'Disable Windows Error Reporting'
       Desc = 'Crashes are no longer packaged and sent to Microsoft (also avoids a pause after a game crash).'
       Action = { Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' 'Disabled' 1 } },

    # ---- Cleanup
    @{ Id = 'cleantemp'; Cat = 'Cleanup'; Level = 1; Risk = 'Low'; Name = 'Delete temp files'
       Desc = 'Clears your Temp folder and C:\Windows\Temp (files in use are skipped). Not undoable, but temp files are disposable.'
       Action = {
           foreach ($p in @($env:TEMP, (Join-Path $env:windir 'Temp'))) {
               Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
           }
       } }
)

$script:TweakIndex = @{}
foreach ($t in $script:Tweaks) { $script:TweakIndex[$t.Id] = $t }

function Get-PresetTweakIds([string]$Name) {
    $lvl = @{ Safe = 1; Gaming = 2; Max = 3 }[$Name]
    return @($script:Tweaks | Where-Object { $_.Level -le $lvl } | ForEach-Object { $_.Id })
}
function Get-PresetApps([string]$Name) {
    if ($Name -eq 'Max')    { return @($script:Apps | ForEach-Object { $_.P }) }
    if ($Name -eq 'Safe')   { return @() }
    return @($script:Apps | Where-Object { $_.D } | ForEach-Object { $_.P })
}

# ---------------------------------------------------------------- run a plan
function Invoke-Plan {
    param([string[]]$TweakIds, [string[]]$AppPatterns)
    Write-Log '=== Run started ==='
    New-RestorePoint
    Load-Backup
    try {
        foreach ($id in $TweakIds) {
            $t = $script:TweakIndex[$id]
            if (-not $t) { continue }
            try { & $t.Action; Write-Log "OK    $($t.Name)" }
            catch { Write-Log "FAIL  $($t.Name): $($_.Exception.Message)" 'ERROR' }
        }
        foreach ($p in $AppPatterns) {
            Write-Log "Removing app: $p"
            try { Remove-App $p } catch { Write-Log "FAIL  app $p : $($_.Exception.Message)" 'ERROR' }
        }
    } finally {
        Save-Backup
    }
    Write-Log '=== Done. Restart your PC to finish applying everything. ==='
}

# ---------------------------------------------------------------- GUI
function Show-Gui {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $script:Form = New-Object System.Windows.Forms.Form
    $script:Form.Text = 'FrameLift - Windows debloat & FPS tuner'
    $script:Form.Size = New-Object System.Drawing.Size(1020, 760)
    $script:Form.StartPosition = 'CenterScreen'
    $script:Form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Tick what you want, press Apply. A restore point is created first and every setting can be undone (except removed apps).'
    $hdr.Location = New-Object System.Drawing.Point(12, 10)
    $hdr.Size = New-Object System.Drawing.Size(980, 20)
    $script:Form.Controls.Add($hdr)

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Location = New-Object System.Drawing.Point(12, 38)
    $tabs.Size = New-Object System.Drawing.Size(980, 430)
    $tabs.Anchor = 'Top,Left,Right'
    $script:Form.Controls.Add($tabs)

    # --- tweaks tab
    $tabT = New-Object System.Windows.Forms.TabPage; $tabT.Text = 'Tweaks'
    $script:LvTweaks = New-Object System.Windows.Forms.ListView
    $script:LvTweaks.Dock = 'Fill'; $script:LvTweaks.View = 'Details'; $script:LvTweaks.CheckBoxes = $true
    $script:LvTweaks.FullRowSelect = $true; $script:LvTweaks.ShowGroups = $true
    [void]$script:LvTweaks.Columns.Add('Tweak', 290)
    [void]$script:LvTweaks.Columns.Add('Risk', 65)
    [void]$script:LvTweaks.Columns.Add('What it does', 580)
    $groups = @{}
    foreach ($t in $script:Tweaks) {
        if (-not $groups.ContainsKey($t.Cat)) {
            $g = New-Object System.Windows.Forms.ListViewGroup($t.Cat, $t.Cat)
            [void]$script:LvTweaks.Groups.Add($g); $groups[$t.Cat] = $g
        }
        $it = New-Object System.Windows.Forms.ListViewItem($t.Name)
        [void]$it.SubItems.Add($t.Risk); [void]$it.SubItems.Add($t.Desc)
        $it.Tag = $t.Id; $it.Group = $groups[$t.Cat]
        [void]$script:LvTweaks.Items.Add($it)
    }
    $tabT.Controls.Add($script:LvTweaks)
    $tabs.TabPages.Add($tabT)

    # --- apps tab
    $tabA = New-Object System.Windows.Forms.TabPage; $tabA.Text = 'Remove apps'
    $script:LvApps = New-Object System.Windows.Forms.ListView
    $script:LvApps.Dock = 'Fill'; $script:LvApps.View = 'Details'; $script:LvApps.CheckBoxes = $true; $script:LvApps.FullRowSelect = $true
    [void]$script:LvApps.Columns.Add('App', 330)
    [void]$script:LvApps.Columns.Add('Package', 400)
    foreach ($a in $script:Apps) {
        $it = New-Object System.Windows.Forms.ListViewItem($a.L)
        [void]$it.SubItems.Add($a.P)
        $it.Tag = $a.P; $it.Checked = $a.D
        [void]$script:LvApps.Items.Add($it)
    }
    $tabA.Controls.Add($script:LvApps)
    $tabs.TabPages.Add($tabA)

    # --- buttons
    function New-Btn($text, $x, $w) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $text; $b.Location = New-Object System.Drawing.Point($x, 476); $b.Size = New-Object System.Drawing.Size($w, 30)
        $script:Form.Controls.Add($b); return $b
    }
    $bSafe   = New-Btn 'Preset: Safe'   12  100
    $bGaming = New-Btn 'Preset: Gaming' 118 110
    $bMax    = New-Btn 'Preset: Max'    216 100
    $bNone   = New-Btn 'Clear all'      322 80
    $script:BtnApply = New-Btn 'Apply selected' 590 130
    $script:BtnUndo  = New-Btn 'Undo all tweaks' 726 120
    $bStartup = New-Btn 'Startup apps...' 852 140

    $script:LogBox = New-Object System.Windows.Forms.TextBox
    $script:LogBox.Multiline = $true; $script:LogBox.ReadOnly = $true; $script:LogBox.ScrollBars = 'Vertical'
    $script:LogBox.Font = New-Object System.Drawing.Font('Consolas', 9)
    $script:LogBox.Location = New-Object System.Drawing.Point(12, 514)
    $script:LogBox.Size = New-Object System.Drawing.Size(980, 195)
    $script:LogBox.Anchor = 'Top,Bottom,Left,Right'
    $script:Form.Controls.Add($script:LogBox)

    function Set-Preset([string]$Name) {
        $ids = Get-PresetTweakIds $Name
        foreach ($it in $script:LvTweaks.Items) { $it.Checked = ($ids -contains $it.Tag) }
        $apps = Get-PresetApps $Name
        foreach ($it in $script:LvApps.Items) { $it.Checked = ($apps -contains $it.Tag) }
    }
    function Set-Busy([bool]$Busy) {
        $script:BtnApply.Enabled = -not $Busy; $script:BtnUndo.Enabled = -not $Busy
        $script:Form.UseWaitCursor = $Busy
    }

    $bSafe.Add_Click({ Set-Preset 'Safe' })
    $bGaming.Add_Click({ Set-Preset 'Gaming' })
    $bMax.Add_Click({ Set-Preset 'Max' })
    $bNone.Add_Click({
        foreach ($it in $script:LvTweaks.Items) { $it.Checked = $false }
        foreach ($it in $script:LvApps.Items)   { $it.Checked = $false }
    })
    $bStartup.Add_Click({ Start-Process 'ms-settings:startupapps' })

    $script:BtnApply.Add_Click({
        $ids  = @($script:LvTweaks.CheckedItems | ForEach-Object { $_.Tag })
        $apps = @($script:LvApps.CheckedItems   | ForEach-Object { $_.Tag })
        if ($ids.Count -eq 0 -and $apps.Count -eq 0) {
            [void][System.Windows.Forms.MessageBox]::Show('Nothing is ticked.', 'FrameLift'); return
        }
        $msg = "Apply $($ids.Count) tweak(s) and remove $($apps.Count) app(s)?`n`nA restore point is created first. Removed apps cannot be auto-restored (reinstall from the Microsoft Store)."
        if ([System.Windows.Forms.MessageBox]::Show($msg, 'FrameLift', 'YesNo', 'Question') -ne 'Yes') { return }
        Set-Busy $true
        try { Invoke-Plan $ids $apps } finally { Set-Busy $false }
        [void][System.Windows.Forms.MessageBox]::Show('Finished. Please restart your PC.', 'FrameLift')
    })

    $script:BtnUndo.Add_Click({
        if ([System.Windows.Forms.MessageBox]::Show('Revert every setting FrameLift changed back to its original value?', 'FrameLift', 'YesNo', 'Question') -ne 'Yes') { return }
        Set-Busy $true
        try { Restore-All } finally { Set-Busy $false }
    })

    Set-Preset 'Gaming'
    Write-Log "Ready. Log file: $script:LogFile"
    [void]$script:Form.ShowDialog()
}

# ---------------------------------------------------------------- one-button window
function Show-OneClick {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $script:WantAdvanced = $false

    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'FrameLift'
    $f.Size = New-Object System.Drawing.Size(560, 560)
    $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false
    $f.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'FrameLift'
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 20, [System.Drawing.FontStyle]::Bold)
    $title.Location = New-Object System.Drawing.Point(20, 12); $title.Size = New-Object System.Drawing.Size(500, 40)
    $f.Controls.Add($title)

    $sub = New-Object System.Windows.Forms.Label
    $sub.Text = "Frees up CPU, RAM and disk by turning off Windows bloat, telemetry and background junk, and applies gaming tweaks. A restore point is made first, and every setting can be undone."
    $sub.Location = New-Object System.Drawing.Point(22, 54); $sub.Size = New-Object System.Drawing.Size(500, 48)
    $f.Controls.Add($sub)

    $script:OcBtn = New-Object System.Windows.Forms.Button
    $script:OcBtn.Text = 'OPTIMIZE MY PC'
    $script:OcBtn.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $script:OcBtn.Location = New-Object System.Drawing.Point(22, 110); $script:OcBtn.Size = New-Object System.Drawing.Size(500, 80)
    $script:OcBtn.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 215); $script:OcBtn.ForeColor = [System.Drawing.Color]::White
    $script:OcBtn.FlatStyle = 'Flat'
    $f.Controls.Add($script:OcBtn)

    $script:OcApps = New-Object System.Windows.Forms.CheckBox
    $script:OcApps.Text = 'Also remove preinstalled bloatware apps (News, Solitaire, Candy Crush, TikTok...). Can be reinstalled from the Store.'
    $script:OcApps.Checked = $true
    $script:OcApps.Location = New-Object System.Drawing.Point(24, 198); $script:OcApps.Size = New-Object System.Drawing.Size(500, 36)
    $f.Controls.Add($script:OcApps)

    $script:OcLog = New-Object System.Windows.Forms.TextBox
    $script:OcLog.Multiline = $true; $script:OcLog.ReadOnly = $true; $script:OcLog.ScrollBars = 'Vertical'
    $script:OcLog.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $script:OcLog.Location = New-Object System.Drawing.Point(22, 244); $script:OcLog.Size = New-Object System.Drawing.Size(500, 220)
    $f.Controls.Add($script:OcLog)
    $script:LogBox = $script:OcLog

    $script:OcUndo = New-Object System.Windows.Forms.Button
    $script:OcUndo.Text = 'Undo everything'
    $script:OcUndo.Location = New-Object System.Drawing.Point(22, 476); $script:OcUndo.Size = New-Object System.Drawing.Size(130, 30)
    $f.Controls.Add($script:OcUndo)

    $adv = New-Object System.Windows.Forms.Button
    $adv.Text = 'Advanced options...'
    $adv.Location = New-Object System.Drawing.Point(392, 476); $adv.Size = New-Object System.Drawing.Size(130, 30)
    $f.Controls.Add($adv)

    $script:OcForm = $f
    $script:OcBtn.Add_Click({
        $script:OcBtn.Enabled = $false; $script:OcUndo.Enabled = $false; $script:OcForm.UseWaitCursor = $true
        try {
            $apps = @()
            if ($script:OcApps.Checked) { $apps = Get-PresetApps 'Gaming' }
            Invoke-Plan (Get-PresetTweakIds 'Gaming') $apps
        } finally {
            $script:OcForm.UseWaitCursor = $false; $script:OcBtn.Enabled = $true; $script:OcUndo.Enabled = $true
        }
        $r = [System.Windows.Forms.MessageBox]::Show('All done! Restart now to finish applying everything?', 'FrameLift', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Restart-Computer -Force }
    })
    $script:OcUndo.Add_Click({
        if ([System.Windows.Forms.MessageBox]::Show('Put every changed setting back to how it was?', 'FrameLift', 'YesNo', 'Question') -ne 'Yes') { return }
        Restore-All
    })
    $adv.Add_Click({ $script:WantAdvanced = $true; $script:OcForm.Close() })

    Write-Log "Ready. Press OPTIMIZE MY PC. Log file: $script:LogFile"
    [void]$f.ShowDialog()
    $script:LogBox = $null
    if ($script:WantAdvanced) { Show-Gui }
}

# ---------------------------------------------------------------- entry point
if ($Undo) {
    Restore-All
    if ($NoGui) { Read-Host 'Press Enter to close' }
}
elseif ($Preset) {
    $apps = @()
    if ($IncludeApps -or $Preset -eq 'Max') { $apps = Get-PresetApps $(if ($Preset -eq 'Safe') { 'Gaming' } else { $Preset }) }
    Invoke-Plan (Get-PresetTweakIds $Preset) $apps
    if ($NoGui) { Read-Host 'Press Enter to close' }
}
elseif ($NoGui) {
    Write-Host 'Usage: FrameLift.ps1 -Preset Safe|Gaming|Max [-IncludeApps] -NoGui   |   FrameLift.ps1 -Undo -NoGui'
    Read-Host 'Press Enter to close'
}
elseif ($Advanced) {
    Show-Gui
}
else {
    Show-OneClick
}
