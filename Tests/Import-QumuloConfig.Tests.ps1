BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Import-QumuloConfig conflict handling' {
    # NOTE: fixtures are built *inside* each InModuleScope block (not in BeforeEach) because
    # InModuleScope rebinds execution to the module's own session state, which does not inherit
    # variables from the surrounding Describe/It scope.

    It 'creates items that do not already exist on the target' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'creates.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            Mock New-QumuloNfsExport { [pscustomobject]@{ id = '100'; export_path = $Payload.export_path } }
            Mock Remove-QumuloNfsExport { }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath

            ($results | Where-Object Action -eq 'Created').Count | Should -Be 2
            Should -Invoke New-QumuloNfsExport -Times 2 -Exactly
            Should -Invoke Remove-QumuloNfsExport -Times 0
        }
    }

    It 'skips (default) an item whose key already exists on the target' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'skip.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @([pscustomobject]@{ id = '1'; export_path = '/data/existing' }) }
            Mock New-QumuloNfsExport { [pscustomobject]@{ id = '100'; export_path = $Payload.export_path } }
            Mock Remove-QumuloNfsExport { }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath -OnConflict Skip

            ($results | Where-Object { $_.Key -eq '/data/existing' }).Action | Should -Be 'Skipped'
            ($results | Where-Object { $_.Key -eq '/data/new' }).Action | Should -Be 'Created'
            Should -Invoke New-QumuloNfsExport -Times 1 -Exactly
            Should -Invoke Remove-QumuloNfsExport -Times 0
        }
    }

    It 'overwrites (remove then recreate) a conflicting item when -OnConflict Overwrite' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'overwrite.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @([pscustomobject]@{ id = '1'; export_path = '/data/existing' }) }
            Mock New-QumuloNfsExport { [pscustomobject]@{ id = '100'; export_path = $Payload.export_path } }
            Mock Remove-QumuloNfsExport { }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath -OnConflict Overwrite -Confirm:$false

            ($results | Where-Object { $_.Key -eq '/data/existing' }).Action | Should -Be 'Updated'
            Should -Invoke Remove-QumuloNfsExport -Times 1 -Exactly -ParameterFilter { $Id -eq '1' }
            Should -Invoke New-QumuloNfsExport -Times 2 -Exactly
        }
    }

    It 'records a manifest entry for every item it creates' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'record.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            # Each created item must get its own id here - a real cluster would never assign the
            # same id to two distinct exports, and a shared id would mask a manifest dedup bug.
            Mock New-QumuloNfsExport {
                $id = if ($Payload.export_path -eq '/data/new') { '100' } else { '101' }
                [pscustomobject]@{ id = $id; export_path = $Payload.export_path }
            }

            Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath | Out-Null

            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath
            $manifest.Entries.Count | Should -Be 2
        }
    }

    It 'reports a non-fatal skip (not a failure) when New- returns nothing, e.g. a missing path' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'nullnew.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            Mock New-QumuloNfsExport { $null }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath

            $results | ForEach-Object { $_.Action | Should -Be 'Skipped' }
        }
    }

    It 'surfaces a per-item failure without aborting the rest of the run' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'failure.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }
                    [pscustomobject]@{ export_path = '/data/existing'; fs_path = '/data/existing' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            Mock New-QumuloNfsExport {
                if ($Payload.export_path -eq '/data/new') { throw 'boom' }
                [pscustomobject]@{ id = '100'; export_path = $Payload.export_path }
            }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath

            ($results | Where-Object { $_.Key -eq '/data/new' }).Action | Should -Be 'Failed'
            ($results | Where-Object { $_.Key -eq '/data/existing' }).Action | Should -Be 'Created'
        }
    }
}

Describe 'Import-QumuloConfig -IncludeKeys (GUI per-item selection)' {
    It 'skips items not in -IncludeKeys, tagged Deselected in UI, and does not process them' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'includekeys.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/keep'; fs_path = '/data/keep' }
                    [pscustomobject]@{ export_path = '/data/drop'; fs_path = '/data/drop' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            Mock New-QumuloNfsExport { [pscustomobject]@{ id = '100'; export_path = $Payload.export_path } }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath -IncludeKeys @('/data/keep')

            ($results | Where-Object { $_.Key -eq '/data/keep' }).Action | Should -Be 'Created'
            ($results | Where-Object { $_.Key -eq '/data/drop' }).Action | Should -Be 'Skipped'
            ($results | Where-Object { $_.Key -eq '/data/drop' }).Reason | Should -Be 'Deselected in UI'
            Should -Invoke New-QumuloNfsExport -Times 1 -Exactly
        }
    }

    It 'processes every item when -IncludeKeys is not given, unchanged from before' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'noincludekeys.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                NfsExports = @(
                    [pscustomobject]@{ export_path = '/data/a'; fs_path = '/data/a' }
                    [pscustomobject]@{ export_path = '/data/b'; fs_path = '/data/b' }
                )
            }

            Mock Get-QumuloNfsExport { @() }
            Mock New-QumuloNfsExport { [pscustomobject]@{ id = '100'; export_path = $Payload.export_path } }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType NfsExports -ManifestPath $manifestPath

            Should -Invoke New-QumuloNfsExport -Times 2 -Exactly
        }
    }
}

Describe 'Import-QumuloConfig conflict detection for derived-key config types (regression: quota create kept failing "already exists" instead of skipping/overwriting)' {
    It 'detects a conflict for Quotas, whose natural key (DirectoryPath) only exists on the *converted* payload, not the raw existing item' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'quota-conflict.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                Quotas = @([pscustomobject]@{ DirectoryPath = '/share_testing/nfs'; limit = '5000000000' })
            }

            # The raw existing item, exactly as Get-QumuloQuota returns it - just id/limit, no
            # DirectoryPath at all (that's only added by ConvertToPayload).
            Mock Get-QumuloQuota { @([pscustomobject]@{ id = '999'; limit = '1000000000' }) }
            Mock Get-QumuloFileAttributesById { [pscustomobject]@{ id = $Id; path = '/share_testing/nfs' } }
            Mock Remove-QumuloQuota { }
            Mock New-QumuloQuota { [pscustomobject]@{ id = '999' } }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType Quotas -ManifestPath $manifestPath -OnConflict Overwrite -Confirm:$false

            $results[0].Action | Should -Be 'Updated'
            Should -Invoke Remove-QumuloQuota -Times 1 -Exactly -ParameterFilter { $Id -eq '999' }
            Should -Invoke New-QumuloQuota -Times 1 -Exactly
        }
    }

    It 'skips (default) rather than blindly re-creating, when a quota already exists at the same directory' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'quota-skip.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $configData = [pscustomobject]@{
                Quotas = @([pscustomobject]@{ DirectoryPath = '/share_testing/nfs'; limit = '5000000000' })
            }

            Mock Get-QumuloQuota { @([pscustomobject]@{ id = '999'; limit = '1000000000' }) }
            Mock Get-QumuloFileAttributesById { [pscustomobject]@{ id = $Id; path = '/share_testing/nfs' } }
            Mock Remove-QumuloQuota { }
            Mock New-QumuloQuota { [pscustomobject]@{ id = '999' } }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target `
                -ConfigType Quotas -ManifestPath $manifestPath

            $results[0].Action | Should -Be 'Skipped'
            Should -Invoke New-QumuloQuota -Times 0
            Should -Invoke Remove-QumuloQuota -Times 0
        }
    }
}
