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

        .PARAMETER IncludeKeys
        Restricts the export to items whose natural key is in this list; everything else is left
        out of the result entirely. Meant for a GUI (or any caller) that lets a user narrow what
        gets written below whole-config-type granularity; omit it (the default, $null) to export
        every item, matching this function's existing behavior.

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

        [string]$Path,

        [string[]]$IncludeKeys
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

        # SnapshotPolicies/Quotas resolve their directory path with one extra REST call *per item*
        # (ConvertNeedsConnection) - on a cluster with dozens of quotas that's dozens of sequential
        # round trips with nothing else to show for it, which is exactly what read as "stuck" rather
        # than "working" from the GUI. The per-page progress in Get-QumuloPaginatedList doesn't cover
        # this part at all, so it gets its own counter here.
        $itemIndex = 0
        $itemTotal = $items.Count
        $payloads = foreach ($item in $items) {
            # Belt-and-suspenders: Get-Qumulo<Type> already filters nulls via
            # ConvertTo-QumuloEntryList, but a null here would otherwise fail to bind to
            # ConvertToPayload's mandatory -Item parameter with a confusing error, so skip
            # defensively rather than trust every caller upstream got that right.
            if ($null -eq $item) { continue }

            $itemIndex++
            $payload = if ($handler.ConvertNeedsConnection) {
                Write-Progress -Activity 'QumuloMigrate' -Status "Resolving $($handler.Label) path $itemIndex of $itemTotal on '$($Connection.ClusterName)'..." -PercentComplete ([int](100 * $itemIndex / [Math]::Max($itemTotal, 1)))
                & $handler.ConvertToPayload -Connection $Connection -Item $item
            }
            else {
                & $handler.ConvertToPayload -Item $item
            }
            if (-not $payload) { continue }

            if ($null -ne $IncludeKeys) {
                $key = & $handler.GetKey -Item $payload
                if ($key -notin $IncludeKeys) { continue }
            }

            $payload
        }

        $result[$type] = @($payloads | Where-Object { $_ })
        Write-Verbose "QumuloMigrate: exported $($result[$type].Count) $($handler.Label)(s)."
    }

    Write-Progress -Activity 'QumuloMigrate' -Completed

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
