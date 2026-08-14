#Requires -Version 5.1
<#
    .SYNOPSIS
    Native Windows GUI for QumuloMigrate: full parity with Scripts\Migrate-QumuloConfig.ps1's four
    actions (Migrate, Backout, Export, Import), plus one thing a window can do that a CLI flag
    can't - a checkbox next to every discovered item, so a run isn't all-or-nothing per config type.

    .DESCRIPTION
    Every button here ends up calling the exact same QumuloMigrate module functions the CLI wrapper
    calls (Connect-QumuloCluster, Get-QumuloConfigPreview, Export-/Import-/Remove-QumuloConfig).
    Nothing in this file talks to the Qumulo REST API directly. Each of those calls runs on a
    background runspace (see Runspace\Invoke-QumuloGuiJob.ps1) so a multi-minute run against a real
    cluster doesn't freeze the window; a DispatcherTimer drains its progress queue and is the only
    thing that ever touches a WPF control on its behalf.

    .PARAMETER SelfTest
    Loads the XAML, wires every control and event handler, then returns without showing the window
    or starting the dispatcher loop. Used to validate the GUI wiring without a human at the
    keyboard - see Tests\ - not something a real user needs.

    .EXAMPLE
    powershell -sta -File .\Gui\QumuloMigrateGui.ps1

    .EXAMPLE
    pwsh -sta -File .\Gui\QumuloMigrateGui.ps1
#>
[CmdletBinding()]
param(
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

# WPF requires an STA thread - both powershell.exe and pwsh default to MTA when launched with
# certain hosts/flags, and the failure mode without this check ("Cannot create instance of type
# 'Window'... the calling thread must be STA") is a confusing first error for anyone new to
# PowerShell GUIs, not the actual problem (a missing -sta flag).
if (-not $SelfTest -and [System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    throw "QumuloMigrate GUI: this must run on an STA thread. Restart it as:`n  powershell -sta -File `"$PSCommandPath`"`nor:`n  pwsh -sta -File `"$PSCommandPath`""
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$GuiRoot = $PSScriptRoot
$ModuleRoot = Split-Path -Path $GuiRoot -Parent
$ModulePath = Join-Path -Path $ModuleRoot -ChildPath 'QumuloMigrate.psd1'
$XamlPath = Join-Path -Path $GuiRoot -ChildPath 'MainWindow.xaml'

Import-Module -Name $ModulePath -Force
. (Join-Path -Path $GuiRoot -ChildPath 'Runspace\Invoke-QumuloGuiJob.ps1')

# Canonical config-type constants, kept in sync with $Script:QumuloConfigTypes in the module's own
# QumuloMigrate.psm1 (and, by extension, Private\ConfigTypeRegistry.ps1's Label field). Duplicated
# here - rather than reaching into the module's private registry, which stays private on purpose -
# only for display purposes (a human-readable label next to each row); every value that actually
# drives module behavior (-ConfigType, natural keys) still comes from the module itself.
$Script:AllConfigTypes = @('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas')
$Script:ConfigTypeLabels = @{
    NfsExports       = 'NFS export'
    SmbShares        = 'SMB share'
    SnapshotPolicies = 'snapshot policy'
    Quotas           = 'quota'
}

# ============================================================================
# Load XAML, resolve every named control into $ctl.<Name>
# ============================================================================

[xml]$xamlXml = Get-Content -LiteralPath $XamlPath -Raw
$reader = New-Object System.Xml.XmlNodeReader $xamlXml
$window = [System.Windows.Markup.XamlReader]::Load($reader)

# Regression, seen directly on a real (smaller/RDP) screen: WindowStartupLocation="CenterScreen"
# does not clamp - if the window's declared Height is taller than the screen's actual work area,
# centering it still just centers, which puts a negative Top and pushes the title bar above y=0.
# The window itself renders fine starting at the top of the screen; there's just no way to see or
# grab the (very real, never-disabled) title bar to move or close it. Clamp to the work area here,
# in code, so this can't happen regardless of what size screen this actually runs on - the XAML's
# own Height/Width are just the *preferred* starting size for a normal-sized screen.
$workArea = [System.Windows.SystemParameters]::WorkArea
$margin = 24
if ($window.Height -gt $workArea.Height - $margin) {
    $window.Height = [Math]::Max($window.MinHeight, $workArea.Height - $margin)
}
if ($window.Width -gt $workArea.Width - $margin) {
    $window.Width = [Math]::Max($window.MinWidth, $workArea.Width - $margin)
}
$window.WindowStartupLocation = 'Manual'
$window.Left = $workArea.Left + [Math]::Max(0, ($workArea.Width - $window.Width) / 2)
$window.Top = $workArea.Top + [Math]::Max(0, ($workArea.Height - $window.Height) / 2)

$ctl = @{}
[regex]::Matches((Get-Content -LiteralPath $XamlPath -Raw), 'x:Name="([^"]+)"') | ForEach-Object {
    $name = $_.Groups[1].Value
    $ctl[$name] = $window.FindName($name)
}

# ============================================================================
# Generic helpers, reused by every tab
# ============================================================================

function Write-TabLog {
    param([Parameter(Mandatory)]$LogBox, [Parameter(Mandatory)][string]$Message)
    $stamp = Get-Date -Format 'HH:mm:ss'
    $LogBox.AppendText("$stamp  $Message`r`n")
    $LogBox.ScrollToEnd()
}

function Set-StatusText {
    param([Parameter(Mandatory)][string]$Message)
    $ctl.StatusText.Text = $Message
}

function Confirm-QumuloGuiAction {
    param([Parameter(Mandatory)][string]$Message, [string]$Title = 'Confirm')
    $result = [System.Windows.MessageBox]::Show($Message, $Title, [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Show-QumuloGuiError {
    param([Parameter(Mandatory)][string]$Message)
    [void][System.Windows.MessageBox]::Show($Message, 'QumuloMigrate', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
}

function Show-OpenFileDialogPath {
    param([string]$Filter = 'All files (*.*)|*.*')
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = $Filter
    if ($dlg.ShowDialog()) { return $dlg.FileName }
    return $null
}

function Show-SaveFileDialogPath {
    param([string]$Filter = 'JSON files (*.json)|*.json|All files (*.*)|*.*')
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = $Filter
    if ($dlg.ShowDialog()) { return $dlg.FileName }
    return $null
}

function Register-CredentialToggle {
    # Wires the "Saved credential file" / "Enter now" radio pair to show/hide its matching panel.
    param($FileRadio, $EnterRadio, $FilePanel, $EnterPanel)
    $FileRadio.Add_Checked({ $FilePanel.Visibility = 'Visible'; $EnterPanel.Visibility = 'Collapsed' }.GetNewClosure())
    $EnterRadio.Add_Checked({ $FilePanel.Visibility = 'Collapsed'; $EnterPanel.Visibility = 'Visible' }.GetNewClosure())
}

function Register-RememberToggle {
    # Wires the "Remember for next time" checkbox (only meaningful in Enter-now mode) to show/hide
    # the save-destination path row beneath it.
    param($RememberCheckbox, $SavePathPanel)
    $RememberCheckbox.Add_Checked({ $SavePathPanel.Visibility = 'Visible' }.GetNewClosure())
    $RememberCheckbox.Add_Unchecked({ $SavePathPanel.Visibility = 'Collapsed' }.GetNewClosure())
}

function New-CredentialSyncComponent {
    # One credential component's controls, bundled for Register-CredentialSync. Deliberately does
    # NOT include the Remember checkbox/save-path fields - "save this to disk" is a per-tab decision
    # a user should make explicitly each time, not something that follows silently from typing a
    # cluster name somewhere else.
    param($ClusterName, $BaseUri, $FileRadio, $EnterRadio, $CredPath, $Username, $PasswordBox)
    [pscustomobject]@{
        ClusterName = $ClusterName; BaseUri = $BaseUri; FileRadio = $FileRadio; EnterRadio = $EnterRadio
        CredPath = $CredPath; Username = $Username; PasswordBox = $PasswordBox
    }
}

function Register-CredentialSync {
    # Keeps a group of credential components (e.g. every "Source" panel across tabs) in sync: typing
    # in any one of them immediately mirrors every field to the rest of the group, so a cluster only
    # has to be entered once no matter how many tabs reference it. $syncing is a shared mutable flag
    # (a single-key hashtable, not a plain bool - GetNewClosure() snapshots a bool by value, which
    # would give every handler its own independent copy instead of one shared guard) that stops the
    # mirrored update on component B from re-triggering a mirror back to A.
    param([object[]]$Components)

    $syncing = @{ Value = $false }

    foreach ($comp in $Components) {
        $others = @($Components | Where-Object { $_ -ne $comp })

        $sync = {
            if ($syncing.Value) { return }
            $syncing.Value = $true
            try {
                foreach ($other in $others) {
                    $other.ClusterName.Text = $comp.ClusterName.Text
                    $other.BaseUri.Text = $comp.BaseUri.Text
                    if ($comp.FileRadio.IsChecked) { $other.FileRadio.IsChecked = $true } else { $other.EnterRadio.IsChecked = $true }
                    $other.CredPath.Text = $comp.CredPath.Text
                    $other.Username.Text = $comp.Username.Text
                    $other.PasswordBox.Password = $comp.PasswordBox.Password
                }
            }
            finally {
                $syncing.Value = $false
            }
        }.GetNewClosure()

        $comp.ClusterName.Add_TextChanged($sync)
        $comp.BaseUri.Add_TextChanged($sync)
        $comp.FileRadio.Add_Checked($sync)
        $comp.EnterRadio.Add_Checked($sync)
        $comp.CredPath.Add_TextChanged($sync)
        $comp.Username.Add_TextChanged($sync)
        $comp.PasswordBox.Add_PasswordChanged($sync)
    }
}

function Register-FileBrowse {
    param($Button, $TargetBox, [string]$Filter, [ValidateSet('Open', 'Save')][string]$Mode = 'Open')
    $Button.Add_Click({
        $path = if ($Mode -eq 'Save') { Show-SaveFileDialogPath -Filter $Filter } else { Show-OpenFileDialogPath -Filter $Filter }
        if ($path) { $TargetBox.Text = $path }
    }.GetNewClosure())
}

function Get-CredentialParams {
    # Reads one credential component's current UI state into a plain hashtable safe to hand to a
    # background job: ClusterName/BaseUri always; either CredentialPath (string) or Credential (a
    # PSCredential built here, on the UI thread, from the two plaintext fields) - never both.
    #
    # -RememberCheckbox/-SavePathBox are optional: when given and the checkbox is ticked (only
    # possible in Enter-now mode), this also saves the credential to disk via the module's own
    # New-QumuloCredential - same DPAPI-encrypted file the CLI's New-QumuloCredential produces, nothing
    # GUI-specific about the file itself. Runs synchronously on the UI thread: it's a local file
    # write, not a network call, so there's no reason to route it through a background job.
    param($ClusterNameBox, $BaseUriBox, $FileRadio, $PathBox, $UsernameBox, $PasswordBox, $RememberCheckbox, $SavePathBox)
    $p = @{
        ClusterName = $ClusterNameBox.Text.Trim()
        BaseUri     = $BaseUriBox.Text.Trim()
    }
    if ($FileRadio.IsChecked) {
        $p.CredentialPath = $PathBox.Text.Trim()
    }
    else {
        $secure = ConvertTo-SecureString -String $PasswordBox.Password -AsPlainText -Force
        $p.Credential = New-Object System.Management.Automation.PSCredential ($UsernameBox.Text.Trim(), $secure)

        if ($RememberCheckbox -and $RememberCheckbox.IsChecked) {
            $savePath = $SavePathBox.Text.Trim()
            if (-not $savePath) {
                throw "Choose where to save the credential file for '$($p.ClusterName)', or uncheck 'Remember for next time'."
            }
            New-QumuloCredential -ClusterName $p.ClusterName -Path $savePath -Credential $p.Credential | Out-Null
        }
    }
    return $p
}

function Get-CheckedConfigTypes {
    # $Map: @{ NfsExports = $checkbox; SmbShares = $checkbox; ... }
    param([hashtable]$Map)
    return @($Map.Keys | Where-Object { $Map[$_].IsChecked } | ForEach-Object { $_ })
}

function Set-SelectionGrid {
    # Populates a selection DataGrid from a flat list of rows (ConfigType/Label/Key[/Status]),
    # adding a Selected=$true property to each if it doesn't already have one - this is the "default
    # is everything checked" behavior the GUI adds beyond CLI parity.
    param($Grid, $CountText, [System.Collections.Generic.List[object]]$Rows)

    foreach ($r in $Rows) {
        if (-not $r.PSObject.Properties.Match('Selected').Count) {
            $r | Add-Member -NotePropertyName Selected -NotePropertyValue $true -Force
        }
    }
    $collection = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    foreach ($r in $Rows) { $collection.Add($r) }
    $Grid.ItemsSource = $collection
    Update-SelectionCount -Grid $Grid -CountText $CountText
}

function Update-SelectionCount {
    param($Grid, $CountText)
    $items = @($Grid.ItemsSource)
    $selectedCount = @($items | Where-Object { $_.Selected }).Count
    $CountText.Text = "$selectedCount of $($items.Count) selected"
}

function Get-SelectedKeys {
    param($Grid)
    if (-not $Grid.ItemsSource) { return @() }
    return @($Grid.ItemsSource | Where-Object { $_.Selected } | ForEach-Object { $_.Key })
}

function Register-SelectionToolbar {
    param($Grid, $SelectAllButton, $SelectNoneButton, $CountText)

    $SelectAllButton.Add_Click({
        foreach ($item in @($Grid.ItemsSource)) { $item.Selected = $true }
        $Grid.Items.Refresh()
        Update-SelectionCount -Grid $Grid -CountText $CountText
    }.GetNewClosure())

    $SelectNoneButton.Add_Click({
        foreach ($item in @($Grid.ItemsSource)) { $item.Selected = $false }
        $Grid.Items.Refresh()
        Update-SelectionCount -Grid $Grid -CountText $CountText
    }.GetNewClosure())

    # DataGridCheckBoxColumn's checkbox commits its TwoWay binding (updating the row's Selected
    # property) the instant it's clicked. This bubbling handler on Checked/Unchecked - both routed
    # events every WPF CheckBox raises regardless of which row generated it - just recomputes the
    # "N of M selected" text; it doesn't need to (and doesn't) set Selected itself.
    $recount = { Update-SelectionCount -Grid $Grid -CountText $CountText }.GetNewClosure()
    $Grid.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::CheckedEvent, [System.Windows.RoutedEventHandler]$recount)
    $Grid.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::UncheckedEvent, [System.Windows.RoutedEventHandler]$recount)
}

# ============================================================================
# Background job orchestration
# ============================================================================

$Script:ActiveJobs = @{}

function Start-TabJob {
    param(
        [Parameter(Mandatory)][string]$TabKey,
        [Parameter(Mandatory)][scriptblock]$Work,
        [hashtable]$Params = @{},
        [Parameter(Mandatory)]$LogBox,
        [Parameter(Mandatory)][scriptblock]$OnComplete
    )
    if ($Script:ActiveJobs.ContainsKey($TabKey)) {
        Show-QumuloGuiError "A job is already running for $TabKey - wait for it to finish first."
        return
    }
    $job = Start-QumuloGuiJob -Work $Work -Params $Params -ModulePath $ModulePath
    $Script:ActiveJobs[$TabKey] = [pscustomobject]@{
        Job          = $job
        LogBox       = $LogBox
        OnComplete   = $OnComplete
        Result       = $null
        ErrorMessage = $null
        Done         = $false
    }
}

$Script:JobTimer = New-Object System.Windows.Threading.DispatcherTimer
$Script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$Script:JobTimer.Add_Tick({
    # Regression, reproduced directly: WPF occasionally invokes a callback - this Tick included -
    # through a *re-entrant* Dispatcher.Invoke nested inside native window-resize message handling
    # (confirmed via a full native stack trace: MS.Win32.HwndSubclass.SubclassWndProc ->
    # Dispatcher.Invoke -> ... -> MediaContext.FireLoadedPendingCallbacks), rather than the normal
    # top-level Dispatcher.Run() loop ShowDialog() sets up. In that specific nested path, PowerShell's
    # own SDK type resolution can be unavailable outright - [System.Management.Automation.Runspace]
    # itself failed to resolve, not just a missing variable - while plain .NET types like
    # [System.Threading.Thread] still worked. This is a known class of PowerShell/WPF hosting
    # interaction problem, not something a script can prevent WPF from doing. What a script *can* do
    # is make sure one bad tick, whenever it happens, doesn't take the whole window down with it -
    # the exact crash this was causing: an unhandled exception escaping this handler propagates all
    # the way up through Dispatcher.Run() and back out of ShowDialog() itself. Catch here, skip this
    # tick, and let the next one (200ms later, back on the normal path) pick up where it left off.
    try {
        foreach ($key in @($Script:ActiveJobs.Keys)) {
            $entry = $Script:ActiveJobs[$key]
            $messages = Receive-QumuloGuiJob -Job $entry.Job
            foreach ($m in $messages) {
                switch ($m.Type) {
                    'Progress' { Write-TabLog -LogBox $entry.LogBox -Message $m.Message }
                    'Result' { $entry.Result = $m.Data }
                    'Error' {
                        $entry.ErrorMessage = $m.Message
                        Write-TabLog -LogBox $entry.LogBox -Message "ERROR: $($m.Message)"
                    }
                    'Done' { $entry.Done = $true }
                }
            }
            if ($entry.Done) {
                # OnComplete is real, substantial UI work too - Set-SelectionGrid populating a
                # thousand-row DataGrid in particular - and hits the exact same reentrancy hazard as
                # the rest of this handler. Confirmed directly: without this inner try/catch, a tick
                # landing on the broken path here silently lost the result entirely - the background
                # job had genuinely finished (the log showed "Found 1006 item(s)") but the grid never
                # populated, because Stop-QumuloGuiJob/ActiveJobs.Remove already ran before
                # OnComplete threw, so there was no entry left for a later tick to retry against.
                # Now: don't remove the entry or stop the job until OnComplete actually succeeds: if
                # it throws, $entry.Done is already true and the messages already drained (the queue
                # doesn't replay them), but $entry.Result/.ErrorMessage are cached on the entry, so
                # the exact same OnComplete call is simply retried on the next tick instead of lost.
                try {
                    & $entry.OnComplete $entry.Result $entry.ErrorMessage
                    Stop-QumuloGuiJob -Job $entry.Job
                    $Script:ActiveJobs.Remove($key)
                }
                catch {
                    [System.Diagnostics.Debug]::WriteLine("QumuloMigrate GUI: OnComplete failed, will retry next tick: $($_.Exception.Message)")
                }
            }
        }
    }
    catch {
        # Deliberately not touching the UI here (Write-TabLog, MessageBox, etc.) - if this tick's
        # context is one of the broken re-entrant ones, touching WPF controls from it is exactly
        # what's unreliable. $Script:ActiveJobs is untouched, so nothing is lost: the job keeps
        # running in its own runspace regardless, and the very next tick tries again normally.
        [System.Diagnostics.Debug]::WriteLine("QumuloMigrate GUI: tick skipped after an error: $($_.Exception.Message)")
    }
})

# ============================================================================
# MIGRATE tab
# ============================================================================

Register-CredentialToggle -FileRadio $ctl.MigrateSourceCredFileRadio -EnterRadio $ctl.MigrateSourceCredEnterRadio -FilePanel $ctl.MigrateSourceCredFilePanel -EnterPanel $ctl.MigrateSourceCredEnterPanel
Register-CredentialToggle -FileRadio $ctl.MigrateTargetCredFileRadio -EnterRadio $ctl.MigrateTargetCredEnterRadio -FilePanel $ctl.MigrateTargetCredFilePanel -EnterPanel $ctl.MigrateTargetCredEnterPanel
Register-FileBrowse -Button $ctl.MigrateSourceCredBrowse -TargetBox $ctl.MigrateSourceCredPath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*'
Register-FileBrowse -Button $ctl.MigrateTargetCredBrowse -TargetBox $ctl.MigrateTargetCredPath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*'
Register-RememberToggle -RememberCheckbox $ctl.MigrateSourceRemember -SavePathPanel $ctl.MigrateSourceSavePathPanel
Register-RememberToggle -RememberCheckbox $ctl.MigrateTargetRemember -SavePathPanel $ctl.MigrateTargetSavePathPanel
Register-FileBrowse -Button $ctl.MigrateSourceSavePathBrowse -TargetBox $ctl.MigrateSourceSavePath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*' -Mode Save
Register-FileBrowse -Button $ctl.MigrateTargetSavePathBrowse -TargetBox $ctl.MigrateTargetSavePath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*' -Mode Save
Register-SelectionToolbar -Grid $ctl.MigrateGrid -SelectAllButton $ctl.MigrateSelectAll -SelectNoneButton $ctl.MigrateSelectNone -CountText $ctl.MigrateSelectionCount

# Deliberately NOT $Script:MigrateState. Reproduced directly: a $Script:-scoped variable read from
# inside OnComplete - a closure nested inside the Click handler's own closure - intermittently
# resolves to $null instead of the real hashtable ("Cannot index into a null array"), because
# $Script:/$Global:-prefixed lookups walk the live scope chain at invocation time rather than being
# captured, and that chain isn't reliably intact in the same degraded execution context noted on
# $Script:JobTimer's Tick handler. A bare variable like this one, already in scope wherever
# .GetNewClosure() is called below, gets baked into each closure as a real reference to this same
# hashtable instead - immune to that scope-chain lookup entirely.
$MigrateState = @{ Source = $null; Target = $null }

$MigratePreviewWork = {
    param($P, $Report)
    & $Report "Connecting to source '$($P.Source.ClusterName)'..."
    $srcParams = @{ ClusterName = $P.Source.ClusterName }
    if ($P.Source.BaseUri) { $srcParams.BaseUri = $P.Source.BaseUri }
    if ($P.Source.CredentialPath) { $srcParams.CredentialPath = $P.Source.CredentialPath } else { $srcParams.Credential = $P.Source.Credential }
    $source = Connect-QumuloCluster @srcParams

    & $Report "Connecting to target '$($P.Target.ClusterName)'..."
    $tgtParams = @{ ClusterName = $P.Target.ClusterName }
    if ($P.Target.BaseUri) { $tgtParams.BaseUri = $P.Target.BaseUri }
    if ($P.Target.CredentialPath) { $tgtParams.CredentialPath = $P.Target.CredentialPath } else { $tgtParams.Credential = $P.Target.Credential }
    $target = Connect-QumuloCluster @tgtParams

    & $Report "Discovering..."
    # Not @(...)-wrapped: Get-QumuloConfigPreview already returns a real collection via
    # Write-Output -NoEnumerate (see its own source for why), and @() around a call that emits
    # exactly one -NoEnumerate'd object doesn't "flatten" it - it wraps that whole collection as the
    # single element of a *new* 1-element array instead. Confirmed directly against a real cluster:
    # 500+ rows reported back as "Found 1 item(s)".
    $rows = Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType $P.ConfigType
    & $Report "Found $($rows.Count) item(s)."

    [pscustomobject]@{ Source = $source; Target = $target; Rows = $rows }
}

$MigrateRunWork = {
    param($P, $Report)
    & $Report "Migrating up to $($P.IncludeKeys.Count) selected item(s)..."
    # See the matching comment above Get-QumuloConfigPreview's call - same reasoning, no @().
    $results = Import-QumuloConfig -SourceConnection $P.Source -TargetConnection $P.Target -ConfigType $P.ConfigType `
        -CreateMissingPaths:$P.CreateMissingPaths -OnConflict $P.OnConflict -IncludeKeys $P.IncludeKeys -Confirm:$false
    & $Report "Done."
    $results
}

$ctl.MigratePreviewButton.Add_Click({
    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.MigrateTypeNfs; SmbShares = $ctl.MigrateTypeSmb
        SnapshotPolicies = $ctl.MigrateTypeSnapshot; Quotas = $ctl.MigrateTypeQuota
    }
    if (-not $types.Count) { Show-QumuloGuiError 'Check at least one config type first.'; return }

    try {
        $params = @{
            Source = Get-CredentialParams -ClusterNameBox $ctl.MigrateSourceClusterName -BaseUriBox $ctl.MigrateSourceBaseUri `
                -FileRadio $ctl.MigrateSourceCredFileRadio -PathBox $ctl.MigrateSourceCredPath -UsernameBox $ctl.MigrateSourceUsername -PasswordBox $ctl.MigrateSourcePassword `
                -RememberCheckbox $ctl.MigrateSourceRemember -SavePathBox $ctl.MigrateSourceSavePath
            Target = Get-CredentialParams -ClusterNameBox $ctl.MigrateTargetClusterName -BaseUriBox $ctl.MigrateTargetBaseUri `
                -FileRadio $ctl.MigrateTargetCredFileRadio -PathBox $ctl.MigrateTargetCredPath -UsernameBox $ctl.MigrateTargetUsername -PasswordBox $ctl.MigrateTargetPassword `
                -RememberCheckbox $ctl.MigrateTargetRemember -SavePathBox $ctl.MigrateTargetSavePath
            ConfigType = $types
        }
    }
    catch {
        Show-QumuloGuiError $_.Exception.Message
        return
    }
    if (-not $params.Source.ClusterName -or -not $params.Target.ClusterName) { Show-QumuloGuiError 'Source and target cluster names are required.'; return }

    $ctl.MigratePreviewButton.IsEnabled = $false
    $ctl.MigrateRunButton.IsEnabled = $false
    Set-StatusText "Previewing Migrate ($($params.Source.ClusterName) -> $($params.Target.ClusterName))..."

    Start-TabJob -TabKey 'Migrate' -Work $MigratePreviewWork -Params $params -LogBox $ctl.MigrateLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.MigratePreviewButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Preview failed: $ErrorMessage"
            Set-StatusText 'Preview failed.'
            return
        }
        # Bracket notation, not dot notation, on these state hashtables: confirmed directly that
        # $hashtable.Key = value (PowerShell's own dot-notation adaptation for IDictionary, not real
        # CLR) fails with "The property 'X' cannot be found on this object" specifically inside the
        # rare degraded execution context this whole handler chain runs under (see the comment on
        # $Script:JobTimer's Tick handler). $hashtable['Key'] = value is genuine IDictionary indexer
        # access - it doesn't depend on that adaptation layer at all, so it works unconditionally.
        $MigrateState['Source'] = $Result.Source
        $MigrateState['Target'] = $Result.Target
        Set-SelectionGrid -Grid $ctl.MigrateGrid -CountText $ctl.MigrateSelectionCount -Rows ([System.Collections.Generic.List[object]]$Result.Rows)
        $ctl.MigrateRunButton.IsEnabled = [bool]$Result.Rows.Count
        Set-StatusText "Preview complete: $($Result.Rows.Count) item(s) found."
    }.GetNewClosure()
}.GetNewClosure())

$ctl.MigrateRunButton.Add_Click({
    $selectedKeys = Get-SelectedKeys -Grid $ctl.MigrateGrid
    if (-not $selectedKeys.Count) { Show-QumuloGuiError 'Nothing is selected.'; return }

    $onConflict = if ($ctl.MigrateConflictOverwrite.IsChecked) { 'Overwrite' } else { 'Skip' }
    if ($onConflict -eq 'Overwrite') {
        $conflictCount = @($ctl.MigrateGrid.ItemsSource | Where-Object { $_.Selected -and $_.Status -eq 'Conflict' }).Count
        if ($conflictCount -and -not (Confirm-QumuloGuiAction -Title 'Confirm overwrite' -Message "This will overwrite $conflictCount existing item(s) on the target. Continue?")) {
            return
        }
    }

    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.MigrateTypeNfs; SmbShares = $ctl.MigrateTypeSmb
        SnapshotPolicies = $ctl.MigrateTypeSnapshot; Quotas = $ctl.MigrateTypeQuota
    }
    $params = @{
        Source = $MigrateState['Source']
        Target = $MigrateState['Target']
        ConfigType = $types
        CreateMissingPaths = [bool]$ctl.MigrateCreateMissingPaths.IsChecked
        OnConflict = $onConflict
        IncludeKeys = $selectedKeys
    }

    $ctl.MigrateRunButton.IsEnabled = $false
    $ctl.MigratePreviewButton.IsEnabled = $false
    Set-StatusText 'Running Migrate...'

    Start-TabJob -TabKey 'Migrate' -Work $MigrateRunWork -Params $params -LogBox $ctl.MigrateLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.MigratePreviewButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Migrate failed: $ErrorMessage"
            Set-StatusText 'Migrate failed.'
            return
        }
        $byAction = $Result | Group-Object -Property Action | ForEach-Object { "$($_.Name)=$($_.Count)" }
        Write-TabLog -LogBox $ctl.MigrateLog -Message "Summary: $($byAction -join ', ')"
        Set-StatusText "Migrate complete: $($byAction -join ', ')"
        # Run stays disabled until the next Preview - selections/status are now stale.
    }.GetNewClosure()
}.GetNewClosure())

# ============================================================================
# BACKOUT tab
# ============================================================================

Register-CredentialToggle -FileRadio $ctl.BackoutCredFileRadio -EnterRadio $ctl.BackoutCredEnterRadio -FilePanel $ctl.BackoutCredFilePanel -EnterPanel $ctl.BackoutCredEnterPanel
Register-FileBrowse -Button $ctl.BackoutCredBrowse -TargetBox $ctl.BackoutCredPath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*'
Register-RememberToggle -RememberCheckbox $ctl.BackoutRemember -SavePathPanel $ctl.BackoutSavePathPanel
Register-FileBrowse -Button $ctl.BackoutSavePathBrowse -TargetBox $ctl.BackoutSavePath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*' -Mode Save
Register-SelectionToolbar -Grid $ctl.BackoutGrid -SelectAllButton $ctl.BackoutSelectAll -SelectNoneButton $ctl.BackoutSelectNone -CountText $ctl.BackoutSelectionCount

$ctl.BackoutScopeAll.Add_Checked({ $ctl.BackoutDangerCallout.Visibility = 'Visible' }.GetNewClosure())
$ctl.BackoutScopeTracked.Add_Checked({ $ctl.BackoutDangerCallout.Visibility = 'Collapsed' }.GetNewClosure())

$BackoutState = @{ Target = $null }

$BackoutPreviewWork = {
    param($P, $Report)
    & $Report "Connecting to '$($P.Target.ClusterName)'..."
    $tgtParams = @{ ClusterName = $P.Target.ClusterName }
    if ($P.Target.BaseUri) { $tgtParams.BaseUri = $P.Target.BaseUri }
    if ($P.Target.CredentialPath) { $tgtParams.CredentialPath = $P.Target.CredentialPath } else { $tgtParams.Credential = $P.Target.Credential }
    $target = Connect-QumuloCluster @tgtParams

    & $Report "Finding $($P.Scope) candidates..."
    # No @() - see the comment above Get-QumuloConfigPreview's call in $MigratePreviewWork.
    $candidates = Remove-QumuloConfig -Connection $target -ConfigType $P.ConfigType -Scope $P.Scope -WhatIf
    $protectedCount = @($candidates | Where-Object { $_.Reason -eq 'Protected default entry' }).Count
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($c in $candidates) {
        if ($c.Reason -eq 'Protected default entry') { continue }
        $rows.Add([pscustomobject]@{ ConfigType = $c.ConfigType; Label = $P.LabelMap[$c.ConfigType]; Key = $c.Key })
    }
    if ($protectedCount) { & $Report "$protectedCount protected item(s) excluded (never removable)." }
    & $Report "Found $($rows.Count) removable candidate(s)."

    [pscustomobject]@{ Target = $target; Rows = $rows }
}

$BackoutRunWork = {
    param($P, $Report)
    & $Report "Removing up to $($P.IncludeKeys.Count) selected item(s)..."
    $results = Remove-QumuloConfig -Connection $P.Target -ConfigType $P.ConfigType -Scope $P.Scope -Force -Confirm:$false -IncludeKeys $P.IncludeKeys
    & $Report "Done."
    $results
}

$ctl.BackoutPreviewButton.Add_Click({
    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.BackoutTypeNfs; SmbShares = $ctl.BackoutTypeSmb
        SnapshotPolicies = $ctl.BackoutTypeSnapshot; Quotas = $ctl.BackoutTypeQuota
    }
    if (-not $types.Count) { Show-QumuloGuiError 'Check at least one config type first.'; return }

    try {
        $params = @{
            Target = Get-CredentialParams -ClusterNameBox $ctl.BackoutClusterName -BaseUriBox $ctl.BackoutBaseUri `
                -FileRadio $ctl.BackoutCredFileRadio -PathBox $ctl.BackoutCredPath -UsernameBox $ctl.BackoutUsername -PasswordBox $ctl.BackoutPassword `
                -RememberCheckbox $ctl.BackoutRemember -SavePathBox $ctl.BackoutSavePath
            ConfigType = $types
            Scope = if ($ctl.BackoutScopeAll.IsChecked) { 'All' } else { 'Tracked' }
            LabelMap = $Script:ConfigTypeLabels
        }
    }
    catch {
        Show-QumuloGuiError $_.Exception.Message
        return
    }
    if (-not $params.Target.ClusterName) { Show-QumuloGuiError 'Target cluster name is required.'; return }

    $ctl.BackoutPreviewButton.IsEnabled = $false
    $ctl.BackoutRunButton.IsEnabled = $false
    Set-StatusText "Previewing Backout ($($params.Scope)) on $($params.Target.ClusterName)..."

    Start-TabJob -TabKey 'Backout' -Work $BackoutPreviewWork -Params $params -LogBox $ctl.BackoutLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.BackoutPreviewButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Backout preview failed: $ErrorMessage"
            Set-StatusText 'Backout preview failed.'
            return
        }
        $BackoutState['Target'] = $Result.Target
        Set-SelectionGrid -Grid $ctl.BackoutGrid -CountText $ctl.BackoutSelectionCount -Rows ([System.Collections.Generic.List[object]]$Result.Rows)
        $ctl.BackoutRunButton.IsEnabled = [bool]$Result.Rows.Count
        Set-StatusText "Backout preview complete: $($Result.Rows.Count) candidate(s)."
    }.GetNewClosure()
}.GetNewClosure())

$ctl.BackoutRunButton.Add_Click({
    $selectedKeys = Get-SelectedKeys -Grid $ctl.BackoutGrid
    if (-not $selectedKeys.Count) { Show-QumuloGuiError 'Nothing is selected.'; return }

    if (-not $ctl.BackoutForce.IsChecked) {
        if (-not (Confirm-QumuloGuiAction -Title 'Confirm backout' -Message "This will permanently delete $($selectedKeys.Count) item(s) from the target cluster. Continue?")) {
            return
        }
    }

    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.BackoutTypeNfs; SmbShares = $ctl.BackoutTypeSmb
        SnapshotPolicies = $ctl.BackoutTypeSnapshot; Quotas = $ctl.BackoutTypeQuota
    }
    $params = @{
        Target = $BackoutState['Target']
        ConfigType = $types
        Scope = if ($ctl.BackoutScopeAll.IsChecked) { 'All' } else { 'Tracked' }
        IncludeKeys = $selectedKeys
    }

    $ctl.BackoutRunButton.IsEnabled = $false
    $ctl.BackoutPreviewButton.IsEnabled = $false
    Set-StatusText 'Running Backout...'

    Start-TabJob -TabKey 'Backout' -Work $BackoutRunWork -Params $params -LogBox $ctl.BackoutLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.BackoutPreviewButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Backout failed: $ErrorMessage"
            Set-StatusText 'Backout failed.'
            return
        }
        $byAction = $Result | Group-Object -Property Action | ForEach-Object { "$($_.Name)=$($_.Count)" }
        Write-TabLog -LogBox $ctl.BackoutLog -Message "Summary: $($byAction -join ', ')"
        Set-StatusText "Backout complete: $($byAction -join ', ')"
    }.GetNewClosure()
}.GetNewClosure())

# ============================================================================
# EXPORT tab
# ============================================================================

Register-CredentialToggle -FileRadio $ctl.ExportCredFileRadio -EnterRadio $ctl.ExportCredEnterRadio -FilePanel $ctl.ExportCredFilePanel -EnterPanel $ctl.ExportCredEnterPanel
Register-FileBrowse -Button $ctl.ExportCredBrowse -TargetBox $ctl.ExportCredPath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*'
Register-RememberToggle -RememberCheckbox $ctl.ExportRemember -SavePathPanel $ctl.ExportSavePathPanel
Register-FileBrowse -Button $ctl.ExportSavePathBrowse -TargetBox $ctl.ExportSavePath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*' -Mode Save
Register-FileBrowse -Button $ctl.ExportPathBrowse -TargetBox $ctl.ExportPath -Filter 'JSON files (*.json)|*.json|All files (*.*)|*.*' -Mode Save
Register-SelectionToolbar -Grid $ctl.ExportGrid -SelectAllButton $ctl.ExportSelectAll -SelectNoneButton $ctl.ExportSelectNone -CountText $ctl.ExportSelectionCount

$ExportState = @{ Source = $null }

$ExportDiscoverWork = {
    param($P, $Report)
    & $Report "Connecting to '$($P.Source.ClusterName)'..."
    $srcParams = @{ ClusterName = $P.Source.ClusterName }
    if ($P.Source.BaseUri) { $srcParams.BaseUri = $P.Source.BaseUri }
    if ($P.Source.CredentialPath) { $srcParams.CredentialPath = $P.Source.CredentialPath } else { $srcParams.Credential = $P.Source.Credential }
    $source = Connect-QumuloCluster @srcParams

    & $Report "Discovering..."
    # Compared against itself only to reuse the module's own (well-tested) natural-key resolution
    # for display - every item necessarily "conflicts" with itself, which is why Export's grid has
    # no Status column; only .Label/.Key from these rows are used. No @() - see the comment above
    # Get-QumuloConfigPreview's call in $MigratePreviewWork.
    $rows = Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $source -ConfigType $P.ConfigType
    & $Report "Found $($rows.Count) item(s)."

    [pscustomobject]@{ Source = $source; Rows = $rows }
}

$ExportRunWork = {
    param($P, $Report)
    & $Report "Exporting up to $($P.IncludeKeys.Count) selected item(s) to $($P.Path)..."
    Export-QumuloConfig -Connection $P.Source -ConfigType $P.ConfigType -Path $P.Path -IncludeKeys $P.IncludeKeys | Out-Null
    & $Report "Done."
    $P.Path
}

$ctl.ExportDiscoverButton.Add_Click({
    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.ExportTypeNfs; SmbShares = $ctl.ExportTypeSmb
        SnapshotPolicies = $ctl.ExportTypeSnapshot; Quotas = $ctl.ExportTypeQuota
    }
    if (-not $types.Count) { Show-QumuloGuiError 'Check at least one config type first.'; return }

    try {
        $params = @{
            Source = Get-CredentialParams -ClusterNameBox $ctl.ExportClusterName -BaseUriBox $ctl.ExportBaseUri `
                -FileRadio $ctl.ExportCredFileRadio -PathBox $ctl.ExportCredPath -UsernameBox $ctl.ExportUsername -PasswordBox $ctl.ExportPassword `
                -RememberCheckbox $ctl.ExportRemember -SavePathBox $ctl.ExportSavePath
            ConfigType = $types
        }
    }
    catch {
        Show-QumuloGuiError $_.Exception.Message
        return
    }
    if (-not $params.Source.ClusterName) { Show-QumuloGuiError 'Source cluster name is required.'; return }
    if (-not $ctl.ExportPath.Text.Trim()) { Show-QumuloGuiError 'Choose where to write the export file first.'; return }

    $ctl.ExportDiscoverButton.IsEnabled = $false
    $ctl.ExportRunButton.IsEnabled = $false
    Set-StatusText "Discovering on $($params.Source.ClusterName)..."

    Start-TabJob -TabKey 'Export' -Work $ExportDiscoverWork -Params $params -LogBox $ctl.ExportLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.ExportDiscoverButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Discover failed: $ErrorMessage"
            Set-StatusText 'Discover failed.'
            return
        }
        $ExportState['Source'] = $Result.Source
        Set-SelectionGrid -Grid $ctl.ExportGrid -CountText $ctl.ExportSelectionCount -Rows ([System.Collections.Generic.List[object]]$Result.Rows)
        $ctl.ExportRunButton.IsEnabled = [bool]$Result.Rows.Count
        Set-StatusText "Discover complete: $($Result.Rows.Count) item(s) found."
    }.GetNewClosure()
}.GetNewClosure())

$ctl.ExportRunButton.Add_Click({
    $selectedKeys = Get-SelectedKeys -Grid $ctl.ExportGrid
    if (-not $selectedKeys.Count) { Show-QumuloGuiError 'Nothing is selected.'; return }

    $types = Get-CheckedConfigTypes -Map @{
        NfsExports = $ctl.ExportTypeNfs; SmbShares = $ctl.ExportTypeSmb
        SnapshotPolicies = $ctl.ExportTypeSnapshot; Quotas = $ctl.ExportTypeQuota
    }
    $params = @{
        Source = $ExportState['Source']
        ConfigType = $types
        Path = $ctl.ExportPath.Text.Trim()
        IncludeKeys = $selectedKeys
    }

    $ctl.ExportRunButton.IsEnabled = $false
    $ctl.ExportDiscoverButton.IsEnabled = $false
    Set-StatusText 'Exporting...'

    Start-TabJob -TabKey 'Export' -Work $ExportRunWork -Params $params -LogBox $ctl.ExportLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.ExportDiscoverButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Export failed: $ErrorMessage"
            Set-StatusText 'Export failed.'
            return
        }
        Set-StatusText "Export complete: $Result"
    }.GetNewClosure()
}.GetNewClosure())

# ============================================================================
# IMPORT tab
# ============================================================================

Register-CredentialToggle -FileRadio $ctl.ImportCredFileRadio -EnterRadio $ctl.ImportCredEnterRadio -FilePanel $ctl.ImportCredFilePanel -EnterPanel $ctl.ImportCredEnterPanel
Register-FileBrowse -Button $ctl.ImportCredBrowse -TargetBox $ctl.ImportCredPath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*'
Register-RememberToggle -RememberCheckbox $ctl.ImportRemember -SavePathPanel $ctl.ImportSavePathPanel
Register-FileBrowse -Button $ctl.ImportSavePathBrowse -TargetBox $ctl.ImportSavePath -Filter 'Credential files (*.xml)|*.xml|All files (*.*)|*.*' -Mode Save
Register-FileBrowse -Button $ctl.ImportPathBrowse -TargetBox $ctl.ImportPath -Filter 'JSON files (*.json)|*.json|All files (*.*)|*.*'
Register-SelectionToolbar -Grid $ctl.ImportGrid -SelectAllButton $ctl.ImportSelectAll -SelectNoneButton $ctl.ImportSelectNone -CountText $ctl.ImportSelectionCount

$ImportState = @{ Target = $null }

$ImportLoadWork = {
    param($P, $Report)
    & $Report "Connecting to '$($P.Target.ClusterName)'..."
    $tgtParams = @{ ClusterName = $P.Target.ClusterName }
    if ($P.Target.BaseUri) { $tgtParams.BaseUri = $P.Target.BaseUri }
    if ($P.Target.CredentialPath) { $tgtParams.CredentialPath = $P.Target.CredentialPath } else { $tgtParams.Credential = $P.Target.Credential }
    $target = Connect-QumuloCluster @tgtParams

    & $Report "Reading $($P.Path)..."
    # No @() - see the comment above Get-QumuloConfigPreview's call in $MigratePreviewWork.
    $rows = Get-QumuloConfigPreview -Path $P.Path -TargetConnection $target -ConfigType 'All'
    & $Report "Loaded $($rows.Count) item(s)."

    [pscustomobject]@{ Target = $target; Rows = $rows }
}

$ImportRunWork = {
    param($P, $Report)
    & $Report "Importing up to $($P.IncludeKeys.Count) selected item(s)..."
    $results = Import-QumuloConfig -Path $P.Path -TargetConnection $P.Target -ConfigType 'All' `
        -CreateMissingPaths:$P.CreateMissingPaths -OnConflict $P.OnConflict -IncludeKeys $P.IncludeKeys -Confirm:$false
    & $Report "Done."
    $results
}

$ctl.ImportLoadButton.Add_Click({
    if (-not $ctl.ImportPath.Text.Trim()) { Show-QumuloGuiError 'Choose a file to read first.'; return }

    try {
        $params = @{
            Target = Get-CredentialParams -ClusterNameBox $ctl.ImportClusterName -BaseUriBox $ctl.ImportBaseUri `
                -FileRadio $ctl.ImportCredFileRadio -PathBox $ctl.ImportCredPath -UsernameBox $ctl.ImportUsername -PasswordBox $ctl.ImportPassword `
                -RememberCheckbox $ctl.ImportRemember -SavePathBox $ctl.ImportSavePath
            Path = $ctl.ImportPath.Text.Trim()
        }
    }
    catch {
        Show-QumuloGuiError $_.Exception.Message
        return
    }
    if (-not $params.Target.ClusterName) { Show-QumuloGuiError 'Target cluster name is required.'; return }

    $ctl.ImportLoadButton.IsEnabled = $false
    $ctl.ImportRunButton.IsEnabled = $false
    Set-StatusText "Loading $($params.Path)..."

    Start-TabJob -TabKey 'Import' -Work $ImportLoadWork -Params $params -LogBox $ctl.ImportLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.ImportLoadButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Load failed: $ErrorMessage"
            Set-StatusText 'Load failed.'
            return
        }
        $ImportState['Target'] = $Result.Target
        Set-SelectionGrid -Grid $ctl.ImportGrid -CountText $ctl.ImportSelectionCount -Rows ([System.Collections.Generic.List[object]]$Result.Rows)
        $ctl.ImportRunButton.IsEnabled = [bool]$Result.Rows.Count
        Set-StatusText "Load complete: $($Result.Rows.Count) item(s)."
    }.GetNewClosure()
}.GetNewClosure())

$ctl.ImportRunButton.Add_Click({
    $selectedKeys = Get-SelectedKeys -Grid $ctl.ImportGrid
    if (-not $selectedKeys.Count) { Show-QumuloGuiError 'Nothing is selected.'; return }

    $onConflict = if ($ctl.ImportConflictOverwrite.IsChecked) { 'Overwrite' } else { 'Skip' }
    if ($onConflict -eq 'Overwrite') {
        $conflictCount = @($ctl.ImportGrid.ItemsSource | Where-Object { $_.Selected -and $_.Status -eq 'Conflict' }).Count
        if ($conflictCount -and -not (Confirm-QumuloGuiAction -Title 'Confirm overwrite' -Message "This will overwrite $conflictCount existing item(s) on the target. Continue?")) {
            return
        }
    }

    $params = @{
        Target = $ImportState['Target']
        Path = $ctl.ImportPath.Text.Trim()
        CreateMissingPaths = [bool]$ctl.ImportCreateMissingPaths.IsChecked
        OnConflict = $onConflict
        IncludeKeys = $selectedKeys
    }

    $ctl.ImportRunButton.IsEnabled = $false
    $ctl.ImportLoadButton.IsEnabled = $false
    Set-StatusText 'Importing...'

    Start-TabJob -TabKey 'Import' -Work $ImportRunWork -Params $params -LogBox $ctl.ImportLog -OnComplete {
        param($Result, $ErrorMessage)
        $ctl.ImportLoadButton.IsEnabled = $true
        if ($ErrorMessage) {
            Show-QumuloGuiError "Import failed: $ErrorMessage"
            Set-StatusText 'Import failed.'
            return
        }
        $byAction = $Result | Group-Object -Property Action | ForEach-Object { "$($_.Name)=$($_.Count)" }
        Write-TabLog -LogBox $ctl.ImportLog -Message "Summary: $($byAction -join ', ')"
        Set-StatusText "Import complete: $($byAction -join ', ')"
    }.GetNewClosure()
}.GetNewClosure())

# ============================================================================
# Cross-tab credential sync - entering a cluster's info once fills it in
# everywhere else that same role (Source/Target) appears
# ============================================================================

Register-CredentialSync -Components @(
    New-CredentialSyncComponent -ClusterName $ctl.MigrateSourceClusterName -BaseUri $ctl.MigrateSourceBaseUri -FileRadio $ctl.MigrateSourceCredFileRadio -EnterRadio $ctl.MigrateSourceCredEnterRadio -CredPath $ctl.MigrateSourceCredPath -Username $ctl.MigrateSourceUsername -PasswordBox $ctl.MigrateSourcePassword
    New-CredentialSyncComponent -ClusterName $ctl.ExportClusterName -BaseUri $ctl.ExportBaseUri -FileRadio $ctl.ExportCredFileRadio -EnterRadio $ctl.ExportCredEnterRadio -CredPath $ctl.ExportCredPath -Username $ctl.ExportUsername -PasswordBox $ctl.ExportPassword
)

Register-CredentialSync -Components @(
    New-CredentialSyncComponent -ClusterName $ctl.MigrateTargetClusterName -BaseUri $ctl.MigrateTargetBaseUri -FileRadio $ctl.MigrateTargetCredFileRadio -EnterRadio $ctl.MigrateTargetCredEnterRadio -CredPath $ctl.MigrateTargetCredPath -Username $ctl.MigrateTargetUsername -PasswordBox $ctl.MigrateTargetPassword
    New-CredentialSyncComponent -ClusterName $ctl.BackoutClusterName -BaseUri $ctl.BackoutBaseUri -FileRadio $ctl.BackoutCredFileRadio -EnterRadio $ctl.BackoutCredEnterRadio -CredPath $ctl.BackoutCredPath -Username $ctl.BackoutUsername -PasswordBox $ctl.BackoutPassword
    New-CredentialSyncComponent -ClusterName $ctl.ImportClusterName -BaseUri $ctl.ImportBaseUri -FileRadio $ctl.ImportCredFileRadio -EnterRadio $ctl.ImportCredEnterRadio -CredPath $ctl.ImportCredPath -Username $ctl.ImportUsername -PasswordBox $ctl.ImportPassword
)

# ============================================================================
# Exit
# ============================================================================

# Belt-and-suspenders: this should never be the *only* way to close the window (the OS titlebar's
# own close button is still there), but relying solely on window-manager chrome the app doesn't
# control turned out not to be a safe assumption in every environment this runs in - an explicit,
# in-app Exit is guaranteed to work regardless of what the OS decorates the window with.
$ctl.ExitButton.Add_Click({
    if ($Script:ActiveJobs.Count -and -not (Confirm-QumuloGuiAction -Title 'Exit QumuloMigrate' -Message 'A job is still running. Exit anyway?')) {
        return
    }
    $window.Close()
}.GetNewClosure())

# ============================================================================
# Show time
# ============================================================================

$Script:JobTimer.Start()

if ($SelfTest) {
    Write-Output 'SELFTEST_OK'
    return
}

$ctl.StatusVersion.Text = "QumuloMigrate  |  PS $($PSVersionTable.PSVersion)"

try {
    [void]$window.ShowDialog()
}
catch {
    # PowerShell's default "Exception calling 'ShowDialog' with '0' argument(s): <message>" is only
    # the outermost .NET exception's message - WPF rendering failures (XamlParseException in
    # particular) very often carry the real cause several InnerException levels further down, plus
    # a LineNumber/LinePosition pointing at the specific XAML that failed, none of which the default
    # one-liner shows. Walk the whole chain so a crash here is actually diagnosable from the console
    # output alone instead of needing a repro session.
    Write-Host "QumuloMigrate GUI crashed while showing the window:" -ForegroundColor Red
    $ex = $_.Exception
    $depth = 0
    while ($ex) {
        Write-Host ("  [{0}] {1}: {2}" -f $depth, $ex.GetType().FullName, $ex.Message) -ForegroundColor Red
        if ($ex -is [System.Windows.Markup.XamlParseException]) {
            Write-Host ("      at XAML line $($ex.LineNumber), position $($ex.LinePosition)") -ForegroundColor Red
        }
        $ex = $ex.InnerException
        $depth++
    }
    throw
}
