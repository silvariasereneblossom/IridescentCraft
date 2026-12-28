# Throwaway check of phase0_sync.ps1 under Windows PowerShell 5.1. No network: the two web cmdlets are replaced.
# Usage: powershell -ExecutionPolicy Bypass -File .minecraft\dev\delivery\test_phase0_sync.ps1   (exit 1 = a check failed)
param([string]$Script = (Join-Path $PSScriptRoot '..\..\server_distribution\phase0_sync.ps1'))
$root = Join-Path $env:TEMP "icraft phase0 long name $PID"
$srv = Join-Path $root 'server folder'
New-Item -ItemType Directory -Force "$srv\kubejs\server_scripts", "$srv\world" | Out-Null
$P = '.minecraft/server_distribution/'
$old = '1' * 40; $global:sha = '2' * 40
$global:fails = 0; $global:failPath = $null; $global:zip = $null
function global:Check($what, $ok) { if ($ok) { "ok   $what" } else { "FAIL $what"; $global:fails++ } }
function Put($rel, $text) { $t = Join-Path $srv $rel; New-Item -ItemType Directory -Force (Split-Path $t) | Out-Null; [IO.File]::WriteAllText($t, $text) }
function Get-Rel($rel) { if (Test-Path -LiteralPath (Join-Path $srv $rel)) { [IO.File]::ReadAllText((Join-Path $srv $rel)) } }
function global:Invoke-RestMethod { param($Uri, $Headers, $TimeoutSec) if ($Uri -like '*/commits/*') { @{ sha = $global:sha } } else { [pscustomobject]@{ files = $global:files } } }
function global:Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec, $ErrorAction)
    if ($Uri -like '*.zip') { if (-not $global:zip) { throw 'zip not expected' }; Copy-Item $global:zip $OutFile; return }
    if ($global:failPath -and $Uri -like "*$($global:failPath)") { throw 'offline' }
    [IO.File]::WriteAllText($OutFile, "new`nline`n") }
function F($status, $path, $from) { [pscustomobject]@{ status = $status; filename = $path; previous_filename = $from } }

Put '.icraft_last_sha' $old
foreach ($f in 'a.js','moved.js','README.js','tmpl.js','x[1].js','c.js','gone.js','keep.js') { Put "kubejs\server_scripts\$f" 'old' }
Put 'whitelist.json' 'LIVE'; Put 'world\a.dat' 'LIVE'
$s = "${P}kubejs/server_scripts/"
$global:files = @(
    (F 'renamed' "${s}sub/b.js" "${s}a.js"), (F 'renamed' 'docs/moved.js' "${s}moved.js"), (F 'renamed' "${s}readme.js" "${s}README.js"),
    (F 'copied' "${s}copy.js" "${s}tmpl.js"), (F 'renamed' "${s}y[2].js" "${s}x[1].js"), (F 'renamed' "${s}d.js" "${s}c.js"), (F 'added' "${s}c.js" $null),
    (F 'removed' "${s}gone.js" $null), (F 'renamed' "${P}config/w.json" "${P}whitelist.json"), (F 'renamed' "${P}config/a.dat" "${P}world/a.dat"),
    (F 'removed' "${P}whitelist.json" $null), (F 'renamed' "${s}later.js" "${s}keep.js"),
    (F 'modified' "${P}tools.bat" $null), (F 'modified' "${P}run.sh" $null), (F 'modified' "${P}iridescentserver.bat" $null))
$global:failPath = 'later.js'
$ps = { param($Script, $srv) & $Script -ServerDir $srv | Out-Host }
# `exit` in the script would end this process: run it in a scriptblock-invoked file, where exit ends the file only.
& $Script -ServerDir $srv 6>$null
$have = @(Get-ChildItem "$srv\kubejs\server_scripts" -Recurse -File | ForEach-Object { $_.Name.ToLower() } | Sort-Object) -join ' '
Check "scripts after the sync: $have" ($have -eq 'b.js c.js copy.js d.js keep.js readme.js tmpl.js y[2].js')
Check 'case-only rename has the new content' ((Get-Rel 'kubejs\server_scripts\readme.js') -like 'new*')
Check 'whitelist and world kept' ((Get-Rel 'whitelist.json') -eq 'LIVE' -and (Get-Rel 'world\a.dat') -eq 'LIVE')
Check 'bat CRLF, staged bat CRLF, sh LF' ((Get-Rel 'tools.bat') -eq "new`r`nline`r`n" -and (Get-Rel 'iridescentserver.bat.new') -eq "new`r`nline`r`n" -and (Get-Rel 'run.sh') -eq "new`nline`n")
Check 'marker not advanced after a failed download' ((Get-Rel '.icraft_last_sha') -eq $old)
$global:failPath = $null
& $Script -ServerDir $srv 6>$null
Check 'the retry finishes the rename and advances the marker' ((Get-Rel '.icraft_last_sha') -eq $global:sha -and -not (Get-Rel 'kubejs\server_scripts\keep.js') -and (Get-Rel 'kubejs\server_scripts\later.js'))
Check 'no temporary file left' (-not (Get-ChildItem $srv -Recurse -Filter '*.icrafttmp'))

# Full zip, server folder given by its 8.3 name.
$pack = Join-Path $root 'zip\IridescentCraft-main\.minecraft\server_distribution'
New-Item -ItemType Directory -Force "$pack\kubejs\server_scripts", "$pack\mods\.index" | Out-Null
[IO.File]::WriteAllText("$pack\kubejs\server_scripts\n.js", 'n')
[IO.File]::WriteAllText("$pack\mods\z[1].jar", 'BBBB'); Put 'mods\z[1].jar' 'AAAA'
[IO.File]::WriteAllText("$pack\pad.bin", [string]::Join('', (1..9000 | ForEach-Object { [guid]::NewGuid().ToString('N') })))
$h = (Get-FileHash "$pack\kubejs\server_scripts\n.js").Hash.ToLower()
[IO.File]::WriteAllText("$pack\expected_state.json", "{`"roots`":[`"kubejs`"],`"files`":{`"kubejs/server_scripts/n.js`":{`"sha256`":`"$h`"}}}")
$global:zip = Join-Path $root 'pack.zip'; Compress-Archive (Join-Path $root 'zip\*') $global:zip
Get-ChildItem "$srv\kubejs\server_scripts" -File | Where-Object { $_.Name -ne 'n.js' -and $_.Name -ne 'tmpl.js' } | Remove-Item
Remove-Item -Recurse "$srv\kubejs\server_scripts\sub"
Remove-Item "$srv\.icraft_last_sha"
$short = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($srv).ShortPath
$out = (& $Script -ServerDir $short 6>&1 | Out-String)
"short path: $short"
$listed = @([regex]::Matches($out, 'would-delete (kubejs\S*|\S+)') | ForEach-Object { $_.Groups[1].Value })
($out -split "`n" | Where-Object { $_ -match 'expected-state' }) | ForEach-Object { "     $($_.Trim())" }
Check 'expected-state lists the one stale file, by its right name' ($out -match 'would-delete 1, would-repair 0' -and $out -match 'would-delete kubejs/server_scripts/tmpl.js')
Check 'a bracket-named jar of the same size is replaced' ((Get-Rel 'mods\z[1].jar') -eq 'BBBB')
Remove-Item -LiteralPath $root -Recurse -Force
if ($global:fails) { "$($global:fails) FAILED"; exit 1 } else { 'ALL OK' }
