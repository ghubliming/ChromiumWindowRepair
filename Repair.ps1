[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('snapshot', 'repair', 'scan', 'watch', 'fix')]
    [string]$Command = 'scan'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $ScriptDirectory 'config.json'
$SnapshotPath = Join-Path $ScriptDirectory 'snapshot.json'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Host "[$Level] $Message"
}

function Initialize-Win32 {
    if ('ChromiumWindowRepair.Native' -as [type]) { return }
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace ChromiumWindowRepair
{
    // Plain data classes only. No structs ever cross the PowerShell boundary.
    public class WindowSnapshot
    {
        public IntPtr Hwnd;
        public long HwndValue;
        public uint ProcessId;
        public string ProcessName = "";
        public string Title = "";
        public bool IsMaximized;
        public bool IsMinimized;
        public int Width;
        public int Height;
        public int NormalLeft;
        public int NormalTop;
        public int NormalWidth;
        public int NormalHeight;
        public int WorkAreaWidth;
        public int WorkAreaHeight;
        public bool HasMonitor;
    }

    internal static class Interop
    {
        internal const int SW_RESTORE = 9;
        internal const int SW_MAXIMIZE = 3;
        internal const int SW_SHOWMAXIMIZED = 3;
        internal const int SW_SHOWMINIMIZED = 2;
        internal const int GWL_STYLE = -16;
        internal const int GWL_EXSTYLE = -20;
        internal const long WS_CHILD = 0x40000000L;
        internal const long WS_POPUP = unchecked((long)0x80000000);
        internal const long WS_EX_TOOLWINDOW = 0x00000080L;

        internal delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        internal struct RECT { public int Left, Top, Right, Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        internal struct POINT { public int X, Y; }

        [StructLayout(LayoutKind.Sequential)]
        internal struct WINDOWPLACEMENT
        {
            public int Length, Flags, ShowCmd;
            public POINT PtMinPosition, PtMaxPosition;
            public RECT RcNormalPosition;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
        internal struct MONITORINFO
        {
            public int CbSize;
            public RECT RcMonitor, RcWork;
            public uint DwFlags;
        }

        [DllImport("user32.dll")]
        internal static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        internal static extern bool IsWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        internal static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        internal static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        internal static extern bool GetWindowPlacement(IntPtr hWnd, ref WINDOWPLACEMENT lpwndpl);

        [DllImport("user32.dll")]
        internal static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        internal static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);

        [DllImport("user32.dll")]
        internal static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        internal static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        internal static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        internal static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr", SetLastError = true)]
        internal static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll", EntryPoint = "GetWindowLong", SetLastError = true)]
        internal static extern int GetWindowLong32(IntPtr hWnd, int nIndex);

        internal static long GetWindowStyle(IntPtr hWnd, int index)
        {
            return IntPtr.Size == 8
                ? GetWindowLongPtr64(hWnd, index).ToInt64()
                : GetWindowLong32(hWnd, index);
        }
    }

    public static class Native
    {
        // Enumerates all top-level window handles. Delegate stays entirely inside C#.
        public static List<IntPtr> GetTopLevelWindows()
        {
            List<IntPtr> handles = new List<IntPtr>();
            Interop.EnumWindows(delegate (IntPtr hWnd, IntPtr lParam)
            {
                handles.Add(hWnd);
                return true;
            }, IntPtr.Zero);
            return handles;
        }

        public static bool WindowExists(IntPtr hWnd)
        {
            try { return Interop.IsWindow(hWnd); }
            catch { return false; }
        }

        public static uint GetProcessId(IntPtr hWnd)
        {
            uint pid;
            Interop.GetWindowThreadProcessId(hWnd, out pid);
            return pid;
        }

        public static string GetTitle(IntPtr hWnd)
        {
            StringBuilder sb = new StringBuilder(1024);
            Interop.GetWindowText(hWnd, sb, sb.Capacity);
            return sb.ToString();
        }

        // Returns true only for normal, visible, top-level, non-tool, non-child windows.
        public static bool IsNormalTopLevelWindow(IntPtr hWnd)
        {
            try
            {
                if (!Interop.IsWindow(hWnd)) return false;
                if (!Interop.IsWindowVisible(hWnd)) return false;

                long style = Interop.GetWindowStyle(hWnd, Interop.GWL_STYLE);
                long exStyle = Interop.GetWindowStyle(hWnd, Interop.GWL_EXSTYLE);

                if ((style & Interop.WS_CHILD) != 0) return false;
                if ((style & Interop.WS_POPUP) != 0) return false;
                if ((exStyle & Interop.WS_EX_TOOLWINDOW) != 0) return false;

                Interop.RECT rect;
                if (!Interop.GetWindowRect(hWnd, out rect)) return false;
                if ((rect.Right - rect.Left) <= 0 || (rect.Bottom - rect.Top) <= 0) return false;

                return true;
            }
            catch { return false; }
        }

        // Gathers all information about a window into one plain object; no structs escape.
        public static WindowSnapshot GetSnapshot(IntPtr hWnd)
        {
            WindowSnapshot info = new WindowSnapshot();
            info.Hwnd = hWnd;
            info.HwndValue = hWnd.ToInt64();
            info.ProcessId = GetProcessId(hWnd);
            info.Title = GetTitle(hWnd);

            Interop.RECT rect;
            if (!Interop.GetWindowRect(hWnd, out rect)) return null;
            info.Width = rect.Right - rect.Left;
            info.Height = rect.Bottom - rect.Top;

            Interop.WINDOWPLACEMENT placement = new Interop.WINDOWPLACEMENT();
            placement.Length = Marshal.SizeOf(typeof(Interop.WINDOWPLACEMENT));
            if (!Interop.GetWindowPlacement(hWnd, ref placement)) return null;

            info.IsMaximized = placement.ShowCmd == Interop.SW_SHOWMAXIMIZED;
            info.IsMinimized = placement.ShowCmd == Interop.SW_SHOWMINIMIZED;
            info.NormalLeft = placement.RcNormalPosition.Left;
            info.NormalTop = placement.RcNormalPosition.Top;
            info.NormalWidth = placement.RcNormalPosition.Right - placement.RcNormalPosition.Left;
            info.NormalHeight = placement.RcNormalPosition.Bottom - placement.RcNormalPosition.Top;

            IntPtr monitor = Interop.MonitorFromWindow(hWnd, 0);
            if (monitor != IntPtr.Zero)
            {
                Interop.MONITORINFO monInfo = new Interop.MONITORINFO();
                monInfo.CbSize = Marshal.SizeOf(typeof(Interop.MONITORINFO));
                if (Interop.GetMonitorInfo(monitor, ref monInfo))
                {
                    info.HasMonitor = true;
                    info.WorkAreaWidth = monInfo.RcWork.Right - monInfo.RcWork.Left;
                    info.WorkAreaHeight = monInfo.RcWork.Bottom - monInfo.RcWork.Top;
                }
            }

            return info;
        }

        // Performs the full restore -> resize -1px -> resize back -> maximize sequence natively.
        public static bool RepairWindow(IntPtr hWnd)
        {
            try
            {
                if (!Interop.IsWindow(hWnd)) return false;

                Interop.RECT rect;
                if (!Interop.GetWindowRect(hWnd, out rect)) return false;

                int width = rect.Right - rect.Left;
                int height = rect.Bottom - rect.Top;
                if (width < 2 || height < 2) return false;

                Interop.ShowWindow(hWnd, Interop.SW_RESTORE);
                System.Threading.Thread.Sleep(100);

                Interop.MoveWindow(hWnd, rect.Left, rect.Top, width - 1, height - 1, true);
                System.Threading.Thread.Sleep(50);

                Interop.MoveWindow(hWnd, rect.Left, rect.Top, width, height, true);
                System.Threading.Thread.Sleep(50);

                Interop.ShowWindow(hWnd, Interop.SW_MAXIMIZE);
                return true;
            }
            catch { return false; }
        }
    }
}
'@
}

function Get-Config {
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Configuration file not found: $ConfigPath"
    }
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    if (-not $config.Processes -or $config.Processes.Count -eq 0) {
        throw 'config.json must contain at least one process in "Processes".'
    }
    return $config
}

function Get-FriendlyAppName {
    param([string]$ProcessName)
    $name = [IO.Path]::GetFileNameWithoutExtension($ProcessName)
    switch -Regex ($name) {
        '^chrome$'   { return 'Chrome' }
        '^msedge$'   { return 'Microsoft Edge' }
        '^code$'     { return 'Visual Studio Code' }
        '^obsidian$' { return 'Obsidian' }
        '^notion$'   { return 'Notion' }
        '^cursor$'   { return 'Cursor' }
        '^discord$'  { return 'Discord' }
        '^slack$'    { return 'Slack' }
        '^spotify$'  { return 'Spotify' }
        default      { return $name }
    }
}

function Get-EligibleWindows {
    param($Config)

    Write-Host 'DEBUG: entering Get-EligibleWindows' -ForegroundColor Cyan
    $allowed = @{}
    foreach ($name in $Config.Processes) { $allowed[$name.ToLowerInvariant()] = $true }
    Write-Host "DEBUG: allowed built, count=$($allowed.Count)" -ForegroundColor Cyan

    $results = New-Object System.Collections.Generic.List[object]
    Write-Host 'DEBUG: calling GetTopLevelWindows' -ForegroundColor Cyan
    $handles = [ChromiumWindowRepair.Native]::GetTopLevelWindows()
    Write-Host "DEBUG: got handles, count=$($handles.Count)" -ForegroundColor Cyan

    foreach ($hwnd in $handles) {
        try {
            if (-not [ChromiumWindowRepair.Native]::IsNormalTopLevelWindow($hwnd)) { continue }

            $procId = [ChromiumWindowRepair.Native]::GetProcessId($hwnd)
            if ($procId -eq 0) { continue }

            try {
                $proc = Get-Process -Id $procId -ErrorAction Stop
            } catch {
                continue
            }

            $processName = "$($proc.ProcessName).exe"
            if (-not $allowed.ContainsKey($processName.ToLowerInvariant())) { continue }

            $snapshot = [ChromiumWindowRepair.Native]::GetSnapshot($hwnd)
            if ($null -eq $snapshot) { continue }

            $snapshot.ProcessName = $processName
            $results.Add($snapshot)
        } catch {
            Write-Host "DEBUG: per-window exception: $($_.Exception.GetType().FullName): $($_.Exception.Message)" -ForegroundColor Red
            continue
        }
    }

    Write-Host "DEBUG: returning results, count=$($results.Count)" -ForegroundColor Cyan
    return $results.ToArray()
}

function Repair-WindowHandle {
    param([Parameter(Mandatory)][IntPtr]$Hwnd, [Parameter(Mandatory)][string]$Name)

    if (-not [ChromiumWindowRepair.Native]::WindowExists($Hwnd)) {
        Write-Log "Skipping ${Name}: window no longer exists." 'WARN'
        return $false
    }

    Write-Log "Repairing $Name..."
    $ok = [ChromiumWindowRepair.Native]::RepairWindow($Hwnd)
    if (-not $ok) {
        Write-Log "Could not repair ${Name}: native repair call returned false." 'WARN'
    }
    return $ok
}

function Invoke-Snapshot {
    param([Parameter(Mandatory)]$Config)

    Write-Log 'Snapshot started.'
    $saved = New-Object System.Collections.Generic.List[object]

    foreach ($window in Get-EligibleWindows -Config $Config) {
        if (-not $window.IsMaximized) { continue }

        $saved.Add([PSCustomObject]@{
            Hwnd         = $window.HwndValue
            ProcessId    = [int]$window.ProcessId
            ProcessName  = $window.ProcessName
            WindowTitle  = $window.Title
            RestoreLeft  = $window.NormalLeft
            RestoreTop   = $window.NormalTop
            RestoreWidth = $window.NormalWidth
            RestoreHeight= $window.NormalHeight
            TimestampUtc = [DateTime]::UtcNow.ToString('o')
        })

        Write-Log "Saved $(Get-FriendlyAppName -ProcessName $window.ProcessName)."
    }

    [PSCustomObject]@{
        Version     = 1
        CreatedUtc  = [DateTime]::UtcNow.ToString('o')
        WindowCount = $saved.Count
        Windows     = @($saved)
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $SnapshotPath -Encoding UTF8

    Write-Log "Saved $($saved.Count) window snapshot(s) to snapshot.json."
}

function Invoke-Scan {
    param([Parameter(Mandatory)]$Config)

    Write-Log 'Scan started.'
    $tolerance = [int]$Config.TolerancePixels
    $repaired = 0

    foreach ($window in Get-EligibleWindows -Config $Config) {
        try {
            $appName = Get-FriendlyAppName -ProcessName $window.ProcessName
            Write-Host "DEBUG: $appName | Max=$($window.IsMaximized) Min=$($window.IsMinimized) HasMonitor=$($window.HasMonitor) Size=$($window.Width)x$($window.Height) WorkArea=$($window.WorkAreaWidth)x$($window.WorkAreaHeight)" -ForegroundColor DarkCyan

            if (-not $window.IsMaximized -or $window.IsMinimized -or -not $window.HasMonitor) { continue }

            $undersizedWidth  = $window.Width  -lt ($window.WorkAreaWidth  - $tolerance)
            $undersizedHeight = $window.Height -lt ($window.WorkAreaHeight - $tolerance)

            if ($undersizedWidth -or $undersizedHeight) {
                Write-Log "$appName appears undersized: $($window.Width)x$($window.Height); work area: $($window.WorkAreaWidth)x$($window.WorkAreaHeight)."
                if (Repair-WindowHandle -Hwnd $window.Hwnd -Name $appName) { $repaired++ }
            }
        } catch {
            Write-Log "Could not scan a window: $($_.Exception.Message)" 'WARN'
        }
    }

    Write-Log "Done. Repaired $repaired window(s)."
}

function Invoke-RepairFromSnapshot {
    param([Parameter(Mandatory)]$Config)

    if (-not (Test-Path -LiteralPath $SnapshotPath)) {
        Write-Log 'No snapshot.json found. Falling back to direct smart fix (scan mode).' 'WARN'
        Invoke-Scan -Config $Config
        return
    }

    try {
        $snapshot = Get-Content -LiteralPath $SnapshotPath -Raw | ConvertFrom-Json
    } catch {
        Write-Log "Could not read snapshot.json: $($_.Exception.Message)" 'ERROR'
        Invoke-Scan -Config $Config
        return
    }

    $savedWindows = @($snapshot.Windows)
    if ($savedWindows.Count -eq 0) {
        Write-Log 'Snapshot contained no windows. Falling back to direct smart fix (scan mode).' 'WARN'
        Invoke-Scan -Config $Config
        return
    }

    $repaired = 0

    foreach ($saved in $savedWindows) {
        try {
            $hwnd = [IntPtr]::new([int64]$saved.Hwnd)

            if (-not [ChromiumWindowRepair.Native]::WindowExists($hwnd)) {
                Write-Log "Skipping $($saved.ProcessName): window no longer exists." 'WARN'
                continue
            }

            $currentPid = [ChromiumWindowRepair.Native]::GetProcessId($hwnd)
            if ($currentPid -ne [uint32]$saved.ProcessId) {
                Write-Log "Skipping $($saved.ProcessName): window handle was reused." 'WARN'
                continue
            }

            $appName = Get-FriendlyAppName -ProcessName $saved.ProcessName
            if (Repair-WindowHandle -Hwnd $hwnd -Name $appName) { $repaired++ }
        } catch {
            Write-Log "Could not process saved window: $($_.Exception.Message)" 'WARN'
        }
    }

    Write-Log "Done. Repaired $repaired window(s) from snapshot."

    if ($repaired -eq 0) {
        Write-Log 'No windows repaired from snapshot. Running direct smart fix as well.' 'WARN'
        Invoke-Scan -Config $Config
    }
}

function Test-ProcessRunning {
    param([Parameter(Mandatory)][string]$ExecutableName)
    $baseName = [IO.Path]::GetFileNameWithoutExtension($ExecutableName)
    return $null -ne (Get-Process -Name $baseName -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Invoke-Watch {
    param([Parameter(Mandatory)]$Config)

    $game = [string]$Config.WatchProcess
    $delay = [int]$Config.DelayAfterExitMs

    Write-Log "Watch mode started for $game. Press Ctrl+C to stop."

    while ($true) {
        Write-Log "Waiting for $game..."
        while (-not (Test-ProcessRunning -ExecutableName $game)) { Start-Sleep -Seconds 2 }

        Write-Log 'Game detected.'
        Invoke-Snapshot -Config $Config

        Write-Log "Waiting for $game to exit..."
        while (Test-ProcessRunning -ExecutableName $game) { Start-Sleep -Seconds 2 }

        Write-Log 'Game exited.'
        if ($delay -gt 0) {
            Write-Log "Waiting $delay ms before repair."
            Start-Sleep -Milliseconds $delay
        }

        Invoke-RepairFromSnapshot -Config $Config
    }
}

try {
    Initialize-Win32
    $Config = Get-Config

    switch ($Command) {
        'snapshot' { Invoke-Snapshot -Config $Config }
        'repair'   { Invoke-RepairFromSnapshot -Config $Config }
        'scan'     { Invoke-Scan -Config $Config }
        'fix'      { Invoke-Scan -Config $Config }
        'watch'    { Invoke-Watch -Config $Config }
    }
} catch {
    Write-Log $_.Exception.Message 'ERROR'
    Write-Host '--- DIAGNOSTIC DETAIL ---' -ForegroundColor Yellow
    Write-Host "ExceptionType: $($_.Exception.GetType().FullName)"
    Write-Host "FullException: $($_.Exception.ToString())"
    Write-Host "Position: $($_.InvocationInfo.PositionMessage)"
    Write-Host "ScriptStackTrace: $($_.ScriptStackTrace)"
    if ($_.Exception.InnerException) {
        Write-Host "InnerExceptionType: $($_.Exception.InnerException.GetType().FullName)"
        Write-Host "InnerException: $($_.Exception.InnerException.ToString())"
    }
    Write-Host '-------------------------' -ForegroundColor Yellow
    exit 1
}
