# Logic regression tests with inert UI APIs; no real windows or keys are touched.
# Production logic is unchanged; UI namespaces are redirected to inert fixtures.
#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
namespace THGLTest.Automation {
  public static class ControlType {
    public static readonly object Button = "Button", Hyperlink = "Hyperlink", TabItem = "TabItem", Edit = "Edit", Text = "Text";
  }
  public static class InvokePattern { public static readonly object Pattern = "Invoke"; }
  public static class WindowPattern { public static readonly object Pattern = "Window"; }
  public static class SelectionItemPattern { public static readonly object Pattern = "Selection"; }
  public static class ValuePattern { public static readonly object Pattern = "Value"; }
  public enum WindowVisualState { Normal, Minimized }
  public enum TreeScope { Children, Descendants }
  public static class Condition { public static readonly object TrueCondition = new object(); }
  public static class AutomationElement {
    public static object RootElement, FocusedElement, NameProperty, ControlTypeProperty;
    public static object FromHandle(IntPtr h) { return new object(); }
  }
  public class PropertyCondition {
    public string Name;
    public PropertyCondition(object property, string name) { Name = name; }
  }
  public static class Automation {
    public static bool Compare(object a, object b) { return object.ReferenceEquals(a,b); }
  }
}
namespace THGLTest.Forms {
  public static class SendKeys {
    public static int Calls;
    public static Action OnSend;
    public static void SendWait(string value) { Calls++; if (OnSend != null) OnSend(); }
  }
}
public static class ThglNative {
  public static string LastWait; public static int Trims;
  public static void TrimMemory() { Trims++; }
  public static bool WaitForVisibleWindow(string title, int poll, int timeout) { LastWait = "window|" + title + "|" + poll + "|" + timeout; return false; }
  public static void WaitWhileUnchanged(System.Diagnostics.Process app, int[] ids, string fingerprint, int poll, int timeout) { LastWait = "steady|" + poll + "|" + timeout; }
}
public static class ThglForeground {
  public static bool KeepFocus = true;
  public static IntPtr Foreground;
  public static System.Collections.Generic.Dictionary<long, int> Owners = new System.Collections.Generic.Dictionary<long, int>();
  public static System.Collections.Generic.HashSet<long> Destroyed = new System.Collections.Generic.HashSet<long>();
  public static bool SetForegroundWindow(IntPtr h) { Foreground = KeepFocus ? h : IntPtr.Zero; return true; }
  public static IntPtr GetForegroundWindow() { return Foreground; }
  public static bool IsWindow(IntPtr h) { return h != IntPtr.Zero && Owners.ContainsKey(h.ToInt64()) && !Destroyed.Contains(h.ToInt64()); }
  public static System.Collections.Generic.HashSet<long> Iconic = new System.Collections.Generic.HashSet<long>();
  public static System.Collections.Generic.HashSet<long> Tray = new System.Collections.Generic.HashSet<long>();
  public static int Minimizes; public static bool MinimizeWorks = true, FocusWorks = true, MinimizeToTray = false;
  public static bool IsIconic(IntPtr h) { return Iconic.Contains(h.ToInt64()); }
  public static bool IsPutAway(IntPtr h) { return Iconic.Contains(h.ToInt64()) || Tray.Contains(h.ToInt64()); }
  public static void Minimize(IntPtr h) { Minimizes++; if (MinimizeWorks) { (MinimizeToTray ? Tray : Iconic).Add(h.ToInt64()); } }
  public static bool TrySetForegroundWindow(IntPtr h) { if (FocusWorks) { Foreground = h; } return FocusWorks; }
  public static int WindowProcessId(IntPtr h) { int p; return Owners.TryGetValue(h.ToInt64(), out p) && !Destroyed.Contains(h.ToInt64()) ? p : 0; }
}
'@

$repository = Split-Path -Parent $PSScriptRoot
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $repository 'watchdog.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$definitions = $ast.FindAll({param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
}, $true)
foreach ($name in @('CssMarker', 'WaitConsoleAny', 'LogRetry', 'GetAppProcessIds', 'Windows', 'FindDevTools', 'ShowDeveloperTools', 'GetOverlayButtons', 'SendConsoleCommand', 'OpenAndRefresh', 'EnsureView', 'DashboardDone', 'OverlayDone', 'MarkSteady', 'EnsureOverlay', 'DesktopRoute', 'EnsureDesktop', 'RememberWindows', 'RestoreAfterAttach', 'TickCore', 'Tick', 'WaitForNextTick')) {
    $definition = $definitions | Where-Object Name -eq $name
    $body = $definition.Extent.Text.Replace('System.Windows.Automation.', 'THGLTest.Automation.').Replace('System.Windows.Forms.', 'THGLTest.Forms.')
    . ([scriptblock]::Create($body))
}
$realFindControl = [scriptblock]::Create('param($parent, [string]$name, $kind)' + ($definitions | Where-Object Name -eq 'FindControl').Body.Extent.Text.Trim('{}').Replace('System.Windows.Automation.', 'THGLTest.Automation.'))
$checks = 0
function Assert($condition, [string]$message) {
    if (-not $condition) { throw $message }
    $script:checks++
}
function ResetFixture {
    $script:refreshStates = @{}; $script:lastErrors = @{}; $script:appProcessIds = @{}
    $script:appIdentity = $null
    $script:overlayState = $null
    $script:windows = [Collections.Generic.List[object]]::new()
    $script:messages = [Collections.Generic.List[string]]::new()
    $script:ready = @{'dashboard'=$false; 'apps/aion2/overlay'=$true}
    $script:typed = @{}; $script:invokeCount = 0
    $script:hasApp = $true; $script:failDashboard = $false
    $script:keepPromptFocus = $true
    $script:mainRestores = 0
    $script:closeCount = 0; $script:reloadCounts = @{}
    $script:documentTokens = @{}; $script:outputs = @{}
    $script:cssLoaded = $true; $script:reloadCompletes = $true; $script:documentComplete = $true; $script:reloadLost = $false
    $script:echoOnly = $false; $script:closeWorks = $true
    $script:failReloadFocus = $false
    $script:overlayButtons = @('aion2 (overlay)'); $script:controlsVisible = $true
    $script:navigationCount = 0; $script:navigationWorks = $true
    $script:commandPath = $null; $script:nextHandle = 100
    $script:steady = $null; $script:steadyRecheckSeconds = 30
    $script:desktopUrls = @{}; $script:documentUrls = @{}; $script:documentUrlReads = 0
    $script:desktopButtons = @()
    $script:styledMarkers = @{}
    $script:attachContext = $null; $script:mainMinimizes = 0
    [ThglForeground]::Owners.Clear(); [ThglForeground]::Destroyed.Clear(); [ThglForeground]::Foreground = [IntPtr]::Zero
    [ThglForeground]::Iconic.Clear(); [ThglForeground]::Minimizes = 0; [ThglForeground]::MinimizeWorks = $true; [ThglForeground]::FocusWorks = $true
    [ThglForeground]::Tray.Clear(); [ThglForeground]::MinimizeToTray = $false
    $script:fixedFingerprint = $false; $script:appWindowVisible = $true
    $script:getProcessCalls = 0; $script:processTableCalls = 0; $script:rootScans = 0
    $script:app = [pscustomobject]@{
        Id=123; MainWindowHandle=[IntPtr]42; StartTime=[DateTime]'2026-01-01'; HasExited=$false
        SessionId=[Diagnostics.Process]::GetCurrentProcess().SessionId
    }
    $script:windows.Add((NewWindow 'controller' 123 'Controller'))
    $script:main = NewWindow 'main' 123 'The Hidden Gaming Lair'
    $script:main | Add-Member ScriptMethod FindAll {
        param($scope,$condition)
        if ($script:controlsVisible) {
            foreach ($name in $script:overlayButtons) {
                [pscustomobject]@{Current=[pscustomobject]@{Name=$name; ControlType=[THGLTest.Automation.ControlType]::Button}}
            }
            # A matching name on a non-button must never become an executable target.
            [pscustomobject]@{Current=[pscustomobject]@{Name='foreign (overlay)'; ControlType=[THGLTest.Automation.ControlType]::Text}}
        }
    }
    $script:windows.Add($main)
    [THGLTest.Forms.SendKeys]::Calls = 0
    [ThglForeground]::KeepFocus = $true
}
function NewWindow([string]$path, [int]$processId=222, [string]$title='', [string]$className='') {
    if (-not $title) { $title = 'DevTools - app.th.gl/' + $path }
    $window = [pscustomobject]@{Path=$path; Closed=$false; VisualState=[THGLTest.Automation.WindowVisualState]::Normal; Snapshot=[pscustomobject]@{
        Name=$title; ProcessId=$processId; NativeWindowHandle=($script:nextHandle++); ClassName=$className
    }}
    [ThglForeground]::Owners[[long]$window.Snapshot.NativeWindowHandle] = $processId
    $window | Add-Member ScriptProperty Current {
        if ($this.Closed) { throw 'Stale Current access after Close' }
        return $this.Snapshot
    }
    $window | Add-Member ScriptMethod GetCurrentPattern {
        param($pattern)
        $result = [pscustomobject]@{Path=$this.Path; Window=$this; Current=[pscustomobject]@{WindowVisualState=$this.VisualState}}
        $result | Add-Member ScriptMethod SetWindowVisualState {
            param($state)
            if ($this.Path -eq 'main') {
                if ($state -eq [THGLTest.Automation.WindowVisualState]::Minimized) { $script:mainMinimizes++ } else {
                    $script:mainRestores++
                    [void][ThglForeground]::Iconic.Remove([long]$this.Window.Snapshot.NativeWindowHandle)
                }
            }
            $this.Window.VisualState = $state
        }
        $result | Add-Member ScriptMethod Close {
            $script:closeCount++
            if ($script:closeWorks) {
                $script:windows.Remove($this.Window) | Out-Null
                $this.Window.Closed = $true
                [void][ThglForeground]::Destroyed.Add([long]$this.Window.Snapshot.NativeWindowHandle)
            }
        }
        return $result
    }
    return $window
}
function Log([string]$message) { $script:messages.Add($message) }
function Start-Sleep {param($Milliseconds,$Seconds)}
function Get-Process {
    param($Name,$ErrorAction)
    $script:getProcessCalls++
    if ($script:hasApp) {
        # A process from another session must not win Select-Object -First 1.
        [pscustomobject]@{Id=999; SessionId=($script:app.SessionId+1); MainWindowHandle=[IntPtr]55; StartTime=$script:app.StartTime}
        $script:app
    }
}
# Native seams (Toolhelp snapshot, EnumWindows) are replaced by inert fixtures.
function LoadUiAssemblies { }
function AppWindowPresent { return $script:appWindowVisible }
function WindowFingerprint {
    param([int[]]$ProcessIds)
    # Default: always "changed", so ordinary tests exercise full ticks.
    if (-not $script:fixedFingerprint) { return [Guid]::NewGuid().ToString('N') }
    return (@($script:windows | Where-Object { $ProcessIds -contains $_.Snapshot.ProcessId } |
        ForEach-Object { [string]$_.Snapshot.NativeWindowHandle + ':' + $_.Snapshot.Name }) -join "`n")
}
function GetDocumentUrl {
    param($window)
    $script:documentUrlReads++
    return $script:documentUrls[[long]$window.Current.NativeWindowHandle]
}
function NewDesktop([string]$url, [string]$title = 'Wuthering Waves', [int]$processId = 123) {
    $window = NewWindow 'desktop' $processId $title 'THGLAppWindowClass'
    $script:documentUrls[[long]$window.Snapshot.NativeWindowHandle] = $url
    return $window
}
function GetProcessTable {
    param([int]$SessionId)
    $script:processTableCalls++
    if ($SessionId -ne $script:app.SessionId) { throw 'Session filter missing' }
    # Grandchild listed first exercises transitive rather than one-pass matching.
    [pscustomobject]@{ProcessId=333; ParentProcessId=222}
    [pscustomobject]@{ProcessId=222; ParentProcessId=123}
    [pscustomobject]@{ProcessId=999; ParentProcessId=1}
}
function FindControl {
    param($parent, [string]$name, $kind)
    if ($kind -eq [THGLTest.Automation.ControlType]::Text) {
        $outputParent = [pscustomobject]@{Path=$parent.Path}
        $outputParent | Add-Member ScriptMethod FindAll {
            param($scope,$condition)
            foreach ($text in @($script:outputs[$this.Path])) {
                if ($text -eq $condition.Name) { [pscustomobject]@{Current=[pscustomobject]@{Name=$text; ControlType=[THGLTest.Automation.ControlType]::Text}} }
            }
        }
        return (& $script:realFindControl $outputParent $name $kind)
    }
    if ($name -eq 'dashboard' -or ($script:controlsVisible -and ($name -cin $script:overlayButtons -or $name -cin $script:desktopButtons))) {
        if ($parent.Current.Name -ne 'The Hidden Gaming Lair' -or $parent.Current.ProcessId -ne $app.Id) { return $null }
        if ($name -eq 'dashboard' -and $script:failDashboard) { return $null }
        $path = if ($name -eq 'dashboard') { 'dashboard' }
            elseif ($name -cin $script:desktopButtons) { 'apps/' + $name }
            else { 'apps/' + $name.Substring(0, $name.Length - 10) + '/overlay' }
        if (-not $script:ready.ContainsKey($path)) { $script:ready[$path] = $true }
        $button = [pscustomobject]@{Path=$path}
        $button | Add-Member ScriptMethod GetCurrentPattern {param($pattern); return $this}
        $button | Add-Member ScriptMethod Invoke {
            $script:invokeCount++
            $script:windows.Add((NewWindow $this.Path))
        }
        return $button
    }
    if ($name -in @('Settings', 'Developer Tools')) {
        $button = [pscustomobject]@{}
        $button | Add-Member ScriptMethod GetCurrentPattern {param($pattern); return $this}
        $button | Add-Member ScriptMethod Invoke {
            $script:navigationCount++
            if ($script:navigationWorks) { $script:controlsVisible = $true }
        }
        return $button
    }
    if (-not $script:ready[$parent.Path]) { return $null }
    if ($name -eq 'Console') {
        $tab = [pscustomobject]@{}
        $tab | Add-Member ScriptMethod GetCurrentPattern {param($pattern); return $this}
        $tab | Add-Member ScriptMethod Select {}
        return $tab
    }
    if ($name -eq 'Console prompt') {
        $prompt = [pscustomobject]@{Path=$parent.Path}
        $prompt | Add-Member ScriptMethod GetCurrentPattern {param($pattern); return $this}
        $prompt | Add-Member ScriptMethod SetValue {param($value); $script:typed[$this.Path] = $value; $script:commandPath = $this.Path}
        $prompt | Add-Member ScriptMethod SetFocus {
            [THGLTest.Automation.AutomationElement]::FocusedElement = if ($script:keepPromptFocus -and
                -not ($script:failReloadFocus -and $script:typed[$this.Path] -eq 'location.reload()')) { $this } else { [pscustomobject]@{} }
        }
        return $prompt
    }
    throw "Unexpected lookup: $name"
}
function InvokeFixtureCommand {
    $path = $script:commandPath
    $command = $script:typed[$path]
    if ($command -match ("^window\.__thglCleanLayoutDocument='([a-f0-9]+)';console\.info\(document\.readyState==='complete'&&" +
        "getComputedStyle\(document\.documentElement\)\.getPropertyValue\('--thgl-clean-layout'\)\.trim\(\)==='(\d+)'\?" +
        "'(THGL_STYLED_[a-f0-9]+)':'(THGL_ARM_[a-f0-9]+)'\)$")) {
        if ($Matches[2] -ne $script:cssFileMarker) { throw "Arm command checks marker $($Matches[2]), CSS file has $($script:cssFileMarker)" }
        $script:documentTokens[$path] = $Matches[1]
        # Inert browser simulation: the current document reports styled only when complete and current.
        $styledNow = $script:documentComplete -and $script:styledMarkers[$path] -eq $Matches[2]
        $answer = if ($styledNow) { $Matches[3] } else { $Matches[4] }
        $script:outputs[$path] = @($(if ($script:echoOnly) { "'" + $answer + "'" } else { $answer }))
    } elseif ($command -eq 'location.reload()') {
        # A lost Enter or a blocked navigation leaves the old document in place.
        if ($script:reloadLost) { return }
        $script:reloadCounts[$path] = 1 + $script:reloadCounts[$path]
        if ($script:reloadCompletes) { $script:documentTokens.Remove($path); $script:outputs.Remove($path) }
    } elseif ($command -match "console\.info\('(THGL_CSS_[a-f0-9]+)'\)") {
        $token = $Matches[1]
        # Inert browser simulation: production command must contain every proof guard.
        if ($command -notmatch "document\.readyState==='complete'" -or
            $command -notmatch "const old=window\.__thglCleanLayoutDocument==='[a-f0-9]+'" -or
            $command -notmatch "document\.readyState==='complete'&&!old" -or
            $command -notmatch ("getPropertyValue\('--thgl-clean-layout'\)\.trim\(\)==='" + $script:cssFileMarker + "'")) { throw 'Missing current-CSS/new-document proof guard' }
        $newDocument = $script:documentComplete -and -not $script:documentTokens.ContainsKey($path)
        if ($script:cssLoaded -and $newDocument) {
            $script:outputs[$path] = @($(if ($script:echoOnly) { "'" + $token + "'" } else { $token }))
        } elseif ($newDocument -and $command -match "if\(ready\)console\.info\('(THGL_NOCSS_[a-f0-9]+)'\)") {
            # Probe timed out on a complete new document: the marker is genuinely absent.
            $script:outputs[$path] = @($(if ($script:echoOnly) { "'" + $Matches[1] + "'" } else { $Matches[1] }))
        } elseif ($script:documentTokens.ContainsKey($path) -and $command -match "else if\(old\)console\.info\('(THGL_OLD_[a-f0-9]+)'\)") {
            # Probe timed out while the armed (old) document is still loaded: the reload never happened.
            $script:outputs[$path] = @($(if ($script:echoOnly) { "'" + $Matches[1] + "'" } else { $Matches[1] }))
        }
    } else { throw "Unexpected fixture Console command: $command" }
}
# The readiness marker in the shipped CSS and the value the watchdog requires must be the same version.
$cssFileMarker = if ((Get-Content -LiteralPath (Join-Path $repository 'clean-layout.css') -Raw) -match '--thgl-clean-layout:\s*(\d+)\s*;') { $Matches[1] } else { throw 'CSS marker missing' }
[THGLTest.Forms.SendKeys]::OnSend = { InvokeFixtureCommand }
$rootElement = [pscustomobject]@{}
$rootElement | Add-Member ScriptMethod FindAll {param($scope,$condition); $script:rootScans++; return $script:windows.ToArray()}
[THGLTest.Automation.AutomationElement]::RootElement = $rootElement

# 1. Retry a failed refresh on the existing window; do not repeatedly reload.
ResetFixture
Tick
Assert (-not $refreshStates['dashboard'].Ready) 'Transient Console failure must stay pending'
Assert ($invokeCount -eq 1 -and [THGLTest.Forms.SendKeys]::Calls -eq 0) 'First attempt did not fail safely'
Tick
Assert ($invokeCount -eq 1) 'Backoff did not suppress an immediate retry'
$ready['dashboard'] = $true
$refreshStates['dashboard'].NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['dashboard'].Ready) 'Refresh did not recover on the already-open window'
Assert ($invokeCount -eq 1 -and $reloadCounts['dashboard'] -eq 1 -and $closeCount -eq 1) 'Recovery reopened a window, missed reload, or did not close'
Tick
Assert ($reloadCounts['dashboard'] -eq 1 -and $invokeCount -eq 1) 'Intentionally closed view reopened'

# 2. Restrict both process ancestry and the title path boundary.
ResetFixture
$script:appProcessIds = GetAppProcessIds $app
$windows.Add((NewWindow 'dashboard' 999))
$windows.Add((NewWindow 'dashboard' 222 'DevTools - app.th.gl/dashboard-lookalike'))
$windows.Add((NewWindow 'dashboard' 333))
$found = FindDevTools 'dashboard'
Assert ($found.Current.ProcessId -eq 333) 'Foreign process or path suffix was accepted'
Assert ($appProcessIds.ContainsKey(333) -and -not $appProcessIds.ContainsKey(999)) 'Process ancestry is incorrect'

# Dashboard navigation changes the DevTools title without changing the view.
foreach ($title in @(
    'DevTools - app.th.gl/dashboard',
    'DevTools - app.th.gl/dashboard/',
    'DevTools - app.th.gl/dashboard?test=1',
    'DevTools - app.th.gl/dashboard#test',
    'DevTools - app.th.gl/dashboard - TH.GL',
    'DevTools - app.th.gl/dashboard/settings',
    'DevTools - app.th.gl/dashboard/games/aion2',
    'DevTools - app.th.gl/dashboard/games/aion2?test=1#map'
)) {
    ResetFixture
    $script:appProcessIds = GetAppProcessIds $app
    $windows.Add((NewWindow 'dashboard' 222 $title))
    Assert ($null -ne (FindDevTools 'dashboard')) "Dashboard title not recognized: $title"
}
foreach ($title in @(
    'DevTools - app.th.gl/apps/aion2/overlay-lookalike',
    'DevTools - app.th.gl/apps/aion2/overlay/settings'
)) {
    ResetFixture
    $script:appProcessIds = GetAppProcessIds $app
    $windows.Add((NewWindow 'overlay' 222 $title))
    Assert ($null -eq (FindDevTools 'apps/aion2/overlay')) "Unexpected overlay route accepted: $title"
}

# 3. Explicit auto-close includes an already-open DevTools window.
ResetFixture
$ready['dashboard'] = $true
$windows.Add((NewWindow 'dashboard' 222 'DevTools - app.th.gl/dashboard/games/aion2'))
Tick
Assert ($invokeCount -eq 0 -and $reloadCounts['dashboard'] -eq 1 -and $closeCount -eq 1) 'Existing DevTools was reopened or not processed'
Assert ($appIdentity.StartsWith('123:')) 'Another session was selected'
Assert ($mainRestores -eq 0) 'Dashboard was restored despite existing DevTools'

# 4. A dashboard error must not starve the overlay.
ResetFixture
$failDashboard = $true
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
Assert (-not $refreshStates['dashboard'].Ready) 'Dashboard failure was lost'
Assert ($refreshStates['apps/aion2/overlay'].Ready) 'Dashboard failure blocked overlay'

# 5. Loss of foreground focus must prevent Enter from being sent.
ResetFixture
$ready['dashboard'] = $true
[ThglForeground]::KeepFocus = $false
Tick
Assert (-not $refreshStates['dashboard'].Ready) 'Focus failure was marked successful'
Assert ([THGLTest.Forms.SendKeys]::Calls -eq 0) 'Enter was sent without foreground focus'

# Foreground alone is insufficient when a different control retains keyboard focus.
ResetFixture
$ready['dashboard'] = $true
$keepPromptFocus = $false
Tick
Assert (-not $refreshStates['dashboard'].Ready) 'Prompt focus loss was marked successful'
Assert ([THGLTest.Forms.SendKeys]::Calls -eq 0) 'Enter was sent to a different focused control'

# 6. Missing/restarted application invalidates previous state.
$hasApp = $false
Tick
Assert ($refreshStates.Count -eq 0 -and $appProcessIds.Count -eq 0) 'Exited application retained state'
$hasApp = $true
$windows.Clear()
$windows.Add($main)
$app.StartTime = $app.StartTime.AddMinutes(1)
$ready['dashboard'] = $true
$keepPromptFocus = $true
[ThglForeground]::KeepFocus = $true
Tick
Assert ($refreshStates['dashboard'].Ready) 'Restarted application did not attach'
Assert ($mainRestores -gt 0) 'Dashboard was not restored before opening missing DevTools'

# A same-title window outside the app must not replace a missing dashboard.
ResetFixture
$windows.Remove($main) | Out-Null
$windows.Add((NewWindow 'main' 999 'The Hidden Gaming Lair'))
Tick
Assert ($invokeCount -eq 0 -and [THGLTest.Forms.SendKeys]::Calls -eq 0) 'Controller or foreign dashboard was used'

# CSS acknowledgement is required; the first reload is not replayed on retry.
ResetFixture
$ready['dashboard'] = $true
$cssLoaded = $false
Tick
Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 0) 'Missing CSS acknowledgement closed DevTools'
$cssLoaded = $true
$refreshStates['dashboard'].NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['dashboard'].Ready -and $reloadCounts['dashboard'] -eq 1 -and $closeCount -eq 1) 'CSS readiness retry repeated reload or failed to close'

# A loaded new document without the marker names the cause (e.g. an upstream stylesheet move).
ResetFixture
$ready['dashboard'] = $true
$cssLoaded = $false
Tick
Assert (@($messages | Where-Object { $_ -like 'Retrying: dashboard: Override CSS not active*install.ps1*' }).Count -eq 1) 'Missing override CSS was not diagnosed'
Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 0) 'Diagnosed missing CSS closed DevTools'
# A document that never finished loading is not misdiagnosed as a missing override.
ResetFixture
$ready['dashboard'] = $true
$documentComplete = $false
Tick
Assert (@($messages | Where-Object { $_ -like '*Override CSS not active*' }).Count -eq 0) 'Incomplete document misdiagnosed as missing CSS'

# A setup/focus failure before reload dispatch must remain recoverable.
ResetFixture
$ready['dashboard'] = $true
$failReloadFocus = $true
Tick
Assert (-not $refreshStates['dashboard'].ReloadRequested -and -not $reloadCounts['dashboard']) 'Reload was recorded before guarded dispatch'
$failReloadFocus = $false
$refreshStates['dashboard'].NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['dashboard'].Ready -and $reloadCounts['dashboard'] -eq 1) 'Reload setup failure could not recover'

# The old document, incomplete loading, and quoted command echoes cannot prove readiness.
foreach ($failure in @('old-document', 'loading', 'echo')) {
    ResetFixture
    $ready['dashboard'] = $true
    if ($failure -eq 'old-document') { $reloadCompletes = $false }
    if ($failure -eq 'loading') { $documentComplete = $false }
    if ($failure -eq 'echo') { $echoOnly = $true }
    Tick
    Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 0) "Unproven readiness accepted: $failure"
}

# A close that did not remove the actual window is not reported complete.
ResetFixture
$ready['dashboard'] = $true
$closeWorks = $false
Tick
Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 1) 'Failed close was marked complete'
$windows.Remove((FindDevTools 'dashboard')) | Out-Null
Tick
Assert ($refreshStates['dashboard'].Ready -and $invokeCount -eq 1) 'Ambiguous close was replayed instead of reconciled'

# Completed state belongs to the view HWND, not the temporary DevTools HWND.
ResetFixture
$ready['dashboard'] = $true
$overlay = NewWindow 'overlay' 222 'THGL Overlay'
$windows.Add($overlay)
Tick
Assert ($refreshStates['apps/aion2/overlay'].Ready -and $closeCount -eq 2) 'Both views were not closed after confirmation'
Tick
Assert ($invokeCount -eq 2) 'Closed overlay DevTools reopened every tick'
$windows.Remove($overlay) | Out-Null
$overlay = NewWindow 'overlay' 222 'THGL Overlay'
$windows.Add($overlay)
Tick
Assert ($reloadCounts['apps/aion2/overlay'] -eq 2 -and $reloadCounts['dashboard'] -eq 1) 'Recreated overlay did not invalidate only its own completed state'
$windows.Remove($overlay) | Out-Null
Tick
Assert ($refreshStates.ContainsKey('apps/aion2/overlay')) 'Hidden overlay lost completed state'
$windows.Add($overlay)
Tick
Assert ($reloadCounts['apps/aion2/overlay'] -eq 2) 'Same overlay HWND reloaded after hide/show'
$main.Current.NativeWindowHandle++
Tick
Assert ($reloadCounts['dashboard'] -eq 2) 'Recreated dashboard retained completed state'
$app.StartTime = $app.StartTime.AddMinutes(1)
Tick
Assert ($reloadCounts['dashboard'] -eq 3) 'App restart retained intentional-close state'

# Discover the active game from actual production control enumeration, not a game list.
foreach ($slug in @('loftia', 'aion2', 'new-game-42', ('a' * 64))) {
    ResetFixture
    $overlayButtons = @("$slug (overlay)")
    $windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
    Tick
    $path = "apps/$slug/overlay"
    Assert ($refreshStates[$path].Ready -and $reloadCounts[$path] -eq 1) "Active game not discovered: $slug"
    Assert (@(GetOverlayButtons $main).Count -eq 1) 'Non-button name became a target'
}

# Invalid names cannot become a route, URL, command, or extra path segment.
foreach ($name in @('../loftia (overlay)', 'a/b (overlay)', 'https://evil.test (overlay)',
    'Loftia (overlay)', 'loftia (overlay) extra', 'loftia (overlay)/', 'a--b (overlay)',
    '-loftia (overlay)', 'loftia- (overlay)', 'loftia (desktop)', 'x";evil (overlay)',
    (('a' * 65) + ' (overlay)'))) {
    ResetFixture
    $overlayButtons = @($name)
    $windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
    Tick
    Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' }).Count -eq 0) "Invalid game name accepted: $name"
}

# Multiple valid buttons or owned windows have no safe game/window association.
ResetFixture
$overlayButtons = @('loftia (overlay)', 'aion2 (overlay)')
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' }).Count -eq 0) 'Multiple game buttons guessed a game'
ResetFixture
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
$windows.Add((NewWindow 'overlay' 333 'Loftia Interactive Map - The Hidden Gaming Lair'))
Tick
Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' }).Count -eq 0) 'Multiple overlay windows guessed ownership'
ResetFixture
$windows.Add((NewWindow 'overlay' 999 'THGL Overlay'))
Tick
Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' }).Count -eq 0) 'Foreign overlay process became active'

# A previously open game's DevTools cannot alias the newly discovered game.
ResetFixture
$overlayButtons = @('loftia (overlay)')
$stale = NewWindow 'apps/aion2/overlay'
$windows.Add($stale)
$overlay = NewWindow 'overlay' 222 'Loftia Interactive Map - The Hidden Gaming Lair'
$windows.Add($overlay)
Tick
Assert ($refreshStates['apps/loftia/overlay'].Ready -and -not $stale.Closed) 'Different game DevTools was reused or closed'
$overlayButtons = @('new-game (overlay)')
Tick
Assert ($reloadCounts['apps/new-game/overlay'] -eq 1 -and -not $refreshStates.ContainsKey('apps/loftia/overlay')) 'Same-HWND game change reused prior proof'
$overlayButtons = @('loftia (overlay)')
Tick
Assert ($reloadCounts['apps/loftia/overlay'] -eq 2) 'Returning game reused stale same-HWND proof'

# Going Home or hiding the completed overlay must not force Settings every tick.
$controlsVisible = $false
$beforeNavigation = $navigationCount
Tick
$windows.Remove($overlay) | Out-Null
Tick
$windows.Add($overlay)
Tick
Assert ($navigationCount -eq $beforeNavigation -and $reloadCounts['apps/loftia/overlay'] -eq 2) 'Home/F6 forced navigation or repeated reload'
$windows.Remove($overlay) | Out-Null
$overlay = NewWindow 'overlay' 222 'THGL Overlay'
$windows.Add($overlay)
Tick
Assert ($navigationCount -eq $beforeNavigation + 1 -and $reloadCounts['apps/loftia/overlay'] -eq 3) 'New overlay did not discover controls through Developer Tools'

# Failed discovery retries are bounded; an unknown overlay does not steal Settings every tick.
ResetFixture
$ready['dashboard'] = $true
$controlsVisible = $false
$navigationWorks = $false
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
$beforeNavigation = $navigationCount
Tick
Assert ($beforeNavigation -gt 0 -and $navigationCount -eq $beforeNavigation) 'Overlay discovery ignored its retry delay'
$navigationWorks = $true
$overlayState.NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['apps/aion2/overlay'].Ready) 'Overlay discovery did not recover after navigation became available'

# 10. Steady state: confirmed views with unchanged windows skip all expensive discovery.
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
$overlay = NewWindow 'overlay' 222 'THGL Overlay'
$windows.Add($overlay)
Tick
Assert ($null -ne $steady) 'Confirmed dashboard and overlay did not enter steady state'
$cost = @($getProcessCalls, $processTableCalls, $rootScans, $navigationCount, $invokeCount)
for ($index = 0; $index -lt 5; $index++) { Tick }
Assert ((@($getProcessCalls, $processTableCalls, $rootScans, $navigationCount, $invokeCount) -join ',') -eq ($cost -join ',')) 'Steady state repeated process or UI discovery'
# A recreated overlay window changes the fingerprint and is handled on the next tick.
$windows.Remove($overlay) | Out-Null
$overlay = NewWindow 'overlay' 222 'THGL Overlay'
$windows.Add($overlay)
Tick
Assert ($reloadCounts['apps/aion2/overlay'] -eq 2) 'Recreated overlay was ignored in steady state'
# Hiding the overlay wakes a full tick but keeps its completed proof.
$windows.Remove($overlay) | Out-Null
Tick
$windows.Add($overlay)
Tick
Assert ($reloadCounts['apps/aion2/overlay'] -eq 2 -and $null -ne $steady) 'Hide/show in steady state reloaded or lost steady state'
# A title change (e.g. map window for another game) wakes a full tick.
$before = $rootScans
$overlay.Snapshot.Name = 'Loftia Interactive Map - The Hidden Gaming Lair'
Tick
Assert ($rootScans -gt $before) 'Window title change did not wake a full tick'
# The periodic recheck still runs (same-HWND game change discovered through Settings).
$overlay.Snapshot.Name = 'THGL Overlay'
Tick
$steady.Until = [DateTime]::MinValue
$overlayButtons = @('new-game (overlay)')
Tick
Assert ($reloadCounts['apps/new-game/overlay'] -eq 1) 'Periodic steady recheck did not discover a same-HWND game change'
# An exited application is detected without waiting for the recheck interval.
$app.HasExited = $true
$hasApp = $false
Tick
Assert ($refreshStates.Count -eq 0 -and $null -eq $steady) 'Exited application was hidden by steady state'

# Pending work never enters steady state.
foreach ($pending in @('dashboard-retry', 'overlay-retry', 'ambiguous')) {
    ResetFixture
    $fixedFingerprint = $true
    $ready['dashboard'] = $pending -ne 'dashboard-retry'
    if ($pending -eq 'overlay-retry') { $ready['apps/aion2/overlay'] = $false }
    if ($pending -eq 'ambiguous') { $overlayButtons = @('loftia (overlay)', 'aion2 (overlay)') }
    $windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
    Tick
    Assert ($null -eq $steady) "Pending work entered steady state: $pending"
}
# A hidden/minimized-to-tray dashboard is waited for cheaply until a window appears.
ResetFixture
$fixedFingerprint = $true
$windows.Remove($main) | Out-Null
Tick
Assert ($null -ne $steady) 'Missing dashboard window was polled with full discovery'
$before = $processTableCalls
Tick
Assert ($processTableCalls -eq $before) 'Waiting for the dashboard repeated process discovery'
$ready['dashboard'] = $true
$windows.Add($main)
Tick
Assert ($refreshStates['dashboard'].Ready) 'Dashboard reappearance was not handled'

# 11. Idle: without a TH.GL window, no process enumeration happens at all.
ResetFixture
$hasApp = $false
$appWindowVisible = $false
Tick; Tick
Assert ($getProcessCalls -eq 0 -and $processTableCalls -eq 0 -and $rootScans -eq 0) 'Idle watchdog enumerated processes without a TH.GL window'
$hasApp = $true
$appWindowVisible = $true
$ready['dashboard'] = $true
Tick
Assert ($refreshStates['dashboard'].Ready) 'Watchdog did not attach once TH.GL appeared'
# Once the app is known, losing the visible window must not reset its completed proof.
$appWindowVisible = $false
Tick
Assert ($refreshStates['dashboard'].Ready -and $reloadCounts['dashboard'] -eq 1) 'Known app was reset by the idle gate'

# 12. Waiting: steady and idle waits are native; pending work keeps the short loop.
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
Tick
# Production steady state holds a real Process object; the fixture app is a stand-in.
$steady.App = [Diagnostics.Process]::GetCurrentProcess()
[ThglNative]::LastWait = $null
WaitForNextTick
$parts = ([string][ThglNative]::LastWait).Split('|')
Assert ($parts[0] -eq 'steady' -and [int]$parts[1] -eq 1000 -and [int]$parts[2] -gt 0 -and [int]$parts[2] -le 30000) "Steady wait not native/bounded: $([ThglNative]::LastWait)"
$steady.Until = (Get-Date).AddMinutes(-5)
[ThglNative]::LastWait = $null
WaitForNextTick
Assert ([ThglNative]::LastWait -eq 'steady|1000|0') 'Expired steady wait did not return immediately'
ResetFixture
$hasApp = $false; $appWindowVisible = $false
Tick
[ThglNative]::LastWait = $null; $trims = [ThglNative]::Trims
WaitForNextTick
Assert ([ThglNative]::LastWait -eq 'window|The Hidden Gaming Lair|1000|60000' -and [ThglNative]::Trims -eq $trims + 1) 'Idle wait not native or memory not trimmed'
ResetFixture
Tick   # dashboard pending: not steady, app known
[ThglNative]::LastWait = $null
WaitForNextTick
Assert ([string]::IsNullOrEmpty([ThglNative]::LastWait)) 'Pending work used a long native wait'

# 13. Desktop mode: the map window's own URL names the game; no game list or title guessing.
ResetFixture
$ready['dashboard'] = $true
$desktopButtons = @('wuthering-waves')
$overlayButtons = @()
$desktop = NewDesktop 'https://app.th.gl/apps/wuthering-waves'
$windows.Add($desktop)
Tick
Assert ($refreshStates['apps/wuthering-waves'].Ready -and $reloadCounts['apps/wuthering-waves'] -eq 1) 'Desktop window was not refreshed'
Assert ($refreshStates['apps/wuthering-waves'].ViewHandle -eq $desktop.Snapshot.NativeWindowHandle) 'Desktop proof not bound to its window'
Assert ($closeCount -eq 2) 'Desktop DevTools not closed'
$reads = $documentUrlReads
Tick
Assert ($reloadCounts['apps/wuthering-waves'] -eq 1 -and $documentUrlReads -eq $reads) 'Confirmed desktop reloaded or URL re-read for an unchanged window'
# Steady once the desktop view is confirmed.
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
$desktopButtons = @('wuthering-waves')
$windows.Add((NewDesktop 'https://app.th.gl/apps/wuthering-waves'))
Tick
Assert ($null -ne $steady) 'Confirmed desktop view did not enter steady state'
# A pending desktop view keeps the short loop.
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
$desktopButtons = @('wuthering-waves')
$ready['apps/wuthering-waves'] = $false
$windows.Add((NewDesktop 'https://app.th.gl/apps/wuthering-waves'))
Tick
Assert ($null -eq $steady -and -not $refreshStates['apps/wuthering-waves'].Ready) 'Pending desktop view entered steady state'

# Both mode: overlay and desktop are separate views of the same game.
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
$overlayButtons = @('wuthering-waves (overlay)')
$desktopButtons = @('wuthering-waves')
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
$windows.Add((NewDesktop 'https://app.th.gl/apps/wuthering-waves'))
Tick
Assert ($refreshStates['apps/wuthering-waves/overlay'].Ready -and $refreshStates['apps/wuthering-waves'].Ready) 'Both mode did not refresh overlay and desktop'
Assert ($null -ne $steady) 'Both mode did not enter steady state'

# An overlay window using the same class is not mistaken for a desktop view.
ResetFixture
$ready['dashboard'] = $true
$overlayButtons = @('aion2 (overlay)')
$windows.Add((NewDesktop 'https://app.th.gl/apps/aion2/overlay' 'THGL Overlay' 222))
Tick
Assert ($refreshStates['apps/aion2/overlay'].Ready -and -not $refreshStates.ContainsKey('apps/aion2')) 'Overlay URL became a desktop view'

# Untrusted or malformed URLs never become a route, button name, or command.
foreach ($url in @('https://evil.test/apps/loftia', 'http://app.th.gl/apps/loftia', 'https://app.th.gl.evil.test/apps/loftia',
    'https://app.th.gl/apps/../dashboard', 'https://app.th.gl/apps/Loftia', 'https://app.th.gl/apps/loftia/extra',
    'https://app.th.gl/apps/a--b', 'https://app.th.gl/apps/-loftia', 'https://app.th.gl/dashboard', 'https://app.th.gl/apps/',
    ('https://app.th.gl/apps/' + ('a' * 65)), "https://app.th.gl/apps/x';evil", '')) {
    ResetFixture
    $ready['dashboard'] = $true
    $desktopButtons = @('loftia', 'dashboard', 'a--b', ('a' * 65))
    $windows.Add((NewDesktop $url))
    Tick
    Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' }).Count -eq 0) "Invalid desktop URL accepted: $url"
}
foreach ($url in @('https://app.th.gl/apps/loftia/', 'https://app.th.gl/apps/loftia?map=world', 'https://app.th.gl/apps/new-game-42#x')) {
    ResetFixture
    $ready['dashboard'] = $true
    $desktopButtons = @('loftia', 'new-game-42')
    $windows.Add((NewDesktop $url))
    Tick
    Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' -and $refreshStates[$_].Ready }).Count -eq 1) "Valid desktop URL rejected: $url"
}

# Only THGLApp's own map-class windows are inspected.
ResetFixture
$ready['dashboard'] = $true
$desktopButtons = @('loftia')
$windows.Add((NewDesktop 'https://app.th.gl/apps/loftia' 'Loftia' 999))
$plain = NewWindow 'other' 123 'Loftia'
$documentUrls[[long]$plain.Snapshot.NativeWindowHandle] = 'https://app.th.gl/apps/loftia'
$windows.Add($plain)
Tick
Assert (-not $refreshStates.ContainsKey('apps/loftia')) 'Foreign process or non-map window became a desktop view'

# An unreadable URL (page still loading) is retried, not cached as "not a desktop".
ResetFixture
$ready['dashboard'] = $true
$fixedFingerprint = $true
$desktopButtons = @('loftia')
$desktop = NewDesktop $null 'Loftia'
$windows.Add($desktop)
Tick
Assert ($null -eq $steady) 'Unreadable desktop URL entered steady state'
$documentUrls[[long]$desktop.Snapshot.NativeWindowHandle] = 'https://app.th.gl/apps/loftia'
Tick
Assert ($refreshStates['apps/loftia'].Ready) 'Desktop URL was not retried after loading'

# Switching games in the same desktop window (title changes) drops the previous proof.
ResetFixture
$ready['dashboard'] = $true
$desktopButtons = @('loftia', 'aion2')
$desktop = NewDesktop 'https://app.th.gl/apps/loftia' 'Loftia'
$windows.Add($desktop)
Tick
$desktop.Snapshot.Name = 'Aion 2'
$documentUrls[[long]$desktop.Snapshot.NativeWindowHandle] = 'https://app.th.gl/apps/aion2'
Tick
Assert ($refreshStates['apps/aion2'].Ready -and -not $refreshStates.ContainsKey('apps/loftia')) 'Desktop game switch reused or kept prior proof'

# Two desktop map windows: ambiguous, no guess; the dashboard and overlay still work.
ResetFixture
$ready['dashboard'] = $true
$desktopButtons = @('loftia', 'aion2')
$windows.Add((NewDesktop 'https://app.th.gl/apps/loftia' 'Loftia'))
$windows.Add((NewDesktop 'https://app.th.gl/apps/aion2' 'Aion 2'))
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
Assert (@($refreshStates.Keys | Where-Object { $_ -like 'apps/*' -and $_ -notlike 'apps/*/overlay' }).Count -eq 0) 'Multiple desktop windows guessed a game'
Assert ($refreshStates['apps/aion2/overlay'].Ready -and $refreshStates['dashboard'].Ready) 'Desktop ambiguity blocked other views'

# 14. A view whose current page already has this CSS version is confirmed without a reload.
Assert ((CssMarker) -eq $cssFileMarker) "Watchdog marker $(CssMarker) differs from clean-layout.css marker $cssFileMarker"
Assert ([int]$cssFileMarker -ge 3) 'CSS marker was not bumped after the desktop rule was added'
ResetFixture
$ready['dashboard'] = $true
$styledMarkers['dashboard'] = $cssFileMarker
Tick
Assert ($refreshStates['dashboard'].Ready -and $refreshStates['dashboard'].CssConfirmed) 'Styled view was not confirmed'
Assert (-not $reloadCounts['dashboard'] -and $closeCount -eq 1) 'Styled view was reloaded or DevTools left open'
Assert (@($messages | Where-Object { $_ -eq 'CSS already active; closed DevTools dashboard' }).Count -eq 1) 'Styled skip was not logged'
Tick
Assert (-not $reloadCounts['dashboard'] -and $closeCount -eq 1) 'Confirmed styled view was reopened'
# A page carrying an older CSS version (rules changed since it loaded) is reloaded.
ResetFixture
$ready['dashboard'] = $true
$styledMarkers['dashboard'] = [string]([int]$cssFileMarker - 1)
Tick
Assert ($reloadCounts['dashboard'] -eq 1 -and $refreshStates['dashboard'].Ready) 'Stale CSS version was accepted without reload'
# A page that has not finished loading is never reported styled.
ResetFixture
$ready['dashboard'] = $true
$styledMarkers['dashboard'] = $cssFileMarker
$documentComplete = $false
Tick
Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 0) 'Loading page was accepted as styled'
# A quoted command echo cannot prove styling.
ResetFixture
$ready['dashboard'] = $true
$styledMarkers['dashboard'] = $cssFileMarker
$echoOnly = $true
Tick
Assert (-not $refreshStates['dashboard'].Ready -and $closeCount -eq 0 -and -not $reloadCounts['dashboard']) 'Echoed styled token was accepted'
# Recreated desktop window keeps its page: no reload; unstyled overlay still reloads.
ResetFixture
$ready['dashboard'] = $true
$desktopButtons = @('wuthering-waves')
$overlayButtons = @('wuthering-waves (overlay)')
$styledMarkers['apps/wuthering-waves'] = $cssFileMarker
$windows.Add((NewDesktop 'https://app.th.gl/apps/wuthering-waves'))
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
Assert ($refreshStates['apps/wuthering-waves'].Ready -and -not $reloadCounts['apps/wuthering-waves']) 'Styled desktop view was reloaded'
Assert ($refreshStates['apps/wuthering-waves/overlay'].Ready -and $reloadCounts['apps/wuthering-waves/overlay'] -eq 1) 'Unstyled overlay was not reloaded'

# 15. After attaching, the dashboard is hidden unless the user was working in TH.GL, and the game gets focus back.
function NewGame {
    $game = [IntPtr]9000
    [ThglForeground]::Owners[9000] = 555
    [ThglForeground]::Foreground = $game
    return $game
}
function MainHidden { return [ThglForeground]::IsIconic([IntPtr]$main.Snapshot.NativeWindowHandle) }
# Minimized dashboard + game in front.
ResetFixture
$ready['dashboard'] = $true
[void][ThglForeground]::Iconic.Add([long]$main.Snapshot.NativeWindowHandle)
$game = NewGame
Tick
Assert ($refreshStates['dashboard'].Ready -and $mainRestores -gt 0) 'Fixture did not attach through the dashboard'
Assert ((MainHidden) -and [ThglForeground]::Foreground -eq $game) 'Dashboard not hidden or game focus not returned'
Assert (@($messages | Where-Object { $_ -eq 'After attach: dashboard hidden; focus returned' }).Count -eq 1) 'Restore outcome not logged'
Assert ($null -eq $attachContext) 'Attach context leaked past the tick'
# Visible dashboard behind the game (or restored by TH.GL itself): also hidden, focus returned.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
Tick
Assert ((MainHidden) -and [ThglForeground]::Foreground -eq $game) 'Visible background dashboard was not hidden'
# The user switched to another app during the attach: their app keeps focus; TH.GL is still hidden.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
$script:switchAway = $true
[THGLTest.Forms.SendKeys]::OnSend = { InvokeFixtureCommand; if ($script:switchAway) { [ThglForeground]::Owners[9100] = 556; [ThglForeground]::Foreground = [IntPtr]9100 } }
Tick
[THGLTest.Forms.SendKeys]::OnSend = { InvokeFixtureCommand }
$script:switchAway = $false
Assert ([ThglForeground]::Foreground -eq [IntPtr]9100 -and (MainHidden)) 'Focus taken from the user app, or dashboard left visible'
Assert (@($messages | Where-Object { $_ -eq 'After attach: dashboard hidden; focus kept on another app' }).Count -eq 1) 'Kept focus not logged'
# A previous window that no longer exists is not targeted.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
[void][ThglForeground]::Destroyed.Add(9000)
Tick
Assert ([ThglForeground]::Foreground -ne $game) 'Destroyed window was targeted'
# The dashboard in front (raised by TH.GL itself, or used to switch modes) is still put back after attaching.
ResetFixture
$ready['dashboard'] = $true
[ThglForeground]::Foreground = [IntPtr]$main.Snapshot.NativeWindowHandle
Tick
Assert ((MainHidden) -and [ThglForeground]::Minimizes -eq 1) 'Dashboard in front was left visible'
Assert (@($messages | Where-Object { $_ -eq 'After attach: dashboard hidden' }).Count -eq 1) 'Hidden front dashboard not logged'
# Another TH.GL window in front (the in-game overlay, the desktop map) is not "working in the dashboard": hide it.
foreach ($caption in @('THGL Overlay', 'Overworld - Wuthering Waves Interactive Map - The Hidden Gaming Lair')) {
    ResetFixture
    $ready['dashboard'] = $true
    $view = NewWindow 'other-view' 222 $caption
    [ThglForeground]::Foreground = [IntPtr]$view.Snapshot.NativeWindowHandle
    $script:appProcessIds = GetAppProcessIds $app
    Tick
    Assert ((MainHidden) -and [ThglForeground]::Foreground -eq [IntPtr]$view.Snapshot.NativeWindowHandle) "Dashboard left visible with '$caption' in front"
}
# TH.GL closed or restarted during the attach: its old dashboard is not minimized, but the game gets focus back.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
[void][ThglForeground]::Destroyed.Add([long]$main.Snapshot.NativeWindowHandle)
Tick
Assert ([ThglForeground]::Minimizes -eq 0 -and [ThglForeground]::Foreground -eq $game) 'Closed dashboard was minimized or focus not returned'
Assert (@($messages | Where-Object { $_ -eq 'After attach: focus returned' }).Count -eq 1) 'Closed dashboard outcome not logged as focus only'
# TH.GL set to minimize to the tray: a dashboard that disappears counts as hidden.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
[ThglForeground]::MinimizeToTray = $true
Tick
Assert (@($messages | Where-Object { $_ -eq 'After attach: dashboard hidden; focus returned' }).Count -eq 1) 'Dashboard hidden to the tray was reported as a failure'
# DevTools left open by an earlier attempt: the dashboard is never restored, so it is not minimized again.
ResetFixture
$ready['dashboard'] = $true
[void][ThglForeground]::Iconic.Add([long]$main.Snapshot.NativeWindowHandle)
$windows.Add((NewWindow 'dashboard'))
$game = NewGame
Tick
Assert ($closeCount -eq 1 -and $mainRestores -eq 0) 'Fixture did not reuse the leftover DevTools'
Assert ([ThglForeground]::Minimizes -eq 0 -and (MainHidden) -and [ThglForeground]::Foreground -eq $game) 'Put-away dashboard was minimized again'
# A failed minimize or focus change is logged, not hidden.
ResetFixture
$ready['dashboard'] = $true
$game = NewGame
[ThglForeground]::MinimizeWorks = $false
[ThglForeground]::FocusWorks = $false
Tick
Assert (@($messages | Where-Object { $_ -eq 'After attach: dashboard could not be hidden; focus could not be returned' }).Count -eq 1) 'Restore failures were not reported'
# Nothing attached in a tick: windows are not touched at all.
ResetFixture
$ready['dashboard'] = $true
Tick
$game = NewGame
[ThglForeground]::Iconic.Clear()
$minimizes = [ThglForeground]::Minimizes
$messageCount = $messages.Count
Tick
Assert ([ThglForeground]::Minimizes -eq $minimizes -and [ThglForeground]::Foreground -eq $game -and $messages.Count -eq $messageCount) 'An idle tick touched windows or logged'
# Overlay discovery that only navigated Settings (no attach) also hides the dashboard again.
ResetFixture
$ready['dashboard'] = $true
$controlsVisible = $false
$navigationWorks = $false
$windows.Add((NewWindow 'overlay' 222 'THGL Overlay'))
Tick
$game = NewGame
$overlayState.NextAttempt = [DateTime]::MinValue
Tick
Assert ($navigationCount -gt 1 -and (MainHidden) -and [ThglForeground]::Foreground -eq $game) 'Settings navigation left the dashboard visible or kept focus'

# 16. A reload that never happened (lost Enter, blocked navigation) is detected and sent again.
ResetFixture
$ready['dashboard'] = $true
$reloadLost = $true
Tick
Assert (-not $refreshStates['dashboard'].Ready -and -not $refreshStates['dashboard'].ReloadRequested) 'Lost reload left the watchdog waiting for a new document forever'
Assert (@($messages | Where-Object { $_ -like 'Retrying: dashboard: Page did not reload*' }).Count -eq 1) 'Lost reload was not logged'
Assert ($closeCount -eq 0) 'Lost reload closed DevTools'
$reloadLost = $false
$refreshStates['dashboard'].NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['dashboard'].Ready -and $reloadCounts['dashboard'] -eq 1 -and $closeCount -eq 1) 'Lost reload was not sent again'
# A slow new page (reload happened, not complete yet) is not mistaken for the old one.
ResetFixture
$ready['dashboard'] = $true
$documentComplete = $false
Tick
Assert ($refreshStates['dashboard'].ReloadRequested -and $reloadCounts['dashboard'] -eq 1) 'Slow page reset the reload state'
Assert (@($messages | Where-Object { $_ -like '*Page did not reload*' }).Count -eq 0) 'Slow page reported as not reloaded'
$documentComplete = $true
$refreshStates['dashboard'].NextAttempt = [DateTime]::MinValue
Tick
Assert ($refreshStates['dashboard'].Ready -and $reloadCounts['dashboard'] -eq 1) 'Slow page was reloaded twice or never confirmed'

# 7. Distinct errors cannot grow the retry log dictionary without bound.
ResetFixture
for ($index=0; $index -lt 140; $index++) { LogRetry "fixture error $index" }
Assert ($lastErrors.Count -eq 128) 'Error cache is unbounded'

# 8. Exercise the actual logger's rotation and error isolation with local files.
. ([scriptblock]::Create(($definitions | Where-Object Name -eq 'Log').Extent.Text))
$rootPath = Join-Path ([IO.Path]::GetTempPath()) ('thgl-logger-' + [Guid]::NewGuid().ToString('N'))
$logPath = Join-Path $rootPath 'watchdog.log'
$script:logStream = $null
try {
    New-Item -ItemType Directory -Path $rootPath | Out-Null
    [IO.File]::WriteAllBytes($logPath, [byte[]]::new(2MB))
    Log 'rotation probe'
    Assert ((Test-Path -LiteralPath ($logPath+'.1')) -and (Get-Item -LiteralPath $logPath).Length -lt 1KB) 'Log did not rotate'
    $logStream.Dispose(); $script:logStream = $null
    Remove-Item -LiteralPath $logPath
    New-Item -ItemType Directory -Path $logPath | Out-Null
    Log 'expected write failure' 3>$null
    Assert (Test-Path -LiteralPath $logPath -PathType Container) 'Logger failure was not isolated'
    Remove-Item -LiteralPath $logPath

    # 9. A pre-existing hard link must never receive appended log data.
    $external = Join-Path $rootPath 'external-canary.txt'
    [IO.File]::WriteAllText($external, 'preserve external canary')
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $null = & cmd /c mklink /H $logPath $external
    } else { $null = & ln $external $logPath }
    if ($LASTEXITCODE -ne 0) { throw 'Could not create hard link for regression test' }
    Log 'hard-link regression'
    Assert ([IO.File]::ReadAllText($external) -eq 'preserve external canary') 'Logger wrote through a hard link'
    $logStream.Dispose(); $script:logStream = $null
    Assert ([IO.File]::ReadAllText($logPath) -match 'hard-link regression') 'New log was not written'
    Assert ([IO.File]::ReadAllText($logPath+'.1') -eq 'preserve external canary') 'Previous hard link contents changed'
} finally {
    if ($logStream) { $logStream.Dispose(); $script:logStream = $null }
    Remove-Item -LiteralPath $rootPath -Recurse -Force
}
Write-Host "$checks assertions passed (inert Windows APIs; no real browser execution)."
