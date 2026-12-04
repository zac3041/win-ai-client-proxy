# win-ai-client-proxy

> 让 Windows 上的 AI 客户端走本地 HTTP 代理，而不必开 TUN。
> Make Windows AI clients use a local HTTP proxy instead of hijacking your whole network with TUN.

一个 Agent Skill（Claude Skill / Codex Skill 格式），包含诊断、启动器生成、链路验证三个 PowerShell 脚本，以及各客户端的注入配方。

---

## 它解决什么问题

很多桌面 AI 客户端是两层结构：**Electron 界面 + 独立后端进程**（Go / Rust / Node 写的语言服务）。真正发模型请求的是后端进程，而它经常：

- 不读 Windows 系统代理（注册表里那个）
- 不读 `HTTP_PROXY` / `HTTPS_PROXY` 环境变量（自建 transport，绕过了标准库默认行为）

结果就是：浏览器能用、客户端一直报 `i/o timeout`、`Model unavailable`、`agent terminated`。于是大家去开 TUN —— 全局接管网卡，本地内网、NAS、git、pip 一起被拖慢。

这个技能做的事，是把"全局接管"换成"只让这个进程走代理"。

## 原理（注入层级，由弱到强）

| 层级 | 手段 | 谁吃这一层 |
| --- | --- | --- |
| 1 | Windows 系统代理 | 浏览器、Electron 外壳 |
| 2 | `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` | Go net/http、Rust reqwest、多数 Node 库 |
| 3 | `--proxy-server` + `--proxy-bypass-list` | Chromium 系，但可能只作用于外壳、不下发给后端 |
| 4 | 进程级 hook（Proxifier / ProxyCap） | 什么都不读的进程 |

**先试 2 和 3，任一成功就不需要第 4 层，更不需要 TUN。**

但别把 2 和 3 当二选一。实测 Antigravity 2.38 出现过一个能骗过所有检查的假通状态：

| 启动方式 | 主进程有 `--proxy-server` | 后端连到代理 | 后端直连 Google |
| --- | --- | --- | --- |
| 快捷方式直指 exe（带参数） | 是 | **0** | **3（SYN_SENT）** |
| 快捷方式指向包装脚本（变量 + 参数） | 是 | **11** | **0** |

主进程有参数完全不代表后端走了代理。真正起作用的是包装脚本导出的环境变量被后端进程继承——而 Windows 用户级环境变量改完不会刷新已在运行的 `explorer.exe`，从桌面启动的程序继承到的还是旧环境。快捷方式能带参数、但导不出环境变量，所以**它必须指向包装脚本，不能指向 exe**。

本技能**刻意不提供 TUN / 虚拟网卡模式**：它靠改全局默认路由接管流量，会把内网、NAS、git、pip、局域网服务一起拖进隧道，代价远大于收益。1~4 层都失败时，问题通常是参数写错、客户端没有完全退出重开，或代理端口本身不通——按连接表排查，不要用 TUN 掩盖。

已经实测确认的关键结论：

- **Antigravity**：环境变量完全无效（`language_server.exe` 是 Go + 自建 transport），必须用 `--proxy-server`。加上后 `language_server` 到代理端口稳定 7~8 条 ESTABLISHED、0 条直连。
- **Codex CLI**：Rust reqwest，环境变量即可，不需要任何参数。
- **VS Code / Cursor 扩展**：`http.proxy` 设置 + 用户级环境变量，且必须完全退出重开。

## 安装

把整个目录放进你的 skills 目录：

```
<workspace>/.user_skills/win-ai-client-proxy/
```

Antigravity 用户的用户级目录通常是 `%USERPROFILE%\.gemini\antigravity\user\skills\`；Claude Code / Codex 各自有对应的 skills 目录。只要 `SKILL.md` 在技能目录根部，Agent 就会按 `description` 触发它。

**两种语言版本**：仓库里的 `SKILL.md` 是英文版，`SKILL.zh-CN.md` 是中文版，内容等价。中文环境下使用中文版效果更好——触发关键词（"必须开 TUN 才能用"、"i/o timeout"、"Model unavailable"）以中文原句写进 `description`，命中率更高；英文环境反之。切换方式：

```powershell
# 用中文版
Copy-Item SKILL.zh-CN.md SKILL.md -Force
# 用英文版（仓库默认）
git checkout SKILL.md
```

脚本和两个 `references` 与语言无关，按参数调用即可。

## 文件

```
SKILL.md              英文版技能定义（Agent 读取这个）
SKILL.zh-CN.md         中文版技能定义
scripts/
  diagnose.ps1         现状探测：代理进程、端口、系统代理、TUN、默认路由、目标进程连接表
  make-launcher.ps1    生成 .cmd 包装脚本 + 桌面快捷方式（Chromium / EnvOnly 两种模式）
  repair-launcher.ps1  更新后自愈：补齐启动器、校验快捷方式、检测运行实例是否丢了参数
  verify-proxy.ps1     链路验证：连接数 + 直连数 + 日志关键字，带退出码
references/
  clients.md           各客户端注入参数与已知坑（英文）
  diagnostics.md       错误关键字判读表与日志路径（英文）
```

## 自动更新后的自愈

这是实践中最高频的失败场景。客户端更新完会以 `--updated` 自己拉起一个新进程，**不带任何启动参数**，于是直连；同时更新器还会重建安装目录，把 exe 旁边的 `.cmd` 删掉，桌面快捷方式随之指向空文件。

`make-launcher.ps1` 因此把启动器写两份：

```
%LOCALAPPDATA%\win-ai-client-proxy\launch-<slug>-proxy.cmd   ← 稳定副本，更新不动这里
<安装目录>\launch-<slug>-proxy.cmd                            ← 方便使用，可能被更新抹掉
```

`repair-launcher.ps1` 检查四处并修复能修的：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/repair-launcher.ps1 `
  -ExePath "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe" -Restart
```

| 检查项 | 修法 |
| --- | --- |
| 稳定副本是否存在、端口是否正确 | 调 `make-launcher.ps1` 重建 |
| exe 旁副本是否存在 | 重建（目录不可写则跳过） |
| 桌面快捷方式目标是否有效、是否带 `--proxy-server` | 重建快捷方式 |
| 运行中实例命令行是否带 `--proxy-server` | `-Restart` 时杀掉重启，否则以退出码 `3` 退出 |

附加参数：`-BackendProcess language_server`（改用连接表判定，证据更硬）、`-InstallAutostart`（登录时自检，写入启动文件夹）、`-UninstallAutostart`。退出码 `0` 健康 / `3` 需重启 / `1` 无法修复。

脚本会排除 `--type=` 的子进程和 `--import=` 的 sidecar 包装进程，只有**所有主进程都不带参数**时才算失效——Electron 会把代理配置下发给子进程，逐个要求会误报。

## 用法

### 1. 诊断

```powershell
powershell -ExecutionPolicy Bypass -File scripts/diagnose.ps1 -Port 7890
```

输出：代理客户端进程、监听端口、系统代理、TUN 虚拟网卡是否存在、默认路由归属、目标进程、目标的连接表、代理与直连的连通性对比。

### 2. 生成启动器

```powershell
powershell -ExecutionPolicy Bypass -File scripts/make-launcher.ps1 `
  -ExePath "$env:LOCALAPPDATA\Programs\Antigravity\Antigravity.exe" `
  -Port 7890 -Name "Antigravity 代理启动"
```

- `-Mode Chromium`（默认）：启动器带 `--proxy-server`，适用于 Antigravity 这类
- `-Mode EnvOnly`：只注入环境变量，适用于 Codex CLI 这类

产物：exe 同目录的 `launch-<name>-proxy.cmd`（目录不可写时自动落到桌面）+ 桌面快捷方式（带图标）。

### 3. 验证（唯一可信判据）

```powershell
powershell -ExecutionPolicy Bypass -File scripts/verify-proxy.ps1 -ProcessName language_server -Port 7890
```

通过条件：到代理端口有 ESTABLISHED 连接、无外网直连、日志无 `i/o timeout`。

退出码：`0` 通过，`1` 未通过，`2` 进程未运行。

## 状态判读速查

| 日志关键字 | 含义 |
| --- | --- |
| `dial tcp ...: i/o timeout` | 没走代理（提升注入层级） |
| `503 No capacity available` | 代理已通，服务端容量/额度问题（与网络无关） |
| `oauth2: invalid_grant` | 登录态失效，重新登录 |
| `reason=ineligible` + `SetUserTier ""` | 账号资格不符（地区/账号类型/年龄） |
| 日志时间戳数分钟不动、CPU 不涨 | 真死锁，重启 |

## 已知限制

- 客户端自动更新会重置启动入口（常见是更新器把 exe 旁的包装脚本一起删掉），用 `repair-launcher.ps1 -Restart` 恢复
- 从开始菜单、任务栏、托盘启动会绕开参数，退回直连——这类入口无法被包装，只能从快捷方式启动
- 不处理账号层面的地区限制：Google / OpenAI 的服务资格校验与代理无关
- 不使用 TUN / 虚拟网卡，也不修改全局系统代理；这类全局接管会拖慢本地内网、git 与 pip，本技能只为「单个客户端走代理」这一件事服务

## 免责

仅在你拥有并管理的机器与账号上使用。项目不修改系统级网络配置，不注入任何第三方证书，不涉及绕过服务商账号验证。

