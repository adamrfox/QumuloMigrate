function Get-QumuloConfigPreview {
    <#
        .SYNOPSIS
        Discovers what an Import-QumuloConfig run would find, without changing anything: one row
        per source item, tagged New or Conflict against the target's existing config.

        .DESCRIPTION
        This is the same discovery Import-QumuloConfig already does internally (source items vs.
        the target's existing-item-by-key map) surfaced as data instead of being folded into a
        create/skip/overwrite decision. Meant for a caller - a GUI, in particular - that wants to
        show a user what's about to happen and let them narrow it (see -IncludeKeys on
        Export-/Import-/Remove-QumuloConfig) before committing to a run.

        A row's Status is deliberately just 'New' or 'Conflict', not 'Update' - what happens to a
        conflicting item depends on -OnConflict, which this function doesn't take an opinion on;
        it only reports whether the key already exists on the target.

        .PARAMETER SourceConnection
        Pull source items live from this connection. Mutually exclusive with -ConfigData/-Path.

        .PARAMETER ConfigData
        Use an already-fetched bundle (as returned by Export-QumuloConfig) instead of connecting.

        .PARAMETER Path
        Read a previously exported JSON file instead of connecting.

        .PARAMETER TargetConnection
        Where to check for conflicts.

        .OUTPUTS
        One object per source item: ConfigType, Label, Key, Status ('New'|'Conflict'|'Invalid'), Item
        (the raw source payload, for a caller that wants to pass selected items on to Import-QumuloConfig
        via -IncludeKeys). 'Invalid' means the item had no resolvable natural key - Import-QumuloConfig
        would fail this same item with Action='Failed'.

        .EXAMPLE
        Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType All

        .EXAMPLE
        Get-QumuloConfigPreview -Path .\export.json -TargetConnection $target -ConfigType NfsExports
    #>
    [CmdletBinding(DefaultParameterSetName = 'FromConnection')]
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
        [string[]]$ConfigType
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

    $rows = [System.Collections.Generic.List[object]]::new()

    foreach ($type in $types) {
        if (-not $ConfigData.PSObject.Properties.Match($type).Count) {
            continue
        }

        $handler = Get-QumuloConfigTypeHandler -ConfigType $type
        $sourceItems = @($ConfigData.$type)
        if (-not $sourceItems.Count) {
            continue
        }

        $existingByKey = Get-QumuloExistingByKey -Handler $handler -Connection $TargetConnection

        foreach ($sourceItem in $sourceItems) {
            $key = & $handler.GetKey -Item $sourceItem
            $status = if (-not $key) { 'Invalid' } elseif ($existingByKey.ContainsKey($key)) { 'Conflict' } else { 'New' }

            $rows.Add([pscustomobject]@{
                ConfigType = $type
                Label      = $handler.Label
                Key        = $key
                Status     = $status
                Item       = $sourceItem
            })
        }
    }

    Write-Progress -Activity 'QumuloMigrate' -Completed

    # See the matching comment in Import-QumuloConfig: -NoEnumerate keeps a single-row preview a
    # real 1-element collection (with a working .Count) on Windows PowerShell 5.1 too, not just PS7+.
    Write-Output -NoEnumerate $rows
}
