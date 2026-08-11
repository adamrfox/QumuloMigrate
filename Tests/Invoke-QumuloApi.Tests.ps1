BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Invoke-QumuloApi' {
    # NOTE: $connection is built *inside* each InModuleScope block (not in BeforeEach) because
    # InModuleScope rebinds execution to the module's own session state, which does not inherit
    # variables from the surrounding Describe/It scope.

    It 'calls the expected URI with a bearer auth header' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod {
                $Uri | Should -Be 'https://qumulo.example.com:8000/v2/nfs/exports/'
                $Headers.Authorization | Should -Be 'Bearer test-token'
                [pscustomobject]@{ entries = @() }
            }

            $result = Invoke-QumuloApi -Connection $connection -Method GET -Path '/v2/nfs/exports/'
            $result.entries | Should -BeNullOrEmpty
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It 'serializes a body as JSON with a JSON content type' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod {
                $ContentType | Should -Be 'application/json'
                ($Body | ConvertFrom-Json).export_path | Should -Be '/data/finance'
                [pscustomobject]@{ id = '1' }
            }

            Invoke-QumuloApi -Connection $connection -Method POST -Path '/v2/nfs/exports/' -Body @{ export_path = '/data/finance' } | Out-Null
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It 'serializes a 1-element array body as a JSON array, not a bare object (regression: real-cluster "POST /v1/files/resolve - expected array")' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod {
                # Also asserting on the raw string, not just the reparsed shape: ConvertFrom-Json
                # emits array elements individually, so capturing its result via plain assignment
                # has this exact same collapse-on-one-item risk as ConvertTo-Json does - @() here
                # is guarding against re-introducing a false pass via the same footgun this test
                # exists to catch in the module code.
                $Body | Should -Be '[{"path":"/share_testing/nfs"}]'
                $reparsed = @($Body | ConvertFrom-Json)
                $reparsed.Count | Should -Be 1
                $reparsed[0].path | Should -Be '/share_testing/nfs'
                [pscustomobject]@{ id = '1' }
            }

            Invoke-QumuloApi -Connection $connection -Method POST -Path '/v1/files/resolve' -Body @(@{ path = '/share_testing/nfs' }) | Out-Null
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
    }

    It 'returns $null on 404 when -AllowNotFound is set, instead of throwing' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod {
                $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::NotFound)
                $ex = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Not Found', $resp)
                throw $ex
            }

            { Invoke-QumuloApi -Connection $connection -Method GET -Path '/v1/files/resolve' -AllowNotFound } | Should -Not -Throw
        }
    }

    It 'throws a descriptive error on a non-404 failure' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod { throw 'connection refused' }

            { Invoke-QumuloApi -Connection $connection -Method GET -Path '/v2/nfs/exports/' } |
                Should -Throw '*Qumulo API call failed: GET /v2/nfs/exports/*'
        }
    }

    It 'surfaces the full error body, not just .description, when Qumulo returns extra diagnostic fields (regression: a bare "file ID" message on a real cluster turned out to need more context)' {
        InModuleScope QumuloMigrate {
            $connection = [pscustomobject]@{
                ClusterName = 'target'
                BaseUri     = 'https://qumulo.example.com:8000'
                Token       = 'test-token'
            }

            Mock Invoke-RestMethod {
                $ex = [System.Exception]::new('Bad Request')
                $er = [System.Management.Automation.ErrorRecord]::new(
                    $ex, 'HttpError', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                $er.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                    '{"description":"file ID","error_class":"qumulo.rest.FileIdError","field":"source_file_id"}')
                throw $er
            }

            { Invoke-QumuloApi -Connection $connection -Method POST -Path '/v1/files/resolve' } |
                Should -Throw '*file ID*error_class*qumulo.rest.FileIdError*'
        }
    }
}
