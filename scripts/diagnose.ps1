#Requires -Version 5.1
<#
.SYNOPSIS
  Probe the local proxy / TUN / target-process state on Windows.
.PARAMETER Port
  Local HTTP proxy port to check (default 7890).
.PARAMETER TargetProcess
  Process name to inspect (e.g. language_server, codex, claude). Wildcards allowed.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File diagnose.ps1 -Port 7890
#>
param(
  [int]$Port = 7890,
  [string]$TargetProcess = ""
)

function Section([string]$Title) {
  Write-Host ""
  Write-Host "=== $Title ===" -ForegroundColor Cyan
}

Section "Proxy client processes"
$clients = Get-Process -ErrorAction SilentlyContinue |
  Where-Object { $_.ProcessName -match 'clash|verge|mihomo|sing-box|v2ray|xray|hysteria|nekoray|flclash|shadowrocket' }
if ($clients) {
  $clients | Select-Object ProcessName, Id | Format-Table -AutoSize | Out-String | Write-Host
} else {
  Write-Host "none found" -ForegroundColor Yellow
}

Section "Listening on port $Port"
$listen = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
  Where-Object { $_.LocalPort -eq $Port }
if ($listen) {
  $listen | Select-Object LocalAddress, LocalPort, OwningProcess | Format-Table -AutoSize | Out-String | Write-Host
  foreach ($l in $listen) {
    $p = Get-Process -Id $l.OwningProcess -ErrorAction SilentlyContinue
    if ($p) { Write-Host ("  owner: {0} (pid {1})" -f $p.ProcessName, $p.Id) }
  }
} else {
  Write-Host "NOT LISTENING - proxy is down or uses another port" -ForegroundColor Red
}

Section "Windows system proxy (HKCU)"
$reg = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
Write-Host ("  ProxyEnable : {0}" -f $reg.ProxyEnable)
Write-Host ("  ProxyServer : {0}" -f $reg.ProxyServer)
Write-Host ("  ProxyOverride: {0}" -f $reg.ProxyOverride)

Section "Virtual adapters (TUN hint)"
$tun = Get-NetAdapter -ErrorAction SilentlyContinue |
  Where-Object { $_.InterfaceDescription -match 'Tunnel|Wintun|TAP-Windows|WireGuard|Meta' -or $_.Name -match 'mihomo|clash|sing-box|tun' }
if ($tun) {
  $tun | Select-Object Name, InterfaceDescription, Status, LinkSpeed | Format-Table -AutoSize | Out-String | Write-Host
} else {
  Write-Host "no TUN adapter - TUN is off" -ForegroundColor Green
}

Section "Default route (who owns the internet)"
$routes = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue
if ($routes) {
  $routes | Select-Object ifIndex, NextHop, RouteMetric | Format-Table -AutoSize | Out-String | Write-Host
  $tunRoute = $routes | Where-Object { $_.NextHop -match '^198\.(18|19)\.' }
  if ($tunRoute) {
    Write-Host "  TUN is hijacking the default route (fake-ip gateway)" -ForegroundColor Yellow
  } else {
    Write-Host "  default route is the physical NIC" -ForegroundColor Green
  }
}

Section "Target processes"
if ($TargetProcess) {
  $targets = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like $TargetProcess }
} else {
  $targets = Get-Process -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessName -match 'antigravity|language_server|codex|claude|cursor|windsurf' }
}
if ($targets) {
  $targets | Select-Object ProcessName, Id, @{N='CPU(s)';E={[math]::Round($_.CPU,1)}} | Format-Table -AutoSize | Out-String | Write-Host
  $ids = $targets.Id
  $viaProxy = @(Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess -and $_.RemotePort -eq $Port })
  $direct  = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
  Write-Host ("  connections to proxy port {0} : {1}" -f $Port, $viaProxy.Count)
  Write-Host ("  direct external connections    : {0}" -f $direct.Count)
  if ($viaProxy.Count -gt 0 -and $direct.Count -eq 0) {
    Write-Host "  VERDICT: this process is going through the proxy" -ForegroundColor Green
  } elseif ($viaProxy.Count -eq 0 -and $direct.Count -gt 0) {
    Write-Host "  VERDICT: this process is NOT using the proxy (it dials out directly)" -ForegroundColor Red
  } else {
    Write-Host "  VERDICT: inconclusive - trigger a request, then re-run" -ForegroundColor Yellow
  }
} else {
  Write-Host "target process not running (pass -TargetProcess <name>)" -ForegroundColor Yellow
}

Section "Reachability: proxy vs direct"
$hosts = @(
  'https://accounts.google.com/',
  'https://generativelanguage.googleapis.com/',
  'https://daily-cloudcode-pa.googleapis.com/',
  'https://api.openai.com/v1/models'
)
foreach ($h in $hosts) {
  $proxyCode  = & curl.exe -s -o NUL -w "%{http_code}" -x ("http://127.0.0.1:" + $Port) --max-time 10 $h
  $directCode = & curl.exe -s -o NUL -w "%{http_code}" --noproxy '*' --max-time 6 $h
  Write-Host ("  {0,-48} proxy={1,-5} direct={2}" -f $h, $proxyCode, $directCode)
}
Write-Host ""
Write-Host "000 = connection failed, any other code = reachable" -ForegroundColor DarkGray
