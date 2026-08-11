BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Snapshot policy field names (regression: real-cluster null-key crash on "name" vs "policy_name")' {
    # NOTE: fixtures are built *inside* each InModuleScope block (not in BeforeEach/BeforeDiscovery)
    # because InModuleScope rebinds execution to the module's own session state, which does not
    # inherit variables from the surrounding Describe/It scope.
    #
    # Exactly the shape returned by a real cluster (GET /v3/snapshots/policies/), one entry.

    It 'Get-QumuloSnapshotPolicyKey reads policy_name, not name' {
        InModuleScope QumuloMigrate {
            $item = '{"id":1,"policy_name":"test_policy_nfs","snapshot_name_template":"{ID}_{Policy}_{Directory}","source_file_id":"83424064842675159864900857794","schedule":{"id":1,"creation_schedule":{"timezone":"America/New_York","frequency":"SCHEDULE_DAILY_OR_WEEKLY","hour":2,"minute":0,"on_days":["SUN","MON","TUE","WED","THU","FRI","SAT"]},"expiration_time_to_live":"7days"},"enabled":true,"lock_key_ref":null}' | ConvertFrom-Json

            Get-QumuloSnapshotPolicyKey -Item $item | Should -Be 'test_policy_nfs'
        }
    }

    It 'ConvertTo-QumuloSnapshotPolicyPayload drops server-assigned/source-only fields and resolves DirectoryPath' {
        InModuleScope QumuloMigrate {
            Mock Get-QumuloFileAttributesById { [pscustomobject]@{ id = $Id; path = '/share_testing/nfs' } }

            $item = '{"id":1,"policy_name":"test_policy_nfs","snapshot_name_template":"{ID}_{Policy}_{Directory}","source_file_id":"83424064842675159864900857794","schedule":{"id":1,"creation_schedule":{"timezone":"America/New_York","frequency":"SCHEDULE_DAILY_OR_WEEKLY","hour":2,"minute":0,"on_days":["SUN","MON","TUE","WED","THU","FRI","SAT"]},"expiration_time_to_live":"7days"},"enabled":true,"lock_key_ref":null}' | ConvertFrom-Json
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $payload = ConvertTo-QumuloSnapshotPolicyPayload -Connection $connection -Item $item

            $payload.PSObject.Properties.Match('id').Count | Should -Be 0
            $payload.PSObject.Properties.Match('source_file_id').Count | Should -Be 0
            $payload.PSObject.Properties.Match('lock_key_ref').Count | Should -Be 0
            $payload.schedule.PSObject.Properties.Match('id').Count | Should -Be 0

            $payload.policy_name | Should -Be 'test_policy_nfs'
            $payload.DirectoryPath | Should -Be '/share_testing/nfs'
            $payload.enabled | Should -Be $true
            $payload.schedule.creation_schedule.frequency | Should -Be 'SCHEDULE_DAILY_OR_WEEKLY'
        }
    }

    It 'New-QumuloSnapshotPolicy resolves the target directory and posts policy_name correctly' {
        InModuleScope QumuloMigrate {
            Mock Resolve-QumuloPath { [pscustomobject]@{ id = '999'; path = '/share_testing/nfs' } }
            Mock Invoke-QumuloApi {
                $Path | Should -Be '/v3/snapshots/policies/'
                $Body.source_file_id | Should -Be '999'
                $Body.policy_name | Should -Be 'test_policy_nfs'
                [pscustomobject]@{ id = 5 }
            }

            $connection = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }
            $payload = [pscustomobject]@{
                policy_name   = 'test_policy_nfs'
                DirectoryPath = '/share_testing/nfs'
                enabled       = $true
            }

            New-QumuloSnapshotPolicy -Connection $connection -Payload $payload -Confirm:$false | Out-Null
            Should -Invoke Invoke-QumuloApi -Times 1 -Exactly
        }
    }
}

Describe 'Import-QumuloConfig handles a null natural key without crashing (regression)' {
    It 'reports a Failed item with a clear reason instead of throwing on a null hashtable index' {
        InModuleScope QumuloMigrate {
            Mock Get-QumuloNfsExport { @() }
            # No export_path - simulates a config type's key field assumption being wrong, which is
            # exactly what happened for snapshot policies against a real cluster.
            $configData = [pscustomobject]@{
                NfsExports = @([pscustomobject]@{ fs_path = '/data/mystery' })
            }
            $target = [pscustomobject]@{ ClusterName = 'target'; BaseUri = 'https://target:8000'; Token = 'x' }

            $results = Import-QumuloConfig -ConfigData $configData -TargetConnection $target -ConfigType NfsExports

            $results.Count | Should -Be 1
            $results[0].Action | Should -Be 'Failed'
        }
    }
}
