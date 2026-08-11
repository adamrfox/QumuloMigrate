function Get-QumuloConfigTypeHandler {
    <#
        .SYNOPSIS
        Central registry mapping a config type name to the Get-/Key-/ConvertTo-Payload/New-/Remove-
        functions that implement it, so Export-QumuloConfig / Import-QumuloConfig / Remove-QumuloConfig
        can treat all four config types uniformly instead of branching on type name everywhere.

        .PARAMETER ConfigType
        One of the canonical type names in $Script:QumuloConfigTypes.

        .NOTES
        Handler entries store function *names* (strings), not captured scriptblocks
        (`${function:Name}`). Callers invoke them as `& $handler.Get ...`, and the call operator
        dispatches a string by normal command-name resolution — which is what lets Pester's `Mock`
        (and any other legitimate override) take effect. A captured scriptblock would instead run
        the original function directly, silently bypassing any mock.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas')]
        [string]$ConfigType
    )

    switch ($ConfigType) {
        'NfsExports' {
            [pscustomobject]@{
                ConfigType      = $ConfigType
                Label           = 'NFS export'
                Get             = 'Get-QumuloNfsExport'
                GetKey          = 'Get-QumuloNfsExportKey'
                # ConvertTo-Payload for NFS/SMB doesn't need the source connection (no id->path
                # reverse lookup), unlike SnapshotPolicies/Quotas — the shared caller always passes
                # -Connection, and these two ignore it via the shared param below.
                ConvertToPayload = 'ConvertTo-QumuloNfsExportPayload'
                ConvertNeedsConnection = $false
                New             = 'New-QumuloNfsExport'
                Remove          = 'Remove-QumuloNfsExport'
                SupportsCreateMissingPaths = $true
            }
        }
        'SmbShares' {
            [pscustomobject]@{
                ConfigType      = $ConfigType
                Label           = 'SMB share'
                Get             = 'Get-QumuloSmbShare'
                GetKey          = 'Get-QumuloSmbShareKey'
                ConvertToPayload = 'ConvertTo-QumuloSmbSharePayload'
                ConvertNeedsConnection = $false
                New             = 'New-QumuloSmbShare'
                Remove          = 'Remove-QumuloSmbShare'
                SupportsCreateMissingPaths = $true
            }
        }
        'SnapshotPolicies' {
            [pscustomobject]@{
                ConfigType      = $ConfigType
                Label           = 'snapshot policy'
                Get             = 'Get-QumuloSnapshotPolicy'
                GetKey          = 'Get-QumuloSnapshotPolicyKey'
                ConvertToPayload = 'ConvertTo-QumuloSnapshotPolicyPayload'
                ConvertNeedsConnection = $true
                New             = 'New-QumuloSnapshotPolicy'
                Remove          = 'Remove-QumuloSnapshotPolicy'
                SupportsCreateMissingPaths = $true
            }
        }
        'Quotas' {
            [pscustomobject]@{
                ConfigType      = $ConfigType
                Label           = 'quota'
                Get             = 'Get-QumuloQuota'
                GetKey          = 'Get-QumuloQuotaKey'
                ConvertToPayload = 'ConvertTo-QumuloQuotaPayload'
                ConvertNeedsConnection = $true
                New             = 'New-QumuloQuota'
                Remove          = 'Remove-QumuloQuota'
                SupportsCreateMissingPaths = $true
            }
        }
    }
}

function Resolve-QumuloConfigTypeList {
    <#
        .SYNOPSIS
        Expands a -ConfigType argument (which may include 'All') into the canonical, deduplicated
        list of config type names, preserving the module's canonical ordering.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$ConfigType
    )

    if ($ConfigType -contains 'All') {
        return $Script:QumuloConfigTypes
    }

    return $Script:QumuloConfigTypes | Where-Object { $_ -in $ConfigType }
}
