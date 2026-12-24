#requires -Version 5.1
<#
    Antigravity HUD - uninstall.ps1
    ---------------------------------------------------------------
    Stops the HUD, removes ONLY the "antigravity-hud" entry from
    %USERPROFILE%\.gemini\config\hooks.json (other hooks stay intact),
    removes shortcuts created by install.ps1 and deletes the installed files.

    Parameters:
      -TargetDir <dir>   installation folder (default %LOCALAPPDATA%\AntigravityHUD)
      -HooksPath <file>  hooks.json path      (default %USERPROFILE%\.gemini\config\hooks.json)
      -KeepData          keep config.json / sessions, only remove the program files
      -KeepHooks         do not touch hooks.json
#>
[CmdletBinding()]
param(
    [string]$TargetDir = '',
    [string]$HooksPath = '',
    [string]$CodexHome = '',
    [switch]$KeepData,
    [switch]$KeepHooks,
    [switch]$KeepCodex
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
$TargetDir = [IO.Path]::GetFullPath($TargetDir).TrimEnd('\')
$HooksPath = [IO.Path]::GetFullPath($HooksPath)

function Write-Step([string]$msg) { Write-Host ('  [HUD] ' + $msg) }

function Get-PropSoft($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    if ($obj -is [System.Collections.IDictionary]) { if ($obj.Contains($name)) { return $obj[$name] }; return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

Write-Host ''
Write-Host 'Antigravity HUD uninstaller' -ForegroundColor Cyan
Write-Host ('  target : ' + $TargetDir)
Write-Host ('  hooks  : ' + $HooksPath)
Write-Host ''

# ---------------------------------------------------------------------------
#  1. stop running HUD instance(s) launched from the target folder
# ---------------------------------------------------------------------------
$stopped = 0
try {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue)
    foreach ($p in $procs) {
        $cl = [string]$p.CommandLine
        if ($cl -and $cl.ToLowerInvariant().Contains('antigravity-hud.ps1') -and $cl.ToLowerInvariant().Contains($TargetDir.ToLowerInvariant())) {
            try { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue; $stopped++ } catch { }
        }
    }
} catch { }
if ($stopped -gt 0) { Start-Sleep -Milliseconds 400 }
Write-Step ('running HUD processes stopped: ' + $stopped)

# ---------------------------------------------------------------------------
#  2. remove only our key from hooks.json
# ---------------------------------------------------------------------------
if (-not $KeepHooks) {
    if (Test-Path -LiteralPath $HooksPath -PathType Leaf) {
        $raw = ''
        try { $raw = [IO.File]::ReadAllText($HooksPath, [Text.Encoding]::UTF8) } catch { $raw = '' }
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $obj = $null
            try { $obj = $raw | ConvertFrom-Json -ErrorAction Stop } catch { $obj = $null }
            if ($null -ne $obj -and $obj -is [System.Management.Automation.PSCustomObject]) {
                $prop = $obj.PSObject.Properties['antigravity-hud']
                if ($null -ne $prop) {
                    $stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
                    try { Copy-Item -LiteralPath $HooksPath -Destination ($HooksPath + '.bak-' + $stamp) -Force } catch { }
                    $obj.PSObject.Properties.Remove('antigravity-hud')
                    $jsonOut = $obj | ConvertTo-Json -Depth 100
                    $tmp = $HooksPath + '.' + $PID + '.tmp'
                    [IO.File]::WriteAllText($tmp, $jsonOut, [Text.UTF8Encoding]::new($false))
                    try {
                        if ([IO.File]::Exists($HooksPath)) { [IO.File]::Replace($tmp, $HooksPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $HooksPath) }
                    } catch {
                        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
                        throw
                    }
                    Write-Step 'hooks.json: antigravity-hud entry removed (other hooks preserved)'
                } else {
                    Write-Step 'hooks.json: no antigravity-hud entry found (nothing to remove)'
                }
            } else {
                Write-Step 'hooks.json could not be parsed - left untouched'
            }
        }
    } else {
        Write-Step 'hooks.json not found (nothing to remove)'
    }
}

# ---------------------------------------------------------------------------
#  2b. remove our hooks from Codex hooks.json (other Codex hooks are kept)
# ---------------------------------------------------------------------------
if (-not $KeepCodex) {
    $codexHomePath = $CodexHome
    if (-not $codexHomePath) { if ($env:CODEX_HOME) { $codexHomePath = $env:CODEX_HOME } else { $codexHomePath = Join-Path $env:USERPROFILE '.codex' } }
    $codexHooksPath = Join-Path ([IO.Path]::GetFullPath($codexHomePath)) 'hooks.json'
    if (Test-Path -LiteralPath $codexHooksPath -PathType Leaf) {
        $rawK = ''
        try { $rawK = [IO.File]::ReadAllText($codexHooksPath, [Text.Encoding]::UTF8) } catch { $rawK = '' }
        $rootK = $null
        if (-not [string]::IsNullOrWhiteSpace($rawK)) { try { $rootK = $rawK | ConvertFrom-Json -ErrorAction Stop } catch { $rootK = $null } }
        if ($null -ne $rootK -and $rootK -is [System.Management.Automation.PSCustomObject]) {
            $hooksPropK = $rootK.PSObject.Properties['hooks']
            $removedK = 0
            if ($null -ne $hooksPropK -and $null -ne $hooksPropK.Value -and $hooksPropK.Value -is [System.Management.Automation.PSCustomObject]) {
                $hooksObjK = $hooksPropK.Value
                foreach ($evName in @('UserPromptSubmit', 'PermissionRequest', 'PreToolUse', 'PostToolUse', 'Stop', 'Interrupt', 'SubagentStart', 'SubagentStop')) {
                    $prK = $hooksObjK.PSObject.Properties[$evName]
                    if ($null -eq $prK -or $null -eq $prK.Value) { continue }
                    $curK = @($prK.Value)
                    $keptK = @()
                    foreach ($grp in $curK) {
                        $isOurs = $false
                        foreach ($hk in @(Get-PropSoft $grp 'hooks')) {
                            $hc = [string](Get-PropSoft $hk 'command')
                            if ($hc -and $hc.ToLowerInvariant().Contains('codex-hook-reporter.ps1')) { $isOurs = $true }
                        }
                        if ($isOurs) { $removedK++ } else { $keptK += $grp }
                    }
                    if ($keptK.Count -gt 0) { $hooksObjK | Add-Member -MemberType NoteProperty -Name $evName -Value ([object[]]$keptK) -Force }
                    else { $hooksObjK.PSObject.Properties.Remove($evName) }
                }
                if (@($hooksObjK.PSObject.Properties).Count -eq 0) { $rootK.PSObject.Properties.Remove('hooks') }
            }
            if ($removedK -gt 0) {
                $stampK = [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
                try { Copy-Item -LiteralPath $codexHooksPath -Destination ($codexHooksPath + '.bak-' + $stampK) -Force } catch { }
                $jsonK = $rootK | ConvertTo-Json -Depth 100
                $tmpK = $codexHooksPath + '.' + $PID + '.tmp'
                [IO.File]::WriteAllText($tmpK, $jsonK, [Text.UTF8Encoding]::new($false))
                try {
                    if ([IO.File]::Exists($codexHooksPath)) { [IO.File]::Replace($tmpK, $codexHooksPath, [NullString]::Value) } else { [IO.File]::Move($tmpK, $codexHooksPath) }
                } catch {
                    if ([IO.File]::Exists($tmpK)) { try { [IO.File]::Delete($tmpK) } catch { } }
                    throw
                }
                Write-Step ('Codex hooks.json: removed ' + $removedK + ' hook group(s) (other Codex hooks preserved)')
            } else {
                Write-Step 'Codex hooks.json: no antigravity-hud Codex hooks found (nothing to remove)'
            }
        } else {
            Write-Step 'Codex hooks.json could not be parsed - left untouched'
        }
    } else {
        Write-Step 'Codex hooks.json not found (nothing to remove)'
    }
}

# ---------------------------------------------------------------------------
#  4. shortcuts
# ---------------------------------------------------------------------------
# Only delete shortcuts that actually point at THIS installation (never touch another copy's links).
$lnkCandidates = @()
foreach ($folder in @('Startup', 'Desktop')) {
    try { $fp = [Environment]::GetFolderPath($folder); if ($fp) { $lnkCandidates += (Join-Path $fp 'Antigravity HUD.lnk') } } catch { }
}
$vbsFull = [IO.Path]::GetFullPath((Join-Path $TargetDir 'launch-hud.vbs'))
$wshCom = $null
try { $wshCom = New-Object -ComObject WScript.Shell } catch { $wshCom = $null }
foreach ($lnk in $lnkCandidates) {
    if (Test-Path -LiteralPath $lnk -PathType Leaf) {
        $ours = $false
        if ($null -ne $wshCom) {
            try {
                $sc = $wshCom.CreateShortcut($lnk)
                if ($sc.Arguments -and ([string]$sc.Arguments).ToLowerInvariant().Contains($vbsFull.ToLowerInvariant())) { $ours = $true }
            } catch { $ours = $false }
        }
        if ($ours) {
            try { Remove-Item -LiteralPath $lnk -Force; Write-Step ('shortcut removed: ' + $lnk) } catch { }
        } else {
            Write-Step ('shortcut belongs to another install, kept: ' + $lnk)
        }
    }
}

# ---------------------------------------------------------------------------
#  4. files
# ---------------------------------------------------------------------------
if (Test-Path -LiteralPath $TargetDir -PathType Container) {
    # safety: never delete obviously wrong locations
    $bad = @([IO.Path]::GetPathRoot($TargetDir).TrimEnd('\'))
    foreach ($ev in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:WINDIR, [Environment]::GetFolderPath('ApplicationData'), [Environment]::GetFolderPath('LocalApplicationData'), [Environment]::GetFolderPath('UserProfile'))) {
        if ($ev) { $bad += ([string]$ev).TrimEnd('\') }
    }
    if ($bad -contains $TargetDir -or $TargetDir.Length -lt 8) {
        Write-Step 'refusing to delete suspicious target path: ' + $TargetDir
    } elseif ($KeepData) {
        foreach ($f in @('hook-reporter.ps1', 'codex-hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json', 'install.ps1', 'uninstall.ps1', 'README.md')) {
            $p = Join-Path $TargetDir $f
            if (Test-Path -LiteralPath $p -PathType Leaf) { try { Remove-Item -LiteralPath $p -Force } catch { } }
        }
        Write-Step 'program files removed (config.json and sessions kept)'
    } else {
        Remove-Item -LiteralPath $TargetDir -Recurse -Force
        Write-Step 'installation folder removed'
    }
} else {
    Write-Step 'installation folder not found (nothing to delete)'
}

# If the default target on D: was used, remove the legacy C:\...\AppData\Local\AntigravityHUD junction
# (only when it really is a reparse point pointing at the folder we just uninstalled).
try {
    $legacy = Join-Path $env:LOCALAPPDATA 'AntigravityHUD'
    if ($legacy -and ($legacy.TrimEnd('\') -ine $TargetDir) -and (Test-Path -LiteralPath $legacy)) {
        $li = Get-Item -LiteralPath $legacy -Force -ErrorAction Stop
        if (($li.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq [IO.FileAttributes]::ReparsePoint) {
            $tgt = ''
            try { $tgt = (@($li.Target) -join ';') } catch { $tgt = '' }
            if ($tgt -and $tgt.ToLowerInvariant().Contains($TargetDir.ToLowerInvariant())) {
                # v2.1: PS 5.1 Remove-Item on directory junctions (especially dangling ones) can fail silently;
                # delete the reparse point itself with IO.Directory.Delete and verify it is really gone before reporting success.
                $delErr = ''
                try { [IO.Directory]::Delete($legacy, $false) } catch { $delErr = $_.Exception.Message }
                if ([IO.Directory]::Exists($legacy)) {
                    Write-Step ('legacy junction NOT removed (still exists): ' + $legacy + $(if ($delErr) { ' -> ' + $delErr } else { '' }))
                } else {
                    Write-Step ('legacy junction removed: ' + $legacy)
                }
            }
        }
    }
} catch { Write-Step ('legacy junction cleanup failed: ' + $_.Exception.Message) }

Write-Host ''
Write-Host 'Done. Antigravity HUD has been uninstalled.' -ForegroundColor Green
Write-Host ''
exit 0
