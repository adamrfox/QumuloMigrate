#Requires -Version 5.1
<#
    .SYNOPSIS
    CLI entry point for migrating basic Qumulo cluster configuration between clusters.

    .DESCRIPTION
    Thin wrapper around the QumuloMigrate module covering the four supported actions:
      Migrate    - pull config from source, push to target, in one run.
      Backout    - remove config from the target (see -BackoutScope).
      ExportOnly - pull config from source and write it to a JSON file for later use.
      ImportOnly - read a previously exported JSON file and push it to the target.

    Run New-QumuloCredential once per cluster before using this script, to create the encrypted
    credential files -SourceCredentialPath / -TargetCredentialPath point to - or leave the
    relevant -CredentialPath out entirely and this prompts for credentials interactively instead,
    without saving anything to disk.

    .EXAMPLE
    # One-time setup
    Import-Module .\QumuloMigrate\QumuloMigrate.psd1
    New-QumuloCredential -ClusterName old-cluster -Path C:\creds\old.cred.xml
    New-QumuloCredential -ClusterName new-cluster -Path C:\creds\new.cred.xml

    .EXAMPLE
    # Dry run of a full migration
    .\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
        -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
        -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
        -CreateMissingPaths -WhatIf

    .EXAMPLE
    # Migrate just NFS exports and SMB shares, for real
    .\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType NfsExports, SmbShares `
        -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
        -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
        -CreateMissingPaths

    .EXAMPLE
    # Back out everything this tool created for quotas
    .\Migrate-QumuloConfig.ps1 -Action Backout -ConfigType Quotas -BackoutScope Tracked `
        -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml

    .EXAMPLE
    # Staged migration: export now, import later/elsewhere
    .\Migrate-QumuloConfig.ps1 -Action ExportOnly -ConfigType All -ExportPath C:\migration\export.json `
        -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml

    .\Migrate-QumuloConfig.ps1 -Action ImportOnly -ConfigType All -ExportPath C:\migration\export.json -CreateMissingPaths `
        -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml

    .EXAMPLE
    # -SourceBaseUri / -TargetBaseUri omitted -> assumed to be https://old-cluster:8000 and
    # https://new-cluster:8000 (i.e. the cluster name is also its resolvable hostname)
    .\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
        -SourceClusterName old-cluster -SourceCredentialPath C:\creds\old.cred.xml `
        -TargetClusterName new-cluster -TargetCredentialPath C:\creds\new.cred.xml `
        -CreateMissingPaths

    .EXAMPLE
    # -SourceCredentialPath / -TargetCredentialPath both omitted -> prompts for each cluster's
    # credentials interactively, nothing saved to disk
    .\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
        -SourceClusterName old-cluster -TargetClusterName new-cluster -CreateMissingPaths
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Migrate', 'Backout', 'ExportOnly', 'ImportOnly')]
    [string]$Action,

    [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', 'All')]
    [string[]]$ConfigType = @('All'),

    [string]$SourceClusterName,
    [string]$SourceBaseUri,
    [string]$SourceCredentialPath,

    [string]$TargetClusterName,
    [string]$TargetBaseUri,
    [string]$TargetCredentialPath,

    # Used by ExportOnly (write destination) and ImportOnly (read source).
    [string]$ExportPath,

    [switch]$CreateMissingPaths,

    [ValidateSet('Skip', 'Overwrite')]
    [string]$OnConflict = 'Skip',

    [ValidateSet('Tracked', 'All')]
    [string]$BackoutScope = 'Tracked',

    [string]$ManifestPath,

    [switch]$Force,

    [string]$LogPath
)

$ErrorActionPreference = 'Stop'

# --- Validate the parameter combination for the chosen action up front, rather than failing deep
#     inside a function with a less obvious message. ---
function Assert-RequiredParam {
    param([string]$Name, [object]$Value, [string]$Action)
    if (-not $Value) {
        throw "QumuloMigrate: -$Name is required for -Action $Action."
    }
}

switch ($Action) {
    # -SourceBaseUri / -TargetBaseUri are intentionally not required here: if omitted,
    # Connect-QumuloCluster defaults each to "https://<ClusterName>:8000". Likewise
    # -Source/TargetCredentialPath aren't required - omitting one just means Connect-QumuloClusterForCli
    # prompts for that cluster's credentials interactively instead of reading a saved file.
    'Migrate' {
        'SourceClusterName', 'TargetClusterName' | ForEach-Object {
            Assert-RequiredParam -Name $_ -Value (Get-Variable -Name $_ -ValueOnly) -Action $Action
        }
    }
    'Backout' {
        Assert-RequiredParam -Name 'TargetClusterName' -Value $TargetClusterName -Action $Action
    }
    'ExportOnly' {
        'SourceClusterName', 'ExportPath' | ForEach-Object {
            Assert-RequiredParam -Name $_ -Value (Get-Variable -Name $_ -ValueOnly) -Action $Action
        }
    }
    'ImportOnly' {
        'TargetClusterName', 'ExportPath' | ForEach-Object {
            Assert-RequiredParam -Name $_ -Value (Get-Variable -Name $_ -ValueOnly) -Action $Action
        }
    }
}

# --- Module + logging setup ---
$moduleManifest = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'QumuloMigrate.psd1'
Import-Module -Name $moduleManifest -Force

function Connect-QumuloClusterForCli {
    # Thin wrapper choosing between the module's -CredentialPath and -Credential parameter sets:
    # a saved credential file if one was given, or an interactive Get-Credential prompt (nothing
    # written to disk) if not.
    param(
        [Parameter(Mandatory)]
        [string]$ClusterName,
        [string]$BaseUri,
        [string]$CredentialPath
    )

    $connectParams = @{ ClusterName = $ClusterName }
    if ($BaseUri) { $connectParams.BaseUri = $BaseUri }

    if ($CredentialPath) {
        $connectParams.CredentialPath = $CredentialPath
    }
    else {
        Write-Host "No saved credential path given for '$ClusterName' - prompting (not saved to disk)." -ForegroundColor Yellow
        $cred = Get-Credential -Message "Credentials for Qumulo cluster '$ClusterName'"
        if (-not $cred) {
            throw "QumuloMigrate: no credentials entered for '$ClusterName' - cancelled at the prompt."
        }
        $connectParams.Credential = $cred
    }

    return Connect-QumuloCluster @connectParams
}

if (-not $LogPath) {
    $logDir = Join-Path -Path $PSScriptRoot -ChildPath '..\Logs'
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $LogPath = Join-Path -Path $logDir -ChildPath "$Action-$stamp.log"
}
$csvPath = [System.IO.Path]::ChangeExtension($LogPath, '.csv')

Start-Transcript -Path $LogPath -Append | Out-Null

try {
    $source = $null
    $target = $null

    if ($SourceClusterName) {
        Write-Host "Connecting to source cluster '$SourceClusterName'..." -ForegroundColor Cyan
        $source = Connect-QumuloClusterForCli -ClusterName $SourceClusterName -BaseUri $SourceBaseUri -CredentialPath $SourceCredentialPath
    }
    if ($TargetClusterName) {
        Write-Host "Connecting to target cluster '$TargetClusterName'..." -ForegroundColor Cyan
        $target = Connect-QumuloClusterForCli -ClusterName $TargetClusterName -BaseUri $TargetBaseUri -CredentialPath $TargetCredentialPath
    }

    $results = switch ($Action) {
        'Migrate' {
            Import-QumuloConfig -SourceConnection $source -TargetConnection $target -ConfigType $ConfigType `
                -CreateMissingPaths:$CreateMissingPaths -OnConflict $OnConflict -ManifestPath $ManifestPath
        }
        'Backout' {
            Remove-QumuloConfig -Connection $target -ConfigType $ConfigType -Scope $BackoutScope `
                -ManifestPath $ManifestPath -Force:$Force
        }
        'ExportOnly' {
            Export-QumuloConfig -Connection $source -ConfigType $ConfigType -Path $ExportPath
            @() # Export-QumuloConfig's return is the config bundle, not a per-item result list.
        }
        'ImportOnly' {
            Import-QumuloConfig -Path $ExportPath -TargetConnection $target -ConfigType $ConfigType `
                -CreateMissingPaths:$CreateMissingPaths -OnConflict $OnConflict -ManifestPath $ManifestPath
        }
    }

    if ($results -and $results.Count) {
        $results | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8

        Write-Host "`n=== Summary ===" -ForegroundColor Cyan
        $results | Group-Object -Property ConfigType, Action | Sort-Object -Property Name | ForEach-Object {
            Write-Host ("  {0}: {1}" -f $_.Name, $_.Count)
        }

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        if ($failed.Count) {
            Write-Host "`n$($failed.Count) item(s) failed — see $csvPath for details." -ForegroundColor Red
        }

        Write-Host "`nDetailed results: $csvPath" -ForegroundColor Cyan
    }

    Write-Host "Log: $LogPath" -ForegroundColor Cyan
}
finally {
    Stop-Transcript | Out-Null
}
