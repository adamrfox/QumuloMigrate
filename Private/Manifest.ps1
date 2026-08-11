function Get-QumuloManifestPath {
    <#
        .SYNOPSIS
        Resolves the on-disk path for a target cluster's migration manifest — the record of what
        this tool has created there, used by Remove-QumuloConfig -Scope Tracked so backout doesn't
        touch config it didn't create.

        .NOTES
        One manifest file per target cluster, keyed by cluster name, stored under the module's
        data directory unless -ManifestPath overrides it. Safe to version-control or back up
        alongside the rest of the migration tooling.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [string]$ManifestPath
    )

    if ($ManifestPath) { return $ManifestPath }

    $dataDir = Join-Path -Path $HOME -ChildPath '.qumulo-migrate'
    if (-not (Test-Path -LiteralPath $dataDir)) {
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    }

    $safeName = $ClusterName -replace '[^A-Za-z0-9_.-]', '_'
    return Join-Path -Path $dataDir -ChildPath "$safeName.manifest.json"
}

function Get-QumuloManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [string]$ManifestPath
    )

    $path = Get-QumuloManifestPath -ClusterName $ClusterName -ManifestPath $ManifestPath

    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{
            ClusterName = $ClusterName
            Entries     = @()
        }
    }

    $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json

    # Normalize Entries to a real array — ConvertFrom-Json collapses a single-item array to a
    # scalar, which breaks callers that assume it's always enumerable.
    $entries = @($raw.Entries)

    return [pscustomobject]@{
        ClusterName = $raw.ClusterName
        Entries     = $entries
    }
}

function Add-QumuloManifestEntry {
    <#
        .SYNOPSIS
        Records that this tool created a given config item on the target, so a later
        'Remove-QumuloConfig -Scope Tracked' knows it's safe to remove.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas')]
        [string]$ConfigType,

        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [string]$Key,

        [string]$ManifestPath
    )

    $path = Get-QumuloManifestPath -ClusterName $ClusterName -ManifestPath $ManifestPath
    $manifest = Get-QumuloManifest -ClusterName $ClusterName -ManifestPath $ManifestPath

    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($e in $manifest.Entries) {
        # Replace any prior entry for the same (type, id) rather than duplicating it.
        if ($e.ConfigType -eq $ConfigType -and $e.Id -eq $Id) { continue }
        $entries.Add($e)
    }
    $entries.Add([pscustomobject]@{
        ConfigType = $ConfigType
        Id         = $Id
        Key        = $Key
        MigratedAt = (Get-Date).ToString('o')
    })

    [pscustomobject]@{
        ClusterName = $ClusterName
        Entries     = $entries
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
}

function Remove-QumuloManifestEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas')]
        [string]$ConfigType,

        [Parameter(Mandatory)]
        [string]$Id,

        [string]$ManifestPath
    )

    $path = Get-QumuloManifestPath -ClusterName $ClusterName -ManifestPath $ManifestPath
    $manifest = Get-QumuloManifest -ClusterName $ClusterName -ManifestPath $ManifestPath

    $remaining = @($manifest.Entries | Where-Object { -not ($_.ConfigType -eq $ConfigType -and $_.Id -eq $Id) })

    [pscustomobject]@{
        ClusterName = $ClusterName
        Entries     = $remaining
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
}
