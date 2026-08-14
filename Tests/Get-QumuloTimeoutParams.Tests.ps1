BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Get-QumuloTimeoutParams' {
    It 'returns a hashtable whose every value equals the requested timeout' {
        InModuleScope QumuloMigrate {
            $result = Get-QumuloTimeoutParams -TimeoutSec 42
            $result.Keys.Count | Should -BeGreaterThan 0
            $result.Values | ForEach-Object { $_ | Should -Be 42 }
        }
    }

    It 'only returns parameter name(s) the real Invoke-RestMethod on this PowerShell build actually accepts (regression: a newer build silently rejects -TimeoutSec, which a mocked test alone would not catch)' {
        InModuleScope QumuloMigrate {
            $real = (Get-Command -Name Invoke-RestMethod).Parameters.Keys
            $result = Get-QumuloTimeoutParams -TimeoutSec 42
            foreach ($k in $result.Keys) {
                $real | Should -Contain $k
            }
        }
    }

    It 'defaults to 60 seconds when not specified' {
        InModuleScope QumuloMigrate {
            $result = Get-QumuloTimeoutParams
            $result.Values | ForEach-Object { $_ | Should -Be 60 }
        }
    }
}
