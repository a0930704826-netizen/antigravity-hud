# Antigravity HUD — 极简横条任务进度悬浮窗

专为 Windows 下的 Google Antigravity 设计的轻量桌面置顶迷你横条悬浮窗：**原生 Hooks + PowerShell 5.1 + WPF**，零编译依赖，Win10/11 开箱即用。

- 纯事件驱动：Hooks 写入单会话状态文件，HUD 用 `FileSystemWatcher` + 定时器实时渲染，**零轮询、不烧 Token**
- **绝不抢键盘焦点**：`WS_EX_NOACTIVATE + WS_EX_TOOLWINDOW`，不出现在 Alt+Tab / 任务栏
- 双进度模式：`update_steps` 精确百分比（实心进度条 + `60%`）／无清单时流动高光条 + `mm:ss` 计时
- 多任务：主横条优先显示 `waiting_user`，带 `+N` 角标；悬停 350ms 或单击横条 → 向上展开任务列表
- 轻柔提示：状态灯/边框呼吸、状态跃迁（`waiting_user` / `completed`）轻提示音（可一键静音、同会话 10s 防刷屏）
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

> 截图为实机运行捕获（测试沙箱 `%LOCALAPPDATA%` 下注入模拟 Hook 事件）。空闲淡出效果见 `screenshots/05-idle-faded.png`。

## 目录结构

```text
AntigravityHUD/
├── install.ps1            # 一键安装：复制文件、安全合并 ~/.gemini/config/hooks.json、可选快捷方式/开机自启、启动 HUD
├── uninstall.ps1          # 一键卸载：停止悬浮窗、仅移除 hooks.json 中的 antigravity-hud 键、删除快捷方式与文件
├── hook-reporter.ps1      # Hook 接收脚本：stdin JSON → 解析状态与百分比 → 原子写 sessions/<rootConversationId>.json → 输出 {} 并 exit 0
├── antigravity-hud.ps1    # WPF 悬浮窗主程序：单实例互斥锁、托盘图标、FileSystemWatcher、动画、提示音、拖动/展开
├── launch-hud.vbs         # 无黑框静默启动器（wscript → powershell -WindowStyle Hidden -STA）
├── config.default.json    # 默认配置
├── README.md
└── screenshots/           # 实机运行截图
```

运行时数据位于 `%LOCALAPPDATA%AntigravityHUD\`：

```text
%LOCALAPPDATA%AntigravityHUD├── sessions<rootConversationId>.json   # 每个主会话一个状态文件（子代理事件归并到主会话）
├── config.json                          # 用户配置（位置、静音等；不存在时由默认配置生成）
└── hud-debug.log                        # 仅当 config.json 中 "debug": true 时生成
```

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

1. 将运行文件复制到 `%LOCALAPPDATA%AntigravityHUD`；已存在的 `config.json` 会保留。
2. 读取 `%USERPROFILE%.geminiconfighooks.json`：
   - 若文件存在且是合法 JSON 对象 → **仅新增/更新 `"antigravity-hud"` 键**，其他 Hook/配置原样保留，并在写入前生成 `hooks.json.bak-<时间戳>` 备份；
   - 若现有文件不是合法 JSON → 报错退出，**不修改任何内容**；
   - 写入使用临时文件 + 原子替换（UTF-8 无 BOM）。
3. 写入的 Hook 条目与设计一致（`SessionStart` / `PreInvocation` / `PreToolUse` / `PostToolUse` / `Stop`，`timeout: 5`，`PreToolUse`/`PostToolUse` 带 `"matcher": "*"` + `hooks` 数组）。
   Hook 命令中的脚本路径写成**安装后的绝对路径**（例如 `...\AppData\Local\AntigravityHUD\hook-reporter.ps1`），不依赖 `%LOCALAPPDATA%` 是否会被 Antigravity 展开。
4. `-DesktopShortcut` / `-AutoStart` 为可选开关；默认不创建任何快捷方式。
5. 默认通过 `wscript.exe launch-hud.vbs` 静默启动 HUD（命名互斥锁保护，不会出现第二个悬浮窗）。

> 安装脚本支持 `-TargetDir <dir>`、`-HooksPath <file>` 参数，便于在隔离目录中测试。

## 卸载

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1

# 保留 config.json 与 sessions，仅移除程序文件
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -KeepData

# 完全不触碰 hooks.json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -KeepHooks
```

卸载脚本会：停止由安装目录启动的 HUD 进程 → 仅从 `hooks.json` 移除 `"antigravity-hud"` 键（先备份，其他 Hook 完好）→ 删除安装脚本创建的快捷方式 → 删除安装目录。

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
| `panelGap` | `6` | 展开面板与胶囊的间距 |
| `panelMaxHeight` | `260` | 展开面板最大高度，超出出现滚动条 |
| `position` | `null` | 拖动后保存的 `{ "left": x, "top": y }`（收起态左上角，DIP）；`null` = 右下角 |
| `debug` | （不写入默认文件） | `true` 时向 `hud-debug.log` 写调试日志 |

## 状态机与进度规则（实现说明）

**状态**：`waiting_user` → 橙色 `#F59E0B`；`running` → 青蓝 `#38BDF8`；`completed` → 翠绿 `#22C55E`；`error` → 红 `#EF4444`；`USER_CANCELED` 以暗灰 `#6B7280` 展示；`idle` → 灰 `#94A3B8`。

- `hook-reporter.ps1` 写入：`SessionStart` → running；`PreInvocation` → running + `思考中...`（新的一轮对话会重置进度为 indeterminate）；`PreToolUse` → running（`ask_question` 直接 waiting_user）；`PostToolUse` → running 并清除 pending；`Stop` 按 `terminationReason` + `fullyIdle` 落为 completed / error / running（后台任务仍在跑）。
- **审批超时**：`PreToolUse` 记录 `pendingToolId / pendingToolName / pendingToolSinceUtc`；HUD 每次 tick 判断 —— 若 `pendingToolName` 属于 `approvalTools` 且等待超过 `approvalWaitSeconds` → 该会话的有效状态变为 `waiting_user`（状态灯 + 边框橙色呼吸 + 轻提示音），收到对应 `PostToolUse` 后立即恢复 `running`。
- **精确模式**：`update_steps` 的 `args.steps` 数组中 `done`（及 `completed`/`skipped`）计入完成数，`percent = Round(done * 100 / total)`；当前步骤取第一个 `in_progress` 的 `title`（否则最后一条 done / 第一条 pending）。收起态显示 `60%`，展开行显示 `60% (3/5)`，底部进度条按百分比实心填充。
- **流动模式**：本轮未出现 `update_steps` 时为 `indeterminate`：底部为平滑往返的流动高光条，右侧显示当前动作（`update_focus` 的 `focus` 优先，否则工具名映射：`run_command` → 执行命令、`edit_file` → 编辑文件、`search_web` → 联网检索、`PreInvocation` → 思考中... 等）+ 实时耗时 `mm:ss`。
- **完成**：`Stop (fullyIdle: true)` 无论哪种模式统一显示 `100%` 绿色满条；播放一次提示音并在 `idleFadeSeconds` 后淡出。
- **子代理**：`conversationId != rootConversationId` 的事件只更新主会话文件的 `activeSubagents / activeSubagentIds` 与时间戳，不覆盖主任务标题/进度，也不会产生额外悬浮窗行。
- **排序**：`waiting_user` → `running` → 最近 `completed` / `error`；角标 `+N` = 列表中除主任务外的任务数。
- **提示音**：只在状态跃迁为 `waiting_user` / `completed` 时触发（HUD 启动时已存在的状态作为基线，不补响）；同会话 10 秒内不重复；`muted` 时不响。

## 交互

| 操作 | 行为 |
| --- | --- |
| 鼠标悬停横条 350ms | 向上展开任务列表（面板底边与胶囊间距 6px） |
| 单击横条 | 立即展开任务列表 |
| 鼠标移出窗口 500ms | 自动收起 |
| 按住横条拖动 | 任意移动，松手后位置保存到 `config.json` |
| 点击展开列表中的某一行 | 查找并激活 Antigravity 主窗口到前台 |
| 面板右上角小喇叭 | 切换静音（图标随状态变化并持久化） |
| 托盘右键 | 展开/收起任务列表、静音提示音、重置到右下角、退出 |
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
| Stop 语义 | ✅ `fullyIdle:true + NO_TOOL_CALL` → `completed`、`percent=100`、提示音一次；`fullyIdle:false` → 保持 `running`（后台任务运行中...）；`ERROR` / `USER_CANCELED` → `error`（取消为暗灰） |
| 多任务 & 展开 | ✅ 同时存在 waiting_user + running + completed 时主横条优先显示 waiting_user 并带 `+2` 角标；悬停 350ms 展开，列表按 waiting → running → 最近 completed 排序；移出 500ms 自动收起；6 个任务时面板封顶 260px 并出现滚动条 |
| 点击任务行唤起 Antigravity | ✅ 用同名测试窗口验证：点击行后系统前台窗口句柄切换为目标 Antigravity 窗口（debug 日志 `activate: True`）；HUD 自身从未成为前台窗口 |
| 静音 & 持久化 | ✅ 点击面板小喇叭：`config.json` 中 `muted` 变为 `true`（图标切换为静音）；静音期间状态跃迁日志有 `transition ... -> completed` 但无 `sound` 记录；再次点击恢复 `false` |
| 空闲淡出 | ✅ 所有会话 completed 后超过 `idleFadeSeconds` 且鼠标不在窗口上 → 胶囊整体淡出至 0.25（截图 05）；鼠标移入立即恢复不透明度并可展开；新事件到达立即恢复 |
| 无会话时不占位 | ✅ 启动时若没有会话文件，窗口保持 Win32 隐藏（`IsWindowVisible = False`），不会在右下角留下不可见的点击拦截层；收到首个事件后自动出现 |
| Hooks 安全合并 / 清理 | ✅ 在含无关 Hook（含中文、嵌套数组）的 `hooks.json` 上重复安装：仅 `antigravity-hud` 键新增/更新，其余内容逐字节语义一致；卸载后与原文件语义完全相等；非法 JSON 时安装报错且原文件不变；`-DesktopShortcut -AutoStart` 创建的快捷方式卸载时被清除 |
| 高 DPI | ⚠️ 本机为 100%（96 DPI），未能在 125%/150% 下实机验证；布局全部使用 WPF DIP 与 `SystemParameters.WorkArea / VirtualScreen*`，不含硬编码像素坐标，预期一致贴合工作区右下角 |

## 设计取舍与已知限制

- **空闲淡出形态**：设计允许「降透明度至 0.25 **或** 缩成 6×48 边缘条」二选一，本实现采用**淡出至 `idleOpacity`（默认 0.25）**，悬停立即恢复；未实现边缘条形态。
- **Hook 命令路径**：`install.ps1` 写入绝对路径而非 `%LOCALAPPDATA%\...`，避免宿主不展开环境变量时 Hook 失效；如需与设计示例字面一致，可手工编辑 `hooks.json`。
- **展开列表范围**：仅显示活跃任务 + `recentMinutes`（默认 30 分钟）内结束的任务，避免隔夜残留；会话文件本身保留 `retentionHours`（默认 24 小时）后清理。
- **面板滚动条**：超出 `panelMaxHeight` 时使用系统默认 WPF 滚动条（浅色），仅任务较多时出现。
- **提示音**：使用 `[System.Media.SystemSounds]::Asterisk`，受系统音量/静音/声音方案影响；不弹 Windows Toast。
- **点击任务行的窗口识别**：枚举可见顶层窗口，按进程名包含 `antigravity`（+4）、标题包含 `Antigravity`（+3）、`Chrome_WidgetWin` 类（+1）打分，≥3 且最高分者被激活（恢复最小化 + `SetForegroundWindow`）；若 Antigravity 未运行则静默忽略。
- **PowerShell 5.1 大负载**：`hook-reporter.ps1` 先尝试 `ConvertFrom-Json`，超过其 ~2MB 限制时自动回退到 `JavaScriptSerializer`（`MaxJsonLength = int.MaxValue`），已用 3MB `write_file` 负载实测通过。
- 仅在 Windows PowerShell 5.1（`.NET Framework 4.x`）实测；PowerShell 7 未验证（脚本使用 5.1 兼容语法，理论上亦可运行，但 `Add-Type` 的 WinForms 组件在 PS7 需另行加载）。
