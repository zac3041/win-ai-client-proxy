---
name: win-ai-client-proxy
description: 在 Windows 上让 Electron + 独立后端进程架构的 AI 客户端（Antigravity、Gemini CLI、Codex CLI、VS Code/Cursor 里的 AI 扩展、Claude Code 等）走本地 HTTP 代理，而不必开启 TUN 全局接管。当用户报告「必须开 TUN 才能用」「关掉代理就报 timeout / i-o timeout」「客户端提示 Model unavailable、503、连不上服务器」「开了 TUN 但本地内网、浏览器、git、pip 变慢」时使用本技能，完成代理端口探测、注入层级选择、启动器与桌面快捷方式生成、以及链路是否真正走代理的验证。
---

# Windows AI 客户端代理注入

## 核心原理

这类客户端普遍是两层架构：**Electron/UI 层** + **独立后端进程**（Go、Rust 或 Node 写的语言服务）。真正发模型请求的是后端进程，而它经常不读系统代理设置。

注入层级由弱到强，按客户端实现选最低有效的一层：

| 层级 | 手段 | 谁吃这一层 | 代价 |
| --- | --- | --- | --- |
| 1 | Windows 系统代理（注册表 Internet Settings） | 浏览器、Electron/Chromium 外壳 | 几乎为零，但后端进程常忽略 |
| 2 | 环境变量 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` | 用标准库（Go net/http、Rust reqwest、Node 部分库）的进程 | 零，但要求变量被**目标进程继承**，全局设置往往不生效 |
| 3 | 启动参数 `--proxy-server` + `--proxy-bypass-list` | Chromium 系外壳 | 零，但可能只作用于外壳、不下发给后端 |
| 4 | 进程级 hook（Proxifier / ProxyCap） | 任何进程都拦得住，按 exe 名字匹配 | 需装第三方商业软件 |

**结论**：2 和 3 常常要一起用，不要二选一。实测 Antigravity 2.38：只传 `--proxy-server` 时主进程命令行了有参数、后端却仍在直连（0 条代理连接 / 3 条直连 SYN_SENT）；把环境变量和参数一起通过包装脚本注入后才变成 11 条代理连接 / 0 条直连。

**环境变量必须来自「包裹进程」，不能只设在系统级**：Windows 用户级环境变量改了之后，已经在运行的 `explorer.exe` 不会刷新，从桌面/开始菜单启动的新进程继承不到。所以变量要由 `.cmd` 包装脚本在执行 `start` 之前 `set`，子进程才能继承。

**快捷方式只能携带参数，不能导出环境变量**。因此快捷方式必须指向包装脚本，不能直接指向 exe。这一点是最容易出错的地方（详见 `references/clients.md` 的实测对照表）。

**本技能不采用 TUN / 虚拟网卡模式**。理由：它靠改全局默认路由来接管流量，代价是本地内网、NAS、git、pip、局域网服务一起被拖进去，且与用户「只想让这个客户端走代理、其余一切照旧」的诉求相冲突。若 1~4 全部失败，先怀疑参数写错、客户端没有完全退出重开、或代理端口本身不通——按 `references/diagnostics.md` 的连接表逐项排查，不要改用 TUN 掩盖问题。

## 执行流程

1. **探测现状**（必做，先看清再动手）

```powershell
powershell -ExecutionPolicy Bypass -File scripts/diagnose.ps1 -Port 7890
```

输出包括：代理客户端进程、监听端口、系统代理注册表、是否存在 TUN 虚拟网卡、默认路由是否被 TUN 接管、目标进程、目标进程的连接表、以及代理/直连双向连通性对比。

2. **选定注入层级**：按 `references/clients.md` 里对应客户端的条目决定，不要凭猜测。已知结论：

- Antigravity：**环境变量 + `--proxy-server` 同时给**。单独给参数会出现在「主进程有参数、后端仍直连」的假通状态；单独给系统级环境变量也不行（explorer.exe 不刷新，子进程继承不到）。必须由包装脚本同时导出变量并传参
- Codex CLI：**环境变量即可**（Rust reqwest 默认读 `HTTP_PROXY/HTTPS_PROXY`）
- VS Code / Cursor 扩展：`"http.proxy"` 设置 + 用户级环境变量，然后完全退出编辑器再启动
- Claude Code CLI：环境变量 `HTTPS_PROXY`（Node 侧读取）

3. **生成启动器**（层级 2/3 时）

```powershell
powershell -ExecutionPolicy Bypass -File scripts/make-launcher.ps1 `
  -ExePath "C:\Users\<you>\AppData\Local\Programs\Antigravity\Antigravity.exe" `
  -Port 7890 -Name "Antigravity 代理启动"
```

产出：一个 `.cmd` 包装脚本（写两份：exe 旁 + `%LOCALAPPDATA%\win-ai-client-proxy\` 稳定副本）+ 一个桌面快捷方式。**快捷方式指向 wrapper，不指向 exe**——它需要 wrapper 导出的环境变量。

4. **验证链路**（唯一可信判据，不看界面）

```powershell
powershell -ExecutionPolicy Bypass -File scripts/verify-proxy.ps1 -ProcessName language_server -Port 7890
```

通过条件必须同时满足：

- 目标进程到 `127.0.0.1:<Port>` 存在 ESTABLISHED 连接（数量 > 0）
- 目标进程到外网 IP 无直连 ESTABLISHED 连接
- 日志中不再出现 `dial tcp ... i/o timeout` 或 `context deadline exceeded`

5. **失败则升级层级**：2 → 3 → 4，每次升级后重跑第 4 步验证。不要升级到 TUN。

## 状态判读（区分「卡死 / 在重试 / 网络挂」）

- 日志文件 `LastWriteTime` 仍在推进 + 进程 CPU 累计增长 → 进程活着
- 日志出现 `attempt N failed (HTTP 503) ... No capacity` → 代理已通，是服务端容量或账号额度排队，与代理无关
- 日志出现 `dial tcp <ip>:443: i/o timeout`、`context deadline exceeded` → 根本没走代理
- 日志出现 `oauth2: invalid_grant` → 登录态失效，需重新登录
- 日志数分钟不动、无 attempt、CPU 不涨 → 真死锁

完整关键字表见 `references/diagnostics.md`。

## 更新后自愈

客户端自动更新是这套方案最常见的失效点，而且往往是**两个后果同时出现**：更新程序终结旧实例、以 `--updated` 重新拉起一个不带任何参数的新进程（于是直连），同时重建安装目录、把放在 exe 旁边的 `.cmd` 删掉（于是桌面快捷方式指向空文件）。

分两层处理：

- `make-launcher.ps1` 把启动器写两份：exe 旁边一份（方便），以及 `%LOCALAPPDATA%\win-ai-client-proxy\` 下的**稳定副本**，安装目录被重建也不会丢
- `repair-launcher.ps1` 负责自检自愈：检查稳定副本、exe 旁副本、桌面快捷方式、以及**运行中实例的命令行是否带 `--proxy-server`**，缺什么补什么

```powershell
powershell -ExecutionPolicy Bypass -File scripts/repair-launcher.ps1 `
  -ExePath "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe" -Restart
```

参数：

- 不加 `-Restart`：只诊断，实例丢了参数时以退出码 `3` 结束，不擅自杀进程
- `-BackendProcess language_server`：额外用连接表判定，比只看命令行更硬
- `-InstallAutostart` / `-UninstallAutostart`：在启动文件夹放/删一条，每次登录自检

退出码：`0` 健康，`3` 需要重启但未重启，`4` 客户端未登录（无法判定，不重启），`1` 无法修复。

**绝不要强杀正在加载或刷新登录态的客户端。** Electron 客户端在 OAuth 令牌轮换的瞬间被 `Stop-Process -Force` 打断，新令牌来不及落盘，旧令牌即被作废，表现为此后每个请求都报 `oauth2: "invalid_grant" "Bad Request"`，用户被静默登出，且凭据条目（Windows 凭据管理器 `gemini:antigravity`）变成死条目。所以脚本的重启路径是：先 `CloseMainWindow()` 优雅关闭并等待最多 15 秒，只有仍存活才强杀。手工操作时也应先关窗口，不要直接 kill 进程。

判定的第三个陷阱：**未登录时后端没有任何 API 请求，连接数天然为 0**。此时不能判成"没走代理"并去重启，脚本会先读日志，若出现 `not logged into` / `invalid_grant` 就报"未登录"并以退出码 `4` 结束，不动进程。

判定"运行中实例"时会排除 `--type=`（渲染、GPU、工具进程）和 `--import=`（sidecar loader 包装进程），只要**主进程里有一个**带 `--proxy-server` 就算通过——Electron 会把代理配置下发给子进程，逐个要求反而全是误报。

## 交付约束

- 不给用户装来路不明的「改验证流程」型扩展；本技能只做网络层注入
- 不修改全局系统代理，不启用 TUN / 虚拟网卡；这两项属于用户环境里已有的状态，本技能只读取、只诊断，不代为开启
- 每次改动后必须用连接表验证，不以「界面看起来正常」作为结论
- 若客户端有自动更新，交付时就把 `repair-launcher.ps1` 一起交给用户，并说明更新后跑一次 `-Restart` 即可恢复

## 参考资源

- `references/clients.md`：各客户端的具体注入参数、已知坑、验证命令
- `references/diagnostics.md`：错误关键字判读表、为什么系统代理常常无效、日志路径索引
