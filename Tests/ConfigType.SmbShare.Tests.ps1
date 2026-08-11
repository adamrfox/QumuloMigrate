BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'ConvertTo-QumuloSmbSharePayload permissions array (regression: real-cluster 400 "field permissions could not be parsed")' {
    It 'keeps a single-entry permissions list as a real array after JSON round-trip, not a bare object' {
        InModuleScope QumuloMigrate {
            # Mirrors exactly what Invoke-RestMethod hands back for a share with one ACL entry.
            $raw = '{"id":"1","share_name":"share-0498","fs_path":"/share_testing/nfs/share-0498","permissions":[{"type":"ALLOWED","rights":["READ","WRITE"],"trustee":{"domain":"WORLD","auth_id":"8589934592","name":"Everyone","sid":"S-1-1-0","uid":null,"gid":null},"trustee_name":"Everyone"}]}' | ConvertFrom-Json

            $payload = ConvertTo-QumuloSmbSharePayload -Item $raw

            $payload.permissions | Should -Not -BeNullOrEmpty
            @($payload.permissions).Count | Should -Be 1

            # The actual failure only shows up after JSON serialization, since that's what the API
            # sees - a collapsed scalar and a 1-element array look identical in the debugger but
            # serialize completely differently.
            $json = $payload | ConvertTo-Json -Depth 10 -Compress
            $reparsed = $json | ConvertFrom-Json
            $reparsed.permissions -is [array] | Should -BeTrue
            @($reparsed.permissions).Count | Should -Be 1
        }
    }

    It 'still handles a multi-entry permissions list correctly' {
        InModuleScope QumuloMigrate {
            $raw = [pscustomobject]@{
                id          = '2'
                share_name  = 'share-multi'
                fs_path     = '/data/multi'
                permissions = @(
                    [pscustomobject]@{ type = 'ALLOWED'; rights = @('READ'); trustee = [pscustomobject]@{ sid = 'S-1-1-0' }; trustee_name = 'Everyone' }
                    [pscustomobject]@{ type = 'ALLOWED'; rights = @('READ', 'WRITE'); trustee = [pscustomobject]@{ sid = 'S-1-5-32-544' }; trustee_name = 'Administrators' }
                )
            }

            $payload = ConvertTo-QumuloSmbSharePayload -Item $raw
            @($payload.permissions).Count | Should -Be 2
        }
    }

    It 'strips the read-only trustee_name field but keeps the rest of each permission entry' {
        InModuleScope QumuloMigrate {
            $raw = [pscustomobject]@{
                id          = '1'
                share_name  = 'share-0498'
                permissions = @([pscustomobject]@{ type = 'ALLOWED'; rights = @('READ'); trustee = [pscustomobject]@{ sid = 'S-1-1-0' }; trustee_name = 'Everyone' })
            }

            $payload = ConvertTo-QumuloSmbSharePayload -Item $raw
            $entry = @($payload.permissions)[0]

            $entry.PSObject.Properties.Match('trustee_name').Count | Should -Be 0
            $entry.trustee.sid | Should -Be 'S-1-1-0'
        }
    }
}

Describe 'ConvertTo-QumuloPortableTrustee (regression: real-cluster 400 "one or more provided identities are not identical")' {
    It 'prefers sid alone over every other identity field, even when all are present' {
        InModuleScope QumuloMigrate {
            $trustee = [pscustomobject]@{ domain = 'WORLD'; auth_id = '8589934592'; name = 'Everyone'; sid = 'S-1-1-0'; uid = $null; gid = $null }
            $result = ConvertTo-QumuloPortableTrustee -Trustee $trustee

            $result.sid | Should -Be 'S-1-1-0'
            $result.PSObject.Properties.Match('auth_id').Count | Should -Be 0
            $result.PSObject.Properties.Match('domain').Count | Should -Be 0
            $result.PSObject.Properties.Match('name').Count | Should -Be 0
        }
    }

    It 'falls back to uid when sid is absent, including uid 0 (root)' {
        InModuleScope QumuloMigrate {
            $trustee = [pscustomobject]@{ sid = $null; uid = 0; gid = $null; name = $null; domain = $null }
            $result = ConvertTo-QumuloPortableTrustee -Trustee $trustee
            $result.uid | Should -Be 0
            $result.PSObject.Properties.Match('sid').Count | Should -Be 0
        }
    }

    It 'falls back to gid when neither sid nor uid is present' {
        InModuleScope QumuloMigrate {
            $trustee = [pscustomobject]@{ sid = $null; uid = $null; gid = 100; name = $null; domain = $null }
            $result = ConvertTo-QumuloPortableTrustee -Trustee $trustee
            $result.gid | Should -Be 100
        }
    }

    It 'falls back to name+domain as a last resort' {
        InModuleScope QumuloMigrate {
            $trustee = [pscustomobject]@{ sid = $null; uid = $null; gid = $null; name = 'jsmith'; domain = 'CONTOSO' }
            $result = ConvertTo-QumuloPortableTrustee -Trustee $trustee
            $result.name | Should -Be 'jsmith'
            $result.domain | Should -Be 'CONTOSO'
        }
    }

    It 'ConvertTo-QumuloSmbSharePayload applies this narrowing to every permission entry, not just a single-entry share' {
        InModuleScope QumuloMigrate {
            $raw = [pscustomobject]@{
                id          = '1'
                share_name  = 'Videos'
                permissions = @(
                    [pscustomobject]@{ type = 'ALLOWED'; rights = @('READ', 'WRITE'); trustee_name = 'Everyone'
                        trustee = [pscustomobject]@{ domain = 'WORLD'; auth_id = '8589934592'; name = 'Everyone'; sid = 'S-1-1-0'; uid = $null; gid = $null } }
                    [pscustomobject]@{ type = 'ALLOWED'; rights = @('READ', 'WRITE'); trustee_name = 'CONTOSO\jsmith'
                        trustee = [pscustomobject]@{ domain = 'CONTOSO'; auth_id = '4001'; name = 'jsmith'; sid = 'S-1-5-21-111-222-333-1001'; uid = $null; gid = $null } }
                )
            }

            $payload = ConvertTo-QumuloSmbSharePayload -Item $raw
            $entries = @($payload.permissions)

            $entries[0].trustee.sid | Should -Be 'S-1-1-0'
            $entries[1].trustee.sid | Should -Be 'S-1-5-21-111-222-333-1001'
            $entries[0].trustee.PSObject.Properties.Match('auth_id').Count | Should -Be 0
            $entries[1].trustee.PSObject.Properties.Match('auth_id').Count | Should -Be 0
        }
    }
}
