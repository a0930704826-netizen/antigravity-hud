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
    [switch]$AutoStart,
    [switch]$DesktopShortcut,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not $TargetDir) { $TargetDir = Join-Path $env:LOCALAPPDATA 'AntigravityHUD' }
if (-not $HooksPath) { $HooksPath = Join-Path $env:USERPROFILE '.gemini\config\hooks.json' }
$TargetDir = [IO.Path]::GetFullPath($TargetDir)
$HooksPath = [IO.Path]::GetFullPath($HooksPath)
$srcDir = [IO.Path]::GetFullPath((Split-Path -Parent $PSCommandPath))

$runtimeFiles = @('hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json', 'uninstall.ps1', 'README.md')

function Write-Step([string]$msg) { Write-Host ('  [HUD] ' + $msg) }

# ---------------------------------------------------------------------------
#  1. copy runtime files
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host 'Antigravity HUD installer' -ForegroundColor Cyan
Write-Host ('  target : ' + $TargetDir)
Write-Host ('  hooks  : ' + $HooksPath)
Write-Host ''

if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) { throw ('Source directory not found: ' + $srcDir) }
foreach ($f in @('hook-reporter.ps1', 'antigravity-hud.ps1', 'launch-hud.vbs', 'config.default.json')) {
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
    SessionStart  = @((New-CmdEntry $cmd))
    PreInvocation = @((New-CmdEntry $cmd))
    PreToolUse    = @((New-MatcherEntry $cmd '*'))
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
#  3. optional shortcuts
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
