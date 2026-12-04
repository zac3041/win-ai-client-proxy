# Client recipe book

Each entry: how to inject, why, how to verify, known pitfalls.

## Antigravity (Google Antigravity App / IDE)

- **Inject**: env vars **and** the flag, both delivered by a wrapper `.cmd`. The wrapper `set`s `HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY` before `start "" "<exe>" --proxy-server="http://127.0.0.1:<port>" --proxy-bypass-list="..."`.
- **The flag alone is not enough** (Antigravity 2.38, Windows 11). Controlled comparison on the same machine, same port, only the launch path differing:

| Launch path | main process has `--proxy-server` | `language_server` ESTABLISHED to 7890 | `language_server` direct to Google |
| --- | --- | --- | --- |
| desktop shortcut -> exe with flags | **yes** | **0** | **3 (SYN_SENT to 172.217.x.4:443)** |
| desktop shortcut -> wrapper (env + flags) | yes | **10-11** | **0** |

  So the main process parsing the flag proves nothing. The backend only picks up the proxy when the environment variables are inherited from the wrapper process.

- **Why user-level env vars alone fail**: setting them through the registry does not refresh the already-running `explorer.exe`. Anything launched from the desktop afterwards inherits the stale environment and sees no `HTTP_PROXY`. Variables must be exported by the process that spawns the client.
- **Mechanism**: the Electron main process parses the flag (`[RemoteControl] Resolved proxyServerURL` in logs) and hands it to the Go side *in some builds*; the env vars are the reliable channel.
- **Verify**: `Get-NetTCPConnection -OwningProcess <language_server pid>` - requires Established to `127.0.0.1:<port>` and zero connections to external IPs. Do not accept "the main process has the flag" as evidence.
- **Pitfalls**: launching from Start Menu, taskbar, tray, or an auto-update relaunch drops everything and silently reverts to direct dialing. A shortcut can carry arguments but cannot export environment variables, so it must target the wrapper, never the exe.
- **Logs**: `%APPDATA%\Antigravity\logs\language_server.log`, `...\main.log`. Direct dialing shows as `Post "https://play.googleapis.com/log": dial tcp 172.217.x.4:443: i/o timeout`.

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
