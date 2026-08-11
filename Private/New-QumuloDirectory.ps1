function New-QumuloDirectory {
    <#
        .SYNOPSIS
        Ensures a directory path exists on a cluster, creating any missing segments along the way
        (like `mkdir -p`). Used by snapshot-policy and quota migration when -CreateMissingPaths is
        set, since those config types (unlike NFS exports / SMB shares) have no inline
        "create the path for me" flag on their own create call.

        .OUTPUTS
        The file attributes object (with 'id') for the final directory in the path.

        .NOTES
        Directory creation payload (`action = 'CREATE_DIRECTORY'` against the parent's entries
        collection) matches Qumulo's documented file-system v1 API shape as of this writing, but
        this is flagged in the project plan as a spot to confirm against the customer's actual
        cluster during initial testing — see README "Before the real cutover".
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $normalized = ($Path -replace '\\', '/').Trim('/')
    if (-not $normalized) {
        # Root always exists.
        return Resolve-QumuloPath -Connection $Connection -Path '/'
    }

    $segments = $normalized -split '/'
    $currentPath = ''
    $currentRef = $null

    foreach ($segment in $segments) {
        $currentPath = "$currentPath/$segment"

        $existing = Resolve-QumuloPath -Connection $Connection -Path $currentPath
        if ($existing) {
            $currentRef = $existing.id
            continue
        }

        if (-not $currentRef) {
            # First missing segment's parent is the root directory.
            $rootInfo = Resolve-QumuloPath -Connection $Connection -Path '/'
            if (-not $rootInfo) {
                throw 'QumuloMigrate: unable to resolve the root directory on the target cluster.'
            }
            $currentRef = $rootInfo.id
        }

        if (-not $PSCmdlet.ShouldProcess($currentPath, 'Create directory on target cluster')) {
            continue
        }

        Write-Verbose "QumuloMigrate: creating directory '$currentPath' on $($Connection.ClusterName)."
        $created = Invoke-QumuloApi -Connection $Connection -Method POST -Path "/v1/files/$currentRef/entries/" -Body @{
            name   = $segment
            action = 'CREATE_DIRECTORY'
        }
        $currentRef = $created.id
    }

    return Resolve-QumuloPath -Connection $Connection -Path $normalized
}
