#Requires -Version 5.1
<#
    .SYNOPSIS
    Creates a Desktop shortcut that launches the QumuloMigrate GUI directly - double-click it
    instead of opening a PowerShell prompt and typing the pwsh/powershell -sta -File command by hand.

    .DESCRIPTION
    Points the shortcut at pwsh.exe if PowerShell 7+ is installed, falling back to Windows
    PowerShell's powershell.exe otherwise - either way with -sta baked into the shortcut's own
    arguments, so there's nothing left to remember or get wrong at launch time.

    .PARAMETER StartMenu
    Also creates a shortcut in the current user's Start Menu, not just the Desktop.

    .EXAMPLE
    .\New-QumuloMigrateShortcut.ps1

    .EXAMPLE
    .\New-QumuloMigrateShortcut.ps1 -StartMenu
#>
[CmdletBinding()]
param(
    [switch]$StartMenu
)

$ErrorActionPreference = 'Stop'

$guiScript = Join-Path -Path $PSScriptRoot -ChildPath 'QumuloMigrateGui.ps1'
if (-not (Test-Path -LiteralPath $guiScript)) {
    throw "QumuloMigrate: could not find QumuloMigrateGui.ps1 next to this script - run this from its own folder (Gui\), not a copy of just this one file."
}

# Prefer pwsh (PowerShell 7+) if it's installed; fall back to Windows PowerShell otherwise. Both
# understand the same -sta/-File/-ExecutionPolicy arguments, so the shortcut works either way.
$pwshCmd = Get-Command -Name 'pwsh.exe' -ErrorAction SilentlyContinue
$targetExe = if ($pwshCmd) { $pwshCmd.Source } else { (Get-Command -Name 'powershell.exe').Source }
$arguments = '-sta -NoLogo -ExecutionPolicy Bypass -File "{0}"' -f $guiScript

function New-QumuloShortcutFile {
    param([Parameter(Mandatory)][string]$Path)
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = $targetExe
    $shortcut.Arguments = $arguments
    $shortcut.WorkingDirectory = $PSScriptRoot
    $shortcut.IconLocation = "$targetExe,0"
    $shortcut.Description = 'QumuloMigrate - migrate Qumulo cluster configuration between clusters'
    $shortcut.Save()
    Write-Host "Created shortcut: $Path" -ForegroundColor Green
}

$desktopPath = Join-Path -Path ([Environment]::GetFolderPath('Desktop')) -ChildPath 'QumuloMigrate.lnk'
New-QumuloShortcutFile -Path $desktopPath

if ($StartMenu) {
    $startMenuPath = Join-Path -Path ([Environment]::GetFolderPath('Programs')) -ChildPath 'QumuloMigrate.lnk'
    New-QumuloShortcutFile -Path $startMenuPath
}
