BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Export-QumuloConfig -Path validation' {
    It 'gives a clear error when -Path points at a directory instead of a file' {
        InModuleScope QumuloMigrate {
            Mock Get-QumuloNfsExport { @() }

            $dir = $TestDrive
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            { Export-QumuloConfig -Connection $connection -ConfigType NfsExports -Path $dir } |
                Should -Throw '*is a directory, not a file to write*'
        }
    }
}
