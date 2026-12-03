#Requires -Version 5.1
<#
.SYNOPSIS
  Build a proxy launcher (.cmd) and a desktop shortcut for a desktop AI client.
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
  [string]$Bypass = '127.0.0.1;localhost;192.168.*;10.*;172.16.*;*.local'
)

if (-not (Test-Path -LiteralPath $ExePath)) {
  Write-Host "ERROR: exe not found: $ExePath" -ForegroundColor Red
  exit 1
}

$exe      = Get-Item -LiteralPath $ExePath
$exeDir   = $exe.DirectoryName
$exeName  = [System.IO.Path]::GetFileNameWithoutExtension($exe.Name)
$slug     = ($exeName -replace '[^A-Za-z0-9_.-]', '-').ToLower()
$proxyUrl = "http://127.0.0.1:$Port"
if ([string]::IsNullOrWhiteSpace($Name)) { $Name = "$exeName (Proxy)" }

$cmdPath = Join-Path $exeDir "launch-$slug-proxy.cmd"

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

try {
  Set-Content -LiteralPath $cmdPath -Value $cmdBody -Encoding ASCII -NoNewline -ErrorAction Stop
  Write-Host "launcher written: $cmdPath" -ForegroundColor Green
} catch {
  $fallback = Join-Path ([Environment]::GetFolderPath('Desktop')) "launch-$slug-proxy.cmd"
  try {
    Set-Content -LiteralPath $fallback -Value $cmdBody -Encoding ASCII -NoNewline -ErrorAction Stop
    $cmdPath = $fallback
    Write-Host "exe directory not writable, launcher written to: $fallback" -ForegroundColor Yellow
  } catch {
    Write-Host "ERROR: cannot write launcher: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
  }
}

$lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$Name.lnk"
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($lnkPath)
$lnk.WorkingDirectory = $exeDir
$lnk.IconLocation = "$ExePath,0"
$lnk.Description = "Start $exeName through $proxyUrl"

if ($Mode -eq 'Chromium') {
  $lnk.TargetPath = $ExePath
  $lnk.Arguments = '--proxy-server="' + $proxyUrl + '" --proxy-bypass-list="' + $Bypass + '"'
} else {
  $lnk.TargetPath = $cmdPath
  $lnk.Arguments = ''
}
$lnk.WindowStyle = 7
$lnk.Save()

Write-Host "shortcut written: $lnkPath" -ForegroundColor Green
Write-Host ""
Write-Host "Next: launch from the shortcut, then verify with:" -ForegroundColor Cyan
Write-Host ("  powershell -ExecutionPolicy Bypass -File verify-proxy.ps1 -ProcessName <{0} backend process> -Port {1}" -f $slug, $Port)
