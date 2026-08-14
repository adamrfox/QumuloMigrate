function Get-QumuloNfsExport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection
    )

    return Get-QumuloPaginatedList -Connection $Connection -Path '/v2/nfs/exports/' -ActivityLabel 'NFS exports'
}

function Get-QumuloNfsExportKey {
    # export_path is the natural, human-meaningful identity of an NFS export — two exports can't
    # share one on a single cluster, so it's what conflict detection matches on between clusters.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)
    return $Item.export_path
}

function ConvertTo-QumuloNfsExportPayload {
    <#
        .SYNOPSIS
        Strips server-assigned/source-only fields from a source export so the remainder can be
        POSTed to create the equivalent export on the target.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)

    $payload = $Item | Select-Object -Property * -ExcludeProperty id
    return $payload
}

function New-QumuloNfsExport {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [pscustomobject]$Payload,

        [switch]$CreateMissingPaths
    )

    $body = $Payload | Select-Object -Property *

    # allow-fs-path-create is a query-string flag on this endpoint (hyphenated, matching Qumulo's
    # v2 URL-parameter convention elsewhere, e.g. populate-trustee-names on SMB shares) - NOT a
    # JSON body field. Confirmed against a real cluster: sending allow_fs_path_create as a body
    # property is silently ignored (unrecognized fields don't error) and the create fails with
    # "The directory does not exist" instead of creating it.
    $path = if ($CreateMissingPaths) { '/v2/nfs/exports/?allow-fs-path-create=true' } else { '/v2/nfs/exports/' }

    if (-not $PSCmdlet.ShouldProcess($body.export_path, 'Create NFS export on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method POST -Path $path -Body $body
}

function Set-QumuloNfsExport {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [pscustomobject]$Payload
    )

    if (-not $PSCmdlet.ShouldProcess($Payload.export_path, 'Update NFS export on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method PUT -Path "/v2/nfs/exports/$Id" -Body $Payload
}

function Remove-QumuloNfsExport {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [string]$DisplayName = $Id
    )

    if (-not $PSCmdlet.ShouldProcess($DisplayName, 'Delete NFS export on target cluster')) {
        return
    }

    Invoke-QumuloApi -Connection $Connection -Method DELETE -Path "/v2/nfs/exports/$Id" -AllowNotFound | Out-Null
}
