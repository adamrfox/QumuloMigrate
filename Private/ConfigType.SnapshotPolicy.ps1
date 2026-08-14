function Get-QumuloSnapshotPolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection
    )

    return Get-QumuloPaginatedList -Connection $Connection -Path '/v3/snapshots/policies/' -ActivityLabel 'snapshot policies'
}

function Get-QumuloSnapshotPolicyKey {
    # Confirmed against a real cluster: the display-name field is 'policy_name', not 'name'. Unique
    # per cluster and how an admin would identify a policy, so it's the natural key — the directory
    # path is carried separately as DirectoryPath (see ConvertTo-QumuloSnapshotPolicyPayload) since
    # that's what actually has to match up across clusters.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)
    return $Item.policy_name
}

function ConvertTo-QumuloSnapshotPolicyPayload {
    <#
        .SYNOPSIS
        Normalizes a source snapshot policy into a payload for the target, resolving the policy's
        directory ID (source-cluster-specific, not portable) to its path so the target side can
        re-resolve/create the matching directory there.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [pscustomobject]$Item
    )

    $directoryPath = $null
    if ($Item.source_file_id) {
        $attrs = Get-QumuloFileAttributesById -Connection $Connection -Id $Item.source_file_id
        $directoryPath = $attrs.path
    }

    if (-not $directoryPath) {
        Write-Warning "QumuloMigrate: could not resolve the source directory for snapshot policy '$($Item.policy_name)' — skipping."
        return $null
    }

    # id (the policy's own id) and source_file_id (source-cluster-specific directory reference,
    # replaced with DirectoryPath below) are server-assigned/source-specific and dropped, matching
    # every other config type. lock_key_ref - confirmed present on a real policy, currently null in
    # testing - looks like a pointer to a source-cluster-specific lock/snapshot resource by name
    # alone, not portable config, so it's dropped too rather than resent; worth revisiting if a
    # locked policy needs migrating and the target rejects/ignores its absence unexpectedly.
    $payload = $Item | Select-Object -Property * -ExcludeProperty id, source_file_id, lock_key_ref

    # schedule has its own nested, separately-server-assigned id (distinct from the policy's id
    # above) - same "don't resend a server-assigned id" rule, one level deeper.
    if ($payload.schedule) {
        $payload.schedule = $payload.schedule | Select-Object -Property * -ExcludeProperty id
    }

    $payload | Add-Member -MemberType NoteProperty -Name 'DirectoryPath' -Value $directoryPath -Force
    return $payload
}

function New-QumuloSnapshotPolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [pscustomobject]$Payload,

        [switch]$CreateMissingPaths
    )

    $directory = Resolve-QumuloPath -Connection $Connection -Path $Payload.DirectoryPath
    if (-not $directory) {
        if (-not $CreateMissingPaths) {
            Write-Warning "QumuloMigrate: target path '$($Payload.DirectoryPath)' does not exist for snapshot policy '$($Payload.policy_name)' — skipping (use -CreateMissingPaths to auto-create)."
            return $null
        }
        $directory = New-QumuloDirectory -Connection $Connection -Path $Payload.DirectoryPath
    }

    $body = $Payload | Select-Object -Property * -ExcludeProperty DirectoryPath
    $body | Add-Member -MemberType NoteProperty -Name 'source_file_id' -Value $directory.id -Force

    if (-not $PSCmdlet.ShouldProcess($Payload.policy_name, 'Create snapshot policy on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method POST -Path '/v3/snapshots/policies/' -Body $body
}

function Remove-QumuloSnapshotPolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [string]$DisplayName = $Id
    )

    if (-not $PSCmdlet.ShouldProcess($DisplayName, 'Delete snapshot policy on target cluster')) {
        return
    }

    Invoke-QumuloApi -Connection $Connection -Method DELETE -Path "/v3/snapshots/policies/$Id" -AllowNotFound | Out-Null
}
