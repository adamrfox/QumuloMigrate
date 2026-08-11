function Import-QumuloConfig {
    <#
        .SYNOPSIS
        Creates NFS exports, SMB shares, snapshot policies, and/or quotas on a target cluster,
        sourced either from a live source connection, an object previously returned by
        Export-QumuloConfig, or a JSON file written by it.

        .PARAMETER OnConflict
        What to do when an item with the same natural key (export path / share name / policy name /
        quota directory) already exists on the target. 'Skip' (default) leaves the existing item
        untouched; 'Overwrite' updates it to match the source.

        .PARAMETER CreateMissingPaths
        If the filesystem path a config item refers to doesn't exist on the target, create it
        (including parent directories). Without this, items whose path is missing are skipped and
        reported, not treated as a fatal error.

        .OUTPUTS
        One result object per processed item: ConfigType, Key, Action (Created/Updated/Skipped/Failed),
        Reason. Intended to drive both the console summary and the log/CSV in the CLI wrapper.

        .EXAMPLE
        Import-QumuloConfig -SourceConnection $source -TargetConnection $target -ConfigType All -CreateMissingPaths

        .EXAMPLE
        Import-QumuloConfig -Path .\export.json -TargetConnection $target -ConfigType NfsExports -OnConflict Overwrite
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'FromConnection')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'FromConnection')]
        [pscustomobject]$SourceConnection,

        [Parameter(Mandatory, ParameterSetName = 'FromData')]
        [pscustomobject]$ConfigData,

        [Parameter(Mandatory, ParameterSetName = 'FromFile')]
        [string]$Path,

        [Parameter(Mandatory)]
        [pscustomobject]$TargetConnection,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', 'All')]
        [string[]]$ConfigType,

        [switch]$CreateMissingPaths,

        [ValidateSet('Skip', 'Overwrite')]
        [string]$OnConflict = 'Skip',

        [string]$ManifestPath
    )

    $types = Resolve-QumuloConfigTypeList -ConfigType $ConfigType

    switch ($PSCmdlet.ParameterSetName) {
        'FromConnection' {
            $ConfigData = Export-QumuloConfig -Connection $SourceConnection -ConfigType $types
        }
        'FromFile' {
            if (-not (Test-Path -LiteralPath $Path)) {
                throw "QumuloMigrate: export file not found at '$Path'."
            }
            $ConfigData = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        }
        # 'FromData' uses $ConfigData as-is.
    }

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($type in $types) {
        if (-not $ConfigData.PSObject.Properties.Match($type).Count) {
            continue
        }

        $handler = Get-QumuloConfigTypeHandler -ConfigType $type
        $sourceItems = @($ConfigData.$type)
        if (-not $sourceItems.Count) {
            continue
        }

        Write-Verbose "QumuloMigrate: importing $($sourceItems.Count) $($handler.Label)(s) into '$($TargetConnection.ClusterName)'."

        $existingItems = & $handler.Get -Connection $TargetConnection
        $existingByKey = @{}
        foreach ($existing in $existingItems) {
            # SnapshotPolicies/Quotas key off a derived property (DirectoryPath) that only
            # ConvertToPayload adds - it's never present on the raw item Get- returns. Without
            # resolving it here the same way, every existing item gets a $null key, conflict
            # detection never matches anything, and -OnConflict Overwrite (or even the default
            # Skip) silently never engages for these two types - confirmed against a real cluster:
            # quota creation just kept failing "already exists" instead of skipping or overwriting.
            $keyedItem = if ($handler.ConvertNeedsConnection) {
                & $handler.ConvertToPayload -Connection $TargetConnection -Item $existing
            }
            else {
                $existing
            }
            if (-not $keyedItem) { continue }

            $k = & $handler.GetKey -Item $keyedItem
            # $existingByKey's value stays the *original* $existing (it still has .id, which the
            # converted payload doesn't - that's what Overwrite needs to know what to delete).
            if ($k) { $existingByKey[$k] = $existing }
        }

        foreach ($sourceItem in $sourceItems) {
            $key = & $handler.GetKey -Item $sourceItem
            $result = [pscustomobject]@{
                ConfigType = $type
                Key        = $key
                Action     = $null
                Reason     = $null
            }

            if (-not $key) {
                # A field-name assumption being wrong for this config type (as happened for
                # snapshot policies: 'name' vs the real 'policy_name') shows up as a null key here.
                # Fail this one item clearly rather than crash the whole run indexing a hashtable
                # with a null key ("Index operation failed; the array index evaluated to null") -
                # confusing, and unrelated-looking to the actual cause.
                $result.Action = 'Failed'
                $result.Reason = 'Could not determine a natural key for this item (unexpected API response shape) - see GitHub issue / report to maintainer.'
                $results.Add($result)
                Write-Warning "QumuloMigrate: skipped a $($handler.Label) with no resolvable key - its source item didn't have the expected identifying field."
                continue
            }

            try {
                $conflict = $existingByKey[$key]

                if ($conflict -and $OnConflict -eq 'Skip') {
                    $result.Action = 'Skipped'
                    $result.Reason = 'Already exists on target'
                    $results.Add($result)
                    Write-Warning "QumuloMigrate: $($handler.Label) '$key' already exists on target — skipped (use -OnConflict Overwrite to change this)."
                    continue
                }

                if ($conflict -and $OnConflict -eq 'Overwrite') {
                    if (-not $PSCmdlet.ShouldProcess($key, "Update $($handler.Label) on target")) {
                        $result.Action = 'Skipped'
                        $result.Reason = 'WhatIf'
                        $results.Add($result)
                        continue
                    }
                    Remove-QumuloManifestEntry -ClusterName $TargetConnection.ClusterName -ConfigType $type -Id $conflict.id -ManifestPath $ManifestPath -ErrorAction SilentlyContinue
                    & $handler.Remove -Connection $TargetConnection -Id $conflict.id -DisplayName $key -Confirm:$false | Out-Null
                }

                $created = & $handler.New -Connection $TargetConnection -Payload $sourceItem -CreateMissingPaths:$CreateMissingPaths

                if (-not $created) {
                    # New-Qumulo* returns $null both for -WhatIf (ShouldProcess declined) and for a
                    # non-fatal "path missing, CreateMissingPaths not set" skip — both already
                    # logged a warning/message at the point of decision, so just record the outcome.
                    $result.Action = 'Skipped'
                    $result.Reason = if ($WhatIfPreference) { 'WhatIf' } else { 'Path missing or precondition not met' }
                    $results.Add($result)
                    continue
                }

                Add-QumuloManifestEntry -ClusterName $TargetConnection.ClusterName -ConfigType $type -Id $created.id -Key $key -ManifestPath $ManifestPath

                $result.Action = if ($conflict) { 'Updated' } else { 'Created' }
                $results.Add($result)
            }
            catch {
                $result.Action = 'Failed'
                $result.Reason = $_.Exception.Message
                $results.Add($result)
                Write-Warning "QumuloMigrate: failed to migrate $($handler.Label) '$key': $_"
            }
        }
    }

    return $results
}
