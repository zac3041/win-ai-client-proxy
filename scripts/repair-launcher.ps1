#Requires -Version 5.1
<#
.SYNOPSIS
  Self-heal a proxy launcher after a client auto-update.
.DESCRIPTION
  Checks four things and fixes what it can:
    1. the stable launcher .cmd under LOCALAPPDATA still exists and points at the right proxy port
    2. the copy next to the exe exists (recreated, best effort)
    3. the desktop shortcut still targets something that exists and carries --proxy-server
    4. the RUNNING instance was actually started with --proxy-server
  Reason 4 is the one that bites: clients that auto-update relaunch themselves with
  "--updated" and no inherited arguments, so they silently fall back to direct
  connections even though every shortcut on disk is correct.
.PARAMETER ExePath
  Full path to the client executable.
.PARAMETER Port
  Local HTTP proxy port (default 7890).
.PARAMETER Name
  Desktop shortcut display name. Must match the name used with make-launcher.ps1.
.PARAMETER Mode
  Chromium or EnvOnly, same meaning as in make-launcher.ps1.
.PARAMETER Bypass
  Bypass list passed to Chromium clients.
.PARAMETER StoreDir
  Stable launcher directory. Default: %LOCALAPPDATA%\win-ai-client-proxy
.PARAMETER Restart
  Kill the running instance and relaunch it through the launcher when it lost its proxy.
.PARAMETER BackendProcess
  Optional backend process name (e.g. language_server). When given, the connection
  table is used as the verdict instead of the command line.
.PARAMETER WaitSeconds
  How long to wait after a restart before verifying (default 25).
.PARAMETER InstallAutostart
  Drop a launcher into the Startup folder so this check runs at every logon.
.PARAMETER UninstallAutostart
  Remove the Startup entry.
.PARAMETER Quiet
  Only print problems and the final verdict.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File repair-launcher.ps1 -ExePath "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe" -Restart
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File repair-launcher.ps1 -ExePath "...\Antigravity.exe" -BackendProcess language_server -InstallAutostart
#>
param(
  [Parameter(Mandatory = $true)][string]$ExePath,
  [int]$Port = 7890,
  [string]$Name = "",
  [ValidateSet('Chromium', 'EnvOnly')][string]$Mode = 'Chromium',
  [string]$Bypass = '127.0.0.1;localhost;192.168.*;10.*;172.16.*;*.local',
  [string]$StoreDir = "",
  [switch]$Restart,
  [string]$BackendProcess = "",
  [int]$WaitSeconds = 25,
  [switch]$InstallAutostart,
  [switch]$UninstallAutostart,
  [switch]$Quiet
)

$ErrorActionPreference = 'Continue'

function Say([string]$msg, [string]$color = 'Gray') {
  if (-not $Quiet -or $color -eq 'Red' -or $color -eq 'Yellow') { Write-Host $msg -ForegroundColor $color }
}

if (-not (Test-Path -LiteralPath $ExePath)) {
  Write-Host "ERROR: exe not found: $ExePath" -ForegroundColor Red
  exit 1
}

if ([string]::IsNullOrWhiteSpace($StoreDir)) { $StoreDir = Join-Path $env:LOCALAPPDATA 'win-ai-client-proxy' }

$exe      = Get-Item -LiteralPath $ExePath
$exeDir   = $exe.DirectoryName
$exeName  = [System.IO.Path]::GetFileNameWithoutExtension($exe.Name)
$slug     = ($exeName -replace '[^A-Za-z0-9_.-]', '-').ToLower()
$proxyUrl = "http://127.0.0.1:$Port"
if ([string]::IsNullOrWhiteSpace($Name)) { $Name = "$exeName (Proxy)" }

$fileName     = "launch-$slug-proxy.cmd"
$storeCmdPath = Join-Path $StoreDir $fileName
$exeCmdPath   = Join-Path $exeDir $fileName
$lnkPath      = Join-Path ([Environment]::GetFolderPath('Desktop')) "$Name.lnk"

$problems  = New-Object System.Collections.Generic.List[string]
$fixed     = New-Object System.Collections.Generic.List[string]
$needRestart = $false

Say "=== 1. launcher files ===" 'Cyan'

$launcherOk = $false
if (Test-Path -LiteralPath $storeCmdPath) {
  $body = Get-Content -LiteralPath $storeCmdPath -Raw
  if ($body -match [regex]::Escape($proxyUrl) -and $body -match [regex]::Escape($ExePath)) {
    $launcherOk = $true
    Say ("  stable launcher OK: " + $storeCmdPath)
  } else {
    $problems.Add("stable launcher points at a wrong exe or port")
    Say ("  stable launcher is stale: " + $storeCmdPath) 'Yellow'
  }
} else {
  $problems.Add("stable launcher missing (auto-update wiped it?)")
  Say ("  stable launcher missing: " + $storeCmdPath) 'Yellow'
}

$exeCopyOk = Test-Path -LiteralPath $exeCmdPath
Say ("  exe-dir copy: " + $(if ($exeCopyOk) { 'present' } else { 'missing' }))

if (-not $launcherOk -or -not $exeCopyOk) {
  $mk = Join-Path $PSScriptRoot 'make-launcher.ps1'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $mk `
    -ExePath $ExePath -Port $Port -Name $Name -Mode $Mode -Bypass $Bypass -StoreDir $StoreDir 2>&1 | Out-Null
  if ($LASTEXITCODE -eq 0) {
    $fixed.Add("launcher rebuilt")
    Say "  -> rebuilt launcher via make-launcher.ps1" 'Green'
  } else {
    Say "  -> rebuild FAILED" 'Red'
    exit 1
  }
}

Say "`n=== 2. desktop shortcut ===" 'Cyan'

$lnkOk = $false
if (Test-Path -LiteralPath $lnkPath) {
  $ws = New-Object -ComObject WScript.Shell
  $lnk = $ws.CreateShortcut($lnkPath)
  $lnkOk = (Test-Path -LiteralPath $lnk.TargetPath)
  if ($Mode -eq 'Chromium' -and $lnk.Arguments -notmatch '--proxy-server') { $lnkOk = $false }
  Say ("  target: " + $lnk.TargetPath)
  Say ("  args: " + $lnk.Arguments)
  if (-not $lnkOk) {
    $problems.Add("shortcut target missing or lacks --proxy-server")
    Say "  shortcut is broken" 'Yellow'
  } else {
    Say "  shortcut OK" 'Green'
  }
} else {
  $problems.Add("desktop shortcut missing")
  Say "  shortcut missing" 'Yellow'
}

if (-not $lnkOk) {
  $ws = New-Object -ComObject WScript.Shell
  $lnk = $ws.CreateShortcut($lnkPath)
  $lnk.WorkingDirectory = $exeDir
  $lnk.IconLocation = "$ExePath,0"
  $lnk.Description = "Start $exeName through $proxyUrl"
  if ($Mode -eq 'Chromium') {
    $lnk.TargetPath = $ExePath
    $lnk.Arguments = '--proxy-server="' + $proxyUrl + '" --proxy-bypass-list="' + $Bypass + '"'
  } else {
    $lnk.TargetPath = $storeCmdPath
    $lnk.Arguments = ''
  }
  $lnk.WindowStyle = 7
  $lnk.Save()
  $fixed.Add("shortcut rebuilt")
  Say "  -> shortcut rebuilt" 'Green'
}

Say "`n=== 3. running instance ===" 'Cyan'

$procName = $exeName
# exclude helper processes: --type= (renderer/gpu/utility) and --import= (sidecar loader wrappers)
$mains = Get-CimInstance Win32_Process -Filter "Name='$procName.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -notmatch '--type=' -and $_.CommandLine -notmatch '--import=' }
if (-not $mains) {
  $mains = Get-CimInstance Win32_Process -Filter "Name='$procName.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -notmatch '--type=' }
}

if (-not $mains) {
  Say "  client is not running"
} else {
  $proxyArgFound = $false
  foreach ($p in $mains) {
    $hasFlag = $p.CommandLine -match [regex]::Escape($proxyUrl)
    if ($hasFlag) { $proxyArgFound = $true }
    Say ("  pid={0} proxy-arg={1}" -f $p.ProcessId, $(if ($hasFlag) { 'yes' } else { 'no' }))
  }
  # one main process carrying the flag is enough: Electron forwards the proxy config to its children
  if ($Mode -eq 'Chromium' -and -not $proxyArgFound) {
    $needRestart = $true
    $problems.Add("running instance lost --proxy-server")
  }
}

if ($BackendProcess -and -not $needRestart) {
  $conns = Get-NetTCPConnection -OwningProcess (Get-Process $BackendProcess -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id) -ErrorAction SilentlyContinue
  $toProxy = ($conns | Where-Object { $_.RemotePort -eq $Port -and $_.RemoteAddress -eq '127.0.0.1' }).Count
  Say ("  backend {0}: connections to {1} = {2}" -f $BackendProcess, $Port, $toProxy)
  if ($toProxy -eq 0) {
    $needRestart = $true
    $problems.Add("backend has no connection to the proxy port")
  }
}

if ($needRestart) {
  if ($Restart) {
    Say "`n=== 4. restarting through the launcher ===" 'Cyan'
    Get-Process $procName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-Process language_server -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 3000
    Start-Process -FilePath $storeCmdPath -WindowStyle Hidden
    Say "  relaunched, waiting ${WaitSeconds}s"
    Start-Sleep -Seconds $WaitSeconds
    $fixed.Add("relaunched with proxy arguments")
  } else {
    Say "`n  WARNING: instance lost its proxy. Re-run with -Restart to fix." 'Yellow'
  }
}

Say "`n=== verdict ===" 'Cyan'
Say ("  problems : " + $(if ($problems.Count) { $problems -join '; ' } else { 'none' })) $(if ($problems.Count) { 'Yellow' } else { 'Green' })
Say ("  fixed    : " + $(if ($fixed.Count) { $fixed -join '; ' } else { 'none' })) 'Green'

if ($InstallAutostart -or $UninstallAutostart) {
  $startup  = [Environment]::GetFolderPath('Startup')
  # a .lnk carries arguments as Unicode; a .cmd would mangle non-ASCII names through the console code page
  $autoLnk  = Join-Path $startup "win-ai-client-proxy-$slug.lnk"
  $legacyCmd = Join-Path $startup "win-ai-client-proxy-$slug.cmd"

  if (Test-Path -LiteralPath $legacyCmd) {
    Remove-Item -LiteralPath $legacyCmd -Force -ErrorAction SilentlyContinue
  }

  if ($UninstallAutostart) {
    if (Test-Path -LiteralPath $autoLnk) {
      Remove-Item -LiteralPath $autoLnk -Force
      Say "`n  autostart entry removed: $autoLnk" 'Green'
    } else {
      Say "`n  no autostart entry to remove" 
    }
  }

  if ($InstallAutostart) {
    $self = $MyInvocation.MyCommand.Path
    if (-not $self) { $self = Join-Path $PSScriptRoot 'repair-launcher.ps1' }
    $psExe = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    if (-not $psExe) { $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" }

    $ws = New-Object -ComObject WScript.Shell
    $al = $ws.CreateShortcut($autoLnk)
    $al.TargetPath = $psExe
    $al.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -ExePath "{1}" -Port {2} -Name "{3}" -Mode {4} -Restart -Quiet' -f $self, $ExePath, $Port, $Name, $Mode
    $al.WorkingDirectory = $StoreDir
    $al.WindowStyle = 7
    $al.Description = "Verify $exeName still uses the proxy on logon"
    $al.Save()
    Say "`n  autostart entry installed: $autoLnk" 'Green'
  }
}

if ($needRestart -and -not $Restart) { exit 3 }
if ($problems.Count -gt 0 -and (-not $Restart -or $fixed.Count -eq 0)) { exit 1 }
exit 0
