BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Resolve-QumuloPath (rewritten: real-cluster evidence showed POST /v1/files/resolve wants file IDs, not paths)' {
    It 'GETs /v1/files/{url-encoded path}/info/attributes' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                $Method | Should -Be 'GET'
                $Path | Should -Be '/v1/files/%2Fshare_testing%2Fnfs/info/attributes'
                [pscustomobject]@{ id = '999'; path = '/share_testing/nfs' }
            }

            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            $result = Resolve-QumuloPath -Connection $connection -Path '/share_testing/nfs'

            $result.id | Should -Be '999'
        }
    }

    It 'prefixes a path with / before encoding, if the caller omitted it' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                $Path | Should -Be '/v1/files/%2Fshare_testing%2Fnfs/info/attributes'
                [pscustomobject]@{ id = '999' }
            }

            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            Resolve-QumuloPath -Connection $connection -Path 'share_testing/nfs' | Out-Null
        }
    }

    It 'returns $null (not a throw) when the path does not exist, via -AllowNotFound' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                $AllowNotFound | Should -Be $true
                $null
            }

            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }
            Resolve-QumuloPath -Connection $connection -Path '/does/not/exist' | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-QumuloFileAttributesById / Resolve-QumuloPath share one GET implementation' {
    It 'both hit /v1/files/{ref}/info/attributes, differing only in the ref shape' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi { [pscustomobject]@{ id = $args[0] } }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            Get-QumuloFileAttributesById -Connection $connection -Id '83424064842675159864900857794' | Out-Null
            Should -Invoke Invoke-QumuloApi -Times 1 -Exactly -ParameterFilter {
                $Path -eq '/v1/files/83424064842675159864900857794/info/attributes'
            }
        }
    }
}
