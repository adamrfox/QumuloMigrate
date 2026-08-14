BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Get-QumuloConfigPreview' {
    # NOTE: fixtures are built *inside* each InModuleScope block (not in BeforeEach) because
    # InModuleScope rebinds execution to the module's own session state, which does not inherit
    # variables from the surrounding Describe/It scope.

    It 'tags an item New when its key does not exist on the target' {
        InModuleScope QumuloMigrate {
            $source = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Get-QumuloNfsExport {
                if ($Connection.ClusterName -eq 'source') {
                    @([pscustomobject]@{ id = '1'; export_path = '/data/new' })
                }
                else {
                    @()
                }
            }

            $rows = Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType NfsExports

            $rows.Count | Should -Be 1
            $rows[0].Key | Should -Be '/data/new'
            $rows[0].Status | Should -Be 'New'
        }
    }

    It 'tags an item Conflict when its key already exists on the target' {
        InModuleScope QumuloMigrate {
            $source = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Get-QumuloNfsExport {
                if ($Connection.ClusterName -eq 'source') {
                    @([pscustomobject]@{ id = '1'; export_path = '/data/existing' })
                }
                else {
                    @([pscustomobject]@{ id = '9'; export_path = '/data/existing' })
                }
            }

            $rows = Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType NfsExports

            $rows.Count | Should -Be 1
            $rows[0].Status | Should -Be 'Conflict'
        }
    }

    It 'resolves conflicts correctly for derived-key types (Quotas), same as Import-QumuloConfig' {
        InModuleScope QumuloMigrate {
            $source = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Get-QumuloQuota {
                if ($Connection.ClusterName -eq 'source') {
                    @([pscustomobject]@{ id = '1'; limit = '5000000000' })
                }
                else {
                    @([pscustomobject]@{ id = '999'; limit = '1000000000' })
                }
            }
            Mock Get-QumuloFileAttributesById { [pscustomobject]@{ id = $Id; path = '/share_testing/nfs' } }

            $rows = Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType Quotas

            $rows.Count | Should -Be 1
            $rows[0].Key | Should -Be '/share_testing/nfs'
            $rows[0].Status | Should -Be 'Conflict'
        }
    }

    It 'does not create, update, or remove anything on the target' {
        InModuleScope QumuloMigrate {
            $source = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Get-QumuloNfsExport {
                if ($Connection.ClusterName -eq 'source') {
                    @([pscustomobject]@{ id = '1'; export_path = '/data/existing' })
                }
                else {
                    @([pscustomobject]@{ id = '9'; export_path = '/data/existing' })
                }
            }
            Mock New-QumuloNfsExport { }
            Mock Remove-QumuloNfsExport { }

            Get-QumuloConfigPreview -SourceConnection $source -TargetConnection $target -ConfigType NfsExports | Out-Null

            Should -Invoke New-QumuloNfsExport -Times 0
            Should -Invoke Remove-QumuloNfsExport -Times 0
        }
    }

    It 'works from a previously exported file, same as Import-QumuloConfig -Path' {
        InModuleScope QumuloMigrate {
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $exportPath = Join-Path $TestDrive 'preview-source.json'
            [pscustomobject]@{
                NfsExports = @([pscustomobject]@{ export_path = '/data/from-file'; fs_path = '/data/from-file' })
            } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $exportPath

            Mock Get-QumuloNfsExport { @() }

            $rows = Get-QumuloConfigPreview -Path $exportPath -TargetConnection $target -ConfigType NfsExports

            $rows.Count | Should -Be 1
            $rows[0].Key | Should -Be '/data/from-file'
            $rows[0].Status | Should -Be 'New'
        }
    }
}
