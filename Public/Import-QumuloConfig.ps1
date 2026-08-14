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

        .PARAMETER IncludeKeys
        Restricts the run to source items whose natural key is in this list - everything else is
        recorded as Action=Skipped/Reason='Deselected in UI' rather than processed. Meant for a GUI
        (or any caller) that lets a user narrow a run below whole-config-type granularity; omit it
        (the default, $null) to process every source item, matching the CLI's existing behavior.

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

        [string]$ManifestPath,

        [string[]]$IncludeKeys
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

        # See Get-QumuloExistingByKey's own notes for why this can't just call $handler.Get and key
        # off the raw item - SnapshotPolicies/Quotas need the ConvertToPayload round-trip first.
        $existingByKey = Get-QumuloExistingByKey -Handler $handler -Connection $TargetConnection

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

            if ($null -ne $IncludeKeys -and $key -notin $IncludeKeys) {
                $result.Action = 'Skipped'
                $result.Reason = 'Deselected in UI'
                $results.Add($result)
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

    Write-Progress -Activity 'QumuloMigrate' -Completed

    # Write-Output -NoEnumerate, not `return $results`: a bare `return`/pipeline output of an
    # IEnumerable gets unrolled item-by-item, so a run with exactly one result reassembles on the
    # caller's side as a single bare PSCustomObject instead of a 1-element collection. PowerShell 7+
    # masks this - it added a synthetic .Count/.Length on every object, scalars included, so
    # $results.Count still reads 1 - but Windows PowerShell 5.1 has no such fallback: $results.Count
    # on that bare object is $null, silently falsy, and callers like the CLI wrapper's
    # `if ($results -and $results.Count)` skip the summary/CSV entirely for a single-item run.
    # Confirmed by running the test suite under Windows PowerShell 5.1, where PS7 had been masking it.
    Write-Output -NoEnumerate $results
}
