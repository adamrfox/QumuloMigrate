function ConvertTo-QumuloEntryList {
    <#
        .SYNOPSIS
        Normalizes a single page of a Qumulo list-endpoint response into a clean, guaranteed-array
        list of items. Pagination itself is handled by Get-QumuloPaginatedList, which calls this
        once per page - this only deals with one response object at a time.

        .DESCRIPTION
        Handles two things that otherwise silently corrupt results:

        1. The wrapper key isn't uniform across endpoints - confirmed against a real cluster:
           NFS exports/SMB shares/snapshot policies use {"entries": [...]}, but quotas uses
           {"quotas": [...]} instead. Some endpoints may also return a bare array directly with no
           wrapper at all. -WrapperProperty lets each caller say which key its own endpoint uses;
           a bare array or an unrecognized shape both fall through to using the response as-is.

        2. `@($x)` in PowerShell does NOT reliably give "an empty array for nothing, one item for
           one item" - wrapping a bare $null gives a *one-element array containing $null*, not an
           empty array. That single null then blows up the first mandatory -Item parameter it's
           passed to, which is exactly what happens if the wrapper-key assumption is wrong for a
           given endpoint (accessing a missing property just returns $null, not an error, so
           nothing catches it upstream). Piping through Where-Object here - rather than wrapping
           raw with @() - is what actually filters that out.

        .PARAMETER Response
        The already-deserialized response object from Invoke-QumuloApi, for one page.

        .PARAMETER WrapperProperty
        The property name this endpoint wraps its list in. Defaults to 'entries', which covers
        most endpoints; pass the real one for endpoints confirmed to differ (e.g. 'quotas').
    #>
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)]
        [object]$Response,

        [string]$WrapperProperty = 'entries'
    )

    process {
        if ($null -eq $Response) { return }

        $list = if ($Response -is [pscustomobject] -and $Response.PSObject.Properties.Match($WrapperProperty).Count -gt 0) {
            $Response.$WrapperProperty
        }
        else {
            $Response
        }

        $list | Where-Object { $_ }
    }
}

function Get-QumuloPaginatedList {
    <#
        .SYNOPSIS
        Fetches every page of a Qumulo list endpoint and returns the combined, flattened item list.

        .DESCRIPTION
        Confirmed against a real cluster: paging.next, when non-empty, is itself the URI to GET for
        the next page (not a bare cursor token needing to be assembled into a query string), so
        this just follows it - as either a relative API path or a full URL - until it comes back
        empty.

        .PARAMETER Path
        The first page's path, e.g. '/v1/files/quotas/'.

        .PARAMETER ActivityLabel
        Human-readable name used only for Write-Progress ("Listing $ActivityLabel..."), e.g.
        'NFS exports'. Defaults to -Path itself, which is legible enough but not pretty.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Connection,

        [Parameter(Mandatory)]
        [string]$Path,

        [string]$WrapperProperty = 'entries',

        [string]$ActivityLabel = $Path
    )

    $items = [System.Collections.Generic.List[object]]::new()
    $nextPath = $Path
    $pageCount = 0

    while ($nextPath) {
        $pageCount++
        if ($pageCount -gt 500) {
            # Backstop against an unexpected paging.next loop (e.g. a server bug echoing the same
            # link back) turning into an infinite fetch - 500 pages is far beyond any real cluster.
            throw "QumuloMigrate: aborting pagination for '$Path' after 500 pages - paging.next may not be advancing as expected."
        }

        # Not just cosmetic: a listing that needs several pages was exactly the kind of step that
        # looked "stuck" with nothing to show for it - a GUI reads its own background job's
        # Write-Progress stream (see Gui\Runspace\Invoke-QumuloGuiJob.ps1) and turns each of these
        # into a log line in real time.
        $statusText = "Listing $ActivityLabel on '$($Connection.ClusterName)'..."
        if ($pageCount -gt 1) { $statusText = "Listing $ActivityLabel on '$($Connection.ClusterName)' (page $pageCount)..." }
        Write-Progress -Activity 'QumuloMigrate' -Status $statusText

        $response = Invoke-QumuloApi -Connection $Connection -Method GET -Path $nextPath
        ($response | ConvertTo-QumuloEntryList -WrapperProperty $WrapperProperty) | ForEach-Object { $items.Add($_) }

        $nextPath = $null
        if ($response -is [pscustomobject] -and $response.PSObject.Properties.Match('paging').Count -gt 0 -and $response.paging.next) {
            $nextPath = $response.paging.next
            if ($nextPath -match '^https?://') {
                # An absolute URL rather than a relative API path - reduce it to path+query so it
                # still goes through Invoke-QumuloApi's normal BaseUri-prefixing.
                $nextPath = ([Uri]$nextPath).PathAndQuery
            }
        }
    }

    if ($pageCount -gt 1) {
        Write-Verbose "QumuloMigrate: fetched $pageCount pages for '$Path' ($($items.Count) item(s) total)."
    }

    return @($items)
}
