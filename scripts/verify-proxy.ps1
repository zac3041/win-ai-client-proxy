#Requires -Version 5.1
<#
.SYNOPSIS
  Verify that a process actually egresses through the local proxy port.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File verify-proxy.ps1 -ProcessName language_server -Port 7890
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File verify-proxy.ps1 -ProcessName codex -Port 7890 -LogPath "$env:USERPROFILE\.codex\log.txt"
#>
param(
  [Parameter(Mandatory = $true)][string]$ProcessName,
  [int]$Port = 7890,
  [string]$LogPath = "",
  [int]$Tail = 100
)

$targets = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like "*$ProcessName*" }
if (-not $targets) {
  Write-Host "NOT RUNNING: no process matching '$ProcessName'" -ForegroundColor Yellow
  Write-Host "Start it through the proxy launcher first, then re-run this script." -ForegroundColor Gray
  exit 2
}

$ids = $targets.Id
$targets | Select-Object ProcessName, Id, @{N = 'CPU(s)'; E = { [math]::Round($_.CPU, 1) } } |
  Format-Table -AutoSize | Out-String | Write-Host

$viaProxy = @(Get-NetTCPConnection -ErrorAction SilentlyContinue |
  Where-Object { $ids -contains $_.OwningProcess -and $_.RemotePort -eq $Port })
$direct = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
  Where-Object { $ids -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })

Write-Host ("connections to 127.0.0.1:{0} : {1}" -f $Port, $viaProxy.Count)
if ($viaProxy.Count -gt 0) {
  $viaProxy | Select-Object -First 8 LocalPort, RemoteAddress, RemotePort, State |
    Format-Table -AutoSize | Out-String | Write-Host
}

Write-Host ("direct external connections : {0}" -f $direct.Count)
if ($direct.Count -gt 0) {
  $direct | Select-Object -First 8 RemoteAddress, RemotePort, State |
    Format-Table -AutoSize | Out-String | Write-Host
}

$logVerdict = "no log supplied"
if ($LogPath -and (Test-Path -LiteralPath $LogPath)) {
  $tailLines = Get-Content -LiteralPath $LogPath -Tail $Tail -ErrorAction SilentlyContinue
  $timeouts  = @($tailLines | Select-String -Pattern 'i/o timeout|context deadline exceeded|dial tcp' -ErrorAction SilentlyContinue)
  $capacity  = @($tailLines | Select-String -Pattern 'No capacity available|high traffic' -ErrorAction SilentlyContinue)
  $authFail  = @($tailLines | Select-String -Pattern 'invalid_grant|oauth2:' -ErrorAction SilentlyContinue)
  Write-Host ("log: timeout={0}  capacity503={1}  authFail={2}  (last {3} lines)" -f $timeouts.Count, $capacity.Count, $authFail.Count, $Tail)
  if ($timeouts.Count -gt 0) {
    $logVerdict = "TIMEOUT - the process is still dialing out directly"
  } elseif ($authFail.Count -gt 0 -and $viaProxy.Count -eq 0) {
    $logVerdict = "AUTH FAIL - token expired, sign in again"
  } elseif ($capacity.Count -gt 0) {
    $logVerdict = "CAPACITY - proxy is working, the server has no capacity (account tier / peak hour)"
  } else {
    $logVerdict = "clean - no timeout in recent log"
  }
}

Write-Host ""
$pass = ($viaProxy.Count -gt 0) -and ($direct.Count -eq 0) -and ($logVerdict -notmatch 'TIMEOUT')
if ($pass) {
  Write-Host "PASS - traffic is going through the proxy ($logVerdict)" -ForegroundColor Green
  exit 0
} elseif ($viaProxy.Count -eq 0) {
  Write-Host "FAIL - no connection to the proxy port ($logVerdict)" -ForegroundColor Red
  Write-Host "  next step: raise the injection level (env vars -> --proxy-server -> process hook)" -ForegroundColor Gray
  exit 1
} else {
  Write-Host "PARTIAL - connected to proxy but other signals look wrong ($logVerdict)" -ForegroundColor Yellow
  exit 1
}
