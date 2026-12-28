# =============================================================================
# IridescentCraft Client Sync - PrismLauncher pre-launch hook
# =============================================================================
# Keeps the local instance's configs/kubejs/datapacks/mods in sync with the
# GitHub main branch via a SHA-based check. Designed to run as PrismLauncher's
# per-instance pre-launch command. Mirrors server_distribution/phase0_sync.ps1
# behavior -- same diff-vs-full-zip strategy, same error-gated SHA marker,
# same self-update staging.
#
# Behavior:
#   1. Find the instance .minecraft directory (prefers $env:INST_MC_DIR which
#      PrismLauncher provides automatically, falls back to detecting by script
#      location, then searching the PrismLauncher instances folder)
#   2. Query GitHub API for the latest main commit SHA
#   3. Compare against .icraft_last_sha in the instance root
#   4. If match: skip the network sync but STILL run local cleanup
#   5. If mismatch or first run: diff-sync changed files (when feasible) OR
#      full-zip overlay; write the new SHA only if every download succeeded;
#      reconcile orphan .pw.toml files from mods/.index/
#   6. ALWAYS (regardless of SHA match): run cleanup_stale_jars to prune
#      orphan jars from mods/, run download_mods to fetch any missing pw.toml
#      jars, ensure instance.cfg has -noverify and the .bat-form
#      PreLaunchCommand. This catches manually-dropped stale mods + legacy
#      jars that would otherwise sit in mods/ until the next repo bump.
#
# Network failure handling: short timeouts on both the API call and zip
# download. On any failure, prints a warning and exits 0 so PrismLauncher
# still launches Minecraft -- "continuing with existing files" is always
# safer than blocking play.
#
# Self-update: sync_client.ps1, sync_client.bat, download_mods.ps1, and
# cleanup_stale_jars.ps1 are staged as <name>.new during sync. The .bat
# wrapper finalizes them on the NEXT launch before calling this script
# (PS1 + BAT files are locked while running, so we can't overwrite the
# script that's currently executing).
#
# Force flag: pass -Force to delete .icraft_last_sha and force a full
# re-sync. Useful when the SHA marker is out of sync with disk state.
#
# The player's own settings ($PlayerFilePatterns below) are never overwritten and
# never deleted by any path of this script. A default the pack wants for one of them
# sits in distribution/client/player_defaults/ and is copied only when the player
# has no such file yet.
#
# Other modes, for the installer, update_configs.ps1 and prism_prelaunch.bat:
#   -ListPlayerFiles          print the patterns and exit
#   -SeedPlayerFiles <dir>    copy the defaults under <dir> that the instance lacks, exit
#   -LocalOnly                no network sync: cleanup, mod download, completeness check
#   -McDir <dir>              the instance's .minecraft (default: found as described above)
# Tests: .minecraft/dev/delivery/test_client_sync.ps1 (Windows PowerShell 5.1).
#
# Install as pre-launch command in PrismLauncher:
#   Instance -> Settings -> Custom Commands -> Pre-launch command:
#   "%INST_MC_DIR%\sync_client.bat"            (preferred; finalizes .new files)
#   powershell -ExecutionPolicy Bypass -File "$INST_MC_DIR/sync_client.ps1"
# =============================================================================

param(
    [switch]$Force,
    [switch]$ListPlayerFiles,
    [string]$SeedPlayerFiles = '',
    [switch]$LocalOnly,
    [string]$McDir = ''
)

$ErrorActionPreference = "Continue"
# Windows PowerShell 5.1 redraws its progress bar for every chunk it reads, which makes a
# large Invoke-WebRequest or Expand-Archive many times slower.
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# =============================================================================
# The player's own settings
# =============================================================================
# Files a client mod writes when the PLAYER changes a setting. Relative to .minecraft,
# forward slashes, -like wildcards. This is the one list: the installer, the config
# updater and the git-clone prelaunch ask this script for it. Pack-made lists beside
# them (jade/hide-*.json, voicechat/translations.properties) are not on it.
$PlayerFilePatterns = @(
    'config/oculus.properties',
    'config/embeddium-options.json',
    'config/embeddium-fingerprint.json',
    'config/sodium-extra-options.json',
    'config/MouseTweaks.cfg',
    'config/InventoryHUD/curios.json',
    'config/inventoryhud-client.toml',
    'config/voicechat/voicechat-client.properties',
    'config/voicechat/player-volumes.properties',
    'config/voicechat/category-volumes.properties',
    'config/voicechat/voicechat-volumes.properties',
    'config/voicechat/username-cache.json',
    'config/jade/jade.json',
    'config/jade/plugins.json',
    'config/jade/sort-order.json',
    'config/jei/jei-client.ini',
    'config/jei/world/*',
    'options.txt',
    'optionsshaders.txt'
)
$PlayerDefaultsPrefix = 'distribution/client/player_defaults/'

function Test-PlayerFile([string]$Rel) {
    $r = $Rel -replace '\\', '/'
    foreach ($p in $PlayerFilePatterns) { if ($r -like $p) { return $true } }
    return $false
}

# Copies every default under $From that the instance does not have. Never overwrites.
function Copy-PlayerDefaults([string]$From, [string]$To) {
    $n = 0
    if (-not $From -or -not (Test-Path -LiteralPath $From)) { return $n }
    $base = (Get-Item -LiteralPath $From).FullName.TrimEnd('\')
    foreach ($f in @(Get-ChildItem -LiteralPath $base -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($base.Length + 1)
        if (-not (Test-PlayerFile $rel)) { continue }
        $dest = Join-Path $To $rel
        if (Test-Path -LiteralPath $dest) { continue }
        $dir = Split-Path $dest -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        try {
            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
            $n++
        } catch {
            Write-Host "[IridescentCraft Sync]   [WARN] could not write the default $rel : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    return $n
}

if ($ListPlayerFiles) {
    $PlayerFilePatterns | ForEach-Object { Write-Output $_ }
    exit 0
}
if ($SeedPlayerFiles) {
    if (-not $McDir) { $McDir = $PSScriptRoot }
    # A git clone whose reset has just removed a file that is no longer tracked: the copy
    # of the commit it stood on before is closer to the player's own than the default is.
    $instRoot = Split-Path (Get-Item -LiteralPath $McDir).FullName -Parent
    if ((Test-Path -LiteralPath (Join-Path $instRoot '.git')) -and (Get-Command git -ErrorAction SilentlyContinue)) {
        $before = @(& git -C $instRoot -c core.quotepath=off ls-tree -r --name-only ORIG_HEAD -- .minecraft/config 2>$null)
        foreach ($p in $before) {
            $rel = $p.Substring('.minecraft/'.Length)
            if (-not (Test-PlayerFile $rel)) { continue }
            if (Test-Path -LiteralPath (Join-Path $McDir $rel)) { continue }
            & git -C $instRoot restore --source=ORIG_HEAD --worktree -- $p 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Host "[player files] kept $rel (no longer tracked by the pack)" }
        }
    }
    $seeded = Copy-PlayerDefaults $SeedPlayerFiles $McDir
    if ($seeded -gt 0) { Write-Host "[player files] $seeded default(s) written for settings this instance did not have" }
    exit 0
}

# -- Downloads from the repo at one commit --
$RepoOwner = 'silvariasereneblossom'
$RepoName  = 'IridescentCraft'

# .gitattributes stores these with LF and checks them out with CRLF. A clone and the zip
# carry CRLF; raw.githubusercontent.com serves the stored LF, and cmd.exe can lose a label
# or part of a line in an LF batch file. So a file fetched from there is converted.
$CrlfExtensions = @('.bat', '.cmd', '.ps1', '.psm1', '.psd1')
function Set-RepoLineEndings([string]$Path, [string]$RepoPath) {
    if ($CrlfExtensions -notcontains [System.IO.Path]::GetExtension($RepoPath).ToLower()) { return }
    $latin = [System.Text.Encoding]::GetEncoding(28591)   # every byte survives the round trip
    $text = [System.IO.File]::ReadAllText($Path, $latin)
    $new = $text.Replace("`r`n", "`n").Replace("`n", "`r`n")
    if ($new -cne $text) { [System.IO.File]::WriteAllText($Path, $new, $latin) }
}

# Downloads one repo file next to its target and renames it into place, so an interrupted
# download never leaves a truncated file where a good one was. Throws on failure.
# $Sha256: refuse a body with another hash.
function Save-RepoFile([string]$RepoPath, [string]$Sha, [string]$Target, [string]$Sha256 = '') {
    $dir = Split-Path $Target -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $url = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$Sha/" + (($RepoPath -split '/' | ForEach-Object { [System.Uri]::EscapeDataString($_) }) -join '/')
    # The temporary name has no brackets: -OutFile reads [ ] as a wildcard.
    $tmp = Join-Path $dir ('icraft_' + [guid]::NewGuid().ToString('N') + '.icrafttmp')
    try {
        Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $tmp)) { throw 'nothing was downloaded' }
        if ($Sha256) {
            $got = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
            if ($got -ne $Sha256.ToLower()) { throw "wrong hash (got $($got.Substring(0,12)), expected $($Sha256.Substring(0,12)))" }
        }
        Set-RepoLineEndings $tmp $RepoPath
        Move-Item -LiteralPath $tmp -Destination $Target -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# -- Custom jars: custom_jars_manifest.json says which build is the right one --
function Get-CustomJarHashes([string]$ManifestPath) {
    $h = @{}
    if (-not (Test-Path -LiteralPath $ManifestPath)) { return $h }
    try {
        $m = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
        foreach ($p in $m.jars.PSObject.Properties) { if ($p.Value.sha256) { $h[$p.Name] = ([string]$p.Value.sha256).ToLower() } }
    } catch { }
    return $h
}

# Names of the manifest's jars that are not in mods/ (Missing) or are another build (Drifted).
function Get-CustomJarState([string]$ManifestPath, [string]$ModsDir) {
    $state = @{ Missing = @(); Drifted = @(); Hashes = (Get-CustomJarHashes $ManifestPath) }
    foreach ($name in ($state.Hashes.Keys | Sort-Object)) {
        $path = Join-Path $ModsDir $name
        if (-not (Test-Path -LiteralPath $path)) { $state.Missing += $name; continue }
        $got = ''
        try { $got = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLower() } catch { continue }
        if ($got -ne $state.Hashes[$name]) { $state.Drifted += $name }
    }
    return $state
}

# The manifest has to belong to the commit the instance stands on. An instance synced by
# zip before 2026-12-29 kept the manifest of its last diff sync, and the cleanup then
# deleted every custom jar rebuilt since, at every launch.
function Update-CustomJarManifest([string]$Sha, [string]$McDir) {
    $dest = Join-Path $McDir 'custom_jars_manifest.json'
    $new = "$dest.icraftnew"
    try {
        Save-RepoFile '.minecraft/custom_jars_manifest.json' $Sha $new
        if ((Get-CustomJarHashes $new).Count -eq 0) { throw 'the downloaded manifest lists no jars' }
        Move-Item -LiteralPath $new -Destination $dest -Force -ErrorAction Stop
        return $true
    } catch {
        Write-Host "[IridescentCraft Sync] Could not refresh custom_jars_manifest.json: $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    } finally {
        if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue }
    }
}

# Fetches every custom jar that is missing or another build, and swaps it in only when the
# download has the manifest's hash.
function Repair-CustomJars([string]$Sha, [string]$McDir) {
    $mods = Join-Path $McDir 'mods'
    $state = Get-CustomJarState (Join-Path $McDir 'custom_jars_manifest.json') $mods
    foreach ($name in ($state.Missing + $state.Drifted)) {
        try {
            Save-RepoFile ".minecraft/mods/$name" $Sha (Join-Path $mods $name) $state.Hashes[$name]
            Write-Host "[IridescentCraft Sync]   Custom JAR: $name" -ForegroundColor Yellow
        } catch {
            Write-Host "[IridescentCraft Sync]   [FAIL] custom JAR $name : $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# -- H7: fail-visible sync sentinel --
# This zip/unauth path historically fails OPEN (exit 0) on every error, so a
# failed sync is indistinguishable from a successful one -- the same silence
# that hid weeks of stale launches on the git path. Mirror prism_prelaunch.bat's
# sentinel: write .icraft_sync_status.json so the diagnostic (and any in-game
# surface) can SEE that a launch did not update. Same schema/filename as the
# git path so a single reader covers both install patterns. Crucially we only
# write a FAIL sentinel on an actual failure, not on the "API says up to date"
# fast path (which is a success). Never throws -- a sentinel write must not be
# the thing that blocks a launch.
function Write-SyncSentinel {
    param([bool]$Ok, [string]$Reason, [int]$Behind, [string]$McDir)
    if (-not $McDir) { return }
    try {
        $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        $obj = [ordered]@{ ok = $Ok; reason = $Reason; behind = $Behind; ts = $ts }
        $json = $obj | ConvertTo-Json -Compress
        Set-Content -Path (Join-Path $McDir '.icraft_sync_status.json') -Value $json -Encoding ASCII -ErrorAction SilentlyContinue
    } catch { }
}

# =============================================================================
# Expected-state deletion/repair pass (shared logic; pasted verbatim from
# server_distribution/phase0_sync.ps1 - kept self-contained per distro root,
# NOT dot-sourced).
# =============================================================================
# The full-zip overlay below is NON-DELETING: it copies new/changed files over
# the live tree but never removes a file that was deleted in the repo. So repo
# deletions strand on consumers forever (proven 2026-06-06: 8 stale affixes
# aborted the live magic_weapon pool; packetfixer/tier_skip/probe lived on).
# This pass closes that gap using expected_state.json as the single source of
# authority for what SHOULD exist under the MANAGED ROOTS (kubejs, config,
# mods/.index). It runs AFTER the overlay and BEFORE the extract dir is removed
# (repairs source from the just-extracted copy).
#
# Behavior (post-overlay):
#   - on disk under a managed root but NOT in the manifest    -> DELETE
#   - in the manifest but MISSING on disk                     -> repair (copy
#                                                                from extract)
#   - in the manifest, hash MISMATCH, not volatile            -> repair
#                                                                (overwrite from
#                                                                extract; a
#                                                                mismatch right
#                                                                after an overlay
#                                                                means a local
#                                                                write failure /
#                                                                lock - log it)
#   - in the manifest, hash MISMATCH, "volatile":true         -> KEEP LOCAL (the
#                                                                mod rewrites this
#                                                                config at runtime)
#
# FAIL-KEEP: manifest missing/unparseable/empty -> delete NOTHING, warn loudly.
# DRY-RUN: defaults to dry-run in this first shipped version (report-only). Flip
# $ExpectedStateDryRun to $false (or set env ICRAFT_EXPECTED_STATE_DRY=0) to go
# live, AFTER the operator compares the report to the 2026-06-06 census.
#
# PS 5.1 compatible: no ternary, no null-coalescing; ConvertFrom-Json iterated
# via .PSObject.Properties (no -AsHashtable). Get-FileHash is 5.1-OK.
# =============================================================================

# DRY-RUN default for this first shipped version. Going live = flip to $false
# (or pass ICRAFT_EXPECTED_STATE_DRY=0 in the environment).
$ExpectedStateDryRun = $true

# Volatile runtime DIRS under managed roots: present only at runtime on a
# consumer, never authored in the repo (so never in the manifest). The delete
# pass MUST NOT touch them even though they are absent from the manifest. Keep
# in lockstep with $VolatileDirs in generate_expected_state.ps1.
$ExpectedStateVolatileDirs = @('kubejs/exported', 'kubejs/logs', 'kubejs/libraries', 'kubejs/.cache')
$ExpectedStateCacheDirName = '.cache'

function Invoke-ExpectedStatePass {
    param(
        [string]$DestRoot,    # live distro root on disk (deletions/repairs land here)
        [string]$ExtractSrc,  # freshly-extracted distro root (repair source); '' if gone
        [string]$LogPrefix    # prepended to every log line
    )

    # Honor ICRAFT_EXPECTED_STATE_DRY=1 in addition to the in-script default.
    $dry = $ExpectedStateDryRun
    if ($env:ICRAFT_EXPECTED_STATE_DRY -eq '1') { $dry = $true }
    if ($env:ICRAFT_EXPECTED_STATE_DRY -eq '0') { $dry = $false }

    if ($dry) {
        Write-Host "$LogPrefix [expected-state] DRY-RUN mode (report-only). To go live: set `$ExpectedStateDryRun=`$false in this script (or ICRAFT_EXPECTED_STATE_DRY=0)." -ForegroundColor Yellow
    } else {
        Write-Host "$LogPrefix [expected-state] LIVE mode (deletions/repairs WILL be applied)." -ForegroundColor Yellow
    }

    $manifestPath = Join-Path $DestRoot 'expected_state.json'
    if (-not (Test-Path $manifestPath)) {
        Write-Host "$LogPrefix [expected-state] manifest missing - skipping deletion pass" -ForegroundColor Yellow
        return
    }

    $manifest = $null
    try {
        $raw = Get-Content -Raw $manifestPath
        if (-not $raw -or $raw.Trim().Length -eq 0) { throw 'empty manifest' }
        $manifest = $raw | ConvertFrom-Json
    } catch {
        Write-Host "$LogPrefix [expected-state] manifest unparseable ($($_.Exception.Message)) - skipping deletion pass" -ForegroundColor Yellow
        return
    }
    if (-not $manifest -or -not $manifest.files -or -not $manifest.roots) {
        Write-Host "$LogPrefix [expected-state] manifest empty/malformed (no files/roots) - skipping deletion pass" -ForegroundColor Yellow
        return
    }

    # Build a lookup of expected relpaths -> entry. ConvertFrom-Json gives a
    # PSCustomObject; iterate .PSObject.Properties (5.1 has no -AsHashtable).
    $expected = @{}
    foreach ($prop in $manifest.files.PSObject.Properties) {
        $expected[$prop.Name] = $prop.Value
    }

    $managedRoots = @()
    foreach ($r in $manifest.roots) { $managedRoots += [string]$r }

    $isVolatileDir = {
        param([string]$rel)
        foreach ($v in $ExpectedStateVolatileDirs) {
            if ($rel -eq $v -or $rel.StartsWith("$v/")) { return $true }
        }
        foreach ($seg in ($rel -split '/')) {
            if ($seg -eq $ExpectedStateCacheDirName) { return $true }
        }
        return $false
    }

    $toDelete = New-Object System.Collections.Generic.List[string]
    $toRepair = New-Object System.Collections.Generic.List[string]
    $keptVolatile = 0
    $fetchNeeded = 0

    # -- Pass 1: walk the live managed roots, find on-disk files NOT in manifest --
    foreach ($root in $managedRoots) {
        $rootFsRel = $root -replace '/', '\'
        $rootPath = Join-Path $DestRoot $rootFsRel
        if (-not (Test-Path $rootPath)) { continue }
        # Get-Item writes the path the way the FullName of its children does. Resolve-Path
        # keeps an 8.3 short name (C:\Users\LONGNA~1), and then every relative path below
        # was cut at the wrong place and every file looked stranded.
        $base = (Get-Item -LiteralPath $DestRoot).FullName.TrimEnd('\')
        Get-ChildItem -LiteralPath $rootPath -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
            if (-not $_.FullName.StartsWith("$base\", [System.StringComparison]::OrdinalIgnoreCase)) { return }
            $rel = $_.FullName.Substring($base.Length + 1) -replace '\\', '/'
            if (& $isVolatileDir $rel) { return }       # never delete runtime dirs
            if (Test-PlayerFile $rel) { return }        # nor the player's settings
            if (-not $expected.ContainsKey($rel)) {
                $toDelete.Add($rel) | Out-Null
            }
        }
    }

    # -- Pass 2: walk the manifest, find missing-on-disk + hash-mismatch --
    foreach ($rel in $expected.Keys) {
        if (Test-PlayerFile $rel) { continue }          # the player's settings are the player's
        $entry = $expected[$rel]
        $relFs = $rel -replace '/', '\'
        $target = Join-Path $DestRoot $relFs
        $isVol = $false
        if ($entry.PSObject.Properties.Name -contains 'volatile') { $isVol = [bool]$entry.volatile }

        if (-not (Test-Path -LiteralPath $target)) {
            $toRepair.Add($rel) | Out-Null
            continue
        }
        $localHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLower()
        if ($localHash -ne ([string]$entry.sha256).ToLower()) {
            if ($isVol) {
                # Mod rewrites this config in place at runtime - the divergence is
                # expected. KEEP the local copy; do NOT overwrite from the zip.
                $keptVolatile++
            } else {
                $toRepair.Add($rel) | Out-Null
            }
        }
    }

    # -- Apply deletions --
    foreach ($rel in $toDelete) {
        $relFs = $rel -replace '/', '\'
        $target = Join-Path $DestRoot $relFs
        if ($dry) {
            Write-Host "$LogPrefix [expected-state]   would-delete $rel" -ForegroundColor DarkYellow
        } else {
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
            Write-Host "$LogPrefix [expected-state]   deleted $rel" -ForegroundColor Yellow
        }
    }

    # -- Apply repairs (source from the just-extracted copy) --
    foreach ($rel in $toRepair) {
        $relFs = $rel -replace '/', '\'
        $target = Join-Path $DestRoot $relFs
        $srcFile = ''
        if ($ExtractSrc) { $srcFile = Join-Path $ExtractSrc $relFs }
        if ($dry) {
            Write-Host "$LogPrefix [expected-state]   would-repair $rel" -ForegroundColor DarkYellow
        } else {
            if ($srcFile -and (Test-Path -LiteralPath $srcFile)) {
                $targetDir = Split-Path $target -Parent
                if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
                Copy-Item -LiteralPath $srcFile -Destination $target -Force -ErrorAction SilentlyContinue
                Write-Host "$LogPrefix [expected-state]   repaired $rel" -ForegroundColor Yellow
            } else {
                $fetchNeeded++
                Write-Host "$LogPrefix [expected-state]   fetch-needed $rel (not in extract; re-run sync)" -ForegroundColor Red
            }
        }
    }

    $verb = 'deleted'
    $verb2 = 'repaired'
    if ($dry) { $verb = 'would-delete'; $verb2 = 'would-repair' }
    $summary = "$LogPrefix expected-state: ${verb} $($toDelete.Count), ${verb2} $($toRepair.Count)"
    if ($keptVolatile -gt 0) { $summary += ", kept-volatile $keptVolatile" }
    if ($fetchNeeded -gt 0) { $summary += ", fetch-needed $fetchNeeded" }
    Write-Host $summary -ForegroundColor Green
}

# -- Step 1: Locate the instance .minecraft directory --
$instanceMC = $null

if ($McDir -and (Test-Path -LiteralPath $McDir)) {
    $instanceMC = (Get-Item -LiteralPath $McDir).FullName
} elseif ($env:INST_MC_DIR -and (Test-Path $env:INST_MC_DIR)) {
    $instanceMC = $env:INST_MC_DIR
} elseif ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot 'kubejs'))) {
    # Script lives inside the instance's .minecraft
    $instanceMC = $PSScriptRoot
} else {
    # Fallback: hunt for it in PrismLauncher instances
    foreach ($dataDir in @("$env:APPDATA\PrismLauncher", "$env:LOCALAPPDATA\PrismLauncher")) {
        if (-not (Test-Path $dataDir)) { continue }
        $searchDirs = @($dataDir)
        if (Test-Path "$dataDir\instances") { $searchDirs += "$dataDir\instances" }
        foreach ($searchDir in $searchDirs) {
            $found = Get-ChildItem $searchDir -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like "IridescentCraft*" -and (Test-Path "$($_.FullName)\.minecraft\kubejs") } |
                Select-Object -First 1
            if ($found) {
                $instanceMC = "$($found.FullName)\.minecraft"
                break
            }
        }
        if ($instanceMC) { break }
    }
}

if (-not $instanceMC) {
    Write-Host "[IridescentCraft Sync] Could not find instance directory. Skipping sync." -ForegroundColor Yellow
    exit 0
}

Write-Host "[IridescentCraft Sync] Instance: $instanceMC" -ForegroundColor DarkGray

# -- Step 2: Query GitHub API for latest commit SHA --
$apiUrl = "https://api.github.com/repos/$RepoOwner/$RepoName/commits/main"
$shaFile = Join-Path $instanceMC '.icraft_last_sha'
$localSha = ''
if (Test-Path -LiteralPath $shaFile) { $localSha = "$(Get-Content -LiteralPath $shaFile -Raw)".Trim() }

if ($Force) {
    if ($localSha) {
        Write-Host "[IridescentCraft Sync] -Force: clearing .icraft_last_sha to trigger full re-sync." -ForegroundColor Yellow
        Remove-Item -LiteralPath $shaFile -Force -ErrorAction SilentlyContinue
        $localSha = ''
    } else {
        Write-Host "[IridescentCraft Sync] -Force: no SHA marker present (already a full-sync run)." -ForegroundColor Yellow
    }
}

# SHA match = no network sync needed, but we STILL want to run the local
# cleanup/download/instance.cfg passes below -- testers can manually drop
# stale jars into mods/, or have legacy jars from older pack versions
# that need pruning. Skipping cleanup on the fast path lets stale jars
# accumulate indefinitely while the repo is steady.
$skipNetworkSync = $false
$remoteSha = $null
# The commit whose files the instance holds when the network part is over; '' when a sync
# failed half way (then nothing is refreshed from it).
$treeSha = ''
if ($LocalOnly) {
    $skipNetworkSync = $true
    Write-SyncSentinel -Ok $true -Reason '' -Behind 0 -McDir $instanceMC
} else {
    try {
        $headers = @{ 'User-Agent' = 'IridescentCraft-Client-Sync' }
        $resp = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 10
        $remoteSha = $resp.sha
        if (-not $remoteSha) { throw 'the answer names no commit' }
    } catch {
        Write-Host "[IridescentCraft Sync] GitHub API unreachable: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[IridescentCraft Sync] Continuing with existing files..." -ForegroundColor Yellow
        # H7: API call FAILED (vs. "no newer commit") -> record fail-visible. We
        # cannot know how far behind we are without the API, so report behind=0.
        # The local passes still run: the API limits each address to 60 calls an hour,
        # and the mods come from elsewhere.
        Write-SyncSentinel -Ok $false -Reason 'fetch-failed' -Behind 0 -McDir $instanceMC
        $skipNetworkSync = $true
        if ($localSha.Length -eq 40) { $treeSha = $localSha }
    }
    if ($remoteSha -and $remoteSha -eq $localSha) {
        Write-Host "[IridescentCraft Sync] Up to date (commit $($remoteSha.Substring(0,7))) - running local cleanup pass." -ForegroundColor Green
        $skipNetworkSync = $true
        $treeSha = $remoteSha
        # API reachable AND already current = a genuine success: clear any stale
        # fail sentinel from a prior offline/failed launch.
        Write-SyncSentinel -Ok $true -Reason '' -Behind 0 -McDir $instanceMC
    }
}

if (-not $skipNetworkSync) {
# -- Step 3: Diff-based sync or full zip fallback --
$owner = $RepoOwner
$repo = $RepoName
$prefix = '.minecraft/'
$exclude = @('world', 'logs', 'crash-reports', 'backups', 'libraries', '.cache', 'TesterLogs', 'journeymap')
$overlayDirs = @('config', 'kubejs', 'global_packs', 'datapack_sources', 'defaultconfigs', 'patchouli_books', 'resourcepacks', 'shaderpacks')
$mirrorList = @()

$useDiff = $false
if ($localSha -and $localSha.Length -eq 40) {
    try {
        $compareUrl = "https://api.github.com/repos/$owner/$repo/compare/${localSha}...${remoteSha}"
        $compare = Invoke-RestMethod -Uri $compareUrl -Headers @{ 'User-Agent' = 'IridescentCraft-Client-Sync' } -TimeoutSec 30
        # GitHub's compare API caps the .files array at 300. If we're AT the
        # cap, the response is silently truncated -- we MUST fall back to full
        # zip or we'll silently miss files (mirrors the server's same guard).
        if ($compare.files -and $compare.files.Count -gt 0 -and $compare.files.Count -lt 300) {
            $useDiff = $true
            Write-Host "[IridescentCraft Sync] $($compare.files.Count) files changed ($($localSha.Substring(0,7)) -> $($remoteSha.Substring(0,7)))" -ForegroundColor Cyan
        } elseif ($compare.files -and $compare.files.Count -ge 300) {
            Write-Host "[IridescentCraft Sync] $($compare.files.Count) files changed (API caps at 300 = truncated) - full download." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "[IridescentCraft Sync] Compare API failed - full download." -ForegroundColor Yellow
    }
}

if ($useDiff) {
    # -- Fast path: download only changed files --
    # Self-update staging: these scripts can't safely overwrite themselves
    # while running. The .bat wrapper finalizes <name>.new -> <name> on the
    # NEXT pre-launch invocation, before this script is called.
    $selfUpdateFiles = @(
        'distribution/client/sync_client.ps1',
        'distribution/client/sync_client.bat',
        'distribution/client/download_mods.ps1',
        'distribution/client/cleanup_stale_jars.ps1'
    )
    # Top-level launcher files of the repo's .minecraft/ (the git-clone copies) never
    # travel to an instance: its launcher scripts come from distribution/client/
    # through the staging above. Until 2026-10-19 a change to the stale root
    # sync_client.ps1 / .bat or download_mods.ps1 overwrote the instance's live copy
    # in place, and removing one deleted it (the running bat included).
    $rootLauncherFiles = @(
        'sync_client.ps1', 'sync_client.bat', 'download_mods.ps1', 'cleanup_stale_jars.ps1',
        'gen_pwpack.ps1', 'packwiz-installer-bootstrap.jar', 'packwiz-installer.jar', 'pack.toml',
        'install.ps1', 'iridescentcraft.sh', 'update_configs.bat', 'update_configs.ps1', 'update_configs.sh'
    )
    $synced = 0; $removed = 0; $staged = 0; $errors = 0; $seeded = 0

    # What this sync does with one repo path: 'skip', 'self' (staged as <name>.new),
    # 'seed' (a default for a player's setting) or 'file' (mirrored).
    $getKind = {
        param([string]$repoPath)
        if (-not $repoPath -or -not $repoPath.StartsWith($prefix)) { return 'skip' }
        $rel = $repoPath.Substring($prefix.Length)
        if ($selfUpdateFiles -contains $rel) { return 'self' }
        if ($rel.StartsWith($PlayerDefaultsPrefix)) { return 'seed' }
        if ($rootLauncherFiles -contains $rel) { return 'skip' }
        foreach ($ex in $exclude) { if ($rel.StartsWith("$ex/")) { return 'skip' } }
        if (Test-PlayerFile $rel) { return 'skip' }
        foreach ($dir in ($overlayDirs + @('mods'))) { if ($rel.StartsWith("$dir/")) { return 'file' } }
        if ($rel.Contains('/')) { return 'skip' }
        return 'file'
    }

    # Paths the new commit has (Windows compares names without case): an old path that is
    # one of them is not a leftover.
    $current = @{}
    foreach ($file in $compare.files) { if ($file.status -ne 'removed') { $current[$file.filename.ToLower()] = $true } }
    $toDelete = @()

    foreach ($file in $compare.files) {
        if ($file.status -eq 'removed') { $toDelete += $file.filename; continue }

        $ok = $true
        $kind = & $getKind $file.filename
        if ($kind -ne 'skip') {
            $relPath = $file.filename.Substring($prefix.Length)
            $target = Join-Path $instanceMC $relPath
            if ($kind -eq 'self') { $target = Join-Path $instanceMC ((Split-Path $relPath -Leaf) + '.new') }
            if ($kind -eq 'seed') { $target = Join-Path $instanceMC $relPath.Substring($PlayerDefaultsPrefix.Length) }
            if ($kind -eq 'seed' -and (Test-Path -LiteralPath $target)) { continue }
            try {
                Save-RepoFile $file.filename $remoteSha $target
                if ($kind -eq 'self') {
                    $staged++
                    Write-Host "[IridescentCraft Sync]   [staged] $relPath" -ForegroundColor Cyan
                } elseif ($kind -eq 'seed') { $seeded++ } else { $synced++ }
            } catch {
                Write-Host "[IridescentCraft Sync]   [FAIL] $relPath : $($_.Exception.Message)" -ForegroundColor Red
                $errors++
                $ok = $false
            }
        }
        # A renamed file is one entry: the new path, and the old one in previous_filename.
        # Until 2026-12-29 the old path stayed behind for good. It goes once the new file
        # is on disk; a new path this sync does not mirror still retires the old one.
        if ($ok -and $file.status -eq 'renamed' -and $file.previous_filename) { $toDelete += $file.previous_filename }
    }

    foreach ($old in $toDelete) {
        if ($current.ContainsKey($old.ToLower())) { continue }
        if ((& $getKind $old) -ne 'file') { continue }
        $target = Join-Path $instanceMC $old.Substring($prefix.Length)
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $target) {
                Write-Host "[IridescentCraft Sync]   [FAIL] could not delete $old" -ForegroundColor Red
                $errors++
            } else { $removed++ }
        }
    }

    # Only persist the SHA marker if EVERY file downloaded successfully.
    # Leaving it unchanged on partial failure forces the next run to retry
    # the same diff (or fall back to full-zip if >= 300 files). Server
    # parity -- see phase0_sync.ps1 for the same guard.
    if ($errors -eq 0) {
        Set-Content -LiteralPath $shaFile -Value $remoteSha -NoNewline -Encoding ASCII
        $treeSha = $remoteSha
        # All changed files landed = success: clear any stale fail sentinel.
        Write-SyncSentinel -Ok $true -Reason '' -Behind 0 -McDir $instanceMC
    } else {
        Write-Host "[IridescentCraft Sync] $errors file(s) failed - NOT writing SHA marker. Next launch will retry." -ForegroundColor Yellow
        # H7: partial download = the tree did NOT fully update -> fail-visible.
        Write-SyncSentinel -Ok $false -Reason 'sync-failed' -Behind 0 -McDir $instanceMC
    }
    $mirrorList += "$synced file(s) synced"
    if ($seeded -gt 0)  { $mirrorList += "$seeded default setting(s) seeded" }
    if ($removed -gt 0) { $mirrorList += "$removed removed" }
    if ($staged -gt 0)  { $mirrorList += "$staged staged for next launch" }
    if ($errors -gt 0)  { $mirrorList += "$errors error(s)" }
    Write-Host "[IridescentCraft Sync] Diff sync complete: $($mirrorList -join ', ')" -ForegroundColor Green
} else {
    # -- Slow fallback: full zip download --
    if (-not $localSha) {
        Write-Host "[IridescentCraft Sync] First sync. Downloading $($remoteSha.Substring(0,7))..." -ForegroundColor Cyan
    } else {
        Write-Host "[IridescentCraft Sync] Downloading $($remoteSha.Substring(0,7))..." -ForegroundColor Cyan
    }

    $zipUrl = "https://github.com/$owner/$repo/archive/refs/heads/main.zip"
    $zipFile = Join-Path $env:TEMP 'IridescentCraft-client-sync.zip'
    $extractDir = Join-Path $env:TEMP 'IridescentCraft-client-sync-extract'

    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipFile -UseBasicParsing -TimeoutSec 120
        if (-not (Test-Path $zipFile) -or (Get-Item $zipFile).Length -lt 100000) {
            throw 'Download too small or failed'
        }

        if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }
        # The archive is main's, and main can move between the question above and this
        # download. GitHub writes the archived commit into the zip's comment, its last 40
        # bytes: that commit is what the marker and the jar repair below have to name.
        $zipSha = $remoteSha
        $fs = [System.IO.File]::OpenRead($zipFile)
        try {
            $tail = New-Object byte[] 40
            [void]$fs.Seek(-40, [System.IO.SeekOrigin]::End)
            [void]$fs.Read($tail, 0, 40)
            $comment = [System.Text.Encoding]::ASCII.GetString($tail)
            if ($comment -cmatch '^[0-9a-f]{40}$') { $zipSha = $comment }
        } finally { $fs.Dispose() }
        Expand-Archive -Path $zipFile -DestinationPath $extractDir -Force

        $srcRoot = (Get-ChildItem $extractDir -Directory | Select-Object -First 1).FullName
        $src = Join-Path $srcRoot '.minecraft'
        if (-not (Test-Path $src)) { throw "Expected .minecraft/ folder not found in archive" }

        # The player's settings leave the extracted copy before it is laid over the
        # instance: the copy below would overwrite them.
        foreach ($p in $PlayerFilePatterns) {
            $dirPart = Join-Path $src ((Split-Path $p -Parent) -replace '/', '\')
            if (-not (Test-Path -LiteralPath $dirPart)) { continue }
            if ($p.EndsWith('/*')) { Remove-Item -LiteralPath $dirPart -Recurse -Force -ErrorAction Stop; continue }
            $f = Join-Path $src ($p -replace '/', '\')
            if ($p -notlike 'options*' -and (Test-Path -LiteralPath $f)) { Remove-Item -LiteralPath $f -Force -ErrorAction Stop }
        }

        foreach ($dir in $overlayDirs) {
            $srcDir = Join-Path $src $dir
            if (Test-Path $srcDir) {
                Copy-Item -Path $srcDir -Destination $instanceMC -Recurse -Force
                $mirrorList += $dir
            }
        }

        # Custom mod JARs -- 3-attempt retry because Windows Defender often
        # locks bytecode-patched JARs (Patchouli, Ars Nouveau) momentarily
        # during scan, which causes a single Copy-Item to fail unpredictably.
        # Server parity (phase0_sync.ps1 has the same retry block).
        $srcMods = Join-Path $src 'mods'
        $destMods = Join-Path $instanceMC 'mods'
        if (Test-Path $srcMods) {
            if (-not (Test-Path -LiteralPath $destMods)) { New-Item -ItemType Directory -Path $destMods -Force | Out-Null }
            Get-ChildItem -LiteralPath $srcMods -Filter '*.jar' -ErrorAction SilentlyContinue | ForEach-Object {
                $jarName = $_.Name
                $srcJar = $_.FullName
                $target = Join-Path $destMods $jarName
                # By content: a rebuilt jar can have the length of the one it replaces.
                $same = $false
                if (Test-Path -LiteralPath $target) {
                    $same = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                }
                if (-not $same) {
                    $copied = $false
                    for ($attempt = 1; $attempt -le 3 -and -not $copied; $attempt++) {
                        try {
                            # Crash-safe replace: copy to a sidecar .icrafttmp
                            # then atomically rename over the live JAR. Copy-Item
                            # -Force truncates the destination as it opens it, so
                            # a copy interrupted mid-write (kill, or Defender
                            # locking the file) would leave a truncated JAR while
                            # the only intact copy is the extract dir we delete
                            # during cleanup. Staging + Move-Item -Force means the
                            # existing JAR survives intact until a complete
                            # replacement is on disk.
                            $jarTmp = "$target.icrafttmp"
                            Remove-Item -LiteralPath $jarTmp -Force -ErrorAction SilentlyContinue
                            Copy-Item -LiteralPath $srcJar $jarTmp -Force -ErrorAction Stop
                            Move-Item -LiteralPath $jarTmp -Destination $target -Force -ErrorAction Stop
                            $copied = $true
                            Write-Host "[IridescentCraft Sync]   Custom JAR: $jarName" -ForegroundColor Yellow
                        } catch {
                            Remove-Item -LiteralPath "$target.icrafttmp" -Force -ErrorAction SilentlyContinue
                            if ($attempt -lt 3) {
                                Start-Sleep -Milliseconds 500
                            } else {
                                Write-Host "[IridescentCraft Sync]   [WARN] Could not write $jarName : $($_.Exception.Message)" -ForegroundColor Yellow
                                Write-Host "[IridescentCraft Sync]   [HINT] Whitelist the instance .minecraft folder in Windows Defender." -ForegroundColor Yellow
                            }
                        }
                    }
                }
            }
        }

        # mods/.index
        $srcIndex = Join-Path $src 'mods\.index'
        $destIndex = Join-Path $instanceMC 'mods\.index'
        if (Test-Path $srcIndex) {
            if (-not (Test-Path $destIndex)) { New-Item -ItemType Directory -Path $destIndex -Force | Out-Null }
            Get-ChildItem "$destIndex\*.pw.toml" -ErrorAction SilentlyContinue | ForEach-Object {
                $srcFile = Join-Path $srcIndex $_.Name
                if (-not (Test-Path -LiteralPath $srcFile)) { Remove-Item -LiteralPath $_.FullName -Force }
            }
            Copy-Item -Path "$srcIndex\*" -Destination $destIndex -Recurse -Force
            $mirrorList += 'mods/.index'
        }

        # The manifest belongs to the jars just copied (both come from .minecraft/): with an
        # older one the cleanup below deletes every custom jar rebuilt since. A failed copy
        # fails the overlay.
        $manifestSrc = Join-Path $src 'custom_jars_manifest.json'
        if (Test-Path -LiteralPath $manifestSrc) {
            Copy-Item -LiteralPath $manifestSrc -Destination (Join-Path $instanceMC 'custom_jars_manifest.json') -Force -ErrorAction Stop
            $mirrorList += 'custom_jars_manifest.json'
        }

        $seeded = Copy-PlayerDefaults (Join-Path $src ($PlayerDefaultsPrefix -replace '/', '\')) $instanceMC
        if ($seeded -gt 0) { $mirrorList += "$seeded default setting(s) seeded" }

    # Self-update files staged from distribution/client/ as <name>.new at
    # the instance root. The .bat wrapper finalizes them on the NEXT
    # launch before invoking this script -- same pattern as the server's
    # phase0_sync.ps1 + iridescentserver.bat.
    $srcClientDir = Join-Path $srcRoot '.minecraft\distribution\client'
    if (Test-Path $srcClientDir) {
        foreach ($scriptName in @('sync_client.ps1', 'sync_client.bat', 'download_mods.ps1', 'cleanup_stale_jars.ps1')) {
            $srcScript = Join-Path $srcClientDir $scriptName
            $destScript = Join-Path $instanceMC $scriptName
            if (Test-Path $srcScript) {
                $srcHash = (Get-FileHash $srcScript -Algorithm SHA1).Hash
                $destHash = if (Test-Path $destScript) { (Get-FileHash $destScript -Algorithm SHA1).Hash } else { '' }
                if ($srcHash -ne $destHash) {
                    Copy-Item $srcScript "$destScript.new" -Force
                    Write-Host "[IridescentCraft Sync]   [staged] $scriptName" -ForegroundColor Cyan
                }
            }
        }
    }

    # Selective top-level files: pack.png/icon.png always overlay (these are
    # pack identity, not user state). optionsshaders.txt seeds only when the
    # player doesn't already have one -- so first launch auto-enables our
    # default shader, but the player's later choices are preserved.
    foreach ($topFile in @('pack.png', 'icon.png')) {
        $srcFile = Join-Path $src $topFile
        if (Test-Path $srcFile) {
            Copy-Item -Path $srcFile -Destination $instanceMC -Force
        }
    }
    $shaderOptsSrc = Join-Path $src 'optionsshaders.txt'
    $shaderOptsDest = Join-Path $instanceMC 'optionsshaders.txt'
    if ((Test-Path $shaderOptsSrc) -and (-not (Test-Path $shaderOptsDest))) {
        Copy-Item -Path $shaderOptsSrc -Destination $shaderOptsDest -Force
        $mirrorList += 'optionsshaders.txt (seed)'
    }

    # Overlay the expected-state manifest from the repo's distribution/client/
    # root to the instance root so the deletion/repair pass (and future launches)
    # can find it at $instanceMC\expected_state.json. The manifest's relpaths are
    # relative to the distro root and resolve identically under $instanceMC.
    if ($srcClientDir) {
        $manifestSrc = Join-Path $srcClientDir 'expected_state.json'
        if (Test-Path $manifestSrc) {
            Copy-Item -Path $manifestSrc -Destination (Join-Path $instanceMC 'expected_state.json') -Force
            $mirrorList += 'expected_state.json'
        }
    }

    Write-Host "[IridescentCraft Sync] Overlaid: $($mirrorList -join ', ')" -ForegroundColor DarkGray

    # Expected-state deletion/repair pass: runs AFTER the non-deleting overlay
    # and BEFORE the extract dir is removed (repairs source from $src, the
    # extracted .minecraft, under which config/ kubejs/ mods/.index/ all resolve).
    # Closes the strand-on-delete gap. Dry-run by default in this first version.
    Invoke-ExpectedStatePass -DestRoot $instanceMC -ExtractSrc $src -LogPrefix '[IridescentCraft Sync]'

    # Write new SHA
    Set-Content -LiteralPath $shaFile -Value $zipSha -NoNewline -Encoding ASCII
    $treeSha = $zipSha

    # Cleanup
    Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
    Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "[IridescentCraft Sync] Overlay complete." -ForegroundColor Green
    # Full overlay applied + SHA written = success: clear any fail sentinel.
    Write-SyncSentinel -Ok $true -Reason '' -Behind 0 -McDir $instanceMC
    } catch {
        Write-Host "[IridescentCraft Sync] Overlay failed: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[IridescentCraft Sync] Continuing with existing files (cleanup will still run)." -ForegroundColor Yellow
        Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
        Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        # H7: overlay actually FAILED (download/extract/copy threw) -> the tree
        # did not update. Record fail-visible; behind-count is unknown here.
        Write-SyncSentinel -Ok $false -Reason 'sync-failed' -Behind 0 -McDir $instanceMC
        # Don't exit -- fall through so cleanup_stale_jars + download_mods
        # still run on partial state.
    }
}
} # end if (-not $skipNetworkSync)

# -- Step 4a: custom jars of this commit, then the stale-JAR cleanup --
# First bring every custom jar to the build the manifest names (a verified download is
# swapped in), then remove mods/*.jar files that no index entry and no manifest entry
# names: a mod's old version after a bump, a mod that left the pack.
if ($treeSha) {
    [void](Update-CustomJarManifest $treeSha $instanceMC)
    Repair-CustomJars $treeSha $instanceMC
}
$cleanupScript = Join-Path $instanceMC 'cleanup_stale_jars.ps1'
if (Test-Path -LiteralPath $cleanupScript) {
    Write-Host "[IridescentCraft Sync] Cleaning stale JARs..." -ForegroundColor Cyan
    try {
        $cleanArgs = @{ ModsDir = (Join-Path $instanceMC 'mods'); IndexDir = (Join-Path $instanceMC 'mods\.index') }
        # A custom jar that is still another build could not be replaced just now: the older
        # build lets the game start, no jar does not. The check below names it.
        if ((Get-Command $cleanupScript).Parameters.ContainsKey('KeepDrifted')) { $cleanArgs.KeepDrifted = $true }
        # *>&1: the script reports with Write-Host, which 2>&1 does not carry.
        & $cleanupScript @cleanArgs *>&1 | Where-Object { "$_" -match 'cleanup' } | ForEach-Object { Write-Host "$_" }
    } catch {
        Write-Host "[IridescentCraft Sync] Cleanup step failed (non-fatal): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# -- Step 4b: Fetch/verify mod JARs with download_mods.ps1 --
# download_mods.ps1 reads mods/.index/ and fetches every missing jar (no Java, no
# key). It has fetched every tester's mods since June 2026. The packwiz-installer
# path that sat here (Java, a CurseForge key and a pack.toml that neither the
# installer nor this sync ever delivered) was retired on 2026-10-19 (decision list
# 170, ruled by the operator: "Retire it"): on the instance's index it stopped
# before any download. The completeness gate below checks the mods whatever
# fetched them.
$modsDir  = Join-Path $instanceMC 'mods'
$indexDir = Join-Path $modsDir '.index'
if ((Test-Path $indexDir) -and (Test-Path $modsDir)) {
    $downloadScript = Join-Path $instanceMC 'download_mods.ps1'
    if ((-not (Test-Path $downloadScript)) -and $src) { $downloadScript = Join-Path $src 'distribution\client\download_mods.ps1' }
    if (Test-Path $downloadScript) {
        Write-Host "[IridescentCraft Sync] Fetching mods (download_mods.ps1)..." -ForegroundColor Cyan
        try {
            $dlOut = & $downloadScript -IndexDir $indexDir -ModsDir $modsDir 2>&1
            $dlExit = $LASTEXITCODE
            $dlOut | Where-Object { $_ -match 'Downloaded|Failed|^\s*\[' -or $_ -match '^\s{2}\S' } | Select-Object -Last 60 | ForEach-Object { Write-Host $_ }
            if ($null -ne $dlExit -and $dlExit -ne 0) {
                Write-Host "[IridescentCraft Sync] Mod download reported failures (exit $dlExit) -- dependency JARs may be missing. Re-launch to retry." -ForegroundColor Red
                Write-SyncSentinel -Ok $false -Reason 'mod-download-failed' -Behind 0 -McDir $instanceMC
            }
        } catch {
            Write-Host "[IridescentCraft Sync] Mod download step threw: $($_.Exception.Message)" -ForegroundColor Red
            Write-SyncSentinel -Ok $false -Reason 'mod-download-error' -Behind 0 -McDir $instanceMC
        }
    }

    # The retired path's files, which installs from 2026-06-24 copied to the
    # instance root, go once this instance's sync_client.bat no longer lists
    # them: an older bat fetches a missing one back from main on every launch.
    $batPath = Join-Path $instanceMC 'sync_client.bat'
    if ((Test-Path -LiteralPath $batPath) -and -not (Select-String -LiteralPath $batPath -Pattern 'gen_pwpack.ps1 packwiz-installer-bootstrap.jar' -SimpleMatch -Quiet)) {
        foreach ($old in @('gen_pwpack.ps1', 'packwiz-installer-bootstrap.jar', 'packwiz-installer.jar')) {
            foreach ($oldPath in @((Join-Path $instanceMC $old), (Join-Path $instanceMC "$old.new"))) {
                if (Test-Path -LiteralPath $oldPath) {
                    Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue
                    Write-Host "[IridescentCraft Sync]   [retired] removed $(Split-Path $oldPath -Leaf)" -ForegroundColor DarkGray
                }
            }
        }
        $pwcache = Join-Path $instanceMC '.pwcache'
        if (Test-Path -LiteralPath $pwcache) { Remove-Item -LiteralPath $pwcache -Recurse -Force -ErrorAction SilentlyContinue }
    }

        # -- 2026-06-09 COMPLETENESS GATE (systemic net for the recurring
        #    "Mod X requires Y / not installed" tester crash class) --
        # Ground-truth check: every .pw.toml in the index must have its jar on
        # disk. This is INDEPENDENT of download_mods' own report, so it catches
        # ANY cause of a missing jar -- truncated download, swallowed failure,
        # cleanup over-prune, corrupt filename -- and surfaces it as a clear,
        # named, pre-launch signal instead of a cryptic Forge dependency crash.
        # The client index is side-filtered (0 server-only entries), so a
        # missing filename is a genuine gap. download_mods runs every launch,
        # so a flagged gap auto-retries on the next launch.
        $missing = @()
        Get-ChildItem -LiteralPath $indexDir -Filter '*.pw.toml' -File -ErrorAction SilentlyContinue | ForEach-Object {
            # Match BOTH quote styles: packwiz uses double-quotes when the
            # filename itself contains an apostrophe (e.g. "Alex's Mobs..."),
            # single-quotes otherwise. A single-quote-only regex silently
            # skipped such entries -> a blind spot in the very gate meant to
            # catch missing jars.
            $m = Select-String -LiteralPath $_.FullName -Pattern '^filename\s*=\s*["''](.+)["'']' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($m) {
                $jar = $m.Matches[0].Groups[1].Value
                if ($jar -and -not (Test-Path -LiteralPath (Join-Path $modsDir $jar))) { $missing += $jar }
            }
        }
        if ($missing.Count -gt 0) {
            Write-Host "[IridescentCraft Sync] INCOMPLETE MOD SET: $($missing.Count) indexed jar(s) missing from mods/ -- the game WILL crash on load. Re-launch to retry the download; if it persists, tell an admin." -ForegroundColor Red
            $missing | Select-Object -First 15 | ForEach-Object { Write-Host "    missing: $_" -ForegroundColor Red }
            if ($missing.Count -gt 15) { Write-Host "    ... and $($missing.Count - 15) more (see .icraft_sync_status.json)" -ForegroundColor Red }
            Write-SyncSentinel -Ok $false -Reason "incomplete-modset:$($missing.Count)" -Behind 0 -McDir $instanceMC
        }

        # The same for the pack's own jars, by content: the manifest names each one and its
        # build. Until 2026-12-29 a custom jar the cleanup had deleted left the status at ok.
        $custom = Get-CustomJarState (Join-Path $instanceMC 'custom_jars_manifest.json') $modsDir
        if ($custom.Hashes.Count -eq 0) {
            Write-Host "[IridescentCraft Sync] custom_jars_manifest.json is missing or unreadable: the pack's own jars were NOT checked." -ForegroundColor Red
            if ($missing.Count -eq 0) { Write-SyncSentinel -Ok $false -Reason 'custom-jar-manifest-missing' -Behind 0 -McDir $instanceMC }
        } elseif ($custom.Missing.Count + $custom.Drifted.Count -gt 0) {
            foreach ($j in $custom.Missing) { Write-Host "[IridescentCraft Sync] CUSTOM JAR MISSING: $j" -ForegroundColor Red }
            foreach ($j in $custom.Drifted) { Write-Host "[IridescentCraft Sync] CUSTOM JAR OUT OF DATE: $j" -ForegroundColor Red }
            Write-Host "[IridescentCraft Sync] The server refuses a client without the right build of these. Relaunch to retry; if it persists, send this log to Silvaria." -ForegroundColor Red
            if ($missing.Count -eq 0) {
                $why = "custom-jar-missing:$($custom.Missing.Count)"
                if ($custom.Missing.Count -eq 0) { $why = "custom-jar-outdated:$($custom.Drifted.Count)" }
                Write-SyncSentinel -Ok $false -Reason $why -Behind 0 -McDir $instanceMC
            }
        }
    } else {
        Write-Host "[IridescentCraft Sync] No mods/.index in this instance: its mods were NOT checked. Relaunch, or run the installer again." -ForegroundColor Red
        Write-SyncSentinel -Ok $false -Reason 'mod-index-missing' -Behind 0 -McDir $instanceMC
    }

# Ensure instance.cfg has the right pre-launch + JVM settings.
# Two corrections we apply if missing:
#   (1) PreLaunchCommand pointing at sync_client.bat (NOT .ps1 directly).
#       The .bat finalizes any <name>.new self-update files BEFORE invoking
#       this script. PrismLauncher hooks installed before 2026-05-01 wired
#       the .ps1 directly, which blocks self-update. We auto-rewrite.
#   (2) -noverify in JvmArgs. Required for our bytecode-patched JARs
#       (Patchouli, ars_nouveau) which fail JVM verification otherwise.
$instDir = if ($env:INST_DIR) { $env:INST_DIR } elseif ($instanceMC) { Split-Path $instanceMC -Parent } else { $null }
if ($instDir) {
    $cfgPath = Join-Path $instDir 'instance.cfg'
    if (Test-Path $cfgPath) {
        $cfg = Get-Content $cfgPath -Raw
        $cfgChanged = $false

        # (1) PreLaunchCommand: fix legacy ".ps1 directly" form to the .bat
        # form. -replace would interpret literal $INST_MC_DIR as a regex
        # backreference, so we rewrite line-by-line instead.
        $desiredPLC = 'PreLaunchCommand=cmd.exe /c "$INST_MC_DIR/sync_client.bat"'
        if ($cfg -match 'PreLaunchCommand=.*sync_client\.ps1' -and $cfg -notmatch 'PreLaunchCommand=.*sync_client\.bat') {
            $cfg = ($cfg -split "`r?`n" | ForEach-Object {
                if ($_ -match '^PreLaunchCommand=') { $desiredPLC } else { $_ }
            }) -join "`n"
            if ($cfg -notmatch '(?m)^OverrideCommands=true') {
                $cfg = $cfg -replace '(?m)^OverrideCommands=false', 'OverrideCommands=true'
                if ($cfg -notmatch '(?m)^OverrideCommands=') {
                    $cfg = $cfg -replace '(\[General\])', "`$1`nOverrideCommands=true"
                }
            }
            $cfgChanged = $true
            Write-Host "[IridescentCraft Sync] Rewrote PreLaunchCommand to use sync_client.bat (was .ps1 direct)." -ForegroundColor Yellow
        }

        # (2) -noverify in JvmArgs.
        #
        # Two independent invariants:
        #   (2a) OverrideJavaArgs=true  (gate that makes PrismLauncher actually
        #        read JvmArgs; PrismLauncher's UI flips this to false on certain
        #        save paths, silently dropping -noverify even when the JvmArgs
        #        line still has it -- caught 2026-05-28).
        #   (2b) JvmArgs contains -noverify  (the arg itself, for bytecode-
        #        patched Patchouli + Ars Nouveau which fail JVM class
        #        verification otherwise).
        # Check both independently; fixing only one if the other already holds
        # would have masked today's bug.
        if ($cfg -match '(?m)^OverrideJavaArgs=false') {
            $cfg = $cfg -replace '(?m)^OverrideJavaArgs=false', 'OverrideJavaArgs=true'
            $cfgChanged = $true
            Write-Host "[IridescentCraft Sync] Flipped OverrideJavaArgs=false -> true (was silently dropping JvmArgs)" -ForegroundColor Yellow
        } elseif ($cfg -notmatch '(?m)^OverrideJavaArgs=') {
            $cfg = $cfg -replace '(\[General\])', "`$1`nOverrideJavaArgs=true"
            $cfgChanged = $true
            Write-Host "[IridescentCraft Sync] Added missing OverrideJavaArgs=true" -ForegroundColor Yellow
        }
        if ($cfg -notmatch '(?m)^JvmArgs=.*-noverify') {
            if ($cfg -match '(?m)^JvmArgs=(.*)$') {
                $existing = $matches[1].Trim()
                if ($existing) {
                    $cfg = $cfg -replace "(?m)^JvmArgs=.*$", "JvmArgs=-noverify $existing"
                } else {
                    $cfg = $cfg -replace "(?m)^JvmArgs=.*$", "JvmArgs=-noverify"
                }
            } else {
                $cfg = $cfg -replace '(\[General\])', "`$1`nJvmArgs=-noverify"
            }
            $cfgChanged = $true
            Write-Host "[IridescentCraft Sync] Added -noverify to JVM args (required for patched mods)" -ForegroundColor Yellow
        }

        if ($cfgChanged) {
            Set-Content $cfgPath $cfg -NoNewline
        }
    }
}

Write-Host "[IridescentCraft Sync] Done - launching..." -ForegroundColor Green
exit 0
