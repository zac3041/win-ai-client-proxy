#Requires -Version 5.1
<#
.SYNOPSIS
  Build a proxy launcher (.cmd) and a desktop shortcut for a desktop AI client.
.DESCRIPTION
  Writes the launcher twice: next to the exe (convenient) and into a stable store
  directory under LOCALAPPDATA, which client auto-updates do not touch. The store
  copy is what makes repair-launcher.ps1 able to restore a wiped launcher.
.PARAMETER ExePath
  Full path to the client executable.
.PARAMETER Port
  Local HTTP proxy port (default 7890).
.PARAMETER Name
  Shortcut display name (default: "<ExeName> (Proxy)").
.PARAMETER Mode
  Chromium = pass --proxy-server to the exe (needed for Antigravity and other Electron clients).
  EnvOnly  = only inject HTTP_PROXY/HTTPS_PROXY/ALL_PROXY environment variables (Codex CLI, Claude Code).
.PARAMETER Bypass
  Semicolon separated bypass list passed to Chromium clients.
.PARAMETER StoreDir
  Stable directory for the backup launcher. Default: %LOCALAPPDATA%\win-ai-client-proxy
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File make-launcher.ps1 -ExePath "C:\Program Files\Foo\Foo.exe" -Port 7890
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File make-launcher.ps1 -ExePath "C:\tools\codex.exe" -Mode EnvOnly
#>
param(
  [Parameter(Mandatory = $true)][string]$ExePath,
  [int]$Port = 7890,
  [string]$Name = "",
  [ValidateSet('Chromium', 'EnvOnly')][string]$Mode = 'Chromium',
  [string]$Bypass = '127.0.0.1;localhost;192.168.*;10.*;172.16.*;*.local',
  [string]$StoreDir = ""
)

if (-not (Test-Path -LiteralPath $ExePath)) {
  Write-Host "ERROR: exe not found: $ExePath" -ForegroundColor Red
  exit 1
}

if ([string]::IsNullOrWhiteSpace($StoreDir)) {
  $StoreDir = Join-Path $env:LOCALAPPDATA 'win-ai-client-proxy'
}

$exe      = Get-Item -LiteralPath $ExePath
$exeDir   = $exe.DirectoryName
$exeName  = [System.IO.Path]::GetFileNameWithoutExtension($exe.Name)
$slug     = ($exeName -replace '[^A-Za-z0-9_.-]', '-').ToLower()
$proxyUrl = "http://127.0.0.1:$Port"
if ([string]::IsNullOrWhiteSpace($Name)) { $Name = "$exeName (Proxy)" }

$fileName = "launch-$slug-proxy.cmd"
$exeCmdPath   = Join-Path $exeDir $fileName
$storeCmdPath = Join-Path $StoreDir $fileName

$startLine = if ($Mode -eq 'Chromium') {
  'start "" "' + $ExePath + '" --proxy-server="' + $proxyUrl + '" --proxy-bypass-list="' + $Bypass + '"'
} else {
  'start "" "' + $ExePath + '"'
}

$cmdBody = @"
@echo off
setlocal
set "HTTP_PROXY=$proxyUrl"
set "HTTPS_PROXY=$proxyUrl"
set "ALL_PROXY=$proxyUrl"
set "NO_PROXY=localhost,127.0.0.1,::1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12"
$startLine
exit
"@

# 1. stable copy first - this is the one that survives auto-updates
if (-not (Test-Path -LiteralPath $StoreDir)) {
  New-Item -ItemType Directory -Path $StoreDir -Force | Out-Null
}
try {
  Set-Content -LiteralPath $storeCmdPath -Value $cmdBody -Encoding ASCII -NoNewline -ErrorAction Stop
  Write-Host "launcher written (stable): $storeCmdPath" -ForegroundColor Green
} catch {
  Write-Host "ERROR: cannot write stable launcher: $($_.Exception.Message)" -ForegroundColor Red
  exit 1
}

# 2. convenience copy next to the exe - best effort, wiped by some updaters
try {
  Set-Content -LiteralPath $exeCmdPath -Value $cmdBody -Encoding ASCII -NoNewline -ErrorAction Stop
  Write-Host "launcher written (exe dir): $exeCmdPath"
} catch {
  Write-Host "exe directory not writable, skipped: $exeCmdPath" -ForegroundColor Yellow
}

# 3. shortcut -> the stable wrapper, so env vars are exported before the exe starts.
#    Targeting the exe directly would skip the env vars and let the backend dial out
#    directly. Verified on Antigravity 2.38: shortcut-with-flags gave 0 proxy
#    connections and 3 direct SYN_SENT retries to Google IPs; the same flags plus
#    the wrapper's env vars gave 10 proxy connections and 0 direct.
$lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$Name.lnk"
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($lnkPath)
$lnk.TargetPath = $storeCmdPath
$lnk.Arguments = ''
$lnk.WorkingDirectory = $exeDir
$lnk.IconLocation = "$ExePath,0"
$lnk.Description = "Start $exeName through $proxyUrl"
$lnk.WindowStyle = 7
$lnk.Save()

Write-Host "shortcut written: $lnkPath" -ForegroundColor Green
Write-Host ("  target: {0} (wrapper - exports HTTP_PROXY/HTTPS_PROXY/ALL_PROXY)" -f $storeCmdPath)
Write-Host ""
Write-Host "If the client auto-updates and loses its proxy, run:" -ForegroundColor Cyan
Write-Host ("  powershell -ExecutionPolicy Bypass -File repair-launcher.ps1 -ExePath ""{0}"" -Port {1} -Restart" -f $ExePath, $Port)
Write-Host "Next: launch from the shortcut, then verify with:" -ForegroundColor Cyan
Write-Host ("  powershell -ExecutionPolicy Bypass -File verify-proxy.ps1 -ProcessName <{0} backend process> -Port {1}" -f $slug, $Port)
