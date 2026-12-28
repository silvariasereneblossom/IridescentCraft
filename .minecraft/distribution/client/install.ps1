# =============================================================================
# IridescentCraft Client Installer v6
# =============================================================================
# Fully self-contained -- downloads all mods directly, no mrpack import.
# Creates the PrismLauncher instance with everything ready to launch.
# Safe to run again on an existing instance: it refreshes the pack's files and the mods,
# and keeps the player's settings, instance.cfg (memory, window, Java) and worlds.
# Tests: .minecraft/dev/delivery/test_client_sync.ps1 (Windows PowerShell 5.1).
# =============================================================================

param(
    [string]$DataDir = '',   # the PrismLauncher data folder (default: found, or downloaded)
    [switch]$Unattended           # no prompts, does not start PrismLauncher
)

$ErrorActionPreference = "Continue"
$ProgressPreference = 'SilentlyContinue'   # 5.1's progress bar slows large downloads many times
function Wait-Enter { if (-not $Unattended) { Read-Host "  Press Enter to exit" } }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# -- Banner --
try {
    Add-Type -MemberDefinition '[DllImport("kernel32.dll")]public static extern bool SetConsoleMode(IntPtr h,int m);[DllImport("kernel32.dll")]public static extern IntPtr GetStdHandle(int h);' -Name W -Namespace C
    $h = [C.W]::GetStdHandle(-11); [C.W]::SetConsoleMode($h, 7) | Out-Null
    $B = "$([char]27)[38;2;91;206;250m"; $P = "$([char]27)[38;2;245;169;184m"; $W = "$([char]27)[38;2;255;255;255m"; $R = "$([char]27)[0m"
    [Console]::Write("${B}  ==========================================${R}`n")
    [Console]::Write("${P}  IridescentCraft Client Installer${R}`n")
    [Console]::Write("${W}  Forge 1.20.1-47.4.6${R}`n")
    [Console]::Write("${P}  Iridescent Edition${R}`n")
    [Console]::Write("${B}  ==========================================${R}`n")
} catch {
    Write-Host "  =========================================="
    Write-Host "  IridescentCraft Client Installer"
    Write-Host "  Forge 1.20.1-47.4.6"
    Write-Host "  =========================================="
}
Write-Host ""

# -- Phase 1: Get distribution files --
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$distDir = $scriptDir
$tempDist = ''   # set only when this run makes the folder: the one thing the end deletes

if (-not (Test-Path "$distDir\mods\.index")) {
    Write-Host "  [1/5] Downloading distribution from GitHub..." -ForegroundColor Cyan
    Write-Host ""

    $distDir = "$env:TEMP\IridescentCraft-dist"
    $repoZip = "$env:TEMP\IridescentCraft-repo.zip"
    $repoExtract = "$env:TEMP\IridescentCraft-repo-extract"

    try {
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'Mozilla/5.0 IridescentCraft-Installer')
        Write-Host "    Downloading repository (large, please wait)..."
        Write-Host "    This is a one-time download. Future updates are much smaller." -ForegroundColor DarkGray
        $wc.DownloadFile('https://github.com/silvariasereneblossom/IridescentCraft/archive/refs/heads/main.zip', $repoZip)
        $wc.Dispose()

        if (-not (Test-Path $repoZip) -or (Get-Item $repoZip).Length -lt 1000000) {
            throw "Download failed or file too small"
        }

        $zipSize = [math]::Round((Get-Item $repoZip).Length / 1MB, 0)
        Write-Host "    Downloaded: $zipSize MB"
        Write-Host "    Extracting client distribution..."

        if (Test-Path $repoExtract) { Remove-Item $repoExtract -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($repoZip, $repoExtract)

        $subDir = (Get-ChildItem $repoExtract -Directory | Select-Object -First 1).FullName
        $srcDir = "$subDir\.minecraft\distribution\client"

        if (-not (Test-Path "$srcDir\mods\.index")) {
            throw "Could not find client distribution in downloaded repo"
        }

        # Copy client distribution to temp location
        if (Test-Path $distDir) { Remove-Item $distDir -Recurse -Force }
        Copy-Item $srcDir $distDir -Recurse -Force
        $tempDist = $distDir

        # Cleanup repo download
        Remove-Item $repoZip -Force -ErrorAction SilentlyContinue
        Remove-Item $repoExtract -Recurse -Force -ErrorAction SilentlyContinue

        $fileCount = (Get-ChildItem $distDir -Recurse -File).Count
        Write-Host "    [OK] Distribution ready ($fileCount files)." -ForegroundColor Green
    } catch {
        Write-Host "  ERROR: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host ""
        Write-Host "  If download fails, try cloning the repo manually:" -ForegroundColor Yellow
        Write-Host "  https://github.com/silvariasereneblossom/IridescentCraft" -ForegroundColor Yellow
        # Cleanup partial downloads
        Remove-Item $repoZip -Force -ErrorAction SilentlyContinue
        Remove-Item $repoExtract -Recurse -Force -ErrorAction SilentlyContinue
        Wait-Enter
        exit 1
    }
} else {
    Write-Host "  [1/5] Using local distribution files." -ForegroundColor Green
}
Write-Host ""

# -- Phase 2: Find or create PrismLauncher data directory --
Write-Host "  [2/5] Locating PrismLauncher..." -ForegroundColor Cyan

# Find PrismLauncher and its data directory
$prismExe = $null
$prismDataDir = $null
if ($DataDir) { $prismDataDir = $DataDir }

if (-not $DataDir) {
$searchPaths = @(
    "$env:LOCALAPPDATA\Programs\PrismLauncher\prismlauncher.exe",
    "$env:ProgramFiles\PrismLauncher\prismlauncher.exe",
    "${env:ProgramFiles(x86)}\PrismLauncher\prismlauncher.exe",
    "$env:LOCALAPPDATA\PrismLauncher\prismlauncher.exe",
    "$env:APPDATA\PrismLauncher\prismlauncher.exe"
)
foreach ($p in $searchPaths) {
    if (Test-Path $p) { $prismExe = $p; break }
}
if (-not $prismExe) {
    $found = Get-Command prismlauncher.exe -ErrorAction SilentlyContinue
    if ($found) { $prismExe = $found.Source }
}
if (-not $prismExe) {
    $found = Get-ChildItem -Path $env:LOCALAPPDATA, $env:APPDATA, $env:USERPROFILE -Filter 'prismlauncher.exe' -Recurse -Depth 4 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $prismExe = $found.FullName }
}

# Determine data directory
foreach ($candidate in @("$env:APPDATA\PrismLauncher", "$env:LOCALAPPDATA\PrismLauncher")) {
    if (Test-Path "$candidate\instances") { $prismDataDir = $candidate; break }
}
# Check portable (next to exe)
if (-not $prismDataDir -and $prismExe) {
    $exeDir = Split-Path $prismExe -Parent
    if (Test-Path "$exeDir\instances") { $prismDataDir = $exeDir }
}

if (-not $prismDataDir) {
    # Default to AppData\Roaming (most common)
    $prismDataDir = "$env:APPDATA\PrismLauncher"
}

if (-not $prismExe) {
    Write-Host "    PrismLauncher not found. Downloading..." -ForegroundColor Yellow
    try {
        $prismDir = "$env:LOCALAPPDATA\PrismLauncher"
        $prismZip = "$env:TEMP\PrismLauncher-Portable.zip"
        New-Item -ItemType Directory -Path $prismDir -Force | Out-Null
        $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/PrismLauncher/PrismLauncher/releases/latest' -UseBasicParsing
        $asset = $release.assets | Where-Object { $_.name -match 'Windows-MSVC-Portable.*\.zip$' -and $_.name -notmatch 'arm' } | Select-Object -First 1
        if ($asset) {
            Write-Host "    Downloading: $($asset.name)"
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $prismZip -UseBasicParsing
            Expand-Archive -Path $prismZip -DestinationPath $prismDir -Force
            Remove-Item $prismZip -Force -ErrorAction SilentlyContinue
            $found = Get-ChildItem -Path $prismDir -Filter 'prismlauncher.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($found) { $prismExe = $found.FullName; $prismDataDir = $prismDir }
            Write-Host "    [OK] PrismLauncher installed." -ForegroundColor Green
        }
    } catch {
        Write-Host "    WARNING: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

}

$instancesDir = "$prismDataDir\instances"
New-Item -ItemType Directory -Path $instancesDir -Force | Out-Null
Write-Host "    PrismLauncher data: $prismDataDir" -ForegroundColor DarkGray
Write-Host "    Instances: $instancesDir" -ForegroundColor DarkGray
Write-Host ""

# -- Phase 3: Create or refresh the instance --
$instanceDir = "$instancesDir\IridescentCraft"
$mcDir = "$instanceDir\.minecraft"
$modsDir = "$mcDir\mods"

if (Test-Path -LiteralPath "$instanceDir\.git") {
    Write-Host "  $instanceDir is a git clone of the pack: it updates itself at every launch" -ForegroundColor Yellow
    Write-Host "  and this installer would mix two copies in it. Nothing was changed." -ForegroundColor Yellow
    if ($tempDist) { Remove-Item -LiteralPath $tempDist -Recurse -Force -ErrorAction SilentlyContinue }
    Wait-Enter
    exit 1
}

$syncScript = "$distDir\sync_client.ps1"
$playerPatterns = @(& $syncScript -ListPlayerFiles)
if ($playerPatterns.Count -eq 0) {
    Write-Host "  ERROR: $syncScript did not name the player's setting files. Nothing was changed." -ForegroundColor Red
    Wait-Enter
    exit 1
}

if (Test-Path -LiteralPath "$instanceDir\instance.cfg") {
    Write-Host "  [3/5] Refreshing the IridescentCraft instance (settings and worlds are kept)..." -ForegroundColor Cyan
} else {
    Write-Host "  [3/5] Creating IridescentCraft instance..." -ForegroundColor Cyan
}
New-Item -ItemType Directory -Path $modsDir -Force | Out-Null

# instance.cfg
# OverrideCommands + PreLaunchCommand run sync_client.bat at every launch, which keeps the
# instance on the pack's current commit. The .bat and not the .ps1: it puts the script
# updates the last sync staged in place before it starts the .ps1.
# OverrideJavaArgs + JvmArgs=-noverify: the patched JARs (Patchouli, Ars Nouveau) fail
# JVM verification without it, so the first launch would crash.
$cfgPath = "$instanceDir\instance.cfg"
$preLaunch = 'cmd.exe /c "$INST_MC_DIR/sync_client.bat"'
if (-not (Test-Path -LiteralPath $cfgPath)) {
@"
[General]
ConfigVersion=1.3
InstanceType=OneSix
MCLaunchMethod=LauncherPart
OverrideMemory=true
MaxMemAlloc=12288
MinMemAlloc=4096
iconKey=default
name=IridescentCraft
OverrideCommands=true
PreLaunchCommand=$preLaunch
OverrideJavaArgs=true
JvmArgs=-noverify
"@ | Set-Content -LiteralPath $cfgPath -Encoding UTF8
} else {
    # An existing file is the player's (memory, window, Java): only the keys the pack
    # cannot run without are corrected, and only when they are missing or off. A
    # pre-launch command of the player's own stays.
    $lines = @([System.IO.File]::ReadAllLines($cfgPath))
    $before = $lines -join "`n"
    function Get-CfgValue([string]$Key) {
        foreach ($l in $script:lines) { if ($l.StartsWith('[') -and $l -ne '[General]') { break }; if ($l.StartsWith("$Key=")) { return $l.Substring($Key.Length + 1) } }
        return $null
    }
    function Set-CfgValue([string]$Key, [string]$Value) {
        $out = @(); $done = $false; $inGeneral = $true
        foreach ($l in $script:lines) {
            if ($l.StartsWith('[')) { $inGeneral = ($l -eq '[General]') }
            if ($inGeneral -and $l.StartsWith("$Key=")) { if (-not $done) { $out += "$Key=$Value"; $done = $true }; continue }
            $out += $l
            if ($l -eq '[General]' -and $null -eq (Get-CfgValue $Key)) { $out += "$Key=$Value"; $done = $true }
        }
        if (-not $done) { $out = @('[General]', "$Key=$Value") + $out }
        $script:lines = $out
    }
    if ((Get-CfgValue 'OverrideCommands') -ne 'true') { Set-CfgValue 'OverrideCommands' 'true' }
    $pre = Get-CfgValue 'PreLaunchCommand'
    if (-not $pre -or $pre -match 'sync_client\.ps1') { Set-CfgValue 'PreLaunchCommand' $preLaunch }
    if ((Get-CfgValue 'OverrideJavaArgs') -ne 'true') { Set-CfgValue 'OverrideJavaArgs' 'true' }
    $jvm = "$(Get-CfgValue 'JvmArgs')"
    if ($jvm -notmatch '-noverify') { Set-CfgValue 'JvmArgs' ("-noverify $jvm".Trim()) }
    if (($lines -join "`n") -ne $before) {
        [System.IO.File]::WriteAllLines($cfgPath, $lines, (New-Object System.Text.UTF8Encoding $false))
        Write-Host "    instance.cfg... corrected the pre-launch command / Java arguments, kept the rest"
    } else {
        Write-Host "    instance.cfg... kept"
    }
}

# mmc-pack.json: written when it is missing or names another Forge version than the pack's.
$packPath = "$instanceDir\mmc-pack.json"
if (-not (Test-Path -LiteralPath $packPath) -or -not (Select-String -LiteralPath $packPath -Pattern '47.4.6' -SimpleMatch -Quiet)) {
@"
{
    "components": [
        {"cachedName":"Minecraft","cachedVersion":"1.20.1","important":true,"uid":"net.minecraft","version":"1.20.1"},
        {"cachedName":"Forge","cachedVersion":"47.4.6","uid":"net.minecraftforge","version":"47.4.6"}
    ],
    "formatVersion": 1
}
"@ | Set-Content -LiteralPath $packPath -Encoding UTF8
}

# instgroups.json
if (-not (Test-Path "$instancesDir\instgroups.json")) {
    '{"formatVersion":1,"groups":{}}' | Set-Content "$instancesDir\instgroups.json" -Encoding UTF8
}

# Copy configs, kubejs and defaultconfigs file by file, into the folders and not beside
# them: Copy-Item of a folder onto an existing one makes config\config on a second run.
# The player's settings are left alone; a default is written only when there is none.
function Copy-PackTree([string]$From, [string]$To, [string]$Prefix) {
    $base = (Get-Item -LiteralPath $From).FullName.TrimEnd('\')
    $made = @{}
    foreach ($f in @(Get-ChildItem -LiteralPath $base -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($base.Length + 1)
        $repoRel = "$Prefix/" + ($rel -replace '\\', '/')
        $mine = $false
        foreach ($p in $playerPatterns) { if ($repoRel -like $p) { $mine = $true; break } }
        if ($mine) { continue }
        $dest = Join-Path $To $rel
        $dir = Split-Path $dest -Parent
        if (-not $made.ContainsKey($dir)) { [void][System.IO.Directory]::CreateDirectory($dir); $made[$dir] = $true }
        Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
    }
}
foreach ($dir in @('config', 'defaultconfigs', 'kubejs')) {
    if (Test-Path -LiteralPath "$distDir\$dir") {
        Copy-PackTree "$distDir\$dir" "$mcDir\$dir" $dir
        Write-Host "    $dir... OK"
    }
}
& $syncScript -SeedPlayerFiles "$distDir\player_defaults" -McDir $mcDir

# The scripts the pre-launch command runs, and the manifest that says which build of each
# custom jar is the right one. Until 2026-12-29 the manifest was not copied: the cleanup
# then judged the jars by whatever manifest the instance had.
foreach ($syncFile in @('sync_client.ps1', 'sync_client.bat', 'download_mods.ps1', 'cleanup_stale_jars.ps1', 'custom_jars_manifest.json')) {
    if (Test-Path -LiteralPath "$distDir\$syncFile") {
        Copy-Item -LiteralPath "$distDir\$syncFile" -Destination "$mcDir\$syncFile" -Force
        Write-Host "    $syncFile... OK"
    } else {
        Write-Host "    $syncFile... MISSING from the distribution" -ForegroundColor Red
    }
}

# The mod index: mirrored, so a mod that left the pack leaves the index too.
$indexDir = "$modsDir\.index"
[void][System.IO.Directory]::CreateDirectory($indexDir)
foreach ($old in @(Get-ChildItem -LiteralPath $indexDir -Filter '*.pw.toml' -File)) {
    if (-not (Test-Path -LiteralPath "$distDir\mods\.index\$($old.Name)")) { Remove-Item -LiteralPath $old.FullName -Force }
}
foreach ($toml in @(Get-ChildItem -LiteralPath "$distDir\mods\.index" -Filter '*.pw.toml' -File)) {
    Copy-Item -LiteralPath $toml.FullName -Destination "$indexDir\$($toml.Name)" -Force
}
$total = @(Get-ChildItem -LiteralPath $indexDir -Filter '*.pw.toml' -File).Count

# Copy custom JARs
$customJars = @(Get-ChildItem -LiteralPath "$distDir\mods" -Filter '*.jar' -File -ErrorAction SilentlyContinue)
foreach ($jar in $customJars) { Copy-Item -LiteralPath $jar.FullName -Destination "$modsDir\$($jar.Name)" -Force }
Write-Host "    Custom JARs ($($customJars.Count))... OK"
Write-Host ""

# -- Phase 4: Download ALL mods --
# With the scripts every launch uses, so the two cannot differ: the stale-jar cleanup, the
# downloader (a User-Agent, a fallback address, each jar checked against its hash) and the
# completeness check, which leaves its answer in .icraft_sync_status.json.
Write-Host "  [4/5] Downloading mods ($total in the pack)..." -ForegroundColor Cyan
Write-Host ""
$oldInstDir = $env:INST_DIR
$env:INST_DIR = $instanceDir
& "$mcDir\sync_client.ps1" -LocalOnly -McDir $mcDir
$env:INST_DIR = $oldInstDir

$failed = 1
try {
    $status = Get-Content -LiteralPath "$mcDir\.icraft_sync_status.json" -Raw | ConvertFrom-Json
    if ($status.ok) { $failed = 0 }
} catch { }
$totalJars = @(Get-ChildItem -LiteralPath $modsDir -Filter '*.jar' -File -ErrorAction SilentlyContinue).Count
Write-Host ""
Write-Host "    Total mods installed: $totalJars" -ForegroundColor Cyan
Write-Host ""

# -- Phase 5: Launch --
Write-Host "  [5/5] Ready!" -ForegroundColor Green
Write-Host ""

Write-Host "  ----------------------------------------------------------------" -ForegroundColor Cyan
Write-Host "    Every launch first brings the pack up to date and checks the mods." -ForegroundColor DarkGray
Write-Host "    The first one may take a few minutes and names any missing mod." -ForegroundColor DarkGray
Write-Host "  ----------------------------------------------------------------" -ForegroundColor Cyan
Write-Host ""

if ($Unattended) {
    Write-Host "  Unattended: PrismLauncher was not started."
} elseif ($prismExe) {
    Write-Host "  Launching PrismLauncher..."
    Start-Process $prismExe
    Write-Host ""
    Write-Host "  Select 'IridescentCraft' from the instance list and click Launch."
    Write-Host "  First launch downloads Forge -- takes a few minutes."
} else {
    Write-Host "  Install PrismLauncher from https://prismlauncher.org/download/"
    Write-Host "  Then open it -- IridescentCraft will appear in the instance list."
}

if ($failed -gt 0) {
    Write-Host ""
    Write-Host "  Some mods are missing (named above). Launch the instance or re-run this installer to retry." -ForegroundColor Yellow
}

# Cleanup
if ($tempDist) { Remove-Item -LiteralPath $tempDist -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
Write-Host "  Done!" -ForegroundColor Green
Write-Host ""
Wait-Enter
exit $failed
