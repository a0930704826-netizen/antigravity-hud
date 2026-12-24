#requires -Version 5.1
<#
    Antigravity HUD - codex-hook-reporter.ps1
    ---------------------------------------------------------------
    OpenAI Codex (CLI / desktop app) hook receiver. Translates Codex hook events
    (hook_event_name / session_id / tool_name / tool_input / ...) into the same
    session JSON schema the HUD already renders for Antigravity.
    Always prints {} on stdout and exits 0 (fail-open, never blocks Codex).
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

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

function ConvertTo-Hash($obj) {
    $h = @{}
    if ($null -ne $obj) {
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
    }
    return $h
}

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
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($bytes) -replace '-', '').Substring(0, 12).ToLowerInvariant()
}

function Get-LeafName($p) {
    if ($null -eq $p) { return '' }
    $s = ([string]$p).Trim().Trim('"')
    if (-not $s) { return '' }
    try {
        $s = $s.TrimEnd('\', '/')
        if (-not $s) { return '' }
        $leaf = Split-Path -Leaf $s
        if (-not $leaf) { $leaf = $s }
        return $leaf
    } catch { return '' }
}

function Get-CodexActionLabel([string]$name) {
    $n = ''
    if ($name) { $n = $name.Trim().ToLowerInvariant() }
    if (-not $n) { return '' }
    if ($n -like '*update_plan*' -or $n -like '*update_todo*') { return '更新任务清单' }
    if ($n -match '^(exec_command|shell|container\.exec|run_command|execute_command|bash|terminal|exec)$' -or $n -match '^functions\.(exec_command|shell)$') { return '执行命令' }
    if ($n -match '^(write_stdin|send_input|terminal_input)$' -or $n -match '^functions\.write_stdin$') { return '交互输入' }
    if ($n -match '^(apply_patch|edit_file|write_file|create_file|patch|str_replace.*)$' -or $n -match '^functions\.(apply_patch|exec_command)$') { return '编辑文件' }
    if ($n -match '^(view_image|read_image|screenshot)$' -or $n -match '^functions\.view_image$') { return '查看图片' }
    if ($n -match '^(read_file|open_file|cat)$') { return '读取文件' }
    if ($n -match '(^|__|\.)js$' -or $n -match 'node_repl') { return '执行代码' }
    if ($n -match 'web_search|search_web') { return '联网检索' }
    if ($n -match '^(list_dir|list_files|ls|find_files|grep|search|glob)') { return '搜索文件' }
    return $name
}

# Parses Codex "update_plan" tool input: { plan: [ { step, status } ] } (also tolerates steps/todos/items)
function Get-PlanInfo($toolInput) {
    if ($null -eq $toolInput) { return $null }
    $arrVal = $null
    foreach ($key in @('plan', 'steps', 'todos', 'items')) {
        $v = Get-Prop $toolInput $key
        if ($null -ne $v) { $arrVal = $v; break }
    }
    if ($null -eq $arrVal) { return $null }
    $arr = @($arrVal)
    $total = $arr.Count
    if ($total -eq 0) { return $null }
    $done = 0; $inProg = ''; $lastDone = ''; $firstPending = ''
    foreach ($it in $arr) {
        $title = ''; $st = ''
        if ($it -is [string]) {
            $title = [string]$it; $st = 'pending'
        } elseif ($null -ne $it) {
            foreach ($tk in @('step', 'title', 'name', 'text', 'content')) {
                $tv = Get-Prop $it $tk
                if ($null -ne $tv -and [string]$tv) { $title = [string]$tv; break }
            }
            $sv = Get-Prop $it 'status'
            if ($null -ne $sv) { $st = ([string]$sv).ToLowerInvariant() }
        }
        $st = ($st -replace '[\s-]+', '_')
        if ($st -eq 'completed' -or $st -eq 'complete' -or $st -eq 'done' -or $st -eq 'skipped' -or $st -eq 'cancelled' -or $st -eq 'canceled') {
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
                if ([IO.File]::Exists($file)) { [IO.File]::Replace($tmp, $file, [NullString]::Value) } else { [IO.File]::Move($tmp, $file) }
                $ok = $true
            } catch { Start-Sleep -Milliseconds 20 }
        }
        if (-not $ok) { [IO.File]::Copy($tmp, $file, $true) }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Process-Hook([string]$raw) {
    $ev = ConvertFrom-JsonLoose $raw
    if ($null -eq $ev) { return }

    $eventName = [string](Get-Prop $ev 'hook_event_name')
    if (-not $eventName) { $eventName = [string](Get-Prop $ev 'hookEventName') }
    if (-not $eventName) { return }
    if (@('UserPromptSubmit', 'PermissionRequest', 'PreToolUse', 'PostToolUse', 'Stop', 'Interrupt', 'SubagentStart', 'SubagentStop') -notcontains $eventName) { return }

    $sid = [string](Get-Prop $ev 'session_id')
    if (-not $sid) { $sid = [string](Get-Prop $ev 'sessionId') }
    if (-not $sid) { return }

    $safe = ($sid -replace '[^A-Za-z0-9._-]', '_')
    if (-not $safe) { $safe = 'session' }
    if ($safe.Length -gt 64) { $safe = $safe.Substring(0, 40) + '_' + (Get-ShortHash $sid) }

    $baseDir = $PSScriptRoot
    if ($env:ANTIGRAVITY_HUD_DATA) { $baseDir = [IO.Path]::GetFullPath($env:ANTIGRAVITY_HUD_DATA) }
    $sessionsDir = Join-Path $baseDir 'sessions'
    [void][IO.Directory]::CreateDirectory($sessionsDir)
    $file = Join-Path $sessionsDir ('codex-' + $safe + '.json')

    $mtxName = 'Local\AGHUD_codexhook_' + (Get-ShortHash $safe)
    $mtx = New-Object System.Threading.Mutex($false, $mtxName)
    $gained = $false
    try {
        try { $gained = $mtx.WaitOne(450) } catch [System.Threading.AbandonedMutexException] { $gained = $true }

        $now = [DateTime]::UtcNow
        $nowIso = Get-UtcIso $now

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
                rootConversationId   = $sid
                projectName          = ''
                title                = ''
                titleLocked          = $false
                status               = 'running'
                progressMode         = 'indeterminate'
                percent              = 0
                stepsDone            = $null
                stepsTotal           = $null
                currentAction        = ''
                pendingToolId        = $null
                pendingToolName      = $null
                pendingToolSinceUtc  = $null
                startedAtUtc         = $nowIso
                updatedAtUtc         = $nowIso
                completedAtUtc       = $null
                activeSubagents      = 0
                activeSubagentIds    = @()
                lastEventName        = ''
                lastUserInput        = ''
                modelName            = ''
                terminationReason    = $null
                errorMessage         = $null
                errorKind            = $null
                modelCallActive      = $false
                modelCallSinceUtc    = $null
                lastModelResponseUtc = $null
                turnId               = ''
                source               = 'codex'
            }
        }

        if ($null -eq $state['titleLocked']) { $state['titleLocked'] = [bool]$state['title'] }
        $project = Get-LeafName (Get-Prop $ev 'cwd')
        if ($project) { $state['projectName'] = $project }
        $modelName = [string](Get-Prop $ev 'model')
        if ($modelName) { $state['modelName'] = $modelName }
        $turnId = [string](Get-Prop $ev 'turn_id')
        if ($turnId) { $state['turnId'] = $turnId }
        $state['source'] = 'codex'

        $clearPending = {
            $state['pendingToolId'] = $null
            $state['pendingToolName'] = $null
            $state['pendingToolSinceUtc'] = $null
        }

        if ($eventName -eq 'SubagentStart' -or $eventName -eq 'SubagentStop') {
            # Sub-agent activity is folded into the parent Codex session (no extra HUD row)
            $agentId = [string](Get-Prop $ev 'agent_id')
            if (-not $agentId) { $agentId = [string](Get-Prop $ev 'agent_type') }
            $ids = @()
            foreach ($x in @($state['activeSubagentIds'])) { if ($x) { $ids += [string]$x } }
            if ($eventName -eq 'SubagentStart') {
                if ($agentId -and ($ids -notcontains $agentId)) { $ids += $agentId }
            } else {
                if ($agentId) { $ids = @($ids | Where-Object { $_ -ne $agentId }) }
            }
            $state['activeSubagentIds'] = @($ids)
            $state['activeSubagents'] = @($ids).Count
            if ($state['status'] -eq 'completed' -or $state['status'] -eq 'error' -or $state['status'] -eq 'idle') {
                $state['status'] = 'running'
                $state['completedAtUtc'] = $null
            }
        }
        elseif ($eventName -eq 'UserPromptSubmit') {
            $prompt = [string](Get-Prop $ev 'prompt')
            # v2.0: title = FIRST task instruction of this Codex thread; follow-up prompts never overwrite it
            if (-not [bool]$state['titleLocked']) {
                $shortTitle = Get-ShortText $prompt 64
                if ($shortTitle) { $state['title'] = $shortTitle; $state['titleLocked'] = $true }
            }
            $state['lastUserInput'] = Get-ShortText $prompt 200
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
            $state['activeSubagentIds'] = @()
            $state['activeSubagents'] = 0
            $state['currentAction'] = '思考中...'
            $state['modelCallActive'] = $true
            $state['modelCallSinceUtc'] = $nowIso
        }
        elseif ($eventName -eq 'PreToolUse') {
            $toolName = [string](Get-Prop $ev 'tool_name')
            $toolId = [string](Get-Prop $ev 'tool_use_id')
            $toolInput = Get-Prop $ev 'tool_input'
            $state['status'] = 'running'
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            # NOTE: pendingToolName stays NULL on purpose: Codex has a dedicated PermissionRequest hook,
            # so the HUD's 6s "suspected approval hang" heuristic must not flag long shell commands.
            $state['pendingToolId'] = if ($toolId) { $toolId } else { $null }
            $state['pendingToolName'] = $null
            $state['pendingToolSinceUtc'] = $null
            if ($toolName -like '*update_plan*' -or $toolName -like '*update_todo*') {
                $info = Get-PlanInfo $toolInput
                if ($null -ne $info) {
                    $state['progressMode'] = 'determinate'
                    $state['percent'] = [int]$info.Percent
                    $state['stepsDone'] = [int]$info.Done
                    $state['stepsTotal'] = [int]$info.Total
                    if ($info.Current) { $state['currentAction'] = [string]$info.Current } else { $state['currentAction'] = '更新任务清单' }
                } else {
                    $state['currentAction'] = '更新任务清单'
                }
            } else {
                $label = Get-CodexActionLabel $toolName
                if ($label) { $state['currentAction'] = $label }
            }
        }
        elseif ($eventName -eq 'PostToolUse') {
            $toolName = [string](Get-Prop $ev 'tool_name')
            $toolInput = Get-Prop $ev 'tool_input'
            $state['status'] = 'running'
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            & $clearPending
            $keepAction = $false
            if ($toolName -like '*update_plan*' -or $toolName -like '*update_todo*') {
                $info = Get-PlanInfo $toolInput
                if ($null -ne $info) {
                    $state['progressMode'] = 'determinate'
                    $state['percent'] = [int]$info.Percent
                    $state['stepsDone'] = [int]$info.Done
                    $state['stepsTotal'] = [int]$info.Total
                    if ($info.Current) { $state['currentAction'] = [string]$info.Current } else { $state['currentAction'] = '更新任务清单' }
                    $keepAction = $true
                }
            }
            if (-not $keepAction) { $state['currentAction'] = '思考中...' }
            # After a tool result the model is invoked again: this is the next "model thinking" window
            # used by the HUD to detect a hanging request / network timeout (stalled state).
            $state['modelCallActive'] = $true
            $state['modelCallSinceUtc'] = $nowIso
        }
        elseif ($eventName -eq 'PermissionRequest') {
            $toolId = [string](Get-Prop $ev 'tool_use_id')
            $state['status'] = 'waiting_user'
            $state['completedAtUtc'] = $null
            $state['terminationReason'] = $null
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['currentAction'] = '等待你的确认'
            $state['pendingToolId'] = if ($toolId) { $toolId } else { $null }
            $state['pendingToolName'] = $null
            # v2.0: remember when the wait started (HUD shows "等 mm:ss" from this moment)
            $state['pendingToolSinceUtc'] = $nowIso
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
        }
        elseif ($eventName -eq 'Stop') {
            & $clearPending
            $state['status'] = 'completed'
            $state['percent'] = 100
            $state['completedAtUtc'] = $nowIso
            $state['terminationReason'] = 'NO_TOOL_CALL'
            $state['errorMessage'] = $null
            $state['errorKind'] = $null
            $state['currentAction'] = '已完成'
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            $state['activeSubagentIds'] = @()
            $state['activeSubagents'] = 0
            if (-not $state['title']) {
                $lam = Get-ShortText (Get-Prop $ev 'last_assistant_message') 64
                if ($lam) { $state['title'] = $lam }
            }
        }
        elseif ($eventName -eq 'Interrupt') {
            & $clearPending
            $state['status'] = 'error'
            $state['errorKind'] = 'canceled'
            $state['terminationReason'] = 'USER_CANCELED'
            $state['errorMessage'] = '已取消'
            $state['currentAction'] = '已取消'
            $state['completedAtUtc'] = $nowIso
            $state['modelCallActive'] = $false
            $state['modelCallSinceUtc'] = $null
            $state['activeSubagentIds'] = @()
            $state['activeSubagents'] = 0
        }

        if (-not $state['title']) {
            if ($state['projectName']) { $state['title'] = [string]$state['projectName'] } else { $state['title'] = 'Codex 任务' }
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
