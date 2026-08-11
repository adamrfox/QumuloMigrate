BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\QumuloMigrate.psd1') -Force
}

Describe 'Set-QumuloLegacyCertificateBypass' {
    # NOTE: the failure mode this exists to prevent (a scriptblock-backed delegate throwing "no
    # Runspace available" when .NET's TLS stack invokes it from a worker thread) only shows up on
    # a real network call to a real TLS endpoint, on real Windows PowerShell 5.1 - not something
    # to depend on in an automated, network-free unit test. That end-to-end path was verified
    # manually against a live self-signed-cert test endpoint; what's practical to assert here is
    # that a genuine, directly-invokable compiled delegate gets installed - the same shape of
    # check that would have caught the original "PSMethod won't convert" failure too.

    It 'installs a working ServerCertificateValidationCallback delegate' {
        InModuleScope QumuloMigrate {
            Set-QumuloLegacyCertificateBypass

            $callback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
            $callback | Should -Not -BeNullOrEmpty

            # Invoke it directly with placeholder args, the same shape .NET's TLS layer would pass -
            # confirms it's a real callable delegate, not something that only "assigns" successfully.
            $callback.Invoke($null, $null, $null, [System.Net.Security.SslPolicyErrors]::None) | Should -BeTrue
        }
    }

    It 'is idempotent - calling it again after it is already installed does not throw' {
        InModuleScope QumuloMigrate {
            Set-QumuloLegacyCertificateBypass
            { Set-QumuloLegacyCertificateBypass } | Should -Not -Throw
        }
    }
}
