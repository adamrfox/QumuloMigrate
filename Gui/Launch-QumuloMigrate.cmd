@echo off
rem Double-click launcher for the QumuloMigrate GUI - no need to open a PowerShell prompt or
rem remember the -sta flag by hand. Uses %~dp0 (this file's own folder) to find the GUI script,
rem so it works no matter where this repo is cloned/copied to.

setlocal

set "GUI_SCRIPT=%~dp0QumuloMigrateGui.ps1"

where pwsh.exe >nul 2>nul
if %ERRORLEVEL% EQU 0 (
    pwsh.exe -sta -NoLogo -ExecutionPolicy Bypass -File "%GUI_SCRIPT%"
) else (
    powershell.exe -sta -NoLogo -ExecutionPolicy Bypass -File "%GUI_SCRIPT%"
)

if %ERRORLEVEL% NEQ 0 (
    echo.
    echo QumuloMigrate exited with an error - see above.
    pause
)
