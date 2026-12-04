# Client recipe book

Each entry: how to inject, why, how to verify, known pitfalls.

## Antigravity (Google Antigravity App / IDE)

- **Inject**: `--proxy-server="http://127.0.0.1:<port>"` + `--proxy-bypass-list="127.0.0.1;localhost;192.168.*;10.*;172.16.*;*.local"` on the exe.
- **Why not env vars**: the model requests are issued by `language_server.exe` (Go, custom transport). Verified on Windows 10/11: with only `HTTP_PROXY`/`HTTPS_PROXY` set user-wide and app restarted, `language_server` had **0** connections to the proxy port and logged `dial tcp <google-ip>:443: i/o timeout`. With `--proxy-server`, the same build produced 7-8 ESTABLISHED connections to `127.0.0.1:7890`, 0 direct.
- **Mechanism**: the Electron main process parses the flag (`[RemoteControl] Resolved proxyServerURL` appears in logs) and hands the URL down to the Go side.
- **Verify**: `Get-NetTCPConnection | Where-Object { RemotePort -eq 7890 }` while `language_server.exe` runs; count must be > 0.
- **Pitfalls**: launching from Start Menu, taskbar, tray, or auto-update relaunch drops the flag and silently reverts to direct dialing. Always launch via the wrapper `.cmd` or the shortcut that carries the arguments.
- **Logs**: `%APPDATA%\Antigravity\logs\language_server.log`, `...\main.log`.

### Observed auto-update incident (Antigravity 2.38.0, Windows)

Symptom reported by the user: dialog **"Error Loading Models"**

```
Get "https://www.googleapis.com/oauth2/v2/userinfo": Post "https://oauth2.googleapis.com/token":
dial tcp 74.125.204.95:443: connectex: A connection attempt failed because the connected
party did not properly respond ... or established connection failed ...
```

Diagnosis from the machine, not from the UI:

| Evidence | Value |
| --- | --- |
| main process command line | `Antigravity.exe --updated` - no `--proxy-server` |
| `language_server.exe` command line | no proxy flags at all |
| connections to `127.0.0.1:7890` | 0 |
| `launch-antigravity-proxy.cmd` in the install dir | **deleted** by the updater (install dir was rebuilt) |
| desktop shortcut | still present, but pointed at the deleted file |

So the update broke the setup twice over: the live process went direct, and the launcher it should have been started from no longer existed. Fix: `repair-launcher.ps1 -Restart` (rebuilds the launcher in both the install dir and the stable LOCALAPPDATA store, repairs the shortcut, then relaunches). Verified afterwards: 12 ESTABLISHED connections to 7890, 0 direct.

Lesson for future sessions: when a Chromium-based client suddenly dials Google IPs directly, check the main process command line **before** touching any proxy setting.

## Codex CLI (OpenAI, Rust binary)

- **Inject**: environment variables only. Rust `reqwest` reads `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` by default.
- **Verify**: run `codex` and check `Get-NetTCPConnection` for its process against the proxy port; or simply confirm a prompt completes.
- **Pitfall**: no `--proxy-server` flag exists; do not pass Chromium arguments. If a corp CA is used, also set `SSL_CERT_FILE`.

## VS Code / Cursor / Windsurf extension hosts

- **Inject**: two layers together.
  1. `settings.json`: `"http.proxy": "http://127.0.0.1:<port>"`, `"http.proxyStrictSSL": false` (only if a MITM CA is in play).
  2. User-level `HTTP_PROXY` / `HTTPS_PROXY`, then **fully quit** (tray icon too) and relaunch - extension hosts only inherit at spawn.
- **Verify**: check connections of `Code.exe` / `Cursor.exe` helper processes; extension-spawned Node processes separately.
- **Pitfall**: quota/entitlement errors can look like proxy errors. Read the output panel for the real status code.

## Claude Code (`claude` CLI, Node)

- **Inject**: `HTTPS_PROXY` / `HTTP_PROXY` in the shell before launching; `ALL_PROXY` as fallback.
- **Verify**: connection table on the node process, or `NODE_DEBUG=http` for the first run.

## Gemini CLI (`gemini` CLI)

- **Inject**: env vars first; if the client uses a vendored HTTP stack that ignores them, fall back to a process-level hook (Proxifier).

## Generic decision rule

| Client trait | Start at level |
| --- | --- |
| Rust/Node CLI using standard HTTP libs | 2 (env vars) |
| Electron app whose backend is a separate Go/Rust service | 3 (`--proxy-server`) |
| Client ignores both | 4 (Proxifier / ProxyCap, match exe names) |

TUN is not a level in this skill. If 1-4 all fail, re-check the port, the parameter spelling, and whether the client was fully restarted before reach for a tunnel adapter.
