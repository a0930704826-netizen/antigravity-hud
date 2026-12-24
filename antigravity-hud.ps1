#requires -Version 5.1
<#
    Antigravity HUD - antigravity-hud.ps1
    ---------------------------------------------------------------
    Lightweight always-on-top capsule HUD for Google Antigravity (Windows 10/11).
    Pure event driven: reads session JSON files written by hook-reporter.ps1.

    Run through launch-hud.vbs (no console window) or:
      powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File antigravity-hud.ps1
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------------------
#  STA guard (WPF requires STA)
# ---------------------------------------------------------------------------
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    $selfPath = $PSCommandPath
    if (-not $selfPath) { $selfPath = $MyInvocation.MyCommand.Path }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-STA', '-File', ('"' + $selfPath + '"')) -WindowStyle Hidden
    } catch { }
    exit 0
}

# ---------------------------------------------------------------------------
#  single instance mutex
# ---------------------------------------------------------------------------
$script:InstanceMutex = $null
$script:HaveInstance = $false
$mutexName = 'Local\AntigravityHUD_SingleInstance'
$instSuffix = [string]$env:ANTIGRAVITY_HUD_INSTANCE_ID
if ($instSuffix) { $mutexName = $mutexName + '_' + ($instSuffix -replace '[^A-Za-z0-9._-]', '_') }
try {
    $createdNew = $false
    $script:InstanceMutex = [System.Threading.Mutex]::new($true, $mutexName, [ref]$createdNew)
    $script:HaveInstance = $createdNew
} catch {
    $script:HaveInstance = $true
}
if (-not $script:HaveInstance) {
    try { $script:InstanceMutex.Dispose() } catch { }
    exit 0
}

# ---------------------------------------------------------------------------
#  assemblies + native helpers
# ---------------------------------------------------------------------------
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$nativeSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class HudNative
{
    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int WS_EX_APPWINDOW = 0x00040000;
    public const int WS_EX_NOACTIVATE = 0x08000000;

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern IntPtr GetWindowLong32(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")]
    private static extern IntPtr SetWindowLong32(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    private static IntPtr GetLong(IntPtr h, int idx)
    {
        return IntPtr.Size == 8 ? GetWindowLongPtr64(h, idx) : GetWindowLong32(h, idx);
    }
    private static void SetLong(IntPtr h, int idx, IntPtr v)
    {
        if (IntPtr.Size == 8) { SetWindowLongPtr64(h, idx, v); } else { SetWindowLong32(h, idx, v); }
    }

    public static long GetExStyle(IntPtr hwnd)
    {
        try { return GetLong(hwnd, GWL_EXSTYLE).ToInt64(); } catch { return 0L; }
    }

    public static void MakeNoActivate(IntPtr hwnd)
    {
        long ex = GetLong(hwnd, GWL_EXSTYLE).ToInt64();
        ex |= (long)(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);
        ex &= ~(long)WS_EX_APPWINDOW;
        SetLong(hwnd, GWL_EXSTYLE, new IntPtr(ex));
    }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextW(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassNameW(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] private static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    public static IntPtr GetForeground() { return GetForegroundWindow(); }

    public static bool IsWinVisible(IntPtr hWnd) { return IsWindowVisible(hWnd); }

    public static void ShowNoActivate(IntPtr hWnd) { ShowWindow(hWnd, 4); }   // SW_SHOWNOACTIVATE
    public static void HideWin(IntPtr hWnd) { ShowWindow(hWnd, 0); }          // SW_HIDE

    public static IntPtr FindAntigravityWindow(int ownPid)
    {
        IntPtr best = IntPtr.Zero;
        int bestScore = 0;
        try
        {
            EnumWindows(delegate(IntPtr h, IntPtr l)
            {
                try
                {
                    if (!IsWindowVisible(h)) return true;
                    long ex = GetLong(h, GWL_EXSTYLE).ToInt64();
                    if ((ex & WS_EX_TOOLWINDOW) != 0) return true;
                    if ((ex & WS_EX_NOACTIVATE) != 0) return true;
                    uint pid;
                    GetWindowThreadProcessId(h, out pid);
                    if (pid == 0 || (int)pid == ownPid) return true;
                    StringBuilder sb = new StringBuilder(512);
                    int len = GetWindowTextW(h, sb, sb.Capacity);
                    if (len <= 0) return true;
                    string title = sb.ToString();
                    StringBuilder cb = new StringBuilder(256);
                    GetClassNameW(h, cb, cb.Capacity);
                    string cls = cb.ToString();
                    string pname = "";
                    try { using (Process p = Process.GetProcessById((int)pid)) { pname = p.ProcessName ?? ""; } } catch { }
                    string pl = pname.ToLowerInvariant();
                    string tl = title.ToLowerInvariant();
                    int score = 0;
                    if (pl.Contains("antigravity")) score += 4;
                    if (tl.Contains("antigravity")) score += 3;
                    if (cls.IndexOf("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase) >= 0) score += 1;
                    if (score >= 3 && score > bestScore) { bestScore = score; best = h; }
                }
                catch { }
                return true;
            }, IntPtr.Zero);
        }
        catch { }
        return best;
    }

    private static string GetProcPathLower(Process p)
    {
        try { return (p.MainModule != null && p.MainModule.FileName != null) ? p.MainModule.FileName.ToLowerInvariant() : ""; } catch { return ""; }
    }

    // Finds the Codex desktop app window. The current Codex app ships as an MSIX whose UI process is
    // "ChatGPT.exe" under ...\OpenAI.Codex_...\; CLI/TUI builds may use a "codex" named process.
    public static IntPtr FindCodexWindow(int ownPid)
    {
        IntPtr best = IntPtr.Zero;
        int bestScore = 0;
        IntPtr fallback = IntPtr.Zero;
        int fallbackScore = 0;
        try
        {
            EnumWindows(delegate(IntPtr h, IntPtr l)
            {
                try
                {
                    if (!IsWindowVisible(h)) return true;
                    long ex = GetLong(h, GWL_EXSTYLE).ToInt64();
                    if ((ex & WS_EX_TOOLWINDOW) != 0) return true;
                    if ((ex & WS_EX_NOACTIVATE) != 0) return true;
                    uint pid;
                    GetWindowThreadProcessId(h, out pid);
                    if (pid == 0 || (int)pid == ownPid) return true;
                    StringBuilder sb = new StringBuilder(512);
                    int len = GetWindowTextW(h, sb, sb.Capacity);
                    if (len <= 0) return true;
                    string title = sb.ToString();
                    StringBuilder cb = new StringBuilder(256);
                    GetClassNameW(h, cb, cb.Capacity);
                    string cls = cb.ToString();
                    string cl = cls.ToLowerInvariant();
                    if (cl.Contains("consolewindowclass") || cl.Contains("cascadia_hosting_window_class")) return true;
                    string tl = title.ToLowerInvariant();
                    if (tl.EndsWith("codex.exe") || tl.Contains("codex.exe -")) return true;
                    bool chrome = cls.IndexOf("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase) >= 0;
                    string pname = "";
                    string ppath = "";
                    try { using (Process p = Process.GetProcessById((int)pid)) { pname = p.ProcessName ?? ""; ppath = GetProcPathLower(p); } } catch { }
                    string pl = pname.ToLowerInvariant();
                    bool codexish = pl.Contains("codex") || tl.Contains("codex") || ppath.Contains("openai.codex") || ppath.Contains("\\codex\\");
                    if (codexish)
                    {
                        int score = 10;
                        if (pl.Contains("codex")) score += 3;
                        if (tl.Contains("codex")) score += 2;
                        if (ppath.Contains("codex")) score += 3;
                        if (chrome) score += 1;
                        if (score > bestScore) { bestScore = score; best = h; }
                    }
                    else if (pl == "chatgpt")
                    {
                        // Codex desktop app (MSIX) UI process is ChatGPT.exe; keep as a fallback candidate
                        int score = 4;
                        if (tl.Contains("chatgpt")) score += 2;
                        if (chrome) score += 1;
                        if (score > fallbackScore) { fallbackScore = score; fallback = h; }
                    }
                }
                catch { }
                return true;
            }, IntPtr.Zero);
        }
        catch { }
        return best != IntPtr.Zero ? best : fallback;
    }

    public static bool ActivateWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return false;
        try
        {
            if (IsIconic(hwnd)) ShowWindow(hwnd, 9);   // SW_RESTORE
            IntPtr fg = GetForegroundWindow();
            uint fgPid;
            uint fgThread = GetWindowThreadProcessId(fg, out fgPid);
            uint tPid;
            uint targetThread = GetWindowThreadProcessId(hwnd, out tPid);
            uint curThread = GetCurrentThreadId();
            bool a1 = false, a2 = false;
            if (fgThread != 0 && fgThread != curThread) a1 = AttachThreadInput(curThread, fgThread, true);
            if (targetThread != 0 && targetThread != curThread) a2 = AttachThreadInput(curThread, targetThread, true);
            try
            {
                keybd_event(0x12, 0, 0, UIntPtr.Zero);
                keybd_event(0x12, 0, 2, UIntPtr.Zero);
                BringWindowToTop(hwnd);
                SetForegroundWindow(hwnd);
            }
            finally
            {
                if (a2) AttachThreadInput(curThread, targetThread, false);
                if (a1) AttachThreadInput(curThread, fgThread, false);
            }
            return GetForegroundWindow() == hwnd;
        }
        catch { return false; }
    }
}

public static class HudWatch
{
    public static volatile bool Dirty = false;
    public static void Hook(FileSystemWatcher w)
    {
        w.Changed += delegate(object s, FileSystemEventArgs e) { Dirty = true; };
        w.Created += delegate(object s, FileSystemEventArgs e) { Dirty = true; };
        w.Deleted += delegate(object s, FileSystemEventArgs e) { Dirty = true; };
        w.Renamed += delegate(object s, RenamedEventArgs e) { Dirty = true; };
        w.Error += delegate(object s, ErrorEventArgs e) { Dirty = true; };
    }
    public static bool TakeDirty()
    {
        if (Dirty) { Dirty = false; return true; }
        return false;
    }
}

// HUD-only audio: tiny synthesized chimes rendered at the configured HUD volume (amplitude scaling).
// This is completely independent of Windows system-sound settings and never touches system volume.
public static class HudAudio
{
    private const int SampleRate = 44100;
    private static System.Media.SoundPlayer _infoPlayer = null;
    private static System.Media.SoundPlayer _alertPlayer = null;
    private static MemoryStream _infoStream = null;
    private static MemoryStream _alertStream = null;
    private static int _infoPct = -1;
    private static int _alertPct = -1;
    private static readonly object _lock = new object();

    // v2.1: release the previous SoundPlayer + backing MemoryStream before rebuilding at a new volume
    private static void ReleasePlayer(ref System.Media.SoundPlayer player, ref MemoryStream stream)
    {
        try { if (player != null) player.Stop(); } catch { }
        try { if (player != null) player.Dispose(); } catch { }
        try { if (stream != null) stream.Dispose(); } catch { }
        player = null;
        stream = null;
    }

    private static void AddTone(short[] pcm, double startSec, double durSec, double freq, double amp, double attackSec, double decayTau, double harmonic2)
    {
        int start = (int)(startSec * SampleRate);
        int len = (int)(durSec * SampleRate);
        if (start >= pcm.Length) return;
        if (start + len > pcm.Length) len = pcm.Length - start;
        for (int i = 0; i < len; i++)
        {
            double t = (double)i / SampleRate;
            double env;
            if (t < attackSec) env = t / attackSec; else env = Math.Exp(-(t - attackSec) / decayTau);
            double s = Math.Sin(2.0 * Math.PI * freq * t) + harmonic2 * Math.Sin(4.0 * Math.PI * freq * t);
            double v = amp * env * s / (1.0 + harmonic2);
            double mixed = pcm[start + i] / 32768.0 + v;
            if (mixed > 0.999) mixed = 0.999;
            if (mixed < -0.999) mixed = -0.999;
            pcm[start + i] = (short)(mixed * 32767.0);
        }
    }

    private static void WriteAscii(BinaryWriter bw, string s)
    {
        bw.Write(System.Text.Encoding.ASCII.GetBytes(s));
    }

    private static byte[] BuildWave(int kind, int volumePct)
    {
        double vol = Math.Max(0.0, Math.Min(100.0, (double)volumePct)) / 100.0;
        double master = (kind == 1 ? 0.72 : 0.62) * vol;
        double durSec = (kind == 1 ? 0.50 : 0.62);
        int n = (int)(SampleRate * durSec);
        short[] pcm = new short[n];
        if (vol > 0.0)
        {
            if (kind == 1)
            {
                // alert: two short, slightly lower "di-di" pulses (E5) with a soft second harmonic
                AddTone(pcm, 0.00, 0.11, 659.25, master, 0.004, 0.045, 0.22);
                AddTone(pcm, 0.16, 0.11, 659.25, master, 0.004, 0.045, 0.22);
            }
            else
            {
                // info: gentle rising two-note chime (B5 -> E6)
                AddTone(pcm, 0.00, 0.30, 987.77, master * 0.85, 0.006, 0.085, 0.20);
                AddTone(pcm, 0.105, 0.50, 1318.51, master, 0.008, 0.135, 0.18);
            }
            int fade = Math.Min(n, (int)(SampleRate * 0.02));
            for (int i = 0; i < fade; i++) { double g = (double)i / fade; pcm[n - 1 - i] = (short)(pcm[n - 1 - i] * g); }
        }
        using (MemoryStream ms = new MemoryStream())
        using (BinaryWriter bw = new BinaryWriter(ms))
        {
            int dataLen = n * 2;
            WriteAscii(bw, "RIFF");
            bw.Write((uint)(36 + dataLen));
            WriteAscii(bw, "WAVE");
            WriteAscii(bw, "fmt ");
            bw.Write((uint)16);
            bw.Write((ushort)1);
            bw.Write((ushort)1);
            bw.Write((uint)SampleRate);
            bw.Write((uint)(SampleRate * 2));
            bw.Write((ushort)2);
            bw.Write((ushort)16);
            WriteAscii(bw, "data");
            bw.Write((uint)dataLen);
            for (int i = 0; i < n; i++) bw.Write(pcm[i]);
            bw.Flush();
            return ms.ToArray();
        }
    }

    public static void Play(int kind, double volume)
    {
        try
        {
            double v = Math.Max(0.0, Math.Min(1.0, volume));
            int pct = (int)Math.Round(v * 100.0, MidpointRounding.AwayFromZero);
            if (pct <= 0) return;
            lock (_lock)
            {
                if (kind == 1)
                {
                    if (_alertPlayer == null || _alertPct != pct)
                    {
                        ReleasePlayer(ref _alertPlayer, ref _alertStream);
                        MemoryStream ms = new MemoryStream(BuildWave(1, pct));
                        System.Media.SoundPlayer sp = new System.Media.SoundPlayer(ms);
                        sp.Load();
                        _alertStream = ms;
                        _alertPlayer = sp;
                        _alertPct = pct;
                    }
                    _alertPlayer.Play();
                }
                else
                {
                    if (_infoPlayer == null || _infoPct != pct)
                    {
                        ReleasePlayer(ref _infoPlayer, ref _infoStream);
                        MemoryStream ms = new MemoryStream(BuildWave(0, pct));
                        System.Media.SoundPlayer sp = new System.Media.SoundPlayer(ms);
                        sp.Load();
                        _infoStream = ms;
                        _infoPlayer = sp;
                        _infoPct = pct;
                    }
                    _infoPlayer.Play();
                }
            }
        }
        catch { }
    }
}
'@

try { Add-Type -TypeDefinition $nativeSource -Language CSharp -ErrorAction Stop } catch { }

# ---------------------------------------------------------------------------
#  paths + configuration
# ---------------------------------------------------------------------------
$script:ScriptDir = Split-Path -Parent $PSCommandPath
# Runtime data (config.json / sessions / hud-debug.log) lives next to the scripts - i.e. inside the install dir (now on D:).
# ANTIGRAVITY_HUD_DATA can override the data folder (used by tests / advanced setups).
$script:DataDir = $script:ScriptDir
if ($env:ANTIGRAVITY_HUD_DATA) { $script:DataDir = [IO.Path]::GetFullPath($env:ANTIGRAVITY_HUD_DATA) }
$script:SessionsDir = Join-Path $script:DataDir 'sessions'
try { [void][IO.Directory]::CreateDirectory($script:DataDir) } catch { }
try { [void][IO.Directory]::CreateDirectory($script:SessionsDir) } catch { }

function ConvertTo-HashTable($obj) {
    $h = @{}
    if ($null -ne $obj) {
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
    }
    return $h
}

function Merge-JsonInto([string]$path, $target) {
    if (-not [IO.File]::Exists($path)) { return }
    try {
        $txt = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($txt)) { return }
        $o = $txt | ConvertFrom-Json
        if ($null -eq $o) { return }
        foreach ($p in $o.PSObject.Properties) {
            if ($p.Name -eq 'position') { if ($null -eq $p.Value) { $target['position'] = $null } else { $target['position'] = ConvertTo-HashTable $p.Value }; continue }
            if ($null -eq $p.Value) { continue }
            $target[$p.Name] = $p.Value
        }
    } catch { }
}

$script:Cfg = [ordered]@{
    collapsedWidth      = 320.0
    barHeight           = 34.0
    rightMargin         = 16.0
    bottomMargin        = 12.0
    opacity             = 1.0
    idleFadeSeconds     = 15.0
    idleOpacity         = 0.25
    approvalWaitSeconds = 6.0
    staleRunningMinutes = 10.0
    recentMinutes       = 30.0
    retentionHours      = 24.0
    muted               = $false
    soundVolume         = 70.0
    soundOnWaiting      = $true
    soundOnComplete     = $true
    soundOnError        = $true
    soundOnStall        = $true
    pinned              = @()
    ignored             = @()
    stallWarnSeconds    = 300.0
    panelGap            = 6.0
    panelMaxHeight      = 260.0
    position            = $null
    debug               = $false
    approvalTools       = @('run_command', 'edit_file', 'write_file', 'create_file', 'delete_file', 'apply_patch', 'execute_command', 'run_terminal_cmd', 'bash', 'shell')
}
Merge-JsonInto (Join-Path $script:ScriptDir 'config.default.json') $script:Cfg
Merge-JsonInto (Join-Path $script:DataDir 'config.json') $script:Cfg

function Clamp-Double($v, [double]$min, [double]$max) {
    $d = 0.0
    try { $d = [double]$v } catch { $d = $min }
    if ($d -lt $min) { $d = $min }
    if ($d -gt $max) { $d = $max }
    return $d
}

$script:Opt = @{
    W                 = Clamp-Double $script:Cfg['collapsedWidth'] 280.0 420.0
    BarH              = Clamp-Double $script:Cfg['barHeight'] 28.0 48.0
    RightMargin       = Clamp-Double $script:Cfg['rightMargin'] 0.0 400.0
    BottomMargin      = Clamp-Double $script:Cfg['bottomMargin'] 0.0 400.0
    MainOpacity       = Clamp-Double $script:Cfg['opacity'] 0.35 1.0
    IdleFadeSeconds   = Clamp-Double $script:Cfg['idleFadeSeconds'] 1.0 3600.0
    IdleOpacity       = Clamp-Double $script:Cfg['idleOpacity'] 0.05 1.0
    ApprovalWaitSec   = Clamp-Double $script:Cfg['approvalWaitSeconds'] 1.0 600.0
    StaleRunningMin   = Clamp-Double $script:Cfg['staleRunningMinutes'] 1.0 1440.0
    RecentMinutes     = Clamp-Double $script:Cfg['recentMinutes'] 0.0 10080.0
    RetentionHours    = Clamp-Double $script:Cfg['retentionHours'] 0.0 8760.0
    PanelGap          = Clamp-Double $script:Cfg['panelGap'] 0.0 40.0
    PanelMaxHeight    = Clamp-Double $script:Cfg['panelMaxHeight'] 120.0 900.0
    Muted             = $false
    SoundOnWaiting    = $true
    SoundOnComplete   = $true
    SoundOnError      = $true
    SoundOnStall      = $true
    SoundVolume       = Clamp-Double $script:Cfg['soundVolume'] 0.0 100.0
    StallWarnSec      = Clamp-Double $script:Cfg['stallWarnSeconds'] 0.0 3600.0
    Pinned            = @()
    Ignored           = @()
    ApprovalTools     = @()
}
try { $script:Opt.Muted = [bool]$script:Cfg['muted'] } catch { }
try { $script:Opt.SoundOnWaiting = [bool]$script:Cfg['soundOnWaiting'] } catch { $script:Opt.SoundOnWaiting = $true }
try { $script:Opt.SoundOnComplete = [bool]$script:Cfg['soundOnComplete'] } catch { $script:Opt.SoundOnComplete = $true }
try { $script:Opt.SoundOnError = [bool]$script:Cfg['soundOnError'] } catch { $script:Opt.SoundOnError = $true }
try { $script:Opt.SoundOnStall = [bool]$script:Cfg['soundOnStall'] } catch { $script:Opt.SoundOnStall = $true }
$pinnedInit = @()
try { foreach ($px in @($script:Cfg['pinned'])) { if ($px) { $pinnedInit += [string]$px } } } catch { }
$script:Opt.Pinned = @($pinnedInit)
$ignoredInit = @()
try { foreach ($ix in @($script:Cfg['ignored'])) { if ($ix) { $ignoredInit += [string]$ix } } } catch { }
$script:Opt.Ignored = @($ignoredInit)
try { $script:Debug = [bool]$script:Cfg['debug'] } catch { $script:Debug = $false }
$tmpTools = @()
try { foreach ($t in @($script:Cfg['approvalTools'])) { if ($t) { $tmpTools += ([string]$t).ToLowerInvariant() } } } catch { }
if ($tmpTools.Count -gt 0) { $script:Opt.ApprovalTools = $tmpTools }

$script:Colors = @{
    running      = '#38BDF8'
    waiting_user = '#F59E0B'
    completed    = '#22C55E'
    error        = '#EF4444'
    stalled      = '#F43F5E'
    canceled     = '#6B7280'
    idle         = '#94A3B8'
}

function Get-Color([string]$hex) { return [System.Windows.Media.ColorConverter]::ConvertFromString($hex) }
function New-Brush([string]$hex) { return [System.Windows.Media.SolidColorBrush]::new((Get-Color $hex)) }

function Parse-Iso([string]$s) {
    if (-not $s) { return $null }
    try { return [DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).UtcDateTime } catch { return $null }
}

function Format-Elapsed([double]$sec) {
    if ($sec -lt 0) { $sec = 0 }
    $t = [int][Math]::Floor($sec)
    $m = [int][Math]::Floor($t / 60)
    $s = $t % 60
    if ($m -ge 100) {
        $h = [int][Math]::Floor($m / 60)
        $m = $m % 60
        return ('{0}:{1:00}:{2:00}' -f $h, $m, $s)
    }
    return ('{0:00}:{1:00}' -f $m, $s)
}

$script:HudVersion = 'v2.1'
$script:EventLog = @()

function Write-DebugLog([string]$msg) {
    # in-memory ring buffer for the diagnostics panel (independent of "debug": true)
    try {
        if ($null -eq $script:EventLog) { $script:EventLog = @() }
        $script:EventLog += ([DateTime]::Now.ToString('HH:mm:ss') + ' ' + $msg)
        if ($script:EventLog.Count -gt 60) { $script:EventLog = @($script:EventLog | Select-Object -Last 40) }
    } catch { }
    if (-not $script:Debug) { return }
    try {
        $line = '[' + [DateTime]::Now.ToString('HH:mm:ss.fff') + '] ' + $msg + [Environment]::NewLine
        [IO.File]::AppendAllText((Join-Path $script:DataDir 'hud-debug.log'), $line, [Text.UTF8Encoding]::new($false))
    } catch { }
}

function Save-HudConfig {
    $tmp = $null
    try {
        $script:Cfg['muted'] = [bool]$script:Opt.Muted
        $script:Cfg['soundVolume'] = [int][Math]::Round([double]$script:Opt.SoundVolume)
        $script:Cfg['soundOnWaiting'] = [bool]$script:Opt.SoundOnWaiting
        $script:Cfg['soundOnComplete'] = [bool]$script:Opt.SoundOnComplete
        $script:Cfg['soundOnError'] = [bool]$script:Opt.SoundOnError
        $script:Cfg['soundOnStall'] = [bool]$script:Opt.SoundOnStall
        $script:Cfg['approvalWaitSeconds'] = [int][Math]::Round([double]$script:Opt.ApprovalWaitSec)
        $script:Cfg['stallWarnSeconds'] = [int][Math]::Round([double]$script:Opt.StallWarnSec)
        $script:Cfg['recentMinutes'] = [int][Math]::Round([double]$script:Opt.RecentMinutes)
        $script:Cfg['idleFadeSeconds'] = [int][Math]::Round([double]$script:Opt.IdleFadeSeconds)
        $script:Cfg['pinned'] = @($script:Opt.Pinned)
        $script:Cfg['ignored'] = @($script:Opt.Ignored)
        $path = Join-Path $script:DataDir 'config.json'
        $json = $script:Cfg | ConvertTo-Json -Depth 8
        $tmp = $path + '.' + $PID + '.tmp'
        [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
    } catch {
        if ($tmp) { try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { } }
        Write-DebugLog ('save-config-error: ' + $_)
    }
}


# ---------------------------------------------------------------------------
#  positioning
# ---------------------------------------------------------------------------
function Get-DefaultPosition {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $left = $wa.Right - $script:Opt.W - $script:Opt.RightMargin
    $bottom = $wa.Bottom - $script:Opt.BottomMargin
    return @{ Left = $left; Bottom = $bottom }
}

function Test-PositionOnScreen([double]$left, [double]$top) {
    try {
        $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vt = [System.Windows.SystemParameters]::VirtualScreenTop
        $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
        $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
        if ($left -gt ($vl + $vw - 80.0)) { return $false }
        if (($left + $script:Opt.W) -lt ($vl + 80.0)) { return $false }
        if ($top -lt ($vt - 4.0)) { return $false }
        if ($top -gt ($vt + $vh - 24.0)) { return $false }
        return $true
    } catch { return $false }
}

# ---------------------------------------------------------------------------
#  session store + view models
# ---------------------------------------------------------------------------
$script:Sessions = @{}
$script:PrevStatus = @{}
$script:SoundLast = @{}
$script:Items = @()
$script:LastSyncUtc = [DateTime]::MinValue
$script:RowViews = @{}
$script:RowSig = ''
$script:Busy = $false

function Read-SessionFile([string]$file) {
    $fs = $null
    $txt = ''
    try {
        $fs = [IO.FileStream]::new($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
        $txt = $sr.ReadToEnd()
        $sr.Dispose()
    } finally {
        if ($fs) { $fs.Dispose() }
    }
    if ([string]::IsNullOrWhiteSpace($txt)) { return $null }
    $o = $txt | ConvertFrom-Json
    if ($null -eq $o) { return $null }
    return (ConvertTo-HashTable $o)
}

function Sync-Sessions {
    $now = [DateTime]::UtcNow
    $new = @{}
    $files = @()
    try { $files = @(Get-ChildItem -LiteralPath $script:SessionsDir -Filter '*.json' -File -ErrorAction SilentlyContinue) } catch { $files = @() }
    foreach ($f in $files) {
        try {
            $st = Read-SessionFile $f.FullName
            if ($null -eq $st) { continue }
            $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            if (-not $st.ContainsKey('rootConversationId') -or -not $st['rootConversationId']) { $st['rootConversationId'] = $id }
            $new[$id] = $st
        } catch { Write-DebugLog ('read-session: ' + $f.Name + ' ' + $_.Exception.Message) }
    }
    # prune very old sessions and abandoned temp files (best effort)
    try {
        if ($script:Opt.RetentionHours -gt 0.0) {
            $retTicks = [TimeSpan]::FromHours($script:Opt.RetentionHours).Ticks
            foreach ($f in $files) {
                $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
                $st = $new[$id]
                $ref = $null
                if ($null -ne $st) { $ref = Parse-Iso ([string]$st['updatedAtUtc']) }
                if ($null -eq $ref) { $ref = $f.LastWriteTimeUtc }
                if (($now - $ref).Ticks -gt $retTicks) {
                    try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue } catch { }
                    $new.Remove($id)
                }
            }
        }
        $tmpFiles = @()
        try { $tmpFiles = @(Get-ChildItem -LiteralPath $script:SessionsDir -Filter '*.tmp' -File -ErrorAction SilentlyContinue) } catch { }
        foreach ($tf in $tmpFiles) {
            if (($now - $tf.LastWriteTimeUtc).TotalMinutes -gt 5.0) { try { Remove-Item -LiteralPath $tf.FullName -Force -ErrorAction SilentlyContinue } catch { } }
        }
    } catch { }
    $script:Sessions = $new
    foreach ($k in @($script:PrevStatus.Keys)) { if (-not $new.ContainsKey($k)) { $script:PrevStatus.Remove($k) } }
    foreach ($k in @($script:SoundLast.Keys)) { if (-not $new.ContainsKey($k)) { $script:SoundLast.Remove($k) } }
    # v2.1: drop ignored IDs whose session file no longer exists (expired/pruned/removed)
    try {
        $ignList = @($script:Opt.Ignored)
        $ignKeep = @()
        foreach ($ig in $ignList) { if ($ig -and $new.ContainsKey([string]$ig)) { $ignKeep += [string]$ig } }
        if ($ignKeep.Count -ne $ignList.Count) {
            $script:Opt.Ignored = @($ignKeep)
            Save-HudConfig
            Write-DebugLog ('ignored pruned -> ' + $ignKeep.Count)
        }
    } catch { }
}

function Get-SessionView($id, $st, [DateTime]$now) {
    $rawStatus = [string]$st['status']
    if (-not $rawStatus) { $rawStatus = 'idle' }
    $term = [string]$st['terminationReason']
    $eff = $rawStatus
    $upd = Parse-Iso ([string]$st['updatedAtUtc'])
    if ($null -eq $upd) { $upd = $now }
    $start = Parse-Iso ([string]$st['startedAtUtc'])
    if ($null -eq $start) { $start = $upd }
    $comp = Parse-Iso ([string]$st['completedAtUtc'])
    $pendingName = [string]$st['pendingToolName']
    $errKind = [string]$st['errorKind']
    $src = ([string]$st['source']).ToLowerInvariant()
    if ($id -like 'codex-*' -or $src -eq 'codex') { $agent = 'codex' } else { $agent = 'antigravity' }

    # model call in flight (PreInvocation -> PostInvocation): used to detect a hanging request
    $mcActive = $false
    try { $mcActive = [bool]$st['modelCallActive'] } catch { $mcActive = $false }
    $mcSince = Parse-Iso ([string]$st['modelCallSinceUtc'])
    $stallSec = 0.0
    if ($mcActive -and $null -ne $mcSince) {
        $stallSec = ($now - $mcSince).TotalSeconds
        if ($stallSec -lt 0) { $stallSec = 0.0 }
    }

    if ($rawStatus -eq 'waiting_user') {
        if (($now - $upd).TotalMinutes -ge $script:Opt.StaleRunningMin) { $eff = 'idle' }
    } elseif ($rawStatus -eq 'running') {
        $since = Parse-Iso ([string]$st['pendingToolSinceUtc'])
        if ($pendingName -and $since -and ($script:Opt.ApprovalTools -contains $pendingName.ToLowerInvariant()) -and (($now - $since).TotalSeconds -ge $script:Opt.ApprovalWaitSec)) {
            $eff = 'waiting_user'
        } elseif (($now - $upd).TotalMinutes -ge $script:Opt.StaleRunningMin) {
            $eff = 'idle'
        } elseif ($mcActive -and $null -ne $mcSince -and $script:Opt.StallWarnSec -gt 0.0 -and $stallSec -ge $script:Opt.StallWarnSec) {
            # Request never came back and no error was reported (yet): almost always a dead network / hung request.
            $eff = 'stalled'
        }
    } elseif ($rawStatus -ne 'completed' -and $rawStatus -ne 'error') {
        $eff = 'idle'
    }
    if ($eff -eq 'error' -and ($term -eq 'USER_CANCELED' -or $term -eq 'CANCELLED')) { $eff = 'canceled' }

    if ($eff -eq 'running' -or $eff -eq 'waiting_user' -or $eff -eq 'stalled') {
        $end = $now
    } else {
        $end = $comp
        if ($null -eq $end) { $end = $upd }
    }
    $elapsed = ($end - $start).TotalSeconds
    if ($elapsed -lt 0) { $elapsed = 0.0 }
    $timer = Format-Elapsed $elapsed
    # waiting_user: how long has the user been waited on (not the total task runtime)
    $waitSec = 0.0
    $waitTimer = ''
    if ($eff -eq 'waiting_user') {
        $ws = Parse-Iso ([string]$st['pendingToolSinceUtc'])
        if ($null -eq $ws -or $ws -gt $now) { $ws = $upd }
        $waitSec = ($now - $ws).TotalSeconds
        if ($waitSec -lt 0) { $waitSec = 0.0 }
        $waitTimer = Format-Elapsed $waitSec
    }

    $pm = [string]$st['progressMode']
    if (-not $pm) { $pm = 'indeterminate' }
    $pct = 0
    try { $pct = [int]$st['percent'] } catch { $pct = 0 }
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }
    $done = $st['stepsDone']
    $total = $st['stepsTotal']
    $hasCounts = ($null -ne $total -and [int]$total -gt 0)
    if ($eff -eq 'completed') { $pct = 100 }
    $isDet = ($pm -eq 'determinate')

    if ($eff -eq 'waiting_user') {
        # waiting state shows the wait duration ("等 02:15"), not total runtime
        $progShort = '等 ' + $waitTimer
        $progLong = '等 ' + $waitTimer
        if ($isDet) { $progLong = $progLong + ' · ' + [string]$pct + '%' }
    } elseif ($eff -eq 'completed') {
        # completed shows percent plus total elapsed time (counts dropped here to keep the title readable)
        $progShort = '100% · ' + $timer
        $progLong = '100% · ' + $timer
    } elseif ($isDet) {
        $progShort = ([string]$pct) + '%'
        if ($hasCounts) { $progLong = ([string]$pct) + '% (' + [string]$done + '/' + [string]$total + ')' } else { $progLong = ([string]$pct) + '%' }
    } else {
        # running / stalled / error in timer mode show the current-round elapsed time
        $progShort = $timer
        $progLong = $timer
    }

    $barPct = -2.0
    if ($eff -eq 'completed') { $barPct = 100.0 }
    elseif ($eff -eq 'stalled') { if ($isDet) { $barPct = [double]$pct } else { $barPct = -2.0 } }
    elseif ($isDet) { $barPct = [double]$pct }
    elseif ($eff -eq 'running' -or $eff -eq 'waiting_user') { $barPct = -1.0 }
    else { $barPct = -2.0 }

    $title = [string]$st['title']
    if (-not $title) { $title = 'Antigravity 任务' }
    $project = [string]$st['projectName']
    $action = [string]$st['currentAction']
    $errMsg = [string]$st['errorMessage']
    if (-not $action) {
        if ($eff -eq 'completed') { $action = '已完成' }
        elseif ($eff -eq 'error') { if ($errMsg) { $action = $errMsg } else { $action = '执行出错' } }
        elseif ($eff -eq 'canceled') { $action = '已取消' }
    }
    if ($eff -eq 'stalled') { $action = '模型无响应，可能网络超时或正在重试' }

    $rowAction = $action
    $main = $title
    if ($eff -eq 'running') {
        if ($action) { $main = $action } else { $main = $title }
    } elseif ($eff -eq 'stalled') {
        $main = '模型无响应 · 可能网络超时'
    } elseif ($eff -eq 'error') {
        if ($errMsg) {
            if ($errKind -eq 'timeout' -or $errKind -eq 'network' -or $errKind -eq 'limit') {
                $main = $errMsg
                $rowAction = $errMsg
            } else {
                $main = '出错: ' + $errMsg
                $rowAction = '出错: ' + $errMsg
            }
        } else {
            $main = '执行出错'
            $rowAction = '执行出错'
        }
    }

    $isActive = ($eff -eq 'running' -or $eff -eq 'waiting_user' -or $eff -eq 'stalled')
    $sortTicks = 0L
    if ($isActive) { $sortTicks = $upd.Ticks }
    else {
        $rt = $comp
        if ($null -eq $rt) { $rt = $upd }
        $sortTicks = $rt.Ticks
    }
    $priority = 4
    if ($eff -eq 'waiting_user') { $priority = 0 }
    elseif ($eff -eq 'stalled') { $priority = 1 }
    elseif ($eff -eq 'running') { $priority = 2 }
    elseif ($eff -eq 'completed') { $priority = 3 }

    return @{
        id         = $id
        rawStatus  = $rawStatus
        eff        = $eff
        isActive   = $isActive
        agent      = $agent
        title      = $title
        project    = $project
        action     = $rowAction
        main       = $main
        progShort  = $progShort
        progLong   = $progLong
        barPct     = $barPct
        isDet      = $isDet
        updated    = $upd
        completed  = $comp
        elapsed    = $elapsed
        timer      = $timer
        waitSec    = $waitSec
        waitTimer  = $waitTimer
        pinned     = $false
        error      = $errMsg
        errorKind  = $errKind
        stallSec   = $stallSec
        priority   = $priority
        sortTicks  = $sortTicks
    }
}

function Play-HudSound([string]$id, [DateTime]$now, [string]$kind) {
    try {
        $vol = [double]$script:Opt.SoundVolume / 100.0
        if ($vol -le 0.0) { return }
        $last = 0L
        if ($script:SoundLast.ContainsKey($id)) { $last = [long]$script:SoundLast[$id] }
        if (($now.Ticks - $last) -lt (10L * [TimeSpan]::TicksPerSecond)) { return }
        $script:SoundLast[$id] = $now.Ticks
        $k = 0
        if ($kind -eq 'alert') { $k = 1 }
        [HudAudio]::Play($k, $vol)
        Write-DebugLog ('sound ' + $id + ' ' + $kind + ' vol=' + [int][Math]::Round([double]$script:Opt.SoundVolume) + '%')
    } catch { Write-DebugLog ('sound-error: ' + $_) }
}

function Play-PreviewSound([string]$kind = 'info', [switch]$Force) {
    try {
        if (-not $Force) { if ([bool]$script:Opt.Muted) { return } }
        $vol = [double]$script:Opt.SoundVolume / 100.0
        if ($vol -le 0.0) { return }
        $k = 0
        if ($kind -eq 'alert') { $k = 1 }
        [HudAudio]::Play($k, $vol)
        Write-DebugLog ('preview ' + $kind + ' vol=' + [int][Math]::Round([double]$script:Opt.SoundVolume) + '%')
    } catch { Write-DebugLog ('preview-error: ' + $_) }
}

function Play-TestTone([double]$volumePercent, [int]$kind) {
    try {
        if ($volumePercent -le 0.0) { return }
        [HudAudio]::Play($kind, ($volumePercent / 100.0))
        $nm = 'info'
        if ($kind -eq 1) { $nm = 'alert' }
        Write-DebugLog ('preview ' + $nm + ' vol=' + [int][Math]::Round($volumePercent) + '%')
    } catch { Write-DebugLog ('preview-error: ' + $_) }
}

function Build-Items([DateTime]$now) {
    $list = @()
    foreach ($k in @($script:Sessions.Keys)) {
        # v2.1: ignored tasks stay on disk (so running hooks don't make them "resurrect") but are fully hidden
        if (@($script:Opt.Ignored) -contains $k) {
            if ($script:PrevStatus.ContainsKey($k)) { $script:PrevStatus.Remove($k) }
            continue
        }
        $st = $script:Sessions[$k]
        $v = Get-SessionView $k $st $now
        $v.pinned = ($script:Opt.Pinned -contains $k)

        # status transition tracking + gentle sound
        $prev = $script:PrevStatus[$k]
        if ($null -eq $prev) {
            $script:PrevStatus[$k] = $v.eff
        } elseif ($prev -ne $v.eff) {
            $script:PrevStatus[$k] = $v.eff
            Write-DebugLog ('transition ' + $k + ' ' + $prev + ' -> ' + $v.eff)
            $notify = $false
            $sndKind = 'info'
            if ($v.eff -eq 'waiting_user') {
                if ([bool]$script:Opt.SoundOnWaiting) { $notify = $true }
            } elseif ($v.eff -eq 'completed') {
                if ([bool]$script:Opt.SoundOnComplete) { $notify = $true }
            } elseif ($v.eff -eq 'error') {
                if ([bool]$script:Opt.SoundOnError) { $notify = $true; $sndKind = 'alert' }
            } elseif ($v.eff -eq 'stalled') {
                if ([bool]$script:Opt.SoundOnStall) { $notify = $true; $sndKind = 'alert' }
            }
            if ($notify -and -not $script:Opt.Muted) { Play-HudSound $k $now $sndKind }
        }

        if (-not $v.isActive -and -not $v.pinned -and $script:Opt.RecentMinutes -gt 0.0) {
            $refTime = $v.completed
            if ($null -eq $refTime) { $refTime = $v.updated }
            if (($now - $refTime).TotalMinutes -gt $script:Opt.RecentMinutes) { continue }
        }
        $list += $v
    }
    # pinned tasks come first (higher priority than any state); then state priority; then most recent
    $sorted = @($list | Sort-Object -Property @{ Expression = { if ($_.pinned) { 0 } else { 1 } }; Ascending = $true }, @{ Expression = { $_.priority }; Ascending = $true }, @{ Expression = { $_.sortTicks }; Descending = $true })
    foreach ($s in $sorted) { $s }
}

# ---------------------------------------------------------------------------
#  build the WPF UI
# ---------------------------------------------------------------------------
$script:Ui = @{}
$ui = $script:Ui
$W = $script:Opt.W
$barH = $script:Opt.BarH

$ui.FontUI = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI, Segoe UI')
$ui.FontMono = [System.Windows.Media.FontFamily]::new('Consolas')
$ui.FontIcon = [System.Windows.Media.FontFamily]::new('Segoe MDL2 Assets')
$ui.RowHoverBrush = New-Brush '#14FFFFFF'
$ui.BarText = ''
$ui.BarProg = ''
$ui.BadgeText = ''
$ui.BarKey = ''
$ui.PanelH = -1.0
$ui.ScrollH = -1.0
$ui.HeaderCount = -1

$win = [System.Windows.Window]::new()
$win.Title = 'Antigravity HUD'
$win.WindowStyle = [System.Windows.WindowStyle]::None
$win.AllowsTransparency = $true
$win.Background = [System.Windows.Media.Brushes]::Transparent
$win.Topmost = $true
$win.ShowInTaskbar = $false
$win.ShowActivated = $false
$win.ResizeMode = [System.Windows.ResizeMode]::NoResize
$win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
$win.Width = $W
$win.Height = $barH
$win.Opacity = 0.0
$win.UseLayoutRounding = $true
$win.SnapsToDevicePixels = $true

$initLeft = $null
$initBottom = $null
$pos = $script:Cfg['position']
if ($null -ne $pos) {
    try {
        $pl = [double]$pos['left']
        $pt = [double]$pos['top']
        if (Test-PositionOnScreen $pl $pt) { $initLeft = $pl; $initBottom = $pt + $barH }
    } catch { }
}
if ($null -eq $initLeft) {
    $d0 = Get-DefaultPosition
    $initLeft = $d0.Left
    $initBottom = $d0.Bottom
}
$script:AnchorBottom = [double]$initBottom
$win.Left = [double]$initLeft
$win.Top = $script:AnchorBottom - $barH
$ui.Win = $win

# ----- root -----
$root = [System.Windows.Controls.Grid]::new()
$root.Background = [System.Windows.Media.Brushes]::Transparent
[void]$root.RowDefinitions.Add([System.Windows.Controls.RowDefinition]::new())
[void]$root.RowDefinitions.Add([System.Windows.Controls.RowDefinition]::new())
[void]$root.RowDefinitions.Add([System.Windows.Controls.RowDefinition]::new())
$root.RowDefinitions[0].Height = [System.Windows.GridLength]::new(0.0)
$root.RowDefinitions[1].Height = [System.Windows.GridLength]::new(0.0)
$root.RowDefinitions[2].Height = [System.Windows.GridLength]::new($barH)
$ui.Root = $root
$win.Content = $root

# ----- collapsed capsule -----
$bar = [System.Windows.Controls.Border]::new()
$bar.Width = $W
$bar.Height = $barH
$bar.CornerRadius = [System.Windows.CornerRadius]::new(($barH / 2.0))
$bar.Background = New-Brush '#E6181A20'
$bar.BorderBrush = New-Brush '#33FFFFFF'
$bar.BorderThickness = [System.Windows.Thickness]::new(1.0)
$bar.Cursor = [System.Windows.Input.Cursors]::Hand
$bar.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$bar.VerticalAlignment = [System.Windows.VerticalAlignment]::Top
[System.Windows.Controls.Grid]::SetRow($bar, 2)
$ui.Bar = $bar
[void]$root.Children.Add($bar)

$barInner = [System.Windows.Controls.Grid]::new()
$barInner.Background = [System.Windows.Media.Brushes]::Transparent
$bar.Child = $barInner

$content = [System.Windows.Controls.Grid]::new()
$content.Margin = [System.Windows.Thickness]::new(11.0, 0.0, 10.0, 0.0)
$content.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
[void]$content.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
[void]$content.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
[void]$content.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
[void]$content.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
[void]$content.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
$content.ColumnDefinitions[0].Width = [System.Windows.GridLength]::new(14.0)
$content.ColumnDefinitions[1].Width = [System.Windows.GridLength]::Auto
$content.ColumnDefinitions[2].Width = [System.Windows.GridLength]::new(1.0, [System.Windows.GridUnitType]::Star)
$content.ColumnDefinitions[3].Width = [System.Windows.GridLength]::Auto
$content.ColumnDefinitions[4].Width = [System.Windows.GridLength]::Auto
[void]$barInner.Children.Add($content)

# state lamp (glow + dot)
$dotHost = [System.Windows.Controls.Grid]::new()
$dotHost.Width = 14.0
$dotHost.Height = 14.0
$dotHost.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$dotHost.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
[System.Windows.Controls.Grid]::SetColumn($dotHost, 0)
$glow = [System.Windows.Shapes.Ellipse]::new()
$glow.Width = 14.0
$glow.Height = 14.0
$glow.Fill = New-Brush '#38BDF8'
$glow.Opacity = 0.35
$glowEffect = [System.Windows.Media.Effects.DropShadowEffect]::new()
$glowEffect.BlurRadius = 6.0
$glowEffect.ShadowDepth = 0.0
$glowEffect.Opacity = 1.0
$glowEffect.Color = Get-Color '#38BDF8'
$glow.Effect = $glowEffect
$dot = [System.Windows.Shapes.Ellipse]::new()
$dot.Width = 8.0
$dot.Height = 8.0
$dot.Fill = New-Brush '#38BDF8'
$dot.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$dot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
[void]$dotHost.Children.Add($glow)
[void]$dotHost.Children.Add($dot)
[void]$content.Children.Add($dotHost)
$ui.Glow = $glow
$ui.GlowEffect = $glowEffect
$ui.Dot = $dot

# agent tag (only shown when BOTH Antigravity and Codex tasks are present)
$chip = [System.Windows.Controls.Border]::new()
$chip.CornerRadius = [System.Windows.CornerRadius]::new(6.0)
$chip.Background = New-Brush '#3393C5FD'
$chip.Padding = [System.Windows.Thickness]::new(5.0, 1.0, 5.0, 1.0)
$chip.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$chip.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
$chip.Margin = [System.Windows.Thickness]::new(6.0, 0.0, 0.0, 0.0)
$chip.Visibility = [System.Windows.Visibility]::Collapsed
$txtChip = [System.Windows.Controls.TextBlock]::new()
$txtChip.FontFamily = $ui.FontUI
$txtChip.FontSize = 9.0
$txtChip.FontWeight = [System.Windows.FontWeights]::SemiBold
$txtChip.Foreground = New-Brush '#FFDBEAFE'
$txtChip.Text = 'CODEX'
$chip.Child = $txtChip
[System.Windows.Controls.Grid]::SetColumn($chip, 1)
[void]$content.Children.Add($chip)
$ui.Chip = $chip
$ui.TxtChip = $txtChip
$ui.ChipText = ''

# title / current action
$txtTitle = [System.Windows.Controls.TextBlock]::new()
$txtTitle.FontFamily = $ui.FontUI
$txtTitle.FontSize = 12.0
$txtTitle.Foreground = New-Brush '#F2FFFFFF'
$txtTitle.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtTitle.Margin = [System.Windows.Thickness]::new(6.0, 0.0, 8.0, 0.0)
$txtTitle.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
$txtTitle.TextWrapping = [System.Windows.TextWrapping]::NoWrap
$txtTitle.Text = ''
[System.Windows.Controls.Grid]::SetColumn($txtTitle, 2)
[void]$content.Children.Add($txtTitle)
$ui.TxtTitle = $txtTitle

# progress text (60% or 01:12)
$txtProg = [System.Windows.Controls.TextBlock]::new()
$txtProg.FontFamily = $ui.FontMono
$txtProg.FontSize = 12.0
$txtProg.Foreground = New-Brush '#D9FFFFFF'
$txtProg.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtProg.TextAlignment = [System.Windows.TextAlignment]::Right
$txtProg.MinWidth = 34.0
$txtProg.Text = ''
[System.Windows.Controls.Grid]::SetColumn($txtProg, 3)
[void]$content.Children.Add($txtProg)
$ui.TxtProg = $txtProg

# multi task badge
$badge = [System.Windows.Controls.Border]::new()
$badge.CornerRadius = [System.Windows.CornerRadius]::new(8.0)
$badge.Background = New-Brush '#26FFFFFF'
$badge.Padding = [System.Windows.Thickness]::new(5.0, 1.0, 5.0, 1.0)
$badge.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$badge.Margin = [System.Windows.Thickness]::new(6.0, 0.0, 0.0, 0.0)
$badge.Visibility = [System.Windows.Visibility]::Collapsed
$txtBadge = [System.Windows.Controls.TextBlock]::new()
$txtBadge.FontFamily = $ui.FontUI
$txtBadge.FontSize = 10.0
$txtBadge.FontWeight = [System.Windows.FontWeights]::SemiBold
$txtBadge.Foreground = New-Brush '#F2FFFFFF'
$txtBadge.Text = '+1'
$badge.Child = $txtBadge
[System.Windows.Controls.Grid]::SetColumn($badge, 4)
[void]$content.Children.Add($badge)
$ui.Badge = $badge
$ui.TxtBadge = $txtBadge

# bottom micro progress line
$trackW = $W - 22.0
$shimmerW = [Math]::Max(48.0, $trackW * 0.28)
$ui.TrackW = $trackW
$ui.ShimmerW = $shimmerW
$barCanvas = [System.Windows.Controls.Canvas]::new()
$barCanvas.Width = $trackW
$barCanvas.Height = 2.5
$barCanvas.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$barCanvas.VerticalAlignment = [System.Windows.VerticalAlignment]::Bottom
$barCanvas.Margin = [System.Windows.Thickness]::new(0.0, 0.0, 0.0, 2.5)
$barCanvas.ClipToBounds = $true
[void]$barInner.Children.Add($barCanvas)

$barTrackRect = [System.Windows.Shapes.Rectangle]::new()
$barTrackRect.Width = $trackW
$barTrackRect.Height = 2.5
$barTrackRect.RadiusX = 1.25
$barTrackRect.RadiusY = 1.25
$barTrackRect.Fill = New-Brush '#24FFFFFF'
[void]$barCanvas.Children.Add($barTrackRect)

$barFill = [System.Windows.Shapes.Rectangle]::new()
$barFill.Width = 0.0
$barFill.Height = 2.5
$barFill.RadiusX = 1.25
$barFill.RadiusY = 1.25
$barFill.Fill = New-Brush '#38BDF8'
$barFill.Visibility = [System.Windows.Visibility]::Collapsed
[System.Windows.Controls.Canvas]::SetLeft($barFill, 0.0)
[System.Windows.Controls.Canvas]::SetTop($barFill, 0.0)
[void]$barCanvas.Children.Add($barFill)
$ui.BarFill = $barFill

$barShimmer = [System.Windows.Shapes.Rectangle]::new()
$barShimmer.Width = $shimmerW
$barShimmer.Height = 2.5
$barShimmer.RadiusX = 1.25
$barShimmer.RadiusY = 1.25
$barShimmer.Fill = New-Brush '#38BDF8'
$barShimmer.Visibility = [System.Windows.Visibility]::Collapsed
$shimmerTx = [System.Windows.Media.TranslateTransform]::new()
$barShimmer.RenderTransform = $shimmerTx
[System.Windows.Controls.Canvas]::SetLeft($barShimmer, 0.0)
[System.Windows.Controls.Canvas]::SetTop($barShimmer, 0.0)
[void]$barCanvas.Children.Add($barShimmer)
$ui.BarShimmer = $barShimmer
$ui.ShimmerTx = $shimmerTx

# ----- expanded panel (anchored above the capsule) -----
$panel = [System.Windows.Controls.Border]::new()
$panel.Background = New-Brush '#FA181A20'
$panel.BorderBrush = New-Brush '#33FFFFFF'
$panel.BorderThickness = [System.Windows.Thickness]::new(1.0)
$panel.CornerRadius = [System.Windows.CornerRadius]::new(14.0)
$panel.Padding = [System.Windows.Thickness]::new(8.0, 7.0, 8.0, 8.0)
$panel.Visibility = [System.Windows.Visibility]::Collapsed
$panel.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Stretch
$panel.VerticalAlignment = [System.Windows.VerticalAlignment]::Stretch
[System.Windows.Controls.Grid]::SetRow($panel, 0)
$ui.Panel = $panel
[void]$root.Children.Add($panel)

$panelGrid = [System.Windows.Controls.Grid]::new()
[void]$panelGrid.RowDefinitions.Add([System.Windows.Controls.RowDefinition]::new())
[void]$panelGrid.RowDefinitions.Add([System.Windows.Controls.RowDefinition]::new())
$panelGrid.RowDefinitions[0].Height = [System.Windows.GridLength]::Auto
$panelGrid.RowDefinitions[1].Height = [System.Windows.GridLength]::Auto
$panel.Child = $panelGrid

$header = [System.Windows.Controls.Grid]::new()
$header.Height = 22.0
[void]$header.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
[void]$header.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
$header.ColumnDefinitions[0].Width = [System.Windows.GridLength]::new(1.0, [System.Windows.GridUnitType]::Star)
$header.ColumnDefinitions[1].Width = [System.Windows.GridLength]::Auto
[System.Windows.Controls.Grid]::SetRow($header, 0)
[void]$panelGrid.Children.Add($header)

$txtHeader = [System.Windows.Controls.TextBlock]::new()
$txtHeader.FontFamily = $ui.FontUI
$txtHeader.FontSize = 11.0
$txtHeader.Foreground = New-Brush '#8CFFFFFF'
$txtHeader.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtHeader.Text = '任务'
[System.Windows.Controls.Grid]::SetColumn($txtHeader, 0)
[void]$header.Children.Add($txtHeader)
$ui.TxtHeader = $txtHeader

$headerRight = [System.Windows.Controls.StackPanel]::new()
$headerRight.Orientation = [System.Windows.Controls.Orientation]::Horizontal
$headerRight.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$headerRight.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
[System.Windows.Controls.Grid]::SetColumn($headerRight, 1)
[void]$header.Children.Add($headerRight)

$btnMute = [System.Windows.Controls.Border]::new()
$btnMute.Width = 22.0
$btnMute.Height = 22.0
$btnMute.CornerRadius = [System.Windows.CornerRadius]::new(11.0)
$btnMute.Background = [System.Windows.Media.Brushes]::Transparent
$btnMute.Cursor = [System.Windows.Input.Cursors]::Hand
$btnMute.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtMute = [System.Windows.Controls.TextBlock]::new()
$txtMute.FontFamily = $ui.FontIcon
$txtMute.FontSize = 12.0
$txtMute.Foreground = New-Brush '#CCFFFFFF'
$txtMute.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
$txtMute.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtMute.Text = [string][char]0xE767
$btnMute.Child = $txtMute
[void]$headerRight.Children.Add($btnMute)
$ui.BtnMute = $btnMute
$ui.TxtMute = $txtMute

# HUD-only volume slider (0-100): scales our own chime amplitude, never touches Windows volume
$volCanvas = [System.Windows.Controls.Canvas]::new()
$volCanvas.Width = 68.0
$volCanvas.Height = 22.0
$volCanvas.Background = [System.Windows.Media.Brushes]::Transparent
$volCanvas.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$volCanvas.Cursor = [System.Windows.Input.Cursors]::Hand
$volCanvas.ToolTip = 'HUD 提示音音量（仅本插件，不影响系统音量）'
$volTrack = [System.Windows.Controls.Border]::new()
$volTrack.Width = 64.0
$volTrack.Height = 4.0
$volTrack.CornerRadius = [System.Windows.CornerRadius]::new(2.0)
$volTrack.Background = New-Brush '#33FFFFFF'
$volTrack.IsHitTestVisible = $false
[System.Windows.Controls.Canvas]::SetLeft($volTrack, 2.0)
[System.Windows.Controls.Canvas]::SetTop($volTrack, 9.0)
[void]$volCanvas.Children.Add($volTrack)
$volFill = [System.Windows.Controls.Border]::new()
$volFill.Height = 4.0
$volFill.CornerRadius = [System.Windows.CornerRadius]::new(2.0)
$volFill.Background = New-Brush '#FF38BDF8'
$volFill.IsHitTestVisible = $false
[System.Windows.Controls.Canvas]::SetLeft($volFill, 2.0)
[System.Windows.Controls.Canvas]::SetTop($volFill, 9.0)
[void]$volCanvas.Children.Add($volFill)
$volThumb = [System.Windows.Shapes.Ellipse]::new()
$volThumb.Width = 10.0
$volThumb.Height = 10.0
$volThumb.Fill = [System.Windows.Media.Brushes]::White
$volThumb.IsHitTestVisible = $false
[System.Windows.Controls.Canvas]::SetTop($volThumb, 6.0)
[void]$volCanvas.Children.Add($volThumb)
[void]$headerRight.Children.Add($volCanvas)
$ui.VolCanvas = $volCanvas
$ui.VolFill = $volFill
$ui.VolThumb = $volThumb

$txtVol = [System.Windows.Controls.TextBlock]::new()
$txtVol.FontFamily = $ui.FontMono
$txtVol.FontSize = 10.0
$txtVol.Foreground = New-Brush '#99FFFFFF'
$txtVol.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
$txtVol.TextAlignment = [System.Windows.TextAlignment]::Right
$txtVol.MinWidth = 28.0
$txtVol.Margin = [System.Windows.Thickness]::new(4.0, 0.0, 0.0, 0.0)
$txtVol.Text = '70%'
[void]$headerRight.Children.Add($txtVol)
$ui.TxtVol = $txtVol

$scroll = [System.Windows.Controls.ScrollViewer]::new()
$scroll.VerticalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Auto
$scroll.HorizontalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Disabled
$scroll.Margin = [System.Windows.Thickness]::new(0.0, 6.0, 0.0, 0.0)
$scroll.Focusable = $false
[System.Windows.Controls.Grid]::SetRow($scroll, 1)
[void]$panelGrid.Children.Add($scroll)
$ui.Scroll = $scroll

$rowsPanel = [System.Windows.Controls.StackPanel]::new()
$rowsPanel.Orientation = [System.Windows.Controls.Orientation]::Vertical
$scroll.Content = $rowsPanel
$ui.RowsPanel = $rowsPanel

# ----- window + input events -----
$win.add_SourceInitialized({
    try { Apply-Win32Styles } catch { Write-DebugLog ('srcinit: ' + $_) }
})
$win.add_Loaded({
    try {
        Apply-Win32Styles
        # ShowDialog made the WPF window visible with Opacity 0; hide it natively until a session exists
        if (-not $script:WinVisState -and $script:Hwnd -ne [IntPtr]::Zero) { [HudNative]::HideWin($script:Hwnd) }
    } catch { }
})

$win.add_MouseEnter({
    try {
        $script:CollapseTimer.Stop()
        if (-not $script:Expanded -and $script:HasItems) {
            $script:ExpandTimer.Stop()
            $script:ExpandTimer.Start()
        }
    } catch { }
})

$win.add_MouseLeave({
    try {
        $script:ExpandTimer.Stop()
        if ($script:Expanded) {
            $script:CollapseTimer.Stop()
            $script:CollapseTimer.Start()
        }
    } catch { }
})

$script:Drag = $null
$script:VolDragging = $false

$bar.add_MouseLeftButtonDown({
    param($s, $e)
    try {
        $script:ExpandTimer.Stop()
        $script:CollapseTimer.Stop()
        $p = $e.GetPosition($script:Ui.Win)
        $script:Drag = @{ moved = $false; grabX = $p.X; grabY = $p.Y; acc = 0.0 }
        [void]$s.CaptureMouse()
    } catch { Write-DebugLog ('down: ' + $_) }
})

$bar.add_MouseMove({
    param($s, $e)
    try {
        if ($null -eq $script:Drag) { return }
        $p = $e.GetPosition($script:Ui.Win)
        $dx = $p.X - $script:Drag.grabX
        $dy = $p.Y - $script:Drag.grabY
        if (-not $script:Drag.moved) {
            $script:Drag.acc += ([Math]::Abs($dx) + [Math]::Abs($dy))
            if ($script:Drag.acc -lt 3.0) { return }
            $script:Drag.moved = $true
        }
        $nl = $script:Ui.Win.Left + $dx
        $nt = $script:Ui.Win.Top + $dy
        $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vt = [System.Windows.SystemParameters]::VirtualScreenTop
        $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
        $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
        $ww = $script:Ui.Win.Width
        $wh = $script:Ui.Win.Height
        if ($nl -lt ($vl - $ww + 70.0)) { $nl = $vl - $ww + 70.0 }
        if ($nl -gt ($vl + $vw - 70.0)) { $nl = $vl + $vw - 70.0 }
        if ($nt -lt $vt) { $nt = $vt }
        if ($nt -gt ($vt + $vh - 24.0)) { $nt = $vt + $vh - 24.0 }
        $script:Ui.Win.Left = $nl
        $script:Ui.Win.Top = $nt
        $script:AnchorBottom = $nt + $wh
    } catch { }
})

$bar.add_MouseLeftButtonUp({
    param($s, $e)
    try {
        $dr = $script:Drag
        if ($null -eq $dr) { return }
        $script:Drag = $null
        try { [void]$s.ReleaseMouseCapture() } catch { }
        if ($dr.moved) {
            $script:AnchorBottom = $script:Ui.Win.Top + $script:Ui.Win.Height
            $collapsedTop = $script:AnchorBottom - $script:Opt.BarH
            $script:Cfg['position'] = @{ left = [Math]::Round($script:Ui.Win.Left, 1); top = [Math]::Round($collapsedTop, 1) }
            Save-HudConfig
            Write-DebugLog ('drag-saved ' + $script:Ui.Win.Left + ',' + $collapsedTop)
        } else {
            if (-not $script:Expanded) { Expand-Panel }
        }
    } catch { Write-DebugLog ('up: ' + $_) }
})

$btnMute.add_MouseLeftButtonUp({
    param($s, $e)
    try { Toggle-Mute } catch { Write-DebugLog ('mute: ' + $_) }
})
$btnMute.add_MouseEnter({
    param($s, $e)
    try { $s.Background = $script:Ui.RowHoverBrush } catch { }
})
$btnMute.add_MouseLeave({
    param($s, $e)
    try { $s.Background = [System.Windows.Media.Brushes]::Transparent } catch { }
})

$volCanvas.add_MouseLeftButtonDown({
    param($s, $e)
    try {
        $script:VolDragging = $true
        try { [void]$s.CaptureMouse() } catch { }
        if ([bool]$script:Opt.Muted) {
            $script:Opt.Muted = $false
            Update-MuteVisuals
            Save-HudConfig
        }
        $p = $e.GetPosition($s)
        Set-SoundVolume ((($p.X - 2.0) / 64.0) * 100.0)
    } catch { Write-DebugLog ('vol-down: ' + $_) }
})
$volCanvas.add_MouseMove({
    param($s, $e)
    try {
        if (-not $script:VolDragging) { return }
        $p = $e.GetPosition($s)
        Set-SoundVolume ((($p.X - 2.0) / 64.0) * 100.0)
    } catch { }
})
$volCanvas.add_MouseLeftButtonUp({
    param($s, $e)
    try {
        if (-not $script:VolDragging) { return }
        $script:VolDragging = $false
        try { [void]$s.ReleaseMouseCapture() } catch { }
        $p = $e.GetPosition($s)
        Set-SoundVolume ((($p.X - 2.0) / 64.0) * 100.0)
        Play-PreviewSound
    } catch { Write-DebugLog ('vol-up: ' + $_) }
})


# ---------------------------------------------------------------------------
#  window helpers + animations
# ---------------------------------------------------------------------------
function Apply-Win32Styles {
    try {
        $helper = [System.Windows.Interop.WindowInteropHelper]::new($script:Ui.Win)
        $h = $helper.Handle
        if ($h -ne [IntPtr]::Zero) {
            $script:Hwnd = $h
            [HudNative]::MakeNoActivate($h)
        }
    } catch { Write-DebugLog ('win32-styles: ' + $_) }
}

function Start-Breath($el, [double]$from, [double]$to, [double]$halfSec) {
    $a = [System.Windows.Media.Animation.DoubleAnimation]::new()
    $a.From = $from
    $a.To = $to
    $a.Duration = [System.Windows.Duration]::new([TimeSpan]::FromSeconds($halfSec))
    $a.AutoReverse = $true
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
}

function Start-BorderBreath([string]$fromHex, [string]$toHex, [double]$halfSec) {
    $ca = [System.Windows.Media.Animation.ColorAnimation]::new()
    $ca.From = Get-Color $fromHex
    $ca.To = Get-Color $toHex
    $ca.Duration = [System.Windows.Duration]::new([TimeSpan]::FromSeconds($halfSec))
    $ca.AutoReverse = $true
    $ca.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    if ($script:Ui.BorderBrush) { $script:Ui.BorderBrush.BeginAnimation([System.Windows.Media.SolidColorBrush]::ColorProperty, $ca) }
}

function Start-Shimmer {
    $da = [System.Windows.Media.Animation.DoubleAnimation]::new()
    $da.From = -1.0 * $script:Ui.ShimmerW
    $da.To = $script:Ui.TrackW
    $da.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(1500))
    $da.AutoReverse = $true
    $da.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $script:Ui.ShimmerTx.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $da)
}

function Apply-BarVisuals($primary) {
    $ui2 = $script:Ui
    $eff = [string]$primary.eff
    $accent = Get-Color $script:Colors[$eff]
    $ui2.Dot.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)
    $ui2.Glow.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)
    $ui2.GlowEffect.Color = $accent
    $ui2.BarFill.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)
    $ui2.BarShimmer.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)

    # stop any previous animations before switching state
    $ui2.Dot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    $ui2.Glow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    if ($ui2.BorderBrush) { $ui2.BorderBrush.BeginAnimation([System.Windows.Media.SolidColorBrush]::ColorProperty, $null) }
    $ui2.ShimmerTx.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
    $ui2.Dot.Opacity = 1.0
    $ui2.Glow.Opacity = 0.35
    $ui2.BorderBrush = [System.Windows.Media.SolidColorBrush]::new((Get-Color '#33FFFFFF'))
    $ui2.Bar.BorderBrush = $ui2.BorderBrush

    $pct = [double]$primary.barPct
    if ($pct -ge 0.0) {
        $ui2.BarFill.Visibility = [System.Windows.Visibility]::Visible
        $ui2.BarFill.Width = [Math]::Max(0.0, [Math]::Min($ui2.TrackW, $ui2.TrackW * $pct / 100.0))
        $ui2.BarShimmer.Visibility = [System.Windows.Visibility]::Collapsed
    } elseif ($pct -gt -1.5) {
        $ui2.BarFill.Visibility = [System.Windows.Visibility]::Collapsed
        $ui2.BarShimmer.Visibility = [System.Windows.Visibility]::Visible
    } else {
        $ui2.BarFill.Visibility = [System.Windows.Visibility]::Collapsed
        $ui2.BarShimmer.Visibility = [System.Windows.Visibility]::Collapsed
    }

    if ($eff -eq 'running') {
        Start-Breath $ui2.Dot 0.55 1.0 1.0
        Start-Breath $ui2.Glow 0.14 0.5 1.0
    } elseif ($eff -eq 'waiting_user') {
        Start-Breath $ui2.Dot 0.55 1.0 0.6
        Start-Breath $ui2.Glow 0.2 0.7 0.6
        Start-BorderBreath '#40F59E0B' '#F2F59E0B' 0.6
    } elseif ($eff -eq 'stalled') {
        Start-Breath $ui2.Dot 0.55 1.0 0.6
        Start-Breath $ui2.Glow 0.2 0.7 0.6
        Start-BorderBreath '#40F43F5E' '#F2F43F5E' 0.6
    } elseif ($eff -eq 'completed') {
        $ui2.Glow.Opacity = 0.45
    } elseif ($eff -eq 'error') {
        $ui2.Glow.Opacity = 0.5
    } elseif ($eff -eq 'canceled') {
        $ui2.Dot.Opacity = 0.85
        $ui2.Glow.Opacity = 0.22
    } else {
        $ui2.Dot.Opacity = 0.8
        $ui2.Glow.Opacity = 0.2
    }

    if ($pct -gt -1.5 -and $pct -lt 0.0) { Start-Shimmer }
}

function Update-Bar($primary, [int]$others, [bool]$showAgentChip) {
    $u = $script:Ui
    $t = [string]$primary.main
    if ($u.BarText -ne $t) { $u.BarText = $t; $u.TxtTitle.Text = $t }
    $p = [string]$primary.progShort
    if ($u.BarProg -ne $p) { $u.BarProg = $p; $u.TxtProg.Text = $p }
    $bt = ''
    if ($others -gt 0) { $bt = '+' + [string]$others }
    if ($u.BadgeText -ne $bt) {
        $u.BadgeText = $bt
        if ($others -gt 0) { $u.TxtBadge.Text = $bt; $u.Badge.Visibility = [System.Windows.Visibility]::Visible }
        else { $u.Badge.Visibility = [System.Windows.Visibility]::Collapsed }
    }
    # agent tag: only when tasks from BOTH agents are present, so the two agents stay distinguishable
    $chipText = ''
    if ($showAgentChip) { if ([string]$primary.agent -eq 'codex') { $chipText = 'CODEX' } else { $chipText = 'ANTIGRAVITY' } }
    if ($u.ChipText -ne $chipText) {
        $u.ChipText = $chipText
        if ($chipText) {
            $u.TxtChip.Text = $chipText
            if ($chipText -eq 'CODEX') {
                $u.Chip.Background = New-Brush '#336EE7B7'
                $u.TxtChip.Foreground = New-Brush '#FFD1FAE5'
            } else {
                $u.Chip.Background = New-Brush '#3393C5FD'
                $u.TxtChip.Foreground = New-Brush '#FFDBEAFE'
            }
            $u.Chip.Visibility = [System.Windows.Visibility]::Visible
        } else {
            $u.Chip.Visibility = [System.Windows.Visibility]::Collapsed
        }
    }
    $key = ([string]$primary.id) + '|' + ([string]$primary.eff) + '|' + ([string]$primary.barPct)
    if ($u.BarKey -ne $key) { $u.BarKey = $key; Apply-BarVisuals $primary }
}

# ---------------------------------------------------------------------------
#  expanded list rows
# ---------------------------------------------------------------------------
function New-RowView($item, [bool]$isLast) {
    $rv = @{}
    $row = [System.Windows.Controls.Border]::new()
    $row.CornerRadius = [System.Windows.CornerRadius]::new(10.0)
    $row.Background = [System.Windows.Media.Brushes]::Transparent
    $row.Height = 44.0
    if (-not $isLast) { $row.Margin = [System.Windows.Thickness]::new(0.0, 0.0, 0.0, 3.0) }
    $row.Cursor = [System.Windows.Input.Cursors]::Hand
    $row.Tag = @{ agent = [string]$item.agent; id = [string]$item.id }

    $g = [System.Windows.Controls.Grid]::new()
    [void]$g.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
    [void]$g.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
    [void]$g.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
    [void]$g.ColumnDefinitions.Add([System.Windows.Controls.ColumnDefinition]::new())
    $g.ColumnDefinitions[0].Width = [System.Windows.GridLength]::new(14.0)
    $g.ColumnDefinitions[1].Width = [System.Windows.GridLength]::new(1.0, [System.Windows.GridUnitType]::Star)
    $g.ColumnDefinitions[2].Width = [System.Windows.GridLength]::Auto
    $g.ColumnDefinitions[3].Width = [System.Windows.GridLength]::Auto

    $dh = [System.Windows.Controls.Grid]::new()
    $dh.Width = 14.0
    $dh.Height = 14.0
    $dh.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $dh.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
    [System.Windows.Controls.Grid]::SetColumn($dh, 0)
    $rglow = [System.Windows.Shapes.Ellipse]::new()
    $rglow.Width = 14.0
    $rglow.Height = 14.0
    $rdot = [System.Windows.Shapes.Ellipse]::new()
    $rdot.Width = 8.0
    $rdot.Height = 8.0
    $rdot.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    $rdot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$dh.Children.Add($rglow)
    [void]$dh.Children.Add($rdot)

    $sp = [System.Windows.Controls.StackPanel]::new()
    $sp.Orientation = [System.Windows.Controls.Orientation]::Vertical
    $sp.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $sp.Margin = [System.Windows.Thickness]::new(6.0, 0.0, 8.0, 0.0)
    [System.Windows.Controls.Grid]::SetColumn($sp, 1)

    $tbTitle = [System.Windows.Controls.TextBlock]::new()
    $tbTitle.FontFamily = $script:Ui.FontUI
    $tbTitle.FontSize = 12.0
    $tbTitle.Foreground = New-Brush '#F2FFFFFF'
    $tbTitle.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    $tbTitle.TextWrapping = [System.Windows.TextWrapping]::NoWrap
    $runProj = [System.Windows.Documents.Run]::new()
    $runSep = [System.Windows.Documents.Run]::new()
    $runTitle = [System.Windows.Documents.Run]::new()
    [void]$tbTitle.Inlines.Add($runProj)
    [void]$tbTitle.Inlines.Add($runSep)
    [void]$tbTitle.Inlines.Add($runTitle)

    $tbStep = [System.Windows.Controls.TextBlock]::new()
    $tbStep.FontFamily = $script:Ui.FontUI
    $tbStep.FontSize = 11.0
    $tbStep.Foreground = New-Brush '#9EFFFFFF'
    $tbStep.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    $tbStep.TextWrapping = [System.Windows.TextWrapping]::NoWrap
    $tbStep.Margin = [System.Windows.Thickness]::new(0.0, 2.0, 0.0, 0.0)
    $tbStep.Text = ' '

    [void]$sp.Children.Add($tbTitle)
    [void]$sp.Children.Add($tbStep)

    $tbProg = [System.Windows.Controls.TextBlock]::new()
    $tbProg.FontFamily = $script:Ui.FontMono
    $tbProg.FontSize = 12.0
    $tbProg.Foreground = New-Brush '#D9FFFFFF'
    $tbProg.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $tbProg.TextAlignment = [System.Windows.TextAlignment]::Right
    $tbProg.Margin = [System.Windows.Thickness]::new(0.0, 0.0, 4.0, 0.0)
    [System.Windows.Controls.Grid]::SetColumn($tbProg, 2)

    $rowActions = [System.Windows.Controls.StackPanel]::new()
    $rowActions.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $rowActions.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $rowActions.Margin = [System.Windows.Thickness]::new(0.0, 0.0, 2.0, 0.0)
    $rowActions.Opacity = 0.0
    [System.Windows.Controls.Grid]::SetColumn($rowActions, 3)

    $btnPin = [System.Windows.Controls.Border]::new()
    $btnPin.Width = 20.0
    $btnPin.Height = 20.0
    $btnPin.CornerRadius = [System.Windows.CornerRadius]::new(10.0)
    $btnPin.Background = [System.Windows.Media.Brushes]::Transparent
    $btnPin.Cursor = [System.Windows.Input.Cursors]::Hand
    $btnPin.Margin = [System.Windows.Thickness]::new(2.0, 0.0, 0.0, 0.0)
    $btnPin.Tag = [string]$item.id
    $btnPin.ToolTip = '置顶到主横条（再次点击取消置顶）'
    $txtPin = [System.Windows.Controls.TextBlock]::new()
    $txtPin.FontFamily = $script:Ui.FontIcon
    $txtPin.FontSize = 10.0
    $txtPin.Foreground = New-Brush '#B3FFFFFF'
    $txtPin.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    $txtPin.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $txtPin.Text = [string][char]0xE718
    $btnPin.Child = $txtPin

    $btnIgnore = [System.Windows.Controls.Border]::new()
    $btnIgnore.Width = 20.0
    $btnIgnore.Height = 20.0
    $btnIgnore.CornerRadius = [System.Windows.CornerRadius]::new(10.0)
    $btnIgnore.Background = [System.Windows.Media.Brushes]::Transparent
    $btnIgnore.Cursor = [System.Windows.Input.Cursors]::Hand
    $btnIgnore.Margin = [System.Windows.Thickness]::new(1.0, 0.0, 0.0, 0.0)
    $btnIgnore.Tag = [string]$item.id
    $btnIgnore.ToolTip = '忽略该任务（已完成直接删档；运行中加入忽略列表，可在托盘/设置里清除已忽略恢复显示）'
    $txtIgnore = [System.Windows.Controls.TextBlock]::new()
    $txtIgnore.FontFamily = $script:Ui.FontIcon
    $txtIgnore.FontSize = 10.0
    $txtIgnore.Foreground = New-Brush '#B3FFFFFF'
    $txtIgnore.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
    $txtIgnore.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $txtIgnore.Text = [string][char]0xE711
    $btnIgnore.Child = $txtIgnore
    [void]$rowActions.Children.Add($btnPin)
    [void]$rowActions.Children.Add($btnIgnore)

    [void]$g.Children.Add($dh)
    [void]$g.Children.Add($sp)
    [void]$g.Children.Add($tbProg)
    [void]$g.Children.Add($rowActions)
    $row.Child = $g

    $rv.Actions = $rowActions
    $rv.Pinned = $false
    $rv.PinBtn = $btnPin
    $rv.TxtPin = $txtPin
    $rv.IgnoreBtn = $btnIgnore

    foreach ($actBtn in @($btnPin, $btnIgnore)) {
        $actBtn.add_MouseEnter({ param($s, $e) try { $s.Background = $script:Ui.RowHoverBrush } catch { } })
        $actBtn.add_MouseLeave({ param($s, $e) try { $s.Background = [System.Windows.Media.Brushes]::Transparent } catch { } })
    }
    $btnPin.add_MouseLeftButtonDown({ param($s, $e) try { $e.Handled = $true } catch { } })
    $btnPin.add_MouseLeftButtonUp({ param($s, $e) try { $e.Handled = $true; Toggle-PinTask ([string]$s.Tag) } catch { Write-DebugLog ('pin-click: ' + $_) } })
    $btnIgnore.add_MouseLeftButtonDown({ param($s, $e) try { $e.Handled = $true } catch { } })
    $btnIgnore.add_MouseLeftButtonUp({ param($s, $e) try { $e.Handled = $true; Dismiss-Task ([string]$s.Tag) } catch { Write-DebugLog ('ignore-click: ' + $_) } })

    $row.add_MouseEnter({
        param($s, $e)
        try {
            $s.Background = $script:Ui.RowHoverBrush
            $rr = $script:RowViews[[string]$s.Tag.id]
            if ($null -ne $rr) { $rr.Actions.Opacity = 1.0 }
        } catch { }
    })
    $row.add_MouseLeave({
        param($s, $e)
        try {
            $s.Background = [System.Windows.Media.Brushes]::Transparent
            $rr = $script:RowViews[[string]$s.Tag.id]
            if (($null -ne $rr) -and (-not $rr.Pinned)) { $rr.Actions.Opacity = 0.0 }
        } catch { }
    })
    $row.add_MouseLeftButtonUp({
        param($s, $e)
        try { Activate-AgentWindow ([string]$s.Tag.agent) } catch { Write-DebugLog ('row-click: ' + $_) }
    })

    $rv.Row = $row
    $rv.Glow = $rglow
    $rv.Dot = $rdot
    $rv.RunProj = $runProj
    $rv.RunSep = $runSep
    $rv.RunTitle = $runTitle
    $rv.TbStep = $tbStep
    $rv.TbProg = $tbProg
    $rv.Sig = ''
    return $rv
}

function Apply-RowVisuals($rv, $item) {
    $eff = [string]$item.eff
    $accent = Get-Color $script:Colors[$eff]
    $rv.Dot.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)
    $rv.Glow.Fill = [System.Windows.Media.SolidColorBrush]::new($accent)
    if ($eff -eq 'running') { $rv.Dot.Opacity = 1.0; $rv.Glow.Opacity = 0.30 }
    elseif ($eff -eq 'waiting_user') { $rv.Dot.Opacity = 1.0; $rv.Glow.Opacity = 0.65 }
    elseif ($eff -eq 'stalled') { $rv.Dot.Opacity = 1.0; $rv.Glow.Opacity = 0.65 }
    elseif ($eff -eq 'completed') { $rv.Dot.Opacity = 1.0; $rv.Glow.Opacity = 0.40 }
    elseif ($eff -eq 'error') { $rv.Dot.Opacity = 1.0; $rv.Glow.Opacity = 0.50 }
    elseif ($eff -eq 'canceled') { $rv.Dot.Opacity = 0.85; $rv.Glow.Opacity = 0.22 }
    else { $rv.Dot.Opacity = 0.8; $rv.Glow.Opacity = 0.2 }
    $rv.RunProj.Foreground = [System.Windows.Media.SolidColorBrush]::new($accent)
    $rv.TbProg.Foreground = [System.Windows.Media.SolidColorBrush]::new($accent)
    if ($item.project) {
        $rv.RunProj.Text = [string]$item.project
        $rv.RunSep.Text = '  ·  '
        $rv.RunTitle.Text = [string]$item.title
    } else {
        $rv.RunProj.Text = ''
        $rv.RunSep.Text = ''
        $rv.RunTitle.Text = [string]$item.title
    }
    $pinned = [bool]$item.pinned
    $rv.Pinned = $pinned
    if ($pinned) {
        $rv.TxtPin.Text = [string][char]0xE77A
        $rv.TxtPin.Foreground = New-Brush '#FF38BDF8'
        $rv.Actions.Opacity = 1.0
    } else {
        $rv.TxtPin.Text = [string][char]0xE718
        $rv.TxtPin.Foreground = New-Brush '#B3FFFFFF'
        try { if (-not $rv.Row.IsMouseOver) { $rv.Actions.Opacity = 0.0 } } catch { }
    }
    $rv.Sig = $eff + '|' + ([string]$item.project) + '|' + ([string]$item.title) + '|' + [string]$pinned
}

function Update-RowView($rv, $item) {
    $sig = ([string]$item.eff) + '|' + ([string]$item.project) + '|' + ([string]$item.title) + '|' + [string][bool]$item.pinned
    if ($rv.Sig -ne $sig) { Apply-RowVisuals $rv $item }
    $act = [string]$item.action
    if (-not $act) { $act = ' ' }
    if ($rv.TbStep.Text -ne $act) { $rv.TbStep.Text = $act }
    $pg = [string]$item.progLong
    if ($rv.TbProg.Text -ne $pg) { $rv.TbProg.Text = $pg }
}

function Get-GroupInfo($items) {
    $anti = @(); $codex = @()
    foreach ($it in $items) {
        if ([string]$it.agent -eq 'codex') { $codex += $it } else { $anti += $it }
    }
    $both = ($anti.Count -gt 0 -and $codex.Count -gt 0)
    $ordered = @()
    if ($both) {
        foreach ($it in $anti) { $ordered += $it }
        foreach ($it in $codex) { $ordered += $it }
    } else {
        foreach ($it in $items) { $ordered += $it }
    }
    $headers = 0
    if ($both) { $headers = 2 }
    return @{ Both = $both; Anti = @($anti); Codex = @($codex); Ordered = @($ordered); Headers = $headers }
}

function New-AgentHeaderView([string]$label, [int]$count, [string]$agent) {
    $b = [System.Windows.Controls.Border]::new()
    $b.Height = 22.0
    $b.Margin = [System.Windows.Thickness]::new(4.0, 2.0, 4.0, 2.0)
    $tb = [System.Windows.Controls.TextBlock]::new()
    $tb.FontFamily = $script:Ui.FontUI
    $tb.FontSize = 10.0
    $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
    if ($agent -eq 'codex') { $tb.Foreground = New-Brush '#FF86EFAC' } else { $tb.Foreground = New-Brush '#FF93C5FD' }
    $tb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $tb.Text = ($label + '  ·  ' + [string]$count)
    $b.Child = $tb
    return $b
}

function Add-RowSection($u, [string]$agentKey, [string]$label, $list, [string]$lastId) {
    $secItems = @($list)
    if ($secItems.Count -eq 0) { return }
    [void]$u.RowsPanel.Children.Add((New-AgentHeaderView $label $secItems.Count $agentKey))
    foreach ($it in $secItems) {
        $isLast = ([string]$it.id -eq $lastId)
        $rv = New-RowView $it $isLast
        [void]$u.RowsPanel.Children.Add($rv.Row)
        Update-RowView $rv $it
        $script:RowViews[$it.id] = $rv
    }
}

function Rebuild-RowsPanel($items) {
    $u = $script:Ui
    $u.RowsPanel.Children.Clear()
    $script:RowViews = @{}
    $gi = Get-GroupInfo $items
    $ordered = @($gi.Ordered)
    $n = $ordered.Count
    $ids = @()
    foreach ($it in $ordered) { $ids += [string]$it.id }
    if ($gi.Both) {
        $lastId = [string]$ordered[$n - 1].id
        Add-RowSection $u 'antigravity' 'ANTIGRAVITY' $gi.Anti $lastId
        Add-RowSection $u 'codex' 'CODEX' $gi.Codex $lastId
        $script:RowSig = 'G|' + ($ids -join '|')
    } else {
        for ($i = 0; $i -lt $n; $i++) {
            $it = $ordered[$i]
            $isLast = ($i -eq ($n - 1))
            $rv = New-RowView $it $isLast
            [void]$u.RowsPanel.Children.Add($rv.Row)
            Update-RowView $rv $it
            $script:RowViews[$it.id] = $rv
        }
        $script:RowSig = 'S|' + ($ids -join '|')
    }
}

function Update-RowsPanel($items) {
    $gi = Get-GroupInfo $items
    $ordered = @($gi.Ordered)
    $ids = @()
    foreach ($it in $ordered) { $ids += [string]$it.id }
    $prefix = 'S|'
    if ($gi.Both) { $prefix = 'G|' }
    $sig = $prefix + ($ids -join '|')
    if ($sig -ne $script:RowSig -or $script:RowViews.Count -ne $items.Count) { Rebuild-RowsPanel $items; return }
    foreach ($it in $items) {
        $rv = $script:RowViews[$it.id]
        if ($rv) { Update-RowView $rv $it }
    }
}

# ---------------------------------------------------------------------------
#  layout + expand / collapse
# ---------------------------------------------------------------------------
$script:Expanded = $false
$script:HasItems = $false
$script:WinVisState = $false
$script:Hwnd = [IntPtr]::Zero

function Update-Layout {
    $u = $script:Ui
    $opt = $script:Opt
    $expandedNow = ($script:Expanded -and $script:Items.Count -gt 0)
    if ($expandedNow) {
        $n = $script:Items.Count
        $gi = Get-GroupInfo $script:Items
        $hdrH = 0.0
        if ($gi.Both) { $hdrH = 2.0 * 26.0 }
        $rowsH = $n * 47.0 - 3.0
        $contentH = $hdrH + $rowsH
        $natural = 45.0 + $contentH
        $panelH = [Math]::Min($opt.PanelMaxHeight, $natural)
        $listMax = [Math]::Max(40.0, $opt.PanelMaxHeight - 45.0)
        $scrollH = [Math]::Min($contentH, $listMax)
        if ($u.Panel.Visibility -ne [System.Windows.Visibility]::Visible) { $u.Panel.Visibility = [System.Windows.Visibility]::Visible }
        if ([Math]::Abs($u.PanelH - $panelH) -gt 0.01) { $u.PanelH = $panelH; $u.Panel.Height = $panelH }
        if ([Math]::Abs($u.ScrollH - $scrollH) -gt 0.01) { $u.ScrollH = $scrollH; $u.Scroll.Height = $scrollH }
        $u.Root.RowDefinitions[0].Height = [System.Windows.GridLength]::new($panelH)
        $u.Root.RowDefinitions[1].Height = [System.Windows.GridLength]::new($opt.PanelGap)
        $u.Root.RowDefinitions[2].Height = [System.Windows.GridLength]::new($opt.BarH)
        $rootH = $panelH + $opt.PanelGap + $opt.BarH
        if ([Math]::Abs($u.Win.Height - $rootH) -gt 0.01) { $u.Win.Height = $rootH }
    } else {
        if ($u.Panel.Visibility -ne [System.Windows.Visibility]::Collapsed) { $u.Panel.Visibility = [System.Windows.Visibility]::Collapsed }
        $u.Root.RowDefinitions[0].Height = [System.Windows.GridLength]::new(0.0)
        $u.Root.RowDefinitions[1].Height = [System.Windows.GridLength]::new(0.0)
        $u.Root.RowDefinitions[2].Height = [System.Windows.GridLength]::new($opt.BarH)
        if ([Math]::Abs($u.Win.Height - $opt.BarH) -gt 0.01) { $u.Win.Height = $opt.BarH }
    }
    $targetTop = $script:AnchorBottom - $u.Win.Height
    if ([Math]::Abs($u.Win.Top - $targetTop) -gt 0.01) { $u.Win.Top = $targetTop }
}

function Expand-Panel {
    if ($script:Expanded) { return }
    if (-not $script:HasItems) { return }
    $script:Expanded = $true
    Update-RowsPanel $script:Items
    Update-Layout
    Write-DebugLog 'expand'
}

function Collapse-Panel {
    if (-not $script:Expanded) { return }
    $script:Expanded = $false
    Update-Layout
    Write-DebugLog 'collapse'
}

function Toggle-Panel {
    if ($script:Expanded) { Collapse-Panel } else { Expand-Panel }
}

# ---------------------------------------------------------------------------
#  opacity / visibility / actions
# ---------------------------------------------------------------------------
$script:OpacityTarget = -1.0

function Set-WinOpacity([double]$target) {
    if ([Math]::Abs($script:OpacityTarget - $target) -lt 0.001) { return }
    $script:OpacityTarget = $target
    $anim = [System.Windows.Media.Animation.DoubleAnimation]::new()
    $anim.To = $target
    $anim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(550))
    $script:Ui.Win.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $anim)
}

function Show-HudWin {
    if ($script:Hwnd -eq [IntPtr]::Zero) { return }
    if ($script:WinVisState) { return }
    try {
        [HudNative]::ShowNoActivate($script:Hwnd)
        $script:WinVisState = $true
        $script:OpacityTarget = -1.0
        Set-WinOpacity $script:Opt.MainOpacity
        Write-DebugLog 'window-shown'
    } catch { Write-DebugLog ('show: ' + $_) }
}

function Hide-HudWin {
    if ($script:Hwnd -eq [IntPtr]::Zero) { return }
    if (-not $script:WinVisState) { return }
    try {
        [HudNative]::HideWin($script:Hwnd)
        $script:WinVisState = $false
        $script:Ui.Win.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $script:Ui.Win.Opacity = 0.0
        $script:OpacityTarget = -1.0
        Write-DebugLog 'window-hidden'
    } catch { Write-DebugLog ('hide: ' + $_) }
}

function Activate-AgentWindow([string]$agent) {
    try {
        $hw = [IntPtr]::Zero
        if ($agent -eq 'codex') { $hw = [HudNative]::FindCodexWindow($PID) }
        else { $hw = [HudNative]::FindAntigravityWindow($PID) }
        if ($hw -eq [IntPtr]::Zero) { Write-DebugLog ('activate: no-window (' + $agent + ')'); return }
        $ok = [HudNative]::ActivateWindow($hw)
        Write-DebugLog ('activate ' + $agent + ': ' + $ok)
    } catch { Write-DebugLog ('activate-error: ' + $_) }
}

function Reset-Position {
    $d = Get-DefaultPosition
    $script:Ui.Win.Left = $d.Left
    $script:AnchorBottom = $d.Bottom
    Update-Layout
    $script:Cfg['position'] = $null
    Save-HudConfig
    Write-DebugLog ('reset-position ' + $d.Left + ',' + $d.Bottom)
}

function Update-MuteVisuals {
    try {
        if ($script:Opt.Muted) {
            $script:Ui.TxtMute.Text = [string][char]0xE74F
            if ($script:Ui.Notify) { $script:Ui.Notify.Text = 'Antigravity HUD · 已静音' }
        } else {
            $script:Ui.TxtMute.Text = [string][char]0xE767
            if ($script:Ui.Notify) { $script:Ui.Notify.Text = 'Antigravity HUD' }
        }
        if ($script:Ui.MiMute) { $script:Ui.MiMute.Checked = [bool]$script:Opt.Muted }
    } catch { }
    try { Update-VolumeVisuals } catch { }
}

function Update-VolumeVisuals {
    try {
        $ui = $script:Ui
        $v = [double]$script:Opt.SoundVolume
        if ($v -lt 0.0) { $v = 0.0 }
        if ($v -gt 100.0) { $v = 100.0 }
        $iv = [int][Math]::Round($v)
        $t = ([string]$iv) + '%'
        if ($ui.TxtVol.Text -ne $t) { $ui.TxtVol.Text = $t }
        $fillW = [Math]::Max(0.0, [Math]::Min(64.0, 64.0 * $v / 100.0))
        $ui.VolFill.Width = $fillW
        $ui.VolThumb.SetValue([System.Windows.Controls.Canvas]::LeftProperty, [double](2.0 + 64.0 * $v / 100.0 - 5.0))
        if ($ui.VolCanvas) { if ([bool]$script:Opt.Muted) { $ui.VolCanvas.Opacity = 0.4 } else { $ui.VolCanvas.Opacity = 1.0 } }
        if ($ui.MiVol25) { $ui.MiVol25.Checked = ($iv -eq 25) }
        if ($ui.MiVol50) { $ui.MiVol50.Checked = ($iv -eq 50) }
        if ($ui.MiVol75) { $ui.MiVol75.Checked = ($iv -eq 75) }
        if ($ui.MiVol100) { $ui.MiVol100.Checked = ($iv -eq 100) }
    } catch { }
}

function Set-SoundVolume([double]$v) {
    if ($v -lt 0.0) { $v = 0.0 }
    if ($v -gt 100.0) { $v = 100.0 }
    $nv = [double][Math]::Round($v)
    if ([Math]::Abs([double]$script:Opt.SoundVolume - $nv) -lt 0.01) { return }
    $script:Opt.SoundVolume = $nv
    Update-VolumeVisuals
    Save-HudConfig
    Write-DebugLog ('sound-volume ' + [int]$nv + '%')
}

# ---------------------------------------------------------------------------
#  v2.0: pin / ignore / clear-finished + settings & diagnostics dialog
# ---------------------------------------------------------------------------
$script:DlgWin = $null

function Toggle-PinTask([string]$id) {
    try {
        $pins = @($script:Opt.Pinned)
        if ($pins -contains $id) {
            $pins = @($pins | Where-Object { $_ -ne $id })
            $act = 'unpin'
        } else {
            $pins = @($id) + @($pins)
            $act = 'pin'
        }
        $script:Opt.Pinned = @($pins)
        Save-HudConfig
        Write-DebugLog ($act + ' ' + $id)
    } catch { Write-DebugLog ('pin-error: ' + $_) }
}

function Dismiss-Task([string]$id) {
    try {
        $isActiveTask = $false
        if ($script:Sessions.ContainsKey($id)) {
            try {
                $vv = Get-SessionView $id $script:Sessions[$id] ([DateTime]::UtcNow)
                $isActiveTask = [bool]$vv.isActive
            } catch { $isActiveTask = $false }
        }
        # dismissing always removes the pin
        if (@($script:Opt.Pinned) -contains $id) {
            $script:Opt.Pinned = @(@($script:Opt.Pinned) | Where-Object { $_ -ne $id })
        }
        if ($isActiveTask) {
            # v2.1: running / waiting / stalled — keep the state file (hooks keep updating it) but hide it via ignored[]
            $ig = @($script:Opt.Ignored)
            if ($ig -notcontains $id) { $ig = @($ig) + @($id) }
            $script:Opt.Ignored = @($ig)
            Save-HudConfig
            if ($script:PrevStatus.ContainsKey($id)) { $script:PrevStatus.Remove($id) }
            Write-DebugLog ('dismiss ' + $id + ' (running -> ignored)')
        } else {
            # completed / error / canceled / idle — safe to delete the state file and drop from ignored
            $f = Join-Path $script:SessionsDir ($id + '.json')
            if ([IO.File]::Exists($f)) { Remove-Item -LiteralPath $f -Force }
            $script:Sessions.Remove($id)
            if ($script:PrevStatus.ContainsKey($id)) { $script:PrevStatus.Remove($id) }
            if ($script:SoundLast.ContainsKey($id)) { $script:SoundLast.Remove($id) }
            $script:Opt.Ignored = @(@($script:Opt.Ignored) | Where-Object { $_ -ne $id })
            Save-HudConfig
            Sync-Sessions
            Write-DebugLog ('dismiss ' + $id + ' (finished -> file removed)')
        }
    } catch { Write-DebugLog ('dismiss-error: ' + $_) }
}

function Clear-IgnoredTasks {
    try {
        $old = @($script:Opt.Ignored)
        $script:Opt.Ignored = @()
        Save-HudConfig
        Write-DebugLog ('clear-ignored restored=' + $old.Count)
        return $old.Count
    } catch { Write-DebugLog ('clear-ignored-error: ' + $_); return 0 }
}

function Clear-FinishedTasks {
    try {
        $ids = @()
        $now = [DateTime]::UtcNow
        foreach ($k in @($script:Sessions.Keys)) {
            $st = $script:Sessions[$k]
            $v = Get-SessionView $k $st $now
            if (-not $v.isActive -and -not (@($script:Opt.Pinned) -contains $k)) { $ids += $k }
        }
        $removed = 0
        foreach ($id in $ids) {
            try {
                $f = Join-Path $script:SessionsDir ($id + '.json')
                if ([IO.File]::Exists($f)) { Remove-Item -LiteralPath $f -Force; $removed++ }
                $script:Sessions.Remove($id)
            } catch { }
        }
        Sync-Sessions
        Write-DebugLog ('clear-finished removed=' + $removed)
        return $removed
    } catch { Write-DebugLog ('clear-finished-error: ' + $_); return 0 }
}

function ConvertTo-IntRange($text, [int]$default, [int]$min, [int]$max) {
    $v = $default
    try {
        $s = ([string]$text).Trim()
        if ($s) {
            $d = [double]::Parse($s, [Globalization.CultureInfo]::InvariantCulture)
            $v = [int][Math]::Round($d)
        }
    } catch { $v = $default }
    if ($v -lt $min) { $v = $min }
    if ($v -gt $max) { $v = $max }
    return $v
}

function Get-AutoStartLnkPath {
    try {
        $sp = [Environment]::GetFolderPath('Startup')
        if ($sp) { return (Join-Path $sp 'Antigravity HUD.lnk') }
    } catch { }
    return ''
}

function Test-AutoStartEnabled {
    try {
        $p = Get-AutoStartLnkPath
        if (-not $p) { return $false }
        if (-not (Test-Path -LiteralPath $p)) { return $false }
        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($p)
        $vbs = Join-Path $script:ScriptDir 'launch-hud.vbs'
        $a = [string]$sc.Arguments
        if ($a -and $a.ToLowerInvariant().Contains($vbs.ToLowerInvariant())) { return $true }
        return $false
    } catch { return $false }
}

function Set-AutoStart([bool]$enable) {
    try {
        $p = Get-AutoStartLnkPath
        if (-not $p) { return $false }
        if ($enable) {
            $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
            if (-not $env:WINDIR) { $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe' }
            $vbs = Join-Path $script:ScriptDir 'launch-hud.vbs'
            $wsh = New-Object -ComObject WScript.Shell
            $sc = $wsh.CreateShortcut($p)
            $sc.TargetPath = $wscript
            $sc.Arguments = '"' + $vbs + '"'
            $sc.WorkingDirectory = $script:ScriptDir
            $sc.WindowStyle = 7
            $sc.Description = 'Antigravity HUD'
            $sc.Save()
        } else {
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        }
        return $true
    } catch { return $false }
}

function Get-DiagnosticsText {
    try {
        $L = @()
        $L += ('Antigravity HUD ' + $script:HudVersion + '  ·  ' + [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))
        $L += ('脚本目录 : ' + $script:ScriptDir)
        $L += ('数据目录 : ' + $script:DataDir)
        $audioOk = $false
        try { $audioOk = ($null -ne ('HudAudio' -as [type])) } catch { }
        $L += ('提示音   : 静音=' + [bool]$script:Opt.Muted + '  音量=' + [int][Math]::Round([double]$script:Opt.SoundVolume) + '%  引擎=' + $(if ($audioOk) { 'HudAudio OK（内置合成）' } else { 'HudAudio 不可用' }))
        $L += ('提醒开关 : 等待=' + [bool]$script:Opt.SoundOnWaiting + '  完成=' + [bool]$script:Opt.SoundOnComplete + '  出错=' + [bool]$script:Opt.SoundOnError + '  无响应=' + [bool]$script:Opt.SoundOnStall)
        $L += ('判定阈值 : 审批等待=' + [int][Math]::Round([double]$script:Opt.ApprovalWaitSec) + 's  无响应超时=' + [int][Math]::Round([double]$script:Opt.StallWarnSec) + 's  最近保留=' + [int][Math]::Round([double]$script:Opt.RecentMinutes) + 'min  空闲淡出=' + [int][Math]::Round([double]$script:Opt.IdleFadeSeconds) + 's')
        $keys = @()
        try { $keys = @($script:Sessions.Keys | Sort-Object) } catch { }
        $L += ('会话文件 : ' + $keys.Count + ' 个' + $(if ($keys.Count -gt 0) { '（' + ($keys -join ', ') + '）' } else { '' }))
        $L += ('已置顶   : ' + $(if (@($script:Opt.Pinned).Count -gt 0) { @($script:Opt.Pinned) -join ', ' } else { '(无)' }))
        $L += ('已忽略   : ' + $(if (@($script:Opt.Ignored).Count -gt 0) { @($script:Opt.Ignored) -join ', ' } else { '(无)' }))
        $agHooks = Join-Path $env:USERPROFILE '.gemini\config\hooks.json'
        $agState = '未找到'
        try {
            if (Test-Path -LiteralPath $agHooks) {
                $t = [IO.File]::ReadAllText($agHooks, [Text.Encoding]::UTF8)
                if ($t.Contains('antigravity-hud') -and $t.ToLowerInvariant().Contains('hook-reporter.ps1')) { $agState = '已配置' } else { $agState = '文件存在但未找到 antigravity-hud 条目' }
            }
        } catch { $agState = '读取失败' }
        $L += ('Antigravity hooks : ' + $agHooks + ' -> ' + $agState)
        $codexHome = $env:CODEX_HOME
        if (-not $codexHome) { $codexHome = Join-Path $env:USERPROFILE '.codex' }
        $cxHooks = Join-Path $codexHome 'hooks.json'
        $cxState = '未找到'
        try {
            if (Test-Path -LiteralPath $cxHooks) {
                $t2 = [IO.File]::ReadAllText($cxHooks, [Text.Encoding]::UTF8)
                if ($t2.Contains('codex-hook-reporter.ps1')) { $cxState = '已配置' } else { $cxState = '文件存在但未找到 codex-hook-reporter 条目' }
            }
        } catch { $cxState = '读取失败' }
        $L += ('Codex hooks      : ' + $cxHooks + ' -> ' + $cxState)
        $trustCount = 0
        try {
            $cxCfg = Join-Path $codexHome 'config.toml'
            if (Test-Path -LiteralPath $cxCfg) {
                $t3 = [IO.File]::ReadAllText($cxCfg, [Text.Encoding]::UTF8)
                $trustCount = ([regex]::Matches($t3, 'hooks\.state\.')).Count
            }
        } catch { }
        $L += ('Codex 信任条目   : ' + $trustCount + '（config.toml 中 hooks.state.* 数量；正常配置 hooks.json 时为 8）')
        $cps = ''
        try { $cps = [Environment]::GetEnvironmentVariable('CODEX_POWERSHELL_PATH', 'User') } catch { }
        $L += ('CODEX_POWERSHELL_PATH（用户变量）: ' + $(if ($cps) { $cps } else { '(未设置)' }))
        $L += ''
        $L += '最近事件:'
        $ev = @()
        try { $ev = @($script:EventLog) } catch { }
        $tail = @($ev | Select-Object -Last 8)
        if ($tail.Count -eq 0) { $L += '  (暂无)' } else { foreach ($e in $tail) { $L += ('  ' + $e) } }
        $L += ''
        $L += '常见原因速查:'
        $tips = @()
        if ($keys.Count -eq 0) { $tips += '· 目前没有任何会话状态文件：先让 Antigravity / Codex 触发一次事件' }
        if ([bool]$script:Opt.Muted) { $tips += '· 提示音处于静音状态（点面板小喇叭，或取消「静音全部提示音」）' }
        if ([double]$script:Opt.SoundVolume -le 0.0) { $tips += '· HUD 提示音音量为 0%' }
        if (-not $audioOk) { $tips += '· 音频引擎 HudAudio 不可用（脚本加载异常）' }
        if ($audioOk -and -not [bool]$script:Opt.Muted -and [double]$script:Opt.SoundVolume -gt 0) { $tips += '· 若系统主音量=0 或输出设备被静音，任何应用都听不到（本插件不会改系统音量）' }
        if ($agState -ne '已配置' -or $cxState -ne '已配置') { $tips += '· 有 hooks 配置未就绪：可重新运行安装脚本，或检查上面的 hooks 路径' }
        if ($tips.Count -gt 0) { foreach ($t in $tips) { $L += $t } } else { $L += '  (未发现明显问题)' }
        return ($L -join [Environment]::NewLine)
    } catch { return ('诊断生成失败: ' + $_) }
}

$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Antigravity HUD — 设置与诊断" Width="540" Height="700" WindowStartupLocation="CenterScreen" ResizeMode="NoResize"
        Background="#FFF7F8FA" Foreground="#FF1F2937" FontFamily="Microsoft YaHei UI" Topmost="True">
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto">
      <StackPanel Margin="18,14,18,14">
      <TextBlock Text="Antigravity HUD 设置" FontSize="19" FontWeight="SemiBold"/>
      <TextBlock x:Name="TxtVersion" Foreground="#FF6B7280" Margin="0,2,0,10" TextWrapping="Wrap"/>

      <Border BorderBrush="#FFE5E7EB" BorderThickness="1" CornerRadius="8" Padding="12,10,12,10" Margin="0,0,0,10" Background="White">
        <StackPanel>
          <TextBlock Text="提示音（只改本插件自己的声音，不影响系统音量）" FontWeight="SemiBold" Margin="0,0,0,6"/>
          <DockPanel Margin="0,2,0,2" LastChildFill="True">
            <TextBlock Text="音量" Width="40" VerticalAlignment="Center"/>
            <TextBlock x:Name="VolValue" DockPanel.Dock="Right" Width="44" TextAlignment="Right" VerticalAlignment="Center" FontFamily="Consolas"/>
            <Slider x:Name="VolSlider" Minimum="0" Maximum="100" TickFrequency="1" IsSnapToTickEnabled="True" Margin="8,0,8,0" VerticalAlignment="Center"/>
          </DockPanel>
          <StackPanel Orientation="Horizontal" Margin="0,6,0,4">
            <Button x:Name="BtnPI" Content="试听：完成/等待音" Padding="8,3" Margin="0,0,8,0"/>
            <Button x:Name="BtnPA" Content="试听：错误/超时音" Padding="8,3" Margin="0,0,16,0"/>
            <CheckBox x:Name="ChkMute" Content="静音全部提示音" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
            <CheckBox x:Name="ChkWaiting" Content="等待确认" Margin="0,0,14,0"/>
            <CheckBox x:Name="ChkComplete" Content="完成" Margin="0,0,14,0"/>
            <CheckBox x:Name="ChkError" Content="出错" Margin="0,0,14,0"/>
            <CheckBox x:Name="ChkStall" Content="疑似无响应"/>
          </StackPanel>
        </StackPanel>
      </Border>

      <Border BorderBrush="#FFE5E7EB" BorderThickness="1" CornerRadius="8" Padding="12,10,12,10" Margin="0,0,0,10" Background="White">
        <StackPanel>
          <TextBlock Text="判定阈值" FontWeight="SemiBold" Margin="0,0,0,6"/>
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="128"/>
              <ColumnDefinition Width="70"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="29"/>
              <RowDefinition Height="29"/>
              <RowDefinition Height="29"/>
              <RowDefinition Height="29"/>
            </Grid.RowDefinitions>
            <TextBlock Grid.Row="0" Grid.Column="0" Text="审批等待判定(秒)" VerticalAlignment="Center"/>
            <TextBox x:Name="TxtApproval" Grid.Row="0" Grid.Column="1" Height="23" VerticalContentAlignment="Center" HorizontalContentAlignment="Right"/>
            <TextBlock Grid.Row="0" Grid.Column="2" Text="工具调用超过该秒数仍无结果 → 判为等待确认" Foreground="#FF6B7280" VerticalAlignment="Center" Margin="8,0,0,0" FontSize="11"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="无响应超时(秒)" VerticalAlignment="Center"/>
            <TextBox x:Name="TxtStall" Grid.Row="1" Grid.Column="1" Height="23" VerticalContentAlignment="Center" HorizontalContentAlignment="Right"/>
            <TextBlock Grid.Row="1" Grid.Column="2" Text="0=关闭；模型调用超过该秒数无事件 → 疑似网络超时" Foreground="#FF6B7280" VerticalAlignment="Center" Margin="8,0,0,0" FontSize="11"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="最近任务保留(分钟)" VerticalAlignment="Center"/>
            <TextBox x:Name="TxtRecent" Grid.Row="2" Grid.Column="1" Height="23" VerticalContentAlignment="Center" HorizontalContentAlignment="Right"/>
            <TextBlock Grid.Row="2" Grid.Column="2" Text="已结束任务在列表/角标中保留的时长" Foreground="#FF6B7280" VerticalAlignment="Center" Margin="8,0,0,0" FontSize="11"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="空闲淡出(秒)" VerticalAlignment="Center"/>
            <TextBox x:Name="TxtIdle" Grid.Row="3" Grid.Column="1" Height="23" VerticalContentAlignment="Center" HorizontalContentAlignment="Right"/>
            <TextBlock Grid.Row="3" Grid.Column="2" Text="全部任务结束后多少秒，横条淡出至 25%" Foreground="#FF6B7280" VerticalAlignment="Center" Margin="8,0,0,0" FontSize="11"/>
          </Grid>
        </StackPanel>
      </Border>

      <Border BorderBrush="#FFE5E7EB" BorderThickness="1" CornerRadius="8" Padding="12,10,12,10" Margin="0,0,0,10" Background="White">
        <StackPanel>
          <CheckBox x:Name="ChkAutoStart" Content="开机自动启动 HUD（当前用户启动文件夹快捷方式）"/>
          <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
            <Button x:Name="BtnReset" Content="重置浮窗到右下角" Padding="8,3" Margin="0,0,8,0"/>
            <Button x:Name="BtnUnignore" Content="清除已忽略列表（恢复显示）" Padding="8,3"/>
          </StackPanel>
        </StackPanel>
      </Border>

      <Border BorderBrush="#FFE5E7EB" BorderThickness="1" CornerRadius="8" Padding="12,10,12,10" Margin="0,0,0,10" Background="White">
        <StackPanel>
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="诊断 / 为什么没声音、没显示" FontWeight="SemiBold" VerticalAlignment="Center"/>
            <Button x:Name="BtnDiagRefresh" Content="刷新" Padding="8,2" Margin="12,0,0,0"/>
            <Button x:Name="BtnDiagCopy" Content="复制诊断信息" Padding="8,2" Margin="6,0,0,0"/>
          </StackPanel>
          <TextBox x:Name="DiagText" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Height="180" Margin="0,6,0,0" FontFamily="Consolas" FontSize="11" Background="#FFF9FAFB"/>
        </StackPanel>
      </Border>

      </StackPanel>
    </ScrollViewer>
    <Border Grid.Row="1" Background="#FFF7F8FA" BorderBrush="#FFE5E7EB" BorderThickness="0,1,0,0" Padding="18,8,18,10">
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
        <Button x:Name="BtnSave" Content="保存" Width="88" Height="30" Margin="0,0,8,0" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="取消" Width="88" Height="30" IsCancel="True"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

function Show-HudSettings {
    try {
        if ($script:DlgWin) { try { [void]$script:DlgWin.Activate() } catch { }; return }
        $w = [System.Windows.Markup.XamlReader]::Parse($script:SettingsXaml)
        $script:DlgWin = $w
        try { $w.Owner = $script:Ui.Win } catch { }
        $w.FindName('TxtVersion').Text = ('版本 ' + $script:HudVersion + '  ·  设置只保存到本插件 config.json，不会修改 Windows 系统音量')
        $sl = $w.FindName('VolSlider')
        $sl.Value = [double]$script:Opt.SoundVolume
        $w.FindName('VolValue').Text = ([string][int][Math]::Round([double]$script:Opt.SoundVolume) + '%')
        $w.FindName('ChkMute').IsChecked = [bool]$script:Opt.Muted
        $w.FindName('ChkWaiting').IsChecked = [bool]$script:Opt.SoundOnWaiting
        $w.FindName('ChkComplete').IsChecked = [bool]$script:Opt.SoundOnComplete
        $w.FindName('ChkError').IsChecked = [bool]$script:Opt.SoundOnError
        $w.FindName('ChkStall').IsChecked = [bool]$script:Opt.SoundOnStall
        $w.FindName('TxtApproval').Text = [string][int][Math]::Round([double]$script:Opt.ApprovalWaitSec)
        $w.FindName('TxtStall').Text = [string][int][Math]::Round([double]$script:Opt.StallWarnSec)
        $w.FindName('TxtRecent').Text = [string][int][Math]::Round([double]$script:Opt.RecentMinutes)
        $w.FindName('TxtIdle').Text = [string][int][Math]::Round([double]$script:Opt.IdleFadeSeconds)
        $w.FindName('ChkAutoStart').IsChecked = Test-AutoStartEnabled
        $w.FindName('DiagText').Text = Get-DiagnosticsText

        $sl.add_ValueChanged({ try { $d = $script:DlgWin; if ($d) { $d.FindName('VolValue').Text = ([string][int][Math]::Round([double]$d.FindName('VolSlider').Value) + '%') } } catch { } })
        $w.FindName('BtnPI').add_Click({ try { $d = $script:DlgWin; if ($d) { Play-TestTone ([double]$d.FindName('VolSlider').Value) 0 } } catch { } })
        $w.FindName('BtnPA').add_Click({ try { $d = $script:DlgWin; if ($d) { Play-TestTone ([double]$d.FindName('VolSlider').Value) 1 } } catch { } })
        $w.FindName('BtnReset').add_Click({ try { Reset-Position; $d = $script:DlgWin; if ($d) { $d.FindName('DiagText').Text = Get-DiagnosticsText } } catch { } })
        $w.FindName('BtnUnignore').add_Click({ try { [void](Clear-IgnoredTasks); $d = $script:DlgWin; if ($d) { $d.FindName('DiagText').Text = Get-DiagnosticsText } } catch { } })
        $w.FindName('BtnDiagRefresh').add_Click({ try { $script:DlgWin.FindName('DiagText').Text = Get-DiagnosticsText } catch { } })
        $w.FindName('BtnDiagCopy').add_Click({ try { [System.Windows.Clipboard]::SetText([string]$script:DlgWin.FindName('DiagText').Text); $script:DlgWin.FindName('BtnDiagCopy').Content = '已复制' } catch { } })
        $w.FindName('BtnCancel').add_Click({ try { $script:DlgWin.Close() } catch { } })
        $w.FindName('BtnSave').add_Click({
            try {
                $d = $script:DlgWin
                if (-not $d) { return }
                $slv = [int][Math]::Round([double]$d.FindName('VolSlider').Value)
                $av = ConvertTo-IntRange $d.FindName('TxtApproval').Text ([int][Math]::Round([double]$script:Opt.ApprovalWaitSec)) 1 600
                $st = ConvertTo-IntRange $d.FindName('TxtStall').Text ([int][Math]::Round([double]$script:Opt.StallWarnSec)) 0 3600
                $rc = ConvertTo-IntRange $d.FindName('TxtRecent').Text ([int][Math]::Round([double]$script:Opt.RecentMinutes)) 0 10080
                $id = ConvertTo-IntRange $d.FindName('TxtIdle').Text ([int][Math]::Round([double]$script:Opt.IdleFadeSeconds)) 1 3600
                $script:Opt.SoundVolume = [double]$slv
                $script:Opt.Muted = [bool]$d.FindName('ChkMute').IsChecked
                $script:Opt.SoundOnWaiting = [bool]$d.FindName('ChkWaiting').IsChecked
                $script:Opt.SoundOnComplete = [bool]$d.FindName('ChkComplete').IsChecked
                $script:Opt.SoundOnError = [bool]$d.FindName('ChkError').IsChecked
                $script:Opt.SoundOnStall = [bool]$d.FindName('ChkStall').IsChecked
                $script:Opt.ApprovalWaitSec = [double]$av
                $script:Opt.StallWarnSec = [double]$st
                $script:Opt.RecentMinutes = [double]$rc
                $script:Opt.IdleFadeSeconds = [double]$id
                $auto = [bool]$d.FindName('ChkAutoStart').IsChecked
                if ($auto -ne (Test-AutoStartEnabled)) { [void](Set-AutoStart $auto) }
                Update-MuteVisuals
                Save-HudConfig
                Write-DebugLog ('settings saved: vol=' + $slv + ' muted=' + $script:Opt.Muted + ' waiting=' + $script:Opt.SoundOnWaiting + ' complete=' + $script:Opt.SoundOnComplete + ' error=' + $script:Opt.SoundOnError + ' stall=' + $script:Opt.SoundOnStall + ' approval=' + $av + 's stallWarn=' + $st + 's recent=' + $rc + 'min idle=' + $id + 's autostart=' + $auto)
                $d.Close()
            } catch { try { [void][System.Windows.MessageBox]::Show(('保存失败: ' + $_.Exception.Message), 'Antigravity HUD') } catch { } }
        })
        try { [void]$w.ShowDialog() } catch { Write-DebugLog ('settings dialog error: ' + $_) }
    } catch { Write-DebugLog ('settings open error: ' + $_) }
    finally { $script:DlgWin = $null }
}

function Toggle-Mute {
    $script:Opt.Muted = -not [bool]$script:Opt.Muted
    Update-MuteVisuals
    Save-HudConfig
    Write-DebugLog ('mute ' + $script:Opt.Muted)
}

function Exit-Hud {
    try { if ($script:Ui.Notify) { $script:Ui.Notify.Visible = $false } } catch { }
    try { $script:Ui.Win.Close() } catch { }
}

function Update-Presentation($items, [DateTime]$now) {
    $u = $script:Ui
    $count = $items.Count
    $script:HasItems = ($count -gt 0)
    if ($count -le 0) {
        if ($script:Expanded) { Collapse-Panel }
        if ($script:Hwnd -ne [IntPtr]::Zero) {
            try { [HudNative]::HideWin($script:Hwnd) } catch { }
            if ($script:WinVisState) {
                $script:WinVisState = $false
                try { $u.Win.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $u.Win.Opacity = 0.0 } catch { }
                $script:OpacityTarget = -1.0
                Write-DebugLog 'window-hidden'
            }
        }
        return
    }
    if (-not $script:WinVisState) { Show-HudWin }

    $primary = $items[0]
    $giBar = Get-GroupInfo $items
    Update-Bar $primary ($count - 1) ([bool]$giBar.Both)

    if ($u.HeaderCount -ne $count) {
        $u.HeaderCount = $count
        $u.TxtHeader.Text = ('任务列表 · ' + [string]$count)
    }

    if ($script:Expanded) { Update-RowsPanel $items }
    Update-Layout

    # idle fade: when nothing is running / waiting, fade the capsule after N seconds
    $anyActive = $false
    $anyPinned = $false
    $lastRef = [DateTime]::MinValue
    foreach ($it in $items) {
        if ($it.pinned) { $anyPinned = $true }
        if ($it.isActive) { $anyActive = $true; $r = $it.updated }
        else { $r = $it.completed; if ($null -eq $r) { $r = $it.updated } }
        if ($r -gt $lastRef) { $lastRef = $r }
    }
    $hover = $false
    try { $hover = $u.Win.IsMouseOver } catch { }
    if ($anyActive -or $anyPinned) {
        Set-WinOpacity $script:Opt.MainOpacity
    } else {
        $idleFor = ($now - $lastRef).TotalSeconds
        if ($idleFor -ge $script:Opt.IdleFadeSeconds -and -not $hover) { Set-WinOpacity $script:Opt.IdleOpacity }
        else { Set-WinOpacity $script:Opt.MainOpacity }
    }
}

function On-Tick {
    if ($script:Busy) { return }
    $script:Busy = $true
    try {
        $now = [DateTime]::UtcNow
        if ([HudWatch]::TakeDirty()) { Sync-Sessions; $script:LastSyncUtc = $now }
        elseif (($now - $script:LastSyncUtc).TotalSeconds -ge 2.0) { Sync-Sessions; $script:LastSyncUtc = $now }
        $items = @(Build-Items $now)
        $script:Items = $items
        Update-Presentation $items $now
    } catch {
        Write-DebugLog ('tick-error: ' + $_.Exception.Message + ' @ ' + $_.ScriptStackTrace)
    } finally {
        $script:Busy = $false
    }
}

# ---------------------------------------------------------------------------
#  tray icon (WinForms NotifyIcon hosted by the WPF message pump)
# ---------------------------------------------------------------------------
function New-TrayIcon {
    $bmp = [System.Drawing.Bitmap]::new(32, 32)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $bg = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 24, 26, 32))
    $ac = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 56, 189, 248))
    $wh = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(235, 255, 255, 255))
    $g.FillEllipse($bg, 1.0, 1.0, 30.0, 30.0)
    $g.FillEllipse($ac, 5.5, 11.5, 9.0, 9.0)
    $g.FillRectangle($wh, 17.0, 9.0, 10.0, 2.6)
    $g.FillRectangle($wh, 17.0, 14.7, 7.5, 2.6)
    $g.FillRectangle($ac, 17.0, 20.4, 9.5, 2.6)
    $g.Dispose()
    $hIcon = $bmp.GetHicon()
    $script:TrayHIcon = $hIcon
    $icon = [System.Drawing.Icon]::FromHandle($hIcon)
    $bmp.Dispose()
    return $icon
}


# ---------------------------------------------------------------------------
#  timers, tray icon, watcher, main loop
# ---------------------------------------------------------------------------
$script:MainTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:MainTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:MainTimer.add_Tick({ On-Tick })

$script:ExpandTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:ExpandTimer.Interval = [TimeSpan]::FromMilliseconds(350)
$script:ExpandTimer.add_Tick({
    try {
        $script:ExpandTimer.Stop()
        if (-not $script:Expanded -and $script:HasItems -and $script:Ui.Win.IsMouseOver) { Expand-Panel }
    } catch { }
})

$script:CollapseTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:CollapseTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:CollapseTimer.add_Tick({
    try {
        $script:CollapseTimer.Stop()
        if ($script:Expanded -and -not $script:Ui.Win.IsMouseOver) { Collapse-Panel }
    } catch { }
})

try {
    $trayIcon = New-TrayIcon
    $notify = [System.Windows.Forms.NotifyIcon]::new()
    $notify.Icon = $trayIcon
    $notify.Text = 'Antigravity HUD'
    $menu = [System.Windows.Forms.ContextMenuStrip]::new()
    $miToggle = [System.Windows.Forms.ToolStripMenuItem]::new('展开任务列表')
    $miMute = [System.Windows.Forms.ToolStripMenuItem]::new('静音提示音')
    $miVol = [System.Windows.Forms.ToolStripMenuItem]::new('HUD 提示音音量')
    $miVol25 = [System.Windows.Forms.ToolStripMenuItem]::new('25%')
    $miVol50 = [System.Windows.Forms.ToolStripMenuItem]::new('50%')
    $miVol75 = [System.Windows.Forms.ToolStripMenuItem]::new('75%')
    $miVol100 = [System.Windows.Forms.ToolStripMenuItem]::new('100%')
    $miPreview = [System.Windows.Forms.ToolStripMenuItem]::new('试听提示音')
    $miClear = [System.Windows.Forms.ToolStripMenuItem]::new('清除已完成任务')
    $miUnignore = [System.Windows.Forms.ToolStripMenuItem]::new('清除已忽略（恢复显示）')
    $miSettings = [System.Windows.Forms.ToolStripMenuItem]::new('设置 / 诊断…')
    [void]$miVol.DropDownItems.Add($miVol25)
    [void]$miVol.DropDownItems.Add($miVol50)
    [void]$miVol.DropDownItems.Add($miVol75)
    [void]$miVol.DropDownItems.Add($miVol100)
    $miReset = [System.Windows.Forms.ToolStripMenuItem]::new('重置到右下角')
    $miSep = [System.Windows.Forms.ToolStripSeparator]::new()
    $miExit = [System.Windows.Forms.ToolStripMenuItem]::new('退出')
    [void]$menu.Items.Add($miToggle)
    [void]$menu.Items.Add($miMute)
    [void]$menu.Items.Add($miVol)
    [void]$menu.Items.Add($miPreview)
    [void]$menu.Items.Add($miClear)
    [void]$menu.Items.Add($miUnignore)
    [void]$menu.Items.Add($miSettings)
    [void]$menu.Items.Add($miReset)
    [void]$menu.Items.Add($miSep)
    [void]$menu.Items.Add($miExit)
    $miToggle.add_Click({ try { Toggle-Panel } catch { } })
    $miMute.add_Click({ try { Toggle-Mute } catch { } })
    $miVol25.add_Click({ try { if ($script:Opt.Muted) { $script:Opt.Muted = $false; Update-MuteVisuals; Save-HudConfig }; Set-SoundVolume 25 } catch { } })
    $miVol50.add_Click({ try { if ($script:Opt.Muted) { $script:Opt.Muted = $false; Update-MuteVisuals; Save-HudConfig }; Set-SoundVolume 50 } catch { } })
    $miVol75.add_Click({ try { if ($script:Opt.Muted) { $script:Opt.Muted = $false; Update-MuteVisuals; Save-HudConfig }; Set-SoundVolume 75 } catch { } })
    $miVol100.add_Click({ try { if ($script:Opt.Muted) { $script:Opt.Muted = $false; Update-MuteVisuals; Save-HudConfig }; Set-SoundVolume 100 } catch { } })
    $miPreview.add_Click({ try { Play-PreviewSound 'info' -Force } catch { } })
    $miClear.add_Click({ try { [void](Clear-FinishedTasks) } catch { } })
    $miUnignore.add_Click({ try { [void](Clear-IgnoredTasks) } catch { } })
    $miSettings.add_Click({ try { Show-HudSettings } catch { Write-DebugLog ('settings click: ' + $_) } })
    $miReset.add_Click({ try { Reset-Position } catch { } })
    $miExit.add_Click({ try { Exit-Hud } catch { } })
    $menu.add_Opening({
        try {
            if ($script:Expanded) { $script:Ui.MiToggle.Text = '收起任务列表' } else { $script:Ui.MiToggle.Text = '展开任务列表' }
            $script:Ui.MiMute.Checked = [bool]$script:Opt.Muted
            Update-VolumeVisuals
        } catch { }
    })
    $notify.ContextMenuStrip = $menu
    $notify.add_MouseClick({
        param($s, $e)
        try { if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Toggle-Panel } } catch { }
    })
    $notify.Visible = $true
    $script:Ui.Notify = $notify
    $script:Ui.Menu = $menu
    $script:Ui.MiToggle = $miToggle
    $script:Ui.MiMute = $miMute
    $script:Ui.MiVol = $miVol
    $script:Ui.MiVol25 = $miVol25
    $script:Ui.MiVol50 = $miVol50
    $script:Ui.MiVol75 = $miVol75
    $script:Ui.MiVol100 = $miVol100
    $script:Ui.MiPreview = $miPreview
    $script:Ui.MiClear = $miClear
    $script:Ui.MiUnignore = $miUnignore
    $script:Ui.MiSettings = $miSettings
    $script:Ui.MiReset = $miReset
    $script:Ui.MiExit = $miExit
    $script:TrayIconRef = $trayIcon
} catch { Write-DebugLog ('tray: ' + $_) }

Update-MuteVisuals

try {
    $w = [IO.FileSystemWatcher]::new($script:SessionsDir, '*.json')
    $w.NotifyFilter = [IO.NotifyFilters]::LastWrite -bor [IO.NotifyFilters]::FileName -bor [IO.NotifyFilters]::CreationTime -bor [IO.NotifyFilters]::Size
    [HudWatch]::Hook($w)
    $w.EnableRaisingEvents = $true
    $script:Watcher = $w
} catch { Write-DebugLog ('watcher: ' + $_) }

# initial load (baseline statuses never play a sound)
try { Sync-Sessions } catch { Write-DebugLog ('sync: ' + $_) }
$script:LastSyncUtc = [DateTime]::UtcNow

$script:MainTimer.Start()

try {
    [void]$script:Ui.Win.ShowDialog()
} catch {
    Write-DebugLog ('showdialog: ' + $_.Exception.Message)
}

# cleanup
try { $script:MainTimer.Stop() } catch { }
try { $script:ExpandTimer.Stop() } catch { }
try { $script:CollapseTimer.Stop() } catch { }
try { if ($script:Watcher) { $script:Watcher.EnableRaisingEvents = $false; $script:Watcher.Dispose() } } catch { }
try { if ($script:Ui.Notify) { $script:Ui.Notify.Visible = $false; $script:Ui.Notify.Dispose() } } catch { }
try { $script:InstanceMutex.ReleaseMutex() } catch { }
try { $script:InstanceMutex.Dispose() } catch { }
exit 0
