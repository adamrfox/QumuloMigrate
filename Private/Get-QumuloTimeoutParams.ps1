function Get-QumuloTimeoutParams {
    <#
        .SYNOPSIS
        Returns the splattable hashtable fragment that gives Invoke-RestMethod a timeout, on
        whichever parameter name this PowerShell build actually supports.

        .DESCRIPTION
        Invoke-RestMethod's timeout parameter isn't stable across versions: Windows PowerShell 5.1
        and most PowerShell 7 releases take a single -TimeoutSec. A newer PowerShell build
        (confirmed: 7.6.4, encountered directly during this project) replaced it with
        -ConnectionTimeoutSeconds/-OperationTimeoutSeconds instead and no longer accepts -TimeoutSec
        at all - passing it there throws "a parameter cannot be found that matches parameter name",
        not a silent no-op. Detected once via Get-Command and cached, rather than assumed either
        way: guessing -TimeoutSec breaks every real call outright on the newer surface; guessing the
        newer names breaks it on the older one. This is exactly the kind of gap Pester's cmdlet
        mocking doesn't catch on its own - Mock accepted -TimeoutSec silently even where the real
        cmdlet would have rejected it, which is how the regression test for this passed while a real
        (unmocked) call would have failed outright. See Tests\Get-QumuloTimeoutParams.Tests.ps1,
        which checks against the real Invoke-RestMethod signature rather than assuming one shape.

        .PARAMETER TimeoutSec
        The timeout, in seconds, to apply regardless of which parameter name ends up carrying it.

        .OUTPUTS
        A hashtable with either one key (TimeoutSec) or two (ConnectionTimeoutSeconds and
        OperationTimeoutSeconds, both set to the same value - "time to connect" and "time for the
        whole call" don't need to differ here), ready to merge into a splat hashtable.
    #>
    [CmdletBinding()]
    param(
        [int]$TimeoutSec = 60
    )

    if ($null -eq $Script:QumuloRestMethodHasTimeoutSec) {
        $Script:QumuloRestMethodHasTimeoutSec = [bool](Get-Command -Name Invoke-RestMethod).Parameters.ContainsKey('TimeoutSec')
    }

    if ($Script:QumuloRestMethodHasTimeoutSec) {
        return @{ TimeoutSec = $TimeoutSec }
    }

    return @{
        ConnectionTimeoutSeconds = $TimeoutSec
        OperationTimeoutSeconds  = $TimeoutSec
    }
}
