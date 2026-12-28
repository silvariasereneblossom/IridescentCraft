@echo off
REM IridescentCraft Client Sync - PrismLauncher pre-launch hook
REM
REM Runs sync_client.ps1, after putting in place the <script>.new files the last sync
REM staged (a running script cannot be overwritten, so an update lands one launch later).
REM PrismLauncher pre-launch command:
REM   cmd.exe /c "$INST_MC_DIR/sync_client.bat"
REM Full re-download, for an instance that drifted:
REM   sync_client.bat -Force

setlocal enabledelayedexpansion
set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"

REM -- Phase -1: fetch a launcher script this instance lacks from main --
REM The .bat itself cannot: if it is missing, run the installer again.
for %%S in (sync_client.ps1 download_mods.ps1 cleanup_stale_jars.ps1) do (
    if not exist "%SCRIPT_DIR%\%%S" (
        echo   [SELF-HEAL] %%S missing, fetching from main HEAD...
        powershell -ExecutionPolicy Bypass -Command ^
            "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12;" ^
            "try { Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/silvariasereneblossom/IridescentCraft/main/.minecraft/distribution/client/%%S' -OutFile '%SCRIPT_DIR%\%%S' -UseBasicParsing -TimeoutSec 30 } catch { Write-Host '  [SELF-HEAL] FETCH FAILED:' $_.Exception.Message -ForegroundColor Yellow }"
        if exist "%SCRIPT_DIR%\%%S" (
            echo   [SELF-HEAL] %%S restored.
        ) else (
            echo   [SELF-HEAL] WARN: %%S still missing after fetch attempt.
        )
    )
)

set "FORCE_ARG="
if /i "%~1"=="-Force"  set "FORCE_ARG=-Force"
if /i "%~1"=="--force" set "FORCE_ARG=-Force"
if /i "%~1"=="/force"  set "FORCE_ARG=-Force"

REM -- Phase 0: put the staged <name>.new files in place, then sync --
REM One of them can be this .bat, and cmd.exe reads a batch file on from a byte offset
REM while it runs. So everything from here to the end is one block in parentheses: cmd
REM reads a block whole before it starts it, and never looks at the replaced file.
REM sync_client.ps1 runs the stale-jar cleanup itself and ends with 0. Any other code means
REM it did not get through: the cleanup then runs from here, so removed mods go anyway.
(
    for %%F in (sync_client.ps1 sync_client.bat download_mods.ps1 cleanup_stale_jars.ps1) do (
        if exist "%SCRIPT_DIR%\%%F.new" (
            echo   [STAGE] Applying staged update: %%F
            move /y "%SCRIPT_DIR%\%%F.new" "%SCRIPT_DIR%\%%F" >nul
            if errorlevel 1 (
                echo   [STAGE] ERROR: move failed for %%F. File may be locked or in use.
            ) else (
                echo   [STAGE] Swap OK: %%F
            )
        )
    )
    powershell -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\sync_client.ps1" %FORCE_ARG%
    if errorlevel 1 (
        echo   [WARN] sync_client.ps1 stopped early. Running the stale-jar cleanup on its own.
        if exist "%SCRIPT_DIR%\cleanup_stale_jars.ps1" powershell -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\cleanup_stale_jars.ps1" -ModsDir "%SCRIPT_DIR%\mods" -IndexDir "%SCRIPT_DIR%\mods\.index" -KeepDrifted
    )
    exit /b 0
)

REM Only a bat from before 2026-12-29 that has just replaced itself with this file gets
REM below: it reads on at byte 4208 (LF) or 4285 (CRLF), where its own loop ended. Both
REM have to fall on the semicolons, which cmd skips from any position. The file then
REM starts over. Checked by .minecraft/dev/delivery/test_client_sync.ps1.
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
"%~f0" %*
