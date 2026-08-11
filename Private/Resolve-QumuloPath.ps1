function Get-QumuloFileAttributesByRef {
    <#
        .SYNOPSIS
        Shared implementation: fetches file attributes for a Qumulo file reference. Qumulo's
        file-system API accepts this {ref} as either a numeric file ID or a URL-encoded absolute
        path - Resolve-QumuloPath and Get-QumuloFileAttributesById are the same call with
        different-shaped refs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Ref
    )

    return Invoke-QumuloApi -Connection $Connection -Method GET -Path "/v1/files/$Ref/info/attributes" -AllowNotFound
}

function Resolve-QumuloPath {
    <#
        .SYNOPSIS
        Resolves a filesystem path (e.g. '/data/finance') on a cluster to its file attributes,
        including the file ID needed by quota and snapshot-policy calls.

        .OUTPUTS
        The file attributes object (with an 'id' property) if the path exists, otherwise $null.
        Never throws for a missing path — that's a normal, expected outcome callers branch on.

        .NOTES
        Uses GET /v1/files/{ref}/info/attributes with the URL-encoded path itself as {ref}. This
        replaced an earlier attempt using POST /v1/files/resolve as a path->id batch resolver:
        against a real cluster, that endpoint turned out to expect file IDs as input, not paths -
        the reverse of what's needed here ("file ID" decode_error when fed a path). This reuses the
        exact endpoint Get-QumuloFileAttributesById already uses successfully for id->path lookups,
        just with a path-shaped ref instead of a numeric one - not yet independently confirmed
        against a real cluster for the path-ref case specifically, worth flagging if it errors.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $normalized = if ($Path.StartsWith('/')) { $Path } else { "/$Path" }
    $ref = [Uri]::EscapeDataString($normalized)

    return Get-QumuloFileAttributesByRef -Connection $Connection -Ref $ref
}

function Get-QumuloFileAttributesById {
    <#
        .SYNOPSIS
        Reverse of Resolve-QumuloPath: given a file/directory ID (as stored on a snapshot policy's
        or quota's directory reference), returns its attributes, including its path — needed
        because those two config types identify a directory by ID, and IDs aren't portable
        between clusters, only the path is.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Id
    )

    return Get-QumuloFileAttributesByRef -Connection $Connection -Ref $Id
}
