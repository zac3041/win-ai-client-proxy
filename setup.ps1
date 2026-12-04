#Requires -Version 5.1
<#
.SYNOPSIS
  One-command proxy setup for Windows desktop AI clients - no TUN, no virtual adapter.

.DESCRIPTION
  Creates a wrapper launcher that exports HTTP_PROXY / HTTPS_PROXY / ALL_PROXY before
  starting the client, plus a desktop shortcut pointing at that wrapper. The client's
  Electron backend inherits the env vars, so every outbound request goes through your
  local HTTP proxy. Your default route, LAN, NAS, git, pip and Docker are untouched.

  Nothing is installed system-wide, no service is registered, no network adapter is
  created. Everything is reversible with uninstall.ps1.

.PARAMETER ExePath
  Path to the client executable. Omit to auto-detect from a built-in list.

.PARAMETER Port
  Local HTTP proxy port. Default 7890 (mihomo / Clash / v2rayN mixed port).

.PARAMETER ProxyHost
  Proxy host. Default 127.0.0.1.

.PARAMETER Name
  Desktop shortcut display name. Default "<ClientName> 代理启动".

.PARAMETER Mode
  auto     = Chromium clients get --proxy-server too, CLI tools get env only (default)
  chromium = force --proxy-server + env vars
  env      = env vars only (for CLI tools such as codex / gemini / claude)

.PARAMETER Autostart
  Also register the launcher in the Startup folder (starts with Windows, through proxy).

.PARAMETER NoShortcut
  Skip the desktop shortcut.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File setup.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File setup.ps1 -ExePath "C:\Apps\Cursor\Cursor.exe" -Port 7890 -Autostart
#>
param(
  [string]$ExePath = "",
  [int]$Port = 7890,
  [string]$ProxyHost = "127.0.0.1",
  [string]$Name = "",
  [ValidateSet('auto', 'chromium', 'env')][string]$Mode = 'auto',
  [string]$Bypass = '127.0.0.1;localhost;192.168.*;10.*;172.16.*;*.local',
  [switch]$Autostart,
  [switch]$NoShortcut
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Say($msg, $color = 'Gray') { Write-Host $msg -ForegroundColor $color }

# ---------------------------------------------------------------- 1. resolve target
$known = @(
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'); Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\cursor\Cursor.exe');             Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\Microsoft VS Code\Code.exe');    Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\Windsurf\Windsurf.exe');         Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\Trae\Trae.exe');                 Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe');             Mode = 'chromium' },
  @{ Path = (Join-Path $env:LOCALAPPDATA 'Programs\ChatGPT\ChatGPT.exe');           Mode = 'chromium' },
  @{ Path = (Join-Path $env:APPDATA 'npm\codex.cmd');                               Mode = 'env' },
  @{ Path = (Join-Path $env:APPDATA 'npm\gemini.cmd');                              Mode = 'env' },
  @{ Path = (Join-Path $env:APPDATA 'npm\claude.cmd');                              Mode = 'env' }
)

$resolvedMode = $Mode
if ([string]::IsNullOrWhiteSpace($ExePath)) {
  $found = @($known | Where-Object { Test-Path -LiteralPath $_.Path })
  if (-not $found) {
    Say "ERROR: no known client found. Pass -ExePath explicitly." Red
    Say "Example: -ExePath `"C:\Apps\YourClient\YourClient.exe`"" DarkGray
    exit 1
  }
  if ($found.Count -gt 1) {
    Say "Several clients detected - pass -ExePath to pick one:" Yellow
    $found | ForEach-Object { Say ("  " + $_.Path) }
    exit 1
  }
  $ExePath = $found[0].Path
  if ($resolvedMode -eq 'auto') { $resolvedMode = $found[0].Mode }
}

if (-not (Test-Path -LiteralPath $ExePath)) { Say "ERROR: not found: $ExePath" Red; exit 1 }
if ($resolvedMode -eq 'auto') {
  $resolvedMode = if ($ExePath -match '\.(cmd|bat|ps1)$') { 'env' } else { 'chromium' }
}

$exe      = Get-Item -LiteralPath $ExePath
$exeDir   = $exe.DirectoryName
$exeName  = [IO.Path]::GetFileNameWithoutExtension($exe.Name)
$slug     = ($exeName -replace '[^A-Za-z0-9_.-]', '-').ToLower()
$proxyUrl = "http://${ProxyHost}:$Port"
if ([string]::IsNullOrWhiteSpace($Name)) { $Name = "$exeName 代理启动" }

# ---------------------------------------------------------------- 2. preflight
Say "=== win-ai-client-proxy / setup ===" Cyan
Say "  client : $ExePath"
Say "  mode   : $resolvedMode"
Say "  proxy  : $proxyUrl"

$listening = $false
try {
  $listening = [bool](Test-NetConnection -ComputerName $ProxyHost -Port $Port -InformationLevel Quiet -WarningAction SilentlyContinue)
} catch { $listening = $false }
if ($listening) {
  Say "  preflight: proxy port is listening" Green
} else {
  Say "  preflight: WARNING - nothing is listening on $ProxyHost`:$Port yet" Yellow
  Say "             start your proxy client first, otherwise the launcher will fail to connect." DarkGray
}

# ---------------------------------------------------------------- 3. launcher body
$storeDir = Join-Path $env:LOCALAPPDATA 'win-ai-client-proxy'
$fileName = "launch-$slug-proxy.cmd"
$storeCmd = Join-Path $storeDir $fileName
$exeCmd   = Join-Path $exeDir   $fileName

$startLine = if ($resolvedMode -eq 'chromium') {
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

if (-not (Test-Path -LiteralPath $storeDir)) { New-Item -ItemType Directory -Path $storeDir -Force | Out-Null }
Set-Content -LiteralPath $storeCmd -Value $cmdBody -Encoding ASCII -NoNewline
Say "  launcher (stable): $storeCmd" Green

try {
  Set-Content -LiteralPath $exeCmd -Value $cmdBody -Encoding ASCII -NoNewline
  Say "  launcher (exe dir): $exeCmd"
} catch {
  Say "  exe dir not writable, skipped (harmless)" DarkYellow
}

# ---------------------------------------------------------------- 4. shortcut
if (-not $NoShortcut) {
  $lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$Name.lnk"
  $ws = New-Object -ComObject WScript.Shell
  $lnk = $ws.CreateShortcut($lnkPath)
  $lnk.TargetPath       = $storeCmd      # -> wrapper, NOT the exe
  $lnk.Arguments        = ''
  $lnk.WorkingDirectory = $exeDir
  $lnk.IconLocation     = "$ExePath,0"
  $lnk.Description      = "Start $exeName through $proxyUrl"
  $lnk.WindowStyle      = 7
  $lnk.Save()
  Say "  shortcut        : $lnkPath" Green
}

# ---------------------------------------------------------------- 5. autostart
if ($Autostart) {
  $startup = Join-Path ([Environment]::GetFolderPath('Startup')) "win-ai-client-proxy-$slug.lnk"
  $ws2 = New-Object -ComObject WScript.Shell
  $l2 = $ws2.CreateShortcut($startup)
  $l2.TargetPath       = $storeCmd
  $l2.Arguments        = ''
  $l2.WorkingDirectory = $exeDir
  $l2.IconLocation     = "$ExePath,0"
  $l2.Description      = "Start $exeName through $proxyUrl at logon"
  $l2.WindowStyle      = 7
  $l2.Save()
  Say "  autostart       : $startup" Green
}

# ---------------------------------------------------------------- 6. next steps
Say ""
Say "Done. Start the client ONLY from the shortcut above." Green
Say "Verify it really uses the proxy:" Cyan
Say ("  powershell -ExecutionPolicy Bypass -File `"$scriptDir\scripts\verify-proxy.ps1`" -ProcessName $exeName -Port $Port")
Say ""
Say "IMPORTANT - never force-kill a signed-in client (Stop-Process -Force)." Yellow
Say "Killing it during an OAuth token refresh can invalidate the refresh token,"     DarkYellow
Say "which forces a full re-login and may trigger Google account verification."      DarkYellow
Say "Close the window normally instead; repair-launcher.ps1 already does this."      DarkYellow
