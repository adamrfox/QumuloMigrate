# QumuloMigrate

Migrates basic configuration — NFS exports, SMB shares, snapshot policies, and directory quotas —
from one Qumulo cluster to another over the Qumulo REST API. Built for a one-time cluster
migration: pull config from the old cluster, push it to the new one, with a backout path if
something needs to be undone.

Works on both Windows PowerShell 5.1 and PowerShell 7+.

There's also a [one-page cheat sheet](https://claude.ai/code/artifact/28af33f3-2776-4a85-ae6e-b69b4e790827)
if PowerShell itself is new to you — see `docs/` for its source.

## Requirements

- Network access from wherever this runs to the REST API (port 8000 by default) of both clusters.
- An account on each cluster with permission to read/write the relevant config (NFS/SMB/snapshot
  policy/quota admin privileges).
- For running the test suite: [Pester](https://pester.dev) 5.5+ (`Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser`).

## Setup

```powershell
Import-Module .\QumuloMigrate\QumuloMigrate.psd1

# Optional, one-time per cluster: prompts for username/password and saves an encrypted credential
# file. The file is DPAPI-encrypted to the current Windows user + machine — it cannot be copied
# elsewhere and used; re-run this on whichever machine will actually run the migration.
New-QumuloCredential -ClusterName old-cluster -Path C:\creds\old.cred.xml
New-QumuloCredential -ClusterName new-cluster -Path C:\creds\new.cred.xml
```

Saving a credential file is optional — if you'd rather not persist anything to disk, skip this and
just leave `-SourceCredentialPath`/`-TargetCredentialPath` off the commands below; the script
prompts for that cluster's credentials interactively instead. The two approaches can be mixed
per-cluster in the same run.

## GUI

Everything below also works from a native Windows GUI, if the command line isn't your thing — same
four actions, same underlying module, plus a checkbox next to every discovered item so a run isn't
all-or-nothing per config type.

- **Double-click `Gui\Launch-QumuloMigrate.cmd`** — works immediately, no setup.
- **Or run `Gui\New-QumuloMigrateShortcut.ps1` once** to add a "QumuloMigrate" shortcut to your
  Desktop (pass `-StartMenu` to also add one there) — the shortcut has `-sta` baked into it, so
  there's nothing to remember at launch time either way.
- **Or run it directly**: `pwsh -sta -File .\Gui\QumuloMigrateGui.ps1` (the `-sta` is required —
  PowerShell's WPF support needs it, and the error message without it is a lot less obvious than
  the flag itself).

## Usage

All examples use the CLI wrapper, `Scripts\Migrate-QumuloConfig.ps1`. `-ConfigType` accepts any
combination of `NfsExports`, `SmbShares`, `SnapshotPolicies`, `Quotas`, or `All`.

**Always dry-run a real migration first with `-WhatIf`.**

```powershell
# Preview a full migration
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
    -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
    -CreateMissingPaths -WhatIf

# Run it for real
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
    -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
    -CreateMissingPaths

# Just NFS exports and SMB shares
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType NfsExports, SmbShares `
    -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml `
    -CreateMissingPaths

# No saved credential files — prompts for each cluster's credentials interactively instead
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Migrate -ConfigType All `
    -SourceClusterName old-cluster -TargetClusterName new-cluster -CreateMissingPaths
```

### Staged / offline migration

If the two clusters aren't reachable at the same time (or from the same host), export now and
import later:

```powershell
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action ExportOnly -ConfigType All -ExportPath C:\migration\export.json `
    -SourceClusterName old-cluster -SourceBaseUri https://qumulo-old:8000 -SourceCredentialPath C:\creds\old.cred.xml

.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action ImportOnly -ConfigType All -ExportPath C:\migration\export.json -CreateMissingPaths `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml
```

### Backout

Removes config from the **target** cluster. `-BackoutScope Tracked` (default) only removes items
this tool created there, tracked in a per-target manifest at `~\.qumulo-migrate\<cluster>.manifest.json`.
`-BackoutScope All` removes everything of the selected type(s) on the target, except a small
built-in protected list (currently just the root `/` NFS export).

```powershell
# Preview
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Backout -ConfigType SmbShares -BackoutScope Tracked -WhatIf `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml

# For real, unattended (skips the confirm prompt)
.\QumuloMigrate\Scripts\Migrate-QumuloConfig.ps1 -Action Backout -ConfigType SmbShares -BackoutScope Tracked -Force `
    -TargetClusterName new-cluster -TargetBaseUri https://qumulo-new:8000 -TargetCredentialPath C:\creds\new.cred.xml
```

### Conflict handling

If a source item's natural key (export path, share name, snapshot policy name, quota directory)
already exists on the target, `-OnConflict Skip` (default) leaves it alone and reports it as
skipped; `-OnConflict Overwrite` deletes and recreates it to match the source.

## Output

Every run writes a transcript log and a per-item CSV (Created/Updated/Skipped/Failed + reason) to
`Logs\` next to the script, or wherever `-LogPath` points.

## Before the real cutover

This was built from Qumulo's published REST API reference, but exact request/response field names
should be confirmed against the customer's actual running Core version — the two clusters could be
on different versions. Recommended sequence:

1. `Invoke-Pester .\QumuloMigrate\Tests` — unit tests run against mocked API calls, no cluster
   needed, catch logic regressions.
2. `-WhatIf` against the real clusters, all config types, to confirm connectivity/auth/discovery
   work end-to-end without writing anything.
3. A small real run against one config type/one item (e.g. `-ConfigType NfsExports` against a
   single test export) to confirm the payload shape round-trips correctly on the target's Core
   version, before running the full migration.

## Module layout

```
QumuloMigrate.psd1 / .psm1     Module manifest + loader
Public/                        Connect-QumuloCluster, New-QumuloCredential, Export-/Import-/Remove-QumuloConfig, Invoke-QumuloMigration
Private/
  Invoke-QumuloApi.ps1         Core REST wrapper: auth header, self-signed cert trust, error handling
  Resolve-QumuloPath.ps1       Path <-> file ID resolution
  New-QumuloDirectory.ps1      Recursive directory creation (used by -CreateMissingPaths for
                                snapshot policies / quotas, which reference a directory by ID
                                rather than accepting an inline "create it" flag like NFS/SMB do)
  ConfigType.*.ps1             Get-/New-/Remove- trio + natural-key + payload conversion, one file
                                per config type
  ConfigTypeRegistry.ps1       Maps a config type name to its ConfigType.*.ps1 functions, by name
                                (not captured scriptblock — see the note in that file) so
                                Export-/Import-/Remove-QumuloConfig can stay generic
  Manifest.ps1                 Per-target-cluster record of what this tool created, for backout
Scripts/Migrate-QumuloConfig.ps1   CLI entry point
Tests/                         Pester tests (mocked API calls)
```
