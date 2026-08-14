BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Connect-QumuloCluster -BaseUri default' {
    It 'defaults BaseUri to https://<ClusterName>:8000 when omitted (AccessToken path, no network call)' {
        InModuleScope QumuloMigrate {
            $conn = Connect-QumuloCluster -ClusterName 'qumulo-new' -AccessToken 'qqq_test'
            $conn.BaseUri | Should -Be 'https://qumulo-new:8000'
        }
    }

    It 'uses an explicitly supplied BaseUri instead of the default (AccessToken path)' {
        InModuleScope QumuloMigrate {
            $conn = Connect-QumuloCluster -ClusterName 'qumulo-new' -BaseUri 'https://qumulo-new.contoso.com:8000' -AccessToken 'qqq_test'
            $conn.BaseUri | Should -Be 'https://qumulo-new.contoso.com:8000'
        }
    }

    It 'defaults BaseUri from ClusterName on the credential login path too' {
        InModuleScope QumuloMigrate {
            Mock Invoke-RestMethod {
                $Uri | Should -Be 'https://old-cluster:8000/v1/session/login'
                [pscustomobject]@{ bearer_token = 'tok' }
            }

            $cred = [pscredential]::new('alice', (ConvertTo-SecureString 'pw' -AsPlainText -Force))
            $conn = Connect-QumuloCluster -ClusterName 'old-cluster' -Credential $cred

            $conn.BaseUri | Should -Be 'https://old-cluster:8000'
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It 'still honors an explicit BaseUri on the credential login path' {
        InModuleScope QumuloMigrate {
            Mock Invoke-RestMethod {
                $Uri | Should -Be 'https://qumulo-old.contoso.com:8000/v1/session/login'
                [pscustomobject]@{ bearer_token = 'tok' }
            }

            $cred = [pscredential]::new('alice', (ConvertTo-SecureString 'pw' -AsPlainText -Force))
            $conn = Connect-QumuloCluster -ClusterName 'old-cluster' -BaseUri 'https://qumulo-old.contoso.com:8000' -Credential $cred

            $conn.BaseUri | Should -Be 'https://qumulo-old.contoso.com:8000'
        }
    }

    It 'defaults correctly even when a caller passes -BaseUri "" explicitly (regression: CLI wrapper forwards its own unset param by name)' {
        InModuleScope QumuloMigrate {
            # This mirrors what Migrate-QumuloConfig.ps1 does: it always passes -BaseUri through,
            # so an unset caller-side [string] becomes an explicit "" here, not a true omission.
            $conn = Connect-QumuloCluster -ClusterName 'qumulo-new' -BaseUri '' -AccessToken 'qqq_test'
            $conn.BaseUri | Should -Be 'https://qumulo-new:8000'
        }
    }

    It 'rejects a non-empty BaseUri that is not a real URL' {
        InModuleScope QumuloMigrate {
            { Connect-QumuloCluster -ClusterName 'qumulo-new' -BaseUri 'qumulo-new:8000' -AccessToken 'qqq_test' } |
                Should -Throw '*must start with https://*'
        }
    }

    It 'passes a timeout to the login call so a stalled connection fails instead of hanging forever (regression: matches the same fix in Invoke-QumuloApi)' {
        InModuleScope QumuloMigrate {
            $expectedKeys = (Get-QumuloTimeoutParams -TimeoutSec 999).Keys

            Mock Invoke-RestMethod {
                foreach ($k in $expectedKeys) {
                    (Get-Variable -Name $k -ValueOnly -ErrorAction SilentlyContinue) | Should -BeGreaterThan 0
                }
                [pscustomobject]@{ bearer_token = 'tok' }
            }

            $cred = [pscredential]::new('alice', (ConvertTo-SecureString 'pw' -AsPlainText -Force))
            Connect-QumuloCluster -ClusterName 'old-cluster' -Credential $cred | Out-Null
        }
    }
}

Describe 'Connect-QumuloCluster -CredentialPath validation' {
    It 'gives a clear error when -CredentialPath points at a directory' {
        InModuleScope QumuloMigrate {
            $dir = Join-Path $TestDrive 'creds'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null

            { Connect-QumuloCluster -ClusterName 'old-cluster' -CredentialPath $dir } |
                Should -Throw '*is a directory, not the credential file itself*'
        }
    }
}
