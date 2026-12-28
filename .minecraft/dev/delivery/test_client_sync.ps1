# =============================================================================
# test_client_sync.ps1 - the delivered client scripts against throwaway instances
# =============================================================================
# Runs distribution/client's sync, cleanup, downloader, installer, bat wrapper and
# instance.cfg wiring on fixture instances in a new folder under TEMP, with a fake
# GitHub (global functions named like the web cmdlets; file:// addresses for the mod
# downloads). It never looks at a real instance, and the only network it opens is one
# listener on 127.0.0.1.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File .minecraft\dev\delivery\test_client_sync.ps1
#   ... -Only zip,diff        one or more groups (static zip diff local mods install bat)
#   ... -ClientDir <dir>      other copies of the scripts, e.g. an older commit's, to see
#                             what the checks catch
# Windows PowerShell 5.1 on purpose: it is what a tester's launcher starts. About a minute;
# the groups run side by side. Exit code 1 when a check failed.
# =============================================================================
param([string[]]$Only = @(), [string]$ClientDir = '', [switch]$Child, [string]$Work = '')

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Dev = Split-Path -Parent $PSScriptRoot
$Mc = Split-Path -Parent $Dev
$Repo = Split-Path -Parent $Mc
if (-not $ClientDir) { $ClientDir = Join-Path $Mc 'distribution\client' }
$ClientDir = (Get-Item -LiteralPath $ClientDir).FullName
$Groups = @('static', 'zip', 'diff', 'local', 'mods', 'install', 'bat')
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
foreach ($o in $Only) { if ($Groups -notcontains $o) { Write-Host "unknown group: $o"; exit 2 } }

# ---- Parent: one process per group ------------------------------------------
if (-not $Child) {
    $run = $Groups
    if ($Only.Count) { $run = $Only }
    $Work = Join-Path $env:TEMP ('icraft-client-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $Work | Out-Null
    $procs = @()
    foreach ($g in $run) {
        $a = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Child -Only $g -Work `"$Work`" -ClientDir `"$ClientDir`""
        $p = Start-Process powershell.exe -ArgumentList $a -PassThru -WindowStyle Hidden -RedirectStandardOutput "$Work\$g.out" -RedirectStandardError "$Work\$g.err"
        [void]$p.Handle   # keeps ExitCode readable after the process ends
        $procs += @{ g = $g; p = $p }
    }
    $bad = 0
    foreach ($x in $procs) {
        if (-not $x.p.WaitForExit(240000)) { $x.p.Kill(); Write-Host "FAIL  [$($x.g)] still running after 4 minutes" }
        $out = @(Get-Content -LiteralPath "$Work\$($x.g).out" | Where-Object { $_ -match '^(ok   |FAIL |group |     )' })
        $out | ForEach-Object { Write-Host $_ }
        if ($x.p.ExitCode -ne 0 -or -not ($out -match '^group ')) {
            $bad++
            Get-Content -LiteralPath "$Work\$($x.g).err" | Select-Object -First 15 | ForEach-Object { Write-Host "      $_" }
        }
    }
    if ($bad) { Write-Host "client sync tests: FAILED in $bad group(s). Fixtures and full output: $Work"; exit 1 }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "client sync tests: all passed ($($run -join ', '))"
    exit 0
}

# ---- Child: helpers ---------------------------------------------------------
$group = $Only[0]
$W = Join-Path $Work $group
New-Item -ItemType Directory -Path $W | Out-Null
$env:TEMP = Join-Path $W 'temp'; $env:TMP = $env:TEMP
New-Item -ItemType Directory -Path $env:TEMP | Out-Null
$env:INST_DIR = ''; $env:INST_MC_DIR = ''
$script:nOk = 0; $script:nBad = 0
function Check([string]$What, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:nOk++; Write-Output "ok    [$group] $What" }
    else { $script:nBad++; Write-Output "FAIL  [$group] $What"; if ($Detail) { Write-Output "      $Detail" } }
}
function Put([string]$Path, [string]$Text) {
    [void][System.IO.Directory]::CreateDirectory((Split-Path $Path -Parent))
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}
function Text([string]$Path) { if (Test-Path -LiteralPath $Path) { return [System.IO.File]::ReadAllText($Path) }; return $null }
function There([string]$Path) { return (Test-Path -LiteralPath $Path) }
function Sha([string]$Path, [string]$Alg = 'SHA256') { return (Get-FileHash -LiteralPath $Path -Algorithm $Alg).Hash.ToLower() }
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
# A readable jar of a fixed length whose content depends on $Tag.
function Put-Jar([string]$Path, [string]$Tag) {
    [void][System.IO.Directory]::CreateDirectory((Split-Path $Path -Parent))
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $fs = [System.IO.File]::Create($Path)
    $z = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
    $e = $z.CreateEntry('a.txt', [System.IO.Compression.CompressionLevel]::NoCompression)
    $e.LastWriteTime = [DateTimeOffset]'2026-01-01T00:00:00Z'
    $s = $e.Open(); $b = [System.Text.Encoding]::ASCII.GetBytes($Tag.PadRight(2000, '.')); $s.Write($b, 0, $b.Length); $s.Dispose()
    $z.Dispose(); $fs.Dispose()
}
function Put-Manifest([string]$Path, [string]$ModsDir, [string[]]$Names) {
    $jars = [ordered]@{}
    foreach ($n in $Names) { $jars[$n] = @{ sha256 = (Sha (Join-Path $ModsDir $n)); size = 1 } }
    Put $Path (@{ jars = $jars } | ConvertTo-Json -Depth 5)
}
function Put-Meta([string]$Dir, [string]$Id, [string]$File, [string]$Jar, [string]$Alg = 'sha512', [string]$Side = 'both', [string]$Hash = '') {
    if (-not $Hash) { $Hash = Sha $Jar $Alg }
    $url = ([System.Uri]$Jar).AbsoluteUri
    Put (Join-Path $Dir "$Id.pw.toml") "name = '$Id'`nfilename = '$File'`nside = '$Side'`n`n[download]`nhash = '$Hash'`nhash-format = '$Alg'`nmode = 'url'`nurl = '$url'`n"
}
$Scripts = @('sync_client.ps1', 'sync_client.bat', 'download_mods.ps1', 'cleanup_stale_jars.ps1')
$ShaA = 'a' * 40; $ShaB = 'b' * 40; $ShaC = 'c' * 40

# The repo at commit B. The mods' upstream is a folder.
function New-Repo {
    $r = Join-Path $W 'repoB'; $m = "$r\.minecraft"; $up = "$W\upstream"
    Put-Jar "$m\mods\custom-1.0.jar" 'custom build B'
    Put-Jar "$m\mods\other-1.0.jar" 'other'
    Put-Manifest "$m\custom_jars_manifest.json" "$m\mods" @('custom-1.0.jar', 'other-1.0.jar')
    Put-Jar "$up\mod-2.0.jar" 'mod 2.0'
    Put-Jar "$up\[Neo]Brackets-2.0.jar" 'brackets 2.0'
    Put-Meta "$m\mods\.index" 'mod' 'mod-2.0.jar' "$up\mod-2.0.jar"
    Put-Meta "$m\mods\.index" 'brackets' '[Neo]Brackets-2.0.jar' "$up\[Neo]Brackets-2.0.jar" 'sha1'
    Put "$m\config\pack.toml" "pack = 'B'`n"
    Put "$m\config\oculus.properties" "shaderPack=from the repo`n"
    Put "$m\config\jei\world\server\x\bookmarks.ini" "from the repo`n"
    Put "$m\kubejs\server_scripts\a.js" "// B`n"
    Put "$m\pack.png" 'png'
    foreach ($s in $Scripts) { Put "$m\distribution\client\$s" ([System.IO.File]::ReadAllText("$ClientDir\$s")) }
    Put "$m\distribution\client\player_defaults\config\oculus.properties" "shaderPack=default`n"
    Put "$m\distribution\client\player_defaults\config\MouseTweaks.cfg" "RMBTweak=1`n"
    Put "$m\distribution\client\player_defaults\config\not-a-player-file.cfg" "x`n"
    Put "$m\distribution\client\expected_state.json" '{"version":1,"roots":["kubejs","config","mods/.index"],"files":{"config/pack.toml":{"sha256":"0","size":1}}}'
    return $r
}
# An instance on commit A: older jars and configs, the player's settings, the scripts under test.
function New-Instance([string]$Name, [string]$Marker = $ShaA) {
    $i = Join-Path $W $Name; $m = "$i\.minecraft"; $up = "$W\upstream"
    foreach ($s in $Scripts) { Put "$m\$s" ([System.IO.File]::ReadAllText("$ClientDir\$s")) }
    Put-Jar "$m\mods\custom-1.0.jar" 'custom build A'
    Put-Jar "$m\mods\other-1.0.jar" 'other'
    Put-Manifest "$m\custom_jars_manifest.json" "$m\mods" @('custom-1.0.jar', 'other-1.0.jar')
    Put-Jar "$up\mod-1.0.jar" 'mod 1.0'
    Copy-Item -LiteralPath "$up\mod-1.0.jar" "$m\mods\mod-1.0.jar"
    Put-Meta "$m\mods\.index" 'mod' 'mod-1.0.jar' "$up\mod-1.0.jar"
    Put "$m\config\pack.toml" "pack = 'A'`n"
    Put "$m\config\oculus.properties" "shaderPack=mine`n"
    Put "$m\config\jei\world\server\x\bookmarks.ini" "mine`n"
    Put "$m\kubejs\server_scripts\a.js" "// A`n"
    Put "$i\instance.cfg" "[General]`nOverrideCommands=true`nPreLaunchCommand=cmd.exe /c `"`$INST_MC_DIR/sync_client.bat`"`nOverrideJavaArgs=true`nJvmArgs=-noverify`nMaxMemAlloc=7000`n"
    if ($Marker) { Put "$m\.icraft_last_sha" $Marker }
    return $m
}
function New-RepoZip([string]$RepoDir, [string]$Comment) {
    $stage = "$W\zipstage"; New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item -LiteralPath $RepoDir -Destination "$stage\IridescentCraft-main" -Recurse
    # filler: the script refuses an archive under 100 kB
    $b = New-Object byte[] 200000; (New-Object Random 1).NextBytes($b)
    [System.IO.File]::WriteAllBytes("$stage\IridescentCraft-main\filler.bin", $b)
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, "$W\repo.zip")
    if ($Comment) {
        $z = [System.IO.File]::ReadAllBytes("$W\repo.zip"); $z[$z.Length - 2] = 40
        [System.IO.File]::WriteAllBytes("$W\repo.zip", $z + [System.Text.Encoding]::ASCII.GetBytes($Comment))
    }
}
# The fake GitHub. $FakeHead: the commit main names ('' = unreachable). $FakeCompare: the
# compare answer ($null = the call fails). $FakeTrees: commit -> folder for raw. $FakeFail:
# wildcard patterns of raw addresses that fail. Text comes with LF, as the real one's does.
$global:FakeHead = $ShaB; $global:FakeCompare = $null; $global:FakeTrees = @{}; $global:FakeFail = @(); $global:FakeZip = "$W\repo.zip"; $global:FakeLog = @()
function global:Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec, [switch]$UseBasicParsing)
    $global:FakeLog += "$Uri"
    if ("$Uri" -match '/commits/main$') { if (-not $global:FakeHead) { throw 'fake: API down' }; return [pscustomobject]@{ sha = $global:FakeHead } }
    if ("$Uri" -match '/compare/') { if ($null -eq $global:FakeCompare) { throw 'fake: compare failed' }; return [pscustomobject]@{ files = $global:FakeCompare } }
    throw "fake: no such address $Uri"
}
function global:Invoke-WebRequest {
    [CmdletBinding()]
    param($Uri, $OutFile, $TimeoutSec, [switch]$UseBasicParsing)
    $global:FakeLog += "$Uri"
    if ("$Uri" -match '/archive/') { [System.IO.File]::Copy($global:FakeZip, $OutFile, $true); return }
    foreach ($f in $global:FakeFail) { if ("$Uri" -like $f) { throw 'fake: 503' } }
    if ("$Uri" -match '^https://raw\.githubusercontent\.com/[^/]+/[^/]+/([^/]+)/(.+)$') {
        $sha = $matches[1]; $rel = [System.Uri]::UnescapeDataString($matches[2])
        $src = $null
        if ($global:FakeTrees[$sha]) { $src = Join-Path $global:FakeTrees[$sha] $rel }
        if (-not $src -or -not [System.IO.File]::Exists($src)) { throw "fake: 404 $sha $rel" }
        if ($rel -match '\.(bat|ps1|cmd)$') { [System.IO.File]::WriteAllText($OutFile, [System.IO.File]::ReadAllText($src).Replace("`r`n", "`n")) }
        else { [System.IO.File]::Copy($src, $OutFile, $true) }
        return
    }
    throw "fake: no such address $Uri"
}
function Run-Sync([string]$M, [hashtable]$More = @{}) {
    $global:FakeLog = @()
    $env:INST_MC_DIR = $M; $env:INST_DIR = Split-Path $M -Parent
    $ErrorActionPreference = 'Continue'
    return ((& "$M\sync_client.ps1" @More *>&1 | ForEach-Object { "$_" }) -join "`n")
}
function Status([string]$M) { return (Text "$M\.icraft_sync_status.json" | ConvertFrom-Json) }
function F([string]$Status, [string]$Name, [string]$Old = '') {
    $o = [ordered]@{ filename = $Name; status = $Status }
    if ($Old) { $o.previous_filename = $Old }
    return [pscustomobject]$o
}
function Is-Crlf([string]$Path) { $t = Text $Path; return ($t.Contains("`r`n") -and -not ($t -replace "`r`n", '').Contains("`n")) }

try {
switch ($group) {

'static' {
    foreach ($f in Get-ChildItem -LiteralPath $ClientDir -File -Filter '*.ps1') {
        $err = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$err)
        Check "$($f.Name) parses in Windows PowerShell $($PSVersionTable.PSVersion.Major)" ($err.Count -eq 0) "$err"
    }
    $ascii = @(Get-ChildItem -LiteralPath $ClientDir -File | Where-Object { @('.ps1', '.bat') -contains $_.Extension } |
        Where-Object { $_.Name -match '^(sync_client|download_mods|cleanup_stale_jars|install)\.' } |
        Where-Object { @([System.IO.File]::ReadAllBytes($_.FullName) | Where-Object { $_ -gt 127 }).Count })
    Check 'the delivered scripts are ASCII (5.1 reads a file without a BOM as ANSI)' ($ascii.Count -eq 0) "$ascii"
    $patterns = @(& "$ClientDir\sync_client.ps1" -ListPlayerFiles)
    Check 'sync_client.ps1 names the player files' ($patterns -contains 'config/oculus.properties')
    function Is-Player([string]$rel) { foreach ($p in $patterns) { if ($rel -like $p) { return $true } }; return $false }
    if (There "$ClientDir\player_defaults") {
        $base = (Get-Item -LiteralPath "$ClientDir\player_defaults").FullName
        $off = @(Get-ChildItem -LiteralPath $base -Recurse -File | ForEach-Object { $_.FullName.Substring($base.Length + 1) -replace '\\', '/' } | Where-Object { -not (Is-Player $_) })
        Check 'every default is for a listed player file' ($off.Count -eq 0) "$off"
        $vc = Text "$base\config\voicechat\voicechat-client.properties"
        Check 'the voice chat default names no microphone or speaker' ($vc -match '(?m)^microphone=\r?$' -and $vc -match '(?m)^speaker=\r?$')
    }
    # Two bookmark files wait for the testers to have a script with the list: the older one
    # deletes a file the repo removed.
    $wait = @('config/jei/world/server/Iridescentcraft_b137aa4a/bookmarks.ini', 'config/jei/world/server/Minecraft_Server_b137aac6/bookmarks.ini')
    $tracked = @(& git -C $Repo ls-files -- .minecraft/config .minecraft/distribution/client/config 2>$null)
    $left = @($tracked | ForEach-Object { $_ -replace '^\.minecraft/(distribution/client/)?', '' } | Where-Object { (Is-Player $_) -and $wait -notcontains $_ })
    Check 'no player file is tracked as pack config' ($tracked.Count -gt 100 -and $left.Count -eq 0) "$left"
    $attr = @(Get-Content -LiteralPath "$Repo\.gitattributes" | ForEach-Object { if ($_ -match '^\*(\.\w+)\s.*eol=crlf') { $matches[1] } })
    $src = Text "$ClientDir\sync_client.ps1"
    $list = ''
    if ($src -match '\$CrlfExtensions = @\(([^)]*)\)') { $list = $matches[1] }
    $have = @([regex]::Matches($list, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    Check 'the sync converts exactly the extensions .gitattributes checks out with CRLF' ($attr.Count -gt 0 -and ("$($attr | Sort-Object)" -eq "$($have | Sort-Object)")) "gitattributes: $attr / script: $have"

    # -SeedPlayerFiles in a git clone whose reset has just removed an untracked setting
    $g = "$W\clone"; Put "$g\.minecraft\config\MouseTweaks.cfg" "RMBTweak=7`n"; Put "$g\.minecraft\config\x.cfg" 'x'
    Put "$W\defaults\config\MouseTweaks.cfg" "RMBTweak=1`n"; Put "$W\defaults\config\jei\jei-client.ini" "seed`n"
    $ErrorActionPreference = 'Continue'
    $c = @('-C', $g, '-c', 'user.name=t', '-c', 'user.email=t@localhost', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false')
    & git -C $g init -q 2>&1 | Out-Null
    & git @c add -A 2>&1 | Out-Null; & git @c commit -q -m one 2>&1 | Out-Null
    & git @c rm -q --cached .minecraft/config/MouseTweaks.cfg 2>&1 | Out-Null; & git @c commit -q -m two 2>&1 | Out-Null
    $two = (& git -C $g rev-parse HEAD); & git @c reset -q --hard HEAD~1 2>&1 | Out-Null
    & git @c reset -q --hard $two 2>&1 | Out-Null
    Check '(fixture) the reset removed the setting' (-not (There "$g\.minecraft\config\MouseTweaks.cfg"))
    & "$ClientDir\sync_client.ps1" -SeedPlayerFiles "$W\defaults" -McDir "$g\.minecraft" *>&1 | Out-Null
    Check 'git clone: a setting the reset removed comes back as it was' ((Text "$g\.minecraft\config\MouseTweaks.cfg") -match 'RMBTweak=7')
    Check 'git clone: a setting it never had gets the default' ((Text "$g\.minecraft\config\jei\jei-client.ini") -match 'seed')
    Put "$g\.minecraft\config\MouseTweaks.cfg" "RMBTweak=9`n"
    & "$ClientDir\sync_client.ps1" -SeedPlayerFiles "$W\defaults" -McDir "$g\.minecraft" *>&1 | Out-Null
    Check 'git clone: a setting that is there is not touched' ((Text "$g\.minecraft\config\MouseTweaks.cfg") -match 'RMBTweak=9')

    # wire_instance_cfg.ps1
    Put "$W\wire\instance.cfg" "[General]`nOverrideCommands=true`nPreLaunchCommand=`"`$INST_MC_DIR/prism_prelaunch.bat`"`nOverrideJavaArgs=false`nJvmArgs=-Xss4M`nMaxMemAlloc=9000`n`n[UI]`nx=1`n"
    New-Item -ItemType Directory -Path "$W\wire\.minecraft" | Out-Null
    & "$ClientDir\wire_instance_cfg.ps1" -GameDir "$W\wire\.minecraft" *>&1 | Out-Null
    $cfg = Text "$W\wire\instance.cfg"; $general = ($cfg -split '\[UI\]')[0]
    Check 'git clone wiring: OverrideJavaArgs=true and -noverify, other arguments and memory kept' ($general -match '(?m)^OverrideJavaArgs=true\r?$' -and $general -match '(?m)^JvmArgs=-noverify -Xss4M\r?$' -and $general -match 'MaxMemAlloc=9000') $cfg
    Check 'git clone wiring: PostExitCommand lands under [General]' ($general -match 'PostExitCommand="\$INST_MC_DIR/prism_postexit\.bat"') $cfg
    & "$ClientDir\wire_instance_cfg.ps1" -GameDir "$W\wire\.minecraft" *>&1 | Out-Null
    Check 'git clone wiring: a second run changes nothing' ((Text "$W\wire\instance.cfg") -eq $cfg)
}

'zip' {
    $r = New-Repo
    New-RepoZip $r $ShaC
    # raw serves nothing: what the zip brought has to be enough
    $m = New-Instance 'stale-manifest'
    $global:FakeCompare = @(1..300 | ForEach-Object { F 'modified' ".minecraft/modernfix/$_" })
    Put-Jar "$m\mods\[old] Stale-1.0.jar" 'stale'
    $out = Run-Sync $m
    Check '300 changed files take the zip' (@($global:FakeLog -match '/archive/').Count -eq 1)
    Check 'a rebuilt custom jar of the same name and length arrives and stays' ((There "$m\mods\custom-1.0.jar") -and (Sha "$m\mods\custom-1.0.jar") -eq (Sha "$r\.minecraft\mods\custom-1.0.jar")) $out
    Check '(fixture) both builds have one length' ((Get-Item "$m\mods\other-1.0.jar").Length -eq (Get-Item "$r\.minecraft\mods\custom-1.0.jar").Length)
    Check 'the manifest is the synced commit''s' ((Text "$m\custom_jars_manifest.json") -eq (Text "$r\.minecraft\custom_jars_manifest.json"))
    Check 'the status is ok' ((Status $m).ok -eq $true) $out
    Check 'the marker names the commit the archive holds, not the one asked about before' ((Text "$m\.icraft_last_sha") -eq $ShaC)
    Check 'pack configs are updated' ((Text "$m\config\pack.toml") -match "'B'")
    Check 'the player''s setting is kept' ((Text "$m\config\oculus.properties") -match 'mine')
    Check 'the player''s bookmarks are kept' ((Text "$m\config\jei\world\server\x\bookmarks.ini") -match 'mine')
    Check 'a setting the player lacks is seeded' ((Text "$m\config\MouseTweaks.cfg") -match 'RMBTweak=1')
    Check 'a default for a file that is not the player''s is not copied' (-not (There "$m\config\not-a-player-file.cfg"))
    Check 'a stale jar with brackets in its name is gone' (-not (There "$m\mods\[old] Stale-1.0.jar"))
    Check 'the old version of a bumped mod is gone, the new one is there' ((-not (There "$m\mods\mod-1.0.jar")) -and (There "$m\mods\mod-2.0.jar"))
    Check 'an indexed jar with brackets is downloaded' (There "$m\mods\[Neo]Brackets-2.0.jar")
    Check 'no folder is nested in itself' (-not (There "$m\config\config") -and -not (There "$m\kubejs\kubejs"))
    Check 'instance.cfg keeps the player''s memory' ((Text "$(Split-Path $m -Parent)\instance.cfg") -match 'MaxMemAlloc=7000')
    # second launch, nothing new
    $global:FakeHead = $ShaC; $global:FakeTrees = @{ $ShaC = $r }
    $out = Run-Sync $m
    Check 'the next launch keeps every jar' ((There "$m\mods\custom-1.0.jar") -and (There "$m\mods\mod-2.0.jar") -and (Status $m).ok) $out
    # -Force, and a zip that cannot be read
    Put "$W\broken.zip" ('x' * 150000)
    $global:FakeZip = "$W\broken.zip"
    $out = Run-Sync $m @{ Force = $true }
    Check 'a broken archive: status not ok, no marker, jars kept' ((Status $m).ok -eq $false -and -not (There "$m\.icraft_last_sha") -and (There "$m\mods\custom-1.0.jar")) $out
}

'diff' {
    $r = New-Repo; $rm = "$r\.minecraft"
    $global:FakeTrees = @{ $ShaB = $r }
    $m = New-Instance 'diff'
    foreach ($p in 'config\gone.toml', 'config\old-name.toml', 'config\moved-out.toml', 'config\Case.toml', 'config\swap-a.toml', 'config\[x] gone.toml', 'config\jade\jade.json', 'config\embeddium-options.json', 'config\kept-on-fail.toml') { Put "$m\$p" "A`n" }
    Put-Jar "$m\mods\release-1.0.jar" 'old release'
    foreach ($p in 'config\new-name.toml', 'config\case.toml', 'config\swap-a.toml', 'config\swap-b.toml', 'config\[y] new.toml', 'docs\moved-out.toml', 'config\oculus.properties') { Put "$rm\$p" "B`n" }
    Put "$rm\config\tool.bat" "@echo off`necho hi`n"
    $global:FakeCompare = @(
        (F 'modified' '.minecraft/config/pack.toml'), (F 'removed' '.minecraft/config/gone.toml'), (F 'removed' '.minecraft/config/[x] gone.toml'),
        (F 'added' '.minecraft/config/[y] new.toml'),
        (F 'renamed' '.minecraft/config/new-name.toml' '.minecraft/config/old-name.toml'),
        (F 'renamed' '.minecraft/docs/moved-out.toml' '.minecraft/config/moved-out.toml'),
        (F 'renamed' '.minecraft/config/case.toml' '.minecraft/config/Case.toml'),
        (F 'renamed' '.minecraft/config/swap-b.toml' '.minecraft/config/swap-a.toml'), (F 'added' '.minecraft/config/swap-a.toml'),
        (F 'removed' '.minecraft/config/jade/jade.json'), (F 'modified' '.minecraft/config/oculus.properties'),
        (F 'renamed' '.minecraft/distribution/client/player_defaults/config/embeddium-options.json' '.minecraft/config/embeddium-options.json'),
        (F 'added' '.minecraft/distribution/client/player_defaults/config/MouseTweaks.cfg'),
        (F 'added' '.minecraft/config/tool.bat'), (F 'removed' '.minecraft/sync_client.bat'),
        (F 'modified' '.minecraft/distribution/client/sync_client.bat'), (F 'modified' '.minecraft/distribution/client/sync_client.ps1'),
        (F 'removed' '.minecraft/mods/release-1.0.jar'), (F 'modified' '.minecraft/mods/custom-1.0.jar'), (F 'modified' '.minecraft/custom_jars_manifest.json'),
        (F 'modified' '.minecraft/mods/.index/mod.pw.toml'), (F 'added' '.minecraft/mods/.index/brackets.pw.toml'),
        (F 'removed' 'README.md')
    )
    Put "$rm\distribution\client\player_defaults\config\embeddium-options.json" "seed`n"
    $out = Run-Sync $m
    Check 'under 300 files: a diff sync, no archive' (@($global:FakeLog -match '/archive/').Count -eq 0)
    Check 'status ok and the marker moved' ((Status $m).ok -and (Text "$m\.icraft_last_sha") -eq $ShaB) $out
    Check 'a modified file arrives' ((Text "$m\config\pack.toml") -match "'B'")
    Check 'a removed file goes' (-not (There "$m\config\gone.toml"))
    Check 'a removed file with brackets goes' (-not (There "$m\config\[x] gone.toml"))
    Check 'an added file with brackets arrives' (There "$m\config\[y] new.toml")
    Check 'renamed: the new path is there, the old one is gone' ((There "$m\config\new-name.toml") -and -not (There "$m\config\old-name.toml"))
    Check 'renamed out of the synced folders: the old path is gone, nothing new' (-not (There "$m\config\moved-out.toml") -and -not (There "$m\docs"))
    Check 'renamed in case only: the file is there with the new content' ((Text "$m\config\case.toml") -match 'B')
    Check 'renamed, and the old path has a new file: that one stays' ((Text "$m\config\swap-a.toml") -match 'B' -and (There "$m\config\swap-b.toml"))
    Check 'a player file the repo removed stays' (There "$m\config\jade\jade.json")
    Check 'a player file the repo changed stays the player''s' ((Text "$m\config\oculus.properties") -match 'mine')
    Check 'a player file the repo moved to the defaults stays the player''s' ((Text "$m\config\embeddium-options.json") -eq "A`n")
    Check 'a default the player lacks is seeded' ((Text "$m\config\MouseTweaks.cfg") -match 'RMBTweak=1')
    Check 'a .bat is written with CRLF' (Is-Crlf "$m\config\tool.bat")
    Check 'other text keeps LF' (-not (Text "$m\config\pack.toml").Contains("`r"))
    Check 'script updates are staged with CRLF' ((There "$m\sync_client.ps1.new") -and (Is-Crlf "$m\sync_client.ps1.new") -and (Is-Crlf "$m\sync_client.bat.new"))
    Check 'the staged script is the repo''s, byte for byte in CRLF' ((Text "$m\sync_client.bat.new") -eq (Text "$ClientDir\sync_client.bat").Replace("`r`n", "`n").Replace("`n", "`r`n"))
    Check 'the running bat is not deleted with the repo''s old root copy' (There "$m\sync_client.bat")
    Check 'the rebuilt custom jar arrives and stays' ((Sha "$m\mods\custom-1.0.jar") -eq (Sha "$rm\mods\custom-1.0.jar"))
    Check 'a custom jar of an old release name goes' (-not (There "$m\mods\release-1.0.jar"))
    Check 'nothing temporary is left' (@(Get-ChildItem -LiteralPath $m -Recurse -File | Where-Object { $_.Name -match 'icrafttmp|icraftnew|^_dl_' }).Count -eq 0)

    $m = New-Instance 'diff-fail'
    Put "$m\config\kept-on-fail.toml" "A`n"
    $global:FakeCompare = @((F 'renamed' '.minecraft/config/new-name.toml' '.minecraft/config/kept-on-fail.toml'), (F 'modified' '.minecraft/config/pack.toml'))
    $global:FakeFail = @('*/config/new-name.toml')
    $out = Run-Sync $m
    Check 'a failed download: status sync-failed, marker unchanged' ((Status $m).ok -eq $false -and (Text "$m\.icraft_last_sha") -eq $ShaA) $out
    Check 'a failed download of the new path keeps the old one' (There "$m\config\kept-on-fail.toml")
}

'local' {
    $r = New-Repo; $rm = "$r\.minecraft"
    # A tester stuck today: marker at HEAD, stale manifest, custom jar deleted by the last launch
    $m = New-Instance 'stuck' $ShaB
    Copy-Item "$rm\mods\.index\*" "$m\mods\.index" -Force
    Remove-Item "$m\mods\custom-1.0.jar"
    $global:FakeTrees = @{ $ShaB = $r }
    $out = Run-Sync $m
    Check 'stuck instance: one launch brings the jar back' ((There "$m\mods\custom-1.0.jar") -and (Sha "$m\mods\custom-1.0.jar") -eq (Sha "$rm\mods\custom-1.0.jar")) $out
    Check 'stuck instance: status ok' ((Status $m).ok -eq $true) $out
    # The jar cannot be fetched
    $m = New-Instance 'nojar' $ShaB
    Copy-Item "$rm\mods\.index\*" "$m\mods\.index" -Force
    Remove-Item "$m\mods\custom-1.0.jar"
    $global:FakeFail = @('*/mods/custom-1.0.jar')
    $out = Run-Sync $m
    Check 'a custom jar that stays missing is named and fails the status' ((Status $m).ok -eq $false -and (Status $m).reason -eq 'custom-jar-missing:1' -and $out -match 'CUSTOM JAR MISSING: custom-1.0.jar') $out
    $m = New-Instance 'oldjar' $ShaB
    Copy-Item "$rm\mods\.index\*" "$m\mods\.index" -Force
    $out = Run-Sync $m
    Check 'an outdated custom jar that cannot be replaced is kept and named' ((There "$m\mods\custom-1.0.jar") -and (Status $m).reason -eq 'custom-jar-outdated:1') $out
    # A body with the wrong hash
    $global:FakeFail = @()
    $bad = "$W\repoBad"; Copy-Item -LiteralPath $r -Destination $bad -Recurse; Put-Jar "$bad\.minecraft\mods\custom-1.0.jar" 'not the build'
    $global:FakeTrees = @{ $ShaB = $bad }
    $out = Run-Sync $m
    Check 'a download with the wrong hash is refused' ((Sha "$m\mods\custom-1.0.jar") -ne (Sha "$bad\.minecraft\mods\custom-1.0.jar") -and $out -match 'wrong hash') $out
    # The API is down, raw is not
    $m = New-Instance 'offline' $ShaB
    Copy-Item "$rm\mods\.index\*" "$m\mods\.index" -Force
    $global:FakeHead = ''; $global:FakeTrees = @{ $ShaB = $r }
    $out = Run-Sync $m
    Check 'API unreachable: status fetch-failed, the mods are still completed' ((Status $m).reason -eq 'fetch-failed' -and (There "$m\mods\mod-2.0.jar") -and (Sha "$m\mods\custom-1.0.jar") -eq (Sha "$rm\mods\custom-1.0.jar")) $out
    # Nothing reachable at all
    $m = New-Instance 'nonet' $ShaA
    $global:FakeTrees = @{}
    $out = Run-Sync $m
    Check 'no network: every jar stays' ((There "$m\mods\custom-1.0.jar") -and (There "$m\mods\other-1.0.jar") -and (There "$m\mods\mod-1.0.jar")) $out
    # expected-state pass, live: never the player's files
    $global:FakeHead = $ShaB; $global:FakeTrees = @{ $ShaB = $r }
    New-RepoZip $r ''
    $m = New-Instance 'live' ''
    Put "$m\config\stranded.toml" 'x'
    $env:ICRAFT_EXPECTED_STATE_DRY = '0'
    $out = Run-Sync $m
    $env:ICRAFT_EXPECTED_STATE_DRY = ''
    Check 'expected-state pass, live: a stranded file goes, the player''s stay' (-not (There "$m\config\stranded.toml") -and (Text "$m\config\oculus.properties") -match 'mine' -and (There "$m\config\jei\world\server\x\bookmarks.ini")) $out
    Check 'an archive without a comment: the marker is the commit asked about' ((Text "$m\.icraft_last_sha") -eq $ShaB)
}

'mods' {
    # cleanup_stale_jars.ps1
    $d = "$W\cl"; $mods = "$d\mods"
    Put-Jar "$W\up\Good-1.0.jar" 'good'
    foreach ($n in 'Good-1.0.jar', '[1.20] Good [x]-1.0.jar', '[1.20] Stale-1.0.jar', 'plain-stale.jar', 'custom-1.0.jar', 'tenshilib-9.jar') { Put-Jar "$mods\$n" $n }
    Put "$mods\torn-1.0.jar" ('not a zip' * 300)
    Put-Meta "$mods\.index" 'good' 'Good-1.0.jar' "$W\up\Good-1.0.jar"
    Put-Meta "$mods\.index" 'goodx' '[1.20] Good [x]-1.0.jar' "$W\up\Good-1.0.jar"
    Put "$d\custom_jars_manifest.json" ('{"jars":{"custom-1.0.jar":{"sha256":"' + ('0' * 64) + '"},"torn-1.0.jar":{"sha256":"' + ('0' * 64) + '"}}}')
    $ErrorActionPreference = 'Continue'
    $out = (& "$ClientDir\cleanup_stale_jars.ps1" -ModsDir $mods -IndexDir "$mods\.index" -KeepDrifted *>&1 | ForEach-Object { "$_" }) -join "`n"
    Check 'cleanup: indexed jars stay, one with brackets too' ((There "$mods\Good-1.0.jar") -and (There "$mods\[1.20] Good [x]-1.0.jar")) $out
    Check 'cleanup: stale jars go, one with brackets too' (-not (There "$mods\[1.20] Stale-1.0.jar") -and -not (There "$mods\plain-stale.jar")) $out
    Check 'cleanup: a deny-listed jar goes' (-not (There "$mods\tenshilib-9.jar"))
    Check 'cleanup -KeepDrifted: another build stays, an unreadable file goes' ((There "$mods\custom-1.0.jar") -and -not (There "$mods\torn-1.0.jar")) $out
    & "$ClientDir\cleanup_stale_jars.ps1" -ModsDir $mods -IndexDir "$mods\.index" *>&1 | Out-Null
    Check 'cleanup without it: another build goes' (-not (There "$mods\custom-1.0.jar"))
    Put-Jar "$mods\held.jar" 'held'
    $lock = [System.IO.File]::Open("$mods\held.jar", 'Open', 'Read', 'Read')
    $out = (& "$ClientDir\cleanup_stale_jars.ps1" -ModsDir $mods -IndexDir "$mods\.index" *>&1 | ForEach-Object { "$_" }) -join "`n"
    $lock.Dispose()
    Check 'cleanup: a jar it could not delete is not reported as removed' ($out -match 'COULD NOT remove \(in use\?\): held\.jar' -and $out -notmatch 'Stale removing: held') $out

    # download_mods.ps1
    $d = "$W\dl"; $mods = "$d\mods"; $ix = "$mods\.index"
    foreach ($n in 'a-2.0', 'b-2.0', 'c-2.0', 'd-2.0') { Put-Jar "$W\up\$n.jar" $n }
    foreach ($n in 'aaaa-1.0', 'bbbb-1.0') { Put-Jar "$mods\$n.jar" $n }
    Put-Meta $ix 'aaaa' 'aaaa-2.0.jar' "$W\up\a-2.0.jar" 'sha512'
    Put-Meta $ix 'bbbb' 'bbbb-2.0.jar' "$W\up\b-2.0.jar" 'sha512' 'both' ('0' * 128)
    Put-Meta $ix 'cccc' '[c] cccc-2.0.jar' "$W\up\c-2.0.jar" 'sha256'
    Put-Meta $ix 'dddd' 'dddd-2.0.jar' "$W\up\d-2.0.jar" 'sha1' 'server'
    $out = (& "$ClientDir\download_mods.ps1" -IndexDir $ix -ModsDir $mods *>&1 | ForEach-Object { "$_" }) -join "`n"
    $code = $LASTEXITCODE
    Check 'download: a bump arrives and its old version goes' ((There "$mods\aaaa-2.0.jar") -and -not (There "$mods\aaaa-1.0.jar")) $out
    Check 'download: a wrong hash is refused, the old version stays, exit code 1' (-not (There "$mods\bbbb-2.0.jar") -and (There "$mods\bbbb-1.0.jar") -and $code -eq 1) "code $code / $out"
    Check 'download: a name with brackets' (There "$mods\[c] cccc-2.0.jar") $out
    Check 'download: a server-only mod is skipped' (-not (There "$mods\dddd-2.0.jar"))
    Check 'download: nothing temporary is left' (@(Get-ChildItem -LiteralPath $mods -Filter '_dl_*').Count -eq 0)

    # every request names a client (the CDN refuses one that does not)
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0); $l.Start()
    $port = $l.LocalEndpoint.Port
    $ps = [powershell]::Create()
    [void]$ps.AddScript({ param($l, $jar)
        $c = $l.AcceptTcpClient(); $s = $c.GetStream(); $b = New-Object byte[] 8192; $n = $s.Read($b, 0, 8192)
        $req = [System.Text.Encoding]::ASCII.GetString($b, 0, $n)
        $body = [System.IO.File]::ReadAllBytes($jar)
        $h = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
        $s.Write($h, 0, $h.Length); $s.Write($body, 0, $body.Length); $s.Flush(); $c.Close(); $req }).AddArgument($l).AddArgument("$W\up\a-2.0.jar")
    $h = $ps.BeginInvoke()
    $ix2 = "$W\ua\mods\.index"
    Put "$ix2\ua.pw.toml" "name = 'ua'`nfilename = 'ua-1.0.jar'`nside = 'both'`n[download]`nhash = '$(Sha "$W\up\a-2.0.jar" 'SHA1')'`nhash-format = 'sha1'`nmode = 'url'`nurl = 'http://127.0.0.1:$port/ua-1.0.jar'`n"
    & "$ClientDir\download_mods.ps1" -IndexDir $ix2 -ModsDir "$W\ua\mods" *>&1 | Out-Null
    $req = ''
    if ($h.AsyncWaitHandle.WaitOne(5000)) { $req = "$($ps.EndInvoke($h))" }
    $l.Stop()
    Check 'download: a request carries a User-Agent' ($req -match '(?m)^User-Agent: \S+' -and (There "$W\ua\mods\ua-1.0.jar")) $req
}

'install' {
    # A distribution folder under a path that contains "temp": the user's own copy
    $r = New-Repo; $rm = "$r\.minecraft"; $dist = "$W\my-template\client"
    New-Item -ItemType Directory -Path $dist -Force | Out-Null
    foreach ($f in Get-ChildItem -LiteralPath $ClientDir -File -Filter '*.ps1') { Copy-Item -LiteralPath $f.FullName $dist }
    Copy-Item "$ClientDir\sync_client.bat" $dist
    foreach ($x in 'config', 'kubejs', 'mods', 'custom_jars_manifest.json') { Copy-Item -LiteralPath "$rm\$x" -Destination $dist -Recurse }
    Copy-Item "$rm\distribution\client\player_defaults" $dist -Recurse
    Put "$dist\defaultconfigs\x.toml" 'x'
    $data = "$W\prism data"
    function Install { return ((& powershell -NoProfile -ExecutionPolicy Bypass -File "$dist\install.ps1" -DataDir $data -Unattended 2>&1 | ForEach-Object { "$_" }) -join "`n") }
    $ErrorActionPreference = 'Continue'
    $out = Install; $code = $LASTEXITCODE
    $i = "$data\instances\IridescentCraft"; $m = "$i\.minecraft"
    Check 'install: exit code 0, status ok' ($code -eq 0 -and (Status $m).ok) $out
    Check 'install: every mod and custom jar is there' ((There "$m\mods\mod-2.0.jar") -and (There "$m\mods\[Neo]Brackets-2.0.jar") -and (There "$m\mods\custom-1.0.jar") -and (There "$m\mods\other-1.0.jar")) $out
    Check 'install: the manifest is in the instance' ((Text "$m\custom_jars_manifest.json") -eq (Text "$rm\custom_jars_manifest.json"))
    Check 'install: a new player gets the default settings, not the repo''s' ((Text "$m\config\oculus.properties") -match 'default')
    $cfg = Text "$i\instance.cfg"
    Check 'install: instance.cfg has the hook and the Java arguments' ($cfg -match 'sync_client\.bat' -and $cfg -match '(?m)^OverrideJavaArgs=true' -and $cfg -match '(?m)^JvmArgs=-noverify')
    Check 'install: a distribution folder it did not make is kept' (There "$dist\config\pack.toml")
    # again, over a used instance
    Put "$i\instance.cfg" "[General]`nMaxMemAlloc=16000`nname=IridescentCraft`nOverrideCommands=false`nOverrideJavaArgs=true`nJvmArgs=-noverify -Xss4M`nPreLaunchCommand=`n`n[UI]`nx=1`n"
    Put "$m\config\oculus.properties" "shaderPack=mine`n"; Put "$m\config\pack.toml" "pack = 'old'`n"; Put "$m\saves\w\level.dat" 'world'
    Put "$m\options.txt" 'keys'
    Put-Jar "$m\mods\[old] Orphan-1.jar" 'orphan'; Put-Jar "$m\mods\custom-1.0.jar" 'custom build A'
    Put-Manifest "$m\custom_jars_manifest.json" "$m\mods" @('custom-1.0.jar')
    Put "$m\mods\.index\gone.pw.toml" "filename = 'gone-1.jar'`n"
    $out = Install; $code = $LASTEXITCODE
    $cfg = Text "$i\instance.cfg"
    Check 'again: no config\config, kubejs\kubejs or defaultconfigs\defaultconfigs' (-not (There "$m\config\config") -and -not (There "$m\kubejs\kubejs") -and -not (There "$m\defaultconfigs\defaultconfigs")) $out
    Check 'again: memory and Java arguments are kept, the hook is repaired' ($cfg -match '(?m)^MaxMemAlloc=16000\r?$' -and $cfg -match '(?m)^JvmArgs=-noverify -Xss4M\r?$' -and $cfg -match '(?m)^OverrideCommands=true\r?$' -and $cfg -match '(?m)^PreLaunchCommand=cmd\.exe' -and $cfg -match '(?m)^x=1\r?$') $cfg
    Check 'again: the player''s settings and world are kept, pack configs updated' ((Text "$m\config\oculus.properties") -match 'mine' -and (Text "$m\options.txt") -eq 'keys' -and (There "$m\saves\w\level.dat") -and (Text "$m\config\pack.toml") -match "'B'")
    Check 'again: a stale manifest does not cost the rebuilt custom jar' ($code -eq 0 -and (There "$m\mods\custom-1.0.jar") -and (Sha "$m\mods\custom-1.0.jar") -eq (Sha "$rm\mods\custom-1.0.jar")) $out
    Check 'again: orphans go, one with brackets too' (-not (There "$m\mods\[old] Orphan-1.jar") -and -not (There "$m\mods\.index\gone.pw.toml")) $out
    # a mod that cannot be downloaded
    Remove-Item "$W\upstream\mod-2.0.jar"; Remove-Item "$m\mods\mod-2.0.jar"
    $out = Install
    Check 'a mod that stays missing: exit code 1 and its name' ($LASTEXITCODE -eq 1 -and $out -match 'missing: mod-2\.0\.jar') $out
    # a git clone
    New-Item -ItemType Directory "$i\.git" | Out-Null; Put "$m\config\pack.toml" 'clone'
    $out = Install
    Check 'a git-clone instance is left alone' ($LASTEXITCODE -eq 1 -and (Text "$m\config\pack.toml") -eq 'clone') $out
}

'bat' {
    $new = (Text "$ClientDir\sync_client.bat").Replace("`r`n", "`n")
    $crlf = $new.Replace("`n", "`r`n")
    $loop = "for %%F in (sync_client.ps1 sync_client.bat download_mods.ps1 cleanup_stale_jars.ps1) do ("
    # Any older bat: the same loop, ending at the byte where that version's ended.
    function Old-Bat([int]$End, [string]$Eol) {
        $head = "@echo off`nsetlocal enabledelayedexpansion`nset `"SCRIPT_DIR=%~dp0`"`nif `"%SCRIPT_DIR:~-1%`"==`"\`" set `"SCRIPT_DIR=%SCRIPT_DIR:~0,-1%`"`n"
        $body = "$loop`n    if exist `"%SCRIPT_DIR%\%%F.new`" move /y `"%SCRIPT_DIR%\%%F.new`" `"%SCRIPT_DIR%\%%F`" >nul`n)"
        $len = ($head + $body).Replace("`n", $Eol).Length
        $pad = ''
        while ($End - $len - $pad.Length -gt 0) { $left = $End - $len - $pad.Length; $n = [Math]::Min(80, $left); if ($left - $n -lt 12 -and $left -ne $n) { $n = $left - 20 }; $pad += 'REM ' + ('-' * ($n - 4 - $Eol.Length)) + $Eol }
        $t = $head.Replace("`n", $Eol) + $pad + $body.Replace("`n", $Eol)
        return $t + $Eol + "echo OLD-TAIL$Eol"
    }
    foreach ($case in @(@(4208, "`n"), @(4285, "`r`n"))) {
        foreach ($form in @(@('LF', $new), @('CRLF', $crlf))) {
            $name = "loop end at $($case[0]), new file in $($form[0])"
            $old = Old-Bat $case[0] $case[1]
            $at = $old.IndexOf("echo OLD-TAIL") - $case[1].Length
            $d = "$W\b$($case[0])$($form[0]) x"
            Put "$d\sync_client.bat" $old
            Put "$d\sync_client.bat.new" $form[1]
            Put "$d\sync_client.ps1" "Write-Output 'PS1-RAN'; exit 0"
            foreach ($s in 'download_mods.ps1', 'cleanup_stale_jars.ps1') { Put "$d\$s" "Write-Output 'EXTRA-RAN'; exit 0" }
            $ErrorActionPreference = 'Continue'
            $out = @(& cmd.exe /c "`"$d\sync_client.bat`"" 2>&1 | ForEach-Object { "$_" })
            $ran = @($out | Where-Object { $_ -eq 'PS1-RAN' }).Count
            Check "self-update, ${name}: the script runs once and cmd says nothing else" ($at -eq $case[0] -and $ran -eq 1 -and $LASTEXITCODE -eq 0 -and @($out | Where-Object { $_ -and $_ -ne 'PS1-RAN' }).Count -eq 0) "loop end $at / $($out -join ' | ')"
        }
    }
    # this version replaced by a later one: another length, in the same or the other form
    $later = $new.Replace("REM Runs sync_client.ps1", "REM $('x' * 37)`nREM Runs sync_client.ps1")
    $k = 0
    foreach ($now in @(@('LF', $new), @('CRLF', $crlf))) { foreach ($next in @(@('LF', $later), @('CRLF', $later.Replace("`n", "`r`n")))) {
        $k++; $d = "$W\next$k"
        Put "$d\sync_client.bat" $now[1]
        Put "$d\sync_client.bat.new" $next[1]
        Put "$d\sync_client.ps1" "Write-Output 'PS1-RAN'; exit 0"
        foreach ($s in 'download_mods.ps1', 'cleanup_stale_jars.ps1') { Put "$d\$s" "Write-Output 'EXTRA-RAN'; exit 0" }
        $ErrorActionPreference = 'Continue'
        $out = @(& cmd.exe /c "`"$d\sync_client.bat`"" 2>&1 | ForEach-Object { "$_" })
        $odd = @($out | Where-Object { $_ -and $_ -ne 'PS1-RAN' -and $_ -notmatch '^  \[STAGE\] (Applying|Swap OK)' })
        Check "this bat in $($now[0]) replaced by a later one in $($next[0]): the script runs once, nothing else" (@($out | Where-Object { $_ -eq 'PS1-RAN' }).Count -eq 1 -and $odd.Count -eq 0 -and $LASTEXITCODE -eq 0 -and (Text "$d\sync_client.bat") -eq $next[1]) ($out -join ' | ')
    } }
    # the finished bat, in both line endings
    foreach ($form in @(@('LF', $new), @('CRLF', $crlf))) {
        $d = "$W\run$($form[0])"
        Put "$d\sync_client.bat" $form[1]
        Put "$d\sync_client.ps1" 'param([switch]$Force); Write-Output "PS1-RAN $Force"; exit 0'
        Put "$d\sync_client.ps1.new" 'param([switch]$Force); Write-Output "NEW-PS1 $Force"; exit 0'
        Put "$d\download_mods.ps1" ''
        Put "$d\cleanup_stale_jars.ps1" 'param($ModsDir,$IndexDir,[switch]$KeepDrifted) Write-Output "CLEANUP $KeepDrifted"'
        $out = @(& cmd.exe /c "`"$d\sync_client.bat`" -Force" 2>&1 | ForEach-Object { "$_" }) -join ' | '
        Check "$($form[0]): a staged script is swapped in and gets -Force; no second cleanup" ($out -match 'NEW-PS1 True' -and $out -notmatch 'CLEANUP' -and $LASTEXITCODE -eq 0) $out
        Put "$d\sync_client.ps1" 'exit 3'
        $out = @(& cmd.exe /c "`"$d\sync_client.bat`"" 2>&1 | ForEach-Object { "$_" }) -join ' | '
        Check "$($form[0]): a script that stops early still gets the cleanup, and the launch goes on" ($out -match 'CLEANUP True' -and $LASTEXITCODE -eq 0) $out
    }
}
}
} catch {
    Check "the group ran to its end" $false "$($_.Exception.Message) at $($_.InvocationInfo.PositionMessage)"
}
Write-Output "group $group`: $script:nOk ok, $script:nBad failed"
if ($script:nBad) { exit 1 }
exit 0
