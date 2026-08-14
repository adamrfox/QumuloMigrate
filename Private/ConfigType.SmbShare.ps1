function Get-QumuloSmbShare {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection
    )

    # populate-trustee-names resolves SIDs to friendly names in the response, which is useful for
    # the summary/log output; it's ignored on write, so it's harmless to always request.
    return Get-QumuloPaginatedList -Connection $Connection -Path '/v3/smb/shares/?populate-trustee-names=true' -ActivityLabel 'SMB shares'
}

function Get-QumuloSmbShareKey {
    # share_name is unique per cluster and is what clients actually connect to — the natural key.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)
    return $Item.share_name
}

function ConvertTo-QumuloPortableTrustee {
    <#
        .SYNOPSIS
        Reduces a trustee object to exactly one unambiguous identity reference, instead of
        forwarding every identity field the source cluster returned at once.

        .DESCRIPTION
        A trustee can be identified several different ways simultaneously (sid, auth_id, uid/gid,
        name+domain). auth_id in particular is very likely a cluster-internal identity-cache
        reference, not something portable across clusters even within the same AD domain - each
        cluster resolves and caches identities independently. Sending all of them together risks
        the target cluster finding they don't agree with each other, which Qumulo rejects outright:
        "one or more provided identities are not identical" - confirmed against a real cluster for
        a specific AD user/group trustee (a well-known one, Everyone/WORLD, worked fine, likely
        because well-known SIDs get a fixed auth_id on every cluster rather than a resolved one).
        Picking exactly one portable reference and letting the target re-resolve it avoids the
        whole class of mismatch.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Trustee)

    if ($Trustee.sid) {
        return [pscustomobject]@{ sid = $Trustee.sid }
    }
    # 0 is a legitimate uid/gid (root) - -ne $null rather than a truthiness check, which would
    # treat 0 as "not set" and wrongly fall through past it.
    if ($null -ne $Trustee.uid) {
        return [pscustomobject]@{ uid = $Trustee.uid }
    }
    if ($null -ne $Trustee.gid) {
        return [pscustomobject]@{ gid = $Trustee.gid }
    }
    if ($Trustee.name -and $Trustee.domain) {
        return [pscustomobject]@{ name = $Trustee.name; domain = $Trustee.domain }
    }

    # Nothing recognizably portable - pass it through unchanged rather than emit an empty trustee;
    # a later, visible API error beats silently dropping identity info.
    return $Trustee
}

function ConvertTo-QumuloSmbSharePayload {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Item)

    # Trustee names are a read-only convenience added by populate-trustee-names; dropped rather
    # than resubmitted (see ConvertTo-QumuloPortableTrustee for how the rest of the trustee is
    # narrowed down to one portable identity reference).
    $payload = $Item | Select-Object -Property * -ExcludeProperty id, permissions
    if ($Item.permissions) {
        # @(...) is load-bearing here, not decoration: piping a single-element array through
        # ForEach-Object and capturing the result collapses it back to a bare object (confirmed on
        # both PS 5.1 and PS7 - this isn't a ConvertFrom-Json quirk, ConvertFrom-Json itself
        # preserves single-item JSON arrays correctly on both). Without it, a share with exactly
        # one ACL entry serializes 'permissions' as a JSON object instead of a 1-element array, and
        # Qumulo's API rejects the whole request with "value ... for field 'permissions' could not
        # be parsed" - reproduced against a real cluster.
        $payload | Add-Member -MemberType NoteProperty -Name 'permissions' -Value (@(
            $Item.permissions | ForEach-Object {
                $entry = $_ | Select-Object -Property * -ExcludeProperty trustee_name
                if ($entry.trustee) {
                    $entry.trustee = ConvertTo-QumuloPortableTrustee -Trustee $entry.trustee
                }
                $entry
            }
        )) -Force
    }
    return $payload
}

function New-QumuloSmbShare {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [pscustomobject]$Payload,

        [switch]$CreateMissingPaths
    )

    $body = $Payload | Select-Object -Property *
    $body | Add-Member -MemberType NoteProperty -Name 'allow_fs_path_create' -Value ([bool]$CreateMissingPaths) -Force

    if (-not $PSCmdlet.ShouldProcess($body.share_name, 'Create SMB share on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method POST -Path '/v3/smb/shares/' -Body $body
}

function Set-QumuloSmbShare {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [Parameter(Mandatory)]
        [pscustomobject]$Payload
    )

    if (-not $PSCmdlet.ShouldProcess($Payload.share_name, 'Update SMB share on target cluster')) {
        return $null
    }

    return Invoke-QumuloApi -Connection $Connection -Method PUT -Path "/v3/smb/shares/$Id" -Body $Payload
}

function Remove-QumuloSmbShare {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id,

        [string]$DisplayName = $Id
    )

    if (-not $PSCmdlet.ShouldProcess($DisplayName, 'Delete SMB share on target cluster')) {
        return
    }

    Invoke-QumuloApi -Connection $Connection -Method DELETE -Path "/v3/smb/shares/$Id" -AllowNotFound | Out-Null
}
