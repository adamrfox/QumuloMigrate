BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'ConvertTo-QumuloEntryList' {
    It 'unwraps a {entries: [...]} response' {
        InModuleScope QumuloMigrate {
            $response = [pscustomobject]@{ entries = @([pscustomobject]@{ id = '1' }, [pscustomobject]@{ id = '2' }) }
            @(ConvertTo-QumuloEntryList -Response $response).Count | Should -Be 2
        }
    }

    It 'passes through a bare array response unchanged' {
        InModuleScope QumuloMigrate {
            $response = @([pscustomobject]@{ id = '1' }, [pscustomobject]@{ id = '2' })
            @(ConvertTo-QumuloEntryList -Response $response).Count | Should -Be 2
        }
    }

    It 'returns an empty array (not a 1-element array containing $null) for a bare $null response - the exact bug reported against a real cluster' {
        InModuleScope QumuloMigrate {
            $result = @(ConvertTo-QumuloEntryList -Response $null)
            $result.Count | Should -Be 0
        }
    }

    It 'returns an empty array when an "entries" property exists but is itself $null' {
        InModuleScope QumuloMigrate {
            $response = [pscustomobject]@{ entries = $null }
            $result = @(ConvertTo-QumuloEntryList -Response $response)
            $result.Count | Should -Be 0
        }
    }

    It 'handles a single item that ConvertFrom-Json collapsed to a scalar instead of a 1-element array' {
        InModuleScope QumuloMigrate {
            $response = [pscustomobject]@{ entries = [pscustomobject]@{ id = 'only-one' } }
            $result = @(ConvertTo-QumuloEntryList -Response $response)
            $result.Count | Should -Be 1
            $result[0].id | Should -Be 'only-one'
        }
    }

    It 'unwraps a non-"entries" wrapper key when told to (regression: real-cluster quotas endpoint uses {"quotas": [...]})' {
        InModuleScope QumuloMigrate {
            $response = [pscustomobject]@{
                quotas = @([pscustomobject]@{ id = '1'; limit = '5000000000' }, [pscustomobject]@{ id = '2'; limit = '2000000000' })
                paging = [pscustomobject]@{ next = '' }
            }
            $result = @(ConvertTo-QumuloEntryList -Response $response -WrapperProperty 'quotas')
            $result.Count | Should -Be 2
            $result[0].id | Should -Be '1'
        }
    }

    It 'does not mistake the whole wrapper object for a single item when the wrapper key is wrong (the actual failure mode reported)' {
        InModuleScope QumuloMigrate {
            $response = [pscustomobject]@{
                quotas = @([pscustomobject]@{ id = '1'; limit = '5000000000' })
                paging = [pscustomobject]@{ next = '' }
            }
            # Deliberately using the default 'entries' wrapper against a response that actually
            # uses 'quotas', to document why -WrapperProperty exists: without it, the whole
            # response object gets treated as one item, and that item has no .id of its own -
            # exactly how a $null-turned-empty-string 'Id' parameter error showed up originally.
            $result = @(ConvertTo-QumuloEntryList -Response $response)
            $result.Count | Should -Be 1
            $result[0].PSObject.Properties.Match('id').Count | Should -Be 0
        }
    }
}

Describe 'Get-QumuloPaginatedList (regression: real-cluster quotas response includes an unfollowed paging.next)' {
    It 'returns all items from a single page with no paging.next' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                [pscustomobject]@{
                    quotas = @([pscustomobject]@{ id = '1' }, [pscustomobject]@{ id = '2' })
                    paging = [pscustomobject]@{ next = '' }
                }
            }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $result = Get-QumuloPaginatedList -Connection $connection -Path '/v1/files/quotas/' -WrapperProperty 'quotas'

            $result.Count | Should -Be 2
            Should -Invoke Invoke-QumuloApi -Times 1 -Exactly
        }
    }

    It 'follows paging.next across multiple pages and combines all items, not just the first page' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                if ($Path -eq '/v1/files/quotas/') {
                    [pscustomobject]@{
                        quotas = @([pscustomobject]@{ id = '1' })
                        paging = [pscustomobject]@{ next = '/v1/files/quotas/?after=1' }
                    }
                }
                elseif ($Path -eq '/v1/files/quotas/?after=1') {
                    [pscustomobject]@{
                        quotas = @([pscustomobject]@{ id = '2' })
                        paging = [pscustomobject]@{ next = '' }
                    }
                }
                else {
                    throw "unexpected path in test: $Path"
                }
            }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $result = Get-QumuloPaginatedList -Connection $connection -Path '/v1/files/quotas/' -WrapperProperty 'quotas'

            $result.Count | Should -Be 2
            @($result.id) | Should -Be @('1', '2')
            Should -Invoke Invoke-QumuloApi -Times 2 -Exactly
        }
    }

    It 'reduces an absolute-URL paging.next down to a relative path+query before refetching' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi {
                if ($Path -eq '/v1/files/quotas/') {
                    [pscustomobject]@{
                        quotas = @([pscustomobject]@{ id = '1' })
                        paging = [pscustomobject]@{ next = 'https://source:8000/v1/files/quotas/?after=1' }
                    }
                }
                else {
                    $Path | Should -Be '/v1/files/quotas/?after=1'
                    [pscustomobject]@{ quotas = @([pscustomobject]@{ id = '2' }); paging = [pscustomobject]@{ next = '' } }
                }
            }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $result = Get-QumuloPaginatedList -Connection $connection -Path '/v1/files/quotas/' -WrapperProperty 'quotas'
            $result.Count | Should -Be 2
        }
    }
}

Describe 'Get-Qumulo*/Export-QumuloConfig against unwrapped or empty responses (regression)' {
    It 'Get-QumuloNfsExport returns an empty array, not a null-containing one, for a bare-array-of-zero response' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi { @() }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $result = @(Get-QumuloNfsExport -Connection $connection)
            $result.Count | Should -Be 0
        }
    }

    It 'Export-QumuloConfig does not crash when the underlying API returns a bare array instead of {entries: [...]}' {
        InModuleScope QumuloMigrate {
            Mock Invoke-QumuloApi { @([pscustomobject]@{ export_path = '/data/a'; fs_path = '/data/a' }) }
            $connection = [pscustomobject]@{ ClusterName = 'source'; BaseUri = 'https://source:8000'; Token = 'x' }

            $output = Export-QumuloConfig -Connection $connection -ConfigType NfsExports
            $output.NfsExports.Count | Should -Be 1
            $output.NfsExports[0].export_path | Should -Be '/data/a'
        }
    }
}
