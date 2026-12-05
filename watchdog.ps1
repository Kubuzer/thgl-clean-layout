# Applies Local Overrides, confirms the loaded CSS, then closes TH.GL DevTools.
# Windows PowerShell 5.1; requires an interactive desktop session.
#requires -Version 5.1
param([switch]$Once)

$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or $PSVersionTable.PSEdition -eq 'Core') {
    throw 'The watchdog requires Windows PowerShell 5.1 and an interactive Windows desktop.'
}
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class ThglForeground {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    // Minimized to the taskbar, or hidden to the tray when TH.GL is set to do that on minimize.
    public static bool IsPutAway(IntPtr h) { return IsIconic(h) || !IsWindowVisible(h); }
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int command);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint processId);
    public static int WindowProcessId(IntPtr h) { uint id; return GetWindowThreadProcessId(h, out id) != 0 ? (int)id : 0; }
    // SW_SHOWMINNOACTIVE leaves the foreground alone; a window that is itself in front uses SW_MINIMIZE,
    // which hands activation to the next window instead of keeping a minimized window active.
    public static void Minimize(IntPtr h) { ShowWindow(h, GetForegroundWindow() == h ? 6 : 7); }
    // Activation is asynchronous (a busy fullscreen game may take a moment): poll for up to 500 ms.
    public static bool TrySetForegroundWindow(IntPtr h) {
        SetForegroundWindow(h);
        for (int i = 0; i < 10; i++) {
            System.Threading.Thread.Sleep(50);
            if (GetForegroundWindow() == h) { return true; }
        }
        return false;
    }
}
// Cheap native probes: no WMI service and no UI Automation in the steady-state loop.
public static class ThglNative {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct ProcessEntry {
        public uint Size, Usage, ProcessId; public IntPtr DefaultHeapId; public uint ModuleId, Threads, ParentProcessId;
        public int PriorityBase; public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string ExeFile;
    }
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32FirstW(IntPtr snapshot, ref ProcessEntry entry);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32NextW(IntPtr snapshot, ref ProcessEntry entry);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")] static extern bool ProcessIdToSessionId(uint processId, out uint sessionId);
    delegate bool EnumWindowsProc(IntPtr window, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    // Cross-process GetWindowText reads the stored caption; it never sends WM_GETTEXT, so a hung window cannot block it.
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr window, StringBuilder text, int maximum);

    // Flat [processId, parentProcessId, ...] pairs for processes in one session.
    public static int[] ProcessTable(int sessionId) {
        IntPtr snapshot = CreateToolhelp32Snapshot(2, 0);
        if (snapshot == new IntPtr(-1)) { throw new InvalidOperationException("Process snapshot failed: " + Marshal.GetLastWin32Error()); }
        var result = new List<int>();
        try {
            var entry = new ProcessEntry(); entry.Size = (uint)Marshal.SizeOf(typeof(ProcessEntry));
            if (Process32FirstW(snapshot, ref entry)) {
                do {
                    uint session;
                    if (ProcessIdToSessionId(entry.ProcessId, out session) && session == (uint)sessionId) {
                        result.Add((int)entry.ProcessId); result.Add((int)entry.ParentProcessId);
                    }
                } while (Process32NextW(snapshot, ref entry));
            }
        } finally { CloseHandle(snapshot); }
        return result.ToArray();
    }
    static string Caption(IntPtr window, StringBuilder buffer) {
        buffer.Length = 0; GetWindowTextW(window, buffer, buffer.Capacity); return buffer.ToString();
    }
    // TH.GL view captions also count when a process started after the last snapshot owns them.
    static bool IsThglCaption(string caption) {
        return caption == "The Hidden Gaming Lair" || caption == "THGL Overlay" ||
            caption.IndexOf(" Interactive Map - The Hidden Gaming Lair", StringComparison.Ordinal) >= 0 ||
            caption.StartsWith("DevTools - app.th.gl/", StringComparison.Ordinal);
    }
    // Sorted "handle:owner:caption" lines for visible top-level windows owned by the given processes.
    public static string WindowFingerprint(int[] processIds) {
        var owners = new HashSet<uint>(); foreach (int id in processIds) { owners.Add((uint)id); }
        var lines = new List<string>(); var buffer = new StringBuilder(512);
        EnumWindows(delegate(IntPtr window, IntPtr parameter) {
            uint owner;
            if (IsWindowVisible(window) && GetWindowThreadProcessId(window, out owner) != 0) {
                string caption = Caption(window, buffer);
                if (owners.Contains(owner) || IsThglCaption(caption)) {
                    lines.Add(window.ToInt64() + ":" + owner + ":" + caption);
                }
            }
            return true;
        }, IntPtr.Zero);
        lines.Sort(StringComparer.Ordinal);
        return string.Join("\n", lines.ToArray());
    }
    public static bool HasVisibleWindowTitled(string title) {
        bool found = false; var buffer = new StringBuilder(512);
        EnumWindows(delegate(IntPtr window, IntPtr parameter) {
            if (IsWindowVisible(window) && string.Equals(Caption(window, buffer), title, StringComparison.Ordinal)) { found = true; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    // Waits run natively so the PowerShell loop wakes only when there is something to do.
    // Each waits at least one poll interval, so a caller can never spin.
    public static bool WaitForVisibleWindow(string title, int pollMilliseconds, int timeoutMilliseconds) {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        do {
            System.Threading.Thread.Sleep(pollMilliseconds);
            if (HasVisibleWindowTitled(title)) { return true; }
        } while (clock.ElapsedMilliseconds < timeoutMilliseconds);
        return false;
    }
    public static void WaitWhileUnchanged(System.Diagnostics.Process app, int[] processIds, string fingerprint,
        int pollMilliseconds, int timeoutMilliseconds) {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        do {
            System.Threading.Thread.Sleep(pollMilliseconds);
            try { if (app.HasExited) { return; } } catch { return; }
            if (!string.Equals(WindowFingerprint(processIds), fingerprint, StringComparison.Ordinal)) { return; }
        } while (clock.ElapsedMilliseconds < timeoutMilliseconds);
    }
    [DllImport("psapi.dll", EntryPoint = "EmptyWorkingSet")] static extern bool EmptyWorkingSet(IntPtr process);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    // Before a long wait: return memory that the loop will not touch again.
    public static void TrimMemory() {
        GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();
        EmptyWorkingSet(GetCurrentProcess());
    }
}
'@

$rootPath = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'THGL-Clean-Layout'
$logPath = Join-Path $rootPath 'watchdog.log'
$lastErrors = @{}
$refreshStates = @{}
$appProcessIds = @{}
$appIdentity = $null
$overlayState = $null
$desktopUrls = @{}
$attachContext = $null
$logStream = $null
$uiLoaded = $false
# After everything is confirmed, only a native window/exit check runs until something changes.
$steady = $null
$steadyRecheckSeconds = 30

function Log([string]$message) {
    # Logging failure must not terminate the watchdog. Keep one bounded archive.
    try {
        foreach ($path in @($logPath, ($logPath + '.1'))) {
            $cursor = $path
            while ($cursor) {
                try { $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop }
                catch [System.Management.Automation.ItemNotFoundException] { $item = $null }
                if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Log path contains a symbolic link or junction.'
                }
                $parent = [IO.Directory]::GetParent($cursor)
                $cursor = if ($parent) { $parent.FullName } else { $null }
            }
        }
        if ($logStream -and $logStream.Length -ge 2MB) {
            $logStream.Dispose()
            $script:logStream = $null
        }
        if (-not $logStream) {
            New-Item -ItemType Directory -Path $rootPath -Force -ErrorAction Stop | Out-Null
            # Never append to a pre-existing path: a hard link is not a reparse point.
            # Rename it without reading/writing its contents, then create a new file.
            if (Test-Path -LiteralPath $logPath) {
                foreach ($path in @($logPath, ($logPath + '.1'))) {
                    if (Test-Path -LiteralPath $path -PathType Container) { throw 'Expected a log file, not a directory.' }
                }
                if (Test-Path -LiteralPath ($logPath + '.1')) { [IO.File]::Delete($logPath + '.1') }
                [IO.File]::Move($logPath, ($logPath + '.1'))
            }
            $script:logStream = [IO.File]::Open($logPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        }
        $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $message
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($line + [Environment]::NewLine)
        $logStream.Write($bytes, 0, $bytes.Length)
        $logStream.Flush()
    } catch {
        if ($logStream) {
            try { $logStream.Dispose() } catch { }
            $script:logStream = $null
        }
        Write-Warning "Watchdog logging failed: $($_.Exception.Message)"
    }
}
function LogRetry([string]$reason) {
    if (-not $lastErrors.ContainsKey($reason) -or ((Get-Date) - $lastErrors[$reason]).TotalMinutes -gt 10) {
        if ($lastErrors.Count -ge 128 -and -not $lastErrors.ContainsKey($reason)) {
            $oldest = $lastErrors.GetEnumerator() | Sort-Object Value | Select-Object -First 1
            $lastErrors.Remove($oldest.Key)
        }
        Log "Retrying: $reason"
        $lastErrors[$reason] = Get-Date
    }
}
function LoadUiAssemblies {
    # Loaded only once TH.GL appears, so the idle watchdog stays small.
    if ($script:uiLoaded) { return }
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    Add-Type -AssemblyName System.Windows.Forms
    $script:uiLoaded = $true
}
function AppWindowPresent { return [ThglNative]::HasVisibleWindowTitled('The Hidden Gaming Lair') }
function WindowFingerprint([int[]]$ProcessIds) { return [ThglNative]::WindowFingerprint($ProcessIds) }
function GetProcessTable([int]$SessionId) {
    $flat = [ThglNative]::ProcessTable($SessionId)
    for ($index = 0; $index -lt $flat.Length; $index += 2) {
        [pscustomobject]@{ProcessId=$flat[$index]; ParentProcessId=$flat[$index + 1]}
    }
}
function GetAppProcessIds($app) {
    $ids = @{}
    $ids[[int]$app.Id] = $true
    # WebView2 windows can belong to child processes rather than THGLApp itself.
    $children = @{}
    foreach ($process in @(GetProcessTable ([int]$app.SessionId))) {
        $parentId = [int]$process.ParentProcessId
        if (-not $children.ContainsKey($parentId)) { $children[$parentId] = [Collections.Generic.List[int]]::new() }
        $children[$parentId].Add([int]$process.ProcessId)
    }
    $queue = [Collections.Generic.Queue[int]]::new()
    $queue.Enqueue([int]$app.Id)
    while ($queue.Count) {
        $parentId = $queue.Dequeue()
        if (-not $children.ContainsKey($parentId)) { continue }
        foreach ($childId in $children[$parentId]) {
            if (-not $ids.ContainsKey($childId)) { $ids[$childId] = $true; $queue.Enqueue($childId) }
        }
    }
    return $ids
}
function Windows {
    foreach ($window in [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
        [System.Windows.Automation.TreeScope]::Children,
        [System.Windows.Automation.Condition]::TrueCondition)) {
        if ($appProcessIds.ContainsKey([int]$window.Current.ProcessId)) { $window }
    }
}
function FindControl($parent, [string]$name, $kind) {
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $name)
    foreach ($item in $parent.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)) {
        if ($item.Current.ControlType -eq $kind) { return $item }
    }
    return $null
}
function FindDevTools([string]$path) {
    $route = if ($path -eq 'dashboard') { 'dashboard(?:/[^?#\s]*)?' } else { [regex]::Escape($path) + '/?' }
    $pattern = '^DevTools - app\.th\.gl/' + $route + '(?:[?#].*| - .*)?$'
    foreach ($window in (Windows)) {
        if ($window.Current.Name -match $pattern) { return $window }
    }
    return $null
}
function RememberWindows($main) {
    # Before the first window change in a tick: which window was in front, so it can get focus back.
    if ($script:attachContext) { return }
    $script:attachContext = @{Foreground=[ThglForeground]::GetForegroundWindow()
        MainHandle=[IntPtr][long]$main.Current.NativeWindowHandle}
}
function RestoreAfterAttach {
    # Always put the dashboard back (attaching is what brought it up; TH.GL may also raise it while starting),
    # and return focus to the previous window, but never take focus from an app the user switched to meanwhile.
    # The outcome is logged once.
    $context = $script:attachContext
    $script:attachContext = $null
    if (-not $context) { return }
    try {
        $outcome = @()
        # A dashboard closed or replaced meanwhile (TH.GL exited or restarted) is not ours to hide.
        if ([ThglForeground]::IsWindow($context.MainHandle)) {
            # Already put away (never restored this tick): leave it, so a tray-hidden window is not shown minimized.
            if (-not [ThglForeground]::IsPutAway($context.MainHandle)) { [ThglForeground]::Minimize($context.MainHandle) }
            $outcome += $(if ([ThglForeground]::IsPutAway($context.MainHandle)) { 'dashboard hidden' } else { 'dashboard could not be hidden' })
        }
        $previous = $context.Foreground
        if ($previous -eq $context.MainHandle) { $previous = [IntPtr]::Zero }
        $now = [ThglForeground]::GetForegroundWindow()
        if ($previous -ne [IntPtr]::Zero -and $now -ne $previous -and [ThglForeground]::IsWindow($previous)) {
            $nowOwner = [ThglForeground]::WindowProcessId($now)
            if ($nowOwner -eq 0 -or $appProcessIds.ContainsKey($nowOwner)) {
                $outcome += $(if ([ThglForeground]::TrySetForegroundWindow($previous)) { 'focus returned' } else { 'focus could not be returned' })
            } else { $outcome += 'focus kept on another app' }
        }
        if ($outcome.Count) { Log ('After attach: ' + ($outcome -join '; ')) }
    } catch { Log "Could not restore windows after attach: $($_.Exception.Message)" }
}
function ShowDeveloperTools($main) {
    RememberWindows $main
    $main.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).SetWindowVisualState(
        [System.Windows.Automation.WindowVisualState]::Normal)
    $developer = FindControl $main 'Developer Tools' ([System.Windows.Automation.ControlType]::Button)
    if (-not $developer) {
        $settings = FindControl $main 'Settings' ([System.Windows.Automation.ControlType]::Hyperlink)
        if ($settings) {
            $settings.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
            Start-Sleep -Milliseconds 400
            $developer = FindControl $main 'Developer Tools' ([System.Windows.Automation.ControlType]::Button)
        }
    }
    if ($developer) {
        $developer.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 400
    }
}
function GetOverlayButtons($main) {
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    foreach ($control in $main.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        $condition)) {
        $name = $control.Current.Name
        if ($control.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and
            $name.Length -le 74 -and $name -cmatch '^([a-z0-9]+(?:-[a-z0-9]+)*) \(overlay\)$') {
            [pscustomobject]@{Name=$name; Path=('apps/' + $Matches[1] + '/overlay')}
        }
    }
}
function SendConsoleCommand($dev, [string]$command, $reloadState = $null) {
    if (-not [ThglForeground]::SetForegroundWindow([IntPtr]$dev.Current.NativeWindowHandle)) {
        throw 'DevTools did not receive foreground focus'
    }
    Start-Sleep -Milliseconds 150
    $tab = FindControl $dev 'Console' ([System.Windows.Automation.ControlType]::TabItem)
    if (-not $tab) { throw 'Console tab not found' }
    $tab.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Start-Sleep -Milliseconds 180
    $prompt = FindControl $dev 'Console prompt' ([System.Windows.Automation.ControlType]::Edit)
    if (-not $prompt) { throw 'Console prompt not found' }
    $prompt.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($command)
    $prompt.SetFocus()
    Start-Sleep -Milliseconds 150
    if ([ThglForeground]::GetForegroundWindow() -ne [IntPtr]$dev.Current.NativeWindowHandle -or
        -not [System.Windows.Automation.Automation]::Compare(
            [System.Windows.Automation.AutomationElement]::FocusedElement, $prompt)) {
        throw 'Console did not retain focus'
    }
    # Only the guarded dispatch can become ambiguous; setup failures remain retryable.
    if ($reloadState) { $reloadState.ReloadRequested = $true }
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
}
function CssMarker {
    # Must equal --thgl-clean-layout in clean-layout.css; bump both whenever the rules change,
    # so a page still carrying older rules is reloaded instead of accepted.
    return '3'
}
function WaitConsoleAny($dev, [string[]]$tokens) {
    # Returns the first token printed as Console output (its exact text differs from the quoted command echo).
    for ($i = 0; $i -lt 25; $i++) {
        foreach ($token in $tokens) {
            if (FindControl $dev $token ([System.Windows.Automation.ControlType]::Text)) { return $token }
        }
        Start-Sleep -Milliseconds 300
    }
    throw 'Console confirmation not received; DevTools left open'
}
function OpenAndRefresh([string]$buttonName, [string]$path, $main, $state) {
    RememberWindows $main
    # A previous attempt may have opened DevTools before its Console was ready.
    $dev = FindDevTools $path
    if (-not $dev) {
        $mainPattern = $main.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern)
        $mainPattern.SetWindowVisualState([System.Windows.Automation.WindowVisualState]::Normal)
        $buttonType = [System.Windows.Automation.ControlType]::Button
        $button = FindControl $main $buttonName $buttonType
        if (-not $button) {
            ShowDeveloperTools $main
            $button = FindControl $main $buttonName $buttonType
        }
        if (-not $button) { throw "TH.GL Developer Tools button unavailable: $buttonName" }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()

        for ($i = 0; $i -lt 20; $i++) {
            Start-Sleep -Milliseconds 300
            $dev = FindDevTools $path
            if ($dev) { break }
        }
        if (-not $dev) { throw "DevTools did not open: $path" }
    }

    $windowPattern = $dev.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern)
    $devHandle = $dev.Current.NativeWindowHandle
    $closed = $false
    try {
        $windowPattern.SetWindowVisualState([System.Windows.Automation.WindowVisualState]::Normal)
        $marker = "getComputedStyle(document.documentElement).getPropertyValue('--thgl-clean-layout').trim()==='" + (CssMarker) + "'"
        $alreadyStyled = $false
        if (-not $state.ReloadRequested) {
            $state.DocumentToken = [Guid]::NewGuid().ToString('N')
            $armed = 'THGL_ARM_' + $state.DocumentToken
            $styled = 'THGL_STYLED_' + $state.DocumentToken
            # One command arms the reload proof and reports whether this page already has the current CSS.
            SendConsoleCommand $dev ("window.__thglCleanLayoutDocument='" + $state.DocumentToken + "';console.info(document.readyState==='complete'&&" +
                $marker + "?'" + $styled + "':'" + $armed + "')")
            if ((WaitConsoleAny $dev @($styled, $armed)) -eq $styled) {
                $alreadyStyled = $true
            } else {
                SendConsoleCommand $dev 'location.reload()' $state
                Log "Reload requested $path"
            }
        }
        if (-not $alreadyStyled) {
            $ack = 'THGL_CSS_' + [Guid]::NewGuid().ToString('N')
            $miss = 'THGL_NOCSS_' + [Guid]::NewGuid().ToString('N')
            $stale = 'THGL_OLD_' + [Guid]::NewGuid().ToString('N')
            # After 5 s: a complete new page without the marker reports a miss; the armed (old) page
            # still being loaded proves the reload never happened. A slow new page stays silent.
            # The deadline is wall-clock time: background windows throttle timers.
            $probe = "(()=>{const end=Date.now()+5000;const t=setInterval(()=>{const old=window.__thglCleanLayoutDocument==='" + $state.DocumentToken +
                "';const ready=document.readyState==='complete'&&!old;if(ready&&" + $marker + "){clearInterval(t);console.info('" +
                $ack + "');}else if(Date.now()>=end){clearInterval(t);if(ready)console.info('" + $miss + "');else if(old)console.info('" + $stale + "');}},100);})()"
            SendConsoleCommand $dev $probe
            $result = WaitConsoleAny $dev @($ack, $miss, $stale)
            if ($result -eq $miss) {
                throw 'Override CSS not active after reload; check Sources > Overrides folder access, or rerun install.ps1 if TH.GL changed its stylesheet URL'
            }
            if ($result -eq $stale) {
                # Proven: the old document is still loaded. Re-arm and send the reload again next attempt.
                $state.ReloadRequested = $false
                throw 'Page did not reload; the reload will be sent again'
            }
        }
        $state.CssConfirmed = $true
        $windowPattern.Close()
        for ($i = 0; $i -lt 20; $i++) {
            $remaining = @((Windows) | Where-Object { $_.Current.NativeWindowHandle -eq $devHandle })
            if ($remaining.Count -eq 0) { $closed = $true; break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $closed) { throw 'DevTools did not close' }
        if ($alreadyStyled) { Log "CSS already active; closed DevTools $path" }
        else { Log "CSS confirmed; closed DevTools $path" }
    } finally {
        if (-not $closed) {
            try { $windowPattern.SetWindowVisualState([System.Windows.Automation.WindowVisualState]::Minimized) }
            catch { Log "Could not minimize $($path): $($_.Exception.Message)" }
        }
    }
}
function EnsureView([string]$buttonName, [string]$path, $main, [long]$viewHandle) {
    $dev = FindDevTools $path
    $state = $refreshStates[$path]
    if (-not $state -or $state.ViewHandle -ne $viewHandle) {
        $state = @{Ready=$false; ViewHandle=$viewHandle; ReloadRequested=$false; CssConfirmed=$false; DocumentToken=$null; Failures=0; NextAttempt=[DateTime]::MinValue}
        $refreshStates[$path] = $state
    }
    # Reconcile an intentional close, including a close whose acknowledgement failed.
    if ($state.CssConfirmed -and -not $dev) { $state.Ready = $true; return }
    if ((Get-Date) -lt $state.NextAttempt) { return }
    try {
        OpenAndRefresh $buttonName $path $main $state
        $state.Ready = $true
        $state.Failures = 0
    } catch {
        $state.Failures++
        $delay = [Math]::Min(60, 7 * [Math]::Pow(2, [Math]::Min($state.Failures - 1, 4)))
        $state.NextAttempt = (Get-Date).AddSeconds($delay)
        LogRetry "$($path): $($_.Exception.Message)"
    }
}
function DashboardDone {
    $state = $refreshStates['dashboard']
    return [bool]($state -and $state.Ready -and $state.CssConfirmed)
}
function OverlayDone([long]$handle) {
    if (-not $overlayState -or -not $overlayState.Button) { return $false }
    $state = $refreshStates[$overlayState.Button.Path]
    return [bool]($state -and $state.Ready -and $state.CssConfirmed -and $state.ViewHandle -eq $handle)
}
function MarkSteady($app) {
    # Nothing is pending: until a TH.GL window changes or the app exits, skip discovery.
    $ids = [int[]]@($appProcessIds.Keys)
    $script:steady = @{App=$app; ProcessIds=$ids; Fingerprint=(WindowFingerprint $ids)
        Until=(Get-Date).AddSeconds($steadyRecheckSeconds)}
}
function EnsureOverlay($overlays, $main) {
    # Returns $true when no overlay is shown or the shown overlay is confirmed.
    if ($overlays.Count -eq 0) { return $true }
    if ($overlays.Count -ne 1) { LogRetry 'Multiple overlay windows; game ownership is ambiguous'; return $false }
    $handle = $overlays[0].Current.NativeWindowHandle
    if (-not $overlayState -or $overlayState.Handle -ne $handle) {
        $script:overlayState = @{Handle=$handle; Button=$null; NextAttempt=[DateTime]::MinValue}
    }
    $buttons = @(GetOverlayButtons $main)
    if ($buttons.Count -eq 0) {
        $state = if ($overlayState.Button) { $refreshStates[$overlayState.Button.Path] } else { $null }
        if ($state -and $state.ViewHandle -eq $handle -and $state.Ready) {
            EnsureView $overlayState.Button.Name $overlayState.Button.Path $main $handle
            return (OverlayDone $handle)
        }
        if ($state -and (Get-Date) -lt $state.NextAttempt) { return $false }
        if ((Get-Date) -lt $overlayState.NextAttempt) { return $false }
        $overlayState.NextAttempt = (Get-Date).AddSeconds(7)
        ShowDeveloperTools $main
        $buttons = @(GetOverlayButtons $main)
    }
    if ($buttons.Count -ne 1) { LogRetry 'Expected one active game overlay button; no game was guessed'; return $false }
    if (-not $overlayState.Button -or $overlayState.Button.Path -ne $buttons[0].Path) {
        # One active overlay: changing games must not reuse a previous game's proof.
        foreach ($key in @($refreshStates.Keys)) {
            if ($key -like 'apps/*/overlay') { $refreshStates.Remove($key) }
        }
        $overlayState.Button = $buttons[0]
    }
    EnsureView $buttons[0].Name $buttons[0].Path $main $handle
    return (OverlayDone $handle)
}
function GetDocumentUrl($window) {
    # Chromium exposes the page URL as the Document element's value; reading it is passive.
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)
    $document = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if (-not $document) { return $null }
    try { return [string]$document.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value }
    catch { return $null }
}
function DesktopRoute([string]$url) {
    # Desktop mode loads https://app.th.gl/apps/<game>; overlays add /overlay and are excluded.
    if ($url -cmatch '^https://app\.th\.gl/apps/([a-z0-9]+(?:-[a-z0-9]+)*)/?(?:[?#].*)?$' -and $Matches[1].Length -le 64) {
        return $Matches[1]
    }
    return ''
}
function EnsureDesktop($windows, $app, $main) {
    # Returns $true when no desktop map window exists or it is confirmed.
    $pending = $false
    $desktops = @()
    $seen = @{}
    foreach ($window in @($windows | Where-Object {
        $_.Current.ProcessId -eq $app.Id -and $_.Current.ClassName -eq 'THGLAppWindowClass' })) {
        $handle = [long]$window.Current.NativeWindowHandle
        $key = [string]$handle + ':' + $window.Current.Name
        $seen[$key] = $true
        if (-not $desktopUrls.ContainsKey($key)) {
            $url = GetDocumentUrl $window
            # An unreadable URL (page still loading) is retried rather than cached.
            if ([string]::IsNullOrEmpty($url)) { $pending = $true; continue }
            $desktopUrls[$key] = DesktopRoute $url
        }
        if ($desktopUrls[$key]) { $desktops += [pscustomobject]@{Handle=$handle; Slug=$desktopUrls[$key]} }
    }
    foreach ($key in @($desktopUrls.Keys)) { if (-not $seen.ContainsKey($key)) { $desktopUrls.Remove($key) } }
    if ($desktops.Count -gt 1) { LogRetry 'Multiple desktop map windows; game ownership is ambiguous'; return $false }
    if ($desktops.Count -eq 0) { return -not $pending }
    $path = 'apps/' + $desktops[0].Slug
    # One active desktop view: a game switch must not reuse a previous game's proof.
    foreach ($key in @($refreshStates.Keys)) {
        if ($key -like 'apps/*' -and $key -notlike 'apps/*/*' -and $key -ne $path) { $refreshStates.Remove($key) }
    }
    EnsureView $desktops[0].Slug $path $main $desktops[0].Handle
    $state = $refreshStates[$path]
    return [bool](-not $pending -and $state -and $state.Ready -and $state.CssConfirmed -and $state.ViewHandle -eq $desktops[0].Handle)
}
function Tick {
    try { TickCore } finally { RestoreAfterAttach }
}
function TickCore {
    if ($steady -and (Get-Date) -lt $steady.Until) {
        $alive = $false
        try { $alive = -not $steady.App.HasExited } catch { }
        if ($alive -and (WindowFingerprint $steady.ProcessIds) -ceq $steady.Fingerprint) { return }
    }
    $script:steady = $null
    # Idle: enumerate processes only once a TH.GL dashboard window exists.
    if (-not $appIdentity -and -not (AppWindowPresent)) { return }
    LoadUiAssemblies
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $app = Get-Process THGLApp -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -eq $sessionId -and $_.MainWindowHandle -ne [IntPtr]::Zero } |
        Select-Object -First 1
    if (-not $app) {
        $script:refreshStates = @{}
        $script:appIdentity = $null
        $script:appProcessIds = @{}
        $script:overlayState = $null
        $script:desktopUrls = @{}
        return
    }
    $identity = [string]$app.Id + ':' + $app.StartTime.Ticks
    if ($appIdentity -ne $identity) {
        $script:refreshStates = @{}
        $script:appIdentity = $identity
        $script:overlayState = $null
        $script:desktopUrls = @{}
    }
    $script:appProcessIds = GetAppProcessIds $app

    $windows = @(Windows)
    $overlays = @($windows | Where-Object { $_.Current.Name -eq 'THGL Overlay' -or
        $_.Current.Name -like '* Interactive Map - The Hidden Gaming Lair*' })
    $main = @($windows | Where-Object { $_.Current.ProcessId -eq $app.Id -and $_.Current.Name -eq 'The Hidden Gaming Lair' })
    # A dashboard hidden in the tray only needs a window-change check.
    if ($main.Count -eq 0) { MarkSteady $app; return }
    if ($main.Count -ne 1) { return }
    EnsureView 'dashboard' 'dashboard' $main[0] $main[0].Current.NativeWindowHandle
    # Each view is handled independently: one failing view never blocks another.
    $desktopDone = EnsureDesktop $windows $app $main[0]
    $overlayDone = EnsureOverlay $overlays $main[0]
    if ((DashboardDone) -and $desktopDone -and $overlayDone) { MarkSteady $app }
}
function WaitForNextTick {
    # Steady and idle waits poll natively once per second; active work keeps the 2-second loop.
    if ($steady -and $steady.App -is [Diagnostics.Process]) {
        [ThglNative]::TrimMemory()
        $remaining = [int][Math]::Max(0, [Math]::Min(3600000, ($steady.Until - (Get-Date)).TotalMilliseconds))
        [ThglNative]::WaitWhileUnchanged($steady.App, $steady.ProcessIds, $steady.Fingerprint, 1000, $remaining)
    } elseif (-not $appIdentity) {
        [ThglNative]::TrimMemory()
        [void][ThglNative]::WaitForVisibleWindow('The Hidden Gaming Lair', 1000, 60000)
    } else {
        Start-Sleep -Seconds 2
    }
}

try {
    Log "Watchdog started (Once=$Once)"
    if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) {
        # TH.GL starts elevated (THGLBridgeHost); Windows then blocks input and window changes from this process.
        Log 'Warning: not running as Administrator; TH.GL runs elevated, so DevTools and windows cannot be controlled. Run install.ps1 as Administrator.'
    }
    do {
        try { Tick } catch { LogRetry $_.Exception.Message }
        if (-not $Once) {
            try { WaitForNextTick } catch { LogRetry "Wait failed: $($_.Exception.Message)"; Start-Sleep -Seconds 2 }
        }
    } while (-not $Once)
} finally {
    if ($logStream) { $logStream.Dispose() }
}
