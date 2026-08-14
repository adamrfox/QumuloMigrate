#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# Recognized config type names, used across the module for validation/consistency.
# 'All' is expanded to this list by callers; it is not itself a member.
New-Variable -Name QumuloConfigTypes -Option Constant -Scope Script -Force -Value @(
    'NfsExports'
    'SmbShares'
    'SnapshotPolicies'
    'Quotas'
)

$root = $PSScriptRoot

foreach ($folder in 'Private', 'Public') {
    $path = Join-Path -Path $root -ChildPath $folder
    if (-not (Test-Path -LiteralPath $path)) { continue }

    Get-ChildItem -LiteralPath $path -Filter '*.ps1' -File | Sort-Object -Property Name | ForEach-Object {
        try {
            . $_.FullName
        }
        catch {
            throw "QumuloMigrate: failed to dot-source $($_.FullName): $_"
        }
    }
}

Export-ModuleMember -Function @(
    'New-QumuloCredential'
    'Connect-QumuloCluster'
    'Export-QumuloConfig'
    'Import-QumuloConfig'
    'Remove-QumuloConfig'
    'Get-QumuloConfigPreview'
    'Invoke-QumuloMigration'
)
