function Get-QumuloQuota {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection
    )

    # A quota's 'id' *is* the directory's file ID (quotas are keyed by directory, not a separate
    # quota ID) — there's no separate identifier to strip later, just the id/limit pair.
    # Confirmed against a real cluster: this endpoint wraps its list as {"quotas": [...]}, not
    # {"entries": [...]} like the other three config types.
    return Get-QumuloPaginatedList -Connection $Connection -Path '/v1/files/quotas/' -WrapperProperty 'quotas' -ActivityLabel 'quotas'
}

function Get-QumuloQuotaKey {
    # Quotas have no name of their own; the directory path they apply to is the natural key, and
    # is resolved onto the item as DirectoryPath by ConvertTo-QumuloQuotaPayload.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)
    return $Item.DirectoryPath
}

function ConvertTo-QumuloQuotaPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [pscustomobject]$Item
    )

    $attrs = Get-QumuloFileAttributesById -Connection $Connection -Id $Item.id
    if (-not $attrs -or -not $attrs.path) {
        Write-Warning "QumuloMigrate: could not resolve the source directory for quota on file id '$($Item.id)' — skipping."
        return $null
    }

    return [pscustomobject]@{
        DirectoryPath = $attrs.path
        limit         = $Item.limit
    }
}

function New-QumuloQuota {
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
            Write-Warning "QumuloMigrate: target path '$($Payload.DirectoryPath)' does not exist for quota — skipping (use -CreateMissingPaths to auto-create)."
            return $null
        }
        $directory = New-QumuloDirectory -Connection $Connection -Path $Payload.DirectoryPath
    }

    if (-not $PSCmdlet.ShouldProcess($Payload.DirectoryPath, 'Create quota on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method POST -Path '/v1/files/quotas/' -Body @{
        id    = $directory.id
        limit = $Payload.limit
    }
}

function Remove-QumuloQuota {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [string]$DisplayName = $Id
    )

    if (-not $PSCmdlet.ShouldProcess($DisplayName, 'Delete quota on target cluster')) {
        return
    }

    Invoke-QumuloApi -Connection $Connection -Method DELETE -Path "/v1/files/quotas/$Id" -AllowNotFound | Out-Null
}
