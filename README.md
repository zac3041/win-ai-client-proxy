# win-ai-client-proxy

让 Windows 上的 AI 客户端走本地 HTTP 代理，**不开 TUN、不装虚拟网卡、不改默认路由**。

> 一句话原理：给客户端做一个启动器，在启动的**那一刻**把 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` 导进环境，再拉起来。Electron 的后端进程（`language_server` 之类）继承这些变量，于是所有出网请求都走你的 `127.0.0.1:7890`，而你的内网、NAS、git、pip、Docker、游戏全部照旧走物理网卡。

只影响这一个程序，不动系统任何一处。Make Windows AI clients use a local HTTP proxy instead of hijacking your whole network with TUN.

---

## 为什么不用 TUN

| | TUN / 虚拟网卡 | 本项目 |
|---|---|---|
| 影响范围 | 全系统所有流量 | 只有这一个进程树 |
| 内网 / NAS / 打印机 | 可能变慢或被劫持，要手写绕过规则 | 零影响，默认直连 |
| 需要管理员权限 | 是 | 否 |
| 需要装驱动 / 改路由表 | 是 | 否 |
| 卸载 | 卸驱动、清路由、清规则 | 删两个文件 |
| 代价 | — | 必须**从这个启动器**启动客户端，直连 exe 不走代理 |

如果你只在乎"这一个客户端能用"，TUN 是过度方案。这个项目就是那个更小的解。

## 它是怎么生效的（三层，缺一层就白配）

1. **启动器导出环境变量** —— 这是真正起作用的那层。后端子进程继承 `HTTPS_PROXY`，自己就会走代理。
2. **`--proxy-server` 参数** —— 给 Chromium 渲染层用（登录页、内嵌浏览器）。**注意：主进程命令行里有这个参数，不代表后端走了代理**，光靠它是假象。
3. **快捷方式指向启动器，不是 exe** —— 指向 exe 就没有第 1 层。实测：指向 exe 时后端 0 条代理连接、3 条直连 SYN_SENT；指向启动器时 10 条代理连接、0 条直连。

还有两个坑值得先说：

- **Windows 用户级环境变量改完不生效**：已经在跑的 `explorer.exe` 不会刷新，从桌面启动的程序继承的是旧环境。所以变量必须由"启动那一刻的父进程"导出——这就是必须有启动器的原因。
- **客户端自动更新会毁掉入口**：`Antigravity.exe --updated` 重新拉起时参数全丢，更新器还会重建安装目录、删掉 exe 旁边的启动器，快捷方式指向空文件，症状是 `Error Loading Models` + `dial tcp ... connectex`。本项目的启动器在 `%LOCALAPPDATA%\win-ai-client-proxy\` 有稳定副本，`repair-launcher.ps1` 能自检自愈。

## 30 秒上手

```powershell
git clone https://github.com/zac3041/win-ai-client-proxy.git
cd win-ai-client-proxy

# 自动识别已安装的客户端（Antigravity / Cursor / VS Code / Windsurf / Trae / Claude / ChatGPT / codex / gemini CLI）
powershell -ExecutionPolicy Bypass -File setup.ps1

# 或显式指定，顺带开机自启
powershell -ExecutionPolicy Bypass -File setup.ps1 -ExePath "C:\Apps\Cursor\Cursor.exe" -Port 7890 -Autostart
```

然后**从桌面新建的快捷方式启动**客户端（不要再双击原来的 exe）。

验证它真的走了代理（看连接表，不看界面）：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/verify-proxy.ps1 -ProcessName Antigravity -Port 7890
```

通过标准：目标进程有 ESTABLISHED 到 `127.0.0.1:7890`，且没有直连外网的连接。

## 卸载

```powershell
powershell -ExecutionPolicy Bypass -File uninstall.ps1 -ExePath "C:\Apps\Cursor\Cursor.exe"
powershell -ExecutionPolicy Bypass -File uninstall.ps1 -All    # 清掉本工具生成的一切
```

只删快捷方式、启动项和启动器文件。客户端本体、你的代理客户端、系统设置一律不动——因为本来就没改过。

## 常见故障对照

| 症状 | 判断 |
|---|---|
| `generate_204` 通，但客户端报 `dial tcp ... i/o timeout` | 启动器没生效，客户端是直连 exe 起的 |
| 主进程命令行有 `--proxy-server`，后端仍超时 | 只做了第 2 层，缺环境变量 |
| 自动更新后突然 `Error Loading Models` | 启动器被更新器删了，跑 `scripts/repair-launcher.ps1 -Restart` |
| 代理端口没开 | `setup.ps1` 的 preflight 会直接告警，先起代理客户端 |
| 登录页打不开 / 授权失败 | 见下节，先别重启 |

## ⚠️ 一个用血换来的警告

**不要用 `Stop-Process -Force` 杀掉一个已登录的客户端。**

OAuth 刷新令牌有轮换机制：旧令牌作废、新令牌写回凭据管理器。如果你正好在这个窗口里把它硬杀，凭据就变成死条目——日志里是：

```
oauth2: "invalid_grant" "Bad Request"
Failed to get OAuth token: failed to compute token
```

后果是必须重新走一次完整授权。而"陌生 IP + 短时间多次失败授权"很容易触发 Google 的账号验证（`Verify it's you` 或 `This browser or app may not be secure`），一旦卡在那里就不是重启能解决的了。

正确做法：**正常关窗**，等它退干净（`CloseMainWindow()` 后最多等 15 秒）。本项目的 `repair-launcher.ps1` 已按这个顺序实现；并识别到"未登录"时以退出码 `4` 直接返回，绝不重启。

## 文件

```
setup.ps1                   一键安装：探测客户端 → 生成启动器 → 建快捷方式（可选自启）
uninstall.ps1               干净卸载，只删本工具生成的文件
scripts/make-launcher.ps1   手动生成启动器（可指定模式、名称、目录）
scripts/repair-launcher.ps1 自检自愈：启动器丢失 / 快捷方式失效 / 实例没走代理
scripts/verify-proxy.ps1    按连接表判定是否真的走代理
scripts/diagnose.ps1        环境体检：代理进程、端口、系统代理、TUN 适配器、目标连接
references/clients.md       各客户端该用哪一层注入（含实测对照数据）
references/diagnostics.md   日志关键字判读表
SKILL.md                    给 AI Agent 用的技能定义（英文）
SKILL.zh-CN.md              中文版
```

## 支持的客户端

实测：Antigravity（需要环境变量 + 参数两层）、Codex CLI（环境变量即可）、Gemini CLI、VS Code / Cursor 插件、Claude Code。

任何 Electron 客户端基本都能用同一套；纯 CLI 工具用 `-Mode env` 即可。

## License

MIT
