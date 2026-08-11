<#
    .SYNOPSIS
    Diagnostic only - dumps raw, unprocessed JSON from any Qumulo API endpoint, bypassing this
    module's own field-name assumptions entirely. Not part of the normal migration workflow.

    .EXAMPLE
    .\Dump-QumuloRaw.ps1 fox-hub C:\creds\hub.xml /v1/files/quotas/

    .EXAMPLE
    .\Dump-QumuloRaw.ps1 -ClusterName fox-hub -CredentialPath C:\creds\hub.xml -Path /v3/snapshots/policies/
#>
param(
    [Parameter(Mandatory, Position = 0)]
    [string]$ClusterName,
    [Parameter(Mandatory, Position = 1)]
    [string]$CredentialPath,
    # Path is positional (3rd) since it's the one you'll actually vary call-to-call; BaseUri is
    # named-only since it's rarely needed and shouldn't eat the 3rd positional slot that Path
    # naturally belongs in.
    [Parameter(Position = 2)]
    [string]$Path = '/v3/snapshots/policies/',
    [string]$BaseUri
)

Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force

$connectParams = @{ ClusterName = $ClusterName; CredentialPath = $CredentialPath }
if ($BaseUri) { $connectParams.BaseUri = $BaseUri }
$conn = Connect-QumuloCluster @connectParams

$module = Get-Module QumuloMigrate
$raw = & $module { param($c, $p) Invoke-QumuloApi -Connection $c -Method GET -Path $p } $conn $Path

$raw | ConvertTo-Json -Depth 8
