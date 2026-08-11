# docs/

`cheatsheet.html` is the source for the [QumuloMigrate cheat sheet artifact](https://claude.ai/code/artifact/28af33f3-2776-4a85-ae6e-b69b4e790827) —
a one-page PowerShell reference for running the migration tool, written for someone new to
PowerShell. It's a fully self-contained HTML file (fonts inlined as base64 data URIs, no external
requests) and can be opened directly in a browser.

## Updating it

Don't hand-edit `cheatsheet.html` directly — it's a generated file with large inlined font data
mixed into the markup. Edit the source instead:

```
cheatsheet-src/
  template.html   the actual editable HTML/CSS, with __PLEXMONO400__ / __PLEXMONO500__ /
                   __PLEXMONO600__ / __PLEXSANSVAR__ placeholders where fonts get inlined
  fonts/*.woff2   IBM Plex Mono/Sans, subset to latin
  build.ps1        substitutes the fonts into template.html -> ../cheatsheet.html
```

1. Edit `cheatsheet-src/template.html`.
2. Run `cheatsheet-src/build.ps1` to regenerate `cheatsheet.html`.
3. Commit both the template change and the regenerated `cheatsheet.html`.
4. Republish `cheatsheet.html` via the Artifact tool, passing the existing artifact's URL so it
   updates in place rather than creating a new one.
