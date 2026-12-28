# =============================================================================
# regen_custom_jars_manifest.ps1 - regenerate custom_jars_manifest.json
# =============================================================================
# Run AFTER rebuilding any custom jar (iridescent_tetra_expansion,
# iridescent_codex_data, etc.) where the file CONTENT changes without the
# filename changing.
#
# What it does:
#   1. Lists the custom jars of .minecraft/mods/: every jar git commits, plus a
#      jar git IGNORES that is a new build of one of them under another file name
#      (see "Which jars" below)
#   2. Computes SHA-256 + size for each
#   3. Writes/overwrites .minecraft/custom_jars_manifest.json
#   4. Mirrors the manifest to server_distribution/ + distribution/client/
#
# Why this matters:
#   The cleanup_stale_jars.ps1 hash-verify layer reads this manifest. If a
#   tester's local custom jar SHA differs from the manifest, the cleanup
#   removes it and the next sync re-fetches the canonical one. Without
#   regenerating after a rebuild, the manifest goes stale and the deny
#   propagation breaks - testers keep the old jar forever.
#
# Manual trigger after every custom-jar rebuild. Could be wired into
# build_mod.sh / build_mod.ps1 as a post-build step (TODO).
#
# Run from repo root:
#   pwsh .minecraft/dev/regen_custom_jars_manifest.ps1
# =============================================================================

param(
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
)

$ErrorActionPreference = 'Stop'

$modsDir = Join-Path $RepoRoot '.minecraft\mods'
if (-not (Test-Path $modsDir)) {
    Write-Host "ERROR: mods dir not found at $modsDir" -ForegroundColor Red
    exit 1
}

# --- Which jars -------------------------------------------------------------
# GIT-DERIVED (2026-06-07): a jar is custom when git commits it. mods/*.jar is
# git-ignored except for the names .minecraft/.gitignore negates, and FIVE of the
# custom jars have no negation (iridescent_difficulty, iridescent_grand_compass,
# iridescent_relics, linearxp, offlineskins): they were force-added. Until
# 2026-12-28 a new build of one of those under a NEW file name was therefore
# invisible here: the old name was a warning, the new one was not mentioned, exit 0.
# Now an ignored jar whose name without the version is that of a custom jar (the
# committed ones, the manifest's, and those the mod index fetches from this
# repository) is a new build of it: it goes into the manifest, and the `git add -f`
# it needs is printed at the end. verify-custom-jars.ps1 refuses a push without it.
function Get-JarStem {
    param([string]$Name)   # iridescent_relics-1.0.1.jar -> iridescent_relics
    return (($Name -replace '\.jar$', '') -replace '-v?\d.*$', '').ToLower()
}
function Get-GitJars {
    param([string[]]$Flags)
    $out = & git -C $RepoRoot ls-files @Flags -- '.minecraft/mods/*.jar'
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: git ls-files failed in $RepoRoot" -ForegroundColor Red; exit 1 }
    return @($out | Where-Object { $_ -match '^\.minecraft/mods/[^/]+\.jar$' } | ForEach-Object { Split-Path $_ -Leaf })
}
$tracked   = @(Get-GitJars @())
$untracked = @(Get-GitJars @('--others', '--exclude-standard'))
$ignored   = @(Get-GitJars @('--others', '--ignored', '--exclude-standard'))
$customJars = @(@($tracked) + @($untracked) | Sort-Object -Unique)
if ($customJars.Count -eq 0) {
    Write-Host "ERROR: git-derived custom jar list is EMPTY - refusing to write an empty manifest." -ForegroundColor Red
    exit 1
}

$stems = @{}
foreach ($j in $customJars) { $stems[(Get-JarStem $j)] = $true }
$manifestPath = Join-Path $RepoRoot '.minecraft\custom_jars_manifest.json'
if (Test-Path -LiteralPath $manifestPath) {
    $old = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    foreach ($n in $old.jars.PSObject.Properties.Name) { $stems[(Get-JarStem $n)] = $true }
}
$upstream = @{}   # the file names other people's mods have in the index
Get-ChildItem -LiteralPath (Join-Path $modsDir '.index') -Filter *.pw.toml -File -ErrorAction SilentlyContinue | ForEach-Object {
    $txt = [System.IO.File]::ReadAllText($_.FullName)
    if ($txt -match "(?m)^\s*filename\s*=\s*['`"](.+?)['`"]\s*$") {
        $fn = $Matches[1]
        if ($txt -match 'raw\.githubusercontent\.com/silvariasereneblossom/IridescentCraft/') { $stems[(Get-JarStem $fn)] = $true }
        else { $upstream[$fn] = $true }
    }
}
$renamed = @(); $unknown = @()
foreach ($j in $ignored) {
    if ($stems.ContainsKey((Get-JarStem $j)) -and -not $upstream.ContainsKey($j)) { $renamed += $j }
    elseif (-not $upstream.ContainsKey($j)) { $unknown += $j }
}
foreach ($j in $renamed) { Write-Host "[regen] $j is ignored by git and is a new build of a custom jar: included" -ForegroundColor Cyan }
$customJars = @(@($customJars) + @($renamed) | Sort-Object -Unique)

# A committed name that is not on disk: replaced by a new build of the same jar, or a mistake.
# Two builds of one jar on disk: both would ship. Neither writes a manifest.
$problems = @()
$onDisk = @{}
foreach ($j in $customJars) {
    if (Test-Path -LiteralPath (Join-Path $modsDir $j)) {
        $s = Get-JarStem $j
        if ($onDisk.ContainsKey($s)) { $problems += "two builds of one jar in mods/: $($onDisk[$s]) and $j. Delete the old one (git rm)." }
        else { $onDisk[$s] = $j }
    }
}
$kept = @()
foreach ($j in $customJars) {
    if (Test-Path -LiteralPath (Join-Path $modsDir $j)) { $kept += $j; continue }
    $s = Get-JarStem $j
    if ($onDisk.ContainsKey($s)) { Write-Host "[regen] $j is replaced by $($onDisk[$s])" -ForegroundColor Cyan }
    else { $problems += "$j is committed and not in mods/: rebuild it, or git rm it from the three distros if the mod leaves the pack." }
}
if ($problems.Count -gt 0) {
    Write-Host ''
    foreach ($p in $problems) { Write-Host "ERROR: $p" -ForegroundColor Red }
    Write-Host 'No manifest written.' -ForegroundColor Red
    exit 1
}
$customJars = $kept
Write-Host "[regen] custom jars: $($customJars.Count)"
if ($unknown.Count -gt 0) {
    Write-Host "[regen] NOT in the manifest: $($unknown.Count) git-ignored jar(s) in mods/ that no metafile names and that are no build of a known custom jar:" -ForegroundColor Yellow
    foreach ($j in $unknown) { Write-Host "    $j    (a new custom jar? git add -f .minecraft/mods/$j, then run this again)" -ForegroundColor Yellow }
}

$manifest = [ordered]@{
    generated_at = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ')
    generated_by = "regen_custom_jars_manifest.ps1 on $env:COMPUTERNAME by $env:USERNAME"
    algorithm    = 'SHA-256'
    jars         = [ordered]@{}
}

foreach ($j in $customJars) {
    $p = Join-Path $modsDir $j
    $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower()
    $sz = (Get-Item -LiteralPath $p).Length
    $manifest.jars[$j] = [ordered]@{ sha256 = $h; size = $sz }
    Write-Host ("  {0}...  {1,12} bytes  {2}" -f $h.Substring(0, 12), $sz, $j) -ForegroundColor Green
}

# LF, as .gitattributes says for *.json (ConvertTo-Json writes CRLF on Windows PowerShell)
$json = ($manifest | ConvertTo-Json -Depth 4) -replace "`r`n", "`n"

# Write to all three locations: main, server_distribution, distribution/client
$targets = @(
    (Join-Path $RepoRoot '.minecraft\custom_jars_manifest.json'),
    (Join-Path $RepoRoot '.minecraft\server_distribution\custom_jars_manifest.json'),
    (Join-Path $RepoRoot '.minecraft\distribution\client\custom_jars_manifest.json')
)

foreach ($t in $targets) {
    $parent = Split-Path $t -Parent
    if (-not (Test-Path $parent)) {
        Write-Host "  Skipping (parent missing): $t" -ForegroundColor Yellow
        continue
    }
    [System.IO.File]::WriteAllText($t, $json)
    Write-Host "  -> $t" -ForegroundColor Cyan
}

Write-Host ""
Write-Host "Manifest regen complete. $($manifest.jars.Count) jars hashed across 3 distros." -ForegroundColor Green

# --- refresh custom-jar packwiz markers (url + sha256) so download_mods /
#     packwiz / PrismLauncher-"Update" can actually FETCH our custom jars
#     instead of leaving un-fetchable empty-url markers (the recurring
#     "client is missing iridescent_* mods" failure). Idempotent; recomputes
#     sha from disk, so it MUST run after a content rebuild. ---
Write-Host ""
Write-Host "Refreshing custom-jar packwiz markers (url + sha256)..." -ForegroundColor Cyan
$markerScript = Join-Path $PSScriptRoot 'sync_custom_jar_markers.py'
$py = Get-Command python3 -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command python -ErrorAction SilentlyContinue }
$markersOk = $false
if ($py -and (Test-Path $markerScript)) {
    & $py.Source $markerScript --repo (Join-Path $RepoRoot '.minecraft')
    $markersOk = ($LASTEXITCODE -eq 0)
} else {
    Write-Host "  python not found or sync_custom_jar_markers.py missing" -ForegroundColor Red
}
if (-not $markersOk) {
    Write-Host "ERROR: the manifest is written, the index markers are NOT all refreshed (above): fix it and run this again." -ForegroundColor Red
    exit 1
}

# What git would leave behind: a jar in the manifest that no commit carries.
$force = @()
foreach ($d in 'mods', 'server_distribution/mods', 'distribution/client/mods') {
    foreach ($j in $customJars) {
        $rel = ".minecraft/$d/$j"
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $rel))) { continue }
        if (-not (& git -C $RepoRoot ls-files -- $rel)) { $force += $rel }
    }
}
if ($force.Count -gt 0) {
    Write-Host ''
    Write-Host 'NOT IN GIT YET (git add alone skips an ignored jar without failing the commit):' -ForegroundColor Red
    foreach ($f in $force) { Write-Host "  git add -f $f" -ForegroundColor Red }
}

Write-Host ""
Write-Host "Commit: manifest + markers (mods/.index) + expected_state + any rebuilt jars, then push." -ForegroundColor Green
