<#
    .SYNOPSIS
    Background-runspace + thread-safe-queue plumbing the GUI uses to call QumuloMigrate module
    functions without freezing the WPF window.

    .DESCRIPTION
    WPF's UI thread locks up solid the instant anything on it blocks - a real migration run against
    a real cluster can take minutes. Every module call the GUI makes (Connect-QumuloCluster,
    Get-QumuloConfigPreview, Import-/Export-/Remove-QumuloConfig) therefore runs on a separate
    PowerShell runspace, in its own process-local thread. The runspace never touches a WPF object
    directly - doing so throws "the calling thread cannot access this object because a different
    thread owns it". Instead it only ever writes plain data onto a ConcurrentQueue; a
    DispatcherTimer on the UI thread drains that queue on its own schedule and is the only thing
    that ever updates a control.

    Three functions, dot-sourced by the GUI entry point:
      Start-QumuloGuiJob    - kicks off work on a new runspace, returns a job handle immediately.
      Receive-QumuloGuiJob  - non-blocking: drains whatever messages are waiting, call this from a
                               DispatcherTimer tick.
      Stop-QumuloGuiJob     - disposes the runspace/PowerShell instance once a job is done. Safe to
                               call more than once.

    A job message is one of:
      @{ Type = 'Progress'; Message = <string> }              - one log line
      @{ Type = 'Result';   Data = <whatever the work returned> }
      @{ Type = 'Error';    Message = <string> }
      @{ Type = 'Done' }                                       - always last; the signal to stop
                                                                  polling and call Stop-QumuloGuiJob
#>

function Start-QumuloGuiJob {
    <#
        .SYNOPSIS
        Runs -Work (a scriptblock that calls into the QumuloMigrate module) on a background
        runspace and returns immediately with a job handle.

        .PARAMETER Work
        A scriptblock taking one positional parameter, $Params (a hashtable), and a second, $Report
        (a scriptblock of one string argument the work can call for a progress line, e.g.
        `& $Report "Connected to fox-hub"`). Whatever -Work returns becomes the job's Result message.
        -Work must not reference any variable from the caller's scope - the runspace it executes on
        shares no state with the UI thread. Everything it needs must come through -Params.

        .PARAMETER Params
        Hashtable passed to -Work as its first argument.

        .PARAMETER ModulePath
        Path to QumuloMigrate.psd1, imported inside the new runspace before -Work runs.

        .OUTPUTS
        A job handle object (PowerShell/Handle/Queue/Runspace) to pass to Receive-QumuloGuiJob and
        Stop-QumuloGuiJob.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Work,

        [hashtable]$Params = @{},

        [Parameter(Mandatory)]
        [string]$ModulePath
    )

    $queue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('Queue', $queue)
    $runspace.SessionStateProxy.SetVariable('ModulePath', $ModulePath)

    $ps = [powershell]::Create()
    $ps.Runspace = $runspace

    # This wrapper - not -Work itself - is what actually runs on the new runspace. It owns the
    # try/finally that guarantees a Done message always gets posted (so the UI timer always has a
    # way to know to stop polling and clean up), even if -Work throws or the module fails to import.
    $wrapper = {
        param($WorkSource, $WorkParams, $ModulePath)

        function Write-QumuloGuiProgress {
            param([Parameter(Mandatory)][string]$Message)
            $Queue.Enqueue([pscustomobject]@{ Type = 'Progress'; Message = $Message })
        }

        try {
            Import-Module -Name $ModulePath -Force -ErrorAction Stop

            # Regression, confirmed against real clusters: -Work is re-parsed from its own source
            # text here, not invoked as the original scriptblock object handed to Start-QumuloGuiJob.
            # A scriptblock keeps resolving commands against whatever runspace it was *created* in,
            # not the one it's *executing* on - so passing the original object across runspaces and
            # invoking it here still works, but every single command inside it (all the way down
            # through Connect-QumuloCluster, Get-QumuloNfsExport, Invoke-QumuloApi, Invoke-RestMethod)
            # pays severe cross-runspace resolution overhead on every call. Measured directly: listing
            # 501 NFS exports, 0.44s called normally, took 145s this way - and it compounds with every
            # nested call a real Migrate/Backout/Export/Import run makes, which is almost certainly
            # what "several minutes to list ~500 items" and part of the original multi-day hang
            # actually were. [scriptblock]::Create(), run from inside this runspace's own pipeline,
            # binds the freshly-parsed block to *this* runspace instead - it cannot see the caller's
            # variables at all (not even by accident), which is why -Work's contract has always been
            # "everything it needs comes through -Params" rather than closing over outer state.
            $workBlock = [scriptblock]::Create($WorkSource)

            $report = { param([string]$Message) Write-QumuloGuiProgress -Message $Message }
            $result = & $workBlock $WorkParams $report
            $Queue.Enqueue([pscustomobject]@{ Type = 'Result'; Data = $result })
        }
        catch {
            $Queue.Enqueue([pscustomobject]@{ Type = 'Error'; Message = $_.Exception.Message })
        }
        finally {
            $Queue.Enqueue([pscustomobject]@{ Type = 'Done' })
        }
    }

    [void]$ps.AddScript($wrapper).AddArgument($Work.ToString()).AddArgument($Params).AddArgument($ModulePath)
    $handle = $ps.BeginInvoke()

    return [pscustomobject]@{
        PowerShell     = $ps
        Handle         = $handle
        Queue          = $queue
        Runspace       = $runspace
        # Index into $ps.Streams.Progress already reported to the caller - see Receive-QumuloGuiJob.
        ProgressCursor = 0
    }
}

function Receive-QumuloGuiJob {
    <#
        .SYNOPSIS
        Non-blocking drain of every message currently waiting on a job's queue. Call this from a
        DispatcherTimer tick; it returns immediately whether or not anything is waiting.

        .DESCRIPTION
        Drains two separate sources, oldest-first from each:

        1. The job's own Queue - the coarse, hand-written 'Progress'/'Result'/'Error'/'Done'
           messages -Work posted directly via the $Report scriptblock it was handed.
        2. $Job.PowerShell.Streams.Progress - every Write-Progress record the module code itself
           emitted while running (page-by-page listings, per-item path resolution for
           SnapshotPolicies/Quotas, etc.), which is what actually gets granular during a slow
           discovery step. PowerShell already streams these out of a background pipeline into this
           collection safely readable from the calling thread while the pipeline is still running -
           no extra plumbing needed in the module code beyond calling Write-Progress normally.

        .OUTPUTS
        Zero or more message objects, oldest first. Always call this against $job.Handle.IsCompleted
        too - a 'Done' message and the handle completing are reported at almost the same instant,
        but the message is what carries the terminal Result/Error, so drain it before deciding the
        job is finished.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Job
    )

    $messages = [System.Collections.Generic.List[object]]::new()
    $item = $null
    while ($Job.Queue.TryDequeue([ref]$item)) {
        $messages.Add($item)
    }

    $progressRecords = @($Job.PowerShell.Streams.Progress)
    for ($i = $Job.ProgressCursor; $i -lt $progressRecords.Count; $i++) {
        $record = $progressRecords[$i]
        if ($record.RecordType -eq [System.Management.Automation.ProgressRecordType]::Completed) { continue }
        $text = if ($record.StatusDescription) { $record.StatusDescription } else { $record.Activity }
        if ($text) { $messages.Add([pscustomobject]@{ Type = 'Progress'; Message = $text }) }
    }
    $Job.ProgressCursor = $progressRecords.Count

    Write-Output -NoEnumerate $messages
}

function Stop-QumuloGuiJob {
    <#
        .SYNOPSIS
        Releases a job's PowerShell instance and runspace. Safe to call more than once, and safe to
        call before the job is actually done (it does not cancel in-flight work - it only cleans up
        after EndInvoke returns, so call this once a 'Done' message has been received).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Job
    )

    try {
        if ($Job.Handle -and -not $Job.Handle.IsCompleted) {
            # Job.PowerShell.Stop() would abort mid-call, which can leave a REST call half-sent;
            # EndInvoke() instead just blocks briefly for the already-enqueued Done to actually
            # finish, since Stop-QumuloGuiJob is only ever called after Done was already observed.
            [void]$Job.PowerShell.EndInvoke($Job.Handle)
        }
    }
    catch {
        # Already surfaced via the Error message on the queue - nothing new to report here.
    }
    finally {
        $Job.PowerShell.Dispose()
        $Job.Runspace.Close()
        $Job.Runspace.Dispose()
    }
}
