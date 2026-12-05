# Exercises the watchdog's real native probes (no mocks) against this machine's processes and windows.
# Windows PowerShell 5.1 or PowerShell 7 on Windows. Nothing is clicked or typed; one off-screen test
# window is shown without activation, so focus is never taken from the user's foreground window.
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $repository 'watchdog.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$addType = $ast.FindAll({param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Add-Type' -and
    $node.Extent.Text -match 'class ThglNative'
}, $true) | Select-Object -First 1
if (-not $addType) { throw 'Native Add-Type block not found' }
. ([scriptblock]::Create($addType.Extent.Text))
$definitions = $ast.FindAll({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst]}, $true)
foreach ($name in @('GetProcessTable', 'GetAppProcessIds', 'WindowFingerprint', 'AppWindowPresent')) {
    . ([scriptblock]::Create(($definitions | Where-Object Name -eq $name).Extent.Text))
}
$checks = 0
function Assert($condition, [string]$message) { if (-not $condition) { throw $message }; $script:checks++ }

$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
# 1. Toolhelp table matches WMI for every process present in both snapshots.
$cim = @{}
foreach ($process in Get-CimInstance Win32_Process -Filter "SessionId = $session") { $cim[[int]$process.ProcessId] = [int]$process.ParentProcessId }
$native = @{}
foreach ($process in GetProcessTable $session) { $native[[int]$process.ProcessId] = [int]$process.ParentProcessId }
$shared = @($native.Keys | Where-Object { $cim.ContainsKey($_) })
Assert ($native.ContainsKey($PID)) 'Own process missing from the native table'
Assert ($shared.Count -ge [Math]::Min($cim.Count, $native.Count) * 0.9) 'Native and WMI process tables diverge'
Assert (@($shared | Where-Object { $native[$_] -ne $cim[$_] }).Count -eq 0) 'Parent process IDs differ from WMI'
Assert (@(GetProcessTable ($session + 1000)).Count -eq 0) 'Session filter returned foreign processes'

# 2. Descendant closure equals the WMI-based closure for a real process tree (this shell's parent).
$root = Get-Process -Id $cim[$PID]
$expected = @{ ([int]$root.Id) = $true }
do {
    $added = $false
    foreach ($id in @($cim.Keys)) {
        if ($expected.ContainsKey($cim[$id]) -and -not $expected.ContainsKey($id)) { $expected[$id] = $true; $added = $true }
    }
} while ($added)
$actual = GetAppProcessIds ([pscustomobject]@{Id=$root.Id; SessionId=$session})
Assert ($actual.ContainsKey($PID)) 'Descendant closure missed this shell'
Assert (@($expected.Keys | Where-Object { $native.ContainsKey($_) -and -not $actual.ContainsKey($_) }).Count -eq 0) 'Descendant closure differs from WMI'

# 3. Window fingerprint: deterministic, owner-filtered, and empty for no owners.
# Without owners only TH.GL view captions may appear (TH.GL itself may be running on this machine).
$thglCaption = '^\d+:\d+:(The Hidden Gaming Lair|THGL Overlay|.* Interactive Map - The Hidden Gaming Lair.*|DevTools - app\.th\.gl/.*)$'
foreach ($owners in @(@(), @(2147483000))) {
    $lines = @((WindowFingerprint $owners).Split("`n") | Where-Object { $_ })
    Assert (@($lines | Where-Object { $_ -notmatch $thglCaption }).Count -eq 0) "Fingerprint included an unrelated window: $($lines -join ' | ')"
}
$visible = @(Get-Process | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle })
if ($visible.Count) {
    $owner = $visible[0]
    $first = WindowFingerprint @($owner.Id)
    Assert ($first -like ('*' + [string]$owner.MainWindowHandle.ToInt64() + ':' + $owner.Id + ':*')) 'Fingerprint missed a visible main window'
    Assert ($first -ceq (WindowFingerprint @($owner.Id))) 'Fingerprint is not stable for unchanged windows'
    Assert ([ThglNative]::HasVisibleWindowTitled($owner.MainWindowTitle)) 'Visible title was not found'
    Assert ([ThglForeground]::IsWindow($owner.MainWindowHandle) -and -not [ThglForeground]::IsWindow([IntPtr]::Zero)) 'IsWindow is wrong'
    Assert ([ThglForeground]::WindowProcessId($owner.MainWindowHandle) -eq $owner.Id) 'Window owner process is wrong'
    Assert ([ThglForeground]::WindowProcessId([IntPtr]::Zero) -eq 0) 'Missing window reported an owner'
} else { Write-Warning 'No visible windows in this session; window probes partly skipped.' }
Assert (-not [ThglNative]::HasVisibleWindowTitled('THGL-' + [Guid]::NewGuid())) 'Random title matched'

# A TH.GL view caption from an unknown process still changes the fingerprint (new WebView2 process).
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class ThglTestWindow {
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
}
'@
$form = New-Object System.Windows.Forms.Form
$form.Text = 'THGL Overlay'; $form.ShowInTaskbar = $false; $form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point(-32000, -32000); $form.Size = New-Object System.Drawing.Size(120, 80)
try {
    # SW_SHOWNOACTIVATE, off-screen: never takes focus from the user's foreground window.
    [void][ThglTestWindow]::ShowWindow($form.Handle, 4)
    if ([ThglTestWindow]::IsWindowVisible($form.Handle)) {
        Assert ((WindowFingerprint @(2147483000)) -like ('*' + $form.Handle.ToInt64() + ':*:THGL Overlay*')) 'Overlay caption from an unknown process was ignored'
        # Minimize without activation really minimizes (and never takes the foreground).
        $foregroundBefore = [ThglForeground]::GetForegroundWindow()
        Assert (-not [ThglForeground]::IsIconic($form.Handle)) 'Shown test window reported minimized'
        [ThglForeground]::Minimize($form.Handle)
        Assert ([ThglForeground]::IsIconic($form.Handle) -and [ThglForeground]::IsPutAway($form.Handle)) 'Minimize did not minimize the window'
        Assert ([ThglForeground]::GetForegroundWindow() -eq $foregroundBefore) 'Minimize changed the foreground window'
        [void][ThglTestWindow]::ShowWindow($form.Handle, 4)
        Assert (-not [ThglForeground]::IsPutAway($form.Handle)) 'Shown window counted as put away'
        [void][ThglTestWindow]::ShowWindow($form.Handle, 0)   # SW_HIDE, as a minimize-to-tray app would
        Assert ([ThglForeground]::IsPutAway($form.Handle) -and -not [ThglForeground]::IsIconic($form.Handle)) 'Hidden window not counted as put away'
        [void][ThglTestWindow]::ShowWindow($form.Handle, 4)
        $form.Text = 'Unrelated tool window'
        Assert (-not ((WindowFingerprint @(2147483000)) -like ('*' + $form.Handle.ToInt64() + ':*'))) 'Unrelated caption from an unknown process was included'
    } else { Write-Warning 'Test window could not be shown; caption probe skipped.' }
} finally { $form.Dispose() }

# 4. Native waits: never spin, end on change/exit, and honour their timeout.
$me = [Diagnostics.Process]::GetCurrentProcess()
$clock = [Diagnostics.Stopwatch]::StartNew()
[ThglNative]::WaitWhileUnchanged($me, @($PID), 'fingerprint that cannot match', 50, 10000)
Assert ($clock.ElapsedMilliseconds -ge 45 -and $clock.ElapsedMilliseconds -lt 2000) "Changed fingerprint did not end the wait promptly ($($clock.ElapsedMilliseconds) ms)"
$baseline = WindowFingerprint @(2147483000)   # nonempty when TH.GL itself is running
$clock.Restart()
[ThglNative]::WaitWhileUnchanged($me, @(2147483000), $baseline, 50, 400)
Assert ($clock.ElapsedMilliseconds -ge 380 -and $clock.ElapsedMilliseconds -lt 3000) "Unchanged wait ignored its timeout ($($clock.ElapsedMilliseconds) ms)"
$clock.Restart()
[ThglNative]::WaitWhileUnchanged($me, @(2147483000), $baseline, 50, 0)
Assert ($clock.ElapsedMilliseconds -ge 45 -and $clock.ElapsedMilliseconds -lt 1000) 'Zero-timeout wait spun or blocked'
$exited = Start-Process cmd.exe -ArgumentList '/c', 'exit 0' -WindowStyle Hidden -PassThru
$exited.WaitForExit()
$clock.Restart()
[ThglNative]::WaitWhileUnchanged($exited, @(2147483000), (WindowFingerprint @(2147483000)), 50, 10000)
Assert ($clock.ElapsedMilliseconds -lt 2000) 'Exited application did not end the wait'
$clock.Restart()
Assert (-not [ThglNative]::WaitForVisibleWindow('THGL-' + [Guid]::NewGuid(), 50, 300)) 'Missing window reported present'
Assert ($clock.ElapsedMilliseconds -ge 280 -and $clock.ElapsedMilliseconds -lt 3000) 'Window wait ignored its timeout'
if ($visible.Count) {
    $clock.Restart()
    Assert ([ThglNative]::WaitForVisibleWindow($visible[0].MainWindowTitle, 50, 10000)) 'Present window not found'
    Assert ($clock.ElapsedMilliseconds -lt 2000) 'Present window wait did not return promptly'
}
$before = $me.WorkingSet64
[ThglNative]::TrimMemory(); $me.Refresh()
Assert ($me.WorkingSet64 -lt $before) 'Memory trim did not reduce the working set'
Write-Host "$checks native assertions passed (real Toolhelp/EnumWindows; read-only)."
