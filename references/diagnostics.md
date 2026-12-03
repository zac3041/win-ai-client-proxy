# Diagnostics reference

## Log locations

| Client | Path |
| --- | --- |
| Antigravity | `%APPDATA%\Antigravity\logs\language_server.log`, `%APPDATA%\Antigravity\logs\main.log` |
| Codex CLI | `%USERPROFILE%\.codex\` (session logs, per-run) |
| Claude Code | `%USERPROFILE%\.claude\` |
| Cursor / VS Code | Output panel, or `%APPDATA%\Code\logs\` |

## Error keyword table

Read the last 100-200 lines and classify. One keyword decides the whole diagnosis; do not guess from the UI.

| Keyword in log | Meaning | Action |
| --- | --- | --- |
| `dial tcp <ip>:443: i/o timeout` | Process dials out directly, proxy not applied | Raise injection level |
| `context deadline exceeded` | Same as above, or MTU / unstable node | Raise injection level, switch node |
| `HTTP 503 ... No capacity available for model X` | Proxy works; server has no capacity for that model | Peak hour / account tier problem, not networking |
| `high traffic right now` | Human-readable form of the same 503 | Wait 15-30 min or upgrade plan |
| `oauth2: invalid_grant` | Token expired or revoked | Sign out and sign in again |
| `reason=ineligible` + `SetUserTier ""` | Account failed eligibility (region / account type / age) | Fix account, not networking |
| `status=OK`, `attempt N failed` repeating | Retry backoff loop, process alive | Stop it; do not wait out all attempts |
| Log timestamp frozen for minutes, no `attempt`, CPU flat | Genuine hang | Restart the client |

## Liveness check (is it working or stuck)

```powershell
$log = "$env:APPDATA\Antigravity\logs\language_server.log"
(Get-Item $log).LastWriteTime        # advancing = alive
Get-Process language_server | Select-Object CPU   # increasing = alive
Get-Content $log -Tail 12                       # look for attempt / success
```

Alive + `attempt N failed (503)` means "queued, not broken". Alive + no new lines for several minutes means "waiting on something that will not come".

## Why not TUN

TUN / virtual-adapter mode hijacks the default route for every process on the machine. It works, but it also routes LAN traffic, NAS shares, `git`, `pip`, and local services through the tunnel unless the rules are carefully filtered - which is exactly the collateral damage this skill exists to avoid. Treat it as out of scope: if levels 1-4 all fail, the cause is almost always a wrong parameter, a client that was not fully restarted, or a dead proxy port. Check those first.

To confirm the machine is currently in the state this skill assumes (no tunnel adapter holding the default route):

```powershell
Get-NetAdapter | Where-Object { $_.InterfaceDescription -match 'Tunnel|Wintun|Meta' }
Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Select-Object ifIndex, NextHop, RouteMetric
```

A `NextHop` of `198.18.x.x` / `198.19.x.x` means some TUN adapter owns the default route. If the client works only in that state, the fix is to find which injection level it is missing - not to keep the tunnel on.

## Why "system proxy" is often not enough

- Windows system proxy is a registry setting read by WinINET / Chromium. Go and Rust programs do not read it unless they explicitly call the OS API.
- Env vars (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`) are read by Go `net/http` default transport, Rust `reqwest`, and many Node libraries - but not by transports constructed with an explicit proxy config.
- Chromium `--proxy-server` is read by Electron and, in some products, forwarded to the backend service. That forwarding is product-specific; verify with the connection table instead of assuming.
