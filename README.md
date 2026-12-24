# Antigravity HUD — 极简横条任务进度悬浮窗

专为 Windows 下的 **Google Antigravity** 与 **OpenAI Codex（桌面 App / CLI）** 设计的轻量桌面置顶迷你横条悬浮窗：**原生 Hooks + PowerShell 5.1 + WPF**，零编译依赖，Win10/11 开箱即用。两套宿主共用同一个 HUD、同一套状态机与配置。

- 纯事件驱动：Hooks 写入单会话状态文件，HUD 用 `FileSystemWatcher` + 定时器实时渲染，**零轮询、不烧 Token**
- **Antigravity + Codex 双宿主**：`hook-reporter.ps1` 接收 Antigravity Hooks；`codex-hook-reporter.ps1` 把 Codex 官方 Hooks（`UserPromptSubmit` / `PermissionRequest` / `PreToolUse` / `PostToolUse` / `Stop` / `Interrupt` / `SubagentStart` / `SubagentStop`）翻译成同一状态文件（`sessions\codex-<session_id>.json`），HUD 自动一起显示、一起排序、一起提示（见下文「OpenAI Codex 接入」）
- **混合来源分开显示（v1.3）**：两个 agent 同时有任务时，展开面板按来源分组——`ANTIGRAVITY · N`（蓝色小标题）与 `CODEX · N`（绿色小标题）两段各自排序；收起胶囊在标题前显示来源标签（`ANTIGRAVITY` / `CODEX`）。只有一个来源时自动隐藏标签与分组标题，保持原样
- **按来源精准唤起窗口（v1.3）**：点击 Antigravity 行 → 激活 Antigravity 主窗口；点击 Codex 行 → 激活 Codex 桌面 App 窗口（当前 Codex 为 MSIX，界面进程是 `OpenAI.Codex_…\ChatGPT.exe`，按进程名/路径/标题打分识别，并与普通 ChatGPT 窗口区分）
- **插件独立的音量控制（v1.4）**：HUD 提示音改为内置合成的两声短提示（`info` 轻快双音 / `alert` 双脉冲），音量由**本插件自己的 `soundVolume`（0–100，默认 70）** 控制——只缩放插件自己播放的波形振幅，**不修改 Windows 系统音量**，也不依赖 Windows 声音方案（系统“无声”方案下仍可响）。展开面板右上角喇叭旁有音量滑块（拖动时实时更新 %，松手试听一声；静音时拖动会自动取消静音）；托盘右键有「HUD 提示音音量 ▸ 25% / 50% / 75% / 100%」和「试听提示音」
- **v2.0 用户界面改进（资深用户需求 1/2/3/4/7）**：
  - **稳定标题**：任务标题取第一条任务指令（Codex 为线程首条 prompt；Antigravity 为会话首条输入/SessionStart 后首条），后续追问只更新“当前动作”，不再把标题改成“codex已经重启了”；
  - **置顶任务**：悬停任意行 → 点图钉图标可把该任务钉在主横条（优先级高于 waiting/running 等所有状态、不会被 30 分钟最近保留过滤、不参与空闲淡出），再次点击取消；
  - **计时语义**：`waiting_user` 显示等待时长（`等 02:15`，从进入等待/审批开始算）；运行中显示本轮耗时；`completed` 显示 `100% · 总耗时`；
  - **忽略 / 清理**：悬停行出现图钉 + `×` 按钮，`×` 会立即从列表移除该任务（v2.0 当时是直接删除状态文件；v2.1 起运行中/等待中任务改为写入忽略列表 `ignored`、不再删档，见下）；托盘「清除已完成任务」一次清掉所有已结束且未置顶的任务；
  - **设置 / 诊断窗口**：托盘「设置 / 诊断…」打开可视化设置（HUD 音量+试听 info/alert、四类提醒开关、四项判定阈值、开机自启、重置位置）+ 「诊断 / 为什么没声音没显示」（路径、hooks、信任条目、音量/静音、最近事件、常见原因速查、复制诊断信息）。
- **v2.1 细节修复**：
  - `uninstall.ps1` 清理旧 AppData Junction 改用 `[IO.Directory]::Delete($legacy, $false)`，并以 `[IO.Directory]::Exists($legacy) -eq $false` 复核后才输出 `legacy junction removed`，失败会如实输出 `legacy junction NOT removed (still exists)`；
  - `install.ps1` / `uninstall.ps1` 的默认 D 盘安装判断改为 `DriveInfo('D:').IsReady` + `DriveType -eq [IO.DriveType]::Fixed` + 根目录写入探测，不满足自动回退 `%LOCALAPPDATA%\AntigravityHUD`；
  - 「忽略任务（×）」对**运行中/等待中/stalled** 任务不再删档，而是写入 `config.json` 的 `ignored[]` 并在列表/主条/角标/提示音中过滤（Hook 继续更新状态也不会复活、不丢原标题/开始时间）；**已完成/出错/取消**任务仍直接删档；托盘与设置窗口新增「清除已忽略（恢复显示）」，会话文件过期清理时会自动剔除失效的 ignored ID；
  - `HudAudio.Play` 音量变化重建 `SoundPlayer` 前先 `Stop()` + `Dispose()` 旧 Player 与对应 `MemoryStream`（try/catch 保护），避免拖动音量条残留对象。
- **D 盘安装 + 便携数据目录（v1.5）**：默认安装目录改为 `D:\Tools\AntigravityHUD`（v2.1：仅当 `D:` 是已就绪的**固定磁盘** `DriveType=Fixed` 且根目录可写探测通过时；光驱 / 可移动 U 盘 / 只读恢复分区等会自动回退 `%LOCALAPPDATA%\AntigravityHUD`）。`config.json`、`sessions\`、`hud-debug.log` 全部与脚本同目录，不再写 `%LOCALAPPDATA%`；可用环境变量 `ANTIGRAVITY_HUD_DATA` 单独指定数据目录。`install.ps1` / `uninstall.ps1` 默认目标同步为 D 盘路径；旧 `%LOCALAPPDATA%\AntigravityHUD` 仅保留为指向新目录的目录联接（junction），兼容已启动进程中缓存的旧路径。
- **绝不抢键盘焦点**：`WS_EX_NOACTIVATE + WS_EX_TOOLWINDOW`，不出现在 Alt+Tab / 任务栏
- 双进度模式：`update_steps` 精确百分比（实心进度条 + `60%`）／无清单时流动高光条 + `mm:ss` 计时
- 多任务：主横条优先显示 `waiting_user`，带 `+N` 角标；悬停 350ms 或单击横条 → 向上展开任务列表
- 轻柔提示：状态灯/边框呼吸；跃迁到 `waiting_user` / `completed` 播轻柔提示音；跃迁到 `error`（**网络超时 / 断网 / 503 / 被上限中止**）或检测到 **模型调用长时间无响应（疑似网络超时）** 时改用更醒目的提示音（可一键静音、同会话 10s 防刷屏）
- 超时兜底：利用官方 `PostInvocation` Hook 跟踪「`PreInvocation` → 模型返回」窗口；超过 `stallWarnSeconds`（默认 300s）仍未返回 → 玫红色 `stalled`「模型无响应 · 可能网络超时」并提示，`PostInvocation` 到达后自动恢复 `running`
- 空闲 15s 后平滑淡出至 0.25 透明度，鼠标移入立即恢复；再次收到事件自动恢复为正常胶囊
- 托盘图标菜单：展开/收起、静音提示音、重置到右下角、退出
- 自由拖动并记住位置（写入 `config.json`）

## 截图

| 展开态：等待确认 + 运行中 + 已完成 | 精确模式 60%（update_steps 3/5） |
| --- | --- |
| ![expanded](screenshots/01-waiting-expanded.png) | ![60%](screenshots/02-determinate-60pct.png) |

| 流动进度模式（执行命令 + 计时） | 全部完成 100% + 空闲淡出 |
| --- | --- |
| ![running](screenshots/03-running-indeterminate.png) | ![completed](screenshots/04-all-completed.png) |

| 疑似网络超时：模型调用无响应（stalled） | 网络超时导致的 error 提示 |
| --- | --- |
| ![stalled](screenshots/06-stalled-timeout-warning.png) | ![timeout](screenshots/07-timeout-error-notified.png) |

| Codex 任务（真实 app-server 回合产生的状态） |  |
| --- | --- |
| ![codex](screenshots/08-codex-task-in-hud.png) |  |

| 混合来源：展开后分 ANTIGRAVITY / CODEX 两组（v1.3） | 混合来源：收起胶囊带 CODEX 来源标签（v1.3） |
| --- | --- |
| ![mixed](screenshots/09-mixed-agents-grouped.png) | ![chip](screenshots/10-mixed-collapsed-codex-chip.png) |

| 插件独立音量滑块（v1.4，40%） | 音量 75%：托盘也可选预设/试听（v1.4） |
| --- | --- |
| ![vol40](screenshots/11-hud-volume-40pct.png) | ![vol75](screenshots/12-hud-volume-75pct.png) |

| 行悬停：等待 `等 00:40` + 图钉/×（v2.0） | 置顶 docs-site 后主条切到该任务（v2.0） |
| --- | --- |
| ![actions](screenshots/13-v2-row-actions-pin-ignore.png) | ![pinned](screenshots/14-v2-pinned-priority.png) |

| 完成显示 `100% · 总耗时`（v2.0） | 设置 / 诊断窗口（v2.0） |
| --- | --- |
| ![done](screenshots/15-v2-completed-total-time.png) | ![settings](screenshots/16-v2-settings-diagnostics.png) |

> 截图为实机运行捕获（在隔离沙盒目录中注入模拟 Hook 事件）。空闲淡出效果见 `screenshots/05-idle-faded.png`。

## 目录结构

```text
AntigravityHUD/
├── install.ps1            # 一键安装：复制文件、合并 Antigravity hooks.json + Codex hooks.json 并自动信任、设置 CODEX_POWERSHELL_PATH（如需）、可选快捷方式/开机自启、启动 HUD
├── uninstall.ps1          # 一键卸载：停止悬浮窗、仅移除两套 hooks 中属于本 HUD 的条目、删除快捷方式与文件
├── hook-reporter.ps1      # Antigravity Hook 接收脚本：stdin JSON → 状态/百分比 → 原子写 sessions/<rootConversationId>.json → 输出 {} 并 exit 0
├── codex-hook-reporter.ps1# Codex Hook 接收脚本：hook_event_name/session_id/tool_name/tool_input → 原子写 sessions/codex-<session_id>.json → 输出 {} 并 exit 0
├── antigravity-hud.ps1    # WPF 悬浮窗主程序：单实例互斥锁、托盘图标、FileSystemWatcher、动画、提示音、拖动/展开
├── launch-hud.vbs         # 无黑框静默启动器（wscript → powershell -WindowStyle Hidden -STA）
├── config.default.json    # 默认配置
├── README.md
└── screenshots/           # 实机运行截图
```

运行时数据（`config.json` / `sessions\` / `hud-debug.log`）放在**脚本所在目录**，也就是安装目录里（v1.5 起不再写 `%LOCALAPPDATA%`）。默认安装目录：`D:\Tools\AntigravityHUD\`（仅当 `D:` 已就绪、为固定磁盘 `DriveType=Fixed` 且根目录基本写入探测通过时；光驱 / 可移动 U 盘 / 只读恢复分区等会自动回退 `%LOCALAPPDATA%\AntigravityHUD`）：

```text
D:\Tools\AntigravityHUD\
├── antigravity-hud.ps1 / hook-reporter.ps1 / codex-hook-reporter.ps1 / launch-hud.vbs ...
├── sessions\
│   ├── <rootConversationId>.json        # Antigravity 主会话状态（子代理事件归并到主会话）
│   └── codex-<session_id>.json          # Codex 会话状态（由 codex-hook-reporter.ps1 写入）
├── config.json                          # 用户配置（位置、静音、HUD 音量 soundVolume 等；不存在时由默认配置生成）
└── hud-debug.log                        # 仅当 config.json 中 "debug": true 时生成
```

> 数据目录可用环境变量 `ANTIGRAVITY_HUD_DATA` 覆盖（三个运行时脚本都遵守），默认就是脚本目录本身，方便整体搬迁/便携使用。

旧路径 `%LOCALAPPDATA%\AntigravityHUD` 在迁移后只保留为指向新目录的**目录联接（junction）**，不占 C 盘空间，用于兼容已启动进程里缓存的旧路径。

## 安装

```powershell
# 在 AntigravityHUD 目录下执行（普通 PowerShell 5.1 即可）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1

# 可选：创建桌面快捷方式 + 开机自启
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -DesktopShortcut -AutoStart

# 只安装不立即启动 HUD
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -NoStart
```

安装脚本行为：

1. 将运行文件复制到默认安装目录 `D:\Tools\AntigravityHUD`（仅当 `D:` 已就绪、为固定磁盘 `DriveType=Fixed` 且根目录基本写入探测通过时；否则回退 `%LOCALAPPDATA%\AntigravityHUD`；可用 `-TargetDir` 覆盖）；已存在的 `config.json` 与 `sessions\` 会保留。运行时数据（config/sessions/debug log）随后与脚本同目录。
2. 读取 Antigravity 用户级 `%USERPROFILE%\.gemini\config\hooks.json`：
   - 若文件存在且是合法 JSON 对象 → **仅新增/更新 `"antigravity-hud"` 键**，其他 Hook/配置原样保留，并在写入前生成 `hooks.json.bak-<时间戳>` 备份；
   - 若现有文件不是合法 JSON → 报错退出，**不修改任何内容**；
   - 写入使用临时文件 + 原子替换（UTF-8 无 BOM）。
3. 写入的 Hook 条目：`SessionStart` / `PreInvocation` / **`PostInvocation`** / `PreToolUse` / `PostToolUse` / `Stop`（`timeout: 5`，`PreToolUse`/`PostToolUse` 带 `"matcher": "*"` + `hooks` 数组；其余为直接命令条目）。`PostInvocation` 是官方 `PostInvocation` 契约事件，用来结束「模型调用进行中」窗口，让卡死检测更贴合真实模型调用。
   Hook 命令中的脚本路径写成**安装后的绝对路径**（例如 `D:\Tools\AntigravityHUD\hook-reporter.ps1`，Codex 为 `...\codex-hook-reporter.ps1`），不依赖环境变量是否会被宿主展开；移动安装目录后重新运行 `install.ps1` 即可自动改写两套 hooks + 重新信任 Codex hooks + 重建快捷方式。
4. `-DesktopShortcut` / `-AutoStart` 为可选开关；默认不创建任何快捷方式。
5. 默认通过 `wscript.exe launch-hud.vbs` 静默启动 HUD（命名互斥锁保护，不会出现第二个悬浮窗）。
6. **Codex 接入（自动检测，默认开启）**：合并 `%USERPROFILE%\.codex\hooks.json`（或 `%CODEX_HOME%\hooks.json`），用 `codex app-server` 的 `config/batchWrite` 自动写入 hook 信任（`config.toml` 的 `hooks.state.*`），并在 Codex 使用的 `pwsh.exe` 启动崩溃时设置用户环境变量 `CODEX_POWERSHELL_PATH` 指向 Windows PowerShell 5.1。详见下一节。
7. 相关开关：`-NoCodex`（跳过 Codex）、`-NoTrust`（只写 Codex hooks 不自动信任）、`-NoPowerShellFix`（不改 `CODEX_POWERSHELL_PATH`）、`-CodexHome <dir>` / `-CodexExe <path>`（测试用覆盖）。

> 安装脚本支持 `-TargetDir <dir>`、`-HooksPath <file>`、`-CodexHome <dir>`、`-CodexExe <path>` 参数，便于在隔离目录中测试。

## 升级 / 更新已安装版本（v1.1 / v1.2）

若旧版 HUD 正在运行（命名互斥锁会挡住新实例），可重新运行安装脚本；它会把文件复制到安装目录并更新两套 hooks（HUD 脚本本身未变时无需重启 HUD）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

- `config.json` 与 `sessions\` 会保留；Antigravity `hooks.json` 只更新 `antigravity-hud` 条目（v1.1 起新增 `PostInvocation`，其余 Hook 不动，仍会先备份）。
- 若 Antigravity 只在启动时读取一次 `hooks.json`，请重启 Antigravity 让 `PostInvocation` 生效；未生效时卡死检测的计时窗口变成「`PreInvocation` → 下一次 `PreToolUse`/`Stop`」，超长思考可能误报，可调大或设 `stallWarnSeconds: 0` 关闭（不影响 `error` 的即时提示）。
- **v1.2 Codex**：安装后需**完全退出并重新打开 Codex 桌面 App**（或新开终端里的 Codex CLI），新的 Hook 配置 / `CODEX_POWERSHELL_PATH` 环境变量才会被 Codex 进程继承。
- 并行测试：可用环境变量 `ANTIGRAVITY_HUD_INSTANCE_ID`（如 `test`）给互斥锁加后缀，再用 `ANTIGRAVITY_HUD_DATA` 指向独立数据目录，从而在正式 HUD 运行的同时启动隔离实例。

## OpenAI Codex 接入（v1.2）

同一套 HUD 也能显示 Codex（Codex 桌面 App / Codex CLI 的 app-server 会话）的任务：新增 `codex-hook-reporter.ps1`，把 Codex 官方 Hooks 事件翻译成与 Antigravity 完全相同的会话状态（写入 `sessions\codex-<session_id>.json`），HUD 主程序无需改动即可一起排序、一起提示。

```text
Codex App / CLI ──Hooks(stdin JSON)──▶ codex-hook-reporter.ps1 ──▶ <安装目录>\sessions\codex-<session_id>.json ──▶ HUD（同一套状态机/提示音）
```

### 安装脚本做了什么

1. 在 `%USERPROFILE%\.codex\hooks.json`（可用 `-CodexHome` 或 `%CODEX_HOME%` 覆盖）里**安全合并** 8 个事件 Hook：`UserPromptSubmit`、`PermissionRequest`、`PreToolUse`、`PostToolUse`、`Stop`、`Interrupt`、`SubagentStart`、`SubagentStop`；其它无关 Codex Hook 原样保留，写前备份 `hooks.json.bak-*`。命令格式：`powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "<安装目录>\codex-hook-reporter.ps1"`，`timeout` 为 5s（`Interrupt` 为 3s，避免 Codex 的 clamp 警告）。
2. **自动信任**：启动 `codex.exe app-server`（stdio JSON-RPC）→ `hooks/list` 取每个 Hook 的 `key` / `currentHash` → `config/batchWrite` 写入 `config.toml` 的 `hooks.state.'<key>'.enabled = true` 与 `trusted_hash` → 再 `hooks/list` 验证全部 `trusted`。不需要手工点信任；现有 `config.toml` 的 `model_provider` / `mcp_servers` 等设置会保留（注释行可能被 Codex 自己的写入器重排）。
3. **PowerShell 兼容修复**：Codex 在 Windows 上通过 `pwsh.exe` 执行 Hook 命令。若检测到当前 `pwsh.exe` 启动即崩溃（本机 Win10 上报 `Fatal error. Your Windows doesn't fully support CET…`，退出码 `0x80131506`）而系统自带 Windows PowerShell 5.1 正常，则设置**用户环境变量** `CODEX_POWERSHELL_PATH = C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`（`-NoPowerShellFix` 可关闭）。**需完全退出并重启 Codex 才会生效**；同一设置通常也会顺带修复 Codex 的 shell 工具调用。

### Codex 事件 → HUD 映射

| Codex Hook 事件 | HUD 状态 / 显示 |
| --- | --- |
| `UserPromptSubmit` | 新回合：`running` + `思考中...`；标题 = prompt（64 字截断）；`modelCallActive=true`（开始「模型调用进行中」窗口） |
| `PreToolUse` | `running`；`tool_name` 映射为动作：`exec_command/shell` → 执行命令、`apply_patch/edit_file` → 编辑文件、`view_image` → 查看图片、`js/node_repl` → 执行代码、`web_search` → 联网检索、`read_file` → 读取文件…；`update_plan` 的 `plan[].status`（completed / in_progress / pending）→ **精确百分比**（与 Antigravity `update_steps` 同一规则） |
| `PostToolUse` | `running` + `思考中...`（`update_plan` 保持当前步骤标题）；重新开启「模型调用进行中」窗口（下一段模型思考） |
| `PermissionRequest` | `waiting_user`：橙色呼吸 + 「等待你的确认」+ 提示音（仅真实权限请求时触发；Codex 的 `pendingToolName` 留空，不会把长时间运行的命令误判为等待审批） |
| `Stop` | `completed`、`100%` 绿色满条 + 提示音（`terminationReason=NO_TOOL_CALL`） |
| `Interrupt` | `error / canceled`（暗灰「已取消」，不响提示音） |
| `SubagentStart` / `SubagentStop` | 只累计 `activeSubagents / activeSubagentIds`，不产生额外 HUD 行、不覆盖主任务标题/进度（仍刷新活动时间） |
| 模型调用长时间无事件（网络超时 / 挂起 / 默默重试） | 由 `stallWarnSeconds`（默认 300s）触发 `stalled`：玫红呼吸 + 「模型无响应 · 可能网络超时」+ 提示音；之后 Codex 有 `PostToolUse/PreToolUse/Stop` 等事件即自动恢复 `running` |

> **关于网络超时**：Codex 的命令 Hook 契约里没有 Antigravity 的 `terminationReason/error` 字段（`Stop` 只有 `last_assistant_message / stop_hook_active` 等），模型请求超时通常不会产生 Error 事件，所以由 `stallWarnSeconds` 的「模型调用无响应」检测兜底提示；用户主动中断走 `Interrupt` → 暗灰「已取消」。若之后 Codex 自动重试成功，`PostToolUse` 等事件会让它自动恢复 `running`。

### Codex 验证结果（v1.2 实测）

- 隔离 `CODEX_HOME` 安装后 `hooks/list`：8 个 Hook 全部 `trusted`、`warnings=[]`、`errors=[]`；其它已有 Codex Hook 与 `config.toml` 设置保留；`uninstall.ps1` 只移除我们注册的 8 组 Hook，其它 Codex Hook 完好。
- 用真实 `codex.exe app-server` 的 `thread/start` + `turn/start` 跑真实模型回合（含一次 shell 工具调用）：收到 `hook/started → hook/completed`（`userPromptSubmit`、`preToolUse`、`postToolUse`、`stop` 全部 `completed`），HUD 状态文件被实时写入并最终为 `status=completed`、`percent=100`、`title=prompt`、`projectName=codex-e2e-work`（截图 08 即 HUD 读取真实 Codex 状态文件的渲染结果）。
- 直接运行时发现 Codex 内置 `pwsh.exe` 在本机启动即崩（CET，`0x80131506`），Hook 全部 `failed`；设置 `CODEX_POWERSHELL_PATH` 指向 Windows PowerShell 5.1 后同一回合全部钩子成功 — 安装脚本已自动处理。
- `codex exec`（非交互批处理）实测**不会触发**用户 Hooks（同样不产生 `hook/started` 通知）；HUD 展示适用于 Codex 桌面 App / TUI 等 app-server 会话。


## 卸载

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1

# 保留 config.json 与 sessions，仅移除程序文件
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -KeepData

# 完全不触碰 hooks.json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -KeepHooks
```

卸载脚本会：停止由安装目录启动的 HUD 进程 → 仅从 Antigravity `hooks.json` 移除 `"antigravity-hud"` 键（先备份，其他 Hook 完好）→ 仅从 Codex `hooks.json` 移除命令包含 `codex-hook-reporter.ps1` 的 hook 组（先备份，其他 Codex Hook/事件保留；`-KeepCodex` 可跳过、`-CodexHome` 可指定目录）→ 仅删除**指向本安装目录**的快捷方式（不会误删其他副本的快捷方式）→ 删除安装目录。

> 卸载不会删除 Codex `config.toml` 里遗留的 `[hooks.state.'...']` 信任条目——它们只对已不存在的 Hook key 生效，无害；如介意可手动删除含 `AntigravityHUD\hooks.json` 的块。

## 配置 `config.json`

首次安装时由 `config.default.json` 复制生成。所有字段均可省略（缺省用默认值）：

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `collapsedWidth` | `320` | 收起态胶囊宽度（280–420） |
| `barHeight` | `34` | 胶囊高度（28–48），圆角 = 高度/2 |
| `rightMargin` / `bottomMargin` | `16` / `12` | 默认停靠时距工作区右边缘 / 底部（任务栏上方）的距离（DIP） |
| `opacity` | `1.0` | 正常状态窗口不透明度（0.35–1.0） |
| `idleFadeSeconds` | `15` | 所有会话均非活跃持续多少秒后淡出 |
| `idleOpacity` | `0.25` | 空闲淡出目标不透明度 |
| `approvalWaitSeconds` | `6` | 审批类工具 `PreToolUse` 超过该秒数仍无 `PostToolUse` → 判定为 `waiting_user` |
| `approvalTools` | 见默认文件 | 会触发「审批超时 → waiting_user」判定的工具名列表（`run_command`、`edit_file`、`write_file` 等） |
| `staleRunningMinutes` | `10` | `running` / `waiting_user` 超过该分钟数无新事件 → 视为僵尸态，按 `idle` 显示 |
| `recentMinutes` | `30` | 已结束（completed/error）任务在展开列表与角标中保留显示的时长；活跃任务始终显示 |
| `retentionHours` | `24` | 会话文件最大保留时长，超期文件自动清理 |
| `muted` | `false` | 静音提示音（托盘菜单 / 面板小喇叭切换后自动持久化） |
| `soundVolume` | `70` | **HUD 自己的提示音音量（0–100）**：只缩放插件合成的提示音振幅，与系统音量无关、不会改系统音量；`0` 等价于不出声；可在展开面板右上角滑块或托盘「HUD 提示音音量」里调整并自动持久化 |
| `soundOnError` | `true` | 跃迁到 `error`（网络超时、断网、被中止、达到上限…）或 `stalled` 时是否同样播放提示音；`USER_CANCELED` 始终不响 |
| `stallWarnSeconds` | `300` | `PreInvocation` 之后超过该秒数仍未收到 `PostInvocation`（或下一步事件）→ 进入 `stalled` 并提示「模型无响应 · 可能网络超时」；`0` = 关闭该检测 |
| `panelGap` | `6` | 展开面板与胶囊的间距 |
| `panelMaxHeight` | `260` | 展开面板最大高度，超出出现滚动条 |
| `position` | `null` | 拖动后保存的 `{ "left": x, "top": y }`（收起态左上角，DIP）；`null` = 右下角 |
| `debug` | （不写入默认文件） | `true` 时向 `hud-debug.log` 写调试日志 |

## 状态机与进度规则（实现说明）

**状态**：`waiting_user` → 橙色 `#F59E0B`；`running` → 青蓝 `#38BDF8`；`stalled`（疑似超时/无响应，呼吸状态灯 + 呼吸边框）→ 玫红 `#F43F5E`；`completed` → 翠绿 `#22C55E`；`error` → 红 `#EF4444`；`USER_CANCELED` 以暗灰 `#6B7280` 展示；`idle` → 灰 `#94A3B8`。

- `hook-reporter.ps1` 写入：`SessionStart` → running；`PreInvocation` → running + `思考中...`，并置 `modelCallActive=true / modelCallSinceUtc` 表示「模型调用进行中」（`invocationNum == 0` 为新回合，重置进度为 indeterminate；`invocationNum >= 1` 是同回合后续模型调用，**不会**清空 `update_steps` 进度）；`PostInvocation` → 模型返回，清除 `modelCallActive`；`PreToolUse` → running（`ask_question` 直接 waiting_user）；`PostToolUse` → running 并清除 pending；`Stop` 按下表落状态。

| `Stop.terminationReason` | 结果 | 说明 |
| --- | --- | --- |
| `NO_TOOL_CALL`、`TERMINAL_STEP_TYPE`、`TERMINAL_CUSTOM_HOOK`、`INJECTED_RESPONSE` | `completed`（`fullyIdle=false` 时保持 `running`「后台任务运行中...」） | 正常收尾 / 被自定义 Hook 收尾 |
| `ERROR`（或 `error` 非空） | `error`，按 `error` 文本细分 `errorKind`：`timeout` / `network` / `error` | **网络超时走这里**：含 timeout / deadline exceeded / ETIMEDOUT 等 → `网络超时: …`；含 reset / refused / DNS / 5xx 等 → `网络异常: …`；其余按原文显示 |
| `MAX_INVOCATIONS`、`MAX_FORCED_INVOCATIONS`、`MAX_TOKEN_BUDGET_EXCEEDED` | `error`（`errorKind=limit`） | 未正常完成，同样提示：`已达到最大调用次数…` 等 |
| `USER_CANCELED` | `error`（`errorKind=canceled`，界面暗灰「已取消」） | 用户主动取消，不响提示音 |
- **审批超时**：`PreToolUse` 记录 `pendingToolId / pendingToolName / pendingToolSinceUtc`；HUD 每次 tick 判断 —— 若 `pendingToolName` 属于 `approvalTools` 且等待超过 `approvalWaitSeconds` → 该会话的有效状态变为 `waiting_user`（状态灯 + 边框橙色呼吸 + 轻提示音），收到对应 `PostToolUse` 后立即恢复 `running`。
- **精确模式**：`update_steps` 的 `args.steps` 数组中 `done`（及 `completed`/`skipped`）计入完成数，`percent = Round(done * 100 / total)`；当前步骤取第一个 `in_progress` 的 `title`（否则最后一条 done / 第一条 pending）。收起态显示 `60%`，展开行显示 `60% (3/5)`，底部进度条按百分比实心填充。
- **流动模式**：本轮未出现 `update_steps` 时为 `indeterminate`：底部为平滑往返的流动高光条，右侧显示当前动作（`update_focus` 的 `focus` 优先，否则工具名映射：`run_command` → 执行命令、`edit_file` → 编辑文件、`search_web` → 联网检索、`PreInvocation` → 思考中... 等）+ 实时耗时 `mm:ss`。
- **完成**：`Stop (fullyIdle: true)` 无论哪种模式统一显示 `100%` 绿色满条；播放一次提示音并在 `idleFadeSeconds` 后淡出。
- **子代理**：`conversationId != rootConversationId` 的事件只更新主会话文件的 `activeSubagents / activeSubagentIds` 与时间戳，不覆盖主任务标题/进度，也不会产生额外悬浮窗行。
- **排序**：`waiting_user` → `stalled` → `running` → 最近 `completed` → 最近 `error` / `canceled` / `idle`；角标 `+N` = 列表中除主任务外的任务数。
- **网络超时 / 卡死提示（v1.1）**：
  - `Stop (terminationReason=ERROR)` 且 `error` 含超时/网络关键词 → 会话为 `error`，收起态直接显示 `网络超时: …` / `网络异常: …`，并播放**提示音**（不再静默）；因上限中止（`MAX_*`）同样以 `error` + 提示音呈现；
  - 若请求连 `Stop` 都没等到（模型调用挂起、Antigravity 在内部默默重试）：`PreInvocation` 后超过 `stallWarnSeconds` 仍无 `PostInvocation` → 有效状态变为 `stalled`（玫红呼吸灯 + 边框呼吸 +「模型无响应 · 可能网络超时」+ 提示音）；`PostInvocation` 返回后立即恢复 `running`；若最终以 `ERROR` 结束则进入 `error`；
  - 超过 `staleRunningMinutes`（默认 10 分钟）仍无任何事件 → 按 `idle` 灰显淡出（原僵尸态清理逻辑）。
- **提示音（v1.4 改为插件自合成 + 独立音量）**：`waiting_user` / `completed` 跃迁 → 轻柔双音 `info` 提示（B5→E6）；`error` / `stalled` 跃迁 → 双脉冲 `alert` 提示（E5×2，受 `soundOnError` 控制，`canceled` 不响）。音量由 `soundVolume`（0–100，默认 70）缩放波形振幅，**只影响 HUD 自己的提示音，不读写 Windows 系统音量**；即使系统声音方案设为“无声”也能响。只在状态跃迁时触发（HUD 启动时已存在的状态作为基线，不补响）；同会话 10 秒内不重复；`muted` 或 `soundVolume=0` 时不响。

## 交互

| 操作 | 行为 |
| --- | --- |
| 鼠标悬停横条 350ms | 向上展开任务列表（面板底边与胶囊间距 6px） |
| 单击横条 | 立即展开任务列表 |
| 鼠标移出窗口 500ms | 自动收起 |
| 按住横条拖动 | 任意移动，松手后位置保存到 `config.json` |
| 点击展开列表中的某一行 | 按该行来源激活窗口：Antigravity 行 → Antigravity 主窗口；Codex 行 → Codex 桌面窗口 |
| 面板右上角小喇叭 | 切换静音（图标随状态变化并持久化；静音时音量滑块变暗） |
| 面板右上角音量滑块 | 拖动/点击调节 **HUD 自己的提示音音量** 0–100%（实时显示百分比，松手用当前音量试听一声；静音状态下拖动会自动取消静音）；不改变系统音量 |
| 托盘右键 | 展开/收起任务列表、静音提示音、**HUD 提示音音量 ▸ 25% / 50% / 75% / 100%**、试听提示音、重置到右下角、退出 |
| 托盘左键单击 | 展开/收起任务列表 |

## 自检验收结果（实机 Windows 10 19045 / PowerShell 5.1 / 2560×1440）

| 验收项 | 结果 |
| --- | --- |
| 单实例保护 | ✅ 连续多次 `wscript launch-hud.vbs` 后仅存在 1 个 HUD `powershell.exe` 进程（命名 Mutex `Local\AntigravityHUD_SingleInstance`） |
| 不闪黑框 | ✅ HUD 由 `wscript.exe launch-hud.vbs` 启动：控制台窗口 `IsWindowVisible = False`；Hook 侧使用 `-WindowStyle Hidden` 且每次调用约 0.25–0.4s 返回 `{}` / exit 0 |
| 焦点保护 | ✅ 实测窗口扩展样式 `0x08080088`（含 `WS_EX_NOACTIVATE 0x08000000` + `WS_EX_TOOLWINDOW 0x80` + Topmost + Layered）；在多次 running→waiting_user→completed 状态跃迁与提示音触发期间，系统前台窗口句柄保持不变 |
| Hooks 容错 | ✅ 删除整个 `AntigravityHUD` 目录后首次事件自动重建；空 stdin、残缺 JSON、非对象 JSON、缺少 conversationId、3MB 大负载（write_file 风格）均输出 `{}` 且 exit 0；12 个并发 Hook 写同一会话 + 8 个并发写不同会话后所有 JSON 完整可解析、无 `.tmp` 残留 |
| 精确模式 | ✅ `update_steps`（3 done / 5 total）→ `percent=60`、`stepsDone=3`、`stepsTotal=5`、当前步骤「编写单元测试」；收起态显示 `60%`，底部进度条实测填充 60%（见截图 02） |
| 流动模式 | ✅ 未调用 `update_steps` 的 `PreToolUse (run_command)` → `progressMode=indeterminate`，显示「执行命令」+ 流动高光条 + `mm:ss` 计时器（截图 03）；`read_file` 显示「读取文件」 |
| 审批超时判定 | ✅ `PreToolUse run_command` 后约 6.0s（tick 精度内）日志出现 `running -> waiting_user` 并触发提示音；`PostToolUse` 到达后恢复 `waiting_user -> running` 且不再为 waiting |
| Stop 语义（v1.1 更新） | ✅ `NO_TOOL_CALL/TERMINAL_STEP_TYPE/TERMINAL_CUSTOM_HOOK/INJECTED_RESPONSE + fullyIdle:true` → `completed`、`percent=100`、提示音 `info` 一次；`fullyIdle:false` → 保持 `running`（后台任务运行中...）；`MAX_INVOCATIONS` / `MAX_FORCED_INVOCATIONS` / `MAX_TOKEN_BUDGET_EXCEEDED` → `error/limit` 并提示；`USER_CANCELED` → `canceled` 暗灰且**不响** |
| 网络超时 / 网络错误提示（v1.1） | ✅ `Stop(ERROR)` + `error:"…context deadline exceeded (Client.Timeout exceeded…)"` → 状态 `error` / `errorKind=timeout` / `网络超时: …`，日志 `transition … running -> error` + `sound … alert`（截图 07）；含 ECONNRESET、ENOTFOUND、503 的 error → `errorKind=network` / `网络异常: …`；其它 error → `errorKind=error` 原文显示；无 error 文本 →「发生错误」 |
| 模型无响应 / 疑似超时兜底（v1.1） | ✅ `PreInvocation` 后不发 `PostInvocation`，超过测试阈值 3s → 日志 `running -> stalled` + `sound … alert`，界面玫红呼吸 +「模型无响应 · 可能网络超时」（截图 06）；随后 `PostInvocation` 到达 → `stalled -> running`（无提示音）；正常 0.8s 内返回的模型调用**不会**触发 `stalled` |
| invocationNum 语义（v1.1） | ✅ `PreInvocation(invocationNum:1)` 紧随 `PostToolUse(update_steps 3/5)` 到达时进度保持 `60%` 不被重置；`invocationNum:0` 新回合重置为 indeterminate；`PostInvocation` 将 `modelCallActive` 置 false 并记录 `lastModelResponseUtc` |
| Codex 状态机（v1.2） | ✅ 逐事件注入 Codex 样例载荷：`UserPromptSubmit` → running/标题=prompt/思考中...；`update_plan`（1 completed + 1 in_progress + 1 pending）→ determinate 33%、步骤「改用 pnpm」；`exec_command` → 执行命令；`PermissionRequest` → waiting_user 等待你的确认；`PostToolUse` → running/思考中...；`SubagentStart/Stop` → activeSubagents 1→0；`Stop` → completed/100%/已完成；`Interrupt` → error/canceled「已取消」；空/残缺 JSON → `{}` exit 0 |
| 混合来源分开显示（v1.3） | ✅ 沙盒同时存在 Antigravity（60%「编写单元测试」）与 Codex（33%「改用 pnpm」）两个运行中任务：收起胶囊显示 `CODEX` 绿色标签 + 主任务；展开后显示 `ANTIGRAVITY · 1`（蓝）与 `CODEX · 1`（绿）两组并各自排序（截图 09/10）；移除 Codex 状态文件后标签消失、面板恢复无分组小标题（单来源不添乱）；只存在 Codex 时同样不显示标签 |
| 按来源唤起窗口（v1.3） | ✅ 点击混合列表的 Antigravity 行：日志 `activate antigravity: True`，系统前台句柄切到 Antigravity 主窗口；点击 CODEX 行：日志 `activate codex: True`，前台句柄切到 Codex 桌面 App 主窗口（`OpenAI.Codex_…\ChatGPT.exe`，pid 31608 → hwnd 788418）；HUD 自身始终不成为前台 |
| Codex 安装 & 自动信任（v1.2） | ✅ 隔离 `CODEX_HOME` 中已有其它 Codex Hook + 自定义 `config.toml`：安装后 `hooks/list` 8/8 `trusted`、`warnings=[]`、其它 Hook 保留；`config.toml` 的 `model_provider` / `mcp_servers` 等保留；`uninstall.ps1` 仅移除我们的 8 组 Hook（其它 Codex Hook 仍在） |
| Codex 真实回合端到端（v1.2） | ✅ 用真实 `codex.exe app-server` 的 `thread/start` + `turn/start` 跑真实模型回合（含一次 shell 工具调用）：收到 `hook/started → hook/completed` 的 `userPromptSubmit / preToolUse / postToolUse / stop` 全部 `completed`；HUD 状态文件最终 `status=completed, percent=100, projectName=codex-e2e-work, title=prompt`，HUD 截图 08 即读取该文件的真实渲染 |
| Codex PowerShell CET 兼容（v1.2） | ✅ 复现：Codex 内置 `pwsh.exe` 在本机启动即崩（`Fatal error… doesn't fully support CET`，`0x80131506`），Hook 全部 `failed`；设置 `CODEX_POWERSHELL_PATH` 为 Windows PowerShell 5.1 后同一回合 4 个 Hook 全部 `completed`；安装脚本已自动设置用户环境变量并广播 `WM_SETTINGCHANGE`（当前以管理员/用户身份写入 `HKCU\Environment`） |
| Codex exec 行为（v1.2） | ℹ️ `codex exec` 非交互模式实测不触发用户 Hooks（无 `hook/started` 通知、无状态文件）；HUD 显示适用于 Codex 桌面 App / TUI 等 app-server 会话 |
| 多任务 & 展开 | ✅ 同时存在 waiting_user + running + completed 时主横条优先显示 waiting_user 并带 `+2` 角标；悬停 350ms 展开，列表按 waiting → running → 最近 completed 排序；移出 500ms 自动收起；6 个任务时面板封顶 260px 并出现滚动条 |
| 点击任务行唤起 Antigravity | ✅ 用同名测试窗口验证：点击行后系统前台窗口句柄切换为目标 Antigravity 窗口（debug 日志 `activate: True`）；HUD 自身从未成为前台窗口 |
| 静音 & 持久化 | ✅ 点击面板小喇叭：`config.json` 中 `muted` 变为 `true`（图标切换为静音）；静音期间状态跃迁日志有 `transition ... -> completed` 但无 `sound` 记录；再次点击恢复 `false` |
| 插件独立音量控制（v1.4） | ✅ 配置 `soundVolume:40` → 展开面板滑块填充 40% 并显示 `40%`（截图 11）；点小喇叭后 `muted=true`；再点滑块 80% 位置 → 自动取消静音、`config.json` 落盘 `soundVolume:80`、日志 `sound-volume 80%` + `preview vol=80%`；等待确认跃迁记录 `sound ag-2 info vol=80%`；滑块置 0 → `soundVolume:0` 后跃迁只有 `transition` 没有 `sound`；再点 75% → 记录 `sound-volume 75%` + `preview vol=75%`（截图 12）。全程未调用系统音量 API、未改 Windows 系统音量 |
| 独立音频引擎（v1.4） | ✅ `HudAudio` 运行时生成 44.1kHz/16bit 单声道 PCM WAV 并经内存 `SoundPlayer` 异步播放（无临时文件）；实测峰值振幅随音量线性变化：0%→0、25%→17.2% FS、70%→48.1% FS、100%→68.7% FS（info），70% alert→44.4% FS；不依赖系统声音方案、不改系统音量 |
| 稳定标题（v2.0） | ✅ 注入 Antigravity 首条输入 → `title=最初的 Antigravity 任务…, titleLocked=true`；同会话追问 `PreInvocation(invocationNum:0)` 换 `lastUserInput` 后 `title` 不变、`lastUserInput` 更新；Codex `UserPromptSubmit` 首条 prompt → 标题锁定；`Stop` 后第二次 `UserPromptSubmit` 追问仍保留首条标题（旧行为会变成“追问”） |
| 置顶优先（v2.0） | ✅ 沙盒同时有 waiting（ag-wait）与 running（ag-run）时：点击 `docs-site` 行图钉 → 日志 `pin ag-run`、`config.json pinned=["ag-run"]`、该行被排到组内首位且图钉变蓝、主横条从等待任务切到置顶任务「生成发布说明 60%」；未触发窗口激活；移除 `recentMinutes` 过滤与空闲淡出对置顶任务生效 |
| 行内 × 忽略 & 清除已完成（v2.0） | ✅（v2.0 当时的行为；v2.1 起运行中/等待中任务点 `×` 改为写入 `ignored` 不删档，见下方 v2.1 验收行）点等待行 `×` → 日志 `dismiss ag-wait`、`ag-wait.json` 被删除、面板行数与窗口高度同步缩小；`Clear-FinishedTasks` 实测 `clear-finished removed=2`，只删 completed 的 `ag-done/ag-fin2`，保留运行中的 `ag-run`（置顶）与 `stalled` 的 Codex 任务 |
| 计时语义（v2.0） | ✅ 把 waiting 任务改成 `startedAt=1 小时前`、`pendingToolSince=35 秒前` → 收起条与展开行都显示 `等 00:xx`（不是 01:xx:xx）；running determinate 仍显示 `60% (3/5)`，indeterminate 显示本轮 `mm:ss`；completed（总耗时 2:05、5/5 步）显示 `100% · 02:05`（截图 13/15） |
| 逐类提醒开关（v2.0） | ✅ 设置窗口关闭 `soundOnComplete` 与 `soundOnStall`、音量 55%：`ag-fin2` completed 跃迁无 `sound` 记录；Codex 任务 `running -> stalled` 只有 `transition` 无 `sound`；`soundOnWaiting/SoundOnError` 为 true 时仍分别响 info/alert（v2.0 之前的测试同理） |
| 设置 / 诊断窗口（v2.0） | ✅ 托盘入口 `Show-HudSettings` 打开 XAML 窗口（截图 16，底部保存/取消固定可见）：通过 UI Automation 设置滑块 55、阈值 9/123/45/20、关闭「完成」「疑似无响应」、点两个试听按钮（日志 `preview alert vol=55%`、`preview info vol=55%`）→ 点保存：窗口关闭，`config.json` 写入 `soundVolume:55, soundOnComplete:false, soundOnStall:false, approvalWaitSeconds:9, stallWarnSeconds:123, recentMinutes:45, idleFadeSeconds:20`，日志 `settings saved…`；诊断文本显示 v2.0、脚本/数据目录、HudAudio OK、hooks 已配置、Codex 信任条目 8、最近事件与常见原因；「刷新」按钮可重新生成；`stallWarnSeconds=123` 立即生效（很快出现 Codex `running -> stalled`） |
| 旧 AppData Junction 清理（v2.1） | ✅ 沙盒：`%LOCALAPPDATA%` 指向临时目录，另建安装目录并用目录联接（Junction）指过去 → 运行 `uninstall.ps1 -TargetDir <沙盒安装目录> -KeepHooks -KeepCodex`：安装目录删除后联接变为悬空，脚本改用的 `[IO.Directory]::Delete($legacy, $false)` 仍成功删除，输出 `legacy junction removed: …\AntigravityHUD`，随后 `lstat` 确认联接已真实消失（不是只打印成功）；另用不共享删除的 `DELETE` 句柄锁住联接，强制 `[IO.Directory]::Delete` 抛共享冲突 → 输出 `legacy junction NOT removed (still exists): … -> 文件正由另一进程使用…`，释放句柄后联接确实仍在；真实安装的桌面/启动快捷方式未被误删 |
| D 盘固定磁盘判断（v2.1） | ✅ `install.ps1` 与 `uninstall.ps1` 的 `Test-UsableFixedDDrive` 函数体一致（仅换行归一）：本机 `D:` 为 `Fixed` / `IsReady=True` / NTFS，函数实测返回 `True` → 默认目标 `D:\Tools\AntigravityHUD`；把探测盘符换成不存在的 `Z:` → 返回 `False`；再执行两个脚本里真实的默认目标分支：「固定 + 就绪 + 可写」桩 → `D:\Tools\AntigravityHUD`，「不可用（光驱/可移动/只读恢复分区等）」桩 → `%LOCALAPPDATA%\AntigravityHUD`（测试值为 `C:\Users\SomeUser\AppData\Local\AntigravityHUD`） |
| 运行中任务忽略不复活（v2.1） | ✅ 沙盒同时有 Antigravity（waiting / running / completed）与 Codex（running / completed）共 5 个任务：对运行中的 `ag-run` 先点图钉（日志 `pin ag-run`、`pinned=["ag-run"]`、主条切到「编写单元测试 60%」）再点 `×` → 日志 `dismiss ag-run (running -> ignored)`，`config.json` 变为 `pinned=[]`、`ignored=["ag-run"]`，**`sessions\ag-run.json` 仍在**且 `title=生成发布说明`、`startedAtUtc` 未变；面板从 5 行缩为 4 行（窗口高度 369→322 px）、主条回落到等待任务；随后改写该会话文件模拟 Hook 继续上报（进度 60%→80%、动作「运行集成测试」，再到 `completed`）：窗口始终不再出现该任务，无 `transition` / `sound` 日志，`ignored` 保持 `["ag-run"]`，文件内原标题与开始时间原样保留 |
| 清除已忽略 / 恢复显示（v2.1） | ✅ 托盘右键菜单出现「清除已忽略（恢复显示）」：点击后日志 `clear-ignored restored=1`、`ignored=[]`，被忽略的 `ag-run` 以原标题「生成发布说明」回到列表并显示 `100% · 04:36`（耗时从最初的 `startedAtUtc` 算起）；再忽略运行中的 `codex-crun` 后从托盘打开「设置 / 诊断…」：诊断文本显示 `已忽略 : codex-crun`，点新按钮「清除已忽略列表（恢复显示）」→ 诊断即时变为 `已忽略 : (无)`、日志再次 `clear-ignored restored=1`、`ignored=[]`，取消关闭对话框后 HUD 立即恢复显示运行中的 `codex-crun`（CODEX · 2，计时沿用原开始时间）；`soundVolume` 等其它设置未被改动 |
| 已完成任务忽略 & ignored 自动回收（v2.1） | ✅ 对 `completed` 的 `ag-done` 点 `×` → 日志 `dismiss ag-done (finished -> file removed)`，`ag-done.json` 被真实删除且 `ignored=[]`（已完成任务不写入忽略列表）；再忽略运行中的 `codex-crun`（日志 `dismiss codex-crun (running -> ignored)`，`ignored=["codex-crun"]`，状态文件保留）后删除其状态文件（模拟过期清理 / 外部移除）：无需重启，下一次同步即写日志 `ignored pruned -> 0`，`config.json` 自动回收为 `"ignored": []`，窗口保持 3 行 |
| HudAudio 旧资源释放（v2.1） | ✅ 反射加载脚本内 `HudAudio`：相同音量重复播放不重建（同一 `MemoryStream` / `SoundPlayer` 复用）；音量 30%→60% 重建 `_infoStream` / `_infoPlayer`，旧 info `MemoryStream` 实测 `_isOpen=False`、`CanRead=False`，再 `ReadByte()` 抛 `ObjectDisposedException`；alert 40%→75% 同样旧流已释放；模拟拖动音量条 61%→70% 连续重建 10 次，旧流 10/10 已释放、当前流仍可读；`ReleasePlayer` 对旧 `SoundPlayer` 先 `Stop()` 再 `Dispose()`、对旧流 `Dispose()`，均带 try/catch，重建后 `HudAudio` 字段不再引用旧对象 |
| 空闲淡出 | ✅ 所有会话 completed 后超过 `idleFadeSeconds` 且鼠标不在窗口上 → 胶囊整体淡出至 0.25（截图 05）；鼠标移入立即恢复不透明度并可展开；新事件到达立即恢复 |
| 无会话时不占位 | ✅ 启动时若没有会话文件，窗口保持 Win32 隐藏（`IsWindowVisible = False`），不会在右下角留下不可见的点击拦截层；收到首个事件后自动出现 |
| Hooks 安全合并 / 清理 | ✅ 在含无关 Hook（含中文、嵌套数组）的 `hooks.json` 上重复安装：仅 `antigravity-hud` 键新增/更新，其余内容逐字节语义一致；卸载后与原文件语义完全相等；非法 JSON 时安装报错且原文件不变；`-DesktopShortcut -AutoStart` 创建的快捷方式卸载时被清除 |
| 高 DPI | ⚠️ 本机为 100%（96 DPI），未能在 125%/150% 下实机验证；布局全部使用 WPF DIP 与 `SystemParameters.WorkArea / VirtualScreen*`，不含硬编码像素坐标，预期一致贴合工作区右下角 |

## 设计取舍与已知限制

- **空闲淡出形态**：设计允许「降透明度至 0.25 **或** 缩成 6×48 边缘条」二选一，本实现采用**淡出至 `idleOpacity`（默认 0.25）**，悬停立即恢复；未实现边缘条形态。
- **Hook 命令路径 / 安装位置**：v1.5 起默认安装目录为 `D:\Tools\AntigravityHUD`（v2.1 起仅当 `D:` 已就绪、`DriveType=Fixed` 且根目录可写探测通过时；光驱 / 可移动设备 / 只读恢复分区等自动回退 `%LOCALAPPDATA%\AntigravityHUD`），运行时数据与脚本同目录（可用 `ANTIGRAVITY_HUD_DATA` 覆盖）；`install.ps1` 写入脚本的绝对路径，避免宿主不展开环境变量时 Hook 失效。迁移步骤：停旧 HUD → 移动/复制旧安装目录内容到新目录 → 运行 `install.ps1`（自动更新 Antigravity/Codex hooks、Codex 信任哈希与快捷方式）→ 启动 HUD。
- **展开列表范围**：仅显示活跃任务 + `recentMinutes`（默认 30 分钟）内结束的任务，避免隔夜残留；会话文件本身保留 `retentionHours`（默认 24 小时）后清理。
- **面板滚动条**：超出 `panelMaxHeight` 时使用系统默认 WPF 滚动条（浅色），仅任务较多时出现。
- **提示音（v1.4）**：不再使用 `[System.Media.SystemSounds]`。`HudAudio` 在内存中合成两段 WAV（`info`：B5→E6 上行双音约 0.62s；`alert`：E5 双脉冲约 0.50s；均带二次谐波与指数衰减包络），按 `soundVolume` 直接缩放 PCM 振幅后异步播放。因此：① 不依赖 Windows 声音方案（“无声”方案也能响）；② **不会改动系统音量/系统音频设置**，音量是本插件独立设置；③ 物理外放仍经过系统输出设备——若系统主音量为 0 或输出设备静音当然仍听不到，本插件只控制自己这一路信号幅度。不弹 Windows Toast。
- **HUD 音量的存储**：`soundVolume` 与 `muted` 一样写入 `config.json`；旧配置缺省时用默认 `70`。`soundVolume=0` 等效静音（保留音量值但不出声）。本插件不调用任何系统音量 API。
- **卡死检测的边界**：`stalled` 是「疑似」提示：模型调用（`PreInvocation` → `PostInvocation`）耗时超过 `stallWarnSeconds`（默认 300s）会先变玫红提示，返回后自动恢复；如果未启用 `PostInvocation` hook 或模型确实长时间思考，可能看到一次误报提示音，可按需调大阈值或设 `0` 关闭。已确认的网络超时（`Stop ERROR`）走 `error` 即时提示，不受该阈值影响。
- **错误文本**：`error` 展示来自 Antigravity 的 `error` 原始文本（截断到 110 字符）；仅做中文前缀归类（网络超时 / 网络异常 / 上限），不会吞掉原文。
- **点击任务行的窗口识别**：枚举可见顶层窗口并排除控制台/ToolWindow。Antigravity 行按进程名包含 `antigravity`（+4）、标题包含 `Antigravity`（+3）、`Chrome_WidgetWin` 类（+1）打分；Codex 行按进程名/标题包含 `codex` 或可执行路径包含 `OpenAI.Codex` / `\Codex\` 识别（当前 Codex 桌面版是 MSIX，界面进程名为 `ChatGPT.exe`，属于同一包路径），若无 codex 特征窗口则回退到 `ChatGPT.exe` 窗口作为兜底；均使用恢复最小化 + `SetForegroundWindow` 激活。若目标未运行则静默忽略并写 debug 日志。
- **PowerShell 5.1 大负载**：`hook-reporter.ps1` 先尝试 `ConvertFrom-Json`，超过其 ~2MB 限制时自动回退到 `JavaScriptSerializer`（`MaxJsonLength = int.MaxValue`），已用 3MB `write_file` 负载实测通过。
- **Codex 边界**：Codex 命令 Hook 无 `terminationReason/error` 字段 —— 网络超时/挂起靠 `stallWarnSeconds` 卡死检测兜底（非即时 Error 事件）；用户主动中断由 `Interrupt` 事件映射为暗灰「已取消」。`codex exec` 等非 app-server 非交互模式不触发用户 Hooks。Codex 的 `update_plan` 若不含 plan 数组（或字段名变化）则自动保持流动进度模式，不影响其它事件。
- **Codex 信任与配置写入**：自动信任通过 Codex 自己的 `app-server` + `config/batchWrite` 完成，会重写 `config.toml`（保留配置项但可能丢失手工注释）；若 `codex.exe` 未找到或 RPC 失败，安装脚本会提示，此时可在 Codex 下次询问信任 Hook 时手动允许。
- **Codex PowerShell**：本机实测 Codex 通过 `pwsh.exe` 执行 Hook；若 `pwsh.exe` 可用则安装脚本不做任何修改；仅当它启动失败（CET 崩溃）且 Windows PowerShell 5.1 正常时才写入用户级 `CODEX_POWERSHELL_PATH`。要让已运行的 Codex 使用新环境变量需重启 Codex。
- 仅在 Windows PowerShell 5.1（`.NET Framework 4.x`）实测；PowerShell 7 未验证（脚本使用 5.1 兼容语法，理论上亦可运行，但 `Add-Type` 的 WinForms 组件在 PS7 需另行加载）。
