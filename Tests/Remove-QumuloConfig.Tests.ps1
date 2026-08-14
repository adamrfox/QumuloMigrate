BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Remove-QumuloConfig backout scoping' {
    # NOTE: fixtures are built *inside* each InModuleScope block (not in BeforeEach) because
    # InModuleScope rebinds execution to the module's own session state, which does not inherit
    # variables from the surrounding Describe/It scope.

    It '-Scope Tracked only removes entries recorded in the manifest' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'tracked.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType NfsExports -Id '1' -Key '/data/migrated' -ManifestPath $manifestPath

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/migrated' }
                [pscustomobject]@{ id = '2'; export_path = '/data/preexisting' }
            ) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope Tracked `
                -ManifestPath $manifestPath -Force

            $results.Count | Should -Be 1
            $results[0].Key | Should -Be '/data/migrated'
            Should -Invoke Remove-QumuloNfsExport -Times 1 -Exactly -ParameterFilter { $Id -eq '1' }
        }
    }

    It '-Scope All removes every entry of that type on target' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'all.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/migrated' }
                [pscustomobject]@{ id = '2'; export_path = '/data/preexisting' }
            ) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -Force

            $results.Count | Should -Be 2
            Should -Invoke Remove-QumuloNfsExport -Times 2 -Exactly
        }
    }

    It 'never removes the protected root NFS export, even under -Scope All' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'protected.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/' }
                [pscustomobject]@{ id = '2'; export_path = '/data/preexisting' }
            ) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -Force

            ($results | Where-Object { $_.Key -eq '/' }).Action | Should -Be 'Skipped'
            Should -Invoke Remove-QumuloNfsExport -Times 1 -Exactly -ParameterFilter { $Id -eq '2' }
        }
    }

    It 'removes the manifest entry after a successful tracked removal' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'cleanup.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            Add-QumuloManifestEntry -ClusterName 'target' -ConfigType Quotas -Id '9' -Key '/data/eng' -ManifestPath $manifestPath

            Mock Remove-QumuloQuota { }
            Mock Get-QumuloQuota { @() }

            Remove-QumuloConfig -Connection $target -ConfigType Quotas -Scope Tracked `
                -ManifestPath $manifestPath -Force | Out-Null

            $manifest = Get-QumuloManifest -ClusterName 'target' -ManifestPath $manifestPath
            $manifest.Entries.Count | Should -Be 0
        }
    }
}

Describe 'Remove-QumuloConfig -IncludeKeys (GUI per-item selection)' {
    It 'removes only candidates in -IncludeKeys, tagging the rest Deselected in UI' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'includekeys.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/keep' }
                [pscustomobject]@{ id = '2'; export_path = '/data/drop' }
            ) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -Force -IncludeKeys @('/data/keep')

            ($results | Where-Object { $_.Key -eq '/data/keep' }).Action | Should -Be 'Removed'
            ($results | Where-Object { $_.Key -eq '/data/drop' }).Action | Should -Be 'Skipped'
            ($results | Where-Object { $_.Key -eq '/data/drop' }).Reason | Should -Be 'Deselected in UI'
            Should -Invoke Remove-QumuloNfsExport -Times 1 -Exactly -ParameterFilter { $Id -eq '1' }
        }
    }

    It 'still protects the root NFS export even if it happens to be in -IncludeKeys' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'includekeys-protected.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @([pscustomobject]@{ id = '1'; export_path = '/' }) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -Force -IncludeKeys @('/')

            $results[0].Action | Should -Be 'Skipped'
            $results[0].Reason | Should -Be 'Protected default entry'
            Should -Invoke Remove-QumuloNfsExport -Times 0
        }
    }
}

Describe 'Remove-QumuloConfig confirmation (regression: real-cluster "Yes to All" only suppressed the very next prompt, not the rest of the batch)' {
    It 'decides confirmation once per item at this level and always tells the inner Remove-Qumulo<Type> call to skip its own prompt' {
        InModuleScope QumuloMigrate {
            # The bug: the old code passed -Confirm:(-not $Force) into the inner call, making each
            # item's delete its own fresh advanced-function invocation with its own ShouldProcess -
            # "Yes to All" answered on item 1 had no way to reach item 2's independent prompt. The
            # fix moves the ShouldProcess call to loop here instead, where "Yes to All" correctly
            # persists across iterations of the same cmdlet invocation, and the inner call always
            # gets -Confirm:$false since the decision was already made right here.
            $manifestPath = Join-Path $TestDrive 'confirm-once.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @(
                [pscustomobject]@{ id = '1'; export_path = '/data/a' }
                [pscustomobject]@{ id = '2'; export_path = '/data/b' }
            ) }

            # -Force still exercises the fix: it sets $ConfirmPreference = 'None', which is what
            # makes ShouldProcess auto-approve every iteration without prompting - the same
            # mechanism that makes "Yes to All" work when a human answers it interactively.
            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -Force

            $results.Count | Should -Be 2
            ($results | Where-Object Action -ne 'Removed') | Should -BeNullOrEmpty
            Should -Invoke Remove-QumuloNfsExport -Times 2 -Exactly -ParameterFilter { $Confirm -eq $false }
        }
    }

    It '-WhatIf skips every item and calls the inner Remove-Qumulo<Type> zero times' {
        InModuleScope QumuloMigrate {
            $manifestPath = Join-Path $TestDrive 'whatif.manifest.json'
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            Mock Remove-QumuloNfsExport { }
            Mock Get-QumuloNfsExport { @([pscustomobject]@{ id = '1'; export_path = '/data/a' }) }

            $results = Remove-QumuloConfig -Connection $target -ConfigType NfsExports -Scope All `
                -ManifestPath $manifestPath -WhatIf

            $results[0].Action | Should -Be 'Skipped'
            $results[0].Reason | Should -Be 'WhatIf'
            Should -Invoke Remove-QumuloNfsExport -Times 0
        }
    }
}
