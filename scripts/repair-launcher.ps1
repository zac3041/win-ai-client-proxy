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
  Say ("  target: " + $lnk.TargetPath)
  Say ("  args: " + $lnk.Arguments)
  $targetExists = Test-Path -LiteralPath $lnk.TargetPath
  if (-not $targetExists) {
    $lnkOk = $false
  } elseif ($lnk.TargetPath -like '*.cmd') {
    # preferred shape: a wrapper that exports env vars, which is what the backend actually reads
    $body = Get-Content -LiteralPath $lnk.TargetPath -Raw -ErrorAction SilentlyContinue
    $lnkOk = ($body -match [regex]::Escape($proxyUrl))
  } else {
    # direct exe target: only acceptable if it carries the flag, and only as a fallback
    $lnkOk = ($lnk.Arguments -match '--proxy-server')
    if ($lnkOk) {
      $problems.Add("shortcut targets the exe directly - env vars are skipped, the backend may still dial out")
      Say "  shortcut points at the exe, not the wrapper" 'Yellow'
    }
  }
  if (-not $lnkOk) {
    $problems.Add("shortcut target missing, or wrapper/exe lacks the proxy setting")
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
  # always point at the wrapper: a shortcut can carry arguments, but it cannot export env vars
  $lnk.TargetPath = $storeCmdPath
  $lnk.Arguments = ''
  $lnk.WorkingDirectory = $exeDir
  $lnk.IconLocation = "$ExePath,0"
  $lnk.Description = "Start $exeName through $proxyUrl"
  $lnk.WindowStyle = 7
  $lnk.Save()
  $fixed.Add("shortcut rebuilt -> wrapper")
  Say "  -> shortcut rebuilt (now targets the wrapper)" 'Green'
}

Say "`n=== 3. running instance ===" 'Cyan'

$procName = $exeName
# exclude helper processes: --type= (renderer/gpu/utility) and --import= (sidecar loader wrappers)
$allMains = Get-CimInstance Win32_Process -Filter "Name='$procName.exe'" -ErrorAction SilentlyContinue
$mains = $allMains | Where-Object { $_.CommandLine -notmatch '--type=' -and $_.CommandLine -notmatch '--import=' }
if (-not $mains) { $mains = $allMains | Where-Object { $_.CommandLine -notmatch '--type=' } }

if (-not $mains) {
  Say "  client is not running"
} else {
  foreach ($p in $mains) {
    $hasFlag = $p.CommandLine -match [regex]::Escape($proxyUrl)
    # informational only: on some builds the flag is parsed but never reaches the backend
    Say ("  pid={0} proxy-arg={1} (informational)" -f $p.ProcessId, $(if ($hasFlag) { 'yes' } else { 'no' }))
  }

  # authoritative check: does the backend process actually hold connections to the proxy port?
  $backendIds = @()
  if ($BackendProcess) {
    $backendIds = (Get-Process $BackendProcess -ErrorAction SilentlyContinue).Id
    Say ("  backend {0} (from -BackendProcess)" -f $BackendProcess)
  } else {
    # auto-detect: direct children of the main process whose exe is not the client itself
    $mainIds = $mains.ProcessId
    $children = $allMains | Where-Object { $mainIds -contains $_.ParentProcessId } | Where-Object { $_.ProcessId -notin $mainIds }
    foreach ($mainId in $mainIds) {
      $kids = Get-CimInstance Win32_Process -Filter "ParentProcessId=$mainId" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike "$procName.exe" }
      if ($kids) {
        $backendIds += ($kids | Select-Object -ExpandProperty ProcessId)
        Say ("  backend detected: " + (($kids | ForEach-Object { $_.Name + '(' + $_.ProcessId + ')' }) -join ', '))
      }
    }
  }

  if ($backendIds.Count -gt 0) {
    $hit = 0
    foreach ($bid in $backendIds) {
      $conns = Get-NetTCPConnection -OwningProcess $bid -State Established -ErrorAction SilentlyContinue |
        Where-Object { $_.RemoteAddress -eq '127.0.0.1' -and $_.RemotePort -eq $Port }
      $hit += $conns.Count
    }
    $directIds = 0
    foreach ($bid in $backendIds) {
      $directIds += (Get-NetTCPConnection -OwningProcess $bid -ErrorAction SilentlyContinue |
        Where-Object { $_.State -in @('Established', 'SynSent') -and $_.RemoteAddress -notmatch '^(127\.|0\.0\.0\.0|::)' } |
        Where-Object { $_.RemotePort -ne $Port }).Count
    }
    Say ("  backend -> proxy {0} : {1} connection(s)" -f $Port, $hit)
    Say ("  backend -> internet directly : {0} connection(s)" -f $directIds)
    if ($hit -eq 0) {
      # Unauthenticated clients make no API calls, so 0 connections proves nothing.
      # Check the log before blaming the proxy - and never restart in that state.
      $lsLog = "$env:APPDATA\Antigravity\logs\language_server.log"
      $signedOut = $false
      if (Test-Path -LiteralPath $lsLog) {
        $tail = Get-Content -LiteralPath $lsLog -Tail 80 -ErrorAction SilentlyContinue
        if ($tail -match 'not logged into|invalid_grant|no credential') { $signedOut = $true }
      }
      if ($signedOut) {
        Say "  client is NOT signed in - no API traffic to measure yet" 'Yellow'
        Say "  sign in first, then re-run this check; no restart performed" 'Yellow'
        $signedOutOnly = $true
      } else {
        $needRestart = $true
        $problems.Add("backend holds no connection to the proxy port (it is dialing out directly)")
      }
    }
  } else {
    Say "  no backend process found; falling back to the command-line check" 'Yellow'
    $proxyArgFound = $false
    foreach ($p in $mains) { if ($p.CommandLine -match [regex]::Escape($proxyUrl)) { $proxyArgFound = $true } }
    if ($Mode -eq 'Chromium' -and -not $proxyArgFound) {
      $needRestart = $true
      $problems.Add("running instance lost --proxy-server")
    }
  }
}

if ($needRestart) {
  if ($Restart) {
    Say "`n=== 4. restarting through the wrapper ===" 'Cyan'
    # Graceful first. Force-killing an Electron client while it is loading or refreshing
    # its OAuth state can lose the rotated refresh token and silently sign the user out
    # (symptom: oauth2: "invalid_grant" on every later request, credential entry dead).
    $closed = $false
    foreach ($p in (Get-Process $procName -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })) {
      $p.CloseMainWindow() | Out-Null
      $closed = $true
    }
    if ($closed) {
      Say "  asked the client to close, waiting up to 15s"
      for ($i = 0; $i -lt 15; $i++) {
        Start-Sleep -Seconds 1
        if (-not (Get-Process $procName -ErrorAction SilentlyContinue)) { break }
      }
    }
    $remaining = Get-Process $procName -ErrorAction SilentlyContinue
    if ($remaining) {
      Say "  still running after graceful close; forcing (auth state may be at risk)" 'Yellow'
      $remaining | Stop-Process -Force -ErrorAction SilentlyContinue
      Start-Sleep -Milliseconds 2500
    }
    # the backend is a child of the main process and normally dies with it; only sweep leftovers
    Get-Process language_server -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 1500
    Start-Process -FilePath $storeCmdPath -WindowStyle Hidden
    Say "  relaunched via $storeCmdPath, waiting ${WaitSeconds}s"
    Start-Sleep -Seconds $WaitSeconds
    $fixed.Add("relaunched through the wrapper")
  } else {
    Say "`n  WARNING: the running instance is not using the proxy. Re-run with -Restart to fix." 'Yellow'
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
if ($signedOutOnly) { exit 4 }
exit 0
