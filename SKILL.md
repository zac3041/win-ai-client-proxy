---
name: win-ai-client-proxy
description: Make Windows AI clients that follow the Electron-shell + separate-backend-process pattern (Antigravity, Gemini CLI, Codex CLI, Claude Code, AI extensions inside VS Code or Cursor) reach the internet through a local HTTP proxy instead of a global TUN adapter. Use when the user says they "have to turn on TUN for it to work", that turning the proxy off gives timeout or "i/o timeout", that the client shows "Model unavailable", 503, or "cannot connect to server", or that TUN works but LAN shares, the browser, git and pip got slow. Covers proxy port discovery, injection-level selection, launcher and desktop shortcut generation, and verification that traffic actually goes through the proxy.
---

# Windows AI client proxy injection

## Why this works the way it does

These clients are two layers: an **Electron/UI shell** plus a **separate backend process** (the language service, written in Go, Rust or Node). The backend is what actually talks to the model API, and it frequently ignores the Windows system proxy.

Inject at the lowest level that works for the client at hand:

| Level | Mechanism | Who honours it | Cost |
| --- | --- | --- | --- |
| 1 | Windows system proxy (registry `Internet Settings`) | Browsers, the Electron/Chromium shell | Near zero, but the backend often ignores it |
| 2 | `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` env vars | Processes using standard HTTP libs (Go `net/http`, Rust `reqwest`, most Node clients) | Zero, but the vars must be **inherited**; machine-level settings often are not |
| 3 | Launch args `--proxy-server` + `--proxy-bypass-list` | Chromium-based shells | Zero, but may stop at the shell and never reach the backend |
| 4 | Process-level hook (Proxifier / ProxyCap) | Anything, matched by exe name | Requires third-party paid software |

Use 2 and 3 **together** rather than choosing one. Measured on Antigravity 2.38: with only `--proxy-server`, the main process showed the flag while the backend kept dialing out (0 proxy connections, 3 direct SYN_SENT); the same flags plus env vars exported by a wrapper produced 11 proxy connections and 0 direct.

**Env vars must come from the wrapping process, not from system settings.** On Windows, changing user-level environment variables does not refresh the already-running `explorer.exe`, so anything launched from the desktop afterwards inherits the stale environment. Export the vars inside a `.cmd` wrapper before `start`.

**A shortcut can carry arguments but cannot export environment variables.** It must therefore point at the wrapper, never at the exe. This is the single most common way a correct-looking setup silently fails.

**This skill does not use TUN or virtual-adapter mode.** TUN takes over the default route for the whole machine, which drags LAN shares, NAS, `git`, `pip` and local services into the tunnel - the exact opposite of "only this one client should use the proxy". If levels 1-4 all fail, suspect a wrong flag, a client that was not fully quit and restarted, or a dead proxy port. Walk the connection tables in `references/diagnostics.md` before reaching for a tunnel adapter.

## Quick start (one command)

For the common case you do not need the manual steps below - `setup.ps1` auto-detects the installed client, builds the wrapper, and points a shortcut at it:

```powershell
powershell -ExecutionPolicy Bypass -File setup.ps1                      # auto-detect
powershell -ExecutionPolicy Bypass -File setup.ps1 -ExePath "C:\Apps\Cursor\Cursor.exe" -Port 7890 -Autostart
powershell -ExecutionPolicy Bypass -File uninstall.ps1 -ExePath "C:\Apps\Cursor\Cursor.exe"
```

It writes nothing outside `%LOCALAPPDATA%\win-ai-client-proxy\`, the desktop, and the optional Startup entry - no service, no adapter, no registry edit. Use the manual procedure below when the client is unknown or auto-detection is wrong.

## Procedure

1. **Observe before touching anything**

```powershell
powershell -ExecutionPolicy Bypass -File scripts/diagnose.ps1 -Port 7890
```

Reports: proxy client processes, listening port, system proxy registry values, whether a TUN adapter exists, whether it owns the default route, the target process, the target process's connection table, and a proxy-vs-direct reachability comparison.

2. **Pick the injection level** from the matching entry in `references/clients.md`; do not guess. Known results:

- **Antigravity**: needs env vars **and** the flag. The flag alone produces a false-positive state where the main process carries `--proxy-server` while the backend still dials out; system-level env vars alone fail too, because `explorer.exe` never refreshes. A wrapper that exports both is what works.
- **Codex CLI**: env vars are enough (Rust `reqwest` reads `HTTP_PROXY` / `HTTPS_PROXY` by default).
- **VS Code / Cursor extensions**: the `"http.proxy"` setting plus user-level env vars, then quit the editor completely and relaunch.
- **Claude Code CLI**: `HTTPS_PROXY` env var (read on the Node side).

3. **Generate a launcher** (levels 2 and 3)

```powershell
powershell -ExecutionPolicy Bypass -File scripts/make-launcher.ps1 `
  -ExePath "$env:LOCALAPPDATA\Programs\Antigravity\Antigravity.exe" `
  -Port 7890 -Name "Antigravity (proxy)"
```

Produces a `.cmd` wrapper written twice (next to the exe, plus a stable copy under `%LOCALAPPDATA%\win-ai-client-proxy\`) and a desktop shortcut that **targets the wrapper**, not the exe - the shortcut needs the wrapper's exported env vars. `-Mode EnvOnly` drops the Chromium flags for CLI clients.

4. **Verify the path** - the connection table, never the UI

```powershell
powershell -ExecutionPolicy Bypass -File scripts/verify-proxy.ps1 -ProcessName language_server -Port 7890
```

All three must hold:

- at least one ESTABLISHED connection from the target process to `127.0.0.1:<Port>`
- no ESTABLISHED connection from that process to an external IP
- no `dial tcp ... i/o timeout` or `context deadline exceeded` in the log

Exit codes: `0` pass, `1` fail, `2` process not running.

5. **Escalate only when step 4 fails**: 2 → 3 → 4, re-verifying each time. Do not escalate to TUN.

## Reading the state (stuck / retrying / actually broken)

- Log `LastWriteTime` advancing and process CPU climbing → the process is alive.
- `attempt N failed (HTTP 503) ... No capacity` → the proxy works; the server has no capacity or the account quota is queueing. Unrelated to networking.
- `dial tcp <ip>:443: i/o timeout`, `context deadline exceeded` → traffic is not going through the proxy at all.
- `oauth2: invalid_grant` → session expired, sign in again.
- Log frozen for minutes, no `attempt` lines, flat CPU → genuinely wedged; restart the client.

Full keyword table in `references/diagnostics.md`.

## Surviving auto-updates

Client auto-updates are the most common way this setup breaks, and usually **two failures land at once**: the updater terminates the old instance and relaunches with `--updated` and no inherited arguments (so it goes direct), while also rebuilding the install directory and deleting the `.cmd` that sat next to the exe (so the desktop shortcut points at nothing).

Handle it in two layers:

- `make-launcher.ps1` writes the launcher twice: next to the exe (convenience) and into a **stable copy** under `%LOCALAPPDATA%\win-ai-client-proxy\`, which an install-directory rebuild does not touch.
- `repair-launcher.ps1` checks and repairs: stable copy, exe-dir copy, desktop shortcut, and **whether the running instance's command line actually carries `--proxy-server`**. That last check is the one that matters - every file on disk can be correct while the live process silently ignores the proxy.

```powershell
powershell -ExecutionPolicy Bypass -File scripts/repair-launcher.ps1 `
  -ExePath "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe" -Restart
```

Flags:

- without `-Restart`: diagnose only; exits `3` when the instance lost its proxy and never kills anything on its own
- `-BackendProcess language_server`: also judge by connection table, which is stronger evidence than the command line
- `-InstallAutostart` / `-UninstallAutostart`: add or remove a Startup-folder entry so the check runs at every logon

Exit codes: `0` healthy, `3` restart needed but not performed, `4` client is not signed in (cannot be judged, no restart), `1` unrepairable.

**Never force-kill a client that is loading or refreshing its login state.** If an Electron client is killed with `Stop-Process -Force` mid OAuth token rotation, the rotated token never reaches disk and the old one is revoked - every later request then fails with `oauth2: "invalid_grant" "Bad Request"`, the user is silently signed out, and the credential entry (Windows Credential Manager `gemini:antigravity`) becomes dead. The restart path therefore calls `CloseMainWindow()` first, waits up to 15 seconds, and only force-kills what survives. Do the same by hand: close the window, do not kill the process.

A third trap when judging: **an unauthenticated backend makes no API calls, so its connection count is naturally 0.** Do not call that "not using the proxy" and restart it. The script reads the log first; on `not logged into` / `invalid_grant` it reports "not signed in" and exits `4` without touching the process.

When identifying the running instance, helper processes are excluded: `--type=` (renderer, GPU, utility) and `--import=` (sidecar loader wrappers). **One** main process carrying the flag is enough - Electron forwards proxy configuration to its children, so demanding the flag on every process produces false alarms.

## Ground rules

- Never install "verification bypass" extensions for the user; this skill only touches the network layer.
- Do not modify the global system proxy and do not enable TUN or a virtual adapter. Those are pre-existing states to read and report on, not to switch on.
- Verify with the connection table after every change. "The UI looks fine" is not evidence.
- Warn that client auto-updates may reset the launch entry. Ship `repair-launcher.ps1` alongside the launcher and tell the user that a single `-Restart` run recovers after an update.

## References

- `references/clients.md` - per-client flags, known pitfalls, verification commands
- `references/diagnostics.md` - keyword-to-cause table, why the system proxy is often ignored, log paths
