#Requires -Version 5.1
<#
.SYNOPSIS
  Remove everything setup.ps1 created. The client itself is never touched.

.DESCRIPTION
  Deletes the desktop shortcut, the optional Startup entry, the stable launcher and the
  launcher copy sitting next to the exe. No registry key, service or network adapter was
  ever created, so nothing else needs undoing.

.PARAMETER ExePath
  Client executable, used to derive the launcher file name and shortcut name.

.PARAMETER Name
  Shortcut display name. Default "<ClientName> 代理启动".

.PARAMETER All
  Remove every launcher this project ever generated, not just one client's.
#>
param(
  [string]$ExePath = "",
  [string]$Name = "",
  [switch]$All
)

$ErrorActionPreference = 'Continue'
function Say($msg, $color = 'Gray') { Write-Host $msg -ForegroundColor $color }
$removed = 0

function Remove-One($path) {
  if (Test-Path -LiteralPath $path) {
    try { Remove-Item -LiteralPath $path -Force -ErrorAction Stop; Say "  removed: $path" Green; $script:removed++ }
    catch { Say "  FAILED : $path  ($($_.Exception.Message))" Red }
  }
}

Say "=== win-ai-client-proxy / uninstall ===" Cyan

if ($All) {
  $storeDir = Join-Path $env:LOCALAPPDATA 'win-ai-client-proxy'
  $ws = New-Object -ComObject WScript.Shell

  # desktop shortcuts whose target is one of our wrappers
  Get-ChildItem ([Environment]::GetFolderPath('Desktop')) -Filter '*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {
    $target = ''
    try { $target = $ws.CreateShortcut($_.FullName).TargetPath } catch { }
    if ($target -like '*\win-ai-client-proxy\launch-*-proxy.cmd') { Remove-One $_.FullName }
  }

  Get-ChildItem -LiteralPath $storeDir -Filter 'launch-*-proxy.cmd' -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-One $_.FullName }

  Get-ChildItem -LiteralPath ([Environment]::GetFolderPath('Startup')) -Filter 'win-ai-client-proxy-*.lnk' -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-One $_.FullName }
  if ((Test-Path -LiteralPath $storeDir) -and -not (Get-ChildItem -LiteralPath $storeDir -Force)) {
    Remove-Item -LiteralPath $storeDir -Force
    Say "  removed: $storeDir (empty)" Green
  }
  Say "Done. $removed item(s) removed." Green
  exit 0
}

if ([string]::IsNullOrWhiteSpace($ExePath)) {
  Say "ERROR: pass -ExePath (or -All to clean every launcher)." Red
  exit 1
}
if (-not (Test-Path -LiteralPath $ExePath)) { Say "ERROR: not found: $ExePath" Red; exit 1 }

$exe     = Get-Item -LiteralPath $ExePath
$exeName = [IO.Path]::GetFileNameWithoutExtension($exe.Name)
$slug    = ($exeName -replace '[^A-Za-z0-9_.-]', '-').ToLower()
if ([string]::IsNullOrWhiteSpace($Name)) { $Name = "$exeName 代理启动" }

Remove-One (Join-Path ([Environment]::GetFolderPath('Desktop')) "$Name.lnk")
Remove-One (Join-Path ([Environment]::GetFolderPath('Startup')) "win-ai-client-proxy-$slug.lnk")
Remove-One (Join-Path (Join-Path $env:LOCALAPPDATA 'win-ai-client-proxy') "launch-$slug-proxy.cmd")
Remove-One (Join-Path $exe.DirectoryName "launch-$slug-proxy.cmd")

Say ""
if ($removed -eq 0) { Say "Nothing to remove - already clean." Yellow }
else { Say "Done. $removed item(s) removed. The client and your proxy client are untouched." Green }
