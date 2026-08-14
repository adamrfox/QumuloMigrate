function Invoke-QumuloApi {
    <#
        .SYNOPSIS
        Core REST wrapper for all Qumulo API calls. Every other function in this module funnels
        through here so auth headers, self-signed cert trust, and error handling stay in one place.

        .PARAMETER Connection
        A connection object returned by Connect-QumuloCluster.

        .PARAMETER Method
        HTTP method.

        .PARAMETER Path
        API path beginning with '/', e.g. '/v2/nfs/exports/'.

        .PARAMETER Body
        Optional hashtable/object to serialize as the JSON request body.

        .PARAMETER AllowNotFound
        If set, a 404 response returns $null instead of throwing. Useful for existence checks.

        .PARAMETER TimeoutSec
        Regression: a real run against a real cluster once sat on a single listing call for days
        with the GUI showing nothing but "Listing quotas..." the entire time - not a pagination loop
        (that has its own 500-page cap and would have thrown), but one Invoke-RestMethod call that
        never returned and never errored, because it had no timeout at all. A stalled TCP connection
        with no timeout waits forever; there is no way to tell "still working" from "never coming
        back" without one. Defaults to 60s, generous for a single page of even a large listing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')]
        [string]$Method,

        [Parameter(Mandatory)]
        [string]$Path,

        [object]$Body,

        [switch]$AllowNotFound,

        [int]$TimeoutSec = 60,

        # Internal guard against infinite re-login loops.
        [switch]$IsRetry
    )

    $uri = '{0}{1}' -f $Connection.BaseUri.TrimEnd('/'), $Path

    $headers = @{
        Authorization = 'Bearer {0}' -f $Connection.Token
        Accept        = 'application/json'
    }

    $invokeParams = @{
        Uri         = $uri
        Method      = $Method
        Headers     = $headers
        ErrorAction = 'Stop'
    }
    (Get-QumuloTimeoutParams -TimeoutSec $TimeoutSec).GetEnumerator() | ForEach-Object { $invokeParams[$_.Key] = $_.Value }

    if ($PSBoundParameters.ContainsKey('Body') -and $null -ne $Body) {
        # -InputObject (not piping $Body in) is load-bearing: ConvertTo-Json has a well-known quirk
        # where piping a collection into it collapses a single-element array down to a bare JSON
        # object instead of a 1-element JSON array - confirmed on both PS 5.1 and PS7, it's not
        # version-specific. Several Qumulo endpoints (e.g. POST /v1/files/resolve, used by
        # Resolve-QumuloPath) require an array body even for a single item and reject the collapsed
        # shape with "expected array". -InputObject binds the whole value in one shot regardless of
        # its shape, so an array stays an array and a scalar stays a scalar.
        $invokeParams.Body = (ConvertTo-Json -InputObject $Body -Depth 20 -Compress)
        $invokeParams.ContentType = 'application/json'
    }

    # Self-signed certs are the norm on Qumulo clusters. PS7 has a first-class bypass; PS5.1 needs
    # a ServicePointManager callback, which is process-wide, so it's installed once and left in
    # place rather than toggled per-call.
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $invokeParams.SkipCertificateCheck = $true
    }
    else {
        Set-QumuloLegacyCertificateBypass
    }

    try {
        return Invoke-RestMethod @invokeParams
    }
    catch {
        $statusCode = $null
        if ($_.Exception.PSObject.Properties.Match('Response').Count -gt 0 -and $_.Exception.Response) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }

        if ($statusCode -eq 404 -and $AllowNotFound) {
            return $null
        }

        if ($statusCode -eq 401 -and -not $IsRetry -and $Connection.PSObject.Properties.Match('RefreshCredential').Count -gt 0 -and $Connection.RefreshCredential) {
            Write-Verbose "QumuloMigrate: token expired for $($Connection.ClusterName), re-authenticating."
            $refreshed = Connect-QumuloCluster -ClusterName $Connection.ClusterName -BaseUri $Connection.BaseUri -Credential $Connection.RefreshCredential
            $Connection.Token = $refreshed.Token
            $Connection.ExpiresAt = $refreshed.ExpiresAt
            return Invoke-QumuloApi -Connection $Connection -Method $Method -Path $Path -Body $Body -AllowNotFound:$AllowNotFound -IsRetry
        }

        # Show everything Qumulo sent back, not just .description - several failures on this
        # project turned out to hinge on other fields in the error body (which field/value was
        # rejected, etc.) that a description-only summary silently dropped, costing a full
        # extra round-trip to actually see. Default to the raw text; if it parses as JSON with a
        # .description, lead with that for readability but keep the rest appended, not discarded.
        $detail = $_.ErrorDetails.Message
        if ($detail) {
            try {
                $parsed = $detail | ConvertFrom-Json -ErrorAction Stop
                if ($parsed.description) {
                    $rest = $parsed | Select-Object -Property * -ExcludeProperty description
                    $detail = $parsed.description
                    if ($rest.PSObject.Properties.Count -gt 0) {
                        $detail += ' | ' + (ConvertTo-Json -InputObject $rest -Depth 5 -Compress)
                    }
                }
            }
            catch {
                # Not JSON, or no .description - the raw text set above is already the best we have.
            }
        }

        $message = "Qumulo API call failed: $Method $Path"
        if ($statusCode) { $message += " (HTTP $statusCode)" }
        if ($detail) { $message += " - $detail" }

        throw [System.Exception]::new($message, $_.Exception)
    }
}

function Set-QumuloLegacyCertificateBypass {
    # Windows PowerShell 5.1 has no per-request cert bypass, so this installs a process-wide
    # ServicePointManager callback the first time it's needed. Qumulo clusters commonly run with a
    # self-signed or internally-issued cert, so this is expected/required, not a security downgrade
    # specific to this tool.
    if ($Script:QumuloLegacyCertBypassInstalled) { return }

    # Two things had to be true here, verified directly rather than assumed:
    #
    # 1. The obvious "Add-Type a class with a static Validate() method, then assign
    #    [Class]::Validate directly" pattern fails on at least some Windows PowerShell 5.1 builds
    #    with "Cannot convert ... PSMethod ... to type RemoteCertificateValidationCallback" -
    #    reproduced directly; it is NOT a Constrained Language Mode/AppLocker restriction (it
    #    reproduces in FullLanguage mode too). It's PowerShell's own implicit PSMethod-to-delegate
    #    conversion that's broken here, not the delegate type itself.
    #
    # 2. Swapping the assignment for a plain PowerShell scriptblock (`{ $true }`) "fixes" #1 - the
    #    assignment succeeds - but then fails for real during an actual TLS handshake with "There
    #    is no Runspace available to run scripts in this thread": .NET invokes this callback from
    #    a worker thread with no PowerShell runspace, which a scriptblock body needs and a real
    #    compiled delegate doesn't. This only shows up when a real HTTPS call is made, not on the
    #    assignment itself - confirmed against a real self-signed-cert endpoint.
    #
    # The combination that actually works end-to-end: still compile a real static method via
    # Add-Type (so the callback body is genuine IL, safe to invoke from any thread), but bind it
    # to the delegate explicitly via reflection (Delegate.CreateDelegate) instead of relying on
    # PowerShell's own (here, broken) implicit conversion.
    try {
        Add-Type -TypeDefinition @'
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

public static class QumuloCertPolicy {
    public static bool Validate(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
        return true;
    }
}
'@ -ErrorAction Stop
    }
    catch {
        if ($_.Exception.Message -notlike '*already exists*') {
            throw "QumuloMigrate: could not compile the self-signed-cert workaround needed by Windows PowerShell 5.1 ($_). Try running this from PowerShell 7+ ('pwsh') instead, where -SkipCertificateCheck is used natively and none of this is needed."
        }
        # Otherwise: Add-Type re-run in the same process (e.g. Import-Module -Force during
        # testing) - the type is already compiled and loaded from the first run.
    }

    try {
        $methodInfo = [QumuloCertPolicy].GetMethod('Validate')
        $callback = [System.Delegate]::CreateDelegate([System.Net.Security.RemoteCertificateValidationCallback], $methodInfo)
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $callback
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    }
    catch {
        throw "QumuloMigrate: could not install the self-signed-cert workaround needed by Windows PowerShell 5.1 ($_). Try running this from PowerShell 7+ ('pwsh') instead, where -SkipCertificateCheck is used natively and none of this is needed."
    }

    $Script:QumuloLegacyCertBypassInstalled = $true
}
