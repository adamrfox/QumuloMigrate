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

Describe 'Export-QumuloConfig -IncludeKeys' {
    It 'exports only items whose key is in -IncludeKeys' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/keep' }
                [pscustomobject]@{ id = '2'; export_path = '/data/drop' }
            ) }

            $result = Export-QumuloConfig -Connection $connection -ConfigType NfsExports -IncludeKeys @('/data/keep')

            $result.NfsExports.Count | Should -Be 1
            $result.NfsExports[0].export_path | Should -Be '/data/keep'
        }
    }

    It 'exports everything when -IncludeKeys is not given, unchanged from before' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/a' }
                [pscustomobject]@{ id = '2'; export_path = '/data/b' }
            ) }

            $result = Export-QumuloConfig -Connection $connection -ConfigType NfsExports

            $result.NfsExports.Count | Should -Be 2
        }
    }
}
