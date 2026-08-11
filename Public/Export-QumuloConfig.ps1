function Export-QumuloConfig {
    <#
        .SYNOPSIS
        Pulls NFS exports, SMB shares, snapshot policies, and/or quotas from a source cluster and
        returns them as portable, normalized objects (source-cluster-specific IDs stripped/resolved
        to paths). Optionally writes the result to a JSON file for a later, offline
        Import-QumuloConfig run.

        .PARAMETER ConfigType
        One or more of 'NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', or 'All'.

        .PARAMETER Path
        If given, the exported config is also written to this file as JSON.

        .EXAMPLE
        $config = Export-QumuloConfig -Connection $source -ConfigType All

        .EXAMPLE
        Export-QumuloConfig -Connection $source -ConfigType NfsExports, SmbShares -Path .\export.json
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', 'All')]
        [string[]]$ConfigType,

        [string]$Path
    )

    $types = Resolve-QumuloConfigTypeList -ConfigType $ConfigType
    $result = [ordered]@{
        SourceCluster = $Connection.ClusterName
        ExportedAt    = (Get-Date).ToString('o')
    }

    foreach ($type in $types) {
        $handler = Get-QumuloConfigTypeHandler -ConfigType $type
        Write-Verbose "QumuloMigrate: exporting $($handler.Label)s from '$($Connection.ClusterName)'."

        $items = & $handler.Get -Connection $Connection
        $payloads = foreach ($item in $items) {
            # Belt-and-suspenders: Get-Qumulo<Type> already filters nulls via
            # ConvertTo-QumuloEntryList, but a null here would otherwise fail to bind to
            # ConvertToPayload's mandatory -Item parameter with a confusing error, so skip
            # defensively rather than trust every caller upstream got that right.
            if ($null -eq $item) { continue }

            if ($handler.ConvertNeedsConnection) {
                & $handler.ConvertToPayload -Connection $Connection -Item $item
            }
            else {
                & $handler.ConvertToPayload -Item $item
            }
        }

        $result[$type] = @($payloads | Where-Object { $_ })
        Write-Verbose "QumuloMigrate: exported $($result[$type].Count) $($handler.Label)(s)."
    }

    $output = [pscustomobject]$result

    if ($Path) {
        if (Test-Path -LiteralPath $Path -PathType Container) {
            throw "QumuloMigrate: -Path '$Path' is a directory, not a file to write. Point it at a filename, e.g. '$($Path.TrimEnd('\','/'))\export.json'."
        }
        $output | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $Path -Encoding utf8
        Write-Host "Exported config from '$($Connection.ClusterName)' to $Path" -ForegroundColor Green
    }

    return $output
}
