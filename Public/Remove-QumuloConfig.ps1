function Remove-QumuloConfig {
    <#
        .SYNOPSIS
        Backout: removes NFS exports, SMB shares, snapshot policies, and/or quotas from a target
        cluster.

        .PARAMETER Scope
        'Tracked' (default): only removes items this tool previously created on this target, per
        its manifest — safe even if the target has unrelated pre-existing config.
        'All': removes every item of the selected type(s) on the target, regardless of origin,
        except for a small built-in safety exclusion (e.g. the root '/' NFS export) that is never
        removed even in this scope.

        .PARAMETER Force
        Skips the confirmation prompt. Without it, this cmdlet's normal -Confirm behavior applies
        (on for high-impact operations); combine with -WhatIf first to preview.

        .PARAMETER IncludeKeys
        Restricts the run to candidates whose natural key is in this list - everything else is
        recorded as Action=Skipped/Reason='Deselected in UI' rather than removed. Meant for a GUI
        (or any caller) that lets a user narrow a backout below whole-scope granularity; omit it
        (the default, $null) to consider every candidate, matching the CLI's existing behavior.
        Combine with -WhatIf to get the full candidate list back without removing anything - this is
        how a GUI populates its selection list before the user picks what to actually remove.

        .OUTPUTS
        One result object per item considered: ConfigType, Key, Action (Removed/Skipped/Failed), Reason.

        .EXAMPLE
        Remove-QumuloConfig -Connection $target -ConfigType SmbShares -Scope Tracked -WhatIf

        .EXAMPLE
        Remove-QumuloConfig -Connection $target -ConfigType All -Scope All -Force
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [ValidateSet('NfsExports', 'SmbShares', 'SnapshotPolicies', 'Quotas', 'All')]
        [string[]]$ConfigType,

        [ValidateSet('Tracked', 'All')]
        [string]$Scope = 'Tracked',

        [string]$ManifestPath,

        [switch]$Force,

        [string[]]$IncludeKeys
    )

    # Built-in guardrails: never remove these, even under -Scope All, because doing so can strand
    # access to the cluster entirely. Keyed by ConfigType -> natural key (see Get-Qumulo<Type>Key).
    $neverRemove = @{
        NfsExports = @('/')
    }

    $types = Resolve-QumuloConfigTypeList -ConfigType $ConfigType
    $results = [System.Collections.Generic.List[object]]::new()

    if ($Force) { $ConfirmPreference = 'None' }

    foreach ($type in $types) {
        $handler = Get-QumuloConfigTypeHandler -ConfigType $type
        $excluded = @($neverRemove[$type])

        if ($Scope -eq 'Tracked') {
            $manifest = Get-QumuloManifest -ClusterName $Connection.ClusterName -ManifestPath $ManifestPath
            $candidates = @($manifest.Entries | Where-Object { $_.ConfigType -eq $type } | ForEach-Object {
                [pscustomobject]@{ id = $_.Id; Key = $_.Key }
            })
        }
        else {
            $existing = & $handler.Get -Connection $Connection
            $candidates = @($existing | ForEach-Object {
                $item = $_
                # SnapshotPolicies/Quotas identify themselves by directory path, which the raw
                # list entry doesn't carry (Quotas: just id/limit) - resolve it the same way
                # Export-QumuloConfig does, purely for a readable Key here. The id used for the
                # actual delete always comes from the raw item itself, never from this.
                $key = if ($handler.ConvertNeedsConnection) {
                    $converted = & $handler.ConvertToPayload -Connection $Connection -Item $item
                    if ($converted) { & $handler.GetKey -Item $converted } else { $null }
                }
                else {
                    & $handler.GetKey -Item $item
                }
                [pscustomobject]@{ id = $item.id; Key = $key }
            })
        }

        Write-Verbose "QumuloMigrate: backout ($Scope) considering $($candidates.Count) $($handler.Label)(s) on '$($Connection.ClusterName)'."

        foreach ($candidate in $candidates) {
            $result = [pscustomobject]@{
                ConfigType = $type
                Key        = $candidate.Key
                Action     = $null
                Reason     = $null
            }

            if ($candidate.Key -and $candidate.Key -in $excluded) {
                $result.Action = 'Skipped'
                $result.Reason = 'Protected default entry'
                $results.Add($result)
                continue
            }

            if ($null -ne $IncludeKeys -and $candidate.Key -notin $IncludeKeys) {
                $result.Action = 'Skipped'
                $result.Reason = 'Deselected in UI'
                $results.Add($result)
                continue
            }

            try {
                # ShouldProcess is called here - once per item, but all within this one
                # Remove-QumuloConfig invocation - rather than inside the inner Remove-Qumulo<Type>
                # call. "Yes to All" at an interactive prompt only suppresses further prompts within
                # the SAME cmdlet invocation; calling a fresh advanced function per item (as the old
                # code did, via -Confirm:(-not $Force) on the inner call) starts a brand new
                # confirmation context each time; "Yes to All" on item 1 had no way to reach item 2 -
                # confirmed against a real cluster during backout. The inner call always passes
                # -Confirm:$false now since the decision was already made right here.
                if (-not $PSCmdlet.ShouldProcess($candidate.Key, "Delete $($handler.Label) from target cluster")) {
                    $result.Action = 'Skipped'
                    $result.Reason = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
                    $results.Add($result)
                    continue
                }

                & $handler.Remove -Connection $Connection -Id $candidate.id -DisplayName $candidate.Key -Confirm:$false

                Remove-QumuloManifestEntry -ClusterName $Connection.ClusterName -ConfigType $type -Id $candidate.id -ManifestPath $ManifestPath
                $result.Action = 'Removed'
                $results.Add($result)
            }
            catch {
                $result.Action = 'Failed'
                $result.Reason = $_.Exception.Message
                $results.Add($result)
                Write-Warning "QumuloMigrate: failed to remove $($handler.Label) '$($candidate.Key)': $_"
            }
        }
    }

    Write-Progress -Activity 'QumuloMigrate' -Completed

    # See the matching comment in Import-QumuloConfig: -NoEnumerate keeps a single-result run a real
    # 1-element collection (with a working .Count) on Windows PowerShell 5.1 too, not just PS7+.
    Write-Output -NoEnumerate $results
}
