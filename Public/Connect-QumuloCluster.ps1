function Connect-QumuloCluster {
    <#
        .SYNOPSIS
        Authenticates to a Qumulo cluster's REST API and returns a connection object used by every
        other function in this module.

        .DESCRIPTION
        Supports either username/password login (POST /v1/session/login, yielding a bearer token
        valid ~10 hours) or a pre-issued Qumulo access token. Exactly one of -Credential,
        -CredentialPath, or -AccessToken must be supplied.

        .PARAMETER BaseUri
        e.g. https://qumulo-old.contoso.com:8000. Optional: if omitted, defaults to
        "https://<ClusterName>:8000" - i.e. -ClusterName is assumed to also be a resolvable
        hostname. Pass -BaseUri explicitly whenever the cluster's hostname/VIP doesn't match its
        friendly name.

        .PARAMETER CredentialPath
        Path to a credential file created by New-QumuloCredential.

        .EXAMPLE
        Connect-QumuloCluster -ClusterName source -BaseUri https://qumulo-old.contoso.com:8000 -CredentialPath C:\creds\source.cred.xml

        .EXAMPLE
        # -BaseUri omitted -> defaults to https://qumulo-new:8000
        Connect-QumuloCluster -ClusterName qumulo-new -AccessToken $token
    #>
    [CmdletBinding(DefaultParameterSetName = 'CredentialPath')]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [Parameter()]
        [string]$BaseUri,

        [Parameter(Mandatory, ParameterSetName = 'CredentialPath')]
        [string]$CredentialPath,

        [Parameter(Mandatory, ParameterSetName = 'Credential')]
        [pscredential]$Credential,

        [Parameter(Mandatory, ParameterSetName = 'AccessToken')]
        [string]$AccessToken
    )

    if (-not $BaseUri) {
        # $BaseUri arrives here as an empty string, not just $null, whenever a caller (e.g. the CLI
        # wrapper) forwards its own unset -BaseUri-typed parameter through by name - PowerShell
        # coerces $null into "" at that binding, which still counts as "a value was passed" for
        # attribute-based validation. That's why this is a plain if-check in the body rather than a
        # [ValidatePattern] attribute: an attribute would run (and reject "") before this default
        # ever gets a chance to apply.
        $BaseUri = "https://${ClusterName}:8000"
        Write-Verbose "QumuloMigrate: -BaseUri not specified, assuming '$ClusterName' is also the hostname -> '$BaseUri'."
    }
    elseif ($BaseUri -notmatch '^https://') {
        throw "QumuloMigrate: -BaseUri must start with https:// (got '$BaseUri')."
    }
    $normalizedBaseUri = $BaseUri.TrimEnd('/')

    if ($PSCmdlet.ParameterSetName -eq 'AccessToken') {
        # Access tokens (qqq_...) are used as-is; the API distinguishes them from session bearer
        # tokens by prefix, so no separate login call is needed and there's nothing to refresh.
        return [pscustomobject]@{
            ClusterName      = $ClusterName
            BaseUri          = $normalizedBaseUri
            Token            = $AccessToken
            ExpiresAt        = $null
            RefreshCredential = $null
        }
    }

    if ($PSCmdlet.ParameterSetName -eq 'CredentialPath') {
        if (-not (Test-Path -LiteralPath $CredentialPath)) {
            throw "QumuloMigrate: credential file not found at '$CredentialPath'. Create one with New-QumuloCredential first."
        }
        if (Test-Path -LiteralPath $CredentialPath -PathType Container) {
            throw "QumuloMigrate: -CredentialPath '$CredentialPath' is a directory, not the credential file itself. Point it at the specific .cred.xml file New-QumuloCredential created, e.g. '$($CredentialPath.TrimEnd('\','/'))\$ClusterName.cred.xml'."
        }
        $Credential = Import-Clixml -LiteralPath $CredentialPath
    }

    $loginBody = @{
        username = $Credential.UserName
        password = $Credential.GetNetworkCredential().Password
    }

    $connection = [pscustomobject]@{
        ClusterName       = $ClusterName
        BaseUri           = $normalizedBaseUri
        Token             = $null
        ExpiresAt         = $null
        RefreshCredential = $Credential
    }

    if ($PSVersionTable.PSVersion.Major -lt 6) {
        Set-QumuloLegacyCertificateBypass
    }

    $invokeParams = @{
        Uri         = "$normalizedBaseUri/v1/session/login"
        Method      = 'POST'
        Body        = ($loginBody | ConvertTo-Json -Compress)
        ContentType = 'application/json'
        ErrorAction = 'Stop'
    }
    # See the matching comments in Invoke-QumuloApi / Get-QumuloTimeoutParams: no timeout means a
    # stalled connection hangs forever with no way to distinguish "still trying" from "never coming
    # back" - this call doesn't go through Invoke-QumuloApi (there's no session token yet to send),
    # so it needs the same treatment applied directly here.
    (Get-QumuloTimeoutParams -TimeoutSec 60).GetEnumerator() | ForEach-Object { $invokeParams[$_.Key] = $_.Value }
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $invokeParams.SkipCertificateCheck = $true
    }

    try {
        $response = Invoke-RestMethod @invokeParams
    }
    catch {
        throw "QumuloMigrate: login to '$ClusterName' ($normalizedBaseUri) failed: $_"
    }

    $connection.Token = $response.bearer_token
    $connection.ExpiresAt = (Get-Date).AddHours(10)

    Write-Verbose "QumuloMigrate: connected to '$ClusterName' as $($Credential.UserName)."
    return $connection
}
