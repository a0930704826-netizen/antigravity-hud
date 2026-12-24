#requires -Version 5.1
<#
    Antigravity HUD - install.ps1
    ---------------------------------------------------------------
    One-click installer:
      1. copies the runtime files to %LOCALAPPDATA%\AntigravityHUD (config.json is preserved)
      2. safely merges the "antigravity-hud" entry into %USERPROFILE%\.gemini\config\hooks.json
         (all other hooks / settings are kept untouched)
      3. optionally creates a Desktop shortcut (-DesktopShortcut) and/or Start-up entry (-AutoStart)
      4. starts the HUD (unless -NoStart)

    Examples:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File install.ps1
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File install.ps1 -DesktopShortcut -AutoStart
#>
[CmdletBinding()]
param(
    [string]$TargetDir = '',
    [string]$HooksPath = '',
    [string]$CodexHome = '',
    [string]$CodexExe = '',
    [switch]$NoCodex,
    [switch]$NoTrust,
    [switch]$NoPowerShellFix,
    [switch]$AutoStart,
    [switch]$DesktopShortcut,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# v2.1: only prefer D:\Tools\AntigravityHUD when D: is a ready FIXED disk with basic write permission.
# (CD-ROM / removable USB / read-only recovery partitions fall back to %LOCALAPPDATA%\AntigravityHUD.)
function Test-UsableFixedDDrive {
    try {
        $di = New-Object System.IO.DriveInfo('D:\')
        if (-not $di.IsReady) { return $false }
        if ($di.DriveType -ne [IO.DriveType]::Fixed) { return $false }
        $root = $di.RootDirectory.FullName
        $probe = Join-Path $root ('.antigravity-hud-write-test-' + $PID + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
        try {
            [IO.File]::WriteAllText($probe, 'ok')
            [IO.File]::Delete($probe)
            return $true
        } catch {
            try { if ([IO.File]::Exists($probe)) { [IO.File]::Delete($probe) } } catch { }
            return $false
        }
    } catch { return $false }
}

if (-not $TargetDir) {
    if (Test-UsableFixedDDrive) { $TargetDir = 'D:\Tools\AntigravityHUD' }
    else { $TargetDir = Join-Path $env:LOCALAPPDATA 'AntigravityHUD' }
}
if (-not $HooksPath) { $HooksPath = Join-Path $env:USERPROFILE '.gemini\config\hooks.json' }
$TargetDir = [IO.Path]::GetFullPath($TargetDir)
$HooksPath = [IO.Path]::GetFullPath($HooksPath)
$srcDir = [IO.Path]::GetFullPath((Split-Path -Parent $PSCommandPath))

$runtimeFiles = @('hook-reporter.ps1', 'codex-hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json', 'uninstall.ps1', 'README.md')

function Write-Step([string]$msg) { Write-Host ('  [HUD] ' + $msg) }

function Get-PropSoft($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    if ($obj -is [System.Collections.IDictionary]) { if ($obj.Contains($name)) { return $obj[$name] }; return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Test-CodexExeRuns([string]$exe) {
    if (-not $exe) { return $false }
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
    $p = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = '-NoProfile -NonInteractive -Command "exit 0"'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit(8000)) { try { $p.Kill() } catch { }; return $false }
        return ($p.ExitCode -eq 0)
    } catch { return $false }
    finally { if ($null -ne $p) { try { $p.Dispose() } catch { } } }
}

function Send-EnvironmentChanged {
    try {
        $sig = '[DllImport("user32.dll", CharSet=CharSet.Auto, SetLastError=true)] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);'
        $t = Add-Type -MemberDefinition $sig -Name 'HudEnvBroadcast' -Namespace 'Win32Native' -PassThru -ErrorAction SilentlyContinue
        if ($null -ne $t) {
            $r = [IntPtr]::Zero
            [void]$t::SendMessageTimeout([IntPtr]0xffff, 0x001A, [IntPtr]::Zero, 'Environment', 2, 2000, [ref]$r)
        }
    } catch { }
}

function Invoke-CodexRpc([int]$id, [string]$method, $paramsObj) {
    $req = [ordered]@{ jsonrpc = '2.0'; id = $id; method = $method; params = $paramsObj }
    $line = $req | ConvertTo-Json -Depth 20 -Compress
    try { $script:CodexRpcIn.WriteLine($line); $script:CodexRpcIn.Flush() } catch { return $null }
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    while ([DateTime]::UtcNow -lt $deadline) {
        $ms = [int][Math]::Max(50, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        $task = $script:CodexRpcOut.ReadLineAsync()
        if (-not $task.Wait($ms)) { break }
        $ln = $task.Result
        if ($null -eq $ln) { break }
        if (-not $ln.Trim()) { continue }
        $o = $null
        try { $o = $ln | ConvertFrom-Json } catch { continue }
        if ($null -ne $o.PSObject.Properties['id'] -and [string]$o.id -eq [string]$id) { return $o }
    }
    return $null
}

# Starts 'codex app-server', lists hooks, and writes hooks.state.<key>.{enabled,trusted_hash}
# through the official config/batchWrite RPC so Codex trusts the freshly installed hooks.
function Invoke-CodexHookTrust([string]$Exe, [string]$HomePath) {
    $result = @{ Trusted = 0; Total = 0; Error = '' }
    $p = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = 'app-server'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        try { $psi.EnvironmentVariables['CODEX_HOME'] = $HomePath } catch { }
        $p = [System.Diagnostics.Process]::Start($psi)
        $errTask = $p.StandardError.ReadToEndAsync()
        $script:CodexRpcIn = $p.StandardInput
        $script:CodexRpcOut = $p.StandardOutput
        $init = Invoke-CodexRpc 1 'initialize' ([ordered]@{ clientInfo = [ordered]@{ name = 'antigravity-hud-installer'; title = 'Antigravity HUD Installer'; version = '1.1' } })
        if ($null -eq $init) { $result.Error = 'codex app-server did not answer initialize'; return $result }
        try { $script:CodexRpcIn.WriteLine('{"jsonrpc":"2.0","method":"initialized"}'); $script:CodexRpcIn.Flush() } catch { }
        $list = Invoke-CodexRpc 2 'hooks/list' @{}
        if ($null -eq $list -or $null -eq $list.result) { $result.Error = 'hooks/list failed'; return $result }
        $ours = @()
        foreach ($entry in @($list.result.data)) {
            foreach ($h in @($entry.hooks)) {
                $hc = [string]$h.command
                if ($hc -and $hc.ToLowerInvariant().Contains('codex-hook-reporter.ps1')) { $ours += $h }
            }
        }
        $result.Total = $ours.Count
        if ($ours.Count -eq 0) { $result.Error = 'hooks/list did not report the new hooks'; return $result }
        $edits = @()
        foreach ($h in $ours) {
            $kp = 'hooks.state.' + ([string]$h.key | ConvertTo-Json -Compress)
            $edits += [ordered]@{ keyPath = ($kp + '.enabled'); mergeStrategy = 'upsert'; value = $true }
            $edits += [ordered]@{ keyPath = ($kp + '.trusted_hash'); mergeStrategy = 'upsert'; value = [string]$h.currentHash }
        }
        $bw = Invoke-CodexRpc 3 'config/batchWrite' ([ordered]@{ edits = @($edits) })
        if ($null -eq $bw -or $null -eq $bw.result -or [string]$bw.result.status -ne 'ok') { $result.Error = 'config/batchWrite failed'; return $result }
        $list2 = Invoke-CodexRpc 4 'hooks/list' @{}
        if ($null -ne $list2 -and $null -ne $list2.result) {
            $okCount = 0
            foreach ($entry in @($list2.result.data)) {
                foreach ($h in @($entry.hooks)) {
                    $hc = [string]$h.command
                    if ($hc -and $hc.ToLowerInvariant().Contains('codex-hook-reporter.ps1') -and [string]$h.trustStatus -eq 'trusted') { $okCount++ }
                }
            }
            $result.Trusted = $okCount
        }
        if (-not $result.Error -and $result.Trusted -lt $ours.Count) { $result.Error = ('trust verification incomplete: ' + $result.Trusted + '/' + $ours.Count) }
    } catch {
        $result.Error = $_.Exception.Message
    } finally {
        if ($null -ne $p) { try { if (-not $p.HasExited) { $p.Kill() } } catch { }; try { $p.Dispose() } catch { } }
    }
    return $result
}

# ---------------------------------------------------------------------------
#  1. copy runtime files
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host 'Antigravity HUD installer' -ForegroundColor Cyan
Write-Host ('  target : ' + $TargetDir)
Write-Host ('  hooks  : ' + $HooksPath)
Write-Host ''

if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) { throw ('Source directory not found: ' + $srcDir) }
foreach ($f in @('hook-reporter.ps1', 'codex-hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $srcDir $f) -PathType Leaf)) { throw ('Required file missing next to install.ps1: ' + $f) }
}

[void][IO.Directory]::CreateDirectory($TargetDir)
[void][IO.Directory]::CreateDirectory((Join-Path $TargetDir 'sessions'))

$sameDir = ($srcDir.TrimEnd('\') -ieq $TargetDir.TrimEnd('\'))
if (-not $sameDir) {
    foreach ($f in $runtimeFiles) {
        $from = Join-Path $srcDir $f
        if (Test-Path -LiteralPath $from -PathType Leaf) {
            Copy-Item -LiteralPath $from -Destination (Join-Path $TargetDir $f) -Force
        }
    }
}
Write-Step 'runtime files copied'

$cfgPath = Join-Path $TargetDir 'config.json'
if (-not (Test-Path -LiteralPath $cfgPath -PathType Leaf)) {
    Copy-Item -LiteralPath (Join-Path $TargetDir 'config.default.json') -Destination $cfgPath -Force
    Write-Step 'config.json created from defaults'
} else {
    Write-Step 'existing config.json preserved'
}

# ---------------------------------------------------------------------------
#  2. merge ~/.gemini/config/hooks.json (never overwrite other entries)
# ---------------------------------------------------------------------------
$hookScript = Join-Path $TargetDir 'hook-reporter.ps1'
$cmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $hookScript + '"'

function New-CmdEntry([string]$command) {
    return [ordered]@{ type = 'command'; command = $command; timeout = 5 }
}
function New-MatcherEntry([string]$command, [string]$matcher) {
    return [ordered]@{ matcher = $matcher; hooks = @((New-CmdEntry $command)) }
}

$hudEntry = [ordered]@{
    enabled       = $true
    SessionStart   = @((New-CmdEntry $cmd))
    PreInvocation  = @((New-CmdEntry $cmd))
    PostInvocation = @((New-CmdEntry $cmd))
    PreToolUse     = @((New-MatcherEntry $cmd '*'))
    PostToolUse   = @((New-MatcherEntry $cmd '*'))
    Stop          = @((New-CmdEntry $cmd))
}

$hookDir = Split-Path -Parent $HooksPath
if ($hookDir) { [void][IO.Directory]::CreateDirectory($hookDir) }

$root = $null
$existed = Test-Path -LiteralPath $HooksPath -PathType Leaf
if ($existed) {
    $raw = ''
    try { $raw = [IO.File]::ReadAllText($HooksPath, [Text.Encoding]::UTF8) } catch { throw ('Cannot read hooks config: ' + $_.Exception.Message) }
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try { $root = $raw | ConvertFrom-Json -ErrorAction Stop } catch { throw ('Existing hooks.json is not valid JSON - nothing was changed. Fix or remove it first: ' + $HooksPath) }
        if ($null -eq $root -or -not ($root -is [System.Management.Automation.PSCustomObject])) {
            throw ('Existing hooks.json does not contain a JSON object - nothing was changed: ' + $HooksPath)
        }
    }
}
if ($null -eq $root) { $root = [pscustomobject]@{} }

$hadEntry = ($null -ne $root.PSObject.Properties['antigravity-hud'])
$root | Add-Member -MemberType NoteProperty -Name 'antigravity-hud' -Value $hudEntry -Force

$jsonOut = $root | ConvertTo-Json -Depth 100
$enc = [Text.UTF8Encoding]::new($false)

if ($existed) {
    $stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
    try { Copy-Item -LiteralPath $HooksPath -Destination ($HooksPath + '.bak-' + $stamp) -Force } catch { }
}
$tmp = $HooksPath + '.' + $PID + '.tmp'
[IO.File]::WriteAllText($tmp, $jsonOut, $enc)
try {
    if ([IO.File]::Exists($HooksPath)) { [IO.File]::Replace($tmp, $HooksPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $HooksPath) }
} catch {
    if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    throw
}
if ($hadEntry) { Write-Step 'hooks.json: antigravity-hud entry updated (other hooks preserved)' }
else { Write-Step 'hooks.json: antigravity-hud entry added (other hooks preserved)' }

# ---------------------------------------------------------------------------
#  2b. OpenAI Codex hooks (auto-detected; skip with -NoCodex)
# ---------------------------------------------------------------------------
$codexEvents = @('UserPromptSubmit', 'PermissionRequest', 'PreToolUse', 'PostToolUse', 'Stop', 'Interrupt', 'SubagentStart', 'SubagentStop')
if (-not $NoCodex) {
    $codexHomePath = $CodexHome
    if (-not $codexHomePath) {
        if ($env:CODEX_HOME) { $codexHomePath = $env:CODEX_HOME } else { $codexHomePath = Join-Path $env:USERPROFILE '.codex' }
    }
    $codexHomePath = [IO.Path]::GetFullPath($codexHomePath)

    $codexExePath = ''
    if ($CodexExe -and (Test-Path -LiteralPath $CodexExe -PathType Leaf)) { $codexExePath = (Resolve-Path -LiteralPath $CodexExe).Path }
    if (-not $codexExePath -and $env:CODEX_CLI_PATH -and (Test-Path -LiteralPath $env:CODEX_CLI_PATH -PathType Leaf)) { $codexExePath = $env:CODEX_CLI_PATH }
    if (-not $codexExePath) {
        $ccmd = Get-Command 'codex.exe' -ErrorAction SilentlyContinue
        if ($ccmd -and $ccmd.Source) { $codexExePath = $ccmd.Source }
    }
    if (-not $codexExePath) {
        $binRoot = Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\bin'
        if (Test-Path -LiteralPath $binRoot -PathType Container) {
            $found = @(Get-ChildItem -LiteralPath $binRoot -Recurse -Filter 'codex.exe' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($found.Count -gt 0) { $codexExePath = $found[0].FullName }
        }
    }

    $codexHomeExists = Test-Path -LiteralPath $codexHomePath -PathType Container
    if (-not $codexHomeExists -and -not $codexExePath) {
        Write-Step 'Codex not detected (no .codex folder and no codex.exe) - Codex hooks skipped'
    } else {
        if (-not $codexHomeExists) { [void][IO.Directory]::CreateDirectory($codexHomePath) }
        $codexHooksPath = Join-Path $codexHomePath 'hooks.json'
        Write-Host ('  codex  : ' + $codexHooksPath)
        $codexCmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $TargetDir 'codex-hook-reporter.ps1') + '"'

        $codexRoot = $null
        if (Test-Path -LiteralPath $codexHooksPath -PathType Leaf) {
            $rawC = ''
            try { $rawC = [IO.File]::ReadAllText($codexHooksPath, [Text.Encoding]::UTF8) } catch { throw ('Cannot read Codex hooks config: ' + $_.Exception.Message) }
            if (-not [string]::IsNullOrWhiteSpace($rawC)) {
                try { $codexRoot = $rawC | ConvertFrom-Json -ErrorAction Stop } catch { throw ('Existing Codex hooks.json is not valid JSON - nothing was changed for Codex: ' + $codexHooksPath) }
                if ($null -eq $codexRoot -or -not ($codexRoot -is [System.Management.Automation.PSCustomObject])) { throw ('Existing Codex hooks.json is not a JSON object - nothing was changed for Codex: ' + $codexHooksPath) }
            }
        }
        if ($null -eq $codexRoot) { $codexRoot = [pscustomobject]@{} }
        $hooksProp = $codexRoot.PSObject.Properties['hooks']
        $hooksObj = $null
        if ($null -ne $hooksProp -and $null -ne $hooksProp.Value) {
            if ($hooksProp.Value -is [System.Management.Automation.PSCustomObject]) { $hooksObj = $hooksProp.Value } else { throw 'Existing Codex hooks.json has a non-object "hooks" field - nothing was changed for Codex.' }
        }
        if ($null -eq $hooksObj) { $hooksObj = [pscustomobject]@{} }

        foreach ($evName in $codexEvents) {
            $cur = @()
            $pr = $hooksObj.PSObject.Properties[$evName]
            if ($null -ne $pr -and $null -ne $pr.Value) { $cur = @($pr.Value) }
            $kept = @()
            foreach ($grp in $cur) {
                $isOurs = $false
                $gh = Get-PropSoft $grp 'hooks'
                foreach ($hk in @($gh)) {
                    $hc = [string](Get-PropSoft $hk 'command')
                    if ($hc -and $hc.ToLowerInvariant().Contains('codex-hook-reporter.ps1')) { $isOurs = $true }
                }
                if (-not $isOurs) { $kept += $grp }
            }
            $ivTimeout = 5
            if ($evName -eq 'Interrupt') { $ivTimeout = 3 }
            $newGroup = [pscustomobject]@{ hooks = @([pscustomobject]@{ type = 'command'; command = $codexCmd; timeout = $ivTimeout }) }
            $newArr = [object[]](@($kept) + @($newGroup))
            $hooksObj | Add-Member -MemberType NoteProperty -Name $evName -Value $newArr -Force
        }
        $codexRoot | Add-Member -MemberType NoteProperty -Name 'hooks' -Value $hooksObj -Force

        $codexOut = $codexRoot | ConvertTo-Json -Depth 100
        $encC = [Text.UTF8Encoding]::new($false)
        if (Test-Path -LiteralPath $codexHooksPath -PathType Leaf) {
            $stampC = [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
            try { Copy-Item -LiteralPath $codexHooksPath -Destination ($codexHooksPath + '.bak-' + $stampC) -Force } catch { }
        }
        $tmpC = $codexHooksPath + '.' + $PID + '.tmp'
        [IO.File]::WriteAllText($tmpC, $codexOut, $encC)
        try {
            if ([IO.File]::Exists($codexHooksPath)) { [IO.File]::Replace($tmpC, $codexHooksPath, [NullString]::Value) } else { [IO.File]::Move($tmpC, $codexHooksPath) }
        } catch {
            if ([IO.File]::Exists($tmpC)) { try { [IO.File]::Delete($tmpC) } catch { } }
            throw
        }
        Write-Step ('Codex hooks.json: ' + $codexEvents.Count + ' event hooks registered (other hooks preserved)')

        if ($NoTrust) {
            Write-Step 'Codex hook trust setup skipped (-NoTrust)'
        } elseif (-not $codexExePath) {
            Write-Step 'codex.exe not found - Codex may ask you to trust the new hooks on next start (choose Trust)'
        } else {
            try {
                $tr = Invoke-CodexHookTrust -Exe $codexExePath -HomePath $codexHomePath
                if ($tr.Error) {
                    Write-Step ('Codex hooks registered, but automatic trust setup failed: ' + $tr.Error)
                    Write-Host '         Trust the hooks when Codex next prompts you, or start Codex CLI with --dangerously-bypass-hook-trust.'
                } else {
                    Write-Step ('Codex hook trust: ' + $tr.Trusted + '/' + $tr.Total + ' hooks trusted (config.toml hooks.state)')
                }
            } catch {
                Write-Step ('Codex hook trust setup failed: ' + $_.Exception.Message)
            }
        }

        # Codex runs hook commands through PowerShell (pwsh.exe when available). On some Windows builds
        # the bundled / installed pwsh crashes at startup (CET) - redirect Codex to Windows PowerShell 5.1.
        if (-not $NoPowerShellFix) {
            try {
                $winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
                $candidate = $env:CODEX_POWERSHELL_PATH
                if (-not $candidate) {
                    $pwCmd = Get-Command 'pwsh.exe' -ErrorAction SilentlyContinue
                    if ($pwCmd -and $pwCmd.Source) { $candidate = $pwCmd.Source }
                }
                if ($candidate -and (Test-CodexExeRuns $candidate)) {
                    Write-Step ('Codex PowerShell: OK (' + $candidate + ')')
                } elseif (-not $candidate) {
                    Write-Step 'Codex PowerShell: no pwsh.exe found (Codex will use Windows PowerShell)'
                } elseif (Test-CodexExeRuns $winPs) {
                    $userVal = [Environment]::GetEnvironmentVariable('CODEX_POWERSHELL_PATH', 'User')
                    if ($userVal -ne $winPs) { [Environment]::SetEnvironmentVariable('CODEX_POWERSHELL_PATH', $winPs, 'User') }
                    $env:CODEX_POWERSHELL_PATH = $winPs
                    Send-EnvironmentChanged
                    Write-Step ('Codex PowerShell: pwsh.exe failed at startup (exit code of crash) - set CODEX_POWERSHELL_PATH = ' + $winPs)
                    Write-Host '         Restart Codex completely (quit and reopen) so its hooks run through Windows PowerShell 5.1.'
                } else {
                    Write-Step 'Codex PowerShell: pwsh.exe failed and Windows PowerShell 5.1 was not found - Codex hooks may not run'
                }
            } catch { Write-Step ('Codex PowerShell check failed: ' + $_.Exception.Message) }
        }
    }
}

# ---------------------------------------------------------------------------
#  4. optional shortcuts
# ---------------------------------------------------------------------------
$vbs = Join-Path $TargetDir 'launch-hud.vbs'
$winDir = $env:WINDIR; if (-not $winDir) { $winDir = $env:SystemRoot }; if (-not $winDir) { $winDir = 'C:\Windows' }
$wscript = Join-Path $winDir 'System32\wscript.exe'

function New-Shortcut([string]$lnkPath, [string]$description) {
    $dir = Split-Path -Parent $lnkPath
    if ($dir) { [void][IO.Directory]::CreateDirectory($dir) }
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($lnkPath)
    $sc.TargetPath = $wscript
    $sc.Arguments = '"' + $vbs + '"'
    $sc.WorkingDirectory = $TargetDir
    $sc.WindowStyle = 7
    $sc.Description = $description
    $sc.Save()
}

$startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Antigravity HUD.lnk'
$desktopLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Antigravity HUD.lnk'

if ($AutoStart) {
    New-Shortcut $startupLnk 'Antigravity HUD (start with Windows)'
    Write-Step ('auto-start shortcut created: ' + $startupLnk)
} elseif (Test-Path -LiteralPath $startupLnk) {
    Write-Step 'auto-start shortcut already present (kept)'
}
if ($DesktopShortcut) {
    New-Shortcut $desktopLnk 'Antigravity HUD'
    Write-Step ('desktop shortcut created: ' + $desktopLnk)
}

# ---------------------------------------------------------------------------
#  4. start the HUD
# ---------------------------------------------------------------------------
if (-not $NoStart) {
    try {
        Start-Process -FilePath $wscript -ArgumentList ('"' + $vbs + '"') -WindowStyle Hidden
        Write-Step 'HUD launch requested (single instance mutex protects against duplicates)'
    } catch { Write-Step ('could not start HUD automatically: ' + $_.Exception.Message) }
}

Write-Host ''
Write-Host 'Done. Antigravity HUD is installed.' -ForegroundColor Green
Write-Host '  - The capsule appears at the bottom-right corner above the taskbar as soon as Antigravity fires a hook event.'
Write-Host '  - Tray icon: expand list / mute sounds / reset position / exit.'
Write-Host '  - To remove everything run uninstall.ps1.'
Write-Host ''
exit 0
