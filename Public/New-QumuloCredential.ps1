function New-QumuloCredential {
    <#
        .SYNOPSIS
        Prompts for a Qumulo cluster's username/password (or takes one via -Credential) and saves
        it to an encrypted file, so Connect-QumuloCluster can be used non-interactively afterward.

        .DESCRIPTION
        Uses Export-CliXml, which encrypts the password with Windows DPAPI bound to the current
        user + machine. The resulting file is only usable by the same Windows account on the same
        machine it was created on — it cannot be copied to another host or user profile and
        decrypted there. That's a deliberate tradeoff for "no plaintext secrets on disk" over
        portability; if the migration needs to run from a different host, re-run this there.

        .EXAMPLE
        New-QumuloCredential -ClusterName source -Path C:\creds\source.cred.xml

        .EXAMPLE
        New-QumuloCredential -ClusterName target -Path C:\creds\target.cred.xml -Credential (Get-Credential)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [Parameter(Mandatory)]
        [string]$Path,

        [pscredential]$Credential
    )

    if (-not $Credential) {
        $Credential = Get-Credential -Message "Credentials for Qumulo cluster '$ClusterName'"
    }

    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $Credential | Export-Clixml -LiteralPath $Path
    Write-Host "Saved encrypted credential for '$ClusterName' to $Path" -ForegroundColor Green
}
