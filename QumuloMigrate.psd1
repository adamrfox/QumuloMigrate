@{
    RootModule           = 'QumuloMigrate.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = 'b3a2f6a0-5e3a-4b7a-9c1e-2f6a1b6a0d4a'
    Author               = 'Adam Fox'
    CompanyName          = 'Unspecified'
    Copyright            = '(c) 2026'
    Description          = 'Migrate basic Qumulo cluster configuration (NFS exports, SMB shares, snapshot policies, quotas) from one cluster to another via the Qumulo REST API.'

    # Deliberately left at 5.1 baseline so the module loads under Windows PowerShell as well as
    # PowerShell 7+. Version-specific behavior (cert trust, etc.) is handled internally at runtime.
    PowerShellVersion    = '5.1'

    FunctionsToExport    = @(
        'New-QumuloCredential'
        'Connect-QumuloCluster'
        'Export-QumuloConfig'
        'Import-QumuloConfig'
        'Remove-QumuloConfig'
        'Get-QumuloConfigPreview'
        'Invoke-QumuloMigration'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    PrivateData          = @{
        PSData = @{
            Tags = @('Qumulo', 'Migration', 'REST', 'NFS', 'SMB', 'Snapshot', 'Quota')
        }
    }
}
