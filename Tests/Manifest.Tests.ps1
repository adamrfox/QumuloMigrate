BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Migration manifest tracking' {
    # NOTE: fixtures are built *inside* each InModuleScope block (not in BeforeEach) because
    # InModuleScope rebinds execution to the module's own session state, which does not inherit
    # variables from the surrounding Describe/It scope.

    It 'starts empty for a cluster with no manifest file yet' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'empty.manifest.json'
            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath
            $manifest.Entries.Count | Should -Be 0
        }
    }

    It 'records an entry and makes it retrievable' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'record.manifest.json'
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType NfsExports -Id '42' -Key '/data/finance' -ManifestPath $manifestPath
            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath

            $manifest.Entries.Count | Should -Be 1
            $manifest.Entries[0].Id | Should -Be '42'
            $manifest.Entries[0].Key | Should -Be '/data/finance'
        }
    }

    It 'replaces rather than duplicates an entry for the same type+id' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'replace.manifest.json'
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType NfsExports -Id '42' -Key '/data/finance' -ManifestPath $manifestPath
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType NfsExports -Id '42' -Key '/data/finance-renamed' -ManifestPath $manifestPath

            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath
            $manifest.Entries.Count | Should -Be 1
            $manifest.Entries[0].Key | Should -Be '/data/finance-renamed'
        }
    }

    It 'removes an entry by type+id' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'remove.manifest.json'
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType Quotas -Id '7' -Key '/data/eng' -ManifestPath $manifestPath
            Remove-QumuloManifestEntry -ClusterName 'target' -ConfigType Quotas -Id '7' -ManifestPath $manifestPath

            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath
            $manifest.Entries.Count | Should -Be 0
        }
    }

    It 'keeps a single entry as a real array, not a collapsed scalar' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'array.manifest.json'
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType SmbShares -Id '1' -Key 'finance' -ManifestPath $manifestPath
            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath

            , $manifest.Entries | Should -BeOfType [System.Array]
        }
    }
}
