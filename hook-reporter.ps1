#requires -Version 5.1
<#
    Antigravity HUD - hook-reporter.ps1
    ---------------------------------------------------------------
    Receives one Antigravity hook event as JSON on stdin, folds it into
    %LOCALAPPDATA%\AntigravityHUD\sessions\<rootConversationId>.json and
    ALWAYS prints {} on stdout and exits 0 (fail-open, never blocks the agent).
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------------------
#  small helpers
# ---------------------------------------------------------------------------

function Get-Prop($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    if ($obj -is [System.Collections.IDictionary]) {
        if ($obj.Contains($name)) { return $obj[$name] }
        return $null
    }
    $p = $obj.PSObject.Properties[$name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Test-Prop($obj, [string]$name) {
    if ($null -eq $obj) { return $false }
    if ($obj -is [System.Collections.IDictionary]) { return $obj.Contains($name) }
    return ($null -ne $obj.PSObject.Properties[$name])
}

# ConvertFrom-Json in Windows PowerShell 5.1 rejects payloads larger than ~2 MB
# (write_file style tools can carry big arguments). Fall back to JavaScriptSerializer
# with an unlimited MaxJsonLength; Dictionaries are handled by Get-Prop.
function ConvertFrom-JsonLoose([string]$json) {
    try {
        return ($json | ConvertFrom-Json)
    } catch {
        try {
            Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
            $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $ser.MaxJsonLength = [int]::MaxValue
            $ser.RecursionLimit = 100
            return $ser.DeserializeObject($json)
        } catch { return $null }
    }
}

function ConvertTo-Hash($obj) {
    $h = @{}
    if ($null -ne $obj) {
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
    }
    return $h
}

function Get-UtcIso([DateTime]$t) {
    return $t.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-ShortText($s, [int]$max) {
    if ($null -eq $s) { return '' }
    $t = ([string]$s -replace '\s+', ' ').Trim()
    if ($t.Length -gt $max) { $t = $t.Substring(0, $max - 1) + [char]0x2026 }
    return $t
}

function Get-ShortHash([string]$s) {
    $sha = [Security.Cryptography.SHA1]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s))
    } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($bytes) -replace '-', '').Substring(0, 12).ToLowerInvariant()
}

function Get-LeafName($path) {
    if ($null -eq $path) { return '' }
    $p = ([string]$path).Trim().Trim('"')
    if (-not $p) { return '' }
    try {
        $p = $p.TrimEnd('\', '/')
        if (-not $p) { return '' }
        $leaf = Split-Path -Leaf $p
        if (-not $leaf) { $leaf = $p }
        return $leaf
    } catch { return '' }
}

# Friendly Chinese labels for well known Antigravity tool names
function Get-ActionLabel([string]$name) {
    $n = ''
    if ($name) { $n = $name.Trim().ToLowerInvariant() }
    if (-not $n) { return '' }
    if ($n -eq 'update_steps' -or $n -eq 'update_step' -or $n -eq 'update_todo' -or $n -eq 'update_todos') { return '更新任务清单' }
    if ($n -eq 'update_focus' -or $n -eq 'set_focus') { return '更新当前焦点' }
    if ($n -eq 'ask_question' -or $n -eq 'ask_user' -or $n -eq 'confirm') { return '等待你的确认' }
    if ($n -match '^(run_command|execute_command|run_terminal_cmd|run_shell_command|bash|shell|terminal|exec)$') { return '执行命令' }
    if ($n -match '^(edit_file|replace_file_content|multi_replace_file_content|apply_patch|patch_file|str_replace|replace_in_file|edit_notebook)$') { return '编辑文件' }
    if ($n -match '^(write_file|write_to_file|create_file|save_file)$') { return '写入文件' }
    if ($n -match '^(delete_file|remove_file|delete_path)$') { return '删除文件' }
    if ($n -match '^(read_file|view_file|open_file|cat|read_many_files)$') { return '读取文件' }
    if ($n -match '^(search_web|web_search|google_search|fetch_url|read_url_content|web_fetch)$') { return '联网检索' }
    if ($n -match '^(browse_page|open_url|browser_navigate|navigate|navigate_browser)$') { return '浏览网页' }
    if ($n -match '^(search_file|find_by_name|grep_search|search_code|list_dir|find_files|glob|ls|list_files|find_path)$') { return '搜索文件' }
    return $name
}

# Parses a toolCall.args object that contains a "steps" array (update_steps).
# done + skipped count as completed, in_progress is the current step.
function Get-StepsInfo($toolArgs) {
    if ($null -eq $toolArgs) { return $null }
    $stepsVal = $null
    if ($toolArgs -is [System.Collections.IDictionary]) {
        if ($toolArgs.Contains('steps')) { $stepsVal = $toolArgs['steps'] }
    } else {
        $sp = $toolArgs.PSObject.Properties['steps']
        if ($null -ne $sp) { $stepsVal = $sp.Value }
    }
    if ($null -eq $stepsVal) { return $null }
    $arr = @($stepsVal)
    $total = $arr.Count
    if ($total -eq 0) { return $null }

    $done = 0
    $inProg = ''
    $lastDone = ''
    $firstPending = ''
    foreach ($s in $arr) {
        $title = ''
        $st = ''
        if ($s -is [string]) {
            $title = [string]$s
            $st = 'pending'
        } elseif ($null -ne $s) {
            if ($s -is [System.Collections.IDictionary]) {
                if ($s.Contains('title') -and $null -ne $s['title']) { $title = [string]$s['title'] }
                elseif ($s.Contains('name') -and $null -ne $s['name']) { $title = [string]$s['name'] }
                if ($s.Contains('status') -and $null -ne $s['status']) { $st = ([string]$s['status']).ToLowerInvariant() }
            } else {
                $tp = $s.PSObject.Properties['title']
                if ($null -eq $tp) { $tp = $s.PSObject.Properties['name'] }
                if ($null -ne $tp -and $null -ne $tp.Value) { $title = [string]$tp.Value }
                $sp2 = $s.PSObject.Properties['status']
                if ($null -ne $sp2 -and $null -ne $sp2.Value) { $st = ([string]$sp2.Value).ToLowerInvariant() }
            }
        }
        $st = ($st -replace '[\s-]+', '_')
        if ($st -eq 'done' -or $st -eq 'completed' -or $st -eq 'complete' -or $st -eq 'skipped' -or $st -eq 'checked') {
            $done++
            if ($title) { $lastDone = $title }
        } elseif ($st -eq 'in_progress' -or $st -eq 'inprogress' -or $st -eq 'active' -or $st -eq 'current' -or $st -eq 'doing') {
            if (-not $inProg -and $title) { $inProg = $title }
        } else {
            if (-not $firstPending -and $title) { $firstPending = $title }
        }
    }
    $pct = [int][Math]::Round(($done * 100.0) / $total)
    $cur = $inProg
    if (-not $cur) { $cur = $lastDone }
    if (-not $cur) { $cur = $firstPending }
    return @{ Total = $total; Done = $done; Percent = $pct; Current = [string]$cur }
}

# ---------------------------------------------------------------------------
#  atomic state writer
# ---------------------------------------------------------------------------

function Write-StateAtomic([string]$dir, [string]$file, $state) {
    $json = $state | ConvertTo-Json -Depth 10 -Compress
    $leaf = Split-Path -Leaf $file
    $tmp = Join-Path $dir ($leaf + '.' + $PID + '.' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
    $enc = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($tmp, $json, $enc)
    try {
        $ok = $false
        for ($i = 0; $i -lt 4 -and -not $ok; $i++) {
            try {
                if ([IO.File]::Exists($file)) {
                    [IO.File]::Replace($tmp, $file, [NullString]::Value)
                } else {
                    [IO.File]::Move($tmp, $file)
                }
                $ok = $true
            } catch {
                Start-Sleep -Milliseconds 20
            }
        }
        if (-not $ok) {
            # last resort: best effort copy (still avoids partial content because tmp is complete)
            [IO.File]::Copy($tmp, $file, $true)
            $ok = $true
        }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Set-StateError($state, [string]$kind, [string]$msg, [string]$whenIso) {
    $state['status'] = 'error'
    $state['errorKind'] = $kind
    $state['errorMessage'] = $msg
    $state['completedAtUtc'] = $whenIso
    $state['currentAction'] = '执行出错'
    $state['modelCallActive'] = $false
    $state['modelCallSinceUtc'] = $null
    $state['activeSubagentIds'] = @()
    $state['activeSubagents'] = 0
}

# ---------------------------------------------------------------------------
#  main event processing
# ---------------------------------------------------------------------------

function Process-Hook([string]$raw) {
    $ev = ConvertFrom-JsonLoose $raw
    if ($null -eq $ev) { return }

    $eventName = [string](Get-Prop $ev 'hookEventName')
    if (-not $eventName) { return }
    if (@('SessionStart', 'PreInvocation', 'PostInvocation', 'PreToolUse', 'PostToolUse', 'Stop') -notcontains $eventName) { return }

    $convId = [string](Get-Prop $ev 'conversationId')
    $rootId = [string](Get-Prop $ev 'rootConversationId')
    if (-not $rootId -and -not $convId) { return }
    if (-not $rootId) { $rootId = $convId }
    if (-not $convId) { $convId = $rootId }
    $isSub = ($convId -ne $rootId)

    $safe = ($rootId -replace '[^A-Za-z0-9._-]', '_')
    if (-not $safe) { $safe = 'session' }
    if ($safe.Length -gt 64) { $safe = $safe.Substring(0, 40) + '_' + (Get-ShortHash $rootId) }

    $baseDir = $PSScriptRoot
    if ($env:ANTIGRAVITY_HUD_DATA) { $baseDir = [IO.Path]::GetFullPath($env:ANTIGRAVITY_HUD_DATA) }
    $sessionsDir = Join-Path $baseDir 'sessions'
    [void][IO.Directory]::CreateDirectory($sessionsDir)
    $file = Join-Path $sessionsDir ($safe + '.json')

    # ---- event payload pieces ----
    $toolName = ''
    $toolId = ''
    $toolArgs = $null
    $tc = Get-Prop $ev 'toolCall'
    if ($null -ne $tc) {
        $toolName = [string](Get-Prop $tc 'name')
        $toolId = [string](Get-Prop $tc 'id')
        $toolArgs = Get-Prop $tc 'args'
        if ($toolArgs -is [string] -and $toolArgs) {
            $toolArgs = ConvertFrom-JsonLoose $toolArgs
        }
    }
    $lastUserInput = [string](Get-Prop $ev 'lastUserInput')
    $modelName = [string](Get-Prop $ev 'modelName')

    $project = ''
    $ws = Get-Prop $ev 'workspacePaths'
    if ($null -ne $ws) {
        if ($ws -is [string]) { $ws = @($ws) }
        foreach ($w in @($ws)) { if ($w) { $project = Get-LeafName $w; break } }
    }
    if (-not $project) {
        $cwd = Get-Prop $ev 'cwd'
        if ($cwd) { $project = Get-LeafName $cwd }
    }

    # ---- serialize per conversation ----
    $mtxName = 'Local\AGHUD_hook_' + (Get-ShortHash $safe)
    $mtx = New-Object System.Threading.Mutex($false, $mtxName)
    $gained = $false
    try {
        try { $gained = $mtx.WaitOne(450) } catch [System.Threading.AbandonedMutexException] { $gained = $true }

        $now = [DateTime]::UtcNow
        $nowIso = Get-UtcIso $now

        # ---- load existing state (tolerate corrupt / missing file) ----
        $state = $null
        if ([IO.File]::Exists($file)) {
            try {
                $txt = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
                if (-not [string]::IsNullOrWhiteSpace($txt)) {
                    $parsed = $txt | ConvertFrom-Json
                    if ($null -ne $parsed) { $state = ConvertTo-Hash $parsed }
                }
            } catch { $state = $null }
        }
        if ($null -eq $state -or -not ($state -is [System.Collections.IDictionary])) { $state = $null }

        if ($null -eq $state) {
            $state = [ordered]@{
                rootConversationId  = $rootId
                projectName         = $project
                title               = ''
                titleLocked         = $false
                status              = 'running'
                progressMode        = 'indeterminate'
                percent             = 0
                stepsDone           = $null
                stepsTotal          = $null
                currentAction       = ''
                pendingToolId       = $null
                pendingToolName     = $null
                pendingToolSinceUtc = $null
                startedAtUtc        = $nowIso
                updatedAtUtc        = $nowIso
                completedAtUtc      = $null
                activeSubagents     = 0
                activeSubagentIds   = @()
                lastEventName       = ''
                lastUserInput       = ''
                modelName           = ''
                terminationReason    = $null
                errorMessage         = $null
                errorKind            = $null
                source               = 'antigravity'
                modelCallActive      = $false
                modelCallSinceUtc    = $null
                lastInvocationNum    = $null
                lastModelResponseUtc = $null
            }
        }

        if (-not $state['source']) { $state['source'] = 'antigravity' }

        # old state files predate titleLocked: keep whatever title they already have
        if ($null -eq $state['titleLocked']) { $state['titleLocked'] = [bool]$state['title'] }
        $prevEventName = [string]$state['lastEventName']
        $prevInput = [string]$state['lastUserInput']

        # ---- common field updates ----
        if ($project -and -not $isSub) { $state['projectName'] = $project }
        elseif ($project -and -not $state['projectName']) { $state['projectName'] = $project }
        if ($modelName) { $state['modelName'] = $modelName }
        # a brand-new conversation (SessionStart) may pick a new task title
        if (-not $isSub -and $eventName -eq 'SessionStart') { $state['titleLocked'] = $false; $state['title'] = '' }
        if (-not $isSub -and $lastUserInput) {
            # v2.0: the task title is only taken from the FIRST instruction (or after SessionStart);
            # follow-up prompts in the same conversation never overwrite it (they only refresh lastUserInput).
            if (-not [bool]$state['titleLocked']) {
                $shortTitle = Get-ShortText $lastUserInput 64
                if ($shortTitle) { $state['title'] = $shortTitle; $state['titleLocked'] = $true }
            }
            $state['lastUserInput'] = Get-ShortText $lastUserInput 200
        }
        if (-not $state['title']) {
            $state['title'] = if ($state['projectName']) { [string]$state['projectName'] } else { 'Antigravity 任务' }
        }

        $newInput = ($lastUserInput -and ((Get-ShortText $lastUserInput 200) -ne $prevInput))
        $clearPending = {
            $state['pendingToolId'] = $null
            $state['pendingToolName'] = $null
            $state['pendingToolSinceUtc'] = $null
        }

        if ($isSub) {
            # -------- sub-agent events: merge quietly into the root conversation --------
            $ids = @()
            foreach ($x in @($state['activeSubagentIds'])) { if ($x) { $ids += [string]$x } }
            if ($eventName -eq 'Stop') {
                $ids = @($ids | Where-Object { $_ -ne $convId })
            } else {
                if ($ids -notcontains $convId) { $ids += $convId }
            }
            $state['activeSubagentIds'] = @($ids)
            $state['activeSubagents'] = @($ids).Count
            if ($state['status'] -eq 'completed' -or $state['status'] -eq 'error' -or $state['status'] -eq 'idle') {
                $state['status'] = 'running'
                $state['completedAtUtc'] = $null
            }
            if ($eventName -eq 'SessionStart' -and -not $state['title']) { $state['title'] = '子代理任务' }
        }
        elseif ($eventName -eq 'SessionStart') {
            & $clearPending
            $state['status'] = 'running'
            $state['progressMode'] = 'indeterminate'
            $state['percent'] = 0
            $state['stepsDone'] = $null
            $state['stepsTotal'] = $null
            $state['startedAtUtc'] = $nowIso
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            $state['lastInvocationNum'] = $null
            $state['lastModelResponseUtc'] = $null
            $state['activeSubagentIds'] = @()
            $state['activeSubagents'] = 0
            $state['currentAction'] = '会话已启动'
        }
        elseif ($eventName -eq 'PreInvocation') {
            # PreInvocation fires before EVERY model call: invocationNum = 0 starts a new turn,
            # 1, 2, ... are follow-up model calls inside the same turn (after tool results).
            $invNumRaw = Get-Prop $ev 'invocationNum'
            $isFirstInvocation = $false
            if ($null -ne $invNumRaw) {
                try {
                    $invNumInt = [int]$invNumRaw
                    $state['lastInvocationNum'] = $invNumInt
                    if ($invNumInt -eq 0) { $isFirstInvocation = $true }
                } catch { }
            }
            $newTurn = ($prevEventName -eq 'Stop' -or $prevEventName -eq '' -or $newInput -or $isFirstInvocation)
            & $clearPending
            $state['status'] = 'running'
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['modelCallActive'] = $true
            $state['modelCallSinceUtc'] = $nowIso
            if ($newTurn) {
                $state['progressMode'] = 'indeterminate'
                $state['percent'] = 0
                $state['stepsDone'] = $null
                $state['stepsTotal'] = $null
                $state['startedAtUtc'] = $nowIso
            }
            $state['currentAction'] = '思考中...'
        }
        elseif ($eventName -eq 'PostInvocation') {
            # Model call returned. PreInvocation -> PostInvocation is the window where a dead
            # network / hanging request would otherwise look like an endless "思考中...".
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            $state['lastModelResponseUtc'] = $nowIso
            $inv2 = Get-Prop $ev 'invocationNum'
            if ($null -ne $inv2) { try { $state['lastInvocationNum'] = [int]$inv2 } catch { } }
            if ($state['status'] -ne 'running' -and $state['status'] -ne 'error') { $state['status'] = 'running' }
            if ($state['status'] -eq 'running') { $state['completedAtUtc'] = $null }
        }
        elseif ($eventName -eq 'PreToolUse') {
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            if ($toolName -eq 'ask_question') {
                $state['status'] = 'waiting_user'
                $state['currentAction'] = '等待你的确认'
            } else {
                $state['status'] = 'running'
            }
            $state['pendingToolId'] = if ($toolId) { $toolId } else { $null }
            $state['pendingToolName'] = if ($toolName) { $toolName } else { $null }
            $state['pendingToolSinceUtc'] = $nowIso

            if ($toolName -eq 'update_steps' -or $toolName -eq 'update_todo' -or $toolName -eq 'update_todos') {
                $info = Get-StepsInfo $toolArgs
                if ($null -ne $info) {
                    $state['progressMode'] = 'determinate'
                    $state['percent'] = [int]$info.Percent
                    $state['stepsDone'] = [int]$info.Done
                    $state['stepsTotal'] = [int]$info.Total
                    if ($info.Current) { $state['currentAction'] = [string]$info.Current } else { $state['currentAction'] = '更新任务清单' }
                } else {
                    $state['currentAction'] = '更新任务清单'
                }
            } elseif ($toolName -eq 'update_focus') {
                $focus = ''
                if ($null -ne $toolArgs) {
                    $fvv = Get-Prop $toolArgs 'focus'
                    if ($null -ne $fvv) { $focus = [string]$fvv }
                    if (-not $focus) {
                        $ftv = Get-Prop $toolArgs 'text'
                        if ($null -ne $ftv) { $focus = [string]$ftv }
                    }
                }
                $focus = Get-ShortText $focus 80
                if ($focus) { $state['currentAction'] = $focus } else { $state['currentAction'] = '更新当前焦点' }
            } elseif ($toolName -eq 'ask_question') {
                $state['currentAction'] = '等待你的确认'
            } else {
                $label = Get-ActionLabel $toolName
                if ($label) { $state['currentAction'] = $label }
            }
        }
        elseif ($eventName -eq 'PostToolUse') {
            $state['status'] = 'running'
            $state['completedAtUtc'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            & $clearPending
            $errText = Get-Prop $ev 'error'
            $hasErr = ($null -ne $errText -and ([string]$errText).Trim() -ne '')

            if ($toolName -eq 'update_steps' -or $toolName -eq 'update_todo' -or $toolName -eq 'update_todos') {
                $info = Get-StepsInfo $toolArgs
                if ($null -ne $info) {
                    $state['progressMode'] = 'determinate'
                    $state['percent'] = [int]$info.Percent
                    $state['stepsDone'] = [int]$info.Done
                    $state['stepsTotal'] = [int]$info.Total
                    if ($info.Current) { $state['currentAction'] = [string]$info.Current }
                }
            } elseif ($toolName -eq 'update_focus') {
                if ($null -ne $toolArgs) {
                    $fvv2 = Get-Prop $toolArgs 'focus'
                    if ($null -ne $fvv2) {
                        $focus = Get-ShortText ([string]$fvv2) 80
                        if ($focus) { $state['currentAction'] = $focus }
                    }
                }
            } elseif ($toolName -eq 'ask_question') {
                $state['currentAction'] = '已收到回复，继续执行'
            } elseif ($hasErr) {
                $label = Get-ActionLabel $toolName
                if (-not $label) { $label = '工具' }
                $state['currentAction'] = $label + '失败，正在处理'
            }
        }
        elseif ($eventName -eq 'Stop') {
            & $clearPending
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            $term = [string](Get-Prop $ev 'terminationReason')
            if (-not $term) { $term = 'NO_TOOL_CALL' }
            $errText = ([string](Get-Prop $ev 'error')).Trim()
            $hasErr = ($errText -ne '')
            if (Test-Prop $ev 'fullyIdle') { $fullyIdle = [bool](Get-Prop $ev 'fullyIdle') } else { $fullyIdle = $true }

            $state['terminationReason'] = $term
            if ($term -eq 'MAX_INVOCATIONS') {
                Set-StateError $state 'limit' '已达到最大调用次数 (MAX_INVOCATIONS)' $nowIso
            } elseif ($term -eq 'MAX_FORCED_INVOCATIONS') {
                Set-StateError $state 'limit' '已达到强制续跑上限 (MAX_FORCED_INVOCATIONS)' $nowIso
            } elseif ($term -eq 'MAX_TOKEN_BUDGET_EXCEEDED') {
                Set-StateError $state 'limit' '已达到 Token 预算上限 (MAX_TOKEN_BUDGET_EXCEEDED)' $nowIso
            } elseif ($term -eq 'ERROR' -or $hasErr) {
                # Execution terminated due to an error - network timeouts / DNS / connection failures arrive here.
                $kind = 'error'
                $low = ($term + ' ' + $errText).ToLowerInvariant()
                if ($low -match '(timeout|timed out|timedout|deadline exceeded|deadline_exceeded|deadlineexceeded|etimedout|gateway timeout|request timeout|context deadline|超时)') {
                    $kind = 'timeout'
                } elseif ($low -match '(econnreset|econnrefused|econnaborted|enotfound|eai_again|ehostunreach|enetunreach|epipe|socket hang up|network|fetch failed|dns|getaddrinfo|tls handshake|ssl|proxy|connection reset|connection refused|connection closed|connection aborted|temporarily unavailable|service unavailable|bad gateway|too many requests|rate limit|quota exceeded|429|502|503|504)') {
                    $kind = 'network'
                }
                $shortErr = Get-ShortText $errText 110
                if ($kind -eq 'timeout') {
                    if ($shortErr) { $msg = '网络超时: ' + $shortErr } else { $msg = '网络超时，请求未完成' }
                } elseif ($kind -eq 'network') {
                    if ($shortErr) { $msg = '网络异常: ' + $shortErr } else { $msg = '网络异常，请求失败' }
                } else {
                    if ($shortErr) { $msg = $shortErr } else { $msg = '发生错误' }
                }
                Set-StateError $state $kind $msg $nowIso
            } elseif ($term -eq 'USER_CANCELED') {
                $state['status'] = 'error'
                $state['errorKind'] = 'canceled'
                $state['completedAtUtc'] = $nowIso
                $state['errorMessage'] = '已取消'
                $state['currentAction'] = '已取消'
                $state['activeSubagentIds'] = @()
                $state['activeSubagents'] = 0
            } elseif ($term -eq 'NO_TOOL_CALL' -or $term -eq 'TERMINAL_STEP_TYPE' -or $term -eq 'TERMINAL_CUSTOM_HOOK' -or $term -eq 'INJECTED_RESPONSE') {
                if ($fullyIdle) {
                    $state['status'] = 'completed'
                    $state['percent'] = 100
                    $state['completedAtUtc'] = $nowIso
                    $state['errorMessage'] = $null
                    $state['errorKind'] = $null
                    $state['currentAction'] = '已完成'
                    $state['activeSubagentIds'] = @()
                    $state['activeSubagents'] = 0
                } else {
                    $state['status'] = 'running'
                    $state['completedAtUtc'] = $null
                    $state['currentAction'] = '后台任务运行中...'
                }
            } else {
                if ($fullyIdle) {
                    $state['status'] = 'completed'
                    $state['percent'] = 100
                    $state['completedAtUtc'] = $nowIso
                    $state['errorMessage'] = $null
                    $state['errorKind'] = $null
                    $state['currentAction'] = '已完成'
                    $state['activeSubagentIds'] = @()
                    $state['activeSubagents'] = 0
                } else {
                    $state['status'] = 'running'
                    $state['completedAtUtc'] = $null
                    $state['currentAction'] = '后台任务运行中...'
                }
            }
        }

        $state['lastEventName'] = $eventName
        $state['updatedAtUtc'] = $nowIso
        if ($null -eq $state['activeSubagentIds']) { $state['activeSubagentIds'] = @() }

        Write-StateAtomic $sessionsDir $file $state
    } finally {
        if ($gained) { try { $mtx.ReleaseMutex() } catch { } }
        try { $mtx.Dispose() } catch { }
    }
}

# ---------------------------------------------------------------------------
#  entry point - fail open no matter what
# ---------------------------------------------------------------------------

$rawIn = ''
try {
    $stdin = [Console]::OpenStandardInput()
    $reader = New-Object IO.StreamReader($stdin, [Text.Encoding]::UTF8, $true)
    $rawIn = $reader.ReadToEnd()
    $reader.Dispose()
} catch { $rawIn = '' }

if (-not [string]::IsNullOrWhiteSpace($rawIn)) {
    try { $null = Process-Hook $rawIn } catch { }
}

try { [Console]::Out.Write('{}') } catch { }
exit 0
