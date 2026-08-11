function Invoke-QumuloMigration {
    <#
        .SYNOPSIS
        Convenience wrapper for the common case: connect to both clusters using saved credential
        files, then migrate the selected config type(s) from source to target in one call.

        .DESCRIPTION
        Thin composition of Connect-QumuloCluster (x2) + Import-QumuloConfig (which itself calls
        Export-QumuloConfig internally). For staged/offline migrations, or finer control over
        connections, call those functions directly instead.

        .PARAMETER SourceBaseUri
        Optional: defaults to "https://<SourceClusterName>:8000" if omitted. See Connect-QumuloCluster.

        .PARAMETER TargetBaseUri
        Optional: defaults to "https://<TargetClusterName>:8000" if omitted. See Connect-QumuloCluster.

        .EXAMPLE
        Invoke-QumuloMigration -SourceClusterName old -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
            -TargetClusterName new -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
            -ConfigType All -CreateMissingPaths

        .EXAMPLE
        # Both -BaseUri params omitted -> https://old:8000 and https://new:8000
        Invoke-QumuloMigration -SourceClusterName old -SourceCredentialPath C:\creds\old.cred.xml `
            -TargetClusterName new -TargetCredentialPath C:\creds\new.cred.xml `
            -ConfigType All -CreateMissingPaths
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$SourceClusterName,
        [string]$SourceBaseUri,
        [Parameter(Mandatory)]
        [string]$SourceCredentialPath,

        [Parameter(Mandatory)]
        [string]$TargetClusterName,
        [string]$TargetBaseUri,
        [Parameter(Mandatory)]
        [string]$TargetCredentialPath,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', 'All')]
        [string[]]$ConfigType,

        [switch]$CreateMissingPaths,

        [ValidateSet('Skip', 'Overwrite')]
        [string]$OnConflict = 'Skip',

        [string]$ManifestPath
    )

    $source = Connect-QumuloCluster -ClusterName $SourceClusterName -BaseUri $SourceBaseUri -CredentialPath $SourceCredentialPath
    $target = Connect-QumuloCluster -ClusterName $TargetClusterName -BaseUri $TargetBaseUri -CredentialPath $TargetCredentialPath

    return Import-QumuloConfig -SourceConnection $source -TargetConnection $target -ConfigType $ConfigType `
        -CreateMissingPaths:$CreateMissingPaths -OnConflict $OnConflict -ManifestPath $ManifestPath
}
