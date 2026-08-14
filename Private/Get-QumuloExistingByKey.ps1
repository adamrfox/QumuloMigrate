function Get-QumuloExistingByKey {
    <#
        .SYNOPSIS
        Lists a target cluster's existing items for one config type and returns them as a
        hashtable keyed by natural key (export path / share name / policy name / quota directory).

        .DESCRIPTION
        Extracted from Import-QumuloConfig, which needs this exact logic to detect conflicts, and
        now also used by Get-QumuloConfigPreview, which needs the same conflict detection to render
        it up front instead of after the fact. Keeping it in one place matters here specifically:
        SnapshotPolicies/Quotas key off a derived property (DirectoryPath) that only ConvertToPayload
        adds - it's never present on the raw item Get- returns. Every caller has to resolve it the
        same way or conflict detection silently never engages for those two types (confirmed against
        a real cluster: quota creation just kept failing "already exists" instead of skipping or
        overwriting, before this was centralized).

        .PARAMETER Handler
        A handler object from Get-QumuloConfigTypeHandler.

        .OUTPUTS
        A hashtable: key -> the *original* (unconverted) existing item, which still has .id - that's
        what a caller doing an overwrite/delete needs; the converted payload doesn't carry it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Handler,

        [Parameter(Mandatory)]
        [pscustomobject]$Connection
    )

    $existingItems = & $Handler.Get -Connection $Connection
    $existingByKey = @{}

    # See the matching comment in Export-QumuloConfig: this is the other half of the same
    # per-item-network-call cost for SnapshotPolicies/Quotas, just running against the target
    # instead of the source.
    $itemIndex = 0
    $itemTotal = $existingItems.Count

    foreach ($existing in $existingItems) {
        $itemIndex++
        $keyedItem = if ($Handler.ConvertNeedsConnection) {
            Write-Progress -Activity 'QumuloMigrate' -Status "Checking $($Handler.Label) $itemIndex of $itemTotal on '$($Connection.ClusterName)'..." -PercentComplete ([int](100 * $itemIndex / [Math]::Max($itemTotal, 1)))
            & $Handler.ConvertToPayload -Connection $Connection -Item $existing
        }
        else {
            $existing
        }
        if (-not $keyedItem) { continue }

        $k = & $Handler.GetKey -Item $keyedItem
        if ($k) { $existingByKey[$k] = $existing }
    }

    return $existingByKey
}
