<#
    .SYNOPSIS
    Builds docs\cheatsheet.html from template.html + fonts\*.woff2 - i.e. regenerates the published
    cheat sheet artifact from its tracked source.

    .DESCRIPTION
    template.html contains __PLEXMONO400__ / __PLEXMONO500__ / __PLEXMONO600__ / __PLEXSANSVAR__
    placeholders where the IBM Plex Mono/Sans font files get inlined as base64 data URIs (the
    Artifact CSP blocks external font requests, so everything has to be self-contained). This script
    does that substitution and writes the result to ..\cheatsheet.html.

    .EXAMPLE
    .\build.ps1
    # then republish ..\cheatsheet.html via the Artifact tool, same URL as before
#>

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

$html = Get-Content -LiteralPath (Join-Path $here 'template.html') -Raw

$placeholders = @{
    '__PLEXMONO400__' = 'fonts\plexmono-400.woff2'
    '__PLEXMONO500__' = 'fonts\plexmono-500.woff2'
    '__PLEXMONO600__' = 'fonts\plexmono-600.woff2'
    '__PLEXSANSVAR__' = 'fonts\plexsans-var.woff2'
}

foreach ($placeholder in $placeholders.Keys) {
    $fontPath = Join-Path $here $placeholders[$placeholder]
    $bytes = [System.IO.File]::ReadAllBytes($fontPath)
    $b64 = [System.Convert]::ToBase64String($bytes)
    $html = $html.Replace($placeholder, $b64)
}

$leftover = [regex]::Matches($html, '__[A-Z]+__')
if ($leftover.Count) {
    throw "build.ps1: unreplaced placeholder(s) remain: $($leftover.Value -join ', ')"
}

$outPath = Join-Path $here '..\cheatsheet.html'
Set-Content -LiteralPath $outPath -Value $html -NoNewline -Encoding utf8

$size = (Get-Item $outPath).Length
"Built $outPath ({0:N0} bytes)" -f $size
