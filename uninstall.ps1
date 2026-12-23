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
    [switch]$KeepData,
    [switch]$KeepHooks
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not $TargetDir) { $TargetDir = Join-Path $env:LOCALAPPDATA 'AntigravityHUD' }
if (-not $HooksPath) { $HooksPath = Join-Path $env:USERPROFILE '.gemini\config\hooks.json' }
$TargetDir = [IO.Path]::GetFullPath($TargetDir).TrimEnd('\')
$HooksPath = [IO.Path]::GetFullPath($HooksPath)

function Write-Step([string]$msg) { Write-Host ('  [HUD] ' + $msg) }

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
#  3. shortcuts
# ---------------------------------------------------------------------------
foreach ($lnk in @(
    (Join-Path ([Environment]::GetFolderPath('Startup')) 'Antigravity HUD.lnk'),
    (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Antigravity HUD.lnk'))) {
    if (Test-Path -LiteralPath $lnk -PathType Leaf) {
        try { Remove-Item -LiteralPath $lnk -Force; Write-Step ('shortcut removed: ' + $lnk) } catch { }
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
        foreach ($f in @('hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json', 'install.ps1', 'uninstall.ps1', 'README.md')) {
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

Write-Host ''
Write-Host 'Done. Antigravity HUD has been uninstalled.' -ForegroundColor Green
Write-Host ''
exit 0
