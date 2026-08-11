BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'New-QumuloNfsExport path creation (regression: real-cluster 400 "directory does not exist")' {
    It 'sends allow-fs-path-create as a query parameter, not a JSON body field, when -CreateMissingPaths is set' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                $Path | Should -Be '/v2/nfs/exports/?allow-fs-path-create=true'
                # Confirmed against a real cluster: Qumulo silently ignores this as a body field
                # instead of erroring, so a regression back to sending it there wouldn't be caught
                # by an API error - only by asserting it's NOT here.
                $Body.PSObject.Properties.Match('allow_fs_path_create').Count | Should -Be 0
                [pscustomobject]@{ id = '1'; export_path = $Body.export_path }
            }

            $connection = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $payload = [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }

            New-QumuloNfsExport -Connection $connection -Payload $payload -CreateMissingPaths -Confirm:$false | Out-Null
            Should -Invoke Invoke-QumuloApi -Times 1 -Exactly
        }
    }

    It 'omits the query parameter entirely when -CreateMissingPaths is not set' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                $Path | Should -Be '/v2/nfs/exports/'
                [pscustomobject]@{ id = '1'; export_path = $Body.export_path }
            }

            $connection = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $payload = [pscustomobject]@{ export_path = '/data/new'; fs_path = '/data/new' }

            New-QumuloNfsExport -Connection $connection -Payload $payload -Confirm:$false | Out-Null
            Should -Invoke Invoke-QumuloApi -Times 1 -Exactly
        }
    }
}
